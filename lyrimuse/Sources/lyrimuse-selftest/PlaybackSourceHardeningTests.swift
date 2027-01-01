import CoreGraphics
import Foundation
import ImageIO
import JavaScriptCore
import LyrimuseCore

// 播放源(LyrimuseCore/Local)审计之后的加固:轮询单飞、停播清理、焦点宽限的归类、最近记录的计次与拼页、
// 广告探针 / 跳过复核、资料库删除、缓存读取与退避。

private typealias C = LastfmPageComposer
private typealias N = NowPlayingNotice
private typealias NPC = NowPlayingClientsProbe
private typealias O = RecentPlayOrdinal
private typealias S = YouTubeMusicAdSkipper
private typealias Stall = PlayerScriptStall
private typealias Y = YouTubeMusicWebControls

@MainActor
func runPlaybackSourceHardeningTests() {
    pollSingleFlightTests()
    playbackStateTests()
    recentListensTests()
    browserProbeTests()
    webProbeTitleGuardTests()
    spotifyWebProbeScriptTests()
    libraryAndCacheTests()
    replayNoDurationFirstTick()
    wiringContracts()
    lastTrackTestHoldTests()
    spotifyConnectMirrorTests()
    nowPlayingNoticeTests()
    scriptServerTests()
}

// ---- 测试播放不记「上次在听」(12 章决策 102) ----

@MainActor
private func lastTrackTestHoldTests() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let open = [ScrobbleHold.Lease(id: "t", since: 1_800_000_000, until: 1_800_000_600)]
    var gate = ScrobbleHold.RecordGate()
    expectEqual(gate.allows(track: "k1", bundle: "b", artist: "陈奕迅", title: "浮夸", playing: true, now: t0), false,
                "上次在听(测试播放): 租约还没读回来时真歌也先不写")
    gate.leasesChanged([])
    expectEqual(gate.allows(track: "k1", bundle: "b", artist: "陈奕迅", title: "浮夸", playing: true, now: t0), true,
                "上次在听(测试播放): 租约读回来、开关关着,真歌照写")
    expectEqual(gate.allows(track: "k2", bundle: "b", artist: "Lyrimuse Test", title: "Clean Local LRC", playing: true, now: t0), false,
                "上次在听(测试播放): 测试曲(Lyrimuse Test)不写")
    expectEqual(gate.allows(track: "k3", bundle: "b", artist: "Lyrimuse测试", title: "对时", playing: true, now: t0), false,
                "上次在听(测试播放): 测试曲(Lyrimuse测试)不写")
    expectEqual(gate.allows(track: "k4", bundle: "b", artist: "", title: "ToneClick", playing: true, now: t0), false,
                "上次在听(测试播放): 没写歌手标签的测试素材不写")
    gate.leasesChanged(open)
    expectEqual(gate.allows(track: "k1", bundle: "b", artist: "陈奕迅", title: "浮夸", playing: true, now: t0), false,
                "上次在听(测试播放): 测试期开关开着,真歌也不写")
    gate.leasesChanged([])
    expectEqual(gate.allows(track: "k1", bundle: "b", artist: "陈奕迅", title: "浮夸", playing: true, now: t0.addingTimeInterval(60)), false,
                "上次在听(测试播放): 认上之后开关收掉,这一首照旧不写")
    expectEqual(gate.allows(track: "k5", bundle: "b", artist: "陈奕迅", title: "十年", playing: true, now: t0.addingTimeInterval(60)), true,
                "上次在听(测试播放): 开关收掉后的下一首照写")
    // 停着的测试曲(12 章决策 164):开关期认上的那一首,重启后那个播放器还停在这首照旧不写,换歌之后照写。
    var before = ScrobbleHold.RecordGate()
    before.leasesChanged(open)
    _ = before.allows(track: "k1", bundle: "b", artist: "陈奕迅", title: "浮夸", playing: true, now: t0)
    var restarted = ScrobbleHold.RecordGate(parked: ScrobbleHold.ParkedTracks(json: before.parked.json))
    restarted.leasesChanged([])
    expectEqual(restarted.allows(track: "k1", bundle: "b", artist: "陈奕迅", title: "浮夸", playing: true, now: t0.addingTimeInterval(600)), false,
                "上次在听(测试播放): 开关收掉、重启后还停在开关期那一首,照旧不写")
    expectEqual(restarted.allows(track: "k5", bundle: "b", artist: "陈奕迅", title: "十年", playing: true, now: t0.addingTimeInterval(600)), true,
                "上次在听(测试播放): 那个播放器换歌之后照写")
    expectEqual(restarted.allows(track: "k1", bundle: "b", artist: "陈奕迅", title: "浮夸", playing: true, now: t0.addingTimeInterval(600)), true,
                "上次在听(测试播放): 换过歌再切回原来那首照写")
    // 开关打开时已经停着、开关期间一直没放的歌:开关开着那段不写,收掉开关之后照写,不记成停着的测试曲(12 章决策 175)。
    var paused = ScrobbleHold.RecordGate()
    paused.leasesChanged(open)
    expectEqual(paused.allows(track: "k6", bundle: "m", artist: "方大同", title: "春风吹", playing: false, now: t0), false,
                "上次在听(测试播放): 开关开着时停着的歌也不写")
    paused.leasesChanged([])
    expectEqual(paused.allows(track: "k6", bundle: "m", artist: "方大同", title: "春风吹", playing: false, now: t0.addingTimeInterval(60)), true,
                "上次在听(测试播放): 开关期间没放过的,收掉开关照写")
    expectEqual(paused.parked, ScrobbleHold.ParkedTracks(), "上次在听(测试播放): 停着没放的不记成停着的测试曲")
    expectEqual(restarted.dropParked(bundle: "b"), false, "上次在听(测试播放): 换歌已经放掉的再放返回 false")
    var dropped = ScrobbleHold.RecordGate(parked: before.parked)
    dropped.leasesChanged([])
    expectEqual(dropped.dropParked(bundle: "b"), true, "上次在听(测试播放): 放掉停着的测试曲")
    expectEqual(dropped.allows(track: "k1", bundle: "b", artist: "陈奕迅", title: "浮夸", playing: false, now: t0.addingTimeInterval(600)), true,
                "上次在听(测试播放): 放掉之后这一首照写")

    let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func code(_ path: String) -> String {
        guard let text = try? String(contentsOfFile: sourcesRoot.appendingPathComponent(path).path, encoding: .utf8) else { return "" }
        return strippingCommentLines(text)
    }
    let source = code("LyrimuseCore/Local/LocalPlaybackSource.swift")
    let apply = sourceBody("private func apply(_ rawSnapshot: MediaControlSnapshot) {", in: source)
    let gateLine = "let recordsLastTrack = !newTitle.isEmpty\n&& lastTrackRecordGate.allows(track: snapshot.trackKey, bundle: bid, artist: newArtist, title: newTitle,\nplaying: newIsPlayingNow, now: Date())"
    let titleWriteHead = "if !newTitle.isEmpty, !adByFields, !spotifyNoticeSaysAd, !knownAdThisTrack, recordsLastTrack,\n"
    let titleWrite = titleWriteHead
        + "newTitle != lastPersistedTrackTitle || (!bid.isEmpty && bid != lastPersistedTrackPlayerBundleID),\n!PlaybackSimulation.isActive {"
    let playedAtWrite = "if newIsPlayingNow, !newTitle.isEmpty, !adByFields, !spotifyNoticeSaysAd, !knownAdThisTrack, recordsLastTrack,"
    let playerWrite = "if !bid.isEmpty {\nUserDefaults.standard.set(bid, forKey: \"np:lastTrackPlayerBundleID\")\nlastPersistedTrackPlayerBundleID = bid\n}"
    func at(_ s: String) -> String.Index? { apply.range(of: s)?.lowerBound }
    let parkedSave = "if lastTrackRecordGate.parked != parkedBefore {\nUserDefaults.standard.set(lastTrackRecordGate.parked.json, forKey: Self.parkedTestTracksDefaultsKey)\n}"
    expectEqual(sourceHas(apply, "let parkedBefore = lastTrackRecordGate.parked\n" + gateLine + "\n" + parkedSave)
                && sourceBytes(source, contain: "ScrobbleHold.ParkedTracks(json: UserDefaults.standard.string(forKey: LocalPlaybackSource.parkedTestTracksDefaultsKey))"),
                true, "上次在听(接线): 停着的测试曲启动时读回、改了就存")
    expectEqual(sourceHas(apply, gateLine) && sourceHas(apply, titleWrite) && sourceHas(apply, playedAtWrite)
                && (at("let recordsLastTrack").map { g in [titleWriteHead, playedAtWrite].allSatisfy { at($0).map { g < $0 } ?? false } } ?? false)
                && (at(titleWriteHead).map { w in at("UserDefaults.standard.set(newTitle, forKey: \"np:lastTrackTitle\")").map { w < $0 } ?? false } ?? false),
                true, "上次在听(接线): 曲目三键和时刻都过 RecordGate 再写")
    expectEqual(sourceHas(apply, playerWrite)
                && (at(titleWriteHead).map { w in at("UserDefaults.standard.set(bid, forKey: \"np:lastTrackPlayerBundleID\")").map { p in
                    w < p && (at(playedAtWrite).map { p < $0 } ?? false) } ?? false } ?? false),
                true, "上次在听(接线): 上次那首的播放器跟曲目三键在同一个分支里写,测试播放、广告一样不写")
    expectEqual(apply.split(separator: "\n").filter { $0.contains(".set(") && $0.contains("np:lastTrack") }.count, 5,
                "上次在听(接线): apply 里只有那一处曲目三键 + 播放器、一处时刻在写")
    // np:lastPlayerBundleID 照旧每首都写(测试播放也写):歌词管理手动搜索的同源加分、「切换到播放器」读它。
    let currentPlayerWrite = "if !bid.isEmpty, !newTitle.isEmpty, bid != lastPersistedPlayerBundleID, !PlaybackSimulation.isActive {\nUserDefaults.standard.set(bid, forKey: \"np:lastPlayerBundleID\")"
    expectEqual(sourceHas(apply, currentPlayerWrite)
                && (at("let recordsLastTrack").map { g in at("UserDefaults.standard.set(bid, forKey: \"np:lastPlayerBundleID\")").map { $0 < g } ?? false } ?? false),
                true, "上次在听(接线): 当前播放器那个键不过 RecordGate,测试播放照写")
    expectEqual(sourceHas(code("lyrimuse/LyricsManager/LyricsSearchService.swift"),
                          "if let playerBundleID = UserDefaults.standard.string(forKey: \"np:lastPlayerBundleID\"),"),
                true, "上次在听(接线): 歌词管理同源加分仍按当前播放器")
    let idleActions = code("lyrimuse/UI/IdlePlaybackActions.swift")
    expectEqual(sourceHas(idleActions, "static var player: PlaybackPlayer { resolve(PlaybackPlayerPreference.lastPlayedPlayerBundleID()) }")
                && sourceHas(idleActions, "static var currentOrLastPlayer: PlaybackPlayer { resolve(UserDefaults.standard.string(forKey: \"np:lastPlayerBundleID\")) }")
                && sourceHas(code("lyrimuse/Settings/LyrimuseActionRunner.swift"),
                             "case .openPlayerHotkey:\nIdlePlaybackActions.openPlayerApp(IdlePlaybackActions.currentOrLastPlayer)")
                && sourceHas(code("lyrimuse/Settings/AppIconResolver.swift"),
                             "if let last = PlaybackPlayerPreference.lastPlayedPlayerBundleID(), !ids.contains(last) { ids.append(last) }"),
                true, "上次在听(接线): 停播页指「上次播放」那首的播放器,「切换到播放器」仍按当前 / 最后认下来的那家")

    // 读的一侧:有「上次播放」的播放器就用它,还没写过(旧安装)退回最后认下来的那家。
    let d = InMemoryUserDefaults.make()!
    expectEqual(PlaybackPlayerPreference.lastPlayedPlayerBundleID(in: d), nil, "上次播放的播放器: 两个键都没有时不猜")
    d.set("com.spotify.client", forKey: "np:lastPlayerBundleID")
    expectEqual(PlaybackPlayerPreference.lastPlayedPlayerBundleID(in: d), "com.spotify.client",
                "上次播放的播放器: 旧安装还没有新键,退回最后认下来的那家")
    d.set("", forKey: "np:lastTrackPlayerBundleID")
    expectEqual(PlaybackPlayerPreference.lastPlayedPlayerBundleID(in: d), "com.spotify.client",
                "上次播放的播放器: 新键是空串当没有")
    d.set("com.apple.Music", forKey: "np:lastTrackPlayerBundleID")
    expectEqual(PlaybackPlayerPreference.lastPlayedPlayerBundleID(in: d), "com.apple.Music",
                "上次播放的播放器: 测完停播,指「上次播放」那首的播放器,不指刚测过的那家")
    let start = sourceBody("public func start() {", in: source)
    expectEqual(sourceBytes(start, contain: "ScrobbleHold.leases(from: FileIO.read(holdURL))")
                && sourceBytes(start, contain: "guard let self, !self.lastTrackRecordGate.leasesKnown else { return }")
                && sourceBytes(code("lyrimuse/Settings/DebugDeepLinks.swift"),
                               contain: "if saved {\n            DiscordPresenceController.shared.scrobbleHoldChanged(leases)\n            LocalPlaybackSource.shared.scrobbleHoldChanged(leases)\n        }"),
                true, "上次在听(接线): 租约启动时读一次,测试期开关深链改完送进来")
    // 「上次在听」几个键只有 LocalPlaybackSource 写:别处另写一份就绕过了测试播放的判定。
    var writers: [String] = []
    for dir in ["lyrimuse", "LyrimuseCore"] {
        let base = sourcesRoot.appendingPathComponent(dir)
        let files = FileManager.default.enumerator(atPath: base.path)?.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") } ?? []
        for f in files where !(dir == "LyrimuseCore" && f == "Local/LocalPlaybackSource.swift") {
            let text = code("\(dir)/\(f)")
            guard sourceBytes(text, contain: "np:lastTrack") else { continue }
            if text.split(separator: "\n").contains(where: { $0.contains("np:lastTrack") && ($0.contains(".set(") || $0.contains("removeObject(")) }) {
                writers.append("\(dir)/\(f)")
            }
        }
    }
    expectEqual(writers, [], "上次在听(接线): np:lastTrack*(含上次那首的播放器 np:lastTrackPlayerBundleID)只在 LocalPlaybackSource 落盘")
}

// ---- 轮询单飞 ----

@MainActor
private func pollSingleFlightTests() {
    var f = PollSingleFlight()
    expectEqual(f.begin(), true, "轮询单飞: 空闲时可以起一轮")
    expectEqual(f.begin(), false, "轮询单飞: 在飞时不再起第二轮")
    expectEqual(f.begin(), false, "轮询单飞: 在飞时再来多少次也只合并成一次补跑")
    expectEqual(f.finish(), true, "轮询单飞: 在飞期间有人要过 → 收尾时补跑一轮")
    expectEqual(f.inFlight, false, "轮询单飞: 收尾后放开")
    expectEqual(f.begin(), true, "轮询单飞: 补跑那一轮能起")
    expectEqual(f.finish(), false, "轮询单飞: 期间没人要过 → 不补跑")
    f.invalidateInFlight()
    expectEqual(f.rerunRequested, false, "轮询单飞: 没有在飞的轮次时拖动不记补跑")
    _ = f.begin()
    f.invalidateInFlight()
    expectEqual(f.finish(), true, "轮询单飞: 拖动作废了在飞那一轮 → 回来后补跑一轮拿拖动之后的状态")
}

// ---- 停播 / 焦点宽限 / 缺时长 / 恢复信号 ----

@MainActor
private func playbackStateTests() {
    expectEqual(LocalPlaybackSource.hasTrackStateToClear(isPlaying: false, title: "暂停中的歌", lastKey: "k", pausedPositionMs: 12_000, hasAnchor: false), true,
                "停播清理: 先暂停再退出播放器 —— 没在播,但还挂着这首歌,要清")
    expectEqual(LocalPlaybackSource.hasTrackStateToClear(isPlaying: true, title: "", lastKey: "", pausedPositionMs: nil, hasAnchor: false), true,
                "停播清理: 在播时照旧清")
    expectEqual(LocalPlaybackSource.hasTrackStateToClear(isPlaying: false, title: "", lastKey: "", pausedPositionMs: nil, hasAnchor: false), false,
                "停播清理: 清过一次之后什么都不剩,不再重复清")

    expectEqual(MediaControlClient.isFocusHeldElsewhere(.targetNotPlayingMusic), false,
                "焦点宽限: 选中的播放器自己在放播客,不是焦点被占,不给 300 秒宽限")
    expectEqual(MediaControlClient.nilSnapshotClearsState(consecutiveNilCount: 2, failure: .targetNotPlayingMusic, nilStreakSeconds: 4), true,
                "焦点宽限: 播放器在放非音乐 → 按短宽限清(跟引擎约 3 拍清一致)")
    expectEqual(MediaControlClient.isFocusHeldElsewhere(.targetLoading), false, "加载宽限: 播放器在加载下一首不是焦点被占")
    expectEqual(MediaControlClient.nilSnapshotClearsState(consecutiveNilCount: 5, failure: .targetLoading,
                                         nilStreakSeconds: MediaControlClient.loadingGraceSeconds - 0.5), false,
                "加载宽限: 播放器在加载下一首,拍数够了也留着上一首")
    expectEqual(MediaControlClient.nilSnapshotClearsState(consecutiveNilCount: 5, failure: .targetLoading,
                                         nilStreakSeconds: MediaControlClient.loadingGraceSeconds), true,
                "加载宽限: 一直报加载,到上限清")
    expectEqual(MediaControlClient.isFocusHeldElsewhere(.notASong), true, "焦点宽限: 别的 App(浏览器)在放非歌曲内容仍算焦点被占")
    expectEqual(MediaControlClient.failureWithoutFallbackTarget(targetConfirmedGone: true), .appleScriptUnavailable,
                "焦点宽限: 回退已确认目标播放器不在 → 之后几拍记成问不到,不停在焦点被占那一档")
    expectEqual(MediaControlClient.failureWithoutFallbackTarget(targetConfirmedGone: false), nil,
                "焦点宽限: 从没有过回退目标时不改失败原因")
    expectEqual([MediaControlClient.validPID(1234), MediaControlClient.validPID(1), MediaControlClient.validPID(0),
                 MediaControlClient.validPID(-1), MediaControlClient.validPID(nil)],
                [1234, 1, nil, nil, nil],
                "进程号卫生: NSRunningApplication 给的 -1 / 0 不记,免得 kill(≤0,0) 打到整组误判成在跑")

    expectEqual(LocalPlaybackSource.lyricsLookupDuration(isRadio: false, isMusicVideo: true, bundleID: nil, duration: 245), nil,
                "查歌词时长: MV 当未知(引擎只用基条目,不建时长变体)")
    expectEqual(LocalPlaybackSource.lyricsLookupDuration(isRadio: true, isMusicVideo: false, bundleID: nil, duration: 3390), nil,
                "查歌词时长: 电台当未知")
    expectEqual(LocalPlaybackSource.lyricsLookupDuration(isRadio: false, isMusicVideo: false, bundleID: nil, duration: 200), 200,
                "查歌词时长: 普通曲目照报")
    expectEqual(LocalPlaybackSource.lyricsLookupDuration(isRadio: false, isMusicVideo: false,
                                       bundleID: PlaybackPlayer.qqMusic.bundleIdentifier, duration: 60), nil,
                "查歌词时长: QQ 音乐试听段(60 秒)当未知,用整首那条")
    expectEqual(LocalPlaybackSource.lyricsLookupDuration(isRadio: false, isMusicVideo: false,
                                       bundleID: PlaybackPlayer.qqMusic.bundleIdentifier, duration: 324), 324,
                "查歌词时长: QQ 音乐整首照报")
    expectEqual(LocalPlaybackSource.lyricsLookupDuration(isRadio: false, isMusicVideo: false,
                                       bundleID: PlaybackPlayer.netease.bundleIdentifier, duration: 60), 60,
                "查歌词时长: 别的播放器报 60 秒照报")

    let t0 = Date(timeIntervalSince1970: 1_790_400_000)
    expectEqual(LocalPlaybackSource.freshResumeSignalAge(signalAt: t0, now: t0.addingTimeInterval(0.4)).map { abs($0 - 0.4) < 0.001 }, true,
                "恢复信号: 刚到的信号(0.4s)照用")
    expectEqual(LocalPlaybackSource.freshResumeSignalAge(signalAt: t0, now: t0.addingTimeInterval(40)), nil,
                "恢复信号: 靠轮询发现恢复时手上是暂停那一刻的旧信号 → 当没拿到,不拿它砍起点")
    expectEqual(LocalPlaybackSource.freshResumeSignalAge(signalAt: nil, now: t0), nil, "恢复信号: 没有信号")
    // 「恢复播放」那一份晚于这次暂停,轮询晚了多久都照用(真机 media-control 卡满超时,晚了 5.6s)。
    expectEqual(LocalPlaybackSource.resumeSignalAge(resumeSignalAt: t0, now: t0.addingTimeInterval(5.597)).map { abs($0 - 5.597) < 0.001 }, true,
                "恢复信号: 只记恢复的那一份,晚了 5.6s 照用")
    expectEqual(LocalPlaybackSource.resumeSignalAge(resumeSignalAt: t0, now: t0.addingTimeInterval(61)), nil, "恢复信号: 超过一分钟的不认")
    expectEqual(LocalPlaybackSource.resumeSignalAge(resumeSignalAt: t0, now: t0.addingTimeInterval(-1)), nil, "恢复信号: 时刻在后的不认")
    expectEqual(LocalPlaybackSource.resumeSignalAge(resumeSignalAt: nil, now: t0), nil, "恢复信号: 没有恢复信号")
    expectEqual(MediaControlClient.pollSnapshotTimeout(fallbackPlayer: .spotify), 2, "状态查询超时: Spotify 卡住 2s 就改问它的 AppleScript")
    expectEqual(MediaControlClient.pollSnapshotTimeout(fallbackPlayer: .appleMusic), 2, "状态查询超时: Apple Music 同上")
    expectEqual(MediaControlClient.pollSnapshotTimeout(fallbackPlayer: .kaset), 2, "状态查询超时: Kaset 同上")
    expectEqual(MediaControlClient.pollSnapshotTimeout(fallbackPlayer: .qqMusic), 5, "状态查询超时: 没有 AppleScript 字典的照旧 5s")
    expectEqual(MediaControlClient.pollSnapshotTimeout(fallbackPlayer: nil), 5, "状态查询超时: 还没接受过快照照旧 5s")
}

/// 在播但头一拍没有时长(网页换歌常这样):那一拍不记账,下一拍有了时长按换歌处理 —— 学到的锚点滞后照样预置。
@MainActor
private func replayNoDurationFirstTick() {
    let defaults = InMemoryUserDefaults.make()!
    let env = PlaybackPositionEnvironment(
        defaults: defaults, readPositionBias: { nil }, writePositionBias: { _ in }, outputRoute: { nil },
        browserProbeTrackChanged: { _, _ in }, browserProbeKick: { _, _, _ in }, browserProbeConsume: { _, _, _ in nil },
        browserProbeReopenAfterResume: { _ in }, spotifyProbeTrackChanged: { _, _ in }, spotifyProbeConsume: { _, _, _ in nil },
        spotifyProbeRequestConfirmation: { _ in }, latestAnchorPublishedWhilePaused: { false })
    let source = LocalPlaybackSource.makeForPositionReplay(environment: env)
    let player = "com.example.unlisted-player"
    let t0 = Date(timeIntervalSince1970: 1_790_300_000)
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
    func snap(_ title: String, anchor: Double, elapsed: Double, duration: Double?) -> MediaControlSnapshot {
        .forReplay(title: title, artist: "Fujii Kaze", album: "Prema", duration: duration, elapsedTime: elapsed,
                   playing: true, playbackRate: 1, bundleIdentifier: player, anchorElapsedTime: anchor)
    }
    // 先学到锚点滞后 0.43(同 PositionReplayTests 里没登记的播放器那条)。
    let lag = 0.43
    for t in stride(from: 0.0, through: 98, by: 2) {
        source.replayPosition(snap("My Anata", anchor: 0, elapsed: 0.3 + t, duration: 104), now: at(t))
    }
    source.replayPosition(snap("My Anata", anchor: 100.3 + lag, elapsed: 100.3 + lag, duration: 104), now: at(100))
    // 下一首头一拍没有时长。
    source.replayPosition(snap("情话", anchor: 0, elapsed: 0.2, duration: nil), now: at(104.2))
    expectEqual(source.replayPositionMs(at: at(104.2)), nil, "缺时长那一拍: 上一首的锚点拿掉,不拿它外推新歌")
    source.replayPosition(snap("情话", anchor: 0, elapsed: 2.2, duration: 200), now: at(106.2))
    let shown = source.replayPositionMs(at: at(106.2)).map { Double($0) / 1000 }
    expectEqual(shown.map { abs($0 - (2.2 + lag)) <= 0.02 }, true,
                "缺时长那一拍: 下一拍有了时长照换歌处理、预置学到的 +0.43(屏上 \(shown.map { String(format: "%.3f", $0) } ?? "nil"))")
}

// ---- 最近记录:第 N 次听 / 拼页 / 单条 track ----

@MainActor
private func recentListensTests() {
    let key: (String, String) -> String = { "\($0)|\($1)" }
    let totals = ["A|循环": 21, "B|别的": 5]
    let page2 = [(artist: "A", title: "循环"), (artist: "B", title: "别的")]
    let page1 = Array(repeating: (artist: "A", title: "循环"), count: 3)
    expectEqual(O.ordinals(rows: page2, totals: totals, playCountKey: key, preceding: page1), [18, 5],
                "第 N 次听: 第 2 页要减掉第 1 页里更新的同曲收听(21 − 3 = 18,不是 21)")
    expectEqual(O.ordinals(rows: page2, totals: totals, playCountKey: key, preceding: nil), [nil, nil],
                "第 N 次听: 前几页拼不齐 → 这一页不显示次数")
    expectEqual(O.ordinals(rows: page2, totals: totals, playCountKey: key), [21, 5], "第 N 次听: 第 1 页(默认)照旧")

    let a = C.Source(firstPosition: 0, rows: Array(0..<50))
    let b = C.Source(firstPosition: 40, rows: Array(40..<60))
    expectEqual(C.composeRange(lo: 0, hi: 60, sources: [a, b], identity: { String($0) }), Array(0..<60),
                "拼页: 0..<60 由 feed 50 行 + 第 3 页缓存拼齐")
    expectEqual(C.composeRange(lo: 0, hi: 70, sources: [a, b], identity: { String($0) }), nil, "拼页: 缺位置就拼不齐")
    expectEqual(C.lateInsertDetected(previousUTS: [300, 200, 100], currentUTS: [400, 300, 200, 100]), false,
                "插入检测: 新 scrobble 在最上面不算插入")
    expectEqual(C.lateInsertDetected(previousUTS: [300, 200, 100], currentUTS: [300, 250, 200, 100]), true,
                "插入检测: 比旧 feed 最新那条还旧的新记录(回填 / 手机补交)= 插进了中间")
    expectEqual(C.lateInsertDetected(previousUTS: [], currentUTS: [1, 2]), false, "插入检测: 头一份 feed 没有可比的")

    let single: [String: Any] = ["recenttracks": ["track": ["name": "唯一一条", "artist": ["#text": "A"],
                                                           "date": ["uts": "1790000000"]]]]
    expectEqual(LastfmRecentRows.parse(single).map(\.title), ["唯一一条"], "最近记录: 只有一条时 track 是对象,也要认")

    let existing: [(date: Date, album: String?)] = [(Date(timeIntervalSince1970: 300), nil), (Date(timeIntervalSince1970: 200), nil)]
    let nextPage: [(date: Date, album: String?)] = [(Date(timeIntervalSince1970: 200), nil), (Date(timeIntervalSince1970: 100), nil)]
    let merged = PlayCountBreakdownMath.appendingPage(existing: existing, page: nextPage, previousTotal: 10, newTotal: 11)
    expectEqual(merged.map { $0.date.timeIntervalSince1970 }, [300, 200, 100],
                "计次明细补页: 两页之间多了 1 次收听,新一页开头重复的那一行去掉")
    let noShift = PlayCountBreakdownMath.appendingPage(existing: existing, page: nextPage, previousTotal: 10, newTotal: 10)
    expectEqual(noShift.count, 4, "计次明细补页: 总数没变就不去重(同一秒的真实双端重复要留着)")

    expectEqual(LastfmEditorialInfo.cleaned("前半段 <a href=\"x\">某歌手</a> 后半段 <a href=\"https://last.fm\">Read more on Last.fm</a>. License"),
                "前半段 某歌手 后半段", "简介: 正文中间的链接只去掉标签,从最后一个链接截")
}

// ---- 广告探针 / 跳过复核 ----

@MainActor
private func browserProbeTests() {
    expectEqual(S.normalizedBadgeCount("赞助商广告 1/2 · 0:20"), "1/2", "徽章归一: 剔掉倒计时")
    expectEqual(S.normalizedBadgeCount("Ad 2 of 2 · 0:05"), "2/2", "徽章归一: 英文写法")
    expectEqual(S.normalizedBadgeCount("广告 · 0:20"), "", "徽章归一: 只有倒计时没有计数")
    let clicked = S.ClickResult.skippable(desc: "BUTTON.ytp-skip-ad-button", badge: "赞助商广告 1/2 · 0:20", videoTime: 5)
    expectEqual(S.adAdvanced(afterClick: clicked, verify: .still(badge: "赞助商广告 1/2 · 0:19", videoTime: 6)), false,
                "跳过复核: 只是倒计时变了,不算跳过")
    expectEqual(S.adAdvanced(afterClick: clicked, verify: .still(badge: "赞助商广告 2/2 · 0:15", videoTime: 0)), true,
                "跳过复核: 计数翻到下一条才算")

    for (name, js) in [("probe", YouTubeMusicAdProbe.probeJS), ("skip", S.skipJS), ("verify", S.verifyJS)] {
        expectEqual(js.contains("PAUSED:"), true, "多标签页: \(name) JS 给暂停的标签页加 PAUSED: 前缀")
        expectEqual(js.contains("\""), false, "多标签页: \(name) JS 里不许出现双引号")
    }
    let quoted = "\"0|0|0||Live at \\\"Budokan\\\"\""
    expectEqual(YouTubeMusicAdProbe.parse(quoted)?.album, "Live at \"Budokan\"",
                "专辑名: 只脱两头一对引号,里面转义的引号还原")

    arcJSONOutputTests()

    var backoff = ProbeFailureBackoff()
    let t0 = Date(timeIntervalSince1970: 1_790_500_000)
    expectEqual(backoff.suppresses(key: "k", now: t0), false, "探针退避: 没失败过不挡")
    backoff.noteFailure(key: "k", now: t0)
    expectEqual(backoff.suppresses(key: "k", now: t0.addingTimeInterval(1)), true, "探针退避: 第 1 次失败后 2 秒内不再探")
    expectEqual(backoff.suppresses(key: "k", now: t0.addingTimeInterval(2.5)), false, "探针退避: 过了 2 秒再探")
    for i in 2...8 { backoff.noteFailure(key: "k", now: t0.addingTimeInterval(Double(i))) }
    expectEqual(ProbeFailureBackoff.wait(afterFailures: 8), 60, "探针退避: 封顶 60 秒")
    expectEqual(backoff.suppresses(key: "别的歌", now: t0.addingTimeInterval(9)), false, "探针退避: 换了曲目不挡")
    backoff.reset()
    expectEqual(backoff.suppresses(key: "k", now: t0.addingTimeInterval(9)), false, "探针退避: 成功后清零")
}

// ---- 资料库删除 / 缓存读取 / 退避 / 令牌 / launchd ----

@MainActor
private func libraryAndCacheTests() {
    let script = MusicPlaybackController.removeFromLibraryScript(expectedName: "某首歌")
    expectEqual(script.contains("whose persistent ID is tPID"), true, "资料库删除: 先按 persistent ID 认")
    expectEqual(script.contains("considering case"), true, "资料库删除: 兜底按元数据时区分大小写")
    expectEqual(script.contains("if (count of exact) is not 1 then error"), true, "资料库删除: 兜底必须恰好一条")
    expectEqual(script.contains("if tAlbum is \"\" then error"), true, "资料库删除: 没有专辑名不按元数据删")
    expectEqual(script.contains("if d > 1 or d < -1 then error"), true, "资料库删除: 时长对不上不删")
    expectEqual(script.contains("delete (item 1 of matches)"), false, "资料库删除: 不再删「第一条匹配」")
    expectEqual(script.contains("current track changed"), true, "资料库删除: 歌名核对还在")

    let t = Date(timeIntervalSince1970: 1_790_600_000)
    expectEqual(EnrichCacheReader.decodeAlreadyFailed(mtime: t, failedMTime: t), true, "后台解码: 同一版上次没解开 → 不再重试")
    expectEqual(EnrichCacheReader.decodeAlreadyFailed(mtime: t.addingTimeInterval(1), failedMTime: t), false, "后台解码: 文件变了再试")
    expectEqual(EnrichCacheReader.decodeAlreadyFailed(mtime: nil, failedMTime: t), false, "后台解码: 取不到 mtime 不挡")

    // 内容版本:单条快照比整份新时,后台解完的那一版比快照旧也得推进版本,不然按版本重算的地方停在解码之前那一刻
    let snap = t.addingTimeInterval(30)
    expectEqual(EnrichCacheReader.contentVersion(decodedMTime: t, freshPlayingMTime: snap)
                    != EnrichCacheReader.contentVersion(decodedMTime: t.addingTimeInterval(10), freshPlayingMTime: snap), true,
                "内容版本: 快照还新时解完一版(比快照旧)也推进")
    expectEqual(EnrichCacheReader.contentVersion(decodedMTime: t, freshPlayingMTime: nil)
                    != EnrichCacheReader.contentVersion(decodedMTime: t, freshPlayingMTime: snap), true,
                "内容版本: 单条快照一落盘就推进")
    expectEqual(EnrichCacheReader.contentVersion(decodedMTime: t, freshPlayingMTime: snap)
                    != EnrichCacheReader.contentVersion(decodedMTime: snap.addingTimeInterval(5), freshPlayingMTime: nil), true,
                "内容版本: 整份追上快照也推进")
    expectEqual(EnrichCacheReader.contentVersion(decodedMTime: t, freshPlayingMTime: snap),
                EnrichCacheReader.contentVersion(decodedMTime: t, freshPlayingMTime: snap), "内容版本: 什么都没变不推进")

    let now = Date(timeIntervalSince1970: 1_790_700_000)
    expectEqual(ITunesSearchBackoff.until(status: 0, retryAfter: nil, now: now, current: nil),
                now.addingTimeInterval(ITunesSearchBackoff.forbiddenCooldown), "iTunes 退避: 网络层失败(0)按 30 秒,同引擎")
    expectEqual(MusicCatalogSearch.searchURL(title: "1+1", artist: "Beyoncé", storefront: "us")?.absoluteString.contains("1%2B1"), true,
                "iTunes 搜索: `+` 要编码,不然被当成空格")

    let oldFormat = try! JSONSerialization.data(withJSONObject: ["media_user_token": "x", "rejected_at": 1_790_000_000])
    expectEqual(AppleMusicTokenFile.parse(oldFormat, fileDate: Date(timeIntervalSince1970: 1_790_000_000.6))?.rejected, true,
                "Apple Music 令牌: 老格式(没有 saved_at)有 rejected_at 就是被拒了")
    let newFormat = try! JSONSerialization.data(withJSONObject: ["media_user_token": "x", "saved_at": 1_790_000_100, "rejected_at": 1_790_000_000])
    expectEqual(AppleMusicTokenFile.parse(newFormat, fileDate: Date())?.rejected, false,
                "Apple Music 令牌: 被拒之后重新登录过(saved_at 更晚)不算失效")

    let spawnScheduled = """
    gui/502/com.lyrimuse.collector = {
    \tactive count = 0
    \tstate = spawn scheduled
    \tlast exit code = 2
    }
    """
    expectEqual(LaunchdPrintParser.parse(printExitCode: 0, printOutput: spawnScheduled), .registeredNotRunning(lastExitCode: 2),
                "launchd: 崩溃后排着重启(spawn scheduled)= 注册着、此刻没在跑")
}

// ---- 私有接线的契约(扫源码文本):单飞 / 焦点回退 / 广告撤回 / 拖动作废读数 / 深页缓存 / 信任名单 ----
//
// 上面几节覆盖的是纯函数;这些修复的另一半是把它们接进 private 的调用点,行为测试够不着(要真起 media-control、
// 真驱动浏览器或真连 Last.fm)。接线被挪走或删掉时纯函数照样全绿,所以在这里把调用点本身钉住。

@MainActor
private func wiringContracts() {
    let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func code(_ path: String) -> String {
        guard let text = try? String(contentsOfFile: sourcesRoot.appendingPathComponent(path).path, encoding: .utf8) else { return "" }
        return strippingCommentLines(text)
    }
    // 「网络不通」状态文件(EngineStatus)和引擎常驻进程在后台看,apply 本身不 stat、不列进程(14 章决策 194)。
    do {
        let source = code("LyrimuseCore/Local/LocalPlaybackSource.swift")
        let refresh = sourceBody("private func refreshEngineHealth()", in: source)
        let apply = sourceBody("private func apply(_ rawSnapshot: MediaControlSnapshot)", in: source)
        expectEqual((appCodeOccurrences(of: "EngineStatus.networkLooksDown") + appCodeOccurrences(of: "EngineStatus.current"))
                        == ["LyrimuseCore/Local/LocalPlaybackSource.swift"]
                    && sourceHas(refresh, "guard !engineStatusReadInFlight else { return }")
                    && sourceHas(refresh, "Task.detached(priority: .utility) { [weak self] in let down = EngineStatus.networkLooksDown")
                    && sourceHas(refresh, "let present = EngineDaemonProbe.daemonPID() != nil")
                    && sourceHas(apply, "refreshEngineHealth()")
                    && !apply.contains("EngineStatus.") && !apply.contains("EngineDaemonProbe."), true,
                    "播放源(契约): 网络不通状态和引擎常驻进程只在后台看,apply 里不在主线程上读它们")
    }
    /// `signature` 起到与它第一个 `{` 配对的 `}` 为止;找不到返回空串(断言随之失败)。
    /// `a` 在 `text` 里出现、且第一次出现在 `b` 第一次出现之前。
    func before(_ a: String, _ b: String, in text: String) -> Bool {
        guard let ra = text.range(of: a), let rb = text.range(of: b) else { return false }
        return ra.lowerBound < rb.lowerBound
    }

    let source = code("LyrimuseCore/Local/LocalPlaybackSource.swift")
    let poll = sourceBody("private func poll() {", in: source)
    expectEqual(poll.split(separator: "\n").dropFirst().first?.trimmingCharacters(in: .whitespaces),
                "guard pollFlight.begin() else { return }", "单飞接线: poll() 第一句就过单飞闸,在飞时不再起第二轮")
    expectEqual(sourceHas(poll, "defer { self.finishPoll()"), true, "单飞接线: 每一轮(含被丢弃的)收尾都放开单飞")
    expectEqual(poll.contains("await Self.runOffPool(Self.pollQueue)"), true, "单飞接线: 阻塞取数挪到专用队列,不占协作线程池")
    expectEqual(poll.contains("let fetched = MediaControlClient.fetchSnapshotWithProvenance()")
                    && poll.contains("let failure = MediaControlClient.lastSnapshotFailure")
                    && poll.contains("return (fetched.snapshot, fetched.provenance, failure, unreported, switchHint,"), true,
                "单飞接线: 失败原因、快照与它的来源在同一条队列上一起取,回主线程再读可能已是别一轮的")
    expectEqual(poll.contains("fetched.snapshot == nil && failure == .nobodyReporting")
                    && poll.contains("PlayerReportingDiagnostics.outputtingBundleIDs() : []")
                    && poll.contains("self.unreportedOutputThrottle.due(unreportedOutput.map(\\.bundleID), now: Date())")
                    && poll.contains("is outputting audio but not reporting Now Playing"), true,
                "在出声却没报: 只在没有 App 在报的那一拍查出声,按节流记日志(02 章决策 255)")
        expectEqual(poll.contains("PlayerReportingDiagnostics.reportingSwitchCandidates(unreported: unreported,")
                    && poll.contains("for bundleID in self.reportingSwitchHintTimer.due(switchHintCandidates, now: Date()) {")
                    && poll.contains("NotificationCenter.default.post(name: PlayerReportingDiagnostics.reportingSwitchHintNotification"), true,
                "在出声却没报: 有开关的播放器持续满时长发提示信号")
    expectEqual(sourceBody("private func finishPoll() {", in: source).contains("if pollFlight.finish() { poll() }"), true,
                "单飞接线: 收尾时期间有人要过就补跑")
    let seek = sourceBody("public func seek(toMs targetMs: Int) -> Bool {", in: source)
    expectEqual(seek.contains("pollFlight.invalidateInFlight()"), true, "单飞接线: 拖动作废在飞那一轮、回来后补跑")
    expectEqual(seek.contains("env.browserProbeSeeked(now)"), true, "拖动作废读数: 拖动时通知浏览器探针")
    expectEqual(seek.contains("MediaControlClient.noteOwnSeek(to: seconds, at: now)")
                && sourceHas(source, "self.apply(self.holdingPausedSeek(snapshot, now: Date())) self.pollAfterPausedSeekHold(snapshot)")
                && sourceHas(source, "guard let delay = pausedSeekRecheckDelay(reported) else { return } Task { @MainActor [weak self] in try? await Task.sleep(for: .seconds(delay)) self?.poll() }")
                && appCodeOccurrences(of: "ownSeek: lastOwnSeek, pausedAt: pausedAt) {").count == 1, true,
                "自己跳转接线: 判陈旧重发时认得自己跳的;暂停中跳转自己放起来那一截照停着处理")
    let seekSender = code("LyrimuseCore/Local/MusicPlaybackController.swift")
    expectEqual(sourceHas(seek, "let pausedBundleID = lastSnapshot?.playing == true ? nil : lastSnapshot?.bundleIdentifier")
                && sourceHas(seekSender, "if route == .mediaControl, let pausedBundleID, startsPlayingAfterPausedSeek(bundleID: pausedBundleID) {")
                && sourceHas(seekSender, "guard NowPlayingClientsProbe.snapshot(forBundleID: bundleID)?.playing == true else {"), true,
                "自己跳转接线: 暂停中跳转之后核一次放没放起来,只核、只停发跳转的那一家")
    expectEqual([sourceCount(seekSender, "mediaControlCall("), sourceCount(seekSender, "ProcessRunner.run(binaryPath, [command]")
                 + sourceCount(seekSender, "ProcessRunner.run(binaryPath, [fallbackCommand]")], [3, 0],
                "自己跳转接线: 发给 media-control 的两处都经过 mediaControlCall")
    expectEqual([PlaybackPlayer.qqMusic, .pinePlayer, .soda, .cog, .netease, .vlc].map {
                    MusicPlaybackController.startsPlayingAfterPausedSeek(bundleID: $0.bundleIdentifier) }
                + [MusicPlaybackController.startsPlayingAfterPausedSeek(bundleID: QQIPadNowPlaying.bundleID),
                   MusicPlaybackController.startsPlayingAfterPausedSeek(bundleID: nil)],
                [true, true, true, false, false, false, false, false], "暂停中跳转会自己放起来的: QQ、Pine Player、汽水")
    expectEqual(sourceBody("func userTogglePlayPause() {", in: code("lyrimuse/PlaybackCoordinator.swift")).contains("let resumeOnly = LocalPlaybackSource.shared.endPausedSeekHold()")
                && code("LyrimuseCore/Local/MusicPlaybackController.swift").contains("mediaControlCommand: \"toggle-play-pause\", sentAs: resumeOnly ? \"play\" : nil, completion: completion)")
                && code("LyrimuseCore/Local/MusicPlaybackController.swift").contains("runMediaControl(sentAs ?? mediaControlCommand, arguments: mediaControlArguments, unless: superseded)"), true,
                "自己跳转接线: 用户按播放 / 暂停就不再当成停着,那一截里发的是「播放」不是切换")
    expectEqual(sourceBody("private func reloadCurrentLyrics() {", in: source).contains("searchIncomplete: found?.searchIncomplete ?? false"),
                true, "歌词重载等值闸: 补搜跑完只翻 searchIncomplete 时也重算,不停在「搜索歌词中…」")

    let client = code("LyrimuseCore/Local/MediaControlClient.swift")
    let focus = sourceBody("private static func snapshotAfterFocusLost() -> MediaControlSnapshot? {", in: client)
    let stateUpdate = "lastAcceptedDirectQueryTarget = nextFocusFallbackTarget("
    expectEqual(before("playerContentNotMusic(bundleID: target.bundleID, snapshot: s)", stateUpdate, in: focus), true,
                "焦点回退: 回退问到的无歌手非音乐内容先挡下,再动回退开关")
    expectEqual(before("trustedPlaybackRejected(bundleID: target.bundleID, snapshot: s)", stateUpdate, in: focus), true,
                "焦点回退: 信任播放器的非歌曲内容先挡下,再动回退开关")
    if let r = focus.range(of: "trustedPlaybackRejected(bundleID: target.bundleID, snapshot: s)") {
        expectEqual(focus[r.upperBound...].prefix(120).contains("setSnapshotFailure(.notASong)"), true,
                    "焦点回退: 信任播放器挡下时记成「不是歌」")
    }
    expectEqual(focus.contains("failureWithoutFallbackTarget(targetConfirmedGone: targetGone)"), true,
                "焦点回退: 没有回退目标时按「目标确认不在」改失败原因")
    expectEqual(focus.contains("fallbackTargetGone = snapshot == nil"), true, "焦点回退: 回退问不到就记下目标不在")
    // Amazon 不报进度:单问那份要跟主路径一样换成日志时钟,不然屏上从 0 重新走(见 02 章决策 113)。
    expectEqual(before("amazonMusicReading(", stateUpdate, in: focus)
                    && focus.contains("snapshot = probed.snapshot.withPlayerClock(reading.position, capturedAt: now)"), true,
                "焦点回退: 单问到的 Amazon 换成日志时钟那份位置")
    if let r = focus.range(of: "if reading.staleMetadata {") {
        expectEqual(focus[r.upperBound...].prefix(120).contains("setSnapshotFailure(.targetNotPlayingMusic)"), true,
                    "焦点回退: Amazon 上一次会话的旧曲目跟主路径一样不采纳")
    } else {
        expectEqual(false, true, "焦点回退: Amazon 旧曲目那一帧要挡")
    }
    let mainAssemble = client.components(separatedBy: "Self.amazonMusicReading(").count - 1
    expectEqual(mainAssemble, 1, "Amazon 位置: 主路径走同一个 amazonMusicReading,不另写一份")

    let verifyAd = sourceBody("private func classifySpotifyViaAppleScript(forKey key: String, title: String?, artist: String?) {", in: source)
    expectEqual(verifyAd.contains("self.revertLastTrackAfterAd(key: key)"), true, "广告撤回: AppleScript 晚到确认是广告 → 撤回「上次在听」")
    let revert = sourceBody("private func revertLastTrackAfterAd(key: String) {", in: source)
    expectEqual(revert.contains("prev.key == key"), true, "广告撤回: 只撤回同一首写进去的那一次")
    for k in ["np:lastTrackTitle", "np:lastTrackArtist", "np:lastTrackAlbum", "np:lastTrackPlayerBundleID"] {
        expectEqual(revert.contains("\"\(k)\""), true, "广告撤回: \(k) 还原成写之前的值")
    }
    expectEqual(revert.contains("lastPersistedTrackTitle = prev.persistedTitle")
                && revert.contains("lastPersistedTrackPlayerBundleID = prev.persistedPlayer"), true,
                "广告撤回: 去重用的上次写入标题、播放器一起还原")
    expectEqual(source.contains("!adByFields, !spotifyNoticeSaysAd, !knownAdThisTrack,"), true,
                "广告撤回: 通知已说是广告 / 同曲已确认是广告时不写「上次在听」")
    expectEqual(before("lastTrackBeforeWrite = (key: snapshot.trackKey,", "UserDefaults.standard.set(newTitle, forKey: \"np:lastTrackTitle\")", in: source), true,
                "广告撤回: 写之前先记下原值")

    let env = code("LyrimuseCore/Local/PlaybackPositionEnvironment.swift")
    expectEqual(env.contains("browserProbeSeeked: { BrowserPositionProbe.shared.discardReadings(before: $0) }"), true,
                "拖动作废读数: 真实环境把拖动接到浏览器探针的 discardReadings")
    let probe = code("LyrimuseCore/Local/BrowserPositionProbe.swift")
    let discard = sourceBody("public func discardReadings(before moment: Date) {", in: probe)
    expectEqual(discard.contains("seekBarrier = moment"), true, "拖动作废读数: 记下拖动时刻,在飞的那次回来也不采信")
    expectEqual(discard.contains("snapshot.capturedAt < moment { cached = nil }"), true, "拖动作废读数: 拖动之前抓到的缓存读数丢掉")
    let apply = sourceBody("private func applyProbeResult(", in: probe)
    expectEqual(before("if let barrier = seekBarrier, startedAt < barrier { return }", "cached = CachedResult(", in: apply), true,
                "拖动作废读数: 拖动之前发起的探测结果不进缓存")
    expectEqual(before("guard myGeneration == generation else { return }", "lastAttemptEndedAt = Date()", in: apply), true,
                "探针退避: 上一首晚到的结果不给新歌记退避")
    expectEqual(probe.contains("bundleID: hostBundleID, startedAt: startedAt)"), true, "拖动作废读数: 探测把发起时刻带回来比对")

    let stats = code("lyrimuse/Settings/LastfmStatsService.swift")
    if let r = stats.range(of: "LastfmPageComposer.lateInsertDetected(") {
        let after = stats[r.upperBound...]
        expectEqual(after.prefix(300).contains("dropDeepRecentPageCache(reason:"), true, "深页缓存: 检测到记录插进中间就作废深页")
        expectEqual(before("dropDeepRecentPageCache(reason:", "feedCompletedRows = completed", in: String(after)), true,
                    "深页缓存: 拿旧 feed 比完再换成新 feed")
    } else {
        expectEqual(true, false, "深页缓存(契约): 读不到 lateInsertDetected 调用点(改名了?)")
    }
    let drop = sourceBody("func dropDeepRecentPageCache(reason: String) {", in: stats)
    expectEqual(drop.contains("filter { $0 >= 3 }"), true, "深页缓存: 只作废第 3 页起(第 1、2 页由 feed 每次重写)")
    for m in ["recentPageCache[p] = nil", "recentPageCacheTotal[p] = nil", "fetchedAt[Self.recentPageCacheKey(p)] = nil"] {
        expectEqual(drop.contains(m), true, "深页缓存: 作废时一并清 \(m)")
    }
    if let r = stats.range(of: "if let exact {") {
        let composed = String(stats[r.lowerBound...].prefix(600))
        let block = composed.components(separatedBy: "return\n").first ?? composed
        expectEqual(block.contains("recentPageCache[") || block.contains("storeFetchedPage("), false,
                    "深页缓存: 拼出来的页不写回成抓取态缓存")
    } else {
        expectEqual(true, false, "深页缓存(契约): 读不到拼页那段(改名了?)")
    }
    let backfill = code("lyrimuse/Settings/ScrobbleBackfillService.swift")
    if let r = backfill.range(of: "if let out, out.accepted > 0 {") {
        expectEqual(backfill[r.upperBound...].prefix(300).contains("LastfmStatsService.shared.dropDeepRecentPageCache("), true,
                    "深页缓存: 回填真的补进了记录就作废深页")
    } else {
        expectEqual(true, false, "深页缓存(契约): 读不到回填成功那段(改名了?)")
    }

    let trusted = code("LyrimuseCore/Playback/TrustedPlayers.swift")
    let accepted = sourceBody("public static func isAccepted(_ bundleID: String?) -> Bool {", in: trusted)
    expectEqual(before("PlaybackPlayer.allCases.contains(", "trusted: current)", in: accepted), true,
                "信任名单: 内置播放器先判掉,不在轮询热路径上每次读盘解码 features.json")
    expectEqual(TrustedPlayers.isAccepted(PlaybackPlayer.spotify.bundleIdentifier), true, "信任名单: 内置播放器直接认")
    expectEqual(TrustedPlayers.isAccepted(PlaybackPlayer.auto.bundleIdentifier, trusted: [:]), false, "信任名单: 自动识别那一项不是播放器")

    // 网页平台探针只对配对过的浏览器跑:App 侧 YouTube Music 广告探针的入口 + 配对关系镜像给引擎。
    let ytAd = code("LyrimuseCore/Local/YouTubeMusicAdProbe.swift")
    let kick = sourceBody("public func kickIfNeeded(bundleIdentifier: String?, key: String, title: String?, playing: Bool) {", in: ytAd)
    expectEqual(before("BrowserPositionProbe.shared.isPaired(bundleID: bundleIdentifier, platformID: \"youtubeMusic\")", "inFlightKey = key", in: kick), true,
                "网页探针配对: YouTube Music 广告探针没配对就不发起")
    // 只认页面上放着这一首的标签页:三处调用点都带上标题和在不在放,网页版控制的目标带上标题(02 章决策 150)。
    expectEqual(kick.contains("title: title ?? \"\", playing: playing)")
                && ytAd.contains("js: probeJS(title: title, playing: playing),"), true,
                "标题核对(接线): 广告探针注入的是填过标题与在不在放的那份 JS")
    expectEqual(code("LyrimuseCore/Local/MediaControlClient.swift")
                    .contains("title: snapshot.title, playing: snapshot.playing != false)"), true,
                "标题核对(接线): 广告闸踢探针时带上快照标题与在不在放")
    expectEqual(code("LyrimuseCore/Local/LocalPlaybackSource.swift")
                    .contains("title: snapshot.title, playing: snapshot.playing != false)"), true,
                "标题核对(接线): 「广告中」每拍补踢也带上快照标题与在不在放")
    expectEqual(code("lyrimuse/PlaybackCoordinator.swift").contains("title: LocalPlaybackSource.shared.title,"), true,
                "标题核对(接线): 网页版控制的目标带上当前标题")
    // 探针落空的日志要落盘:`.info` 只在内存里(02 章),按曲目各记一次。
    let positionProbe = code("LyrimuseCore/Local/BrowserPositionProbe.swift")
    expectEqual(positionProbe.contains("logger.info("), false, "探针日志: 浏览器进度探针不用 .info(不落盘)")
    expectEqual(positionProbe.contains("if let miss { self.noteMissOnce(key: key, miss) }"), true,
                "探针日志: 进度探针的落空按曲目各记一次")
    expectEqual(kick.contains("self.noteOutcomeOnce(key: key, reading: reading, notFound: notFound)"), true,
                "探针日志: 广告探针没读到 / NOTFOUND 按曲目各记一次")
    let store = code("lyrimuse/Settings/FeatureSettingsStore.swift")
    expectEqual(store.contains("case browserPlatformPairs = \"browser_platform_pairs\""), true, "网页探针配对: features.json 键名跟引擎一致")
    expectEqual(store.contains("browserPlatformPairs: browserPlatformPairs\n"), true, "网页探针配对: 写盘快照带上配对镜像")
    expectEqual(store.contains("browserPlatformPairs = f.browserPlatformPairs"), true, "网页探针配对: 读盘时认回已写的镜像(没变就不重写)")
    let sync = sourceBody("public func syncBrowserPlatformPairs(_ pairs: [String: Set<String>]) async {", in: store)
    expectEqual(before("guard next != browserPlatformPairs else { return }", "await save()", in: sync) && sync.contains("BrowserPositionProbe.mirroredPairs(pairs)"), true,
                "网页探针配对: 同步时先规整、没变就不落盘")
    let delegate = code("lyrimuse/AppDelegate.swift")
    if let r = delegate.range(of: "settings.$browserPlatformPairs") {
        expectEqual(delegate[r.upperBound...].prefix(300).contains("FeatureSettingsStore.shared.syncBrowserPlatformPairs(pairs)"), true,
                    "网页探针配对: 配对一改(含启动那一次)就镜像进 features.json")
    } else {
        expectEqual(true, false, "网页探针配对(契约): AppDelegate 里读不到对 browserPlatformPairs 的订阅")
    }
    let goPairs = code("../../lyrimuse-engine/browserpairs.go")
    for (goName, id) in [("browserPlatformYouTubeMusic", "youtubeMusic"), ("browserPlatformSpotifyWeb", "spotifyWeb")] {
        expectEqual(goPairs.range(of: goName + #" += "\#(id)""#, options: .regularExpression) != nil, true, "网页探针配对: 引擎的 \(goName) 跟 App 的平台 id \(id) 一致")
        expectEqual(BrowserPositionProbe.supportedPlatforms.contains { $0.id == id }, true, "网页探针配对: \(id) 是 App 支持的平台")
    }

    let mirrored = BrowserPositionProbe.mirroredPairs([
        "youtubeMusic": ["com.google.Chrome", "com.apple.Safari", ""], "spotifyWeb": [], "": ["company.thebrowser.Browser"],
    ])
    expectEqual(mirrored, ["youtubeMusic": ["com.apple.Safari", "com.google.Chrome"]],
                "网页探针配对: 镜像去掉空平台 / 空 id,浏览器按字母排(同一份配对每次写出来一样)")
    expectEqual(BrowserPositionProbe.mirroredPairs([:]), [:], "网页探针配对: 一个都没配写成空对象,不是缺键")

    // 换歌后取图还在路上时不清旧封面:兜底期限按"一次取图最多能跑多久"定(子进程超时 + 宽限)。从换歌 / 每次重试前
    // 起算 3 秒的话,机器满载时取图本身就能超过它,同一张专辑的下一首也会先把封面清掉、几秒后才回来。
    let fetchArtwork = sourceBody("private func fetchArtworkForCurrentTrack(expectedKey: String, album: String?, bundleID: String?, fileSwitch: Bool = false) {", in: source)
    expectEqual(source.contains("artworkInFlightBackstop: TimeInterval = MediaControlClient.artworkTimeout + artworkStaleTimeout"), true,
                "封面兜底: 取图在路上时的期限 = 子进程超时 + 宽限")
    expectEqual(source.contains("scheduleArtworkStaleTimeout(forKey: key, after: Self.artworkInFlightBackstop)"), true,
                "封面兜底: 换歌那一刻排的兜底要盖住第一次取图")
    expectEqual(fetchArtwork.contains("after: Self.artworkRetryDelays[round] + Self.artworkInFlightBackstop)"), true,
                "封面兜底: 每次重试前排的兜底要盖住这次等待加下一次取图")
    // 洛雪换歌头一张图可能还是上一首的(lxMusicArtworkIsPrevious):首轮定案、首轮留旧图、二次确认两处、晚到重取都要过这一道。
    expectEqual(fetchArtwork.contains("Self.artworkKeyMatches(payloadKey, expectedKey) && !isPrevious(data)")
                && fetchArtwork.contains("} else if isPrevious(data) {")
                && fetchArtwork.components(separatedBy: "!isPrevious(confirmData)").count - 1 == 2
                && fetchArtwork.contains("!isPrevious(lateData)"), true,
                "洛雪换歌封面: 取图每一步都认「还是上一首的图」")
    expectEqual(code("LyrimuseCore/Local/LXMusicOpenAPI.swift")
                    .contains("|| (event == \"progress\" && Self.progressJumped(from: before, to: state)) {\n                    changes.insert(.playback)"),
                true, "洛雪开放 API: 进度跳了马上补查(恢复卡住、拖进度条)")
    // 洛雪的几级退路都接上了。
    let lxClient = code("LyrimuseCore/Local/MediaControlClient.swift")
    expectEqual(sourceHas(lxClient, "return heldAcrossPlayerGap(preferringLXMusicOpenAPI(preferringSerato(\npreferringAudirvana(preferringPlayingKaset(withPlaying), wanted: true), wanted: true), wanted: true),\nreadStartedAt: readStartedAt)")
                && lxClient.contains("return heldAcrossPlayerGap(preferringLXMusicOpenAPI(withSerato, wanted: lxMusicWanted), readStartedAt: readStartedAt)")
                && sourceHas(lxClient, "if lxMusicPreferred { return .lxMusic }\nif seratoPreferred { return .seratoDJ }\nreturn audirvanaPreferred ? .audirvana : kasetPreferred ? .kaset : scriptTarget"),
                true, "洛雪退路: 系统不报洛雪时用开放 API 顶上(自动识别、多选两条路),播放控制跟着发给它")
    expectEqual(lxClient.contains("if wanted, found?.bundleIdentifier != PlaybackPlayer.lxMusic.bundleIdentifier,")
                && lxClient.contains("           kasetWins(over: found, kaset: synthesized, otherPlayerLoading: otherBetweenTracks, alreadyPreferred: alreadyPreferred) {"),
                true, "洛雪退路: 系统报的就是洛雪不顶替;别家在放时不顶替、别家暂停着只在洛雪在放时顶替(同 Kaset)")
    expectEqual(code("LyrimuseCore/Local/LXMusicOpenAPI.swift").contains("let wanted = active || appRunning || task != nil"), true,
                "洛雪退路: 洛雪开着就保持订阅,不只在系统报洛雪时;连着的不因一拍没认出它就断开")
    expectEqual(code("LyrimuseCore/Local/LXMusicOpenAPI.swift").contains(#"NetworkAuditLog.record(service: "image", operation: "lxmusic.artwork""#),
                true, "洛雪退路: 下开放 API 推的封面记进对外请求审计日志")
    expectEqual([sourceHas(source, "lxColdStartSkipsLXMusic = !LXMusicOpenAPI.outputsToDefaultDevice(LXMusicOpenAPI.shared.currentConfig())"),
                 sourceHas(source, "&& !(lxColdStartSkipsLXMusic && bundleID == PlaybackPlayer.lxMusic.bundleIdentifier)"),
                 source.components(separatedBy: "Self.waitsForOutputDeviceOnColdStart(bundleID:").count - 1],
                [true, true, 1] as [AnyHashable],
                "洛雪冷恢复: 洛雪选了别的输出设备时只有洛雪的读数不等默认设备,foobar2000 照等;两处用读数的地方都走这一条")
    expectEqual([sourceHas(source, "if !resumeSignal {\n                lastPauseSignalAt = Date()\n                learnOutputFlagReliability()"),
                 sourceHas(source, "if lxColdStart == nil, env.pauseOutputProbe.coldStartPlayersRunning() != false,\n"
                           + "let device = ProcessAudioOutput.defaultOutputDeviceState(), !device.running {"),
                 sourceHas(source, "if let warm = open.first(where: { Self.coldStartOutputStillOpen(\n"
                                   + "                    pauseAt: lastPauseSignalAt, outputtingAtPause: pauseOutputProcesses.contains($0.process),")
                    && sourceHas(source, "pauseOutputProcesses = Set(sample.outputting)"),
                 sourceHas(source, "let audioAt = Self.coldStartEstimatedAudioAt(outputAt: started, leadSecs: p.leadSecs,\n"
                                   + "                                                                       flagKnownBroken: knownBroken, now: now)"),
                 sourceHas(source, "let knownBroken = device.map { outputFlagBrokenDevices.contains($0) } ?? false"),
                 sourceHas(source, "if let device, outputFlagBrokenDevices.remove(device) != nil {")],
                [true, true, true, true, true, true],
                "冷恢复设备信号不可信: 暂停那一拍学这台设备;送声进程暂停后一直开着就不等;后台按送声进程估出声;设备报了在转就重新信它")
    expectEqual(sourceHas(source, "if let lxTrack, let own = Self.lxMusicOwnArtwork(title: lxTrack.title, artist: lxTrack.artist, listed: lxTrack.listed) {\n"
                            + "                        if Self.lxOwnArtworkLoggedKey.withLock({ last in defer { last = expectedKey }; return last != expectedKey }) {\n"
                            + "                            logger.notice(\"artwork: using LX Music's own cover for \\(expectedKey, privacy: .public) (from \\(own.from, privacy: .public))\")\n"
                            + "                        }\n"
                            + "                        return (own.data, expectedKey, nil)\n"
                            + "                    }\n"
                            + "                    let fetched = MediaControlClient.fetchArtworkExplained()"),
                true, "洛雪退路: 先用它自己给这一首的封面,取不到才取系统那份")
    expectEqual(code("lyrimuse/LyricsManager/LyricsManagerView.swift")
                    .contains("artwork: nowPlaying.artwork, coverURL: nowPlayingKey.flatMap { store.summary(forKey: $0)?.coverURL },"),
                true, "歌词管理在播那一行: 系统没封面时用列表里这一首的封面")
    expectEqual(source.contains("Task.detached(priority: .utility) { LXMusicPlayLater.noteStartedPlaying(title: title, artist: artist) }"),
                true, "稍后播放: 洛雪换到那首就从记录里划掉")
    expectEqual(code("lyrimuse/LastfmStatsSection.swift").contains("Task.detached(priority: .utility) { LXMusicPlayLater.record(track) }"),
                true, "稍后播放: 从收听统计加进洛雪稍后播放时记下来")
    expectEqual(code("LyrimuseCore/Local/LXMusicFavoriteControl.swift").contains("guard let now = currentTrack() else { return nil }"),
                true, "洛雪退路: 收藏按开放 API 顶上来的那首认")
    expectEqual(code("LyrimuseCore/Local/LXMusicFavoriteControl.swift")
                    .contains("guard let result = ProcessRunner.run(\"/usr/bin/sqlite3\", [\"-init\", \"/dev/null\", \"-batch\", \"file:\\(databasePath)?mode=ro\", query],\n                                             timeout: queryTimeout),"),
                true, "洛雪收藏: 读本地库走带超时的 ProcessRunner")
    let lxAPI = code("LyrimuseCore/Local/LXMusicOpenAPI.swift")
    expectEqual(lxAPI.contains("if wasConnected { handler?(.playback) }"), true,
                "洛雪开放 API: 连不上的那几次不当播放状态变化(没开洛雪时每 3 秒一次假信号)")
    expectEqual(lxAPI.contains("if buffer.count > Self.maxLineBytes {"), true, "洛雪开放 API: 推送流一行攒太长就丢掉")
    expectEqual(source.contains("if viaAPI != nil { clearLXMusicColdStart() } else { dropStaleLXMusicColdStart(now: now) }"), true,
                "洛雪冷启动: 走开放 API 的那拍清掉、设备转起来太久没用上的丢掉")
    expectEqual(code("LyrimuseCore/Local/QQSpokenAudio.swift").contains("if failedAt.count >= Self.cacheLimit {"), true,
                "QQ 有声节目: 没问成的记录有上限")
    let enrich = code("LyrimuseCore/Local/EnrichCacheReader.swift")
    expectEqual(enrich.contains("return (songIndex(in: all)[song] ?? []).compactMap { all[$0] }"), true,
                "缓存读取: 同曲各写法走按内容代号记住的索引,不每拍整表筛")
    expectEqual(enrich.contains("let legacyLoose = groupIndex(all) { legacyMemo[$0] ??"), true,
                "缓存读取: 旧规则宽松索引按记住的宽松键重建")
    expectEqual(code("LyrimuseCore/Local/MusicPlaybackController.swift").contains("if !LXMusicOpenAPI.shared.sendDirect(mediaControlCommand, arguments: arguments) {"),
                true, "洛雪退路: 直接控制按开放 API → 链接的顺序发")
    expectEqual(fetchArtwork.contains("self.scheduleArtworkStaleTimeout(forKey: expectedKey)\n"), false,
                "封面兜底: 重试前别再排默认的 3 秒期限")
    expectEqual(source.contains("artworkQueue = DispatchQueue(label: \"lyrimuse.playback.artwork\", qos: .userInitiated)"), true,
                "封面兜底: 取封面跟轮询同一档 QoS")

    // 歌词引擎的 launchd 任务按 Interactive 跑:后台档(调度优先级 4、磁盘读写限流)在机器忙时把切歌晚认好几秒、
    // 写一次缓存拖到几十秒。
    let engineService = code("lyrimuse/Settings/EngineServiceManager.swift")
    expectEqual(engineService.contains("\"ProcessType\": \"Interactive\","), true, "歌词引擎调度: launchd 任务按 Interactive 跑")
    expectEqual(engineService.contains("\"ProcessType\": \"Background\""), false, "歌词引擎调度: 别退回后台档")

    // 桌面版 Spotify 的 Connect 镜像:两条取快照的入口都先过它;先问 CoreAudio,不该问时一个子进程都不起。
    let autoDetected = sourceBody("private static func fetchAutoDetectedSnapshot() -> MediaControlSnapshot? {", in: client)
    let multiSelected = sourceBody("private static func fetchMultiSelectedSnapshot(_ players: Set<PlaybackPlayer>) -> MediaControlSnapshot? {", in: client)
    expectEqual(autoDetected.contains("resolvingSpotifyConnectMirror(fetchRawMediaControlSnapshot())"), true,
                "Spotify 镜像接线: 自动识别那条路先过镜像判定")
    expectEqual(multiSelected.contains("resolvingSpotifyConnectMirror(fetchRawMediaControlSnapshot())"), true,
                "Spotify 镜像接线: 多选那条路先过镜像判定")
    let mirror = sourceBody("private static func resolvingSpotifyConnectMirror(", in: client)
    expectEqual(before("ProcessAudioOutput.isRunningOutput(bundleID: bundleID)",
                       "NowPlayingClientsProbe.snapshot(forBundleID: webSource)", in: mirror), true,
                "Spotify 镜像接线: 先问 CoreAudio,再起子进程问网页版")
    expectEqual(mirror.contains("let web = ask ? NowPlayingClientsProbe.snapshot(forBundleID: webSource) : nil"), true,
                "Spotify 镜像接线: 不该问时不起子进程")
    expectEqual(mirror.contains("if !useWeb { spotifyWebSource = nil }"), true,
                "Spotify 镜像接线: 没换成网页版就清掉记录,之后不再问")
    let noteAcceptedBody = sourceBody("private static func noteAccepted(bundleID: String) {", in: client)
    expectEqual(noteAcceptedBody.contains("spotifyWebSource = webSource"), true, "Spotify 镜像接线: 每次接受快照都更新网页版来源")
    expectEqual(noteAcceptedBody.contains("fallbackFailureStreak = 0"), true, "焦点回退: 接受了快照,回退的失败拍数清零")

    // 播放控制被拦下时各展示面置灰 + 说明:判据跟真发指令同一个,每拍轮询收尾刷新,六个展示面都接上。
    let controller = code("LyrimuseCore/Local/MusicPlaybackController.swift")
    expectEqual(sourceBody("public static func controlsWithheld() -> Bool {", in: controller)
                    .contains("currentBaseRoute(mediaControlCommand: \"toggle-play-pause\", selected: PlaybackPlayerPreference.lastReadSelected) == .withheld")
                && sourceBody("private static func dispatchRoute(", in: controller)
                    .contains("let base = currentBaseRoute(mediaControlCommand: mediaControlCommand)"), true,
                "拦下置灰: 展示与发指令共用按命令能力判定的 currentBaseRoute")
    let preference = code("LyrimuseCore/Local/PlaybackPlayer.swift")
    expectEqual(sourceHas(sourceBody("public static var selected: Set<PlaybackPlayer> {", in: preference),
                          "let value = readSelected()\nlastRead.withLock { $0 = value }")
                && sourceHas(sourceBody("public static var lastReadSelected: Set<PlaybackPlayer> {", in: preference), "lastRead.withLock { $0 } ?? selected"),
                true, "拦下置灰: 每拍收尾用轮询在后台读到的播放器选择,主线程不读 features.json")
    let localSource = code("LyrimuseCore/Local/LocalPlaybackSource.swift")
    expectEqual(sourceBody("private func finishPoll() {", in: localSource).contains("refreshPlaybackControlsWithheld()"), true,
                "拦下置灰: 每拍轮询收尾刷新")
    let coordinatorSource = code("lyrimuse/PlaybackCoordinator.swift")
    expectEqual(coordinatorSource.contains("s.$playbackControlsWithheldBundleID.removeDuplicates()")
                && coordinatorSource.contains(".assign(to: \\.playbackControlsWithheldReason, on: self)"), true,
                "拦下置灰: 协调器把拦下的播放器换成说明")
    for (file, needles) in [
        ("lyrimuse/UI/LyricsWindowView.swift", ["self?.controlsWithheldReason = $0", ".help(playback.controlsWithheldReason ?? L10n.t(\"上一首\"))"]),
        ("lyrimuse/UI/NotchLyricsView.swift", ["self?.controlsWithheldReason = $0", "NotchControlHint(key: hintKey, text: withheldReason", "hintKey: \"transport.next\""]),
        ("lyrimuse/UI/LyricsOverlayView.swift", ["self?.controlsWithheldReason = $0", "controlWithheldReason(id) ?? controlName(id)", "case .previous, .playPause, .next: return playback.controlsWithheldReason"]),
        ("lyrimuse/MenuBar/MenuBarPanel.swift", ["self?.controlsWithheldReason = $0", ".help(playback.controlsWithheldReason ?? \"\")"]),
        ("lyrimuse/MenuBar/MenuBarStatusItem.swift", ["self?.hoverControls.setWithheld(on)"]),
        ("lyrimuse/TouchBar/TouchBarLyricsController.swift", ["updateTransportEnabled(p.playbackControlsWithheldReason == nil, blocked: p.blockedCommands)"]),
    ] {
        let text = file.hasSuffix("/NotchLyricsView.swift") ? notchCardSource { code("lyrimuse/UI/" + $0) } : code(file)
        expectEqual(needles.allSatisfy { text.contains($0) }, true, "拦下置灰: \(file) 接上了")
    }
    let windowText = code("lyrimuse/UI/LyricsWindowView.swift")
    expectEqual(windowText.components(separatedBy: ".opacity(playback.controlsWithheldReason == nil ? 1 : PlaybackCoordinator.withheldControlOpacity)").count - 1, 2,
                "拦下置灰: 歌词窗口完整、迷你两排都置灰")
    // 菜单栏面板的内容在玻璃里按加深混合画:整个视图 `.opacity` 只压浅一个固定量、灰底上看不出画灰,透明度要给颜色本身(06 章决策 115)。
    let panelControl = sourceBody("private func controlButton(_ symbol: String, size: CGFloat,", in: code("lyrimuse/MenuBar/MenuBarPanel.swift"))
    expectEqual(sourceHas(panelControl, "AnyShapeStyle(Color.primary.opacity(PlaybackCoordinator.withheldControlOpacity))")
                    && !sourceHas(panelControl, ".opacity(playback.controlsWithheldReason"),
                true, "拦下置灰: 菜单栏面板走带三键把透明度给颜色,不给整个视图")
    let focusLost = sourceBody("private static func snapshotAfterFocusLost() -> MediaControlSnapshot? {", in: client)
    expectEqual(focusLost.contains("fallbackFailureStreak = snapshot == nil ? fallbackFailureStreak + 1 : 0")
                && focusLost.contains("consecutiveFailures: fallbackFailureStreak)"), true,
                "焦点回退: 问不到时按连着失败的拍数决定关不关,问到就清零")

    // 会话在放时被撤(网易云冷启动,02 章决策 96):保持接在两条取快照的入口共用的 heldAcrossPlayerGap;保持出来的那首,播放控制
    // 不发 —— 这时系统焦点是空的或者在别人手里,media-control 的指令会落在焦点上。
    let gapHold = sourceBody("private static func heldAcrossPlayerGap(_ snapshot: MediaControlSnapshot?, readStartedAt: Date) -> MediaControlSnapshot? {", in: client)
    expectEqual(gapHold.contains("PlayerGapHold.shouldHoldWhileOutputting(") && gapHold.contains("holdingDroppedSession = true")
                && gapHold.contains("outputting: { ProcessAudioOutput.isRunningOutput(bundleID: lastBundleID) }"), true,
                "会话在放时被撤: 保持接在 heldAcrossPlayerGap、按进程出声判,保持时记下")
    expectEqual(sourceBody("public static func focusControlContext() -> (scriptTarget: PlaybackPlayer?, directQueryTarget: PlaybackPlayer?, heldElsewhere: Bool) {", in: client).contains("let heldElsewhere = viaProbe || holdingDroppedSession"),
                true, "会话在放时被撤: 保持出来的那首,播放控制不发")
    // 网页播放器换歌空档(02 章决策 289):保持着浏览器那首时系统焦点在别家,播放控制一律不发;只在换歌空档那一支记下。
    expectEqual(gapHold.contains("holdingWebGap = false\n")
                && before("dropped out between tracks", "holdingWebGap = PlayerGapHold.isWebPlayerHost(last.snapshot.bundleIdentifier)", in: gapHold)
                && before("holdingWebGap = PlayerGapHold.isWebPlayerHost(last.snapshot.bundleIdentifier)", "PlayerGapHold.shouldHoldWhileOutputting(", in: gapHold),
                true, "网页换歌空档: 每拍先清、只在换歌空档保持那一支按宿主记下")
    let controlContext = sourceBody("public static func focusControlContext() -> (scriptTarget: PlaybackPlayer?, directQueryTarget: PlaybackPlayer?, heldElsewhere: Bool) {", in: client)
    expectEqual(controlContext.contains("let webGap = holdingWebGap") && controlContext.contains("if webGap || webDropUnseen { return (nil, nil, true) }")
                && before("if webGap || webDropUnseen { return (nil, nil, true) }", "let routed = pausedFocusControl(", in: controlContext), true,
                "网页换歌空档: 保持着浏览器那首时播放控制不发(不按焦点、不按回退目标)")
    // 浏览器撤会话、轮询还没读到的那一截(02 章决策 295):事件流记下会话归属,判通路时和起 media-control 之前各判一次。
    expectEqual(sourceHas(controlContext, "let webDropUnseen = webHostDropUnseen(onScreenBundleID: heldBundleID, onScreenSeenAt: onScreenReadAt,")
                && controlContext.contains("let onScreenReadAt = gapHoldLastReadStartedAt"), true,
                "网页撤会话未读到: 判通路时按屏上那份快照、它那一拍轮询开始读的时刻和事件流报的归属判")
    let rawSnap = sourceBody("private static func rawSnapshot(players: Set<PlaybackPlayer>) -> MediaControlSnapshot? {", in: client)
    expectEqual(before("let readStartedAt = Date()", "stopIdleAppleScriptServers(", in: rawSnap), true,
                "网页撤会话未读到: 轮询一开始就记下读的时刻(读页面要时间,快照的时刻比撤会话还晚)")
    expectEqual(rawSnap.components(separatedBy: "readStartedAt: readStartedAt)").count - 1, 2,
                "网页撤会话未读到: 两条取快照的入口都把读的时刻交给 heldAcrossPlayerGap")
    expectEqual(gapHold.contains("gapHoldLastReadStartedAt = readStartedAt"), true, "网页撤会话未读到: 采纳快照时记下那一拍开始读的时刻")
    // 单曲循环回到开头之前撤没撤过会话(02 章决策 332):保持结束那一支记下保持的是谁、结束在哪一刻,线上环境接到位置状态机。
    expectEqual(sourceHas(gapHold, "if let since = gapHoldingSince {\n gapHoldingSince = nil\n if let held = gapHoldLast?.snapshot.bundleIdentifier { gapHoldEnded = (held, now) }")
                && sourceHas(sourceBody("public static var live: PlaybackPositionEnvironment {", in: code("LyrimuseCore/Local/PlaybackPositionEnvironment.swift")),
                             "latestGapHoldEnd: { MediaControlClient.latestGapHoldEnd() },"), true,
                "回到开头补滞后: 撤会话保持结束时记下保持的播放器和时刻,线上位置状态机读它")
    let watcherText = code("LyrimuseCore/Local/MediaControlStreamWatcher.swift")
    let consumeBody = sourceBody("private func consume(_ chunk: Data, arrivedAt: Date) {", in: watcherText)
    expectEqual(sourceHas(consumeBody, "if owner != previous[\"bundleIdentifier\"] as? String {\n MediaControlClient.noteStreamSessionOwner(bundleID: owner, at: arrivedAt)")
                && before("mergedPayload = digest.merged", "MediaControlClient.noteStreamSessionOwner(", in: consumeBody), true,
                "网页撤会话未读到: 事件流合并状态的会话归属一变(含整份空载荷)就记下")
    let gone = sourceBody("public static func webHostSessionGone(now: Date = Date()) -> Bool {", in: client)
    expectEqual(gone.contains("if webGap { return true }") && gone.contains("return webHostDropUnseen(onScreenBundleID: onScreen, onScreenSeenAt: onScreenReadAt,"), true,
                "网页撤会话未读到: 起子进程前的复核同时看换歌空档保持和事件流")
    let runMC = sourceBody("private static func runMediaControl(_ command: String, arguments: [String] = [],\n                                        unless superseded: (@Sendable () -> Bool)? = nil) {",
                           in: code("LyrimuseCore/Local/MusicPlaybackController.swift"))
    expectEqual(sourceHas(runMC, "if MediaControlClient.webHostSessionGone() {\n _ = withhold(command, reason: \"web player dropped its session\")\n return\n }")
                && before("MediaControlClient.webHostSessionGone()", "ProcessRunner.run(binaryPath", in: runMC), true,
                "网页撤会话未读到: 起 media-control 之前在指令队列上再判一次")
    // 原生播放器换歌撤会话(02 章决策 296):空档保持那一支按系统那边是不是它记下,判通路时和起 media-control 之前各判一次。
    expectEqual(before("holdingNativeGap = false", "if let last = gapHoldLast,", in: gapHold)
                && sourceHas(gapHold, "holdingNativeGap = nativeGapLandsElsewhere(heldBundleID: last.snapshot.bundleIdentifier,\n newBundleID: snapshot?.bundleIdentifier)")
                && before("holdingNativeGap = nativeGapLandsElsewhere(", "PlayerGapHold.shouldHoldWhileOutputting(", in: gapHold),
                true, "原生换歌撤会话: 每拍先清、只在换歌空档保持那一支按系统那边是不是它记下")
    expectEqual(controlContext.contains("let nativeGap = holdingNativeGap")
                && sourceHas(controlContext, "let nativeDropUnseenNow = nativeDropUnseen(onScreenBundleID: heldBundleID, onScreenSeenAt: onScreenReadAt,")
                && controlContext.contains("if (nativeGap || nativeDropUnseenNow) && target != .lxMusic { return (nil, nil, true) }")
                && before("if (nativeGap || nativeDropUnseenNow) && target != .lxMusic { return (nil, nil, true) }",
                          "return (target, routed.directQueryTarget, routed.heldElsewhere)", in: controlContext), true,
                "原生换歌撤会话: 判通路时保持着或事件流已报撤会话就交「不发」,洛雪开放 API 顶替时照走它本体")
    let nativeGone = sourceBody("public static func nativeGapSessionGone(now: Date = Date()) -> Bool {", in: client)
    expectEqual(nativeGone.contains("if nativeGap { return true }")
                && nativeGone.contains("return nativeDropUnseen(onScreenBundleID: onScreen, onScreenSeenAt: onScreenReadAt,"), true,
                "原生换歌撤会话: 起子进程前的复核同时看换歌空档保持和事件流")
    expectEqual(sourceHas(runMC, "if MediaControlClient.nativeGapSessionGone() {\n _ = withhold(command, reason: \"player dropped its session between tracks\")\n return\n }")
                && before("MediaControlClient.nativeGapSessionGone()", "ProcessRunner.run(binaryPath", in: runMC), true,
                "原生换歌撤会话: 起 media-control 之前在指令队列上再判一次")
    expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: true,
                                                     directQueryFallback: nil, mediaControlCommand: "toggle-play-pause"), .withheld,
                "网页换歌空档: 交回的上下文落到「不发」")
    let coordinatorText = code("lyrimuse/PlaybackCoordinator.swift")
    let pump = sourceBody("private func pumpVolumeWrite(for writer: VolumeWriter) {", in: coordinatorText)
    expectEqual(pump.contains("} else if !ok, case .youtubeMusicWeb(let web) = writer, !self.webVolumeRetryPending {")
                && pump.contains("self.retryWebVolumeAfterTrackChange(target, failedTitle: web.title, seq: self.volumeActionSeq)"), true,
                "网页换歌空档: 网页版音量没写进去时等空档过去再写")
    let retryBody = sourceBody("private func retryWebVolumeAfterTrackChange(", in: coordinatorText)
    expectEqual(retryBody.contains("guard self.volumeActionSeq == seq else {")
                && retryBody.contains("if MediaControlClient.isHoldingWebGap(), Date() < deadline {")
                && retryBody.contains("guard let web = self.youtubeMusicWebTarget, web.title != failedTitle else {")
                && before("self.refreshVolume()", "self.setVolume(value)", in: retryBody), true,
                "网页换歌空档: 又动过音量不补写;空档里接着等;标题换了才按新标题写,没换照旧回读")

    // 按相对量的写入要排队(07 章决策 139、138 补记):Amazon 循环键按一下进一档、QQ「喜欢」按一下翻一次,连点时后一次读到的
    // 是前一次按之前的状态。行为在 players 组用桩测,这里钉住接线:锁在读状态之前拿,按完等确认。
    let amazon = code("LyrimuseCore/Local/AmazonMusicModeControl.swift")
    let amazonSet = sourceBody("public static func setMode(", in: amazon)
    expectEqual(before("writeLock.lock()", "readSettings(logPath: logPath)", in: amazonSet)
                && amazonSet.contains("pressUntilConfirmed(from: start, to: target"), true,
                "Amazon 写入: 先排队再读当前档,逐下按、等日志确认")
    expectEqual(before("guard AccessibilityAccess.allows(bundleID) else { return nil }", "readSettings(logPath: logPath)",
                       in: sourceBody("public static func readMode(", in: amazon)), true,
                "Amazon 读档: 没有辅助功能权限不报档位,两颗键不出现(按不了)")
    let menuFavorite = sourceBody("public func set(_ value: Bool, stillSame:", in: code("LyrimuseCore/Local/MenuTitleFavorite.swift"))
    expectEqual(before("lock.lock()", "item()", in: menuFavorite)
                && menuFavorite.contains("return Self.attempt(value, stillSame: stillSame, read: { state(after: found) }, press: { MenuBarAX.press(found.element) },"), true,
                "菜单标题喜欢(QQ、网易云): 先排队再读标题,按完等标题翻过来")
    // 换歌后标题可能还是上一首的(07 章决策 147):写之前等到标题换好、等的时候又换了歌就作废;换歌后过一会儿再读一次;
    // 按了标题没翻(没登录弹登录窗口)这一首不再显示心、不再按。
    let coordinator = code("lyrimuse/PlaybackCoordinator.swift")
    let islandFavorite = sourceBody("func toggleIslandFavorite()", in: coordinator)
    expectEqual([before("!permission.isMet(need)", "permission.handleAction(need)", in: islandFavorite),
                 sourceHas(islandFavorite, "permission.handleAction(need)\nreturn"),
                 sourceHas(islandFavorite, "toggleFavoritedFromShortcut(on: nil, confirm: true)"),
                 sourceHas(coordinator, "guard self.favoritedActionSeq == seq, self.favoritePlayer == player else { return }"),
                 sourceHas(coordinator, "guard let self, self.currentTrackKey == trackKey, self.favoritePlayer == player else { return }"),
                 sourceHas(coordinator, "self.toggleFavorited { ok in done(ok ? result : .failed) }")], Array(repeating: true, count: 6),
                "灵动岛点赞: 授权入口不代按，写入前核对播放器和曲目，等写入结果，忽略旧状态")
    expectEqual(coordinator.contains("let delay = MusicPlaybackController.favoriteWriteDelay(for: player,")
                    && coordinator.contains("guard await MainActor.run(body: { [weak self] in self?.isCurrentTrack(trackKey) == true }) else {")
                    && coordinator.contains("self.scheduleSettledFavoriteRefresh()")
                    && coordinator.contains("waited == 0 || (self.isFavorited == nil && !self.favoriteBlockedForTrack) else { return }")
                    && coordinator.contains("self.favoriteUnavailableTrackKey = self.currentTrackKey")
                    && coordinator.contains("guard let player = favoritePlayer, !favoriteBlockedForTrack else {\n            written?(false)\n            return")
                    && coordinator.contains("let value = includeFavorited && !self.favoriteBlockedForTrack ? state.favorited : nil"), true,
                "菜单标题喜欢: 换歌后推迟读写、没写成这一首藏起心")
    // Music.app 的写入要好几秒才生效,期间反向再写会被吞掉(07 章决策 175):写完过了滞后期、仍是最后一次写时回读补写;
    // 快捷键回读时刚写过的这一首信本地那份。
    expectEqual(coordinator.contains("guard MusicPlaybackController.reconcilesFavoriteAfterWrite(player) else { return }")
                    && coordinator.contains("self?.lastFavoriteWrite?.at == writtenAt && self?.isCurrentTrack(trackKey) == true")
                    && coordinator.contains("MusicPlaybackController.adoptsFavoriteReadback(current, local: self.isFavorited,"), true,
                "喜欢对账: 写完过了滞后期回读补写,快捷键回读不盖刚写的")
    expectEqual([sourceHas(coordinator, "guard !MusicPlaybackController.favoriteRereadWaitsForWrite(player, writing: pendingFavoriteWrite?.trackKey == currentTrackKey) else { return }\nlet seq = favoritedActionSeq"),
                 sourceHas(coordinator, "let favoriteWaits = MusicPlaybackController.favoriteRereadWaitsForWrite(player, writing: pendingFavoriteWrite?.trackKey == currentTrackKey)"),
                 sourceHas(coordinator, "if self.favoritedActionSeq == favSeq, !favoriteWaits {"),
                 sourceHas(coordinator, "pendingFavoriteWrite = (trackKey, writtenAt)"),
                 sourceHas(coordinator, "if pendingFavoriteWrite?.at == at { pendingFavoriteWrite = nil }"),
                 coordinator.components(separatedBy: "ettleFavoriteWrite(writtenAt)").count == 5], Array(repeating: true, count: 6),
                "喜欢回读: 写入没落定时单读和合并读都不采信,每条出路都清掉")
    expectEqual([sourceHas(coordinator, "let shown = LocalPlaybackSource.shared.shownRawTags\nlet writtenAt = Date()"),
                 sourceHas(coordinator, "let result = MusicPlaybackController.setFavorited(target, for: player, shown: shown)\nguard result != .landed else {"),
                 sourceHas(sourceBody("private func noteTrackKey(", in: coordinator),
                           "if let write = pendingFavoriteWrite, write.trackKey == old { pendingFavoriteWrite = (key, write.at) }")], [true, true, true],
                "喜欢: 点的那一刻记下屏上是哪首,交给写的那边核对")
    expectEqual(coordinator.contains("if MusicPlaybackController.shortcutFavoriteUnknown(readback: current, local: self.isFavorited) {\n                    return done(.unsupported)"), true,
                "快捷键喜欢: 回读和本地都没有这一首的状态时回报不支持,不报「已喜欢」")
    expectEqual(coordinator.contains("if result == .ignored, MusicPlaybackController.hidesFavoriteWhenWriteIgnored(player), self.isCurrentTrack(trackKey) {")
                    && coordinator.contains("let failure: ShortcutFavoriteResult = MusicPlaybackController.hidesFavoriteWhenWriteIgnored(player) ? .unsupported : .failed")
                    && coordinator.contains("self.toggleFavorited { ok in done(ok ? result : failure) }")
                    && coordinator.contains("guard MusicPlaybackController.shortcutAwaitsFavoriteWrite(player) else {")
                    && coordinator.contains("if let written { await MainActor.run { written(true) } }"), true,
                "喜欢没生效: 按名单藏心;快捷键对等得起结果的播放器写成了才报喜欢,没成的藏心的报不支持、不藏的报写入失败")
}

// ---- 桌面版 Spotify 的 Connect 镜像 ----

@MainActor
private func spotifyConnectMirrorTests() {
    let spotify = PlaybackPlayer.spotify.bundleIdentifier
    let webkit = "com.apple.WebKit.GPU"
    expectEqual(SpotifyConnectMirror.shouldAskWebPlayer(focusBundleID: spotify, webSourceBundleID: webkit, desktopOutputting: false), true,
                "Spotify 镜像: 上一份来自网页版、焦点跳到没在出声的桌面版 → 问一次网页版")
    expectEqual(SpotifyConnectMirror.shouldAskWebPlayer(focusBundleID: spotify, webSourceBundleID: webkit, desktopOutputting: true), false,
                "Spotify 镜像: 桌面版自己在本机输出音频 → 是它在出声,不问")
    expectEqual(SpotifyConnectMirror.shouldAskWebPlayer(focusBundleID: spotify, webSourceBundleID: nil, desktopOutputting: false), false,
                "Spotify 镜像: 上一份不是网页版(遥控音箱、手机) → 不问,照旧用桌面版")
    expectEqual(SpotifyConnectMirror.shouldAskWebPlayer(focusBundleID: webkit, webSourceBundleID: webkit, desktopOutputting: false), false,
                "Spotify 镜像: 焦点上就是网页版 → 不问")
    expectEqual(SpotifyConnectMirror.shouldAskWebPlayer(focusBundleID: PlaybackPlayer.appleMusic.bundleIdentifier, webSourceBundleID: webkit,
                                     desktopOutputting: false), false,
                "Spotify 镜像: 焦点上是别的播放器 → 不问")
    expectEqual(SpotifyConnectMirror.shouldAskWebPlayer(focusBundleID: spotify, webSourceBundleID: spotify, desktopOutputting: false), false,
                "Spotify 镜像: 记下的来源就是桌面版自己 → 不问")
    expectEqual(SpotifyConnectMirror.shouldAskWebPlayer(focusBundleID: spotify, webSourceBundleID: "", desktopOutputting: false), false,
                "Spotify 镜像: 空来源 → 不问")

    func snap(_ title: String, artist: String, playing: Bool, bundle: String) -> MediaControlSnapshot {
        .forReplay(title: title, artist: artist, album: "How Long Do You Think It's Gonna Last?", duration: 254, elapsedTime: 230,
                   playing: playing, playbackRate: playing ? 1 : 0, bundleIdentifier: bundle, anchorElapsedTime: 230)
    }
    let desktop = snap("Renegade", artist: "Big Red Machine", playing: true, bundle: spotify)
    expectEqual(SpotifyConnectMirror.webPlayerWins(desktop: desktop, web: snap("Renegade", artist: "Big Red Machine, Taylor Swift", playing: true,
                                                             bundle: webkit)), true,
                "Spotify 镜像: 网页版报的是同一首 → 用网页版(两边歌手写法不同不影响)")
    expectEqual(SpotifyConnectMirror.webPlayerWins(desktop: desktop, web: snap("Renegade", artist: "Big Red Machine, Taylor Swift", playing: false,
                                                             bundle: webkit)), true,
                "Spotify 镜像: 网页版刚暂停、桌面版还报在播 → 仍用网页版")
    expectEqual(SpotifyConnectMirror.webPlayerWins(desktop: desktop, web: snap("WHERE IS MY HUSBAND!", artist: "RAYE", playing: true, bundle: webkit)), false,
                "Spotify 镜像: 网页版报的是另一首 → 用桌面版")
    expectEqual(SpotifyConnectMirror.webPlayerWins(desktop: desktop, web: nil), false, "Spotify 镜像: 问不到网页版 → 用桌面版")
    expectEqual(SpotifyConnectMirror.webPlayerWins(desktop: snap("", artist: "Big Red Machine", playing: true, bundle: spotify),
                                web: snap("", artist: "Big Red Machine", playing: true, bundle: webkit)), false,
                "Spotify 镜像: 曲名为空不算同一首")
    expectEqual(SpotifyConnectMirror.webPlayerWins(desktop: desktop, web: snap("Renegade\u{200B} ", artist: "Big Red Machine", playing: true,
                                                             bundle: webkit)), true,
                "Spotify 镜像: 曲名按清洗后的比(零宽字符、首尾空白)")

    expectEqual(SpotifyConnectMirror.nextWebSource(acceptedBundleID: webkit, acceptedIsSpotifyWebBrowser: true), webkit,
                "Spotify 镜像: 接受了配对网页版的浏览器 → 记下它")
    expectEqual(SpotifyConnectMirror.nextWebSource(acceptedBundleID: spotify, acceptedIsSpotifyWebBrowser: false), nil,
                "Spotify 镜像: 接受了别的来源 → 清掉")
    expectEqual(SpotifyConnectMirror.nextWebSource(acceptedBundleID: "", acceptedIsSpotifyWebBrowser: true), nil, "Spotify 镜像: 空 bundle id 不记")

    expectEqual(ProcessAudioOutput.isRunningOutput(bundleID: ""), false, "进程音频输出: 空 bundle id 当没在输出")
    expectEqual(ProcessAudioOutput.isRunningOutput(bundleID: "me.yudaotor.lyrimuse.no-such-app"), false,
                "进程音频输出: 没有这个进程对象当没在输出")
}

// ---- 换歌通知 ----

@MainActor
private func nowPlayingNoticeTests() {
    func announce(enabled: Bool = true, title: String = "晴天", isPlaying: Bool = true, isBreak: Bool = false,
                  appIsActive: Bool = false, isFirstSighting: Bool = false, sinceStart: TimeInterval = 60) -> Bool {
        N.shouldAnnounce(enabled: enabled, title: title, isPlaying: isPlaying, isBreak: isBreak,
                         appIsActive: appIsActive, isFirstSighting: isFirstSighting, sinceStart: sinceStart)
    }
    expectEqual(announce(), true, "换歌通知: 开着、在放、换了一首 → 发")
    expectEqual(announce(enabled: false), false, "换歌通知: 开关关着不发")
    expectEqual(announce(title: ""), false, "换歌通知: 没有歌名不发")
    expectEqual(announce(isPlaying: false), false, "换歌通知: 暂停着不发")
    expectEqual(announce(isBreak: true), false, "换歌通知: 广告 / 电台口白不发")
    expectEqual(announce(appIsActive: true), false, "换歌通知: Lyrimuse 自己在前台不发")
    expectEqual(announce(isFirstSighting: true, sinceStart: 2), false, "换歌通知: 启动时已经在放的那首不算换歌")
    expectEqual(announce(isFirstSighting: true, sinceStart: 120), true, "换歌通知: 启动一阵之后才放的第一首照发")
    expectEqual(announce(isFirstSighting: false, sinceStart: 2), true, "换歌通知: 刚启动但已经换过一首了照发")

    expectEqual(N.body(title: "晴天", artist: "周杰伦", album: "叶惠美"), "周杰伦 — 叶惠美", "换歌通知正文: 歌手 — 专辑")
    expectEqual(N.body(title: "晴天", artist: "周杰伦", album: ""), "周杰伦", "换歌通知正文: 没有专辑只写歌手")
    expectEqual(N.body(title: "Flowers", artist: "Miley Cyrus", album: "Flowers - Single"), "Miley Cyrus",
                "换歌通知正文: 同名单曲不重复写专辑")
    expectEqual(N.body(title: "Flowers", artist: "Miley Cyrus", album: "flowers"), "Miley Cyrus",
                "换歌通知正文: 专辑就是歌名(不分大小写)不写")
    expectEqual(N.body(title: "晴天", artist: "", album: "叶惠美"), "叶惠美", "换歌通知正文: 没有歌手只写专辑")
    expectEqual(N.body(title: " 晴天 ", artist: " 周杰伦 ", album: " 叶惠美 "), "周杰伦 — 叶惠美", "换歌通知正文: 去掉首尾空白")

    // 封面跟界面上显示的是同一张:高清替代优先;界面会换成高清替代时先等它,到时限手上有什么用什么。
    func cover(highRes: Bool = false, settled: Bool = false, hasImage: Bool = false, seeks: Bool = false,
               timedOut: Bool = false) -> N.CoverPick {
        N.coverPick(highResArrived: highRes, systemSettled: settled, systemHasImage: hasImage, seeksHighRes: seeks,
                    timedOut: timedOut)
    }
    expectEqual(cover(highRes: true, settled: true, hasImage: true), .highRes, "换歌通知封面: 高清替代到了就用它")
    expectEqual(cover(highRes: true, seeks: true), .highRes, "换歌通知封面: 只有高清替代的播放器(Kaset),到了就用")
    expectEqual(cover(settled: true, hasImage: true), .system, "换歌通知封面: 系统那份够用、不找替代,不等")
    expectEqual(cover(settled: true), .noCover, "换歌通知封面: 系统判定这首没图、也不找替代,不等")
    expectEqual(cover(), .wait, "换歌通知封面: 系统那份还没定案,等")
    expectEqual(cover(seeks: true), .wait, "换歌通知封面: 要找高清替代、还没到,等")
    expectEqual(cover(settled: true, hasImage: true, seeks: true), .wait, "换歌通知封面: 系统那份太小、高清替代还没到,等")
    expectEqual(cover(settled: true, hasImage: true, seeks: true, timedOut: true), .system,
                "换歌通知封面: 到时限高清替代没来,用系统那份")
    expectEqual(cover(seeks: true, timedOut: true), .noCover, "换歌通知封面: 到时限什么都没有,不附图")
    expectEqual(cover(hasImage: true, timedOut: true), .noCover, "换歌通知封面: 到时限系统那份还是上一首的,不附图")

    // 封面文件:超过 600px 的等比缩到 600,小图不放大。
    func written(width: Int, height: Int) -> (type: String, width: Int, height: Int)? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = ctx.makeImage() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("np-cover-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        guard N.writeArtworkJPEG(image, to: url),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (type as String, w, h)
    }
    let large = written(width: 1800, height: 1200)
    expectEqual(large?.type, "public.jpeg", "换歌通知封面文件: 写成 JPEG")
    expectEqual(large.map { [$0.width, $0.height] }, [600, 400], "换歌通知封面文件: 大图等比缩到最长边 600")
    expectEqual(written(width: 120, height: 120).map { [$0.width, $0.height] }, [120, 120],
                "换歌通知封面文件: 小图不放大")

    // 接线:启动时开始盯,点通知打开歌词窗口,封面跟界面同一口径。
    let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func code(_ path: String) -> String {
        (try? String(contentsOfFile: sourcesRoot.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
    }
    expectEqual(code("lyrimuse/AppDelegate.swift").contains("NowPlayingNotifier.shared.start()"), true,
                "换歌通知: App 启动时开始盯")
    let delegate = code("lyrimuse/Settings/UnknownPlayerNotifier.swift")
    expectEqual(delegate.contains("== NowPlayingNotifier.categoryID") && delegate.contains("openLyricsWindow?()"), true,
                "换歌通知: 点通知在 delegate 里分流到歌词窗口")
    let notifier = code("lyrimuse/Settings/NowPlayingNotifier.swift")
    expectEqual(notifier.contains("$highResArtworkImage") && notifier.contains("seeksHighResCover"), true,
                "换歌通知: 封面盯着高清替代,跟界面同一口径")
    let coordinator = code("lyrimuse/PlaybackCoordinator.swift")
    expectEqual(coordinator.components(separatedBy: "CoverArtReplacementGate.reason(").count - 1, 1,
                "换歌通知: 找不找高清替代只在一处判,界面和通知共用")
}

// ---- 常驻脚本进程(02 章决策 111) ----

private final class ScriptHoldBox: @unchecked Sendable {
    var result: ProcessRunner.Result?
    let done = DispatchSemaphore(value: 0)
}

@MainActor
private func scriptServerTests() {
    let marker = "__END__"
    func text(_ d: Data?) -> String? { d.map { String(decoding: $0, as: UTF8.self) } }

    let whole = PersistentScriptServer.parseResponse(Data("{\"a\":1}\n\n__END__ 0\nnext".utf8), endMarker: marker)
    expectEqual(text(whole?.body), "{\"a\":1}\n", "常驻脚本: 结束行之前的是回答")
    expectEqual(whole?.status, 0, "常驻脚本: 结束行里是状态码")
    expectEqual(text(whole?.rest), "next", "常驻脚本: 结束行之后的字节留给下一次")
    expectEqual(PersistentScriptServer.parseResponse(Data("{\"a\":1}\n__END__ 0".utf8), endMarker: marker) == nil, true,
                "常驻脚本: 结束行没读完整时还不算答完")
    expectEqual(PersistentScriptServer.parseResponse(Data("x\n__END__ 1\n".utf8), endMarker: marker)?.status, 1, "常驻脚本: 非零状态码照传")
    expectEqual(PersistentScriptServer.parseResponse(Data("x\n__END__ ?\n".utf8), endMarker: marker)?.status, -1, "常驻脚本: 状态码不是整数按失败")
    expectEqual(text(PersistentScriptServer.parseResponse(Data("\n__END__ 0\n".utf8), endMarker: marker)?.body), "", "常驻脚本: 空回答")

    expectEqual(MediaControlClient.getServerRequest(for: ["--now", "--no-artwork", "--micros"]), "now no_artwork micros",
                "常驻取数: get 的参数换成适配器的选项名")
    expectEqual(MediaControlClient.getServerRequest(for: []), "", "常驻取数: 不带参数就是空请求")
    expectEqual(MediaControlClient.getServerRequest(for: ["--now", "--human-readable"]), nil, "常驻取数: 不认的参数走子进程")

    // 假脚本:回答「pid 第几次 请求」;hang 卡住、die 直接退出、fail 回状态码 1;hold 等到第一个参数指的文件出现才答。
    let fake = #"""
    $| = 1;
    my $n = 0;
    while (my $line = <STDIN>) {
        chomp $line;
        $n++;
        sleep 30 if $line eq 'hang';
        select(undef, undef, undef, 0.01) until $line ne 'hold' || -e $ARGV[0];
        exit 1 if $line eq 'die';
        my $status = $line eq 'fail' ? 1 : 0;
        print "$$ $n $line\n__END__ $status\n";
    }
    """#
    func server(recycle: Int) -> PersistentScriptServer {
        PersistentScriptServer(label: "selftest", endMarker: marker, recycleAfterRequests: recycle, disableAfterFailures: 2,
          launch: { .init(executable: "/usr/bin/perl", arguments: ["-e", fake]) })
    }
    func fields(_ r: ProcessRunner.Result?) -> [String] { (text(r?.stdout) ?? "").split(separator: " ").map(String.init) }

    let s = server(recycle: 2)
    let a = fields(s.request("a", timeout: 5))
    let b = fields(s.request("b", timeout: 5))
    expectEqual(a.count == 3 && b.count == 3 && a[0] == b[0] && a[1] == "1" && b[1] == "2", true,
                "常驻脚本: 两次请求同一个进程答")
    let c = fields(s.request("c", timeout: 5))
    expectEqual(c.count == 3 && a.count == 3 && c[0] != a[0] && c[1] == "1" && s.launchCount == 2, true,
                "常驻脚本: 答满次数换新进程")
    let failed = s.request("fail", timeout: 5)
    expectEqual(failed?.status == 1 && failed?.succeeded == false, true, "常驻脚本: 脚本报的状态码照子进程退出码交回")
    // hang 要 30 秒后才答:答了就是 timedOut == false,所以 timedOut 本身说明没等它。
    let hung = s.request("hang", timeout: 0.15)
    let launchesAfterHang = s.launchCount
    expectEqual(hung?.timedOut == true, true, "常驻脚本: 超时按 timedOut 交回")
    let afterHang = fields(s.request("d", timeout: 5))
    expectEqual(afterHang.count == 3 && afterHang[1] == "1" && s.launchCount == launchesAfterHang + 1, true,
                "常驻脚本: 超时杀掉、下次重开")
    expectEqual(s.request("x\ny", timeout: 5) == nil, true, "常驻脚本: 请求里带换行不发")
    s.stop()

    // 按回答字节数换:每次回答约二十字节,累计过 30 字节的那一次答完就换。
    let bySize = PersistentScriptServer(label: "selftest", endMarker: marker, recycleAfterRequests: 100, recycleAfterBytes: 30,
                   disableAfterFailures: 2, launch: { .init(executable: "/usr/bin/perl", arguments: ["-e", fake]) })
    let s1 = fields(bySize.request("aaaaaaaaaa", timeout: 5))
    let s2 = fields(bySize.request("bbbbbbbbbb", timeout: 5))
    let s3 = fields(bySize.request("cccccccccc", timeout: 5))
    expectEqual(s1.count == 3 && s2.count == 3 && s3.count == 3 && s1[0] == s2[0] && s3[0] != s1[0] && s3[1] == "1"
                && bySize.launchCount == 2, true, "常驻脚本: 回答累计到字节上限换新进程")
    bySize.stop()

    // 闲置关进程:判法是纯函数;真进程闲够了被关掉,下次问再起一个。
    let idleT0 = Date(timeIntervalSince1970: 1_000_000)
    expectEqual(PersistentScriptServer.idleCheck(lastUsed: idleT0, now: idleT0.addingTimeInterval(30), idleStop: 30, running: true), .stop,
                "常驻脚本闲置: 闲满时长就关")
    expectEqual(PersistentScriptServer.idleCheck(lastUsed: idleT0, now: idleT0.addingTimeInterval(10), idleStop: 30, running: true),
                .recheck(after: 20), "常驻脚本闲置: 中途又被问过,按最后一次用的时刻补齐差的那段再查")
    expectEqual(PersistentScriptServer.idleCheck(lastUsed: idleT0, now: idleT0.addingTimeInterval(99), idleStop: 30, running: false), .done,
                "常驻脚本闲置: 进程已经没了(换新、超时杀掉)就不再查")
    expectEqual(PersistentScriptServer.idleCheck(lastUsed: nil, now: idleT0, idleStop: 30, running: true), .done,
                "常驻脚本闲置: 没问过不查")
    let idler = PersistentScriptServer(label: "selftest idle", endMarker: marker, recycleAfterRequests: 100, idleStop: 0.1,
                   disableAfterFailures: 2, launch: { .init(executable: "/usr/bin/perl", arguments: ["-e", fake]) })
    let firstIdle = fields(idler.request("a", timeout: 5))
    let idleDeadline = Date().addingTimeInterval(3)
    while idler.currentPID != nil, Date() < idleDeadline { Thread.sleep(forTimeInterval: 0.02) }
    let afterIdle = fields(idler.request("b", timeout: 5))
    expectEqual(firstIdle.count == 3 && afterIdle.count == 3 && afterIdle[0] != firstIdle[0] && afterIdle[1] == "1"
                && idler.idleStopCount == 1 && idler.launchCount == 2, true, "常驻脚本闲置: 闲够了关掉,下次问再起")
    idler.stop()
    // 进程被前一个请求占着:等锁也算在 timeout 里,等不到交 nil(调用方起子进程),不排到前一个答完。
    // hold 占着进程直到测试建出放行文件:它照常答完(没超时)就说明下面两次都是在它占着时交回的,没排到它后面。
    // 等钩子报 hold 拿到锁再开第二个调用,别按固定时长猜;5 秒上限只在被测代码真去排队时才等得满。见 15 章决策 151。
    let releaseFile = NSTemporaryDirectory() + "lyrimuse-selftest-hold-\(UUID().uuidString)"
    let holding = DispatchSemaphore(value: 0)
    let busy = PersistentScriptServer(label: "selftest", endMarker: marker, recycleAfterRequests: 100, disableAfterFailures: 2,
                                      onAcquired: { if $0 == "hold" { holding.signal() } },
                                      launch: { .init(executable: "/usr/bin/perl", arguments: ["-e", fake, releaseFile]) })
    _ = busy.request("warm", timeout: 5)
    let launchesBeforeHold = busy.launchCount
    let held = ScriptHoldBox()
    let holder = Thread {
        held.result = busy.request("hold", timeout: 5)
        held.done.signal()
    }
    holder.start()
    let holdStarted = holding.wait(timeout: .now() + 5) == .success
    let queued = busy.request("x", timeout: 0.1)
    let whileBusy = busy.send("y", timeout: 0.1)
    FileManager.default.createFile(atPath: releaseFile, contents: nil)
    _ = held.done.wait(timeout: .now() + 10)
    try? FileManager.default.removeItem(atPath: releaseFile)
    let heldThroughout = held.result.map { !$0.timedOut && $0.status == 0 } == true
    expectEqual(holdStarted && queued == nil && heldThroughout, true, "常驻脚本: 等锁超时交 nil")
    if case .busy = whileBusy {
        // launchCount 要等占锁的那次放手才读得到。
        expectEqual(busy.launchCount, launchesBeforeHold, "常驻脚本: 被占着交 busy,不另起进程")
    } else {
        expectEqual("\(whileBusy)", "busy", "常驻脚本: 被占着交 busy,不另起进程")
    }
    busy.stop()
    if case .unavailable = server(recycle: 100).send("x\ny", timeout: 5) {} else {
        expectEqual(true, false, "常驻脚本: 用不上(带换行)交 unavailable")
    }

    // 播放器读数:每家一个常驻 osascript,一家卡住只杀它自己那个;被占着不另起 osascript;实测会卡的几家卡住后退避。
    expectEqual([Stall.stalled(succeeded: false, elapsed: 10.0, timeout: 5), Stall.stalled(succeeded: false, elapsed: 4.6, timeout: 5),
                 Stall.stalled(succeeded: false, elapsed: 0.2, timeout: 5), Stall.stalled(succeeded: true, elapsed: 6, timeout: 5)],
                [true, true, false, false],
                "读数退避: 没问成又等到超时才算卡住;很快回 null(没在跑、停住)、慢但问成了都不算")
    expectEqual(Stall.backoffSecs >= 10 && Stall.players == ["audirvana", "swinsian"], true,
                "读数退避: 只对实测会卡很久的 Audirvana、Swinsian 开,隔一段再问")
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    Stall.clear("swinsian")
    Stall.clear("music")
    let swinsianStalled = Stall.note("swinsian", succeeded: false, elapsed: 5, timeout: 5, now: t0)
    let musicStalled = Stall.note("music", succeeded: false, elapsed: 5, timeout: 5, now: t0)
    expectEqual([swinsianStalled, Stall.backingOff("swinsian", now: t0.addingTimeInterval(1)),
                 Stall.backingOff("swinsian", now: t0.addingTimeInterval(Stall.backoffSecs + 0.1)),
                 musicStalled, Stall.backingOff("music", now: t0.addingTimeInterval(1))],
                [true, true, false, false, false],
                "读数退避: 卡住那一家退避到期为止;不在名单里的(Music)不退避")
    Stall.clear("swinsian")
    expectEqual(Set(MediaControlClient.appleScriptServers.keys), Set(MediaControlClient.appleScriptServerNames), "读数常驻: 每个请求名一个")
    expectEqual(MediaControlClient.appleScriptServerNames.allSatisfy { sourceHas(MediaControlClient.appleScriptServerScript, "\($0): () =>") }
                    && Set(MediaControlClient.appleScriptServers.values.map { ObjectIdentifier($0) }).count == MediaControlClient.appleScriptServerNames.count,
                true, "读数常驻: 请求名都在脚本的 handlers 里,各家是各自的进程")
    let readerSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("native/player-reader/player-reader.c"), encoding: .utf8)) ?? ""
    let osascript = MediaControlClient.appleScriptServerLaunch("music", readerPath: nil)
    let reader = MediaControlClient.appleScriptServerLaunch("music", readerPath: "/x/player-reader")
    let audirvana = MediaControlClient.appleScriptServerLaunch("audirvana", readerPath: "/x/player-reader")
    expectEqual([osascript.executable, reader.executable, audirvana.executable],
                ["/usr/bin/osascript", "/x/player-reader", "/usr/bin/osascript"],
                "读数小程序: 包里有就用它,没有退回 osascript;Audirvana 一直走 osascript")
    expectEqual(MediaControlClient.playerReaderNames.isSubset(of: MediaControlClient.appleScriptServerNames)
                    && MediaControlClient.playerReaderNames.allSatisfy { sourceBytes(readerSource, contain: "{\"\($0)\", read") }
                    && sourceBytes(readerSource, contain: "\\n__LYRIMUSE_SCRIPT_END__ 0\\n")
                    && sourceBytes(readerSource, contain: "kAEWaitReply | kDontReconnect"), true,
                "读数小程序(契约): 名单里每一家它都认;结束行跟常驻进程约的一样;事件带不重连")
    let runScript = sourceBody("private static func runPlayerScript(", in: (try? String(contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift"), encoding: .utf8)) ?? "")
    expectEqual(sourceHas(runScript, "if PlayerScriptStall.backingOff(name) { return nil }")
                    && sourceHas(runScript, "switch appleScriptServers[name]?.send(argument.map { \"\\(name) \\($0)\" } ?? name, timeout: timeout) ?? .unavailable {")
                    && sourceHas(runScript, "case .busy: result = nil")
                    && sourceHas(runScript, "if PlayerScriptStall.note(name, succeeded: result?.succeeded == true, elapsed: elapsed, timeout: timeout) {"),
                true, "读数常驻(契约): 先看退避;问这一家自己的进程;被占着不另起 osascript;卡住记退避")
    let rawSnapshotBody = sourceBody("private static func rawSnapshot(", in: (try? String(contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift"), encoding: .utf8)) ?? "")
    expectEqual(sourceHas(rawSnapshotBody, "stopIdleAppleScriptServers(now: Date(), using: nil)")
                    && sourceHas(runScript, "appleScriptServerLastUse.withLock { $0[name] = started }\nlet result: ProcessRunner.Result?"),
                true, "读数常驻(契约): 每拍查闲置,退出了的播放器那个进程也会关;开问前先记使用时刻,正在答的不被关")
    let swinsianSampling = sourceBody("private static func startSampling(", in: (try? String(contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("LyrimuseCore/Local/SwinsianPlayhead.swift"), encoding: .utf8)) ?? "")
    expectEqual(sourceHas(swinsianSampling, "!PlayerScriptStall.backingOff(\"swinsian\")"), true,
                "读数退避(契约): Swinsian 退避中不另起 osascript 盯跳变")
    let clientSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift"), encoding: .utf8)) ?? ""
    expectEqual(sourceBytes(clientSource, contain: "guard let r = artworkServer.request(\"now\", timeout: artworkTimeout)\n                ?? ProcessRunner.run(binaryPath, [\"get\", \"--now\"], timeout: artworkTimeout),"), true,
                "常驻取封面(契约): 先问取封面的常驻进程,用不上再起子进程")
    expectEqual(sourceBytes(clientSource, contain: "recycleAfterRequests: artworkServerRecycleAfterRequests, recycleAfterBytes: artworkServerRecycleAfterBytes,"), true,
                "常驻取封面(契约): 取封面的常驻进程按次数和字节数换新")
    expectEqual(sourceBytes(clientSource, contain: "idleStop: artworkServerIdleStop, launch: { getServerLaunch() })"), true,
                "常驻取封面(契约): 取封面的常驻进程闲置就关")
    let getServerDecl = sourceBody("static let getServer = PersistentScriptServer(", in: clientSource)
    expectEqual(!getServerDecl.isEmpty && !sourceBytes(getServerDecl, contain: "idleStop"), true,
                "常驻取数(契约): 每拍轮询那个不闲置关")
    expectEqual(MediaControlClient.artworkServerIdleStop > 15, true, "常驻取封面: 闲置阈值比取封面重试的最长间隔(15 秒)长")
    expectEqual(MediaControlClient.appleScriptServerNames.allSatisfy { MediaControlClient.appleScriptServerPlayers[$0] != nil }, true,
                "播放器 osascript: 每个请求名都对得上一个播放器")
    expectEqual(MediaControlClient.appleScriptServerName(forPlayerBundleID: "com.apple.Music"), "music",
                "播放器 osascript: Apple Music 退出关 music 那个")
    expectEqual(MediaControlClient.appleScriptServerName(
        forPlayerBundleID: PlayerBundleAliases.canonical("com.audirvana.Audirvana-Origin")), "audirvana",
                "播放器 osascript: Audirvana 别的版本按本体认")
    expectEqual(MediaControlClient.appleScriptServerName(forPlayerBundleID: "com.netease.163music"), nil,
                "播放器 osascript: 没有常驻 osascript 的播放器不关什么")
    let playerExitedBody = sourceBody("public static func playerExited(bundleID: String, pid: pid_t) {", in: clientSource)
    expectEqual(sourceHas(playerExitedBody, "DispatchQueue.global(qos: .utility).async {")
                && sourceHas(playerExitedBody, "!PlayerProcess.isRunning(bundleID: bundleID, excludingPID: pid)"), true,
                "播放器 osascript(契约): 退出时在后台队列关,同一播放器还有进程在跑不关")
    let quitWatcherSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lyrimuse/Settings/PlayerQuitWatcher.swift"), encoding: .utf8)) ?? ""
    expectEqual(sourceHas(sourceBody("private func exited(_ bundleID: String, pid: pid_t) {", in: quitWatcherSource),
                          "MediaControlClient.playerExited(bundleID: bundleID, pid: pid)"), true,
                "播放器 osascript(契约): 播放器退出的汇合处通知关它的 osascript")

    // 常驻 helper(焦点被占时单问那一份):请求行拼法;本机装着 helper 时真跑一次脚本,问一个没在报的 App 答 null。
    expectEqual(NPC.snapshotServerRequest(bundleID: "com.netease.163music", ratePlaying: false), "com.netease.163music",
                "常驻 helper: 请求行就是 bundle id")
    expectEqual(NPC.snapshotServerRequest(bundleID: "com.kugou.mac", ratePlaying: true), "com.kugou.mac rate-playing",
                "常驻 helper: 按速率判在放的播放器带 rate-playing")
    expectEqual(NPC.snapshotServerRequest(bundleID: "a b", ratePlaying: false) == nil
                && NPC.snapshotServerRequest(bundleID: "", ratePlaying: false) == nil, true,
                "常驻 helper: 带空白或空的 bundle id 走起子进程")
    let probeSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("LyrimuseCore/Local/NowPlayingClientsProbe.swift"), encoding: .utf8)) ?? ""
    expectEqual(sourceHas(probeSource, ".flatMap({ snapshotServer.request($0, timeout: timeout) }) ?? ProcessRunner.run(\"/usr/bin/perl\", arguments, timeout: timeout),"), true,
                "常驻 helper(契约): 单问那一份先问常驻进程,用不上再起 perl")
    expectEqual(sourceBytes(probeSource, contain: "recycleAfterRequests: snapshotServerRecycleAfterRequests, idleStop: snapshotServerIdleStop,"),
                true, "常驻 helper(契约): 常驻 helper 闲置就关")
    expectEqual(NPC.snapshotServerIdleStop > MediaControlClient.pausedFocusSlowScanInterval, true,
                "常驻 helper: 闲置阈值比扫全部会话的最慢节拍长,问着时不反复关了又起")
    let installedHelper = "/Applications/Lyrimuse.app/Contents/Resources/nowplaying-clients/libnowplaying-clients.dylib"
    if FileManager.default.isReadableFile(atPath: installedHelper) {
        let npc = PersistentScriptServer(label: "selftest npc", endMarker: "__LYRIMUSE_SCRIPT_END__", recycleAfterRequests: 10,
                    launch: { .init(executable: "/usr/bin/perl", arguments: ["-e", NPC.snapshotServerScript, installedHelper]) })
        let none = npc.request("com.example.selftest.none", timeout: 5)
        expectEqual(text(none?.stdout)?.trimmingCharacters(in: .whitespacesAndNewlines) == "null" && none?.succeeded == true,
                    true, "常驻 helper: 真跑脚本,没在报的 App 答 null")
        npc.stop()
    }

    let dying = server(recycle: 100)
    expectEqual(dying.request("die", timeout: 5) == nil && dying.launchCount == 1, true,
                "常驻脚本: 半路退出这次交 nil(调用方退回起子进程)")
    expectEqual(dying.request("die", timeout: 5) == nil && dying.launchCount == 2, true, "常驻脚本: 下一次重开")
    expectEqual(dying.request("ok", timeout: 5) == nil && dying.launchCount == 2, true,
                "常驻脚本: 连着失败到上限就停用,停用期间不起进程")

    // 真的 JXA:不认的请求名回空串;关掉 stdin 之后必须自己退出(判 EOF 写错会空转占满一个核)。
    // 退出后可能还没被收尸,ps 读到 Z 也算退出了。
    func exited(_ pid: Int32) -> Bool {
        guard let r = ProcessRunner.run("/bin/ps", ["-o", "stat=", "-p", String(pid)], timeout: 5) else { return false }
        let stat = r.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        return stat.isEmpty || stat.hasPrefix("Z")
    }
    let jxa = PersistentScriptServer(label: "selftest jxa", endMarker: "__LYRIMUSE_SCRIPT_END__", recycleAfterRequests: 100,
                launch: { .init(executable: "/usr/bin/osascript",
                                arguments: ["-l", "JavaScript", "-e", MediaControlClient.appleScriptServerScript]) })
    let unknown = jxa.request("selftest-no-such-player", timeout: 10)
    expectEqual(unknown?.status == 0 && unknown?.stdout.isEmpty == true, true, "常驻 osascript: 不认的请求名回空串")
    if let pid = jxa.currentPID {
        jxa.stop()
        let deadline = Date().addingTimeInterval(1.5)
        while !exited(pid), Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        expectEqual(exited(pid), true, "常驻 osascript: stdin 关掉后自己退出")
    } else {
        expectEqual(true, false, "常驻 osascript: 起得来")
    }

    // 读数脚本按进程号找播放器(不发 Apple Event,免得要自动化授权):没在跑回 notRunning、不往下走;在跑的拿得到进程号。
    func runJXA(_ body: String) -> String? {
        ProcessRunner.run("/usr/bin/osascript", ["-l", "JavaScript", "-e", "(() => {\n\(body)\n})()"], timeout: 10)
            .map { $0.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    expectEqual(runJXA(JXARunningApp.attach("X", bundleID: "me.yudaotor.selftest.not-installed", notRunning: "\"absent\"")
                       + "\nreturn \"reached\";"), "absent", "按进程号找播放器: 没在跑回 notRunning,不往下走")
    expectEqual(runJXA(JXARunningApp.attach("D", bundleID: "com.apple.dock", notRunning: "\"absent\"")
                       + "\nreturn String(Number(DRunning.objectAtIndex(0).processIdentifier) > 0);"), "true",
                "按进程号找播放器: 在跑的拿得到进程号")
    expectEqual(sourceHas(JXARunningApp.attach("K", player: .kaset, notRunning: "\"\""),
                          "runningApplicationsWithBundleIdentifier(\"com.sertacozercan.Kaset\")"), true,
                "按进程号找播放器: 按那家的 bundle id 找")
    let attachKaset = JXARunningApp.attach("K", player: .kaset, notRunning: "\"\"")
    expectEqual(sourceHas(attachKaset, "const K = Application(Number(KRunning.objectAtIndex(0).processIdentifier));")
                && !sourceHas(attachKaset, "Application(\""), true, "按进程号找播放器: 按进程号建对象,不按名字")
    expectEqual(sourceHas(JXARunningApp.attach("K", player: .kaset, notRunning: "\"\""),
                          "if (!globalThis.lyrimuseAppKit) { ObjC.import('AppKit');"), true,
                "按进程号找播放器: AppKit 同一个 osascript 里只 import 一次(每次约 90 毫秒)")
    // 每拍都跑的读数一条事件都不经 JXA 的 `Application`:那种连着发几条、播放器在中间退出就会被重新启动(02 章决策 424)。
    expectEqual([MediaControlClient.appleScriptServerScript, SwinsianPlayerInfo.tickScript, PlayerQueryServer.kasetQueueScript]
                    .map { $0.contains("Application(") && !$0.contains("NSRunningApplication") || $0.contains("Application(Number(") }, [false, false, false],
                "按进程号发: 常驻读数、Swinsian 盯跳变、代问 Kaset 队列都不用 JXA 的 Application")
    expectEqual(["Music", "S", "V", "K"].allSatisfy { MediaControlClient.appleScriptServerScript.contains("const \($0) = lyrimuseReader(Number(\($0)Running") }, true,
                "按进程号发: 常驻脚本里几家播放器都用 lyrimuseReader")
    // 真跑:进程已经没了只抛错,不崩(取 `Ref()` 接到的 NSError 会让 osascript 段错误)。
    let gone = Process()
    gone.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try? gone.run()
    gone.waitUntilExit()
    expectEqual(runJXA("ObjC.import('Foundation');\n" + JXARunningApp.readerFunction + """

        const X = lyrimuseReader(\(gone.processIdentifier), { version: ['vers'], track: { code: 'pTrk', of: { name: ['pnam'] } }, ask: { command: 'Kastinfo' } });
        return [X.version, X.track.name, X.track.exists, X.ask, X.version].map(f => { try { return String(f()); } catch (e) { return e.errorNumber; } }).join(' ');
        """), "-600 -600 -600 -600 -600", "按进程号发: 进程没了每条都只抛错")
    let kasetQueueCompile = ProcessRunner.run("/usr/bin/osacompile", ["-l", "JavaScript", "-o",
        NSTemporaryDirectory() + "lyrimuse-selftest-\(getpid()).scpt", "-e", PlayerQueryServer.kasetQueueScript], timeout: 10)
    try? FileManager.default.removeItem(atPath: NSTemporaryDirectory() + "lyrimuse-selftest-\(getpid()).scpt")
    expectEqual(kasetQueueCompile?.succeeded, true, "按进程号找播放器: 代问 Kaset 队列的脚本编得过")
    // 按名字找(`Application("…")`)在判完在跑、发事件之前播放器退掉会把它重新启动,源码里一处都不许有。
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var byName: [String] = []
        for dir in ["lyrimuse", "LyrimuseCore"] {
            let root = sources.appendingPathComponent(dir)
            guard let walker = FileManager.default.enumerator(atPath: root.path) else { continue }
            for case let rel as String in walker where rel.hasSuffix(".swift") && !rel.hasSuffix("JXARunningApp.swift") {
                guard let text = try? String(contentsOfFile: root.appendingPathComponent(rel).path, encoding: .utf8) else { continue }
                if sourceBytes(text, contain: "Application(\"") { byName.append("\(dir)/\(rel)") }
            }
        }
        expectEqual(byName, [], "按进程号找播放器: JXA 不按名字找播放器")
    }

    // perl 那份脚本至少要编得过(真加载适配框架要打包后的 App,不在这里跑)。
    let syntax = ProcessRunner.run("/usr/bin/perl", ["-c", "-e", MediaControlClient.getServerScript],
                                   timeout: 10, captureStderr: true)
    expectEqual(syntax?.succeeded == true && syntax?.stderrText.contains("syntax OK") == true, true,
                "常驻取数: perl 脚本编得过")
    let helper = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("native/nowplaying-clients/nowplaying-clients.m"), encoding: .utf8)) ?? ""
    expectEqual(sourceHas(helper, "void adapter_get_pooled(void *my_perl, void *cv)")
                    && MediaControlClient.getServerScript.contains("dl_find_symbol($library, 'adapter_get_pooled')"), true,
                "常驻取数: 适配器经带释放池的那一层调,两边的函数名对得上")

    // 接线:轮询快照、电台探测走 runGet;三家播放器的快照脚本走 runPlayerScript。
    let client = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift"), encoding: .utf8)) ?? ""
    for needle in ["runGet([\"--now\", \"--no-artwork\", \"--micros\"], binaryPath: binaryPath, timeout: timeout)",
                   "runGet([\"--now\", \"--no-artwork\"], binaryPath: binaryPath, timeout: snapshotTimeout)",
                   "runPlayerScript(\"music\", source: script)",
                   "runPlayerScript(\"spotify\", source: spotifyScript)",
                   "runPlayerScript(\"kaset\", source: kasetScript)"] {
        expectEqual(sourceBytes(client, contain: needle), true, "常驻脚本接线: \(needle)")
    }
}

// ---- 网页探针只认放着这一首的标签页 ----
//
// 真机复现(Safari):另一个窗口的 YouTube Music 页暂停在一段广告上,普通 www.youtube.com 视频
// 「Blender - Big Buck Bunny 60fps 4K」被当成歌收下(专辑名补成那一页的),角标显示「YouTube Music」。
// 探针 JS 原来只判广告标志、不看页面放的是哪首;只剩暂停页时模板把暂停页的读数交回去。
// 下面在 JavaScriptCore 里跑真正注入的那段 JS,页面 DOM 用桩对象。

/// 带状态的播放条桩:`queue.shuffle()`(有 `hasQueue` 时)或随机键翻转 `shuffle-on`,循环键按「关 → 全部 → 单曲」转。
/// 跑一段注入脚本,回 (输出, 跑完的随机开关, 跑完的 repeat-mode)。
private func runModeJS(_ js: String, title: String, shuffleOn: Bool, repeatMode: String, hasQueue: Bool) -> (String?, Bool, String) {
    guard let ctx = JSContext() else { return (nil, shuffleOn, repeatMode) }
    ctx.setObject(title, forKeyedSubscript: "__MT" as NSString)
    ctx.setObject(shuffleOn, forKeyedSubscript: "__SH" as NSString)
    ctx.setObject(repeatMode, forKeyedSubscript: "__RM" as NSString)
    ctx.setObject(hasQueue, forKeyedSubscript: "__HQ" as NSString)
    ctx.evaluateScript("""
    var __state = { shuffle: __SH, repeat: __RM };
    var __order = ['NONE', 'ALL', 'ONE'];
    var __video = { paused: false };
    var __bar = {
      getAttribute: function(n) {
        if (n === 'repeat-mode') return __state.repeat;
        if (n === 'shuffle-on') return __state.shuffle ? '' : null;
        return null;
      },
      querySelector: function(q) {
        if (q === 'yt-icon-button.repeat') return { click: function() { __state.repeat = __order[(__order.indexOf(__state.repeat) + 1) % 3]; } };
        if (q === 'yt-icon-button.shuffle') return { click: function() { __state.shuffle = !__state.shuffle; } };
        return null;
      }
    };
    if (__HQ) __bar.queue = { shuffle: function() { __state.shuffle = !__state.shuffle; } };
    var ytcfg = {};
    var navigator = { mediaSession: { metadata: { title: __MT } } };
    var document = {
      title: '',
      querySelector: function(q) {
        if (q === 'ytmusic-player-bar') return __bar;
        if (q === 'video') return __video;
        return null;
      },
      querySelectorAll: function(q) { return []; }
    };
    """)
    let out = ctx.evaluateScript(js)?.toString()
    let shuffle = ctx.evaluateScript("__state.shuffle")?.toBool() ?? shuffleOn
    let rep = ctx.evaluateScript("__state.repeat")?.toString() ?? repeatMode
    return (out, shuffle, rep)
}

/// 桩页面:`#movie_player` / `ytmusic-player-bar` 两个元素,`video` 暂停与否、mediaSession 标题、document.title 可调。
/// 两个桩都是 Safari 那种主环境(看得见页面的 `ytcfg`);隔离环境的读写在 `PageWorldReadTests`。
private func runPageJS(_ js: String, mediaTitle: String?, documentTitle: String, paused: Bool) -> String? {
    guard let ctx = JSContext() else { return nil }
    ctx.setObject(mediaTitle.map { $0 as Any } ?? NSNull(), forKeyedSubscript: "__MT" as NSString)
    ctx.setObject(documentTitle, forKeyedSubscript: "__DT" as NSString)
    ctx.setObject(paused, forKeyedSubscript: "__PAUSED" as NSString)
    ctx.evaluateScript("""
    var __video = { paused: __PAUSED };
    var __player = { className: 'html5-video-player', querySelector: function(q) { return q === 'video' ? __video : null; } };
    var __bar = {
      getAttribute: function(n) { return n === 'repeat-mode' ? 'ALL' : null; },
      querySelector: function(q) {
        if (q === 'ytmusic-like-button-renderer') {
          return { getAttribute: function(n) { return n === 'like-status' ? 'LIKE' : null; },
                   querySelector: function(q2) { return q2 === '#button-shape-like button' ? { click: function() {} } : null; } };
        }
        return null;
      }
    };
    var ytcfg = {};
    var navigator = { mediaSession: { metadata: __MT === null ? null : { title: __MT } } };
    var document = {
      title: __DT,
      querySelector: function(q) {
        if (q === '#movie_player') return __player;
        if (q === 'ytmusic-player-bar') return __bar;
        if (q === 'video') return __video;
        if (q === '#volume-slider') return { value: 40, dispatchEvent: function() {} };
        return null;
      },
      querySelectorAll: function(q) { return []; }
    };
    """)
    return ctx.evaluateScript(js)?.toString()
}

// ---- Spotify 网页版位置探针:页面播放器状态给出的精确读数与曲目 ID ----
// 在 JavaScriptCore 里跑真正注入的那段 JS(`filledSiteScript`),页面 DOM 和 React 组件树上的 `playerAPI` 用桩对象。

private struct SpotifyWebPageStub {
    var positionText = "0:45"
    var durationText = "3:35"
    var documentTitle = "Song " + "\u{2022}" + " Artist"
    var hasPlayerAPI = true
    var statePositionMs = 45_300.0
    var stateAgeMs = 200.0
    var stateDurationMs = 215_000.0
    var stateIsPaused = false
    var stateSpeed = 1.0
    var uri = "spotify:track:4uLU6hMCjMI75M1A2tKUQC"
}

private func runSpotifyWebProbeJS(_ js: String, _ page: SpotifyWebPageStub) -> String? {
    guard let ctx = JSContext() else { return nil }
    ctx.setObject(page.positionText, forKeyedSubscript: "__POS" as NSString)
    ctx.setObject(page.durationText, forKeyedSubscript: "__DUR" as NSString)
    ctx.setObject(page.documentTitle, forKeyedSubscript: "__DT" as NSString)
    ctx.setObject(page.hasPlayerAPI, forKeyedSubscript: "__HAS_API" as NSString)
    ctx.setObject(page.statePositionMs, forKeyedSubscript: "__SPOS" as NSString)
    ctx.setObject(page.stateAgeMs, forKeyedSubscript: "__SAGE" as NSString)
    ctx.setObject(page.stateDurationMs, forKeyedSubscript: "__SDUR" as NSString)
    ctx.setObject(page.stateIsPaused, forKeyedSubscript: "__SPAUSED" as NSString)
    ctx.setObject(page.stateSpeed, forKeyedSubscript: "__SSPEED" as NSString)
    ctx.setObject(page.uri, forKeyedSubscript: "__URI" as NSString)
    ctx.evaluateScript("""
    var __api = { getState: function() {
      return { isPaused: __SPAUSED, isBuffering: false, positionAsOfTimestamp: __SPOS, timestamp: Date.now() - __SAGE,
               duration: __SDUR, speed: __SSPEED, item: { uri: __URI } };
    } };
    var __fiber = { memoizedProps: { children: null }, return: { memoizedProps: __HAS_API ? { playerAPI: __api } : {}, return: null } };
    var __widget = { __reactFiber$stub: __fiber };
    var document = {
      title: __DT,
      querySelector: function(q) {
        if (q === '[data-testid=playback-position]') return { textContent: __POS };
        if (q === '[data-testid=playback-duration]') return { textContent: __DUR };
        if (String(q).split(',').some(function(p) { return p.trim() === '[data-testid=now-playing-widget]'; })) return __widget;
        return null;
      }
    };
    """)
    return ctx.evaluateScript(js)?.toString()
}

@MainActor
private func spotifyWebProbeScriptTests() {
    guard let js = BrowserPositionProbe.filledSiteScript(platformID: "spotifyWeb", expectedDuration: 215.4) else {
        expectEqual(true, false, "Spotify 网页版探针: 站点规则里没有 spotifyWeb")
        return
    }
    expectEqual(js.contains("\""), false, "Spotify 网页版探针: 脚本要拼进 AppleScript 字符串,不许有双引号")
    expectEqual(["__EXPECT__", "__TOL__", "__CT_SLACK__", "__SP_SLACK__"].contains { js.contains($0) }, false,
                "Spotify 网页版探针: 占位符都填掉了")
    func read(_ page: SpotifyWebPageStub) -> BrowserPositionProbe.Reading? {
        runSpotifyWebProbeJS(js, page).flatMap { BrowserPositionProbe.parseReading(fromPageOutput: $0) }
    }

    let beforeRead = Date()
    let playing = read(SpotifyWebPageStub())
    let afterRead = Date()
    expectEqual(playing?.seconds, 45, "Spotify 网页版探针: 整秒文字照旧交出")
    expectEqual(playing.flatMap { $0.precise.map { abs($0.seconds - 45.5) < 0.1 } }, true,
                "Spotify 网页版探针: 播放器状态外推出毫秒位置(45.3 秒 + 状态过去的 0.2 秒)")
    // 读数时刻是 JS 的 Date.now() 整毫秒,比读之前那一刻最多早 1 毫秒。
    expectEqual(playing.flatMap { $0.precise.map { $0.readAt >= beforeRead.addingTimeInterval(-0.002) && $0.readAt <= afterRead } }, true,
                "Spotify 网页版探针: 精确读数带读它那一刻的墙钟")
    expectEqual(playing?.spotifyTrackID, "4uLU6hMCjMI75M1A2tKUQC", "Spotify 网页版探针: 交出曲目 ID")

    var backgroundTab = SpotifyWebPageStub()
    backgroundTab.statePositionMs = 48_300
    expectEqual(read(backgroundTab).flatMap { $0.precise.map { abs($0.seconds - 48.5) < 0.1 } }, true,
                "Spotify 网页版探针: 后台标签页文字落后 3.5 秒,精确读数照样交出")

    var stale = SpotifyWebPageStub()
    stale.statePositionMs = 120_000
    expectEqual(read(stale)?.precise, nil, "Spotify 网页版探针: 状态跟页面文字对不上(上一次会话留下的)不交精确读数")
    expectEqual(read(stale)?.spotifyTrackID, nil, "Spotify 网页版探针: 对不上时也不交曲目 ID")
    expectEqual(read(stale)?.seconds, 45, "Spotify 网页版探针: 对不上时退回整秒读数")

    var behind = SpotifyWebPageStub()
    behind.statePositionMs = 44_000
    expectEqual(read(behind)?.precise, nil, "Spotify 网页版探针: 状态比页面文字还落后,不是同一个钟")

    var otherSong = SpotifyWebPageStub()
    otherSong.stateDurationMs = 300_000
    expectEqual(read(otherSong)?.precise, nil, "Spotify 网页版探针: 状态里的时长跟这首对不上")
    expectEqual(read(otherSong)?.spotifyTrackID, nil, "Spotify 网页版探针: 时长对不上不交曲目 ID")

    var statePaused = SpotifyWebPageStub()
    statePaused.stateIsPaused = true
    expectEqual(read(statePaused)?.precise, nil, "Spotify 网页版探针: 播放器状态说暂停就不外推")

    var stalled = SpotifyWebPageStub()
    stalled.stateSpeed = 0
    expectEqual(read(stalled)?.precise, nil, "Spotify 网页版探针: 状态说在播但 speed 是 0(音频没起来),不外推")

    var episode = SpotifyWebPageStub()
    episode.uri = "spotify:episode:4uLU6hMCjMI75M1A2tKUQC"
    expectEqual(read(episode)?.precise != nil, true, "Spotify 网页版探针: 播客单集照样有精确读数")
    expectEqual(read(episode)?.spotifyTrackID, nil, "Spotify 网页版探针: 播客单集不是曲目,不交 ID")

    var noAPI = SpotifyWebPageStub()
    noAPI.hasPlayerAPI = false
    let fallback = read(noAPI)
    expectEqual(fallback?.seconds == 45 && fallback?.precise == nil && fallback?.spotifyTrackID == nil, true,
                "Spotify 网页版探针: 找不到播放器接口时退回只有整秒文字")

    var pausedPage = SpotifyWebPageStub()
    pausedPage.documentTitle = "Spotify - Web Player: Music for everyone"
    expectEqual(runSpotifyWebProbeJS(js, pausedPage)?.contains("|1|"), true, "Spotify 网页版探针: 标题没有分隔符判暂停")
    expectEqual(read(pausedPage) == nil, true, "Spotify 网页版探针: 暂停的页面整条不采信")

    expectEqual(BrowserPositionProbe.parseReading(fromPageOutput: "45|0||@45.5,1790000000000|spotify:track:short")?.spotifyTrackID, nil,
                "Spotify 网页版探针: ID 不是 22 位 base62 就不认")
    expectEqual(BrowserPositionProbe.parseReading(fromPageOutput: "57|0|||#e-ORhEE9VVg,MUSIC_VIDEO_TYPE_OMV")?.spotifyTrackID, nil,
                "Spotify 网页版探针: YouTube Music 的第五段不当成曲目 ID")
}

@MainActor
private func webProbeTitleGuardTests() {
    let song = "Already Gone"
    let video = "Blender - Big Buck Bunny 60fps 4K"

    // 契约:模板仍不含双引号 / 反斜杠,填过的那份也一样(标题按 UTF-16 码元写成 String.fromCharCode)。
    let filled = YouTubeMusicAdProbe.probeJS(title: "Live at \"Budokan\" \\ 'x' | y", playing: true)
    expectEqual(filled.contains("\""), false, "标题核对: 填进标题之后 JS 里仍没有双引号")
    expectEqual(filled.contains("\\"), false, "标题核对: 填进标题之后 JS 里仍没有反斜杠")
    expectEqual(YouTubeMusicAdProbe.probeJS.contains("__TITLEGUARD__") && YouTubeMusicAdProbe.probeJS.contains("__PLAYING__"), true,
                "标题核对: 探针模板留着标题核对和在不在放两个占位")
    expectEqual(filled.contains("__"), false, "标题核对: 注入的那份占位都填上了")
    expectEqual(YouTubeMusicAdProbe.jsString(""), "''", "标题核对: 空标题写成空串")

    // ① 探针:页面放的就是这一首 → 照常读数;放的是别的(普通视频那次)→ NOTFOUND,模板接着找、找不到就按没有 YT Music 页处理。
    expectEqual(runPageJS(YouTubeMusicAdProbe.probeJS(title: song, playing: true), mediaTitle: song, documentTitle: "\(song) | YouTube Music",
                          paused: false), "0|0|0||", "标题核对: 页面上放的就是这一首 → 照常读数")
    let mismatch = runPageJS(YouTubeMusicAdProbe.probeJS(title: video, playing: true), mediaTitle: "Liese 全新登場",
                             documentTitle: "YouTube Music", paused: true)
    expectEqual(mismatch, "NOTFOUND", "标题核对: 另一页暂停在广告上、快照是普通视频 → 这一页不答(真机复现那次)")
    expectEqual(YouTubeMusicAdProbe.parse(mismatch ?? ""), nil, "标题核对: 不答就没有读数,广告闸 fail-closed 拒掉普通视频")
    expectEqual(YouTubeMusicAdProbe.isNotFound(mismatch ?? ""), true, "标题核对: 不答按 NOTFOUND 记,30 秒内同一条不再遍历标签页(决策 53)")
    expectEqual(runPageJS(YouTubeMusicAdProbe.probeJS(title: song, playing: true), mediaTitle: " already gone ", documentTitle: "",
                          paused: false), "0|0|0||", "标题核对: 首尾空白、大小写不论")
    expectEqual(runPageJS(YouTubeMusicAdProbe.probeJS(title: song, playing: true), mediaTitle: nil, documentTitle: "\(song) | YouTube Music",
                          paused: false), "0|0|0||", "标题核对: 没有 mediaSession 时退回 document.title 去掉「 | YouTube Music」")
    expectEqual(runPageJS(YouTubeMusicAdProbe.probeJS(title: song, playing: true), mediaTitle: nil, documentTitle: "\(song) - YouTube Music",
                          paused: false), "0|0|0||", "标题核对: 「 - YouTube Music」后缀同样去掉")
    expectEqual(runPageJS(YouTubeMusicAdProbe.probeJS(title: "YouTube Music", playing: true), mediaTitle: nil, documentTitle: "YouTube Music",
                          paused: false), "NOTFOUND", "标题核对: 只有裸的「YouTube Music」标题当拿不到,不拿它去配")
    expectEqual(runPageJS(YouTubeMusicAdProbe.probeJS(title: "", playing: true), mediaTitle: song, documentTitle: "", paused: false),
                "NOTFOUND", "标题核对: 快照没有标题 → 不答")

    // ② 暂停页:快照在放时暂停着的那一页不算(交回 STALE,parse 不认、不进缓存);快照也暂停着时照常交回(「暂停中」)。
    let stale = runPageJS(YouTubeMusicAdProbe.probeJS(title: song, playing: true), mediaTitle: song, documentTitle: "", paused: true)
    expectEqual(stale, "PAUSED:STALE", "暂停页: 快照在放、这一页暂停着 → 只给一个认不出的备选")
    expectEqual(YouTubeMusicAdProbe.parse("STALE"), nil, "暂停页: 模板交回的 STALE 解不出读数,不拿它判广告、补专辑")
    expectEqual(YouTubeMusicAdProbe.isNotFound("STALE"), false, "暂停页: STALE 不按 NOTFOUND 记(走失败退避,用户刚按暂停那一拍很快会再探)")
    expectEqual(runPageJS(YouTubeMusicAdProbe.probeJS(title: song, playing: false), mediaTitle: song, documentTitle: "", paused: true),
                "PAUSED:0|0|0||", "暂停页: 快照也暂停着 → 照常交回读数,「暂停中」不被当成没探到")

    // ③ 网页版控制:读写都只认放着这一首的页面。
    expectEqual(Y.target(reportedBundleID: "com.apple.Safari", webPlatformID: "youtubeMusic", title: "  ",
                         isPaired: { _ in true }) == nil, true, "网页版: 没有标题可比就不走这里")
    expectEqual(Y.target(reportedBundleID: "com.apple.Safari", webPlatformID: "youtubeMusic", title: video,
                         isPaired: { _ in true })?.title, video, "网页版: 目标带上当前这一首的标题")
    expectEqual(runPageJS(Y.readJS(title: video), mediaTitle: "Liese 全新登場", documentTitle: "", paused: true),
                "NOTFOUND", "网页版: 放的是普通视频、YT Music 页暂停在别的东西上 → 读不到,键不显示")
    expectEqual(runPageJS(Y.readJS(title: song), mediaTitle: song, documentTitle: "", paused: false),
                "STATE:ALL|LIKE|40|0", "网页版: 页面放着这一首 → 照常读回")
    for force in [false, true] {
        expectEqual(runPageJS(Y.setLikeJS(liked: true, title: video, force: force), mediaTitle: "Liese 全新登場",
                              documentTitle: "", paused: true), "NOTFOUND",
                    "网页版: 标题对不上不写赞(force=\(force),原来第二轮会直接写第一个暂停页)")
        expectEqual(runPageJS(Y.setVolumeJS(30, title: video, force: force), mediaTitle: "Liese 全新登場",
                              documentTitle: "", paused: true), "NOTFOUND",
                    "网页版: 标题对不上不写音量(force=\(force))")
        expectEqual(runPageJS(Y.setModeJS(.repeatOne, title: video, force: force), mediaTitle: "Liese 全新登場",
                              documentTitle: "", paused: true), "NOTFOUND",
                    "网页版: 标题对不上不切随机和循环(force=\(force))")
    }
    expectEqual(runPageJS(Y.setLikeJS(liked: true, title: song, force: true), mediaTitle: song, documentTitle: "", paused: true),
                "SET:LIKE", "网页版: 暂停着、放的就是这一首 → 第二轮照常写(暂停时也能点赞)")
    expectEqual(runPageJS(Y.setLikeJS(liked: true, title: song, force: false), mediaTitle: song, documentTitle: "", paused: true),
                "PAUSED:SKIP", "网页版: 第一轮暂停页不动")

    // ④ 网页版随机与循环:在带状态的播放条桩上真跑 setModeJS,看跑完的随机开关和循环档(规则同 Kaset)。
    func mode(_ m: MusicPlaybackController.MusicPlaybackMode, shuffle: Bool, repeat r: String, queue: Bool = true) -> String {
        let (out, s, rr) = runModeJS(Y.setModeJS(m, title: song, force: true), title: song, shuffleOn: shuffle, repeatMode: r, hasQueue: queue)
        return "\(out ?? "nil")|\(s)|\(rr)"
    }
    expectEqual(mode(.shuffle, shuffle: false, repeat: "NONE"), "SET:NONE|true|NONE", "网页版随机: 开随机")
    expectEqual(mode(.shuffle, shuffle: false, repeat: "NONE", queue: false), "SET:NONE|true|NONE", "网页版随机: 没有 queue.shuffle 时点随机键")
    expectEqual(mode(.shuffle, shuffle: false, repeat: "ONE"), "SET:NONE|true|NONE", "网页版随机: 开随机时关掉单曲循环")
    expectEqual(mode(.shuffle, shuffle: true, repeat: "ALL"), "SET:ALL|true|ALL", "网页版随机: 已经开着不再切(切换会关掉)")
    expectEqual(mode(.list, shuffle: true, repeat: "ALL"), "SET:ALL|false|ALL", "网页版随机: 关随机时列表循环留着")
    expectEqual(mode(.repeatOne, shuffle: true, repeat: "NONE"), "SET:ONE|false|ONE", "网页版随机: 开单曲循环时关掉随机(互斥)")
    expectEqual(mode(.repeatAll, shuffle: false, repeat: "ONE"), "SET:ALL|false|ALL", "网页版随机: 单曲到列表循环绕一圈")
    expectEqual(mode(.list, shuffle: false, repeat: "ONE"), "SET:NONE|false|NONE", "网页版随机: 单曲循环回到顺序")
}

/// Arc 的 `execute javascript` 把返回值按 JSON 编码交回(外面一对引号,控制字符、`<`、换行、反斜杠写成转义),02 章决策 291。
private func arcJSONOutputTests() {
    let D: (String) -> String = BrowserTabProbeScript.decodedOutput
    let us = "\u{1f}", rs = "\u{1e}"
    // osascript 原样打出的 Arc 输出(实测形状:大写十六进制的 \u001F、<)。
    let arcQueue = #""0\u001FNever Gonna Give You Up\u001FRick Astley\u001F\u001F3:34\u001FdQw4w9WgXcQ\u001FMUSIC_VIDEO_TYPE_OMV\u001E1\u001FA < B\u001FX\u001FAlbum\u001F3:41\u001FVBssFzSx6sI\u001FMUSIC_VIDEO_TYPE_ATV""# + "\n"
    expectEqual(D(arcQueue), ["0", "Never Gonna Give You Up", "Rick Astley", "", "3:34", "dQw4w9WgXcQ", "MUSIC_VIDEO_TYPE_OMV"].joined(separator: us)
                + rs + ["1", "A < B", "X", "Album", "3:41", "VBssFzSx6sI", "MUSIC_VIDEO_TYPE_ATV"].joined(separator: us),
                "Arc 输出: 解开 JSON 转义(分隔符、<)")
    let queue = PlayerQueryTracks.youTubeMusicQueue(D(arcQueue))
    expectEqual(queue.tracks.map(\.title), ["Never Gonna Give You Up", "A < B"], "Arc 输出: 队列解得出两首")
    expectEqual(queue.tracks.map(\.selected), [nil, true], "Arc 输出: 当前那首认得出")
    expectEqual(D(#""line\nnext \\ \"q\" \u2028""#), "line\nnext \\ \"q\" \u{2028}", "Arc 输出: 换行、反斜杠、引号、U+2028 还原")
    expectEqual(YouTubeMusicWebControls.parseRead(D(#""STATE:ALL|LIKE|37.6|0""#))?.liked, true, "Arc 输出: 网页版读回解得出赞")
    expectEqual(YouTubeMusicWebControls.parseSet(D(#""SET:LIKE""#)), .set("LIKE"), "Arc 输出: 网页版写入回执解得出")
    expectEqual(YouTubeMusicWebControls.parseSet(D(#""SKIP""#)), .skipped, "Arc 输出: 只剩暂停页的 SKIP 解得出")
    // 别的浏览器原样交回:不是一个完整 JSON 字符串的一律不动。
    let raw = ["0", "T", "A", "", "3:00", "v", ""].joined(separator: us) + "\n"
    expectEqual(D(raw), raw, "原样输出: Chrome / Safari 的不动")
    expectEqual(D("2\n"), "2\n", "原样输出: 数字不动")
    expectEqual(D("\"Heroes\"" + us + "David Bowie\"\n"), "\"Heroes\"" + us + "David Bowie\"\n", "原样输出: 首尾是引号但不是 JSON 的不动")
    expectEqual(D("\"a" + us + "b\""), "\"a" + us + "b\"", "原样输出: 引号里有未转义的控制字符(不是 JSON)不动")
    expectEqual(D("\"\""), "", "Arc 输出: 空字符串")
    expectEqual(D("\"" + String(#"PAUSED:STATE:NONE|LIKE|40|0""#.dropFirst(7))), "STATE:NONE|LIKE|40|0",
                "Arc 输出: 模板去掉前缀、补回引号后解得开")
    let probeScriptSource = (try? String(contentsOfFile: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/BrowserTabProbeScript.swift").path,
                                          encoding: .utf8)) ?? ""
    expectEqual(sourceHas(probeScriptSource, "if case .found(let raw) = out { return .found(decodedOutput(raw, bundleID: bundleID)) }"), true,
                "Arc 输出: 交回前按浏览器解开")
    // 只有 Arc 一系解 JSON:别的浏览器整段包在引号里的原样字符串(标题 "Heroes")保留引号。
    let arc = BrowserTabFocus.arcBundleID
    let quoted = "\"Heroes\"\n"
    expectEqual(BrowserTabProbeScript.decodedOutput(quoted, bundleID: "com.google.Chrome"), quoted, "原样输出: Chrome 整段带引号的不解")
    expectEqual(BrowserTabProbeScript.decodedOutput(quoted, bundleID: "com.apple.Safari"), quoted, "原样输出: Safari 整段带引号的不解")
    expectEqual(BrowserTabProbeScript.decodedOutput(#""\"Heroes\"""#, bundleID: arc), "\"Heroes\"", "Arc 输出: 按浏览器解开")
    expectEqual(BrowserPositionProbe.parseIdentifyOutput("youtubeMusic:" + quoted, bundleID: "com.google.Chrome").map(\.title),
                ["\"Heroes\""], "原样输出: Chrome 标签页标题的引号保留")
    // 标签页标题、进度读数。
    expectEqual(BrowserPositionProbe.parseIdentifyOutput("youtubeMusic:\"A \\u003C B \\\"x\\\"\"\nspotifyWeb:\"\"\n", bundleID: arc).map(\.title),
                ["A < B \"x\""], "Arc 输出: 标签页标题解开、空标题丢掉")
    expectEqual(BrowserPositionProbe.parseReading(fromPageOutput: "\"12.5|0\"\n")?.seconds, 12.5, "Arc 输出: 进度读数照常")
}
