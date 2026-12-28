import CoreGraphics
import Foundation
import ImageIO
import LyrimuseCore

private typealias A = AppleMusicLocalFile
private typealias F = PlaybackStateFile
private typealias T = TornTrackHold

/// 播放状态文件(App 写、引擎读):契约样例 / 序号与位置状态机 / 撕裂快照守卫 / 封面标识。
/// 样例 `shared/testdata/playback-state/` 与引擎的 appstate_test.go 共用。
@MainActor
func runPlaybackStateTests() {

    // ---- 契约样例:解码再编码,逐键与样例一致(字段名拼错一个就对不上) ----
    let dir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("shared/testdata/playback-state")
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
    expectEqual(names.count >= 10, true, "播放状态样例: 读得到 shared/testdata/playback-state 下的样例")
    for name in names {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
              let fixture = try? JSONSerialization.jsonObject(with: data) as? NSDictionary else {
            expectEqual(false, true, "播放状态样例 \(name): 是合法 JSON")
            continue
        }
        let record = try? JSONDecoder().decode(F.Record.self, from: data)
        expectEqual(record != nil, true, "播放状态样例 \(name): App 解得开")
        guard let record, let reencoded = F.encode(record),
              let again = try? JSONSerialization.jsonObject(with: reencoded) as? NSDictionary else { continue }
        expectEqual(again.isEqual(fixture), true, "播放状态样例 \(name): 再编码与样例逐键一致")
    }

    // ---- 序号与位置状态机 ----
    let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    func input(_ title: String = "honeybee", playing: Bool = true, pos: Double?, duration: Double? = 223.5,
               player: String = "com.spotify.client") -> F.Input {
        F.Input(player: player, title: title, artist: "Olivia Rodrigo", album: "you seem pretty sad",
                raw: F.Tags(title: title, artist: "Olivia Rodrigo", album: "you seem pretty sad"),
                appliedFixRev: 0, playing: playing, durationSecs: duration, positionSecs: pos)
    }
    var tracker = F.Tracker()
    let c1 = tracker.advance(input(pos: 0.5), now: t0)
    expectEqual(c1.state, .playing, "播放状态: 在播写 playing")
    expectEqual(c1.track?.playSeq, 1, "播放状态: 第一首 play_seq = 1")
    expectEqual(c1.position?.anchorSeq, 1, "播放状态: 第一份位置 anchor_seq = 1")
    expectEqual(c1.position?.secs, 0.5, "播放状态: 位置原样写出")
    expectEqual(c1.position?.rate, 1, "播放状态: 在播 rate = 1")
    expectEqual(c1.track?.spotifyTrackID, nil, "播放状态: 没有 Spotify 曲目 ID 时不写")
    var spotifyTracker = F.Tracker()
    var withSpotifyID = input(pos: 0.5)
    withSpotifyID.spotifyTrackID = "4iJyoBOLtHqaGxP12qzhQI"
    expectEqual(spotifyTracker.advance(withSpotifyID, now: t0).track?.spotifyTrackID, "4iJyoBOLtHqaGxP12qzhQI",
                "播放状态: Spotify 曲目 ID 原样写进 track")
    var amazonTracker = F.Tracker()
    var withAmazonID = input(pos: 0.5, player: "com.amazon.music")
    withAmazonID.amazonTrackID = "asin://B09GYHYMRR"
    expectEqual(amazonTracker.advance(withAmazonID, now: t0).track?.amazonTrackID, "asin://B09GYHYMRR",
                "播放状态: Amazon 日志曲目标识原样写进 track")
    let c2 = tracker.advance(input(pos: 2.5), now: t0.addingTimeInterval(2))
    expectEqual(c2, c1, "播放状态: 连续播放不重写位置(读方外推),整份内容不变")
    let c3 = tracker.advance(input(pos: 2.6), now: t0.addingTimeInterval(2))
    expectEqual(c3, c1, "播放状态: 差不到 0.25 秒不重写位置")
    let c4 = tracker.advance(input(pos: 6.0), now: t0.addingTimeInterval(4))
    expectEqual(c4.position?.anchorSeq, 2, "播放状态: 位置跳了 1.5 秒,anchor_seq 加一")
    expectEqual(c4.position?.secs, 6.0, "播放状态: 跳变后写新位置")
    expectEqual(c4.track?.playSeq, 1, "播放状态: 位置跳变不算重新起播")
    let c5 = tracker.advance(input(playing: false, pos: 7.5), now: t0.addingTimeInterval(6))
    expectEqual(c5.state, .paused, "播放状态: 暂停写 paused")
    expectEqual(c5.position?.rate, 0, "播放状态: 暂停 rate = 0")
    expectEqual(c5.position?.anchorSeq, 3, "播放状态: 暂停(速率变了)anchor_seq 加一")
    let idle = tracker.advance(.idle(), now: t0.addingTimeInterval(8))
    expectEqual(idle, .idle, "播放状态: 没有曲目写 idle")
    let c6 = tracker.advance(input(pos: 7.5), now: t0.addingTimeInterval(20))
    expectEqual(c6.track?.playSeq, 1, "播放状态: 停播后回到同一首,play_seq 不加(会话续接交给引擎)")
    expectEqual(c6.position?.anchorSeq, 4, "播放状态: 停播后回来重新写位置")
    let c7 = tracker.advance(input("stupid song", pos: 0.2), now: t0.addingTimeInterval(30))
    expectEqual(c7.track?.playSeq, 2, "播放状态: 换歌 play_seq 加一")
    expectEqual(c7.position?.anchorSeq, 5, "播放状态: 换歌重写位置")
    // 单曲循环:上一拍已过 90%,这一拍回到开头 10 秒内。
    _ = tracker.advance(input("stupid song", pos: 205, duration: 210), now: t0.addingTimeInterval(240))
    let loop = tracker.advance(input("stupid song", pos: 1.5, duration: 210), now: t0.addingTimeInterval(246))
    expectEqual(loop.track?.playSeq, 3, "播放状态: 单曲循环重新起播 play_seq 加一")
    let seekBack = tracker.advance(input("stupid song", pos: 3, duration: 210), now: t0.addingTimeInterval(250))
    expectEqual(seekBack.track?.playSeq, 3, "播放状态: 起播之后再往回拖一点不算重新起播")
    expectEqual(F.Tracker.loopRestarted(previous: 100, current: 3, durationSecs: 210, playing: true), false,
                "播放状态: 从中段拖回开头不算单曲循环")
    expectEqual(F.Tracker.loopRestarted(previous: 200, current: 210, durationSecs: 210, playing: true), false,
                "播放状态: 位置到了 / 越过曲长不算重新起播,要真回到开头")
    var stuck = F.Tracker()
    _ = stuck.advance(input("ring finger", pos: 270, duration: 284), now: t0)
    let stuckSeqs = (1...5).map { i in
        stuck.advance(input("ring finger", pos: 284 + Double(i), duration: 284), now: t0.addingTimeInterval(Double(i) * 2)).track?.playSeq
    }
    expectEqual(Set(stuckSeqs), [1], "播放状态: 位置读数卡在曲末连着几拍,play_seq 不动")
    expectEqual(F.Tracker.loopRestarted(previous: 200, current: 2, durationSecs: 210, playing: false), false,
                "播放状态: 暂停中不判单曲循环")
    expectEqual(F.Tracker.loopRestarted(previous: 200, current: 2, durationSecs: nil, playing: true), false,
                "播放状态: 不知道曲长不判单曲循环")
    // 在播但还没有位置(没有时长的那一拍)。
    var fresh = F.Tracker()
    let noPos = fresh.advance(input(pos: nil, duration: nil), now: t0)
    expectEqual(noPos.position == nil, true, "播放状态: 没有位置就不写位置")
    expectEqual(noPos.track?.playSeq, 1, "播放状态: 没有位置照样认曲目")
    let firstPos = fresh.advance(input(pos: 1.0), now: t0.addingTimeInterval(1))
    expectEqual(firstPos.position?.anchorSeq, 1, "播放状态: 有了位置就写第一份")

    // ---- 封面标识带着当时的 play_seq ----
    var art = F.Tracker()
    _ = art.advance(input(pos: 0.5), now: t0)
    art.noteArtwork(sha256: "aa", mime: "image/jpeg", bytes: 10)
    expectEqual(art.currentArtwork?.playSeq, 1, "播放状态: 封面记着它属于哪一首")
    let afterSwitch = art.advance(input("stupid song", pos: 0.1), now: t0.addingTimeInterval(5))
    expectEqual(afterSwitch.artwork?.playSeq, 1, "播放状态: 换歌后新封面没到时,旧封面的 play_seq 还是上一首")
    expectEqual(afterSwitch.track?.playSeq, 2, "播放状态: 读方据 play_seq 不一致认出封面属于上一首")
    art.noteArtwork(sha256: nil, mime: "", bytes: 0)
    expectEqual(art.currentArtwork == nil, true, "播放状态: 确认没有封面就清掉")

    // ---- 顶层记录 ----
    let rec = F.Record(content: c1, appPID: 4321, appStartedAtMs: 1_790_000_000_000, seq: 1, writtenAtMs: 1_790_000_000_100)
    let recJSON = F.encode(rec).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    expectEqual(recJSON["schema"] as? Int, F.schema, "播放状态: 记录带契约版本")
    expectEqual(recJSON["holding"] == nil, true, "播放状态: 不在按住时不写 holding")
    var held = c1
    held.holding = true
    let heldJSON = F.encode(F.Record(content: held, appPID: 1, appStartedAtMs: 1, seq: 2, writtenAtMs: 2))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    expectEqual(heldJSON["holding"] as? Bool, true, "播放状态: 按住上一份状态时写 holding = true")
    let exitJSON = F.encode(F.Record(content: .exiting, appPID: 1, appStartedAtMs: 1, seq: 3, writtenAtMs: 3))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    expectEqual(exitJSON["state"] as? String, "exiting", "播放状态: 退出写 exiting")
    expectEqual(exitJSON["track"] == nil, true, "播放状态: 退出不带曲目")

    // ---- 撕裂快照守卫 ----
    let cur = T.Fields(title: "Song A", artist: "Singer", album: "Album", bundle: "com.apple.Music", duration: 200, isRadio: false)
    var torn = cur
    torn.title = "Song B"
    expectEqual(T.isTorn(current: cur, next: torn), true, "撕裂快照: 只换了标题、其余逐位不变")
    var other = torn
    other.duration = 180
    expectEqual(T.isTorn(current: cur, next: other), false, "撕裂快照: 时长也换了就是真换歌")
    other = torn
    other.artist = "Other"
    expectEqual(T.isTorn(current: cur, next: other), false, "撕裂快照: 歌手也换了就是真换歌")
    other = torn
    other.isRadio = true
    expectEqual(T.isTorn(current: cur, next: other), false, "撕裂快照: 电台不参与判定")
    var noArtist = cur
    noArtist.artist = ""
    var noArtistNext = noArtist
    noArtistNext.title = "Song B"
    expectEqual(T.isTorn(current: noArtist, next: noArtistNext), false, "撕裂快照: 上一首没有歌手不判")
    expectEqual(T.isTorn(current: cur, next: cur), false, "撕裂快照: 标题没变不判")
    // 真机:Kaset 广告放完、正片开始那一拍把歌名改成网页写法,时长、署名都没变(放的是 418 秒的 MV)。
    let kasetBefore = T.Fields(title: "太陽之子", artist: "周杰伦", album: "", bundle: PlaybackPlayer.kaset.bundleIdentifier,
                               duration: 418.14, isRadio: false)
    var kasetAfter = kasetBefore
    kasetAfter.title = "Children of the Sun 太陽之子"
    expectEqual(T.isTorn(current: kasetBefore, next: kasetAfter), false, "撕裂快照: Kaset 的快照整份读来,改名不按住")
    // 网易云换歌时第一份快照带着上一首的时长:歌名、歌手、专辑都换了,时长逐位不变。
    let neteaseBefore = T.Fields(title: "鸽子", artist: "宋冬野", album: "安和桥北",
                                 bundle: PlaybackPlayer.netease.bundleIdentifier, duration: 246.06, isRadio: false)
    let neteaseLag = T.Fields(title: "把你的外套留在深巷", artist: "郭顶", album: "飞行器的执行周期",
                              bundle: PlaybackPlayer.netease.bundleIdentifier, duration: 246.06, isRadio: false)
    expectEqual(T.isTorn(current: neteaseBefore, next: neteaseLag), true, "撕裂快照: 网易云换了歌、时长还是上一首的")
    var neteaseReal = neteaseLag
    neteaseReal.duration = 201.6
    expectEqual(T.isTorn(current: neteaseBefore, next: neteaseReal), false, "撕裂快照: 网易云时长跟上来就是真换歌")
    var appleBefore = neteaseBefore
    appleBefore.bundle = "com.apple.Music"
    var appleLag = neteaseLag
    appleLag.bundle = "com.apple.Music"
    expectEqual(T.isTorn(current: appleBefore, next: appleLag), false, "撕裂快照: 只有时长没跟上的这一种只认网易云、汽水、洛雪")
    // 真机:洛雪按「上一首」从《演员》回到《一样的月光》,第一份歌名、歌手已换,时长和位置还是《演员》的,0.47 秒后才跟上。
    let lx = PlaybackPlayer.lxMusic.bundleIdentifier
    let lxBefore = T.Fields(title: "演员", artist: "薛之谦", album: "绅士", bundle: lx, duration: 261.249569, isRadio: false)
    let lxLag = T.Fields(title: "一样的月光", artist: "徐佳莹", album: "LaLa首张创作专辑", bundle: lx, duration: 261.249569, isRadio: false)
    expectEqual(T.isTorn(current: lxBefore, next: lxLag), true, "撕裂快照: 洛雪换了歌、时长还是上一首的")
    var lxReal = lxLag
    lxReal.duration = 240.386667
    expectEqual(T.isTorn(current: lxBefore, next: lxReal), false, "撕裂快照: 洛雪时长跟上来就是真换歌")
    // 真机:汽水暂停着从 step.jad依加《夜奔》换到 Michael Jackson,第一份整包歌手、专辑已换,时长还是《夜奔》的(09 章决策 237)。
    let soda = PlaybackPlayer.soda.bundleIdentifier
    let sodaBefore = T.Fields(title: "夜奔", artist: "step.jad依加", album: "夜奔", bundle: soda, duration: 199.779, isRadio: false)
    let sodaLag = T.Fields(title: "Man In The Mirror Mix", artist: "Michael Jackson", album: "He's The King, Im The DJ",
                           bundle: soda, duration: 199.779, isRadio: false)
    expectEqual(T.isTorn(current: sodaBefore, next: sodaLag), true, "撕裂快照: 汽水换了歌、时长还是上一首的")
    var sodaReal = sodaLag
    sodaReal.duration = 105.378
    expectEqual(T.isTorn(current: sodaBefore, next: sodaReal), false, "撕裂快照: 汽水时长跟上来就是真换歌")
    for previewSecs in [30.0, 60.0, 60.024] {
        var a = sodaBefore, b = sodaLag
        a.duration = previewSecs
        b.duration = previewSecs
        expectEqual(T.isTorn(current: a, next: b), false, "撕裂快照: 汽水连着两首 \(previewSecs) 秒试听不判")
    }
    var sodaHold = T()
    expectEqual(sodaHold.decide(current: sodaBefore, next: sodaLag, now: t0), .holdStarted, "撕裂快照: 汽水时长没跟上先按住")
    expectEqual(sodaHold.decide(current: sodaBefore, next: sodaReal, now: t0.addingTimeInterval(0.5)), .accept,
                "撕裂快照: 汽水时长跟上来立即采纳")
    var neteaseNoDuration = neteaseBefore
    neteaseNoDuration.duration = 0
    var neteaseLagNoDuration = neteaseLag
    neteaseLagNoDuration.duration = 0
    expectEqual(T.isTorn(current: neteaseNoDuration, next: neteaseLagNoDuration), false, "撕裂快照: 上一首没报时长不判")
    let trialA = T.Fields(title: "Faded", artist: "Alan Walker/Iselin Solheim", album: "BRIT Awards 2017",
                          bundle: PlaybackPlayer.netease.bundleIdentifier, duration: 30, isRadio: false)
    let trialB = T.Fields(title: "说好不哭", artist: "周杰伦", album: "说好不哭",
                          bundle: PlaybackPlayer.netease.bundleIdentifier, duration: 30, isRadio: false)
    expectEqual(T.isTorn(current: trialA, next: trialB), false, "撕裂快照: 网易云连着两首试听、时长相同不判")
    // 同一张专辑连着两首试听:歌手、专辑、时长都一样,只换了歌名,到达那一拍就换上。
    for (bundle, secs) in [(PlaybackPlayer.netease.bundleIdentifier, 30.024), (PlaybackPlayer.soda.bundleIdentifier, 30),
                           (PlaybackPlayer.soda.bundleIdentifier, 60), (PlaybackPlayer.kuwo.bundleIdentifier, 8.281)] {
        let first = T.Fields(title: "试听一", artist: "甲", album: "同一张", bundle: bundle, duration: secs, isRadio: false)
        var second = first
        second.title = "试听二"
        var trialHold = T()
        expectEqual(trialHold.decide(current: first, next: second, now: t0), .accept,
                    "撕裂快照: 同专辑连着两首 \(secs) 秒试听当场换上(\(bundle))")
        var (fullA, fullB) = (first, second)
        (fullA.duration, fullB.duration) = (240, 240)
        expectEqual(T.isTorn(current: fullA, next: fullB), true, "撕裂快照: 同专辑同时长、不是试听长度的照旧按住(\(bundle))")
    }
    var neteaseHold = T()
    expectEqual(neteaseHold.decide(current: neteaseBefore, next: neteaseLag, now: t0), .holdStarted,
                "撕裂快照: 网易云时长没跟上先按住")
    expectEqual(neteaseHold.decide(current: neteaseBefore, next: neteaseReal, now: t0.addingTimeInterval(0.7)), .accept,
                "撕裂快照: 网易云时长跟上来立即采纳")
    var kasetHold = T()
    expectEqual(kasetHold.decide(current: kasetBefore, next: kasetAfter, now: t0), .accept, "撕裂快照: Kaset 改名当场采纳")
    var hold = T()
    expectEqual(hold.decide(current: cur, next: torn, now: t0), .holdStarted, "撕裂快照: 第一拍开始按住")
    expectEqual(hold.decide(current: cur, next: torn, now: t0.addingTimeInterval(5)), .holding, "撕裂快照: 12 秒内继续按住")
    expectEqual(hold.decide(current: cur, next: torn, now: t0.addingTimeInterval(12)), .released, "撕裂快照: 按满 12 秒放行")
    expectEqual(hold.decide(current: nil, next: torn, now: t0), .accept, "撕裂快照: 没有上一首直接采纳")
    var hold2 = T()
    _ = hold2.decide(current: cur, next: torn, now: t0)
    expectEqual(hold2.decide(current: cur, next: other, now: t0.addingTimeInterval(1)), .accept,
                "撕裂快照: 形态解除立即放行")
    // 真机:按住期间每首不到 12 秒就又来一首(键又变了),超时从第一次按住算,不随键重新起算(02 章决策 328)。
    var chain = T()
    var tornC = torn
    tornC.title = "Song C"
    expectEqual(chain.decide(current: cur, next: torn, now: t0), .holdStarted, "撕裂快照: 连着换歌,第一首开始按住")
    expectEqual(chain.decide(current: cur, next: tornC, now: t0.addingTimeInterval(8)), .holdStarted,
                "撕裂快照: 按住期间来了别的一首,记一行、接着按")
    expectEqual(chain.decide(current: cur, next: tornC, now: t0.addingTimeInterval(11)), .holding,
                "撕裂快照: 别的一首也只按到第一次按住后 12 秒")
    expectEqual(chain.decide(current: cur, next: tornC, now: t0.addingTimeInterval(12)), .released,
                "撕裂快照: 从第一次按住满 12 秒放行,不因换了一首重新起算")
    var lateKey = T()
    _ = lateKey.decide(current: cur, next: torn, now: t0)
    expectEqual(lateKey.decide(current: cur, next: tornC, now: t0.addingTimeInterval(13)), .released,
                "撕裂快照: 超时之后才来的那一首当场放行")
    // any-listen 换歌一拍报齐:同歌手同专辑、时长相同的两首相邻不按住(02 章决策 328)。
    let al = PlaybackPlayer.anyListen.bundleIdentifier
    let alA = T.Fields(title: "AL5 N1", artist: "Lyrimuse测试 any-listen5", album: "Lyrimuse测试 any-listen5", bundle: al,
                       duration: 12, isRadio: false)
    var alB = alA
    alB.title = "AL5 N2"
    expectEqual(T.isTorn(current: alA, next: alB), false, "撕裂快照: any-listen 换歌整份到达,同时长同专辑也不按住")

    // 真机录的 Amazon Music 换歌(《Ultrasound》,时长只到整秒,第 2、3 首都是 255 秒):每次换歌一份整包,到达那一拍就该采纳。
    // 按 `poll()` 的走法回放:帧到了补一次轮询,之后每 2 秒一次,记下每一首从到达到采纳隔了多久。
    let amazonFrames: [(at: Double, title: String, duration: Double)] = [
        (0, "Bastard", 255), (11.36, "Regular friends", 255), (46.35, "Small town girl", 296), (51.51, "Blue Moon", 241),
        (56.29, "Airport in 10:30", 281), (61.00, "My Anata", 227), (65.37, "I Like It", 218), (70.19, "Close to you", 256),
    ]
    func acceptDelays(_ bundle: String) -> [Double] {
        var hold = T(), shown: T.Fields?, delays: [Double] = []
        for (i, frame) in amazonFrames.enumerated() {
            let next = T.Fields(title: frame.title, artist: "David Tao", album: "Ultrasound", bundle: bundle,
                                duration: frame.duration, isRadio: false)
            let end = i + 1 < amazonFrames.count ? amazonFrames[i + 1].at : frame.at + 20
            for at in stride(from: frame.at, to: end, by: 2) {
                let d = hold.decide(current: shown, next: next, now: t0.addingTimeInterval(at))
                guard d == .accept || d == .released else { continue }
                shown = next
                delays.append(at - frame.at)
                break
            }
        }
        return delays
    }
    expectEqual(acceptDelays(PlaybackPlayer.amazonMusic.bundleIdentifier), Array(repeating: 0, count: amazonFrames.count),
                "撕裂快照: Amazon Music 换歌一份整包,同专辑同时长的相邻两首也当场换上")
    // QQ 音乐(Mac 版)换歌也是一份整包、时长只到整秒。iPad 版的会话进来就换成 Mac 版的 bundle id,一样当场换上。
    expectEqual(acceptDelays(PlaybackPlayer.qqMusic.bundleIdentifier), Array(repeating: 0, count: amazonFrames.count),
                "撕裂快照: QQ 音乐换歌一份整包,同专辑同时长的相邻两首也当场换上")
    expectEqual(acceptDelays(MediaControlClient.reportingPlayerBundleID("com.tencent.QQMusic", owner: nil) ?? ""),
                Array(repeating: 0, count: amazonFrames.count), "撕裂快照: iPad 版 QQ 音乐按 Mac 版认,同样当场换上")
    expectEqual(acceptDelays("com.apple.Music"), [0, 12, 0, 0, 0, 0, 0, 0],
                "撕裂快照: 同一段帧换成别的播放器,同时长那一首照旧先按住 12 秒")

    // ---- 保活间隔按状态分:放歌 5 秒,暂停、停播 30 秒(02 章决策 143)----
    expectEqual(F.heartbeatInterval(for: .playing), 5, "保活: 放歌时 5 秒一次")
    expectEqual(F.heartbeatInterval(for: .paused) == 30 && F.heartbeatInterval(for: .idle) == 30, true, "保活: 不放歌时 30 秒一次")
    let heartbeatSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/PlaybackStateFile.swift"), encoding: .utf8)) ?? ""
    expectEqual(sourceHas(sourceBody("public func publish(", in: heartbeatSource), "syncHeartbeat(for: content.state)")
                && sourceHas(sourceBody("private func syncHeartbeat(", in: heartbeatSource),
                             "guard heartbeat == nil || heartbeatEvery != interval else { return }"), true,
                "保活: 每次发布按当前状态对一次计时器,换档时重建")

    // ---- Apple Music 放资料库里的曲目:换歌时问一次脚本,本地文件写 local_file(02 章决策 178),目录音频写 apple_catalog_stream(02 章决策 197)----
    do {
        expectEqual(A.parse("稻香\tfile\t/Users/x/Music/稻香.m4a\n", title: "稻香"), A.Answer(path: "/Users/x/Music/稻香.m4a", catalogStream: false),
                    "Apple Music 资料库: 本地文件歌名对上交路径")
        expectEqual(A.parse("夜曲\tfile\t/Users/x/Music/夜曲.m4a", title: "稻香"), nil, "Apple Music 资料库: 问的时候已经换歌,不认")
        expectEqual(A.parse("", title: "稻香"), nil, "Apple Music 资料库: 停着 / 出错回空串")
        expectEqual(A.parse("稻香\tfile\tMacintosh HD:Users:x", title: "稻香"), nil, "Apple Music 资料库: 不是 POSIX 路径不认")
        expectEqual(A.parse("A\tB\tfile\t/m/a.mp3", title: "A\tB"), nil, "Apple Music 资料库: 按第一个 tab 分,歌名里不该有 tab")
        expectEqual(A.parse("稻香\tcloud\tsubscription", title: "稻香"), A.Answer(path: nil, catalogStream: true),
                    "Apple Music 资料库: 订阅曲目是目录音频")
        expectEqual(A.parse("稻香\tcloud\tpurchased\n", title: "稻香"), A.Answer(path: nil, catalogStream: true),
                    "Apple Music 资料库: 购买的曲目是目录音频")
        expectEqual(A.parse("稻香\tcloud\tmatched", title: "稻香")?.catalogStream, false, "Apple Music 资料库: 匹配的不算目录音频")
        expectEqual(A.parse("稻香\tcloud\tuploaded", title: "稻香")?.catalogStream, false, "Apple Music 资料库: 上传的不算目录音频")
        expectEqual(A.parse("稻香\tremote\tx", title: "稻香"), nil, "Apple Music 资料库: 认不出的回答不认")
        expectEqual(A.shouldAsk(title: "稻香", catalogTrackID: nil) && A.shouldAsk(title: "稻香", catalogTrackID: 0), true,
                    "Apple Music 资料库: 没有目录 ID 才问")
        expectEqual(A.shouldAsk(title: "稻香", catalogTrackID: 1440841426), false, "Apple Music 资料库: 带目录 ID(从目录直接放)不问")
        expectEqual(A.shouldAsk(title: "稻香", catalogTrackID: -2274568625394189619), true,
                    "Apple Music 资料库: 负数是资料库 persistent ID,照样问")
        expectEqual(A.shouldAsk(title: "稻香", catalogTrackID: 5575739204559516306), true,
                    "Apple Music 资料库: 满量程的正数也是资料库 persistent ID,照样问")
        expectEqual(A.shouldAsk(title: "", catalogTrackID: nil), false, "Apple Music 资料库: 没歌名不问")
        expectEqual(sourceHas(A.script, #"if application "Music" is not running then return """#)
                    && sourceHas(A.script, "if player state is stopped then return")
                    && sourceHas(A.script, "if class of t is file track then")
                    && sourceHas(A.script, "(cloud status of t as text)"), true,
                    "Apple Music 资料库: 脚本不拉起 Music、停着不问、file track 交路径、别的交云状态")
        let amSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/AppleMusicLocalFile.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(amSource, "s.failed = (key, Date())")
                    && sourceHas(amSource, "now.timeIntervalSince(f.at) < retryInterval { return (nil, false) }"), true,
                    "Apple Music 资料库: 没问出结论不记成「什么都不是」,隔一会儿再问")
        let localSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(localSource, "? AppleMusicLocalFile.current(artist:")
                    && sourceHas(localSource, "? appleLibraryTrack?.path")
                    && sourceHas(localSource, "appleCatalogStream: appleLibraryTrack?.catalogStream == true ? true : nil"),
                    true, "Apple Music 资料库: 播放状态的 local_file、apple_catalog_stream 接上")
        var tracker = PlaybackStateFile.Tracker()
        var input = PlaybackStateFile.Input(player: "com.apple.Music", title: "稻香", artist: "周杰伦", album: "魔杰座",
                                            raw: .init(title: "稻香", artist: "周杰伦", album: "魔杰座"), appliedFixRev: 0,
                                            playing: true, durationSecs: 223, positionSecs: 1)
        input.appleCatalogStream = true
        let written = (try? JSONEncoder().encode(tracker.advance(input, now: Date()).track)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        expectEqual(written.contains(#""apple_catalog_stream":true"#), true, "Apple Music 资料库: 目录音频写进播放状态")
    }

    // ---- Cog、foobar2000、reAMP 放网络流:按播放器原始报的时长标 stream,补了缓存曲长也照标(02 章决策 281)----
    do {
        let cog = PlaybackPlayer.cog.bundleIdentifier
        for bundle in [cog, PlaybackPlayer.foobar2000.bundleIdentifier, PlaybackPlayer.reamp.bundleIdentifier] {
            expectEqual(F.reportsStream(bundleID: bundle, duration: 0) && F.reportsStream(bundleID: bundle, duration: nil)
                        && F.reportsStream(bundleID: bundle, duration: -1), true, "放流标记: \(bundle) 时长不是正数算流")
            expectEqual(F.reportsStream(bundleID: bundle, duration: 180), false, "放流标记: \(bundle) 有时长不算")
        }
        expectEqual(F.reportsStream(bundleID: PlaybackPlayer.spotify.bundleIdentifier, duration: 0)
                    || F.reportsStream(bundleID: nil, duration: 0), false, "放流标记: 别的播放器不标")
        let localSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift"), encoding: .utf8)) ?? ""
        let applyBody = sourceBody("private func apply(_ parentSnapshot: MediaControlSnapshot)", in: localSource)
        expectEqual(sourceHas(applyBody, "lastSnapshotReportsStream = PlaybackStateFile.reportsStream(bundleID: rawSnapshot.bundleIdentifier, duration: rawSnapshot.duration)")
                    && sourceHas(sourceBody("private func publishPlaybackState(", in: localSource),
                                 "stream: lastSnapshotReportsStream ? true : nil"), true,
                    "放流标记: 按换曲长之前的原始快照判,写进播放状态")
        var tracker = PlaybackStateFile.Tracker()
        var input = PlaybackStateFile.Input(player: cog, title: "Song", artist: "Band", album: "",
                                            raw: .init(title: "Song", artist: "Band", album: ""), appliedFixRev: 0,
                                            playing: true, durationSecs: 180, positionSecs: 1)
        let encode = { (input: PlaybackStateFile.Input) -> String in
            (try? JSONEncoder().encode(tracker.advance(input, now: Date()).track)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        expectEqual(encode(input).contains(#""stream""#), false, "放流标记: 不是流不写这个键")
        input.stream = true
        expectEqual(encode(input).contains(#""stream":true"#), true, "放流标记: 流 + 补上的曲长照写 stream(引擎 appStateTrack.Stream 同一个键)")
    }

    // ---- 写给引擎的播放速度:只有核过速率的播放器才写,别的按 1 倍(02 章决策 356、358) ----
    do {
        let ytm = PlaybackPlayer.ytmRs.bundleIdentifier, foobar = PlaybackPlayer.foobar2000.bundleIdentifier
        expectEqual([F.playbackRate(bundleID: ytm, anchorRate: 1.5), F.playbackRate(bundleID: foobar, anchorRate: 0.8),
                     F.playbackRate(bundleID: ytm, anchorRate: 0.5), F.playbackRate(bundleID: ytm, anchorRate: 1), F.playbackRate(bundleID: ytm, anchorRate: nil),
                     F.playbackRate(bundleID: ytm, anchorRate: 0), F.playbackRate(bundleID: foobar, anchorRate: -1)],
                    [1.5, 0.8, 0.5, nil, nil, nil, nil], "播放速度: ytm-rs、foobar2000 量出来不是 1 倍的照写;1 倍、没有、不是正数的不写")
        let allowed: [PlaybackPlayer] = [.ytmRs, .foobar2000, .cog, .lxMusic, .anyListen, .iina, .vlc, .applePodcasts]
        expectEqual(F.playbackRatePlayers, Set(allowed.map(\.bundleIdentifier)),
                    "播放速度: 放开名单就是这八家,加一家先核过它的速率再改这里")
        for player in allowed {
            expectEqual([F.playbackRate(bundleID: player.bundleIdentifier, anchorRate: 1.25),
                         F.playbackRate(bundleID: player.bundleIdentifier, anchorRate: 1),
                         F.playbackRate(bundleID: player.bundleIdentifier, anchorRate: 0)],
                        [1.25, nil, nil], "播放速度: \(player.rawValue) 非 1 倍照写,1 倍、0 不写")
        }
        for other in PlaybackPlayer.allCases where !allowed.contains(other) {
            expectEqual(F.playbackRate(bundleID: other.bundleIdentifier, anchorRate: 1.5), nil,
                        "播放速度: 没核过的播放器(\(other.rawValue))一律不写")
        }
        expectEqual(F.playbackRate(bundleID: "", anchorRate: 1.5), nil, "播放速度: 没有 bundle id 不写")
        let spotifyID = PlaybackPlayer.spotify.bundleIdentifier
        expectEqual([F.playbackRate(bundleID: spotifyID, anchorRate: 1.5, spotifyEpisode: true),
                     F.playbackRate(bundleID: spotifyID, anchorRate: 1, spotifyEpisode: true)], [1.5, nil], "播放速度: Spotify 只有播客单集照写")
        var tracker = F.Tracker()
        var input = F.Input(player: ytm, title: "Song", artist: "Band", album: "", raw: .init(title: "Song", artist: "Band", album: ""),
                            appliedFixRev: 0, playing: true, durationSecs: 180, positionSecs: 10)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func step(_ secs: Double, rate: Double?, playing: Bool = true, after: Double) -> [Double] {
            input.positionSecs = secs
            input.rate = rate
            input.playing = playing
            let position = tracker.advance(input, now: t0.addingTimeInterval(after)).position
            return [position?.rate ?? -1, Double(position?.anchorSeq ?? -1), position?.secs ?? -1]
        }
        let first = step(10, rate: nil, after: 0), seq = first[1]
        expectEqual(first, [1, seq, 10], "播放速度: 没给速度的在放时写 1")
        expectEqual(step(13, rate: 1.5, after: 2), [1.5, seq + 1, 13], "播放速度: 给了速度的照写,速度变了重写位置")
        expectEqual(step(16, rate: 1.5, after: 4), [1.5, seq + 1, 13], "播放速度: 位置按写出去的速度外推对得上就不重写")
        expectEqual(step(19, rate: 1.51, after: 6), [1.5, seq + 1, 13], "播放速度: 速度差不到 0.02 不为它重写")
        expectEqual(step(22, rate: 1.53, after: 8), [1.53, seq + 2, 22], "播放速度: 差过 0.02 就重写")
        expectEqual(step(24, rate: 1.53, after: 10), [1.53, seq + 3, 24], "播放速度: 位置比按速度外推的偏出 0.25 秒照样重写")
        expectEqual(step(24, rate: 1.53, playing: false, after: 11), [0, seq + 4, 24], "播放速度: 暂停写 0")
        expectEqual(step(24, rate: 0.02, after: 12), [0.02, seq + 5, 24], "播放速度: 从暂停翻成在放,位置没动、速度再小也重写")
        expectEqual([step(0, rate: 0, after: 13), step(0, rate: 0, after: 17), step(0.3, rate: 1, after: 17.3)],
                    [[0, seq + 6, 0], [0, seq + 6, 0], [1, seq + 7, 0.3]], "播放速度: 换歌途中在放、速度 0,停多久都不重写,出声当场重写")
        input.positionSecs = 24
        input.rate = 0.02
        let written = (try? JSONEncoder().encode(tracker.advance(input, now: t0.addingTimeInterval(18)).position)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        expectEqual(written.contains(#""rate":0.02"#), true, "播放速度: 写在 position.rate 里(引擎 appStatePosition.Rate 同一个键)")
    }

    // ---- 放歌时持有系统活动(防 App Nap 推迟保活),别的状态不持有(02 章决策 89)----
    expectEqual(PlaybackStatePublisher.holdsActivity(for: .playing), true, "防节能: 放歌时持有活动")
    for state in [F.State.paused, .idle, .exiting] {
        expectEqual(PlaybackStatePublisher.holdsActivity(for: state), false, "防节能: \(state.rawValue) 不持有")
    }
    let publisherSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local/PlaybackStateFile.swift"), encoding: .utf8)) ?? ""
    expectEqual(publisherSource.contains("options: .userInitiatedAllowingIdleSystemSleep"), true,
                "防节能: 活动只免 App Nap(.userInitiatedAllowingIdleSystemSleep)")
    expectEqual(publisherSource.contains("options: .userInitiated,") || publisherSource.contains("idleSystemSleepDisabled"), false,
                "防节能: 不拦系统空闲睡眠")
    expectEqual(!publisherSource.contains("try? data.write(")
                && publisherSource.contains("logger.error(\"playback state: write failed:")
                && publisherSource.contains("logger.error(\"playback state: artwork write failed:"), true,
                "写方: 状态文件、封面写不出去要记日志(状态文件一分钟一行),不然引擎判 App 不可用时看不出原因")

    // ---- 封面文件的类型与校验和 ----
    expectEqual(F.artworkMime(Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0])), "image/jpeg", "封面类型: JPEG")
    expectEqual(F.artworkMime(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])), "image/png", "封面类型: PNG")
    expectEqual(F.artworkMime(Data([0x00, 0x01])), "application/octet-stream", "封面类型: 认不出")
    expectEqual(F.sha256Hex(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                "封面校验和: SHA-256 小写十六进制")

    // ---- 写方:内容没变不重写,按住 / 只换封面 / 退出 ----
    var written: [F.Record] = []
    let publisher = PlaybackStatePublisher { data in
        if let record = try? JSONDecoder().decode(F.Record.self, from: data) { written.append(record) }
    }
    publisher.publish(input(pos: 10), now: t0)
    publisher.publish(input(pos: 11), now: t0.addingTimeInterval(1))
    expectEqual(written.count, 1, "写方: 位置按外推走、内容没变不重写")
    publisher.publish(input(pos: 40), now: t0.addingTimeInterval(2))
    expectEqual(written.count, 2, "写方: 位置跳了重写")

    publisher.setHolding(true)
    expectEqual(written.last?.holding, true, "写方: 按住写出 holding")
    let heldWrites = written.count
    publisher.setHolding(true)
    expectEqual(written.count, heldWrites, "写方: 已经按住不重写")
    publisher.publish(input(pos: 41), now: t0.addingTimeInterval(3))
    expectEqual(written.count == heldWrites + 1 && written.last?.holding == nil, true, "写方: 下一份新读数清掉 holding")

    // 低电量模式开了 / 关了当场写,没变不重写;之后每份都带着,关掉就没有这个键。
    let beforeLowPower = written.count
    publisher.setLowPower(false)
    expectEqual(written.count, beforeLowPower, "写方: 本来就没开低电量模式,不重写")
    publisher.setLowPower(true)
    expectEqual(written.count == beforeLowPower + 1 && written.last?.lowPower == true, true, "写方: 低电量模式一开当场写出 low_power")
    publisher.publish(input(pos: 80), now: t0.addingTimeInterval(3))
    expectEqual(written.count == beforeLowPower + 2 && written.last?.lowPower == true, true, "写方: 开着时每一份都带 low_power")
    publisher.setLowPower(false)
    expectEqual(written.count == beforeLowPower + 3 && written.last?.lowPower == nil, true, "写方: 关掉当场写,不带 low_power")
    publisher.publish(input(pos: 41), now: t0.addingTimeInterval(3))
    expectEqual(sourceHas(publisherSource, "lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled")
                && sourceHas(publisherSource, "forName: .NSProcessInfoPowerStateDidChange"), true,
                "写方: 启动时读一次低电量模式、订阅变化")

    let cover = playbackStateTestPNG(300, 300), thumb = playbackStateTestPNG(320, 180)
    expectNotEqual(cover, nil, "写方: 造得出测试封面")
    publisher.noteArtwork(cover)
    expectEqual(written.last?.artwork?.sha256, cover.map(F.sha256Hex), "写方: 换上封面只换封面那一项")
    expectEqual(written.last?.artwork?.playSeq, written.last?.track?.playSeq, "写方: 封面带着这一首的 play_seq")
    expectEqual(written.last?.position?.anchorSeq, written[written.count - 2].position?.anchorSeq, "写方: 只换封面不挪位置")
    let covered = written.count
    publisher.noteArtwork(cover)
    expectEqual(written.count, covered, "写方: 同一张封面不重写")
    publisher.noteArtwork(thumb)
    expectEqual(written.count == covered + 1 && written.last?.artwork?.kind == F.Artwork.videoFrameKind, true,
                "写方: 不像封面的图按视频帧写(03 章决策 39)")
    expectEqual(written.last?.artwork?.mime, "image/jpeg", "写方: 视频帧转成 JPEG 写")
    publisher.noteArtwork(nil)
    expectEqual(written.last?.artwork == nil, true, "写方: 没有图按没有封面写")

    publisher.publish(.idle(), now: t0.addingTimeInterval(4))
    expectEqual(written.last?.state, .idle, "写方: 停播写 idle")
    let idleWrites = written.count
    publisher.setHolding(true)
    publisher.noteArtwork(cover)
    expectEqual(written.count, idleWrites, "写方: 停播时按住、换封面都不写")

    publisher.publish(input(pos: 5), now: t0.addingTimeInterval(5))
    publisher.markExiting()
    expectEqual(written.last?.state, .exiting, "写方: 退出写 exiting")
    let exited = written.count
    publisher.publish(input("next song", pos: 6), now: t0.addingTimeInterval(6))
    publisher.setHolding(true)
    publisher.noteArtwork(playbackStateTestPNG(400, 400))
    publisher.markExiting()
    expectEqual(written.count, exited, "写方: 退出之后什么都不再写")
    expectEqual(zip(written, written.dropFirst()).allSatisfy { $1.seq == $0.seq + 1 }, true, "写方: seq 每写一次加一")
    expectEqual(Set(written.map(\.appPID)).count == 1 && Set(written.map(\.appStartedAtMs)).count == 1, true,
                "写方: 进程号与启动时刻每份都一样")
}

/// 纯色 PNG,给写方测封面用。
private func playbackStateTestPNG(_ width: Int, _ height: Int) -> Data? {
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let image = ctx.makeImage() else { return nil }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, image, nil)
    return CGImageDestinationFinalize(dest) ? out as Data : nil
}
