import Foundation
import LyrimuseCore

private typealias C = IINAControls
private typealias Command = PlaybackMenuControl.Command
private typealias H = IINAPlayhead
private typealias I = IINAPlayerInfo
private typealias Route = MusicPlaybackController.ControlRoute

/// IINA:视频与换文件过渡帧的判定、位置那块表(开播补量、旧位置重报不采信、改速接续、暂停恢复跳转照锚点、按进度滑块校准)、
/// 认滑块、媒体类型从两条路解出来、登记与接线契约。数照真机录到的锚点时序(16 章 IINA 一节)。
@MainActor
func runIINATests() {
    let t0 = Date(timeIntervalSinceReferenceDate: 1000)
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
    func near(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool { abs(a - b) < tol }

    // ---- 视频与换文件那一帧过渡 ----
    do {
        let iina = I.bundleID
        expectEqual([I.isVideo(bundleID: iina, mediaType: I.videoMediaType),
                     I.isVideo(bundleID: iina, mediaType: "kMRMediaRemoteNowPlayingInfoTypeAudio"),
                     I.isVideo(bundleID: iina, mediaType: nil),
                     I.isVideo(bundleID: PlaybackPlayer.spotify.bundleIdentifier, mediaType: I.videoMediaType)],
                    [true, false, false, false], "IINA 视频: 只认 IINA 报的 Video 那一档,别的播放器的 Video 不归这里管")
        let mv = I.videoKey(title: "IINA测试MV", duration: 30)
        let first = I.verdict(isVideo: true, key: mv, previous: nil, now: at(0))
        let still = I.verdict(isVideo: true, key: mv, previous: first.sighting, now: at(1.4))
        let settled = I.verdict(isVideo: true, key: mv, previous: still.sighting, now: at(1.5))
        expectEqual([first.verdict, still.verdict, settled.verdict], [.loading, .loading, .video],
                    "IINA 视频: 同一份 Video 头 1.5 秒按在加载(可能是换文件的过渡帧),之后才算视频")
        expectEqual(still.sighting?.since, at(0), "IINA 视频: 同一份接着见到不重新计时")
        // 换文件那一帧过渡:标题、时长还是上一首的,0.55 秒后换成新的一份 Audio
        let torn = I.verdict(isVideo: true, key: I.videoKey(title: "/Users/x/Music/IINASync", duration: 114.477687),
                             previous: nil, now: at(0))
        let audio = I.verdict(isVideo: false, key: I.videoKey(title: "IINA咔哒短", duration: 20), previous: torn.sighting, now: at(0.55))
        expectEqual([torn.verdict == .loading, audio.verdict == .notVideo, audio.sighting == nil], [true, true, true],
                    "IINA 视频: 过渡帧按在加载,下一份 Audio 照常、记录清掉")
        let other = I.verdict(isVideo: true, key: I.videoKey(title: "IINA测试视频.mp4", duration: 30), previous: settled.sighting,
                              now: at(5))
        expectEqual([other.verdict == .loading, other.sighting?.since == at(5)], [true, true],
                    "IINA 视频: 换了一份 Video(标题或时长变了)重新计时")
        expectEqual(I.verdict(isVideo: true, key: mv, previous: nil, now: at(0), freshStart: true).verdict, .video,
                    "IINA 视频: 刚开播那一帧不用等")
        expectEqual([I.isFreshStart(rate: 1, anchorElapsed: 0.08), I.isFreshStart(rate: 0, anchorElapsed: 0),
                     I.isFreshStart(rate: 1, anchorElapsed: 107.39), I.isFreshStart(rate: nil, anchorElapsed: 0)],
                    [true, false, false, false],
                    "IINA 视频: 真视频开播那一帧(在走、位置不到 1 秒)当场算视频;过渡帧(速率 0 或带着上一首的位置)照旧按住")
        expectEqual(I.videoKey(title: "A", duration: 30) == I.videoKey(title: "A", duration: 30.001), false,
                    "IINA 视频: 时长按毫秒分开(过渡帧带的是上一首的时长)")

        I.reset()
        func snap(_ title: String, _ type: String?, duration: Double = 30) -> MediaControlSnapshot {
            var s = MediaControlSnapshot.forReplay(title: title, artist: "", duration: duration, elapsedTime: 5, playing: true,
                                                   bundleIdentifier: iina, anchorElapsedTime: 5)
            s.mediaType = type
            return s
        }
        let video = snap("IINA测试视频.mp4", I.videoMediaType)
        expectEqual([I.classify(video, now: at(10)), I.classify(video, now: at(11)), I.classify(video, now: at(11.6)),
                     I.classify(snap("IINA无封面", "kMRMediaRemoteNowPlayingInfoTypeAudio"), now: at(12)),
                     I.classify(video, now: at(12.1))],
                    [.loading, .loading, .video, .notVideo, .loading], "IINA 视频: 轮询线程上按同一份记录判,中间来一份音频就重新计时")
        I.reset()
        var fresh = MediaControlSnapshot.forReplay(title: "IINA测试MV", artist: "", duration: 30, elapsedTime: 0.1, playing: true,
                                                   bundleIdentifier: iina, anchorElapsedTime: 0.08)
        fresh.mediaType = I.videoMediaType
        expectEqual(I.classify(fresh, now: at(30)), .video, "IINA 视频: 轮询线程上刚开播那一帧当场算视频")
        var foreign = video
        foreign.bundleIdentifier = PlaybackPlayer.pinePlayer.bundleIdentifier
        expectEqual(I.classify(foreign, now: at(20)), .notVideo, "IINA 视频: 别的播放器原样放过")
        I.reset()
    }

    // ---- 媒体类型:media-control 主路和按 bundle id 单问的 helper 都带回来 ----
    do {
        let json = #"{"title":"IINA测试视频.mp4","bundleIdentifier":"com.colliderli.iina","playing":true,"mediaType":"kMRMediaRemoteNowPlayingInfoTypeVideo"}"#
        let decoded = try? JSONDecoder().decode(MediaControlSnapshot.self, from: Data(json.utf8))
        expectEqual(decoded?.mediaType, IINAPlayerInfo.videoMediaType, "IINA 视频: helper 交回的 mediaType 解进快照")
        let bare = try? JSONDecoder().decode(MediaControlSnapshot.self, from: Data(#"{"title":"x"}"#.utf8))
        expectEqual(bare.map { $0.mediaType == nil }, true, "IINA 视频: 没有 mediaType 的照常解")
    }

    // ---- 位置那块表 ----
    func anchor(_ el: Double, _ s: Double, playing: Bool = true, rate: Double? = nil, track: String = "a") -> H.Anchor {
        H.Anchor(track: track, elapsed: el, at: at(s), playing: playing, rate: rate ?? (playing ? 1 : 0))
    }
    do {
        let start = H.advance(nil, anchor: anchor(0, 0), now: at(0.01))
        expectEqual([start.kind == .start, near(start.base, H.startLagSecs), start.baseAt == at(0), start.sampleAt == at(0.01),
                     !start.precise], [true, true, true, true, true], "IINA 表: 刚到的开播锚点补固定一截,马上排一次读滑块")
        expectEqual(H.advance(start, anchor: anchor(0, 0.03), now: at(1)), start, "IINA 表: 时刻差 50 毫秒以内的同一份锚点原样交回")
        expectEqual([H.sameAnchor(anchor(42.5, 5), anchor(42.5 + 0.0000004, 5)), H.sameAnchor(anchor(42.5, 5), anchor(42.50001, 5))],
                    [true, false], "IINA 表: 单问那份进度是原始浮点,跟整微秒差不到 2 微秒算同一份,差 10 微秒不算")
        // 点播:0 秒锚点之后 0.68 秒又报 0.322(旧位置配新时刻)、上一首那次 0.345 隔 0.6 秒原样再报
        let stale = H.advance(start, anchor: anchor(0.322, 0.683), now: at(0.7))
        expectEqual([stale.kind == .start, stale.base == start.base, stale.baseAt == start.baseAt, stale.anchor.elapsed == 0.322],
                    [true, true, true, true], "IINA 表: 同一首在放时报的位置比表推的小、差在 1 秒内,是旧位置重报,表照走")
        expectEqual(H.advance(start, anchor: anchor(0, 0.58), now: at(0.6)).base, start.base, "IINA 表: 0 秒锚点原样再报一次不重开表")
        expectEqual([stale.segmentAt == start.segmentAt, start.segmentAt == at(0)], [true, true],
                    "IINA 表: 重报换掉记着的锚点但不换段(读滑块的结果按段认,不然重报之后读到的全被丢掉)")
        let republish = H.advance(start, anchor: anchor(10.2, 10), now: at(10))
        expectEqual([republish.kind == .start, republish.base == start.base], [true, true],
                    "IINA 表: 跟表推的差 0.3 秒以内是重报(曲目信息变了它也发),接着用原来那块表")
        let seek = H.advance(start, anchor: anchor(14, 6.17), now: at(6.2))
        expectEqual([seek.kind == .seek, seek.base == 14, seek.baseAt == at(6.17), seek.sampleAt == at(6.2)], [true, true, true, true],
                    "IINA 表: 对不上的锚点是跳转,跳转锚点准(+0.014~+0.020),照原样")
        expectEqual(H.advance(seek, anchor: anchor(12, 8), now: at(8)).kind, .seek, "IINA 表: 往回差出 1.5 秒以上算跳转")
        let backSeek = H.advance(seek, anchor: anchor(16, 9), now: at(9))
        expectEqual([backSeek.base == 16, backSeek.baseAt == at(9)], [true, true],
                    "IINA 表: 过了一段开头 2 秒,往回差 1.5 秒以内也照跳转算(旧位置重报只在开播后零点几秒)")
        let newTrack = H.advance(seek, anchor: anchor(0.066, 45.714, track: "b"), now: at(45.72))
        expectEqual([newTrack.kind == .start, near(newTrack.base, 0.066 + H.startLagSecs)], [true, true],
                    "IINA 表: 换了歌是开播,不论锚点报的是 0 还是零点几秒都补那一截")
        let old = H.advance(nil, anchor: anchor(80, 0), now: at(10))
        expectEqual([old.kind == .observed, old.base == 80], [true, true], "IINA 表: 第一次见到时锚点已经旧了 3 秒以上,不是刚开播,不补")

        let paused = H.advance(seek, anchor: anchor(15.95, 7.9, playing: false), now: at(8))
        expectEqual([paused.kind == .paused, H.position(paused, now: at(30)) == 15.95, paused.sampleAt == nil, H.wantsSlider(paused, now: at(40))],
                    [true, true, true, false], "IINA 表: 暂停锚点准(+0.015),停在它报的位置、不读滑块")
        let resumed = H.advance(paused, anchor: anchor(15.98, 13.9), now: at(14))
        expectEqual([resumed.kind == .resume, resumed.base == 15.98, resumed.baseAt == at(13.9)], [true, true, true],
                    "IINA 表: 恢复锚点准(+0.021),照原样")
        let pausedSeek = H.advance(paused, anchor: anchor(100, 10, playing: false), now: at(10))
        expectEqual([pausedSeek.kind == .paused, H.position(pausedSeek, now: at(11)) == 100], [true, true], "IINA 表: 暂停中跳转停在跳到的位置")

        // 改速:1 倍在 105.94 秒处改 1.5 倍,锚点报的位置旧了;接着表推到那一刻的位置,速率换成它报的
        let oneX = H.Clock(anchor: anchor(100, 51.065), kind: .resume, base: 100, baseAt: at(51.065), precise: true)
        let faster = H.advance(oneX, anchor: anchor(105.941, 57.082, rate: 1.5), now: at(57.09))
        expectEqual([faster.kind == .rate, near(faster.base, 106.017), faster.baseAt == at(57.082), faster.rate == 1.5, !faster.precise,
                     faster.sampleAt == at(57.09)], [true, true, true, true, true, true],
                    "IINA 表: 改速那一份位置是旧的,接着表推到那一刻,速率换成它报的,再读一次滑块")
        expectEqual(near(H.position(faster, now: at(59.082)), 109.017), true, "IINA 表: 改速后按新速率外推")
        expectEqual([faster.segmentAt == at(57.082), faster.calibrations == 0], [true, true], "IINA 表: 改速换段,快速复查重新计数")
        let back = H.advance(faster, anchor: anchor(120.674, 67.057, rate: 1), now: at(67.06))
        expectEqual([back.kind == .rate, near(back.base, 106.017 + 9.975 * 1.5), back.rate == 1], [true, true, true],
                    "IINA 表: 改回 1 倍同样接着表推的位置(锚点报的旧了约 0.29 秒)")
    }

    // ---- 冷启动开第一个文件:开播那份晚到,之后的重报跟着晚 ----
    do {
        // 真机 players-followup r1:0 秒锚点(时刻 0.587)到第一次读时已旧 1.852 秒;0.36 秒后它把 0 秒配上新时刻再报,再 0.54 秒报 2.888
        let cold = H.advance(nil, anchor: anchor(0, 0.587, track: "c1"), now: at(2.439))
        expectEqual([cold.kind == .start, near(cold.base, H.startLagSecs), cold.arrivedAt == at(2.439), cold.segmentAt == at(0.587)],
                    [true, true, true, true], "IINA 冷启动: 开播那份照开播补量,记下第一次见到它的那一刻")
        let repeated = H.advance(cold, anchor: anchor(0, 2.795, track: "c1"), now: at(2.953))
        let refreshed = H.advance(repeated, anchor: anchor(2.888, 3.334, track: "c1"), now: at(3.59))
        expectEqual([repeated.kind == .start, repeated.base == cold.base, repeated.baseAt == cold.baseAt,
                     repeated.segmentAt == cold.segmentAt, refreshed.kind == .start, refreshed.base == cold.base],
                    [true, true, true, true, true, true],
                    "IINA 冷启动: 0 秒配新时刻的重报(离开播那份时刻 2.2 秒、比表推的小 2.66 秒)是旧位置,表照走,不当跳转回到 0")
        let pastWindow = H.advance(cold, anchor: anchor(0.5, 4.539, track: "c1"), now: at(4.6))
        let tooFar = H.advance(cold, anchor: anchor(0.7, 4.3, track: "c1"), now: at(4.31))
        let warm = H.advance(nil, anchor: anchor(0, 0, track: "w1"), now: at(0.01))
        let warmBack = H.advance(warm, anchor: anchor(0.3, 1.5, track: "w1"), now: at(1.51))
        expectEqual([pastWindow.kind == .seek, tooFar.kind == .seek, warm.arrivedAt == at(0.01), warmBack.kind == .seek],
                    [true, true, true, true],
                    "IINA 冷启动: 见到开播那份 2 秒之后往回的、往回超过 1.5 秒加晚到那截的照跳转;开播那份不晚的容差不放宽")
        let rated = H.advance(cold, anchor: anchor(2.6, 3.0, rate: 1.5, track: "c1"), now: at(3.01))
        expectEqual([rated.kind == .rate, rated.arrivedAt == rated.segmentAt], [true, true], "IINA 冷启动: 改速换段,见到的时刻跟着换")

        // 真机 iina-coldstart fix08:开播那份(时刻 0,见到时已旧 1.69 秒)和它的重报(时刻 1.749)前后脚到,轮询那一拍只读到重报那份;
        // 0.83 秒后它报 3.224(时刻 2.899,准的那份)
        let burst = [H.Sighting(at: at(0), seenAt: at(1.691)), H.Sighting(at: at(1.749), seenAt: at(1.755))]
        let reported = anchor(0, 1.749, track: "c2")
        let earlier = H.earlierStart(burst, anchor: reported, now: at(2.074))
        let fromEarlier = H.advance(nil, anchor: reported, now: at(2.074), startAt: earlier)
        expectEqual([earlier == at(0), fromEarlier.kind == .start, near(fromEarlier.base, H.startLagSecs), fromEarlier.baseAt == at(0),
                     fromEarlier.segmentAt == at(0), fromEarlier.anchor == reported, fromEarlier.arrivedAt == at(2.074)],
                    [true, true, true, true, true, true, true],
                    "IINA 冷启动: 开播那份和重报挤在一拍到、只读到重报那份时,按事件流见过的开播那份起表(记着的锚点仍是读到的这份)")
        let accurate = H.advance(fromEarlier, anchor: anchor(3.224, 2.899, track: "c2"), now: at(3.021))
        let fromRepeat = H.advance(H.advance(nil, anchor: reported, now: at(2.074)), anchor: anchor(3.224, 2.899, track: "c2"), now: at(3.021))
        expectEqual([accurate.kind == .start, accurate.base == fromEarlier.base, fromRepeat.kind == .seek], [true, true, true],
                    "IINA 冷启动: 之后准的那份跟按开播那份推的只差 0.12 秒,表照走(按重报那份起表时要往前跳 1.6 秒)")
        expectEqual([H.earlierStart([H.Sighting(at: at(0), seenAt: at(0.12))], anchor: reported, now: at(2.074)) == nil,
                     H.earlierStart([H.Sighting(at: at(1.749), seenAt: at(2.3))], anchor: reported, now: at(2.4)) == nil,
                     H.earlierStart(burst, anchor: reported, now: at(3.1)) == nil,
                     H.earlierStart(burst, anchor: anchor(0.066, 1.749, track: "c2"), now: at(2.074)) == nil,
                     H.earlierStart(burst, anchor: anchor(0, 1.749, playing: false, track: "c2"), now: at(2.074)) == nil],
                    [true, true, true, true, true],
                    "IINA 冷启动: 见到时不晚的(热启动)、读到的这份自己、离现在 3 秒以上的、读到的不是在放的 0 秒锚点,都不往前找")

        // 同一串锚点按轮询的节奏过一遍(三份锚点各在第一次读到的那一拍换上),屏上位置不往回走
        H.reset()
        IINAPlayerInfo.reset()
        let polls: [(now: Double, el: Double, at: Double)] = [(2.439, 0, 0.587), (2.69, 0, 0.587), (2.953, 0, 2.795), (3.2, 0, 2.795),
                                                               (3.59, 2.888, 3.334), (3.85, 2.888, 3.334), (4.1, 2.888, 3.334)]
        var shown: [Double] = []
        for p in polls {
            let r = H.reading(track: "c1", playing: true, rate: 1, anchorElapsed: p.el, anchorAt: at(p.at), duration: 6, pid: nil,
                              now: at(p.now))
            shown.append(r?.position ?? -1)
        }
        expectEqual(zip(shown, shown.dropFirst()).allSatisfy { $0.1 >= $0.0 }, true,
                    "IINA 冷启动: 真机那串锚点按轮询过一遍,屏上位置一直往前(重报当跳转用时 2.82 秒那拍跳回 0.16)")
        H.reset()
    }

    // ---- 换文件时新文件的锚点带着上一个文件的位置 ----
    do {
        // 真机 review1203b:Up2 放到头自然连播 Up3,Up3 的第一份锚点报 19.656(Up2 这块表推到那一刻约 19.78),0.57 秒后才报 0
        let up2 = H.Clock(anchor: anchor(0, 80.6, track: "up2"), kind: .start, base: 19.385, baseAt: at(100), precise: true)
        let carried = H.advance(up2, anchor: anchor(19.656, 100.395, track: "up3"), now: at(100.4))
        expectEqual([carried.kind == .carried, carried.sampleAt == nil, !H.wantsSlider(carried, now: at(101)),
                     carried.segmentAt == at(100.395)], [true, true, true, true],
                    "IINA 换文件: 新文件第一份带着上一个文件的位置(跟那块表推的差 0.12 秒),按住、不读滑块")
        let fresh = H.advance(carried, anchor: anchor(0, 100.963, track: "up3"), now: at(100.97))
        expectEqual([fresh.kind == .start, near(fresh.base, H.startLagSecs), fresh.baseAt == at(100.963), fresh.sampleAt == at(100.97)],
                    [true, true, true, true], "IINA 换文件: 等来新文件自己那份 0 秒锚点,按开播补量、读滑块(不当跳转原样用)")
        let again = H.advance(carried, anchor: anchor(19.656, 100.9, track: "up3"), now: at(100.9))
        expectEqual([again.kind == .carried, again.segmentAt == carried.segmentAt], [true, true],
                    "IINA 换文件: 旧位置配新时刻再报一次,接着按住、时限从第一份算")
        expectEqual(H.advance(carried, anchor: anchor(19.656, 100.42, track: "up3"), now: at(102.3)), carried,
                    "IINA 换文件: 同一份锚点在时限内原样交回")
        let expired = H.advance(carried, anchor: anchor(19.656, 100.42, track: "up3"), now: at(100.395 + H.carriedHoldSecs))
        expectEqual([expired.kind == .observed, expired.base == 19.656, expired.baseAt == at(100.42)], [true, true, true],
                    "IINA 换文件: 按满时限还没等来新的一份,照原样用")
        let zero = H.advance(up2, anchor: anchor(0.066, 100.4, track: "up3"), now: at(100.41))
        let own = H.advance(up2, anchor: anchor(73.2, 100.4, track: "up3"), now: at(100.41))
        let sameFile = H.advance(up2, anchor: anchor(21.4, 100.4, track: "up2"), now: at(100.41))
        expectEqual([zero.kind == .start, own.kind == .start, sameFile.kind == .seek], [true, true, true],
                    "IINA 换文件: 从开头的、离上一个文件的位置远的照开播;同一个文件的锚点不算带过来的")
        let pausedPrev = H.advance(nil, anchor: anchor(42, 50, playing: false, track: "up2"), now: at(50))
        expectEqual(H.advance(pausedPrev, anchor: anchor(42.01, 90, track: "up3"), now: at(90.01)).kind, .carried,
                    "IINA 换文件: 上一个文件暂停着时比它停的位置")

        H.reset()
        IINAPlayerInfo.reset()
        let iina = IINAPlayhead.bundleID
        func read(_ track: String, _ el: Double, _ s: Double) {
            _ = H.reading(track: track, playing: true, rate: 1, anchorElapsed: el, anchorAt: at(s), duration: 20, pid: nil,
                          now: at(s + 0.01))
        }
        read("s1", 0, 200)
        read("s2", 10.4, 210)
        let held = [H.holdsCarriedPosition(bundleID: iina, track: "s2"), H.holdsCarriedPosition(bundleID: iina, track: "s1"),
                    H.holdsCarriedPosition(bundleID: PlaybackPlayer.vox.bundleIdentifier, track: "s2")]
        read("s2", 0, 210.6)
        expectEqual(held + [H.holdsCarriedPosition(bundleID: iina, track: "s2")], [true, false, false, false],
                    "IINA 换文件: 按住着时轮询那一拍按在加载(只认 IINA、只认那一首),等来新的一份就放开")
        H.reset()
    }

    // ---- 重新载入同一个文件(列表循环回到开头) ----
    do {
        // 真机 runs/loop1:20 秒的文件放到头,过渡帧(Video、上一圈 19.66 秒)之后 0.54 秒来一份 0 秒锚点,比出声晚约 0.34 秒
        let playing = H.Clock(anchor: anchor(0, 0), kind: .start, base: 0.45, baseAt: at(0))
        let reload = H.advance(playing, anchor: anchor(0, 20.4), now: at(20.41), afterReload: true)
        let seek = H.advance(playing, anchor: anchor(0, 20.4), now: at(20.41))
        let seekMid = H.advance(playing, anchor: anchor(8, 20.4), now: at(20.41), afterReload: true)
        expectEqual([reload.kind == .start, near(reload.base, H.startLagSecs), reload.sampleAt == at(20.41),
                     seek.kind == .seek, near(seek.base, 0), seekMid.kind == .seek, near(seekMid.base, 8)],
                    [true, true, true, true, true, true, true],
                    "IINA 表: 过渡帧之后同一首从开头来的锚点是重新载入,按开播补量、读滑块;没见过渡帧的(跳回开头)、位置不在开头的照跳转")
        I.reset()
        func snap(_ type: String, bundle: String = I.bundleID) -> MediaControlSnapshot {
            var s = MediaControlSnapshot.forReplay(title: "IINA咔哒短", artist: "", duration: 20, elapsedTime: 19.66, playing: true,
                                                   bundleIdentifier: bundle, anchorElapsedTime: 19.66)
            s.mediaType = type
            return s
        }
        I.noteVideoFrame(snap("kMRMediaRemoteNowPlayingInfoTypeAudio"), now: at(9))
        I.noteVideoFrame(snap(I.videoMediaType, bundle: "com.example.player"), now: at(9.5))
        let none = I.sawVideoFrame(since: at(8), now: at(11))
        I.noteVideoFrame(snap(I.videoMediaType), now: at(10))
        expectEqual([none, I.sawVideoFrame(since: at(9), now: at(11)), I.sawVideoFrame(since: at(10.5), now: at(11)),
                     I.sawVideoFrame(since: at(9), now: at(9.9))],
                    [false, true, false, false], "IINA 表: 只记 IINA 报的 Video 那一档,按时间窗问")
        I.reset()
        _ = I.classify(snap(I.videoMediaType), now: at(30))
        expectEqual(I.sawVideoFrame(since: at(29), now: at(31)), true, "IINA 表: 主路径判视频那一下顺手记下")
        I.reset()
    }

    // ---- 滑块校准 ----
    do {
        let start = H.advance(nil, anchor: anchor(0, 0), now: at(0))
        let tick = H.Tick(value: 0.38, at: at(0.6))
        let cal = H.calibrated(start, tick: tick)
        expectEqual([cal.precise, near(cal.base, 0.38 + H.sliderLagSecs), cal.baseAt == at(0.6), cal.sampleAt == at(0.6 + H.followUpSecs),
                     cal.calibrations == 1],
                    [true, true, true, true, true], "IINA 滑块: 跳格那一刻的位置 = 值 + 跳格比出声晚的那截,每段开头隔 0.5 秒再读")
        // 开播后第一下滑块常晚零点几秒,之后那几下才对上;已校准过的只往前纠
        let staleLow = H.calibrated(cal, tick: H.Tick(value: 0.70, at: at(1.1)))
        expectEqual([near(staleLow.base, H.position(cal, now: at(1.1))), staleLow.calibrations == 2, staleLow.sampleAt == at(1.6)],
                    [true, true, true], "IINA 滑块: 这一段校准过之后读到偏小的(界面晚刷新)不往回拉")
        let fresher = H.calibrated(staleLow, tick: H.Tick(value: 1.4, at: at(1.6)))
        expectEqual([near(fresher.base, 1.4 + H.sliderLagSecs), fresher.calibrations == 3, fresher.sampleAt == at(1.6 + H.recheckSecs)],
                    [true, true, true], "IINA 滑块: 读到更靠前的就往前纠,连读三次后隔 5 秒")
        expectEqual([H.quickRecheckDue(cal, now: at(0.7)) == at(1.1), H.quickRecheckDue(cal, now: at(1.2)) == nil,
                     H.quickRecheckDue(fresher, now: at(2)) == nil, H.quickRecheckDue(start, now: at(0)) == nil],
                    [true, true, true, true], "IINA 滑块: 快速复查那几次把时刻交给轮询,慢复查和还没校准的不催")
        let far = H.calibrated(start, tick: H.Tick(value: 30, at: at(0.6)))
        expectEqual([far.precise, far.base == start.base, far.sampleAt == at(0.6 + H.recheckSecs)], [false, true, true],
                    "IINA 滑块: 离表推的差太远不认(读到的不是这一段的滑块),只排下一次读")
        // 两扇窗口各放一个时,另一扇的滑块跳到 1.716、表推 0.082(真机 runs/loop2):差 1.6 秒,不认;真校准的差在 0.6 秒以内
        let loopSeg = H.Clock(anchor: anchor(0, 0), kind: .seek, base: 0, baseAt: at(0))
        let otherWindow = H.calibrated(loopSeg, tick: H.Tick(value: 1.716 - H.sliderLagSecs, at: at(0.082)))
        let lateLoop = H.calibrated(loopSeg, tick: H.Tick(value: 0.662, at: at(0.362)))
        let lateStart = H.calibrated(start, tick: H.Tick(value: 0.75 + H.startLagSecs - 0.55 - H.sliderLagSecs, at: at(0.75)))
        expectEqual([otherWindow.precise, lateLoop.precise, near(lateLoop.base, 0.662 + H.sliderLagSecs), lateStart.precise],
                    [false, true, true, true],
                    "IINA 滑块: 差 1.6 秒的(另一扇窗口的滑块)不认;循环回到开头晚 0.3 秒、开播补过头 0.55 秒照认")
        let fast = H.Clock(anchor: anchor(0, 0, rate: 2), kind: .rate, base: 0, baseAt: at(0), rate: 2)
        expectEqual(near(H.calibrated(fast, tick: H.Tick(value: 1, at: at(0.5))).base, 1 + H.sliderLagSecs * 2), true,
                    "IINA 滑块: 跳格晚的那截按速率换算")
        let paused = H.advance(nil, anchor: anchor(5, 0, playing: false), now: at(0))
        expectEqual(H.calibrated(paused, tick: tick), paused, "IINA 滑块: 暂停着不校准")

        expectEqual([H.missed(start, found: true, now: at(1)).sampleAt == at(1 + H.retrySecs),
                     H.missed(start, found: false, now: at(1)).sampleAt == at(1 + H.recheckSecs),
                     H.missed(start, found: true, now: at(4)).sampleAt == at(4 + H.recheckSecs),
                     H.missed(cal, found: true, now: at(1)).sampleAt == at(1 + H.recheckSecs)],
                    [true, true, true, true], "IINA 滑块: 刚开播、找到了却没跳(界面定时器还没走)隔 0.5 秒再试,3 秒后、找不到、已校准的隔 5 秒")
        // 锁屏、没有界面在用位置(02 章决策 416):一段开头那三次照读,之后不复查;解锁那一刻就该读。
        var settled = start
        for i in 1...H.quickCalibrations { settled = H.calibrated(settled, tick: H.Tick(value: H.position(settled, now: at(Double(i))), at: at(Double(i)))) }
        let lost = H.missed(start, found: false, now: at(6))
        expectEqual([H.wantsSlider(start, now: at(0), away: true), H.wantsSlider(cal, now: at(5.6), away: true),
                     settled.calibrations == H.quickCalibrations, H.wantsSlider(settled, now: at(8.5), away: true),
                     H.wantsSlider(lost, now: at(11.1), away: true)],
                    [true, true, true, false, false], "IINA 锁屏: 一段开头那几次照样校准,之后不复查")
        expectEqual([H.wantsSlider(settled, now: at(60)), H.wantsSlider(lost, now: at(60)), H.wantsSlider(settled, now: at(4))], [true, true, false],
                    "IINA 解锁: 停着的复查当场补,没到 5 秒的照旧等")
        let halted = H.advance(settled, anchor: H.Anchor(track: settled.anchor.track, elapsed: 30, at: at(30), playing: false, rate: 0), now: at(30))
        expectEqual([H.wantsSlider(halted, now: at(60), away: true), H.wantsSlider(halted, now: at(60))], [false, false],
                    "IINA 锁屏: 暂停着锁屏、解锁都不读")
        expectEqual([H.wantsSlider(start, now: at(0)), H.wantsSlider(cal, now: at(1)), H.wantsSlider(cal, now: at(5.6))],
                    [true, false, true], "IINA 滑块: 到点才读")
        expectEqual([H.pendingCheck(at(1), sampling: true, now: at(2)) == at(2.1), H.pendingCheck(at(1), sampling: false, now: at(2)) == nil,
                     H.pendingCheck(at(3), sampling: true, now: at(2)) == at(3)], [true, true, true],
                    "IINA 滑块: 补查到点时还在读就隔 0.1 秒再查,读完了就不排")
        expectEqual(near(H.seconds(percent: 68.86366456306303, duration: 150), 103.29549684, 1e-6), true, "IINA 滑块: 值是百分比,换成秒")
        expectEqual([H.isForwardTick(before: 0.5, after: 0.55, duration: 150), H.isForwardTick(before: 46.4, after: 0.0124, duration: 20),
                     H.isForwardTick(before: 10, after: 11, duration: 150), H.isForwardTick(before: 3, after: 3, duration: 150)],
                    [true, false, false, false], "IINA 滑块: 只认往前走、一格不到 1 秒的跳格(换文件那一下从上一首的值跳回 0 不算)")
        expectEqual([H.isPercentSlider(min: 0, max: 100), H.isPercentSlider(min: 0, max: 194.12),
                     H.isPercentSlider(min: nil, max: 100)], [true, false, false],
                    "IINA 滑块: 只认 0~100 的滑块")
    }

    // ---- 回放:真机录到的开播锚点(咔哒文件,不读滑块)按表推的位置对真值 ----
    do {
        // (开播锚点的时刻、它报的位置、咔哒对出来的真起点时刻),动作分别是点播、自然连播两次、上一首、下一首
        // 点播、自然连播两次、上一首、下一首;拔掉滑块那一轮的替换载入两次、自然连播、上一首
        let starts: [(at: Double, el: Double, truth: Double)] = [(1.636, 0, 1.323), (12.557, 0, 12.189), (23.673, 0.15, 23.274),
                                                                  (37.871, 0.345, 37.394), (45.714, 0.066, 45.149),
                                                                  (0.605, 0, -0.199), (9.628, 0.008, 9.07), (17.429, 0, 16.869),
                                                                  (26.652, 0, 26.083)]
        var errors: [Double] = []
        for (i, s) in starts.enumerated() {
            let c = H.advance(nil, anchor: anchor(s.el, s.at, track: "t\(i)"), now: at(s.at + 0.01))
            errors.append(H.position(c, now: at(s.at + 2)) - (s.at + 2 - s.truth))
        }
        expectEqual(errors.allSatisfy { abs($0) < 0.4 }, true, "IINA 回放: 滑块读不到时补固定一截,九次开播都落在 ±0.4 秒内(不补时晚 0.13~0.8)")
        let raw = starts.map { s in s.el + 2 - (s.at + 2 - s.truth) }
        expectEqual(raw.allSatisfy { $0 < -0.1 }, true, "IINA 回放: 原样用锚点每次都慢 0.1 秒以上")
    }

    // ---- 登记与接线契约 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func sourceText(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let iina = PlaybackPlayer.iina
        expectEqual([iina.bundleIdentifier == "com.colliderli.iina", iina.positionTierID == "precise", iina.republishesZeroAnchor,
                     iina.needsAccessibilityPermission, !iina.needsAutomationPermission, !iina.needsFullDiskAccess,
                     iina.accessibilityUse == .calibratesAndPressesRepeat, iina.nativeLyricSource == "localfile"],
                    [true, true, true, true, true, true, true, true], "IINA 登记: precise 档、0 秒锚点会重报、只要辅助功能(读滑块、按音乐模式窗口的键)、本地歌词")
        expectEqual([LocalPlaybackSource.resumeReadingNeverLeads(bundleID: iina.bundleIdentifier),
                     LocalPlaybackSource.learnsAnchorLag(bundleID: iina.bundleIdentifier),
                     LocalPlaybackSource.snapsToReportedPosition(bundleID: iina.bundleIdentifier),
                     TornTrackHold.arrivesWhole(bundle: iina.bundleIdentifier),
                     PlayerOpenFile.bundleIDs.contains(iina.bundleIdentifier),
                     PlayerOpenFile.checksPlayingFileBundleIDs.contains(iina.bundleIdentifier),
                     CoverArtReplacementGate.missingArtworkUsesMatchedCover(bundleID: iina.bundleIdentifier),
                     CoverArtReplacementGate.systemNeverHasArtwork(bundleID: iina.bundleIdentifier)],
                    [true, false, true, true, true, true, true, false],
                    "IINA 登记: 恢复不封顶、不学锚点滞后、校准直接对齐、整帧不按撕裂、按开着的文件认、命中记下的文件时核它还开着、没封面用匹配到的")
        expectEqual([MusicPlaybackController.supportsExtendedControls(.iina), MusicPlaybackController.supportsRepeatOne(.iina),
                     MusicPlaybackController.supportsFavorite(.iina)], [true, true, false],
                    "IINA 登记: 有两种循环(含单曲),没有喜欢")
        expectEqual(KnownPlaceholderArtwork.entries.contains {
            $0.player == iina.bundleIdentifier && $0.byteCount == 18476
                && $0.sha256Hex == "ac594375815506c9ec8de73e2fd1a8ab0e13995b6a334b5d6c03eb577af06a39"
        }, true, "IINA 登记: 没嵌封面时它推的 QuickLook 音符图登记成占位图")

        let client = sourceText("LyrimuseCore/Local/MediaControlClient.swift")
        expectEqual([sourceHas(client, "let iina = bundleID == IINAPlayhead.bundleID && !isRadio\n            && !IINAPlayerInfo.isVideo(bundleID: bundleID, mediaType: raw.mediaType)"),
                     sourceHas(client, "cog?.position, iina?.position,"),
                     sourceHas(client, "if iina?.precise == true { snapshot.positionIsPrecise = true }"),
                     sourceHas(client, "?? iina?.dueBy ??"),
                     sourceHas(client, "|| swinsian != nil || iina != nil"),
                     sourceHas(client, "snapshot.mediaType = raw.mediaType"),
                     sourceHas(client, "|| IINAPlayerInfo.classify(snapshot) == .video"),
                     sourceHas(client, "|| IINAPlayerInfo.classify(snapshot) == .loading\n"
                                       + "|| IINAPlayhead.holdsCarriedPosition(bundleID: bundleID, track: snapshot.trackKey) else { return false }"),
                     sourceHas(client, "snapshot.mediaType = probed.mediaType")],
                    [true, true, true, true, true, true, true, true, true],
                    "IINA 接线: 解码换成 IINAPlayhead 的位置(视频不过)、带上媒体类型、视频不当歌、过渡帧和带着上一个文件位置的那份按在加载、"
                        + "单问那份照带类型")
        expectEqual(client.components(separatedBy: "snapshot = iinaProbedSnapshot(probed.snapshot, anchor: probed.anchor, now: now)").count - 1, 2,
                    "IINA 接线: 焦点回退第二级和暂停焦点顶替两处都过同一块表")
        expectEqual(sourceHas(sourceText("LyrimuseCore/Local/IINAPlayhead.swift"),
                              "guard !SourceKnockout.isOut(.iinaSlider), AXIsProcessTrusted() else { return false }"), true,
                    "IINA 接线: 拔腿 iina-slider 关掉滑块")
        let playhead = sourceText("LyrimuseCore/Local/IINAPlayhead.swift")
        expectEqual([sourceHas(playhead, "let newTrack = state.withLock { $0?.anchor.track != track }"),
                     sourceHas(playhead, "earlierStart(MediaControlClient.zeroAnchorSightings(trackKey: track), anchor: anchor, now: now)"),
                     sourceHas(client, "guard key.hasPrefix(head), let at = parseTimestamp(String(key.dropFirst(head.count))) else { return nil }")],
                    [true, true, true], "IINA 接线: 换了一首时按事件流记着的 0 秒锚点找开播那份,交给那块表")
        expectEqual(SourceKnockout.Leg(rawValue: "iina-slider"), .iinaSlider, "IINA 接线: 深链里的名字")
        expectEqual(sourceHas(sourceText("../native/nowplaying-clients/nowplaying-clients.m"),
                              "if ([mediaType isKindOfClass:NSString.class] && mediaType.length > 0) out[@\"mediaType\"] = mediaType;"), true,
                    "IINA 接线: 单问的 helper 交回媒体类型")
    }

    // ---- 音乐模式窗口上的键、循环档、待播列表、继续播放(02 章决策 316)----
    do {
        // 子元素次序是播放键、上一首、下一首,按横坐标排才是一行里的左中右
        let row = [CGRect(x: 160, y: 300, width: 30, height: 30), CGRect(x: 100, y: 302, width: 30, height: 30),
                   CGRect(x: 220, y: 299, width: 30, height: 30)]
        expectEqual([C.transportIndex(.previousTrack, frames: row), C.transportIndex(.playPause, frames: row),
                     C.transportIndex(.nextTrack, frames: row)], [1, 0, 2],
                    "IINA 播放键: 同一行三颗从左到右是上一首、播放 / 暂停、下一首")
        var tilted = row
        tilted[2].origin.y = 340
        var stacked = row
        stacked[2].origin.x = 100
        expectEqual([C.transportIndex(.playPause, frames: Array(row.prefix(2))),
                     C.transportIndex(.playPause, frames: row + [CGRect(x: 280, y: 300, width: 30, height: 30)]),
                     C.transportIndex(.nextTrack, frames: tilted), C.transportIndex(.nextTrack, frames: stacked)],
                    [nil, nil, nil, nil], "IINA 播放键: 不是正好三颗、不在同一行、横坐标重了都认不出,不按")
        for (raw, command) in [(Command.playPause.rawValue, Command.playPause), (Command.nextTrack.rawValue, .nextTrack),
                               (Command.previousTrack.rawValue, .previousTrack)] {
            expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: true,
                                                             directQueryFallback: .iina, mediaControlCommand: raw),
                        Route.menuAccessibility(.iina, command), "IINA 失焦: \(raw) 按音乐模式窗口上的键")
        }
        expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: true,
                                                         directQueryFallback: .iina, mediaControlCommand: "seek"),
                    Route.withheld, "IINA 失焦: 跳转没有通路")
        for (raw, command) in [(Command.playPause.rawValue, Command.playPause), (Command.nextTrack.rawValue, .nextTrack)] {
            expectEqual([MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: true,
                                                              directQueryFallback: .iina, mediaControlCommand: raw, menuTargetMissing: true),
                         MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: true,
                                                              directQueryFallback: .iina, mediaControlCommand: raw, menuTargetMissing: false)],
                        [Route.withheld, Route.menuAccessibility(.iina, command)],
                        "IINA 失焦: 音乐模式窗口不在时 \(raw) 不发、画灰(跟别家没有通路一样),在时照按窗口上的键")
        }
        expectEqual(MusicPlaybackController.controlRoute(exclusivelyAppleMusic: false, focusFallback: nil, focusHeldElsewhere: false,
                                                         directQueryFallback: .iina, mediaControlCommand: Command.playPause.rawValue,
                                                         menuTargetMissing: true),
                    Route.mediaControl, "IINA 失焦: 焦点在它身上时不看音乐模式窗口,照走 media-control")
        expectEqual([MusicPlaybackController.menuTargetMissing(directQueryTarget: .iina, iinaMusicWindowOpen: false),
                     MusicPlaybackController.menuTargetMissing(directQueryTarget: .iina, iinaMusicWindowOpen: true),
                     MusicPlaybackController.menuTargetMissing(directQueryTarget: .iina, iinaMusicWindowOpen: nil),
                     MusicPlaybackController.menuTargetMissing(directQueryTarget: .qqMusic, iinaMusicWindowOpen: false),
                     MusicPlaybackController.menuTargetMissing(directQueryTarget: nil, iinaMusicWindowOpen: false)],
                    [true, false, false, false, false],
                    "IINA 失焦: 只有回退目标是 IINA、最近一次看到音乐模式窗口关着才算键不在;没看过当在,别家不受影响")
        expectEqual([C.shouldRecheckMusicWindow(lastCheckedAt: nil, now: at(5)), C.shouldRecheckMusicWindow(lastCheckedAt: at(5), now: at(5.5)),
                     C.shouldRecheckMusicWindow(lastCheckedAt: at(5), now: at(6)), C.shouldRecheckMusicWindow(lastCheckedAt: at(5), now: at(4))],
                    [true, false, true, true], "IINA 失焦: 音乐模式窗口隔 1 秒才再看一次,时钟往回拨了重看")

        expectEqual([C.mode(fileLoop: false, playlistLoop: false), C.mode(fileLoop: true, playlistLoop: false),
                     C.mode(fileLoop: false, playlistLoop: true), C.mode(fileLoop: true, playlistLoop: true)],
                    [.list, .repeatOne, .repeatAll, .repeatOne], "IINA 循环: 菜单两项的勾 → 档位,两项都勾按单文件")
        expectEqual([C.presses(from: .list, to: .repeatOne), C.presses(from: .list, to: .repeatAll), C.presses(from: .repeatAll, to: .list),
                     C.presses(from: .repeatOne, to: .list), C.presses(from: .repeatAll, to: .repeatAll), C.presses(from: .list, to: .shuffle)],
                    [1, 2, 1, 2, 0, nil], "IINA 循环: 一下进一档(不循环 → 单文件 → 播放列表 → 不循环),随机写不了")
        /// 桩:按一下真档位进一格,读回要晚 `lag` 次才变;`stuck` 时按了不动;`blind` 时一直读不出。
        func drive(_ target: C.Mode, from start: C.Mode, lag: Int, stuck: Bool = false, blind: Bool = false) -> String {
            var truth = start, shown = start, delay = 0, presses = 0
            let end = C.pressUntil(target, from: start, polls: 15, pollInterval: 0, read: {
                if delay > 0 { delay -= 1 } else { shown = truth }
                return blind ? nil : shown
            }, press: {
                presses += 1
                guard !stuck else { return }
                truth = C.cycle[(C.cycle.firstIndex(of: truth)! + 1) % C.cycle.count]
                delay = lag
            })
            return "\(end.rawValue)/\(presses)"
        }
        expectEqual([drive(.repeatOne, from: .list, lag: 0), drive(.repeatAll, from: .list, lag: 5), drive(.list, from: .repeatOne, lag: 5),
                     drive(.list, from: .list, lag: 0)],
                    ["\(C.Mode.repeatOne.rawValue)/1", "\(C.Mode.repeatAll.rawValue)/2", "\(C.Mode.list.rawValue)/2", "\(C.Mode.list.rawValue)/0"],
                    "IINA 循环: 每按一下等勾变了再按下一下(勾晚到也不多进一档)")
        expectEqual([drive(.repeatAll, from: .list, lag: 0, stuck: true), drive(.repeatAll, from: .list, lag: 30),
                     drive(.repeatAll, from: .list, lag: 0, blind: true)],
                    ["\(C.Mode.list.rawValue)/1", "\(C.Mode.list.rawValue)/1", "\(C.Mode.list.rawValue)/1"],
                    "IINA 循环: 按了一直没变(或读不出)就停,不重按")

        for path in ["/tmp/a&b=c.mp3", "/Users/x/Music/IINA 测试/a+b#c?.flac", "/tmp/100%.m4a"] {
            let url = C.openURL(path: path)
            let parts = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            expectEqual([parts?.scheme, parts?.host, parts?.queryItems?.count.description, parts?.queryItems?.first?.name,
                         parts?.queryItems?.first?.value.flatMap { URL(string: $0)?.path }],
                        ["iina", "open", "1", "url", path], "IINA 继续播放: iina://open 带的文件地址原样解得回来(\(path))")
        }

        let disk: Set<String> = Set((0..<20).map { "/m/\($0).mp3" } + ["/m/sub/x.mp3"])
        let menuEntries = ["0.mp3", "放过的写标题", "2.mp3", "", "sub/x.mp3", "不在了.mp3", "6.mp3"] + (7..<20).map { "\($0).mp3" }
        func window(_ current: Int, wrap: Bool, entries: [String] = menuEntries) -> [String] {
            IINAPlaylist.window(entries: entries, current: current, currentFile: "/m/当前.mp3", directory: "/m", wrap: wrap,
                                exists: { disk.contains($0) })
        }
        let n = IINAPlaylist.ahead + 1
        expectEqual([window(0, wrap: false), window(15, wrap: false), window(15, wrap: true), window(2, wrap: true, entries: Array(menuEntries.prefix(3))),
                     window(20, wrap: true)],
                    [["/m/当前.mp3", "/m/2.mp3"] + (6..<(6 + n - 2)).map { "/m/\($0).mp3" },
                     ["/m/当前.mp3"] + (16..<20).map { "/m/\($0).mp3" },
                     ["/m/当前.mp3"] + (16..<20).map { "/m/\($0).mp3" } + ["/m/0.mp3", "/m/2.mp3"] + (6..<(6 + n - 7)).map { "/m/\($0).mp3" },
                     ["/m/当前.mp3", "/m/0.mp3"], []],
                    "IINA 待播: 当前这首用开着的文件、之后的按文件夹拼(写成标题的、带斜杠的、空的、不在的跳过),最多 ahead+1 首,列表循环接回开头且不绕回自己,序号越界为空")
        let tagged = IINAPlaylist.track(path: "/m/x.mp3",
                                        tags: LocalAudioFileTags(title: "Happy Boy", artist: "Mezzamo", album: "Everything you", duration: 40))
        let named = IINAPlaylist.track(path: "/m/Mezzamo - Happy Boy.mp3", tags: nil)
        expectEqual(["\(tagged.title)|\(tagged.artist)|\(tagged.album)|\(tagged.duration)|\(tagged.file)",
                     "\(named.title)|\(named.artist)|\(named.album)|\(named.duration)|\(named.file)"],
                    ["Happy Boy|Mezzamo|Everything you|40.0|/m/x.mp3", "Happy Boy|Mezzamo||0.0|/m/Mezzamo - Happy Boy.mp3"],
                    "IINA 待播: 有标签用标签,没标签按文件名拆(跟真放到时认的同一套)")
        expectEqual([IINAPlaylist.repeating(.repeatAll), IINAPlaylist.repeating(.repeatOne), IINAPlaylist.repeating(.list),
                     IINAPlaylist.repeating(.shuffle), IINAPlaylist.repeating(nil)],
                    ["all", "one", "off", nil, nil], "IINA 待播: 循环档交给引擎的写法,读不出不写")

        let resources = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrimuse-iina-strings-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
        let files: [(String, String)] = [("en.lproj", "\"mini_player.loop\" = \"Repeat\";\n\"other\" = \"x\";\n"),
                                         ("zh-Hans.lproj", "/* 注释 */\n\"mini_player.loop\" = \"重复\";\n"),
                                         ("fr.lproj", "\"other\" = \"y\";\n"),
                                         ("ja.lproj", "\"mini_player.loop\" = \"\";\n"),
                                         ("notes", "\"mini_player.loop\" = \"不是语言目录\";\n")]
        for (dir, text) in files {
            let folder = resources.appendingPathComponent(dir)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? text.write(to: folder.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        }
        expectEqual(IINALocalized.values(in: resources, table: "Localizable", key: "mini_player.loop"), ["Repeat", "重复"],
                    "IINA 界面文字: 收齐各 .lproj 里同一个键的写法,空的、不是语言目录的不算")
        try? FileManager.default.removeItem(at: resources)

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func sourceText(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let controls = sourceText("LyrimuseCore/Local/IINAControls.swift")
        let menu = sourceText("LyrimuseCore/Local/PlaybackMenuControl.swift")
        let controller = sourceText("LyrimuseCore/Local/MusicPlaybackController.swift")
        let idle = sourceText("lyrimuse/UI/IdlePlaybackActions.swift")
        let openFile = sourceText("LyrimuseCore/Local/PlayerOpenFile.swift")
        let client = sourceText("LyrimuseCore/Local/MediaControlClient.swift")
        expectEqual([sourceHas(openFile, "collapsesDuplicateValues: bundleID == IINAPlayerInfo.bundleID,"),
                     sourceHas(openFile, "found?.identity = IINAPlayerInfo.collapsingDuplicateValues(identity)"),
                     sourceHas(client, "let identified = IINAPlayerInfo.collapsingDuplicateValues(in: RepeatedTagValues.applied(\n            to: PlayerOpenFile.applied("),
                     sourceHas(client, "IINAControls.refreshMusicWindow(pid: snapshot.processIdentifier.map { pid_t($0) }, now: now)"),
                     sourceHas(controller, "iinaMusicWindowOpen: IINAControls.musicWindowOpen()"),
                     sourceHas(controls, "noteMusicWindow(open: found != nil, at: Date())"),
                     sourceHas(client, "IINAPlayerInfo.noteVideoFrame(probed, now: now)"),
                     sourceHas(sourceText("LyrimuseCore/Local/IINAPlayhead.swift"),
                               "let next = advance(s, anchor: anchor, now: now, afterReload: reload, startAt: startAt)")],
                    [true, true, true, true, true, true, true, true],
                    "IINA 接线: 按开着的文件记下的身份收多值、快照链收多值、单问时看音乐模式窗口、判通路读它、按键时顺手记")
        expectEqual([sourceHas(menu, "if player == .iina { return IINAControls.press(command) }"),
                     sourceHas(menu, "guard players.contains(player), player != .soda, player != .iina, player != .anyListen, player != .bodian else {"),
                     controller.components(separatedBy: "IINAControls.readSettableMode().map { PlaybackModeState(mode: $0, options: IINAControls.options) }").count - 1 == 2,
                     sourceHas(controller, "case .iina:\n            return IINAControls.setMode(mode)"),
                     sourceHas(controls, "guard let pid = PlayerProcess.pid(bundleID: bundleID), musicWindow(pid: pid) != nil else { return nil }"),
                     sourceHas(controls, "configuration.activates = false"),
                     sourceHas(idle, "case .iina: IINAControls.resumableFile() != nil"),
                     sourceHas(idle, "ok = await IINAControls.resume()")],
                    [true, true, true, true, true, true, true, true],
                    "IINA 接线: 失焦按窗口上的键(不翻菜单)、循环键只在音乐模式窗口开着时给、继续播放在后台打开上次的文件")
    }

    // ---- 一个标签存了几份值(「;」连着) ----
    do {
        let iina = I.bundleID
        let eason = "\u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8};陈奕迅"
        let cloudy = "\u{D2}\u{F5}\u{CC}\u{EC}\u{BF}\u{EC}\u{C0}\u{D6};阴天快乐"
        let rice = "rice & shine;rice & shine"
        expectEqual([I.collapsingDuplicateValues(eason), I.collapsingDuplicateValues(cloudy), I.collapsingDuplicateValues(rice),
                     I.collapsingDuplicateValues(" 陈奕迅 ; 陈奕迅 ")],
                    ["陈奕迅", "阴天快乐", "rice & shine", "陈奕迅"],
                    "IINA 多值标签: GBK 乱码那份和正确那份、同一份写两遍,收成一份")
        expectEqual([I.collapsingDuplicateValues("周杰伦;方文山"), I.collapsingDuplicateValues("M\u{F6}tley Cr\u{FC}e;Motley Crue"),
                     I.collapsingDuplicateValues("Hello;"), I.collapsingDuplicateValues(";"), I.collapsingDuplicateValues("阴天快乐"),
                     I.collapsingDuplicateValues("\u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8};周杰伦")],
                    ["周杰伦;方文山", "M\u{F6}tley Cr\u{FC}e;Motley Crue", "Hello;", ";", "阴天快乐",
                     "\u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8};周杰伦"],
                    "IINA 多值标签: 几份不一样(真的几位歌手、西文、乱码还原后对不上)、只有一份的原样留着")
        expectEqual([I.collapsingDuplicateValues("IINA换行\t标签\r\n第二行"), I.collapsingDuplicateValues("Lyrimuse测试\n嘉宾"),
                     I.collapsingDuplicateValues("A  B"), I.collapsingDuplicateValues("陈奕迅;\n陈奕迅"),
                     I.collapsingDuplicateValues("主持\t嘉宾"), I.collapsingDuplicateValues("上半\r下半")],
                    ["IINA换行 标签 第二行", "Lyrimuse测试 嘉宾", "A  B", "陈奕迅", "主持 嘉宾", "上半 下半"],
                    "IINA 标签: 换行、回车、制表符折成一个空格(屏上不叠成几行),没有这几种字符的双空格不动")
        var joined = MediaControlSnapshot.forReplay(title: cloudy, artist: eason, album: rice, duration: 260.5, elapsedTime: 3, playing: true,
                                                    bundleIdentifier: iina, anchorElapsedTime: 3)
        joined.processIdentifier = 4242
        joined.mediaType = "kMRMediaRemoteNowPlayingInfoTypeAudio"
        joined.positionIsPrecise = true
        let collapsed = I.collapsingDuplicateValues(in: joined)
        expectEqual([collapsed?.title, collapsed?.artist, collapsed?.album, collapsed?.processIdentifier.map { String($0) }, collapsed?.mediaType,
                     collapsed?.positionIsPrecise.map { "\($0)" }, collapsed?.duration.map { "\($0)" }],
                    ["阴天快乐", "陈奕迅", "rice & shine", "4242", "kMRMediaRemoteNowPlayingInfoTypeAudio", "true", "260.5"],
                    "IINA 多值标签: 快照里歌名、歌手、专辑收成一份,进程号、媒体类型、精确标记照留")
        var foreignJoined = joined
        foreignJoined.bundleIdentifier = "com.example.player"
        expectEqual([I.collapsingDuplicateValues(in: foreignJoined)?.artist, I.collapsingDuplicateValues(in: foreignJoined)?.title],
                    [eason, cloudy], "IINA 多值标签: 别的播放器原样放过")
        expectEqual([PlayerArtistFix.correctedTrackKey(bundle: iina, artist: eason, title: cloudy, state: nil),
                     collapsed?.identityKey,
                     PlayerArtistFix.correctedTrackKey(bundle: "com.example.player", artist: eason, title: cloudy, state: nil)],
                    ["陈奕迅|阴天快乐", "陈奕迅|阴天快乐", "\(eason)|\(cloudy)"],
                    "IINA 多值标签: 独立取回的封面载荷(原样那份)跟收过的快照算出同一个身份,别家不变")
        let queued = IINAPlaylist.track(path: "/m/陈奕迅 - 阴天快乐.mp3",
                                        tags: LocalAudioFileTags(title: cloudy, artist: eason, album: rice, duration: 260.5))
        expectEqual("\(queued.artist)|\(queued.title)|\(queued.album)", "陈奕迅|阴天快乐|rice & shine",
                    "IINA 多值标签: 待播那份跟真放到时认的是同一个身份")
    }
}
