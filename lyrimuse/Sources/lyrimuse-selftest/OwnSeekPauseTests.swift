import Foundation
import LyrimuseCore

private typealias L = LocalPlaybackSource
private typealias MC = MediaControlClient

private struct FocusReturnPauseCase { let name, bundle: String; let lastEl: Double; let lastTs: Int64; let pauseEl: Double; let pauseTs: Int64; let arrived: Int64; let before: Int }

// ---- 同类位置毛病:交回焦点后补来的暂停帧、Lyrimuse 自己跳转后的跳转帧 ----
// 数字取自逐家真机实测(02 章决策 363、364)。
@MainActor
func runOwnSeekPauseTests() {
    let netease = PlaybackPlayer.netease.bundleIdentifier, soda = PlaybackPlayer.soda.bundleIdentifier
    let kugouMac = PlaybackPlayer.kugou.bundleIdentifier, qq = PlaybackPlayer.qqMusic.bundleIdentifier
    let spotify = PlaybackPlayer.spotify.bundleIdentifier, appleMusic = PlaybackPlayer.appleMusic.bundleIdentifier

    // ---- A:别家占着焦点时暂停,交回焦点才补来暂停帧,暂停时刻取暂停帧的时间戳(录到的原始微秒值) ----
    do {
        func us(_ micros: Int64) -> Date { Date(timeIntervalSince1970: Double(micros) / 1_000_000) }
        // before = 修前按到达时刻外推出的停住位置(毫秒),复现原来多走的那一段。
        let cases = [
            FocusReturnPauseCase(name: "网易云 neA2", bundle: netease, lastEl: 63.896349, lastTs: 1_797_521_810_257_008,
                 pauseEl: 77.642562, pauseTs: 1_797_521_824_539_908, arrived: 1_797_521_829_502_000, before: 83_141),
            FocusReturnPauseCase(name: "汽水 sodaA2", bundle: soda, lastEl: 49.644263, lastTs: 1_797_523_833_813_840,
                 pauseEl: 70.873107, pauseTs: 1_797_523_855_049_825, arrived: 1_797_523_862_040_000, before: 77_870),
            FocusReturnPauseCase(name: "酷狗 Mac 版 kgmA2", bundle: kugouMac, lastEl: 30.79, lastTs: 1_797_524_368_516_499,
                 pauseEl: 45.682, pauseTs: 1_797_524_383_443_070, arrived: 1_797_524_390_526_000, before: 52_800),
        ]
        for c in cases {
            // 上一拍在放的读数:最后一份在放的帧外推到 1 秒后那一次轮询。
            let sampled = us(c.lastTs).addingTimeInterval(1)
            let lastPlaying = (c.lastEl + 1, sampled)
            let frameAt = us(c.pauseTs), arrived = us(c.arrived), now = arrived.addingTimeInterval(0.2)
            func stop(_ pauseAt: Date?) -> Int? {
                MC.pausedPositionSeconds(elapsedTime: c.pauseEl, anchorTimestamp: frameAt, lastPlaying: lastPlaying,
                                         pauseObservedAt: pauseAt, now: now).map { Int(($0 * 1000).rounded()) }
            }
            expectEqual(stop(arrived), c.before, "\(c.name) 焦点交回暂停: 按到达时刻当暂停时刻,外推多走一段(复现原来的值)")
            let instant = MC.pauseInstant(bundleID: c.bundle, observedAt: arrived, playbackRate: 0, anchorTimestamp: frameAt)
            expectEqual(stop(instant), Int((c.pauseEl * 1000).rounded()), "\(c.name) 焦点交回暂停: 暂停时刻取暂停帧时间戳,停在暂停帧的进度")
        }
        // 反例:Apple Music、Spotify 不在名单里,仍按到达时刻;QQ 不知道最后一拍在放是哪一刻时也照旧。
        // 时刻取网易云 neA2 录到的那一次(暂停帧 824.54,交回后 829.50 才到)。
        let arrived = us(1_797_521_829_502_000), frameAt = us(1_797_521_824_539_908)
        expectEqual([appleMusic, spotify, qq].map {
                        MC.pauseInstant(bundleID: $0, observedAt: arrived, playbackRate: 0, anchorTimestamp: frameAt)
                    }, [arrived, arrived, arrived],
                    "焦点交回暂停(反例): Apple Music、Spotify,以及不知道上一拍的 QQ 照旧按到达时刻")
        // QQ qqA1(真机):占焦点时暂停,单问读到的暂停帧 el=38.0、时间戳就是暂停那一刻(速率为空),交回焦点 6.7 秒后
        // 事件流才补来同一帧。出声累计(真值)38.00。上一拍在放取看到暂停前 0.5 秒那次单问(屏上 38.168 − 0.5)。
        do {
            let pauseTs = us(1_797_529_929_198_732), qqArrived = us(1_797_529_935_885_000)
            let sampled = us(1_797_529_928_894_000), lastPlaying = (37.668, sampled), now = qqArrived.addingTimeInterval(0.2)
            func stop(_ pauseAt: Date?) -> Int? {
                MC.pausedPositionSeconds(elapsedTime: 38.0, anchorTimestamp: pauseTs, lastPlaying: lastPlaying,
                                         pauseObservedAt: pauseAt, now: now).map { Int(($0 * 1000).rounded()) }
            }
            expectEqual(stop(qqArrived), 44_659, "QQ qqA1 焦点交回暂停: 按到达时刻外推多走 6.7 秒(复现原来的值)")
            let instant = MC.pauseInstant(bundleID: qq, observedAt: qqArrived, playbackRate: nil, anchorTimestamp: pauseTs,
                                          lastPlayingSampledAt: sampled)
            expectEqual(stop(instant), 38_000, "QQ qqA1 焦点交回暂停: 暂停帧时间戳不早于上一拍,取它,停在 38.0")
            // 反例:旧锚点帧(qqA2:el 25 的时间戳是这一段开播时的 472.25,上一拍在放是 483.23)、iPad 版照旧按到达时刻。
            // 速率不看:增量帧不带速率,合并后可能是暂停前的 1(qqA4)或空、0,新帧一律取时间戳。
            let staleTs = us(1_797_522_472_250_042), staleSampled = us(1_797_522_483_230_000), staleArrived = us(1_797_522_489_400_000)
            expectEqual([MC.pauseInstant(bundleID: qq, observedAt: staleArrived, playbackRate: nil, anchorTimestamp: staleTs,
                                         lastPlayingSampledAt: staleSampled),
                         MC.pauseInstant(bundleID: QQIPadNowPlaying.bundleID, observedAt: qqArrived, playbackRate: nil,
                                         anchorTimestamp: pauseTs, lastPlayingSampledAt: sampled),
                         MC.pauseInstant(bundleID: qq, observedAt: qqArrived, playbackRate: 0, anchorTimestamp: pauseTs,
                                         lastPlayingSampledAt: sampled)],
                        [staleArrived, qqArrived, pauseTs],
                        "QQ 焦点交回暂停(反例): 旧锚点帧、iPad 版按到达时刻;速率 0 的新帧同样取时间戳")
        }
        // QQ qqA4(真机):占焦点 20 秒;交回时事件流只补 playing:false 和 el=102 / 时间戳 722.06(暂停那一刻),
        // 合并后的速率还是暂停前那份 1。出声累计(真值)101.70。上一拍在放取单问 0.5 秒一拍里最后一拍(722.2,屏上 102.1)。
        do {
            let pauseTs = us(1_797_530_722_060_771), arrived = us(1_797_530_745_045_000), sampled = us(1_797_530_722_200_000)
            let lastPlaying = (102.1, sampled), now = arrived.addingTimeInterval(0.1)
            func stop(_ pauseAt: Date?) -> Int? {
                MC.pausedPositionSeconds(elapsedTime: 102.0, anchorTimestamp: pauseTs, lastPlaying: lastPlaying,
                                         pauseObservedAt: pauseAt, now: now).map { Int(($0 * 1000).rounded()) }
            }
            expectEqual(stop(arrived), 124_945, "QQ qqA4 焦点交回暂停: 按到达时刻外推多走 22.8 秒(复现原来的值)")
            let instant = MC.pauseInstant(bundleID: qq, observedAt: arrived, playbackRate: 1, anchorTimestamp: pauseTs,
                                          lastPlayingSampledAt: sampled)
            expectEqual(stop(instant), 102_000, "QQ qqA4 焦点交回暂停: 合并后速率是旧的 1 也取暂停帧时间戳,停在 102.0")
        }
        expectEqual(MC.pauseFrameTimestampBundleIDs,
                    [KugouIPadNowPlaying.bundleID, KugouLiteNowPlaying.bundleID, netease, soda, kugouMac],
                    "焦点交回暂停: 名单只有实测过的五家")
    }

    // ---- A,QQ:焦点在别家时只靠单问看到暂停,按中点估暂停时刻;这段时间单问加快 ----
    do {
        let t0 = Date(timeIntervalSince1970: 1_797_522_484)
        let mid = L.unseenPauseInstant(bundleID: qq, frozenByEvent: false, readingAnchor: 25, lastPlayingAnchor: 25, lastPlayingAt: t0,
                                        observedAt: t0.addingTimeInterval(0.5))
        expectEqual(mid, t0.addingTimeInterval(0.25), "QQ 单问看到暂停: 暂停时刻取上一拍在放与这一拍的中点")
        expectEqual([L.unseenPauseInstant(bundleID: qq, frozenByEvent: true, readingAnchor: 25, lastPlayingAnchor: 25, lastPlayingAt: t0, observedAt: t0.addingTimeInterval(0.5)),
                     L.unseenPauseInstant(bundleID: qq, frozenByEvent: false, readingAnchor: 25, lastPlayingAnchor: 25, lastPlayingAt: nil, observedAt: t0),
                     L.unseenPauseInstant(bundleID: qq, frozenByEvent: false, readingAnchor: 25, lastPlayingAnchor: 25, lastPlayingAt: t0, observedAt: t0.addingTimeInterval(4.6)),
                     L.unseenPauseInstant(bundleID: qq, frozenByEvent: false, readingAnchor: 25, lastPlayingAnchor: 25, lastPlayingAt: t0, observedAt: t0.addingTimeInterval(-0.1)),
                     L.unseenPauseInstant(bundleID: netease, frozenByEvent: false, readingAnchor: 25, lastPlayingAnchor: 25, lastPlayingAt: t0, observedAt: t0.addingTimeInterval(0.5)),
                     L.unseenPauseInstant(bundleID: QQIPadNowPlaying.bundleID, frozenByEvent: false, readingAnchor: 25, lastPlayingAnchor: 25, lastPlayingAt: t0,
                                          observedAt: t0.addingTimeInterval(0.5)),
                     L.unseenPauseInstant(bundleID: qq, frozenByEvent: false, readingAnchor: 20, lastPlayingAnchor: 25, lastPlayingAt: t0,
                                          observedAt: t0.addingTimeInterval(0.5)),
                     L.unseenPauseInstant(bundleID: qq, frozenByEvent: false, readingAnchor: nil, lastPlayingAnchor: 25, lastPlayingAt: t0,
                                          observedAt: t0.addingTimeInterval(0.5))],
                    [nil, nil, nil, nil, nil, nil, nil, nil],
                    "QQ 单问看到暂停(反例): 事件冻住的、不知道上一拍的、隔太久的、时间倒挂的、别家、iPad 版、暂停读数带了新锚点的、没锚点的都不估")
        expectEqual([L.pollsFastWhileFocusLost(bundleID: qq, playing: true, directQueryTarget: .qqMusic),
                     L.pollsFastWhileFocusLost(bundleID: qq, playing: false, directQueryTarget: .qqMusic),
                     L.pollsFastWhileFocusLost(bundleID: qq, playing: true, directQueryTarget: nil),
                     L.pollsFastWhileFocusLost(bundleID: netease, playing: true, directQueryTarget: .netease),
                     L.pollsFastWhileFocusLost(bundleID: QQIPadNowPlaying.bundleID, playing: true, directQueryTarget: .qqMusic)],
                    [true, false, false, false, false],
                    "QQ 占焦点时加快单问: 只在 QQ Mac 版在放、正靠单问取它的数时")
        expectEqual(L.focusLostQQPollInterval, 0.5, "QQ 占焦点时加快单问: 0.5 秒一次")
    }

    // ---- B:Lyrimuse 自己跳转后的跳转帧怎么用 ----
    do {
        expectEqual([L.ownSeekFrame(bundleID: netease, client: nil), L.ownSeekFrame(bundleID: soda, client: nil),
                     L.ownSeekFrame(bundleID: kugouMac, client: nil), L.ownSeekFrame(bundleID: kugouMac, client: kugouMac)],
                    [L.OwnSeekFrame(leadSecs: 0), L.OwnSeekFrame(leadSecs: 0),
                     L.OwnSeekFrame(leadSecs: 0.13), L.OwnSeekFrame(leadSecs: 0.13)],
                    "自己跳转: 网易云、汽水不挪,酷狗 Mac 版扣 0.13")
        expectEqual([L.ownSeekFrame(bundleID: kugouMac, client: KugouLiteNowPlaying.bundleID),
                     L.ownSeekFrame(bundleID: kugouMac, client: KugouIPadNowPlaying.bundleID),
                     L.ownSeekFrame(bundleID: qq, client: nil),
                     L.ownSeekFrame(bundleID: spotify, client: nil), L.ownSeekFrame(bundleID: appleMusic, client: nil),
                     L.ownSeekFrame(bundleID: PlaybackPlayer.reamp.bundleIdentifier, client: nil),
                     L.ownSeekFrame(bundleID: nil, client: nil)],
                    [nil, nil, nil, nil, nil, nil, nil],
                    "自己跳转(反例): 概念版、iPad 版借名报的,QQ(跳转帧不可用,走起播延迟)、Spotify、Apple Music、别家都不等跳转帧")
        expectEqual([L.isOwnSeekFrame(anchorElapsed: 180, target: 180, preSeekAnchor: 55.785),
                     L.isOwnSeekFrame(anchorElapsed: 180.2, target: 180, preSeekAnchor: 55.785),
                     L.isOwnSeekFrame(anchorElapsed: 180.4, target: 180, preSeekAnchor: 55.785),
                     L.isOwnSeekFrame(anchorElapsed: 180, target: 180, preSeekAnchor: 180),
                     L.isOwnSeekFrame(anchorElapsed: nil, target: 180, preSeekAnchor: 55.785)],
                    [true, true, false, false, false],
                    "自己跳转: 跳转帧 = 锚点换了且落在目标上")
        expectEqual([L.ownSeekStartDelay(bundleID: qq, client: nil), L.ownSeekStartDelay(bundleID: qq, client: qq),
                     L.ownSeekStartDelay(bundleID: qq, client: QQIPadNowPlaying.bundleID),
                     L.ownSeekStartDelay(bundleID: netease, client: nil), L.ownSeekStartDelay(bundleID: kugouMac, client: nil),
                     L.ownSeekStartDelay(bundleID: spotify, client: nil), L.ownSeekStartDelay(bundleID: appleMusic, client: nil),
                     L.ownSeekStartDelay(bundleID: nil, client: nil)],
                    [0.33, 0.33, 0, 0, 0, 0, 0, 0],
                    "自己跳转起播延迟: 只有 QQ Mac 版本体报的扣 0.33,iPad 版借名报的、别家 0")
    }
}
