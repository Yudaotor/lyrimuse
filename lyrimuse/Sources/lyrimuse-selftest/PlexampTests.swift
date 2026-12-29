import Foundation
@testable import LyrimuseCore
import os

private typealias A = PlexampPlayerAPI
private typealias C = MusicPlaybackController
private typealias L = LocalPlaybackSource
private typealias S = PlexampSessionAnchor
private typealias P = PlexampStartCalibration

/// Plexamp:本机播放器接口(32500)的时间线解析、循环档、失焦控制的路径,以及接线契约。时间线样本照真机录到的应答。
@MainActor
func runPlexampTests() {

    // ---- 时间线 ----
    do {
        let playing = #"<MediaContainer commandID="7"><Timeline state="playing" duration="246674" time="10000" playQueueItemID="1" key="/library/metadata/39" ratingKey="39" playQueueID="2" type="music" itemType="music" volume="0" shuffle="0" repeat="2" controllable="volume,repeat,skipPrevious,seekTo,stepBack,stepForward,stop,playPause,skipNext" port="32400"/><Timeline type="video" state="stopped"/><Timeline type="photo" state="stopped"/></MediaContainer>"#
        let t = A.parseTimeline(playing)
        expectEqual(t, A.Timeline(state: "playing", ratingKey: "39", volume: 0, shuffle: false, repeatMode: 2, position: 10),
                    "Plexamp 时间线: 取音乐那一条的状态、曲目、音量、随机、循环")
        let stopped = #"<MediaContainer commandID="1"><Timeline state="stopped" time="0" type="music" itemType="music" volume="100" shuffle="1" repeat="0" controllable="volume"/><Timeline type="video" state="stopped"/></MediaContainer>"#
        expectEqual(A.parseTimeline(stopped), A.Timeline(state: "stopped", ratingKey: nil, volume: 100, shuffle: true, repeatMode: 0, position: 0),
                    "Plexamp 时间线: 停着时没有曲目")
        expectEqual(A.parseTimeline(#"<MediaContainer><Timeline type="video" state="playing"/></MediaContainer>"#) == nil, true,
                    "Plexamp 时间线: 没有音乐那一条为 nil")
        expectEqual(A.parseTimeline("") == nil, true, "Plexamp 时间线: 空应答为 nil")
    }

    // ---- 循环档 ----
    do {
        expectEqual([A.playbackMode(repeatMode: 0), A.playbackMode(repeatMode: 1), A.playbackMode(repeatMode: 2), A.playbackMode(repeatMode: nil)],
                    [.list, .repeatOne, .repeatAll, nil], "Plexamp 循环档: 0 关、1 单曲、2 列表")
        expectEqual([A.repeatValue(for: .list), A.repeatValue(for: .repeatOne), A.repeatValue(for: .repeatAll), A.repeatValue(for: .shuffle)],
                    [0, 1, 2, nil], "Plexamp 循环档: 写回同一套值,随机写不进")
        expectEqual(A.modeOptions.allows(.shuffle), false, "Plexamp 循环档: 不给随机键")
        expectEqual(A.modeOptions.allows(.repeatOne) && A.modeOptions.allows(.repeatAll), true, "Plexamp 循环档: 两种循环都有")
        expectEqual(C.supportsExtendedControls(.plexamp) && C.supportsRepeatOne(.plexamp), true, "Plexamp: 有循环和音量")
        expectEqual(C.supportsFavorite(.plexamp), false, "Plexamp: 没有喜欢")
    }

    // ---- 失焦控制 ----
    do {
        expectEqual([A.commandPath(.playPause, state: "playing"), A.commandPath(.playPause, state: "paused"),
                     A.commandPath(.playPause, state: nil), A.commandPath(.nextTrack, state: nil),
                     A.commandPath(.previousTrack, state: nil)],
                    ["/player/playback/pause", "/player/playback/play", "/player/playback/play",
                     "/player/playback/skipNext", "/player/playback/skipPrevious"],
                    "Plexamp 失焦控制: 播放 / 暂停按此刻状态选,上下首直接发")
        for command in [PlaybackMenuControl.Command.playPause, .nextTrack, .previousTrack] {
            expectEqual(C.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: true,
                                       directQueryFallback: .plexamp, mediaControlCommand: command.rawValue),
                        .plexampAPI(command), "Plexamp 失焦控制: \(command.rawValue) 发到本机接口")
        }
        expectEqual(C.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: true,
                                   directQueryFallback: .plexamp, mediaControlCommand: "seek"),
                    .withheld, "Plexamp 失焦控制: 跳转不走这条")
        expectEqual(C.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: false,
                                   directQueryFallback: .plexamp, mediaControlCommand: "togglePlayPause"),
                    .mediaControl, "Plexamp 焦点正常: 照旧走系统指令")
    }

    // ---- 开播锚点 ----
    do {
        let b = PlaybackPlayer.plexamp.bundleIdentifier
        expectEqual([L.plexampFreshStartLead(bundleID: b, anchorElapsed: 0, previousPlayedToEnd: false, electron: true),
                     L.plexampFreshStartLead(bundleID: b, anchorElapsed: 0, previousPlayedToEnd: false, electron: false),
                     L.plexampFreshStartLead(bundleID: b, anchorElapsed: 0, previousPlayedToEnd: true, electron: true),
                     L.plexampFreshStartLead(bundleID: b, anchorElapsed: 214, previousPlayedToEnd: false, electron: true),
                     L.plexampFreshStartLead(bundleID: b, anchorElapsed: nil, previousPlayedToEnd: false, electron: true),
                     L.plexampFreshStartLead(bundleID: PlaybackPlayer.foobar2000.bundleIdentifier, anchorElapsed: 0,
                                             previousPlayedToEnd: false, electron: true)],
                    [0.4, 0, 0, 0, 0, 0], "Plexamp 开播: Electron 那一代新起一首、锚点 0 补 0.4 秒;Tauri、自然连播、从中段点播、别的播放器不补")
        expectEqual([0.05, 0.1, 0.11, -0.01].map { L.plexampFreshStartLead(bundleID: b, anchorElapsed: $0, previousPlayedToEnd: false, electron: true) },
                    [0.4, 0.4, 0, 0], "Plexamp 开播: 锚点带着 0.05 秒的一样补,过了 0.1 秒的不补")
        expectEqual([(0.0, false, true), (0.05, false, true), (0, true, true), (0, false, false)].map {
                        L.plexampFreshStartLead(bundleID: b, anchorElapsed: $0.0, previousPlayedToEnd: $0.1, electron: $0.2, direct: true) },
                    [-0.5, -0.5, 0, 0], "Plexamp 下一首: 在放着直接换过来的锚点早 0.5 秒,往回扣;自然连播、Tauri 不动")
        // 停下后又从头放同一首:两份开播锚点都是 0.05,隔了 2.5 秒;跳转后 0.53 秒那份才是重发。
        let kept = MediaControlClient.PlayingAnchor(track: "a|b", elapsed: 0.05, timestamp: "2026-12-30T04:06:51Z",
                                                    instant: Date(timeIntervalSince1970: 1_798_574_811))
        func stale(_ stamp: String, _ elapsed: Double = 0.05, bundle: String = b) -> Bool {
            MediaControlClient.isStaleAnchorRepublish(
                last: MediaControlClient.PlayingAnchor(track: "a|b", elapsed: elapsed, timestamp: kept.timestamp, instant: kept.instant),
                track: "a|b", elapsed: elapsed, timestamp: stamp, duration: 190, bundleID: bundle, now: kept.instant.addingTimeInterval(3))
        }
        expectEqual([stale("2026-12-30T04:06:54Z"), stale("2026-12-30T04:06:52Z"), stale("2026-12-30T04:06:54Z", 40),
                     stale("2026-12-30T04:06:54Z", bundle: PlaybackPlayer.vox.bundleIdentifier)],
                    [false, true, true, true], "Plexamp 从头再放: 隔 1.5 秒以上、同样 0.05 的开播锚点采信,别的照旧当重发")
        expectEqual(L.carriesGaplessLead(tier: .precise, bundleID: b), true, "Plexamp 开播: 自然连播 / 单曲循环回绕按连续性估超前量")
        let w = Date(timeIntervalSince1970: 1_794_000_000)
        expectEqual([L.plexampRenameFollowsWrap(wrapAt: w, now: w.addingTimeInterval(0.5)),
                     L.plexampRenameFollowsWrap(wrapAt: w, now: w.addingTimeInterval(2.5)),
                     L.plexampRenameFollowsWrap(wrapAt: w, now: w.addingTimeInterval(-0.1))],
                    [true, false, false], "Plexamp 开播: 回绕后 2 秒内换歌名算同一次自然过渡")
        expectEqual(L.carriesGaplessLead(tier: .precise, bundleID: PlaybackPlayer.foobar2000.bundleIdentifier), false,
                    "Plexamp 开播: 别的精确档照旧不开")
    }

    // ---- 4.50 起系统会话的位置补全 ----
    do {
        func ts(_ x: Double) -> String { MediaControlMicros.timestampString(1_794_080_000_000_000 + x * 1_000_000)! }
        // 开播:在放、带时刻、没位置 → 从 0 起算
        let start = S.fill(identity: "a", playing: true, elapsed: nil, timestamp: ts(0.79), rate: 1, last: nil)
        expectEqual([start.elapsed, start.rate], [0, 1], "Plexamp 会话补全: 新起一首没位置,从 0 起算")
        // 恢复:带位置的锚点原样、速率缺了按在放补 1;0.5 秒后清空位置的回声沿用它;之后读到同一时刻的也沿用
        let resume = S.fill(identity: "a", playing: true, elapsed: 128.69, timestamp: ts(21.786), rate: nil, last: start.remember)
        expectEqual([resume.elapsed, resume.rate], [128.69, 1], "Plexamp 会话补全: 带位置的原样,速率缺了补 1")
        let echo = S.fill(identity: "a", playing: true, elapsed: nil, timestamp: ts(22.332), rate: 1, last: resume.remember)
        expectEqual([echo.elapsed, echo.rate], [128.69, 1], "Plexamp 会话补全: 锚点后 0.5 秒清空位置的那份沿用锚点")
        expectEqual(echo.timestamp, ts(21.786), "Plexamp 会话补全: 时刻也沿用锚点那一刻")
        let later = S.fill(identity: "a", playing: true, elapsed: nil, timestamp: ts(22.332), rate: 1, last: echo.remember)
        expectEqual(later.elapsed, 128.69, "Plexamp 会话补全: 之后读到同一个回声时刻的照样沿用")
        // 暂停:速率缺了按没在放补 0
        let pause = S.fill(identity: "a", playing: false, elapsed: 128.389, timestamp: ts(17.114), rate: nil, last: later.remember)
        expectEqual(pause.rate, 0, "Plexamp 会话补全: 暂停那份速率缺了补 0")
        // 自然连播:新歌的锚点先带着上一首的歌名到,约 0.5 秒后换歌名、不带位置 → 接过锚点、扣 0.5
        let early = S.fill(identity: "a", playing: true, elapsed: 1.606, timestamp: ts(9.113), rate: 1, last: later.remember)
        let renamed = S.fill(identity: "b", playing: true, elapsed: nil, timestamp: ts(9.655), rate: 1, last: early.remember)
        expectEqual(renamed.elapsed.map { ($0 * 1000).rounded() / 1000 }, 1.106, "Plexamp 会话补全: 自然连播接过上一份锚点、扣掉 0.5 秒超前")
        expectEqual(renamed.timestamp, ts(9.113), "Plexamp 会话补全: 自然连播沿用那份锚点的时刻")
        // 隔了好几秒才换的一首:不是自然连播,当新起一首
        let fresh = S.fill(identity: "c", playing: true, elapsed: nil, timestamp: ts(30), rate: 1, last: renamed.remember)
        expectEqual(fresh.elapsed, 0, "Plexamp 会话补全: 隔久了才来的新一首从 0 起算")
        // 点播另一首:换歌前先报旧歌停下的位置(大),不当自然连播
        let stopAt = S.fill(identity: "a", playing: true, elapsed: 109.179, timestamp: ts(3.518), rate: 1, last: nil)
        let picked = S.fill(identity: "e", playing: true, elapsed: nil, timestamp: ts(4.061), rate: 1, last: stopAt.remember)
        expectEqual(picked.elapsed, 0, "Plexamp 会话补全: 点播另一首时旧歌停下的位置不接,新歌从 0 起算")
        // 旧歌刚放 2.5 秒就点播另一首:停下的位置也小,但接得上旧歌自己推到这一刻的位置,不当自然连播
        let justStarted = S.fill(identity: "f", playing: true, elapsed: nil, timestamp: ts(40), rate: 1, last: nil)
        let stoppedEarly = S.fill(identity: "f", playing: true, elapsed: 2.5, timestamp: ts(42.5), rate: 1,
                                  last: justStarted.remember)
        expectEqual(stoppedEarly.remember?.continuesLast, true, "Plexamp 会话补全: 位置接得上上一份推到这一刻的,算这首自己报的")
        let pickedEarly = S.fill(identity: "g", playing: true, elapsed: nil, timestamp: ts(43), rate: 1, last: stoppedEarly.remember)
        expectEqual(pickedEarly.elapsed, 0, "Plexamp 会话补全: 旧歌开头几秒就点播另一首,新歌从 0 起算、不接旧歌的锚点")
        expectEqual(early.remember?.continuesLast, false, "Plexamp 会话补全: 新歌带着旧歌名先到的那份接不上旧歌的位置")
        // 跟过回声的锚点不再被下一首接走
        let afterEcho = S.fill(identity: "d", playing: true, elapsed: nil, timestamp: ts(22.5), rate: 1, last: echo.remember)
        expectEqual(afterEcho.elapsed, 0, "Plexamp 会话补全: 已经跟过回声的锚点不当自然连播接走")
    }

    // ---- 新起一首的开播校准(Tauri):时间线刷新那一瞬比出声早 0.52 ----
    do {
        func near(_ a: Double?, _ b: Double, _ tol: Double = 0.03) -> Bool { a.map { abs($0 - b) <= tol } ?? false }
        /// 每 0.03 秒读一次、照 `refreshes`(出声走到哪一秒时刷新成多少)报的时间线,第 0 秒在 100。
        func samples(_ refreshes: [(Double, Double)], until: Double) -> [P.Sample] {
            stride(from: 0.0, to: until, by: 0.03).map { t in
                P.Sample(at: 100 + t, position: refreshes.last { $0.0 <= t }?.1 ?? 0)
            }
        }
        // 5.0.2 录到的四次开播:(出声走到, 报值)。界面线程忙时有几次晚到。
        let recorded: [(String, [(Double, Double)])] = [
            ("准时", [(0.68, 1.2), (1.48, 2.0), (1.72, 2.22)]), ("第二次晚", [(0.67, 1.2), (1.68, 2.0), (1.71, 2.22)]),
            ("后几次都晚", [(0.68, 1.17), (1.7, 2.0), (1.9, 2.22)]), ("第一次晚", [(0.66, 1.05), (1.54, 2.07)]),
        ]
        for (name, refreshes) in recorded {
            expectEqual(near(P.trackZero(samples(refreshes, until: 2)), 100), true, "Plexamp 开播校准: \(name),推出的第 0 秒差在 0.03 秒以内")
        }
        expectEqual(P.trackZero(samples([(0.68, 1.2)], until: 1.4)) == nil, true, "Plexamp 开播校准: 只刷新过一次不算数")
        expectEqual(P.trackZero(samples([(0.01, 0.02), (0.68, 1.2)], until: 1.4)) == nil, true,
                    "Plexamp 开播校准: 刚开播报的 0.02 不算一次刷新")
        expectEqual(P.trackZero(samples([(0.68, 1.2), (1.2, 30)], until: 2)) == nil, true, "Plexamp 开播校准: 中间拖动过的作废")
        expectEqual(P.trackZero([.init(at: 100, position: 1), .init(at: 100.5, position: 2), .init(at: 101, position: 3)]) == nil, true,
                    "Plexamp 开播校准: 读得太稀,认不准刷新在哪一刻")

        /// 用假时钟跑一次量:`timeline` 给出那一刻时间线报什么。交回推出的第 0 秒和用了多久。
        func measured(_ timeline: @escaping (Double) -> A.Timeline?, current: @escaping (Double) -> Bool = { _ in true }) -> (Double?, Double) {
            var clock = 100.0
            let zero = P.measure(read: { timeline(clock - 100) }, now: { clock }, sleep: { clock += $0 }, isCurrent: { current(clock - 100) })
            return (zero, clock - 100)
        }
        func line(_ state: String, _ key: String, _ position: Double?) -> A.Timeline {
            .init(state: state, ratingKey: key, volume: nil, shuffle: nil, repeatMode: nil, position: position)
        }
        func fresh(_ t: Double) -> Double { [(0.0, 0.0), (0.68, 1.2), (1.48, 2.0), (1.72, 2.22), (2.48, 3.0)].last { $0.0 <= t }?.1 ?? 0 }
        // 先停在上一首、再缓冲 1 秒才出声:从在放那一刻起攒。
        let buffered = measured { t in t < 0.2 ? line("playing", "9", 14 + t) : t < 1.2 ? line("buffering", "1", 0) : line("playing", "1", fresh(t - 1.2)) }
        expectEqual(buffered.0 == nil, true, "Plexamp 开播校准: 在放过又停下的作废")
        let waited = measured { t in t < 1.2 ? line("buffering", "1", 0) : line("playing", "1", fresh(t - 1.2)) }
        expectEqual(near(waited.0, 101.2), true, "Plexamp 开播校准: 等缓冲完,从真在放起量")
        let lagging = measured { t in t < 0.4 ? line("playing", "9", 14 + (t * 2).rounded()) : line("playing", "1", fresh(t)) }
        expectEqual(near(lagging.0, 100), true, "Plexamp 开播校准: 时间线还停在上一首的那几笔不算进来")
        expectEqual(waited.1 < 1.2 + P.sampleSecs + 0.1, true, "Plexamp 开播校准: 在放之后只读约 1.8 秒")
        // 手动下一首录到的:每秒才刷新一次,1.8 秒里只碰上一次。
        let slow = measured { t in line("playing", "2", [(0.0, 0.03), (0.53, 1.05), (1.58, 2.1), (2.6, 3.12)].last { $0.0 <= t }?.1 ?? 0) }
        expectEqual([near(slow.0, 100), slow.1 < P.sampleSecs + 0.1], [true, true], "Plexamp 开播校准: 每秒刷新一次的也量得出")
        let slower = measured { t in line("playing", "2", [(0.0, 0.03), (1.17, 1.05 + 0.64), (2.14, 2.66)].last { $0.0 <= t }?.1 ?? 0) }
        expectEqual([near(slower.0, 100), slower.1 > 2.1, slower.1 < P.maxSampleSecs], [true, true, true],
                    "Plexamp 开播校准: 1.8 秒里只刷新过一次,接着读到第二次")
        let dragged = measured { t in line("playing", "2", fresh(t) + (t > 1 ? 30 : 0)) }
        expectEqual([dragged.0 == nil, dragged.1 < P.maxSampleSecs + 0.1], [true, true], "Plexamp 开播校准: 量的中间拖动过,读到时限就停")
        let stuck = measured { _ in line("buffering", "1", 0) }
        expectEqual([stuck.0 == nil, stuck.1 < P.maxWaitSecs + 0.1], [true, true], "Plexamp 开播校准: 一直缓冲,到时限就停")
        let replaced = measured({ line("playing", "1", fresh($0)) }, current: { $0 < 0.5 })
        expectEqual([replaced.0 == nil, replaced.1 < 0.6], [true, true], "Plexamp 开播校准: 又换了一首,马上停")
        expectEqual(measured { _ in nil }.0 == nil, true, "Plexamp 开播校准: 接口连不上不量")
        // 迟量:放到两分钟才有人看,一样推得出第 0 秒;停着的头一笔就停,不等缓冲;中间拖动、暂停的作废。
        func lateMeasured(_ timeline: @escaping (Double) -> A.Timeline?) -> (Double?, Double) {
            var clock = 220.0
            let zero = P.measure(late: true, read: { timeline(clock - 220) }, now: { clock }, sleep: { clock += $0 }, isCurrent: { true })
            return (zero, clock - 220)
        }
        func middle(_ t: Double) -> Double { [(0.0, 120.1), (0.3, 120.82), (1.1, 121.62), (1.9, 122.42)].last { $0.0 <= t }!.1 }
        let late = lateMeasured { line("playing", "1", middle($0)) }
        expectEqual([near(late.0, 100), late.1 < P.sampleSecs + 0.1], [true, true], "Plexamp 迟量: 从中间开始读,推的还是第 0 秒")
        let paused = lateMeasured { _ in line("paused", "1", 120) }
        expectEqual([paused.0 == nil, paused.1 < 0.01], [true, true], "Plexamp 迟量: 停着的只读一笔")
        expectEqual([lateMeasured { line("playing", "1", middle($0) + ($0 > 1 ? 30 : 0)) }.0 == nil,
                     lateMeasured { line($0 < 1 ? "playing" : "paused", "1", middle($0)) }.0 == nil], [true, true],
                    "Plexamp 迟量: 量的中间拖动、暂停的作废")

        // 挪哪份锚点、什么算新起一首
        func ts(_ x: Double) -> String { MediaControlMicros.timestampString(1_794_080_000_000_000 + x * 1_000_000)! }
        let zero = 1_794_080_000.0
        let anchor = S.Anchor(identity: "a", elapsed: 0.25, timestamp: ts(0.512), rate: 1)
        let fixed = S.calibration(anchor: anchor, identity: "a", zero: zero)
        expectEqual([near(fixed?.elapsed, 0.512, 0.001), fixed?.timestamp == ts(0.512)], [true, true], "Plexamp 开播校准: 时刻不动,进度改成那一刻真走到的")
        let ahead = S.calibration(anchor: .init(identity: "a", elapsed: 0, timestamp: ts(-0.6), rate: 1), identity: "a", zero: zero)
        expectEqual([near(ahead?.elapsed, 0.4, 0.001), ahead?.timestamp == ts(0.4)], [true, true], "Plexamp 开播校准: 锚点比出声还早,往后一秒取,进度不报负数")
        expectEqual([S.calibration(anchor: anchor, identity: "b", zero: zero) == nil,
                     S.calibration(anchor: anchor, identity: "a", zero: zero - 1.5) == nil,
                     S.calibration(anchor: .init(identity: "a", elapsed: 0.25, timestamp: ts(0.512), rate: 0), identity: "a", zero: zero) == nil],
                    [true, true, true], "Plexamp 开播校准: 换了歌、差得太多、停着的不挪")
        func at(_ elapsed: Double, _ t: Double, _ identity: String = "a") -> S.Anchor { .init(identity: identity, elapsed: elapsed, timestamp: ts(t), rate: 1) }
        expectEqual([S.leftStart(previous: at(0, 0), remember: at(0.25, 0.5)), S.leftStart(previous: at(0, 0), remember: at(0.2, 6)),
                     S.leftStart(previous: at(30, 0), remember: at(30, 0)), S.leftStart(previous: at(30, 0), remember: at(9, 9, "b")),
                     S.leftStart(previous: nil, remember: at(30, 0))], [false, false, false, false, false],
                    "Plexamp 开播校准: 开播跟来的那份、缓冲久了才来的、同一份再读到、换了歌,都不算离开开头")
        expectEqual([S.leftStart(previous: at(0.25, 0.5), remember: at(30, 30.5)), S.leftStart(previous: at(0.25, 0.5), remember: at(90, 31))], [true, true],
                    "Plexamp 开播校准: 暂停恢复、跳转之后那份是准的")
        let old = S.Anchor(identity: "o", elapsed: 9, timestamp: ts(-20), rate: 0)
        func starts(_ previous: S.Anchor?, elapsed: Double?, playing: Bool = true, now: Double = 1) -> Bool {
            S.isTrackStart(identity: "a", playing: playing, elapsed: elapsed, previous: previous, remember: anchor, now: zero + now)
        }
        expectEqual([starts(old, elapsed: 0.25), starts(nil, elapsed: nil), starts(.init(identity: "a", elapsed: 9, timestamp: ts(-9), rate: 1), elapsed: nil)],
                    [true, true, true], "Plexamp 开播校准: 换歌、刚打开、同一首从头再放都量")
        expectEqual([starts(anchor, elapsed: 0.25), starts(.init(identity: "a", elapsed: 9, timestamp: ts(-9), rate: 1), elapsed: 0.25),
                     starts(old, elapsed: 0.25, playing: false), starts(nil, elapsed: 0.25, now: 30)],
                    [false, false, false, false], "Plexamp 开播校准: 同一份再读到、同一首跳转 / 恢复、停着、打开时已放了一阵的不量")
        let api = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local/PlexampPlayerAPI.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(api, "!PlexampPlayerAPI.isElectronBuild(pid: pid) {\nPlexampStartCalibration.begin"), true,
                    "Plexamp 开播校准: 只给 Tauri 那一代,Electron 照旧补固定值")

        // 没人看时不量
        let measurement = P.measurement
        defer { P.measurement = measurement; P.onCalibrated = nil; P.setWatched(false) }
        let log = OSAllocatedUnfairLock(initialState: [String]())
        let entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        P.measurement = { late, isCurrent in
            log.withLock { $0.append(late ? "迟" : "即") }
            entered.signal()
            resume.wait()
            return isCurrent() ? 1 : nil
        }
        P.onCalibrated = { done.signal() }
        func begin(_ name: String) { P.begin { _ in log.withLock { $0.append(name) }; return true } }
        func taken() -> [String] { log.withLock { let out = $0; $0 = []; return out } }
        func settle(_ wait: Bool = true) { resume.signal(); if wait { _ = done.wait(timeout: .now() + 2) } }
        P.setWatched(false)
        begin("甲")
        begin("乙")
        expectEqual(taken(), [], "Plexamp 没人看: 换了两首都不量")
        P.setWatched(true)
        _ = entered.wait(timeout: .now() + 2)
        settle()
        expectEqual(taken(), ["迟", "乙"], "Plexamp 没人看: 有人看了只量还在放的那一首")
        P.setWatched(false)
        P.setWatched(true)
        begin("丙")
        _ = entered.wait(timeout: .now() + 2)
        expectEqual(taken(), ["即"], "Plexamp 没人看: 量过的不再量;有人看时换歌当场量")
        // 量到一半没人看了:停下、留着,回来重新量。
        P.setWatched(false)
        P.setWatched(true)
        settle(false)
        _ = entered.wait(timeout: .now() + 2)
        settle()
        expectEqual(taken(), ["迟", "丙"], "Plexamp 没人看: 量到一半没人看了就停,回来接着量这一首、只交一次")
        P.setWatched(false)
        begin("丁")
        P.dropDeferred()
        P.setWatched(true)
        expectEqual(taken(), [], "Plexamp 没人看: 记下之后暂停、跳转过的不再量")
        begin("戊")
        _ = entered.wait(timeout: .now() + 2)
        P.dropDeferred()
        settle()
        expectEqual(taken(), ["即", "戊"], "Plexamp 有人看: 正在量的照旧量完")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let audience = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/Settings/LyricsAudience.swift"), encoding: .utf8)) ?? ""
        expectEqual([sourceHas(audience, "PlexampStartCalibration.setWatched($0)"),
                     sourceHas(api, "if leftStart(previous: previous, remember: out.remember) { PlexampStartCalibration.dropDeferred() }")], [true, true],
                    "Plexamp 没人看(契约): 有没有人看由 LyricsAudience 告知,暂停、跳转过的放掉")
    }

    // ---- 本机接口的端口:优先 32500,被占时换端口,按进程找正在监听的 ----
    do {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        _ = listen(fd, 1)
        var got = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &got) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        let port = Int(UInt16(bigEndian: got.sin_port))
        expectEqual(bound == 0 && port > 0 && ProcessOpenFiles.listeningTCPPorts(pid: getpid()).contains(port), true,
                    "Plexamp 端口: 按进程读得到正在监听的 TCP 端口")
        close(fd)
        expectEqual(ProcessOpenFiles.listeningTCPPorts(pid: getpid()).contains(port), false, "Plexamp 端口: 关掉的不再列出")
        expectEqual(A.preferredPort, 32500, "Plexamp 端口: 优先 32500")
    }

    // ---- 接线 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let api = src("LyrimuseCore/Local/PlexampPlayerAPI.swift")
        expectEqual(sourceHas(api, "if let data = request(path, query: query, port: current) { return data }\nguard let found = discoverPort(), found != current else { return nil }"), true,
                    "Plexamp 接线: 连不上时找一次端口再试")
        let controller = src("LyrimuseCore/Local/MusicPlaybackController.swift")
        expectEqual(sourceHas(controller, "case .plexampAPI(let command):\ncommandQueue.async {\ncommandSerial &+= 1\nif !PlexampPlayerAPI.shared.send(command) {\n_ = withhold(mediaControlCommand, reason: \"Plexamp: player API unreachable\")"), true,
                    "Plexamp 接线: 失焦控制在命令队列上发,不卡主线程;送不到时报控制不可用")
        expectEqual(sourceHas(controller, "case .plexamp:\nreturn PlexampPlayerAPI.shared.setPlaybackMode(mode)")
                    && sourceHas(controller, "case .plexamp:\nreturn PlexampPlayerAPI.shared.setVolume(v)"), true,
                    "Plexamp 接线: 循环档和音量写到本机接口")
        let idle = src("lyrimuse/UI/IdlePlaybackActions.swift")
        expectEqual(sourceHas(idle, "case .plexamp"), false, "Plexamp 接线: 停播页不给「继续播放」(列表放完后发 play 放不起来)")
    }
}
