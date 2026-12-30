import Foundation
import LyrimuseCore

private typealias Frame = KugouIPadNowPlaying.Frame
private typealias K = KugouIPadNowPlaying
private typealias L = LocalPlaybackSource
private typealias MC = MediaControlClient
private typealias N = KugouIPadTitleRepair.Names
private typealias R = KugouIPadTitleRepair

private struct Step {
    let names: N
    let elapsed: Double
    let ts: Double
    let now: Double
}

func runKugouIPadTests() {
    let mac = PlaybackPlayer.kugou.bundleIdentifier
    func at(_ s: Double) -> Date { Date(timeIntervalSince1970: 1_795_401_800 + s) }
    func ms(_ d: Date?) -> Int? { d.map { Int(($0.timeIntervalSince1970 * 1000).rounded()) } }

    // ---- 按酷狗 Mac 版认,找进程、权限行不算它 ----
    do {
        expectEqual(PlayerBundleAliases.canonical(K.bundleID), mac, "iPad 酷狗: bundle id 换成 Mac 版的")
        expectEqual(MediaControlClient.reportingPlayerBundleID(K.bundleID, owner: nil), mac, "iPad 酷狗: 系统报上来的一进来就当 Mac 版")
        expectEqual(PlayerBundleAliases.all(for: mac), [mac, KugouLiteNowPlaying.bundleID, K.bundleID], "iPad 酷狗: 判装没装、在不在跑把它算上")
        expectEqual(PlayerBundleAliases.all(for: mac, includingOtherClients: false), [mac], "iPad 酷狗: 按本体的菜单、界面、数据做事的地方不算它")
        expectEqual(PlayerProcess.otherClient(reporting: K.bundleID), K.bundleID, "iPad 酷狗: 认得出是另一个程序报的")
        defer { MediaControlClient.noteReportingClient(mac, forBundleID: mac) }
        MediaControlClient.noteReportingClient(K.bundleID, forBundleID: mac)
        expectEqual(PlayerProcess.pid(bundleID: mac), nil, "iPad 酷狗进程: 会话是 iPad 版报的,不去找 Mac 版的进程(不按它的菜单)")
        expectEqual(L.resumeReadingNeverLeads(bundleID: mac, client: K.bundleID), true, "iPad 酷狗位置: 恢复那一拍原样采信")
        expectEqual(L.resumeReadingNeverLeads(bundleID: mac, client: mac), false, "iPad 酷狗位置: Mac 版照旧")
        let lateAt = Date(timeIntervalSince1970: 1_795_445_914.511)
        expectEqual([L.adoptsKugouLateResume(client: K.bundleID, lateResumeAt: lateAt, adopted: nil),
                     L.adoptsKugouLateResume(client: K.bundleID, lateResumeAt: lateAt, adopted: lateAt),
                     L.adoptsKugouLateResume(client: K.bundleID, lateResumeAt: nil, adopted: nil),
                     L.adoptsKugouLateResume(client: mac, lateResumeAt: lateAt, adopted: nil)],
                    [true, false, false, false], "iPad 酷狗位置: 挪过的恢复晚锚点读到就对齐一次,同一份不再对齐,没有或 Mac 版不对齐")
        func aligns(_ client: String?, _ anchor: Double?, _ reported: Double, _ predicted: Double) -> Bool {
            L.alignsPolledStart(client: client, anchorElapsed: anchor, reported: reported, predicted: predicted)
        }
        expectEqual([K.bundleID, KugouLiteNowPlaying.bundleID, NetEaseIPadNowPlaying.bundleID, mac, nil].map { aligns($0, 0, 2.7, 2.25) },
                    [true, true, true, false, false], "漏开播位置: 下一拍才补上的起点读到就对齐,只认轮询补记的三个播放器")
        expectEqual([aligns(K.bundleID, 0.45, 2.7, 2.4), aligns(K.bundleID, 0, 2.7, 2.14),
                     aligns(K.bundleID, 0, 2.25, 2.7), aligns(K.bundleID, 0, 2.7, 2.6), aligns(K.bundleID, 0, 3.5, 2.5),
                     aligns(KugouLiteNowPlaying.bundleID, 1.53, 3.7, 3.25), aligns(K.bundleID, 1.53, 3.7, 3.25),
                     aligns(KugouLiteNowPlaying.bundleID, 2.1, 3.7, 3.25), aligns(K.bundleID, nil, 2.7, 2.25), aligns(K.bundleID, 0, 8.7, 8.25)],
                    [true, true, false, false, false, true, false, false, false, false],
                    "漏开播位置: 补 0.3 和 0.56 的都认,概念版随后那份准的也认;往回跳、差得太小或太大、不是开播锚点、过了开播头几秒的不对齐")
        func alignsBack(_ client: String?, _ anchor: Double?, _ reported: Double, _ predicted: Double) -> Bool {
            L.alignsFollowedStart(client: client, anchorElapsed: anchor, reported: reported, predicted: predicted)
        }
        let lite = KugouLiteNowPlaying.bundleID
        expectEqual([alignsBack(lite, 0.07, 1.2, 1.76), alignsBack(K.bundleID, 0.07, 1.2, 1.76), alignsBack(mac, 0.07, 1.2, 1.76), alignsBack(nil, 0.07, 1.2, 1.76),
                     alignsBack(lite, 0.07, 1.76, 1.2), alignsBack(lite, 0.07, 1.2, 1.3), alignsBack(lite, 0.07, 1.2, 2.0),
                     alignsBack(lite, 30, 1.2, 1.76), alignsBack(lite, 0.42, 1.2, 1.76), alignsBack(lite, nil, 1.2, 1.76), alignsBack(lite, 0.07, 8.2, 8.76)],
                    [true, false, false, false, false, false, false, false, false, false, false],
                    "酷狗概念版位置: 跟来的那份认出第一份本来就准,往回跳当拍对齐;别家、往前跳、差得太小或太大、不是开播锚点、过了开播头几秒的不对齐")
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let position = (try? String(contentsOfFile: sources.appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift").path, encoding: .utf8)) ?? ""
        expectEqual(sourceHas(position, "if Self.alignsFollowedStart(\nclient: MediaControlClient.reportingClient(forBundleID: lastSnapshot?.bundleIdentifier),\nanchorElapsed: anchorElapsedTime, reported: reported, predicted: predicted) {"),
                    true, "酷狗概念版位置接线: 每次读数都问要不要往回对齐")
        expectEqual(PlayerBundleAliases.isInstalledForContainerReads(.kugou) { $0 == K.bundleID }, true,
                    "iPad 酷狗权限: 只装了 iPad 版时完全磁盘访问那一行也算装了(引擎读它的容器)")
        expectEqual(PlayerBundleAliases.isInstalledForContainerReads(.kugou) { $0 == mac }, true, "iPad 酷狗权限: Mac 版照旧")
        expectEqual(PlayerBundleAliases.isInstalledForContainerReads(.netease) { $0 == NetEaseIPadNowPlaying.bundleID }, false,
                    "iPad 酷狗权限: 引擎不读容器的 iPad 版网易云不算")
        expectEqual(PlayerBundleAliases.isInstalledForContainerReads(.kugou) { _ in false }, false, "iPad 酷狗权限: 都没装不算")
        expectEqual(PlayerBundleAliases.isInstalledForContainerReads(.netease) { $0 == K.bundleID }, false,
                    "iPad 酷狗权限: 只算到酷狗那一行")
    }

    // ---- 「播放」恢复只换时间戳:按录到的真实序列 ----
    do {
        var memory: K.Memory?
        func n(_ f: Frame) -> Frame { K.normalized(f, memory: &memory) }
        let song = "该怎么写我"
        let pause = Frame(title: song, elapsed: 14.3, timestamp: at(48.950), rate: 0, playing: false)
        expectEqual(n(pause), pause, "iPad 酷狗恢复: 暂停帧原样")
        let quiet = Frame(title: song, elapsed: 14.3, timestamp: at(50.943), rate: 0, playing: false)
        let resumed = n(quiet)
        expectEqual([resumed.rate, resumed.playing == true ? 1 : 0, resumed.timestamp == quiet.timestamp ? 1 : 0], [1, 1, 1],
                    "iPad 酷狗恢复: 暂停 2 秒后只换时间戳的那一帧当作从那一刻起在放")
        expectEqual(n(quiet), resumed, "iPad 酷狗恢复: 同一帧再过一次结果不变")
        let paused = Frame(title: song, elapsed: 18.6, timestamp: at(55.276), rate: 0, playing: false)
        expectEqual(n(paused), paused, "iPad 酷狗恢复: 之后的暂停帧(进度变了)照旧是暂停")

        var echo: K.Memory?
        let seek = Frame(title: song, elapsed: 52, timestamp: at(80.788), rate: 0, playing: false)
        _ = K.normalized(seek, memory: &echo)
        let seekEcho = Frame(title: song, elapsed: 52, timestamp: at(81.342), rate: 0, playing: false)
        expectEqual(K.normalized(seekEcho, memory: &echo), seekEcho, "iPad 酷狗恢复: 暂停中跳转后 0.55 秒那一次换时间戳不是恢复")
        let seekPlay = Frame(title: song, elapsed: 52, timestamp: at(83.905), rate: 0, playing: false)
        expectEqual(K.normalized(seekPlay, memory: &echo).rate, 1, "iPad 酷狗恢复: 跳转后按「播放」那一次是恢复")

        // 单问那份进度是原始浮点、轮询按整微秒解码,同一份暂停帧两边差在 2 微秒以内
        var mixed: K.Memory?
        _ = K.normalized(Frame(title: song, elapsed: 14.3, timestamp: at(48.950), rate: 0, playing: false), memory: &mixed)
        expectEqual(K.normalized(Frame(title: song, elapsed: 14.3 + 0.0000004, timestamp: at(50.943), rate: 0, playing: false),
                                 memory: &mixed).rate, 1,
                    "iPad 酷狗恢复: 单问那份暂停帧(原始浮点,跟整微秒差不到 1 微秒)照样认出只换时间戳的恢复")
        var apart: K.Memory?
        _ = K.normalized(Frame(title: song, elapsed: 14.3, timestamp: at(48.950), rate: 0, playing: false), memory: &apart)
        expectEqual(K.normalized(Frame(title: song, elapsed: 14.30001, timestamp: at(50.943), rate: 0, playing: false),
                                 memory: &apart).rate, 0,
                    "iPad 酷狗恢复: 进度差 10 微秒是另一份暂停帧,不当恢复")
        let seekLate = Frame(title: song, elapsed: 52, timestamp: at(84.457), rate: 1, playing: true)
        expectEqual(ms(K.normalized(seekLate, memory: &echo).timestamp), ms(at(84.457 - K.lateResumeFrameSecs)),
                    "iPad 酷狗恢复: 跳转后补来的速率 1(不带进度)往前挪")

        var long: K.Memory?
        _ = K.normalized(Frame(title: song, elapsed: 106.749, timestamp: at(29.817), rate: 0, playing: false), memory: &long)
        _ = K.normalized(Frame(title: song, elapsed: 106.749, timestamp: at(41.761), rate: 0, playing: false), memory: &long)
        let late = Frame(title: song, elapsed: 106.767, timestamp: at(42.341), rate: 1, playing: true)
        expectEqual(ms(K.normalized(late, memory: &long).timestamp), ms(at(42.341 - K.lateResumeFrameSecs)),
                    "iPad 酷狗恢复: 暂停 12 秒后补来的晚锚点往前挪 0.49 秒")
        let later = Frame(title: song, elapsed: 106.767, timestamp: at(43.6), rate: 1, playing: true)
        expectEqual(K.normalized(later, memory: &long), later, "iPad 酷狗恢复: 隔太久的不挪")
        let farther = Frame(title: song, elapsed: 107.0, timestamp: at(42.341), rate: 1, playing: true)
        expectEqual(K.normalized(farther, memory: &long), farther, "iPad 酷狗恢复: 进度离暂停处远的不挪(那是别的锚点)")

        var toggle: K.Memory?
        _ = K.normalized(Frame(title: song, elapsed: 74.14, timestamp: at(10), rate: 0, playing: false), memory: &toggle)
        let direct = Frame(title: song, elapsed: 74.14, timestamp: at(14.1), rate: 1, playing: true)
        expectEqual(K.normalized(direct, memory: &toggle), direct, "iPad 酷狗恢复: toggle、界面播放键当场报速率 1,不动")

        var order: K.Memory?
        _ = K.normalized(quiet, memory: &order)
        expectEqual(K.normalized(pause, memory: &order), pause, "iPad 酷狗恢复: 先见到后一帧、再见到暂停帧,暂停帧仍是暂停")
        expectEqual(K.normalized(quiet, memory: &order).rate, 1, "iPad 酷狗恢复: 同一进度记最早的时刻,后一帧随后认成恢复")

        var other: K.Memory?
        let shortGap = Frame(title: song, elapsed: 14.3, timestamp: at(49.5), rate: 0, playing: false)
        _ = K.normalized(pause, memory: &other)
        expectEqual(K.normalized(shortGap, memory: &other), shortGap, "iPad 酷狗恢复: 不到 0.8 秒的不算")
        expectEqual(K.normalized(Frame(title: "别的歌", elapsed: 14.3, timestamp: at(60), rate: 0, playing: false), memory: &other).rate, 0,
                    "iPad 酷狗恢复: 换了一首不算")
        K.resetForTesting()
        _ = K.normalized(pause, bundleID: mac)
        expectEqual(K.normalized(quiet, bundleID: mac), quiet, "iPad 酷狗恢复: Mac 版报的不动")
        K.resetForTesting()
    }

    // ---- 换歌后晚到的开播锚点:停着的开播帧之后才报在放的、事件流漏了的(录到的真实序列) ----
    do {
        defer { K.resetForTesting() }
        func f(_ title: String, _ elapsed: Double, _ t: Double, rate: Double = 1, playing: Bool = true, duration: Double? = nil) -> Frame {
            Frame(title: title, elapsed: elapsed, timestamp: at(t), rate: rate, playing: playing, duration: duration)
        }
        func moved(_ frame: Frame, _ bundle: String = K.bundleID) -> Int? {
            ms(K.normalized(frame, bundleID: bundle).timestamp).flatMap { out in ms(frame.timestamp).map { out - $0 } }
        }
        let lead = -Int((K.lateStartSecs * 1000).rounded())
        let song = "金格拉拉吼吼妈妈", old = "超级棒棒糖"
        func stopped(_ gap: Double, elapsed: Double = 0, before: String = old, bundle: String = K.bundleID, duration: Double? = 153) -> Int? {
            K.resetForTesting()
            _ = moved(f(before, 5, -6.44), bundle)
            _ = moved(f(song, 0, 0.50, rate: 0, playing: false, duration: duration), bundle)
            _ = moved(f(song, 0, 0.50, rate: 0, playing: true, duration: duration), bundle)
            return moved(f(song, elapsed, 0.50 + gap), bundle)
        }
        expectEqual([stopped(0.60), moved(f(song, 0, 1.10)), stopped(0.553, elapsed: 0.04), stopped(0.71), stopped(0.829, elapsed: 0.03, duration: 0)], [lead, lead, lead, lead, lead],
                    "iPad 酷狗开播: 停着的开播帧约 0.6 秒后才报在放的往前挪,同一帧再过一次一样")
        expectEqual([stopped(0.2), stopped(0.45), stopped(1.05), stopped(4.3), stopped(0.60, elapsed: 0.5), stopped(0.60, before: song), stopped(0.60, bundle: mac)],
                    [0, 0, 0, 0, 0, 0, 0],
                    "iPad 酷狗开播: 隔得太近、太久,进度不在开头,没换歌,Mac 版的不挪")
        expectEqual([stopped(0.957, duration: 0), stopped(0.535, duration: 0), stopped(0.734, duration: nil), stopped(0.56, elapsed: 0.025, duration: 0)], [0, 0, 0, lead],
                    "iPad 酷狗开播: 新歌名那一帧没带时长、进度又是 0 的可能在缓冲,不挪;进度已经大于 0 的照挪")
        K.resetForTesting()
        _ = moved(f(old, 5, -6.44))
        _ = moved(f(song, 0, 0.50))
        expectEqual(moved(f(song, 0.09, 1.10)), 0, "iPad 酷狗开播: 新歌名那一帧就在放的,约 0.6 秒后再来一份不挪")

        func missed(_ elapsed: Double = 0.151, before: String? = old, reported: Double? = 1.17, age: Double = 1, rate: Double = 1) -> Int? {
            K.resetForTesting()
            if let before { _ = moved(f(before, 0, 1.17)) }
            K.noteReported(timestamp: reported.map(at))
            let start = f(song, elapsed, 1.88, rate: rate, playing: rate > 0)
            K.notePolledStart(start, now: at(1.88 + age))
            return moved(start)
        }
        expectEqual([missed(), moved(f(song, 0.151, 1.88)), missed(0), missed(0.246)], [lead, lead, lead, lead],
                    "iPad 酷狗漏事件: 事件流没报到的开播锚点往前挪,同一帧再过一次一样")
        expectEqual([K.isLateStartFrame(at(1.88 - K.lateStartSecs)), K.isLateStartFrame(at(1.88)), K.isLateStartFrame(nil)], [true, false, false],
                    "iPad 酷狗漏事件: 挪过的时刻认得出,原样的不算")
        expectEqual([missed(reported: 1.88), missed(reported: 3), missed(reported: nil), missed(before: nil), missed(before: song), missed(0.5), missed(age: 0.2), missed(rate: 0)],
                    [0, 0, 0, 0, 0, 0, 0, 0],
                    "iPad 酷狗漏事件: 事件流报到过的、一行没来过的、刚启动、没换歌、进度不在开头、刚打下的、停着的不挪")
        K.resetForTesting()
        _ = moved(f(old, 0, 1.17))
        K.noteReported(timestamp: at(1.17))
        _ = moved(f(song, 0, 1.88, rate: 0, playing: false))
        K.notePolledStart(f(song, 0, 1.88), now: at(3))
        expectEqual(moved(f(song, 0, 1.88)), 0, "iPad 酷狗漏事件: 新歌名那一帧停着的,不当漏了的开播锚点")
        _ = missed(age: 0.2)
        K.notePolledStart(f(song, 0.251, 1.98), now: at(3))
        expectEqual(moved(f(song, 0.251, 1.98)), 0, "iPad 酷狗漏事件: 不是换歌那一帧的不挪")
        _ = missed(age: 0.2)
        K.notePolledStart(f(song, 0.151, 1.88), now: at(3.9))
        expectEqual(moved(f(song, 0.151, 1.88)), lead, "iPad 酷狗漏事件: 头一眼太早,下一拍事件流还没报到再认")
        expectEqual(moved(f(song, 5, 9)), 0 + Int((K.tappedSeekFrameLeadSecs * 1000).rounded()), "iPad 酷狗漏事件: 之后跳转那一帧照旧按跳转挪")
    }

    // ---- 换到听过一半的听书单集:开播整帧之后跳到上次位置的那一帧往前挪(录到的真实序列) ----
    do {
        var start: K.Start?
        func j(_ f: Frame) -> Frame { K.resumedJump(f, start: &start) }
        let ep = "第2集 系统，我囸你奶奶！"
        let open = Frame(title: ep, elapsed: 0.012, timestamp: at(2.313), rate: 1, playing: true)
        expectEqual(j(open), open, "iPad 酷狗续播: 开播整帧原样")
        let jump = Frame(title: ep, elapsed: 10.064, timestamp: at(2.880), rate: 1, playing: true)
        expectEqual(ms(j(jump).timestamp), ms(at(2.880 - K.lateResumeJumpSecs)), "iPad 酷狗续播: 0.57 秒后跳到上次位置的那一帧往前挪")
        expectEqual(ms(j(jump).timestamp), ms(at(2.880 - K.lateResumeJumpSecs)), "iPad 酷狗续播: 同一帧再过一次结果不变")
        let later = Frame(title: ep, elapsed: 30, timestamp: at(3.6), rate: 1, playing: true)
        expectEqual(j(later), later, "iPad 酷狗续播: 开播 1 秒以后的跳转不挪")
        let small = Frame(title: ep, elapsed: 0.4, timestamp: at(2.9), rate: 1, playing: true)
        expectEqual(j(small), small, "iPad 酷狗续播: 换歌两步式那份新歌名整帧(进度不到 1 秒)不挪")
        let other = Frame(title: "别的", elapsed: 10, timestamp: at(2.9), rate: 1, playing: true)
        expectEqual(j(other), other, "iPad 酷狗续播: 别的一首不挪")
        let paused = Frame(title: ep, elapsed: 10.064, timestamp: at(2.9), rate: 0, playing: false)
        expectEqual(j(paused), paused, "iPad 酷狗续播: 暂停帧不挪")
        _ = j(Frame(title: ep, elapsed: 0, timestamp: at(60), rate: 1, playing: true))
        let again = j(Frame(title: ep, elapsed: 20, timestamp: at(60.57), rate: 1, playing: true))
        expectEqual(ms(again.timestamp), ms(at(60.57 - K.lateResumeJumpSecs)), "iPad 酷狗续播: 同一集过后再开播一次,按新的开播帧算")
        K.resetForTesting()
        _ = K.normalized(open, bundleID: K.bundleID)
        expectEqual(ms(K.normalized(jump, bundleID: K.bundleID).timestamp), ms(at(2.880 - K.lateResumeJumpSecs)),
                    "iPad 酷狗续播: 按 bundle id 整理的那一路也挪")
        K.resetForTesting()
    }

    // ---- 放着歌按跳转指令跳转:跳转那一帧往后挪(录到的真实序列) ----
    do {
        var last: K.Last?
        let cmd = [K.CommandSeek(target: 50, at: at(30.2))]
        func sk(_ f: Frame, _ n: Frame? = nil) -> Frame { K.seekedWhilePlaying(f, normalized: n ?? f, last: &last, commandSeeks: cmd) }
        let song = "雨过后的风景"
        let playingFrame = Frame(title: song, elapsed: 6.88, timestamp: at(29.071), rate: 1, playing: true)
        expectEqual(sk(playingFrame), playingFrame, "iPad 酷狗拖动: 恢复那一帧(进度接得上)不挪")
        let seek = Frame(title: song, elapsed: 50, timestamp: at(30.346), rate: 1, playing: true)
        expectEqual(ms(sk(seek).timestamp), ms(at(30.346 + K.seekFrameLeadSecs)), "iPad 酷狗拖动: 跳转那一帧往后挪 0.14 秒")
        expectEqual(ms(sk(seek).timestamp), ms(at(30.346 + K.seekFrameLeadSecs)), "iPad 酷狗拖动: 同一帧再过一次结果不变")
        expectEqual(sk(playingFrame), playingFrame, "iPad 酷狗拖动: 轮询晚一步读到的旧帧不动、不改记住的那份")
        expectEqual(ms(sk(seek).timestamp), ms(at(30.346 + K.seekFrameLeadSecs)), "iPad 酷狗拖动: 读过旧帧之后跳转那一帧照样挪")
        let pause = Frame(title: song, elapsed: 66.43, timestamp: at(46.93), rate: 0, playing: false)
        expectEqual(sk(pause), pause, "iPad 酷狗拖动: 暂停帧不挪")
        let resume = Frame(title: song, elapsed: 66.43, timestamp: at(60), rate: 1, playing: true)
        expectEqual(sk(resume), resume, "iPad 酷狗拖动: 暂停后恢复(进度跟暂停处一样)不挪")
        let candidate = Frame(title: song, elapsed: 0.045, timestamp: at(80), rate: 1, playing: true)
        expectEqual(sk(candidate), candidate, "iPad 酷狗拖动: 换歌那份旧歌名下的锚点(进度不到 1 秒)不挪")
        let next = Frame(title: "别的歌", elapsed: 0.73, timestamp: at(80.6), rate: 1, playing: true)
        expectEqual(sk(next), next, "iPad 酷狗拖动: 换了一首不挪")
        let jumped = Frame(title: "别的歌", elapsed: 208.32, timestamp: at(81.0), rate: 1, playing: true)
        var shiftedJump = jumped
        shiftedJump.timestamp = at(81.0 - K.lateResumeJumpSecs)
        expectEqual(sk(jumped, shiftedJump), shiftedJump, "iPad 酷狗拖动: 前面已经按续播挪过的不再挪")
        var mixedLast: K.Last?
        _ = K.seekedWhilePlaying(playingFrame, normalized: playingFrame, last: &mixedLast, commandSeeks: cmd)
        _ = K.seekedWhilePlaying(seek, normalized: seek, last: &mixedLast, commandSeeks: cmd)
        for d in [0.000001, -0.000001] {
            var raw = seek
            raw.timestamp = at(30.346).addingTimeInterval(d)
            expectEqual(ms(K.seekedWhilePlaying(raw, normalized: raw, last: &mixedLast).timestamp), ms(at(30.346 + K.seekFrameLeadSecs)),
                        "iPad 酷狗拖动: 单问那份跳转帧(时刻差 \(d > 0 ? "晚" : "早") 1 微秒)照样按记下的挪")
        }
        var farSeek = seek
        farSeek.timestamp = at(30.346).addingTimeInterval(0.00001)
        expectEqual(ms(K.seekedWhilePlaying(farSeek, normalized: farSeek, last: &mixedLast).timestamp), ms(farSeek.timestamp),
                    "iPad 酷狗拖动: 时刻差 10 微秒的不当同一份跳转帧")
        K.resetForTesting()
        _ = K.normalized(playingFrame, bundleID: K.bundleID)
        K.noteCommandSent("seek", arguments: ["50.000"], at: at(30.2))
        expectEqual(ms(K.normalized(seek, bundleID: K.bundleID).timestamp), ms(at(30.346 + K.seekFrameLeadSecs)),
                    "iPad 酷狗拖动: 按 bundle id 整理的那一路按记下的指令挪")
        K.resetForTesting()
        _ = K.normalized(playingFrame, bundleID: K.bundleID)
        K.noteCommandSent("set-volume", arguments: ["50.000"], at: at(30.2))
        expectEqual(ms(K.normalized(seek, bundleID: K.bundleID).timestamp), ms(at(30.346 + K.tappedSeekFrameLeadSecs)),
                    "iPad 酷狗拖动: 别的指令不算跳转指令")
        K.resetForTesting()
        expectEqual([MediaControlClient.correctsFromResetAnchor(bundleID: K.bundleID), MediaControlClient.correctsFromResetAnchor(bundleID: mac)],
                    [true, true], "iPad 酷狗换歌: 旧歌名下的候选锚点那条修正按它自己的 bundle id 也开")
    }

    // ---- 放着歌在它界面上点进度条:跳转那一帧只挪 0.05 秒(录到的真实序列,真起点按之后的暂停帧推) ----
    do {
        func us(_ micros: Int64) -> Date { Date(timeIntervalSince1970: Double(micros) / 1_000_000) }
        // 《灰色轨迹》、《广东爱情故事》、《我是奶龙》各点一次:开播帧、跳转帧、暂停帧。
        let runs: [(String, (Double, Int64), (Double, Int64), (Double, Int64))] = [
            ("灰色轨迹", (0.259999, 1_797_385_329_277_543), (210.063995, 1_797_385_339_691_336), (253.174, 1_797_385_382_842_260)),
            ("广东爱情故事", (0.15, 1_797_385_434_736_226), (137.251007, 1_797_385_444_857_639), (182.194, 1_797_385_489_853_546)),
            ("我是奶龙", (0.052, 1_797_385_210_600_044), (100.093002, 1_797_385_225_500_796), (145.197, 1_797_385_270_667_675)),
        ]
        var tappedErr: [Int] = []
        var commandErr: [Int] = []
        for (song, open, jump, pause) in runs {
            let truth = us(pause.1).addingTimeInterval(jump.0 - pause.0)
            let first = Frame(title: song, elapsed: open.0, timestamp: us(open.1), rate: 1, playing: true)
            let seek = Frame(title: song, elapsed: jump.0, timestamp: us(jump.1), rate: 1, playing: true)
            var tapped: K.Last?
            _ = K.seekedWhilePlaying(first, normalized: first, last: &tapped)
            let t = K.seekedWhilePlaying(seek, normalized: seek, last: &tapped)
            tappedErr.append(Int((t.timestamp!.timeIntervalSince(truth) * 1000).rounded()))
            var commanded: K.Last?
            let cmd = [K.CommandSeek(target: (jump.0 * 1000).rounded() / 1000, at: us(jump.1).addingTimeInterval(-0.15))]
            _ = K.seekedWhilePlaying(first, normalized: first, last: &commanded, commandSeeks: cmd)
            let c = K.seekedWhilePlaying(seek, normalized: seek, last: &commanded, commandSeeks: cmd)
            commandErr.append(Int((c.timestamp!.timeIntervalSince(truth) * 1000).rounded()))
            expectEqual(ms(K.seekedWhilePlaying(seek, normalized: seek, last: &tapped).timestamp), ms(t.timestamp),
                        "iPad 酷狗点进度条: 同一帧再过一次按记下的挪")
        }
        expectEqual(tappedErr.allSatisfy { abs($0) <= 15 }, true, "iPad 酷狗点进度条: 挪过的起点对上暂停帧推出的真值(差不到 15 毫秒) \(tappedErr)")
        expectEqual(commandErr.allSatisfy { $0 >= 75 }, true, "iPad 酷狗点进度条: 当成指令跳转挪 0.14 就晚 75 毫秒以上 \(commandErr)")
        let jumpAt = us(1_797_385_339_691_336)
        expectEqual([K.seekLead(elapsed: 210.064, at: jumpAt, commandSeeks: [K.CommandSeek(target: 210.064, at: jumpAt.addingTimeInterval(-0.2))]),
                     K.seekLead(elapsed: 210.064, at: jumpAt, commandSeeks: [K.CommandSeek(target: 210.4, at: jumpAt.addingTimeInterval(-1.9))]),
                     K.seekLead(elapsed: 210.064, at: jumpAt, commandSeeks: [K.CommandSeek(target: 210.064, at: jumpAt.addingTimeInterval(0.05))])],
                    [K.seekFrameLeadSecs, K.seekFrameLeadSecs, K.seekFrameLeadSecs], "iPad 酷狗跳转: 对得上刚发出的跳转指令按指令挪")
        expectEqual([K.seekLead(elapsed: 210.064, at: jumpAt, commandSeeks: []),
                     K.seekLead(elapsed: 210.064, at: jumpAt, commandSeeks: [K.CommandSeek(target: 211, at: jumpAt.addingTimeInterval(-0.2))]),
                     K.seekLead(elapsed: 210.064, at: jumpAt, commandSeeks: [K.CommandSeek(target: 210.064, at: jumpAt.addingTimeInterval(-2.5))]),
                     K.seekLead(elapsed: 210.064, at: jumpAt, commandSeeks: [K.CommandSeek(target: 210.064, at: jumpAt.addingTimeInterval(0.3))])],
                    [K.tappedSeekFrameLeadSecs, K.tappedSeekFrameLeadSecs, K.tappedSeekFrameLeadSecs, K.tappedSeekFrameLeadSecs],
                    "iPad 酷狗跳转: 没有指令、目标差 0.5 秒以上、指令太旧或晚于跳转帧的按界面上点的挪")
        K.resetForTesting()
        for i in 0..<9 { K.noteCommandSent("seek", arguments: [String(format: "%.3f", Double(i))], at: jumpAt.addingTimeInterval(-0.5)) }
        K.noteCommandSent("seek", arguments: ["abc"], at: jumpAt)
        let first = Frame(title: "灰色轨迹", elapsed: 0.26, timestamp: us(1_797_385_329_277_543), rate: 1, playing: true)
        _ = K.normalized(first, bundleID: K.bundleID)
        let early = Frame(title: "灰色轨迹", elapsed: 0, timestamp: jumpAt, rate: 1, playing: true)
        expectEqual(ms(K.normalized(early, bundleID: K.bundleID).timestamp), ms(jumpAt), "iPad 酷狗跳转: 进度不到 1 秒的不当跳转")
        K.resetForTesting()
        for i in 0..<9 { K.noteCommandSent("seek", arguments: [String(format: "%.3f", 200 + Double(i))], at: jumpAt.addingTimeInterval(-0.5)) }
        _ = K.normalized(first, bundleID: K.bundleID)
        let s200 = Frame(title: "灰色轨迹", elapsed: 200.0, timestamp: jumpAt, rate: 1, playing: true)
        expectEqual(ms(K.normalized(s200, bundleID: K.bundleID).timestamp), ms(jumpAt.addingTimeInterval(K.tappedSeekFrameLeadSecs)),
                    "iPad 酷狗跳转: 只记最近 8 条指令")
        K.resetForTesting()
    }

    // ---- 跳转帧挪过之后交给位置那一侧对齐一次(录到的真实序列,真起点按之后的暂停帧推) ----
    do {
        func us(_ micros: Int64) -> Date { Date(timeIntervalSince1970: Double(micros) / 1_000_000) }
        K.resetForTesting()
        // Lyrimuse 自己发跳转到 9 秒:发出时刻、跳转帧、之后 26.180 的暂停帧。
        let sentAt = us(1_797_389_193_601_000)
        let seekAt = us(1_797_389_193_677_448)
        let truth = us(1_797_389_211_006_278).addingTimeInterval(9.0 - 26.180)
        _ = K.normalized(Frame(title: "灰色轨迹", elapsed: 29.995, timestamp: us(1_797_389_188_133_713), rate: 1, playing: true),
                         bundleID: K.bundleID)
        K.noteCommandSent("seek", arguments: ["9.000"], at: sentAt)
        let seek = K.normalized(Frame(title: "灰色轨迹", elapsed: 9.0, timestamp: seekAt, rate: 1, playing: true), bundleID: K.bundleID)
        let found = K.seekAnchor(elapsed: 9.0, now: seekAt.addingTimeInterval(0.3))
        expectEqual([ms(found), ms(seek.timestamp)], [ms(seekAt.addingTimeInterval(K.seekFrameLeadSecs)), ms(seekAt.addingTimeInterval(K.seekFrameLeadSecs))],
                    "iPad 酷狗指令跳转: 位置那一侧按进度认出挪过 0.14 的跳转帧")
        let adoptedErr = Int((truth.timeIntervalSince(found ?? seekAt) * 1000).rounded())
        let sentErr = Int((truth.timeIntervalSince(sentAt) * 1000).rounded())
        expectEqual([abs(adoptedErr) <= 15, sentErr >= 150], [true, true],
                    "iPad 酷狗指令跳转: 对齐到跳转帧差不到 15 毫秒,按发出时刻重锚早 150 毫秒以上 (\(adoptedErr), \(sentErr))")
        expectEqual([K.seekAnchor(elapsed: 9.5, now: seekAt.addingTimeInterval(0.3)) == nil,
                     K.seekAnchor(elapsed: 9.0, now: seekAt.addingTimeInterval(K.seekFrameLeadSecs + K.lateResumeAdoptWindowSecs + 0.01)) == nil,
                     K.seekAnchor(elapsed: nil, now: seekAt.addingTimeInterval(0.3)) == nil,
                     K.lateResumeAnchor(elapsed: 9.0, now: seekAt.addingTimeInterval(0.3)) == nil],
                    [true, true, true, true], "iPad 酷狗指令跳转: 进度对不上、过了 3 秒、没有进度的不认,也不算恢复晚锚点")
        _ = K.normalized(Frame(title: "灰色轨迹", elapsed: 9.0, timestamp: seekAt.addingTimeInterval(0.000001), rate: 1, playing: true),
                         bundleID: K.bundleID)
        let next = us(1_797_389_195_677_448)
        _ = K.normalized(Frame(title: "灰色轨迹", elapsed: 11.0, timestamp: next, rate: 1, playing: true), bundleID: K.bundleID)
        expectEqual([K.seekAnchor(elapsed: 9.0, now: seekAt.addingTimeInterval(0.5)) == found, K.seekAnchor(elapsed: 11.0, now: next) == nil],
                    [true, true], "iPad 酷狗指令跳转: 单问那份(差 1 微秒)不另记,接着放的普通帧不算跳转帧")
        K.resetForTesting()
        expectEqual(K.seekAnchor(elapsed: 9.0, now: seekAt.addingTimeInterval(0.3)) == nil, true, "iPad 酷狗指令跳转: 重置后不留记下的跳转帧")
        // 在它界面上点进度条退到 7.769:同样记下,按界面挪 0.05。
        let tapAt = us(1_797_389_101_789_250)
        _ = K.normalized(Frame(title: "灰色轨迹", elapsed: 27.638999, timestamp: us(1_797_389_092_282_567), rate: 1, playing: true),
                         bundleID: K.bundleID)
        _ = K.normalized(Frame(title: "灰色轨迹", elapsed: 7.769, timestamp: tapAt, rate: 1, playing: true), bundleID: K.bundleID)
        expectEqual(ms(K.seekAnchor(elapsed: 7.769, now: tapAt.addingTimeInterval(0.3))), ms(tapAt.addingTimeInterval(K.tappedSeekFrameLeadSecs)),
                    "iPad 酷狗点进度条: 跳转帧同样记下,按界面挪过的时刻")
        K.resetForTesting()
        let root0 = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let local = (try? String(contentsOfFile: root0.appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift").path,
                                 encoding: .utf8)) ?? ""
        expectEqual(sourceHas(local, "let kugouSeek = KugouIPadNowPlaying.seekAnchor(elapsed: anchorElapsedTime, now: now)")
                    && sourceHas(local, "lateResumeAt: kugouSeek, adopted: posKugouSeekAdopted) {\n posKugouSeekAdopted = kugouSeek")
                    && sourceHas(local, "trackPosSeconds = reported\n posErrEMA = 0\n return (trackPosSeconds, true)\n }\n // QQ 发了一个新锚点"),
                    true, "iPad 酷狗跳转接线: 位置那一侧读到挪过的跳转帧就对齐、记下这一份")
        expectEqual(sourceHas(local, "anchorElapsed: anchorElapsedTime, reported: reported, predicted: predicted) {\n logger.notice(\"polled start aligned:")
                    && sourceHas(local, "trackPosSeconds = reported\n posErrEMA = 0\n return (trackPosSeconds, true)\n }\n // iPad 版酷狗恢复后补来的晚锚点"),
                    true, "漏开播位置接线: 下一拍才补上的起点读到就按读数对齐")
    }

    // ---- 焦点交回时补来的暂停帧:暂停时刻取暂停帧的时间戳(录到的真实序列) ----
    do {
        func us(_ micros: Int64) -> Date { Date(timeIntervalSince1970: Double(micros) / 1_000_000) }
        // 别家占着时暂停在 42.566 @ …668.331541,25 秒后焦点交回,事件流 …693.461 才补来这一帧;上一拍在放的位置是暂停前那拍。
        let frameAt = us(1_797_385_668_331_541)
        let arrived = us(1_797_385_693_461_000)
        let sampled = us(1_797_385_667_900_000)
        let now = us(1_797_385_693_700_000)
        func stop(_ pauseAt: Date?) -> Int? {
            MediaControlClient.pausedPositionSeconds(elapsedTime: 42.566, anchorTimestamp: frameAt, lastPlaying: (42.171, sampled),
                                                     pauseObservedAt: pauseAt, now: now).map { Int(($0 * 1000).rounded()) }
        }
        expectEqual(stop(arrived), 67_732, "酷狗焦点交回暂停: 按事件流到达时刻当暂停时刻,外推出整段占用(复现原来的 67.732)")
        for bundle in [K.bundleID, KugouLiteNowPlaying.bundleID] {
            let instant = MediaControlClient.pauseInstant(bundleID: bundle, observedAt: arrived, playbackRate: 0, anchorTimestamp: frameAt)
            expectEqual(stop(instant), 42_566, "酷狗焦点交回暂停(\(bundle)): 暂停时刻取暂停帧的时间戳,停在暂停帧的进度")
        }
        let live = us(1_797_385_668_360_000)
        expectEqual(stop(MediaControlClient.pauseInstant(bundleID: K.bundleID, observedAt: live, playbackRate: 0, anchorTimestamp: frameAt)),
                    stop(live), "酷狗当场暂停: 取暂停帧时间戳跟取到达时刻停在同一处")
        expectEqual([MediaControlClient.pauseInstant(bundleID: PlaybackPlayer.spotify.bundleIdentifier, observedAt: arrived, playbackRate: 0,
                                                     anchorTimestamp: frameAt),
                     MediaControlClient.pauseInstant(bundleID: K.bundleID, observedAt: arrived, playbackRate: 1, anchorTimestamp: frameAt),
                     MediaControlClient.pauseInstant(bundleID: K.bundleID, observedAt: arrived, playbackRate: nil, anchorTimestamp: frameAt),
                     MediaControlClient.pauseInstant(bundleID: K.bundleID, observedAt: arrived, playbackRate: 0, anchorTimestamp: nil)],
                    [arrived, arrived, arrived, arrived],
                    "酷狗焦点交回暂停: 别家、速率不是 0、没报速率、没有时间戳的仍按事件到达时刻(Mac 版另见 own-seek-pause)")
        let spotifyStart = frameAt.addingTimeInterval(-40)
        expectEqual(MediaControlClient.pausedPositionSeconds(
                        elapsedTime: 0, anchorTimestamp: spotifyStart, lastPlaying: (42.171, sampled),
                        pauseObservedAt: MediaControlClient.pauseInstant(bundleID: PlaybackPlayer.spotify.bundleIdentifier, observedAt: live,
                                                                          playbackRate: 0, anchorTimestamp: spotifyStart),
                        now: now).map { Int(($0 * 1000).rounded()) }, 42_631,
                    "酷狗焦点交回暂停: 别家锚点早于暂停事件的照旧把上一拍外推到事件时刻")
    }

    // ---- 单曲循环回到开头:回绕那一帧往后挪(录到的真实序列) ----
    do {
        func us(_ micros: Int64) -> Date { Date(timeIntervalSince1970: Double(micros) / 1_000_000) }
        // iPad 版《安和桥》(251 秒):暂停中跳到 246、恢复,自己放完回到开头,之后暂停帧 9.04 @ 82.402257,声音也在这一刻停。
        var last: K.Last?
        func sk(_ f: Frame) -> Frame { K.seekedWhilePlaying(f, normalized: f, last: &last) }
        let song = "安和桥"
        let before = Frame(title: song, elapsed: 246, timestamp: us(1_795_413_068_228_629), rate: 1, playing: true, duration: 251)
        expectEqual(sk(before), before, "酷狗单曲循环: 回绕前那一帧不动")
        let wrap = Frame(title: song, elapsed: 0, timestamp: us(1_795_413_073_241_999), rate: 1, playing: true, duration: 251)
        let truth = us(1_795_413_082_402_257).addingTimeInterval(-9.04)
        let shifted = sk(wrap)
        expectEqual(ms(shifted.timestamp), ms(us(1_795_413_073_241_999).addingTimeInterval(K.loopRestartLeadSecs)),
                    "酷狗单曲循环: 回绕那一帧往后挪 0.115 秒")
        expectEqual(shifted.timestamp.map { abs($0.timeIntervalSince(truth)) < 0.01 }, true,
                    "酷狗单曲循环: 挪过的起点对上暂停帧推出的真值(差不到 10 毫秒)")
        expectEqual(sk(wrap), shifted, "酷狗单曲循环: 同一帧再过一次结果不变")
        var echo = wrap
        echo.playing = false
        expectEqual(ms(sk(echo).timestamp), ms(shifted.timestamp), "酷狗单曲循环: 紧跟着来的 {playing:false} 那一行同样挪")
        expectEqual(sk(before), before, "酷狗单曲循环: 轮询晚一步读到的旧帧不动")
        expectEqual(ms(sk(wrap).timestamp), ms(shifted.timestamp), "酷狗单曲循环: 读过旧帧之后回绕那一帧照样挪")
        let pause = Frame(title: song, elapsed: 9.04, timestamp: us(1_795_413_082_402_257), rate: 0, playing: false, duration: 251)
        expectEqual(sk(pause), pause, "酷狗单曲循环: 之后的暂停帧不动")
        var mixedLoop: K.Last?
        _ = K.seekedWhilePlaying(before, normalized: before, last: &mixedLoop)
        _ = K.seekedWhilePlaying(wrap, normalized: wrap, last: &mixedLoop)
        for d in [0.000001, -0.000001] {
            var raw = wrap
            raw.timestamp = us(1_795_413_073_241_999).addingTimeInterval(d)
            expectEqual(ms(K.seekedWhilePlaying(raw, normalized: raw, last: &mixedLoop).timestamp), ms(shifted.timestamp),
                        "酷狗单曲循环: 单问那份回绕帧(时刻差 \(d > 0 ? "晚" : "早") 1 微秒)照样挪")
        }

        func once(_ previous: Frame, _ frame: Frame) -> Frame {
            var fresh: K.Last?
            _ = K.seekedWhilePlaying(previous, normalized: previous, last: &fresh)
            return K.seekedWhilePlaying(frame, normalized: frame, last: &fresh)
        }
        var candidate = wrap
        candidate.duration = 279.5
        expectEqual(once(before, candidate), candidate, "酷狗单曲循环: 两步式换歌(旧歌名下带着下一首时长的那份)不挪")
        var noDuration = wrap
        noDuration.duration = nil
        expectEqual(once(before, noDuration), noDuration, "酷狗单曲循环: 回绕那一帧没有时长不挪")
        var beforeNoDuration = before
        beforeNoDuration.duration = nil
        expectEqual(once(beforeNoDuration, wrap), wrap, "酷狗单曲循环: 上一帧没有时长不挪")
        var later = wrap
        later.elapsed = 0.5
        expectEqual(once(before, later), later, "酷狗单曲循环: 进度不在开头不挪")
        // 真机另一次:回绕帧带着 0.083 秒进度 @67.507861(上一帧 246 @62.327257),暂停帧 9.110 @76.569728 推出真起点 67.459728,
        // 这一帧推出的起点只早 0.035 秒,挪了反而晚 0.085。
        let partBefore = Frame(title: song, elapsed: 246, timestamp: us(1_795_445_062_327_257), rate: 1, playing: true, duration: 251)
        let partWrap = Frame(title: song, elapsed: 0.082999, timestamp: us(1_795_445_067_507_861), rate: 1, playing: true, duration: 251)
        expectEqual(once(partBefore, partWrap), partWrap, "酷狗单曲循环: 回绕帧带着一点进度(本来只早约 0.03 秒)不挪")
        var middle = before
        middle.elapsed = 120
        expectEqual(once(middle, wrap), wrap, "酷狗单曲循环: 上一帧推到这一刻没放到结尾(拖回开头)不挪")
        var stopped = before
        stopped.elapsed = 250.9
        stopped.timestamp = us(1_795_413_072_241_999)
        stopped.rate = 0
        stopped.playing = false
        expectEqual(once(stopped, wrap), wrap, "酷狗单曲循环: 上一帧停在结尾、没在放(这是重新播放)不挪")
        var other = wrap
        other.title = "别的歌"
        expectEqual(once(before, other), other, "酷狗单曲循环: 换了一首不挪")

        K.resetForTesting()
        _ = K.normalized(before, bundleID: K.bundleID)
        expectEqual(ms(K.normalized(wrap, bundleID: K.bundleID).timestamp), ms(shifted.timestamp),
                    "酷狗单曲循环: iPad 版按 bundle id 整理的那一路也挪")
        for id in [PlaybackPlayer.appleMusic.bundleIdentifier, PlaybackPlayer.spotify.bundleIdentifier,
                   NetEaseIPadNowPlaying.bundleID] {
            K.resetForTesting()
            _ = K.normalized(before, bundleID: id)
            expectEqual(K.normalized(wrap, bundleID: id), wrap, "酷狗单曲循环: 别的播放器(\(id))不动")
        }

        // Mac 版《灵魂相愿》(300 秒,02 章「酷狗单曲循环报暂停」那次音频真值,时刻相对 seek):旧锚点 292 @ +0.06,回绕锚点 0 @ +8.14,
        // 回绕后一直报 playing:false、速率 1;暂停时声音 +16.94 停、冻结值 8.692。
        K.resetForTesting()
        let base = 1_795_400_000.0
        let macBefore = Frame(title: "灵魂相愿", elapsed: 292, timestamp: Date(timeIntervalSince1970: base + 0.06), rate: 1,
                              playing: true, duration: 300)
        let macWrap = Frame(title: "灵魂相愿", elapsed: 0, timestamp: Date(timeIntervalSince1970: base + 8.14), rate: 1,
                            playing: true, duration: 300)
        let macTruth = Date(timeIntervalSince1970: base + 16.94 - 8.692)
        expectEqual(K.normalized(macBefore, bundleID: mac), macBefore, "酷狗单曲循环 Mac 版: 回绕前那一帧不动")
        let macShifted = K.normalized(macWrap, bundleID: mac)
        expectEqual(macShifted.timestamp.map { abs($0.timeIntervalSince(macTruth)) < 0.02 }, true,
                    "酷狗单曲循环 Mac 版: 挪过的起点对上暂停冻结值推出的真值")
        var macEcho = macWrap
        macEcho.playing = false
        expectEqual(ms(K.normalized(macEcho, bundleID: mac).timestamp), ms(macShifted.timestamp),
                    "酷狗单曲循环 Mac 版: 紧跟着的 playing:false(速率 1)那一行同样挪,在放按速率判")
        var macNext = macEcho
        macNext.elapsed = 290
        macNext.timestamp = Date(timeIntervalSince1970: base + 8.26 + 290)
        let macSecond = Frame(title: "灵魂相愿", elapsed: 0, timestamp: Date(timeIntervalSince1970: base + 8.14 + 300),
                              rate: 1, playing: false, duration: 300)
        _ = K.normalized(macNext, bundleID: mac)
        expectEqual(ms(K.normalized(macSecond, bundleID: mac).timestamp), ms(macSecond.timestamp?.addingTimeInterval(K.loopRestartLeadSecs)),
                    "酷狗单曲循环 Mac 版: 第二遍(一直报 playing:false)同样挪")
        K.resetForTesting()
        let macSeekFrom = Frame(title: "灵魂相愿", elapsed: 10, timestamp: Date(timeIntervalSince1970: base), rate: 1, playing: true, duration: 300)
        let macSeek = Frame(title: "灵魂相愿", elapsed: 120, timestamp: Date(timeIntervalSince1970: base + 2), rate: 1, playing: true, duration: 300)
        _ = K.normalized(macSeekFrom, bundleID: mac)
        expectEqual(K.normalized(macSeek, bundleID: mac), macSeek, "酷狗单曲循环 Mac 版: 只走回绕这一步,放着歌拖进度不挪")
        K.resetForTesting()
        let macCandidate = Frame(title: "灵魂相愿", elapsed: 0, timestamp: Date(timeIntervalSince1970: base + 8.14), rate: 1,
                                 playing: true, duration: 233.038)
        _ = K.normalized(macBefore, bundleID: mac)
        expectEqual(K.normalized(macCandidate, bundleID: mac), macCandidate, "酷狗单曲循环 Mac 版: 两步式换歌那份不挪")
        K.resetForTesting()
    }

    // ---- 单曲循环回到开头:事件流逐行喂、单问那一份(录到的真实序列) ----
    do {
        K.resetForTesting()
        defer { K.resetForTesting() }
        func line(_ payload: String, diff: Bool = true) -> Data {
            Data("{\"type\":\"data\",\"diff\":\(diff),\"payload\":{\(payload)}}".utf8)
        }
        let lines = [
            line("\"artist\":\"宋冬野\",\"timestampEpochMicros\":1795411475178661,\"contentItemIdentifier\":\"FBBE\",\"title\":\"安和桥\","
                + "\"bundleIdentifier\":\"\(K.bundleID)\",\"elapsedTimeMicros\":16604000,\"album\":\"安和桥北\",\"durationMicros\":251000000,"
                + "\"processIdentifier\":12751,\"playbackRate\":0,\"playing\":false", diff: false),
            line("\"timestampEpochMicros\":1795413067044241,\"contentItemIdentifier\":\"FBEA\",\"elapsedTimeMicros\":246000000"),
            line("\"timestampEpochMicros\":1795413067637414,\"contentItemIdentifier\":\"379C\""),
            line("\"playing\":true"),
            line("\"timestampEpochMicros\":1795413068228629,\"contentItemIdentifier\":\"DFB4\",\"playbackRate\":1"),
            line("\"timestampEpochMicros\":1795413073241999,\"contentItemIdentifier\":\"CB77\",\"elapsedTimeMicros\":0"),
            line("\"playing\":false"),
            line("\"contentItemIdentifier\":\"6ADE\",\"elapsedTimeMicros\":9040000,\"timestampEpochMicros\":1795413082402257,\"playbackRate\":0"),
        ]
        var merged: [String: Any] = [:]
        var keys: [String?] = []
        var changes: [String?] = []
        for l in lines {
            let d = MediaControlStreamWatcher.digest(line: l, merged: merged, arrivedAt: Date(timeIntervalSince1970: 1_795_413_090))
            merged = d.merged
            keys.append(d.anchorKey)
            changes.append(d.trackChangeKey)
        }
        func later(_ raw: String) -> String? {
            MediaControlClient.parseTimestamp(raw).flatMap {
                MediaControlMicros.timestampString($0.addingTimeInterval(K.loopRestartLeadSecs).timeIntervalSince1970 * 1_000_000)
            }
        }
        let shifted = later("@1795413073241999")
        expectEqual(keys[5], MediaControlClient.anchorKey(artist: "宋冬野", title: "安和桥", elapsedTime: 0, timestamp: shifted),
                    "酷狗单曲循环事件流: 回绕那一行的锚点身份按挪过的时刻算,跟轮询那一路一致")
        expectEqual(keys[7], MediaControlClient.anchorKey(artist: "宋冬野", title: "安和桥", elapsedTime: 9.04,
                                                          timestamp: "@1795413082402257"),
                    "酷狗单曲循环事件流: 之后的暂停帧原样")
        expectEqual(changes.dropFirst().allSatisfy { $0 == nil }, true, "酷狗单曲循环事件流: 回绕和紧跟的 playing:false 不算换歌")

        K.resetForTesting()
        let mac = PlaybackPlayer.kugou.bundleIdentifier
        let macLines = [
            line("\"title\":\"灵魂相愿\",\"artist\":\"张碧晨\",\"bundleIdentifier\":\"\(mac)\",\"elapsedTimeMicros\":292000000,"
                + "\"timestampEpochMicros\":1795400000060000,\"durationMicros\":300000000,\"playbackRate\":1,\"playing\":true", diff: false),
            line("\"elapsedTimeMicros\":0,\"timestampEpochMicros\":1795400008140000,\"contentItemIdentifier\":\"A1\""),
            line("\"playing\":false"),
            line("\"playbackRate\":0,\"elapsedTimeMicros\":8692000,\"timestampEpochMicros\":1795400016940000"),
        ]
        merged = [:]
        keys = []
        var paused: [Bool] = []
        for l in macLines {
            let d = MediaControlStreamWatcher.digest(line: l, merged: merged, arrivedAt: Date(timeIntervalSince1970: 1_795_400_020))
            merged = d.merged
            keys.append(d.anchorKey)
            paused.append(d.pausedAtArrival)
        }
        let macShifted = later("@1795400008140000")
        expectEqual(keys[1], MediaControlClient.anchorKey(artist: "张碧晨", title: "灵魂相愿", elapsedTime: 0, timestamp: macShifted),
                    "酷狗单曲循环事件流 Mac 版: 回绕那一行的锚点身份按挪过的时刻算")
        expectEqual(paused, [false, false, true, true], "酷狗单曲循环事件流 Mac 版: 暂停信号照旧(playing:false 和速率 0 都报)")
        expectEqual((merged["playbackRate"] as? NSNumber)?.doubleValue, 0, "酷狗单曲循环事件流 Mac 版: 合并状态存了速率")

        K.resetForTesting()
        func helper(_ anchor: Double, ts: Double) -> Data {
            Data(("{\"bundleIdentifier\":\"\(mac)\",\"title\":\"灵魂相愿\",\"artist\":\"张碧晨\",\"duration\":300,\"playbackRate\":1,"
                + "\"playing\":true,\"anchorElapsedTime\":\(anchor),\"elapsedTime\":\(anchor),\"timestamp\":\(ts)}").utf8)
        }
        _ = K.normalizedPayload(helper(292, ts: 1_795_400_000.06), now: Date(timeIntervalSince1970: 1_795_400_001))
        let out = K.normalizedPayload(helper(0, ts: 1_795_400_008.14), now: Date(timeIntervalSince1970: 1_795_400_010.14))
        let object = (try? JSONSerialization.jsonObject(with: out)) as? [String: Any]
        expectEqual([(object?["timestamp"] as? Double).map { ($0 * 1000).rounded() / 1000 },
                     (object?["elapsedTime"] as? Double).map { ($0 * 1000).rounded() / 1000 }],
                    [1_795_400_008.255, 1.885], "酷狗单曲循环单问 Mac 版: 锚点时刻往后挪,此刻进度按挪过的时刻外推")
    }

    // ---- 长停后按「播放」:挪过的晚锚点不当陈旧重发丢掉(录到的真实序列) ----
    do {
        K.resetForTesting()
        defer { K.resetForTesting() }
        func us(_ micros: Int64) -> Date { Date(timeIntervalSince1970: Double(micros) / 1_000_000) }
        // 《安和桥》停在 9.795 好几个小时,按「播放」:先只换时间戳 @502.749976,0.62 秒后补来速率 1 @503.366130,
        // 之后暂停帧 17.941 @511.035996,推出的真起点 502.890。
        let song = "安和桥"
        _ = K.normalized(Frame(title: song, elapsed: 9.795, timestamp: us(1_795_421_511_412_579), rate: 0, playing: false, duration: 251),
                         bundleID: K.bundleID)
        let resume = K.normalized(Frame(title: song, elapsed: 9.795, timestamp: us(1_795_442_502_749_976), rate: 0, playing: false,
                                        duration: 251), bundleID: K.bundleID)
        expectEqual(resume.rate, 1, "iPad 酷狗长停恢复: 只换时间戳那一帧补成在放")
        let late = K.normalized(Frame(title: song, elapsed: 9.795, timestamp: us(1_795_442_503_366_130), rate: 1, playing: true,
                                      duration: 251), bundleID: K.bundleID)
        let truth = us(1_795_442_511_035_996).addingTimeInterval(-(17.941 - 9.795))
        expectEqual(late.timestamp.map { abs($0.timeIntervalSince(truth)) < 0.03 }, true,
                    "iPad 酷狗长停恢复: 晚锚点挪过之后对上暂停帧推出的真值(±0.03 秒)")
        let lateString = late.timestamp.flatMap { MediaControlMicros.timestampString($0.timeIntervalSince1970 * 1_000_000) }
        expectEqual(K.isLateResumeFrame(MediaControlClient.parseTimestamp(lateString)), true,
                    "iPad 酷狗长停恢复: 挪过的晚锚点经微秒字符串转一道仍认得出")
        expectEqual([K.isLateResumeFrame(late.timestamp?.addingTimeInterval(0.0000015)),
                     K.isLateResumeFrame(late.timestamp?.addingTimeInterval(0.00001))], [true, false],
                    "iPad 酷狗长停恢复: 差 2 微秒以内(微秒字符串截断)算同一份,再远不算")
        expectEqual([K.isLateResumeFrame(resume.timestamp), K.isLateResumeFrame(us(1_795_442_503_366_130))], [false, false],
                    "iPad 酷狗长停恢复: 恢复那一帧、晚锚点原样的时刻不算")
        let now = us(1_795_442_503_700_000)
        expectEqual([K.lateResumeAnchor(elapsed: 9.795, now: now) == late.timestamp,
                     K.lateResumeAnchor(elapsed: 9.8, now: now) == nil,
                     K.lateResumeAnchor(elapsed: 9.795, now: now.addingTimeInterval(K.lateResumeAdoptWindowSecs)) == nil,
                     K.lateResumeAnchor(elapsed: nil, now: now) == nil],
                    [true, true, true, true], "iPad 酷狗长停恢复: 位置那一侧按进度认出刚挪过的晚锚点,进度对不上、过了 3 秒不认")
        let lateAgain = K.normalized(Frame(title: song, elapsed: 9.795, timestamp: us(1_795_442_503_366_130).addingTimeInterval(0.000001),
                                           rate: 1, playing: true, duration: 251), bundleID: K.bundleID)
        expectEqual([late.timestamp.flatMap { a in lateAgain.timestamp.map { MediaControlMicros.sameInstant($0, a) } } == true,
                     K.lateResumeAnchor(elapsed: 9.795, now: now) == late.timestamp],
                    [true, true], "iPad 酷狗长停恢复: 单问那份晚锚点(原始浮点、差 1 微秒)挪到同一处,不另记一份")
        let root0 = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let local = (try? String(contentsOfFile: root0.appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift").path,
                                 encoding: .utf8)) ?? ""
        expectEqual(sourceHas(local, "let kugouLateResume = KugouIPadNowPlaying.lateResumeAnchor(elapsed: anchorElapsedTime, now: now)")
                    && sourceHas(local, "posKugouLateResumeAdopted = kugouLateResume")
                    && sourceHas(local, "trackPosSeconds = reported\n posErrEMA = 0\n return (trackPosSeconds, true)\n }\n // iPad 版酷狗的跳转帧挪过之后"),
                    true, "iPad 酷狗长停恢复接线: 位置那一侧读到晚锚点就对齐、记下这一份")

        let track = MediaControlSnapshot.trackKey(artist: "宋冬野", title: song)
        let kept = MC.PlayingAnchor(track: track, elapsed: 9.795, timestamp: "@1795442502749976", instant: us(1_795_442_502_749_976))
        func stale(_ ts: String, late: Bool, bundleID: String? = mac) -> Bool {
            MC.isStaleAnchorRepublish(last: kept, track: track, elapsed: 9.795, timestamp: ts, duration: 251, bundleID: bundleID,
                                      now: us(1_795_442_503_500_000), lateResumeFrame: late)
        }
        expectEqual(stale("@1795442502876130", late: true), false, "iPad 酷狗长停恢复: 挪过的晚锚点不当陈旧重发(bundle id 已换成 Mac 版)")
        expectEqual(stale("@1795442502876130", late: false), true, "iPad 酷狗长停恢复: 没标记的同形锚点照旧当重发")
        expectEqual(stale("@1795442504049976", late: true), true, "iPad 酷狗长停恢复: 晚过补来窗口的照旧当重发")
        expectEqual(stale("@1795442502649976", late: true), true, "iPad 酷狗长停恢复: 比保留的那份早的照旧当重发")
        func movedStart(_ ts: String, moved: Bool = true) -> Bool {
            MC.isStaleAnchorRepublish(last: MC.PlayingAnchor(track: track, elapsed: 0.05, timestamp: "@1795442502749976", instant: us(1_795_442_502_749_976)),
                                      track: track, elapsed: 0.05, timestamp: ts, duration: 251, bundleID: mac, now: us(1_795_442_504_500_000),
                                      movedStartFrame: moved)
        }
        expectEqual([movedStart("@1795442502299976"), movedStart("@1795442502299976", moved: false), movedStart("@1795442503199976")], [false, true, true],
                    "漏开播锚点: 下一拍才往前挪的不当陈旧重发,没标记的、时刻更晚的照旧当重发")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let client = (try? String(contentsOfFile: root.appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift").path,
                                  encoding: .utf8)) ?? ""
        expectEqual(sourceHas(client, "lateResumeFrame: KugouIPadNowPlaying.isLateResumeFrame(parseTimestamp(timestamp))"), true,
                    "iPad 酷狗长停恢复接线: 判陈旧重发时问这一份是不是挪过的晚锚点")
        expectEqual(sourceHas(client, "movedStartFrame: KugouIPadNowPlaying.isLateStartFrame(parseTimestamp(timestamp))\n || KugouLiteNowPlaying.isMissedStartFrame(parseTimestamp(timestamp))"), true,
                    "漏开播锚点接线: 判陈旧重发时问两个播放器这一份是不是挪过的开播锚点")
    }

    // ---- 事件流:真实的几行逐行喂,恢复那一行报恢复、暂停那几行报暂停、晚锚点的身份按挪过的时刻算 ----
    do {
        K.resetForTesting()
        defer { K.resetForTesting() }
        func line(_ payload: String, diff: Bool = true) -> Data {
            Data("{\"type\":\"data\",\"diff\":\(diff),\"payload\":{\(payload)}}".utf8)
        }
        let lines = [
            line("\"bundleIdentifier\":\"\(K.bundleID)\",\"title\":\"该怎么写我\",\"artist\":\"沈才华\",\"album\":\"该怎么写我\","
                + "\"playing\":true,\"playbackRate\":1,\"elapsedTimeMicros\":100000000,\"timestampEpochMicros\":1795405323000000,"
                + "\"durationMicros\":215160003", diff: false),
            line("\"playing\":false"),
            line("\"contentItemIdentifier\":\"F02C\",\"elapsedTimeMicros\":106749000,\"timestampEpochMicros\":1795405329816505,\"playbackRate\":0"),
            line("\"timestampEpochMicros\":1795405341760934,\"contentItemIdentifier\":\"BFCC\""),
            line("\"playing\":true"),
            line("\"contentItemIdentifier\":\"1BB8\",\"elapsedTimeMicros\":106766998,\"timestampEpochMicros\":1795405342341057,\"playbackRate\":1"),
            line("\"playing\":false"),
            line("\"contentItemIdentifier\":\"527E\",\"elapsedTimeMicros\":110971000,\"timestampEpochMicros\":1795405346048782,\"playbackRate\":0"),
            line("\"timestampEpochMicros\":1795405348043126,\"contentItemIdentifier\":\"86A0\""),
            line("\"timestampEpochMicros\":1795405352276464,\"contentItemIdentifier\":\"B576\",\"elapsedTimeMicros\":115200000"),
        ]
        var merged: [String: Any] = [:]
        var resumed: [Bool] = []
        var paused: [Bool] = []
        var keys: [String?] = []
        for l in lines {
            let d = MediaControlStreamWatcher.digest(line: l, merged: merged, arrivedAt: Date(timeIntervalSince1970: 1_795_405_360))
            merged = d.merged
            resumed.append(d.resumedAtArrival)
            paused.append(d.pausedAtArrival)
            keys.append(d.anchorKey)
        }
        expectEqual(resumed, [true, false, false, true, true, false, false, false, true, false],
                    "iPad 酷狗事件流: 只换时间戳的两行(暂停 12 秒、2 秒后按「播放」)报恢复")
        expectEqual(paused, [false, true, true, false, false, false, true, true, false, true],
                    "iPad 酷狗事件流: 暂停帧报暂停,补成在放之后那一帧不带速率、不报 playing:false 也认")
        let shifted = MediaControlMicros.timestampString((1_795_405_342.341057 - K.lateResumeFrameSecs) * 1_000_000)
        expectEqual(keys[5], MediaControlClient.anchorKey(artist: "沈才华", title: "该怎么写我", elapsedTime: 106.766998,
                                                          timestamp: shifted),
                    "iPad 酷狗事件流: 晚锚点的身份按挪过的时刻算,跟轮询那一路一致")
        expectEqual(merged["playbackRate"] as? Double, 0, "iPad 酷狗事件流: 合并状态留原样")
    }

    // ---- 单问那一份 ----
    do {
        K.resetForTesting()
        defer { K.resetForTesting() }
        func helper(_ ts: Double, rate: Int) -> Data {
            Data(("{\"bundleIdentifier\":\"\(K.bundleID)\",\"title\":\"该怎么写我\",\"artist\":\"沈才华\",\"album\":\"该怎么写我\","
                + "\"duration\":215.16,\"playbackRate\":\(rate),\"playing\":\(rate == 1),\"isMusicApp\":true,\"processIdentifier\":12751,"
                + "\"anchorElapsedTime\":14.3,\"elapsedTime\":14.3,\"timestamp\":\(ts)}").utf8)
        }
        _ = NowPlayingClientsProbe.decodeSnapshot(helper(1_795_401_848.950, rate: 0))
        let quiet = K.normalizedPayload(helper(1_795_401_850.943, rate: 0), now: Date(timeIntervalSince1970: 1_795_401_852.943))
        let object = (try? JSONSerialization.jsonObject(with: quiet)) as? [String: Any]
        expectEqual([object?["playbackRate"] as? Double, (object?["elapsedTime"] as? Double).map { ($0 * 1000).rounded() / 1000 }],
                    [1, 16.3], "iPad 酷狗单问: 补成在放,此刻进度按恢复那一刻外推")
        let other = Data("{\"bundleIdentifier\":\"\(mac)\",\"title\":\"x\",\"anchorElapsedTime\":1,\"timestamp\":1}".utf8)
        expectEqual(K.normalizedPayload(other), other, "iPad 酷狗单问: 别的播放器原样")
    }

    // ---- 自然连播不报新歌名:按录到的真实序列(随机模式三次之一) ----
    do {
        var seen: R.Seen?
        var pending: R.Pending?
        var queue: R.Queue?
        var asked = 0
        func r(_ names: N, elapsed: Double, ts: Double, now: Double) -> N {
            R.repaired(names, elapsed: elapsed, timestamp: at(ts), now: at(now), seen: &seen, pending: &pending,
                       queue: { asked += 1; return queue })
        }
        let old = N(title: "开始懂了", artist: "孙燕姿", album: "我要的幸福", duration: 271.493011)
        var next = old
        next.duration = 239.095001
        let listened = R.Song(title: "听说你", artist: "于冬然", album: "听说你", seconds: 239)
        queue = R.Queue(songs: [R.Song(title: "开始懂了", artist: "孙燕姿", album: "我要的幸福", seconds: 271),
                                R.Song(title: "安和桥", artist: "宋冬野", album: "安和桥北", seconds: 251), listened])
        expectEqual(r(old, elapsed: 267, ts: 17.6, now: 18), old, "iPad 酷狗换歌名: 平常的帧原样")
        expectEqual(r(next, elapsed: 0.151, ts: 22.8, now: 23.2), next, "iPad 酷狗换歌名: 旧歌名下换了时长的那份锚点,宽限期内原样(两步式的新歌名还会来)")
        expectEqual(asked, 0, "iPad 酷狗换歌名: 宽限期内不读名单")
        expectEqual(r(next, elapsed: 0.151, ts: 22.8, now: 25),
                    N(title: "听说你", artist: "于冬然", album: "听说你", duration: 239.095001),
                    "iPad 酷狗换歌名: 过了宽限期还是旧歌名,按时长在队列里认出这一首")
        expectEqual(r(next, elapsed: 0.151, ts: 22.8, now: 27).title, "听说你", "iPad 酷狗换歌名: 之后每拍照样认")
        let real = N(title: "听说你", artist: "于冬然", album: "听说你", duration: 239.095001)
        expectEqual(r(real, elapsed: 10.431, ts: 33.1, now: 33.2), real, "iPad 酷狗换歌名: 暂停时真名到了就作罢")
        expectEqual(pending == nil, true, "iPad 酷狗换歌名: 真名到了清掉记着的那份")

        seen = nil
        pending = nil
        queue = nil
        _ = r(old, elapsed: 267, ts: 17.6, now: 18)
        _ = r(next, elapsed: 0.151, ts: 22.8, now: 23.2)
        expectEqual(r(next, elapsed: 0.151, ts: 22.8, now: 25), N(title: nil, artist: nil, album: nil, duration: 239.095001),
                    "iPad 酷狗换歌名: 没有名单(没授完全磁盘访问)时报空,不拿上一首往下走")

        seen = nil
        pending = nil
        _ = r(old, elapsed: 267, ts: 17.6, now: 18)
        _ = r(next, elapsed: 0.151, ts: 22.8, now: 23.2)
        let twoStep = N(title: "听说你", artist: "于冬然", album: "听说你", duration: 239.095001)
        expectEqual(r(twoStep, elapsed: 0.48, ts: 23.5, now: 23.6), twoStep, "iPad 酷狗换歌名: 两步式新歌名按时到,原样")
        expectEqual(r(twoStep, elapsed: 0.48, ts: 23.5, now: 30), twoStep, "iPad 酷狗换歌名: 之后不再动它")

        seen = nil
        pending = nil
        queue = R.Queue(songs: [R.Song(title: "开始懂了", artist: "孙燕姿", album: "我要的幸福", seconds: 271)])
        _ = r(old, elapsed: 10, ts: 10, now: 10)
        var seeked = old
        seeked.duration = 271.493011
        expectEqual(r(seeked, elapsed: 0.1, ts: 20, now: 30), seeked, "iPad 酷狗换歌名: 时长没变的回到开头(单曲循环、拖回开头)不算")
        var late = old
        late.duration = 239.095001
        expectEqual(r(late, elapsed: 30, ts: 40, now: 50), late, "iPad 酷狗换歌名: 时长变了但进度不在开头的不算")
        R.resetForTesting()
        defer { R.resetForTesting() }
        _ = R.repaired(old, elapsed: 267, timestamp: at(17.6), bundleID: mac, now: at(18))
        expectEqual(R.repaired(next, elapsed: 0.151, timestamp: at(22.8), bundleID: mac, now: at(30)), next,
                    "iPad 酷狗换歌名: Mac 版不动")
    }

    // ---- 换歌名:新歌名先到、时长是 0 或上一首的,稍后补真时长,不算换歌(按录到的真实序列) ----
    do {
        var seen: R.Seen?
        var pending: R.Pending?
        var queue: R.Queue?
        func epoch(_ s: Double) -> Date { Date(timeIntervalSince1970: 1_795_484_000 + s) }
        func feed(_ steps: [Step]) -> [N] {
            seen = nil
            pending = nil
            return steps.map {
                R.repaired($0.names, elapsed: $0.elapsed, timestamp: epoch($0.ts), now: epoch($0.now), seen: &seen,
                           pending: &pending, queue: { queue })
            }
        }
        func song(_ title: String, _ artist: String, _ album: String, _ seconds: Double) -> R.Song {
            R.Song(title: title, artist: artist, album: album, seconds: seconds)
        }
        let songs: [R.Song] = [
            song("慌啥子嘛", "赵本山", "慌啥子嘛 (赵本山版)", 189),
            song("一整个宇宙换一颗红豆 (热门氛围版)", "DD小新", "一整个宇宙换一颗红豆（新氛围纯享版）", 142),
            song("雨过后的风景", "Dizzy Dizzo (蔡诗芸)", "黑色彩虹", 243),
            song("Matter of Time", "DJ铁柱(官方认证）", "Matter of Time", 129),
            song("心之火", "DJ小蒋、ycccc", "蒋蒋", 292),
            song("偏爱", "张芸京", "破天荒", 212),
            song("唯一", "G.E.M.邓紫棋", "T.I.M.E.", 253),
            song("我好像在哪见过你", "薛之谦", "初学者", 279),
            song("此生不换", "青鸟飞鱼", "仙剑奇侠传三 电视剧原声带", 265),
            song("青花", "周传雄", "蓝色土耳其", 297),
            song("我怀念的", "孙燕姿", "逆光", 289),
            song("下完这场雨", "后弦", "下完这场雨", 271),
            song("老朋友的酒 (三五知己)", "张良、王清楠、王超然", "老朋友的酒 (三五知己)", 250),
            song("爱错", "王力宏", "心中的日月", 238),
            song("一路向北", "周杰伦", "J III MP3 Player", 294),
            song("听说你", "于冬然", "听说你", 239),
            song("春泥", "余超颖", "春泥", 240),
            song("安和桥", "宋冬野", "安和桥北", 251),
            song("演员", "薛之谦", "绅士", 261),
            song("模特", "李荣浩", "模特", 306),
            song("开始懂了", "孙燕姿", "我要的幸福", 271),
            song("一直很安静", "阿桑", "寂寞在唱歌", 250),
            song("天亮以前说再见", "热水福", "天亮以前说再见", 240),
            song("指纹", "杜宣达", "指纹", 240),
        ]
        let real = R.Queue(songs: songs, shuffleCurrent: 9, shuffleAt: 1_795_484_695.832)
        func names(_ s: R.Song, _ duration: Double) -> N { N(title: s.title, artist: s.artist, album: s.album, duration: duration) }
        let dawn = songs[22], blue = songs[9], fav = songs[5], wrong = songs[13], actor = songs[18], bridge = songs[17]

        // 随机模式自然连播:新歌名的暂停帧时长 0,4 秒后补真时长、速率 1。
        let blueSteps = [
            Step(names: names(dawn, 240.005996), elapsed: 0.172999, ts: 670.657, now: 671.272),
            Step(names: names(dawn, 240.005996), elapsed: 235, ts: 686.176, now: 686.5),
            Step(names: names(blue, 0), elapsed: 0, ts: 691.571, now: 692.258),
            Step(names: names(blue, 0), elapsed: 0, ts: 691.571, now: 695.0),
            Step(names: names(blue, 297.506011), elapsed: 0, ts: 695.828, now: 696.159),
            Step(names: names(blue, 297.506011), elapsed: 0, ts: 695.828, now: 698.22),
            Step(names: names(blue, 297.506011), elapsed: 0, ts: 695.828, now: 702.8),
        ]
        // 同上,暂停帧那份时长 0 停了 12 秒才补(加载慢 / 正好暂停着)。
        var slowBlue = blueSteps
        slowBlue[3] = Step(names: names(blue, 0), elapsed: 0, ts: 691.571, now: 703.0)
        slowBlue[4] = Step(names: names(blue, 297.506011), elapsed: 0, ts: 703.828, now: 704.0)
        slowBlue[5] = Step(names: names(blue, 297.506011), elapsed: 0, ts: 703.828, now: 706.0)
        slowBlue[6] = Step(names: names(blue, 297.506011), elapsed: 0, ts: 703.828, now: 710.0)
        // 暂停帧时长 0 → 补真时长 → 跳到快结束 → 两步式换到下一首(旧歌名下先来新时长,0.94 秒后新歌名)。
        let favSteps = [
            Step(names: names(fav, 0), elapsed: 0, ts: 727.064, now: 727.382),
            Step(names: names(fav, 212.906005), elapsed: 0, ts: 728.463, now: 728.821),
            Step(names: names(fav, 212.906005), elapsed: 0.755999, ts: 729.249, now: 731.231),
            Step(names: names(fav, 212.906005), elapsed: 207, ts: 735.874, now: 736.0),
            Step(names: names(fav, 238.826004), elapsed: 0, ts: 742.401, now: 742.6),
            Step(names: names(wrong, 238.826004), elapsed: 0.442999, ts: 743.341, now: 744.02),
            Step(names: names(wrong, 238.826004), elapsed: 0.442999, ts: 743.341, now: 750),
        ]
        // 系统「上一首」:新歌名先到、带着上一首的时长,稍后补真时长。
        let backSteps = [
            Step(names: names(actor, 261), elapsed: 0.2, ts: 500, now: 500.5),
            Step(names: names(actor, 261), elapsed: 0.2, ts: 500, now: 560),
            Step(names: names(bridge, 261), elapsed: 0, ts: 561, now: 561.2),
            Step(names: names(bridge, 261), elapsed: 0, ts: 561, now: 561.7),
            Step(names: names(bridge, 251), elapsed: 0.05, ts: 562.1, now: 562.3),
            Step(names: names(bridge, 251), elapsed: 0.05, ts: 562.1, now: 564.5),
            Step(names: names(bridge, 251), elapsed: 0.05, ts: 562.1, now: 570),
        ]
        let queues: [(String, R.Queue?)] = [("有名单", real), ("没名单", nil)]
        let sequences: [(String, [Step])] = [("暂停帧时长 0 再补真时长", blueSteps), ("时长 0 停了 12 秒再补", slowBlue),
                                             ("时长 0 补真时长后两步式换歌", favSteps), ("上一首带着上一首的时长再补真时长", backSteps)]
        for (label, list) in queues {
            queue = list
            for (what, steps) in sequences {
                expectEqual(feed(steps), steps.map(\.names), "iPad 酷狗换歌名(\(label)): \(what),每拍原样、不报空")
            }
        }

        // 旧歌名放稳了(墙钟够久,进度锚点还停在开头),换了时长、进度归零、过了宽限期还是旧歌名,照样按队列认。
        queue = R.Queue(songs: songs)
        let stuck = feed([
            Step(names: names(bridge, 251), elapsed: 0.1, ts: 100, now: 100.4),
            Step(names: names(bridge, 251), elapsed: 0.1, ts: 100, now: 350.8),
            Step(names: names(bridge, 261.093), elapsed: 0.03, ts: 351.1, now: 351.3),
            Step(names: names(bridge, 261.093), elapsed: 0.03, ts: 351.1, now: 353),
        ])
        expectEqual(stuck.map(\.title), ["安和桥", "安和桥", "安和桥", "演员"],
                    "iPad 酷狗换歌名: 旧歌名放稳后只换时长,宽限期过后按队列认出下一首")
        let early = feed([
            Step(names: names(bridge, 251), elapsed: 0.1, ts: 100, now: 100.4),
            Step(names: names(bridge, 261.093), elapsed: 0.03, ts: 104, now: 104.2),
            Step(names: names(bridge, 261.093), elapsed: 0.03, ts: 104, now: 106),
        ])
        expectEqual(early.map(\.title), ["安和桥", "安和桥", "安和桥"], "iPad 酷狗换歌名: 旧时长还没放稳就变了的不算换歌")

        // 认不出时:队列里这个歌名本身就是新时长的,原样交回;不是的照旧报空。
        let fixedUp = [
            Step(names: names(bridge, 241), elapsed: 30, ts: 100, now: 100.4),
            Step(names: names(bridge, 251), elapsed: 0.05, ts: 131, now: 131.2),
            Step(names: names(bridge, 251), elapsed: 0.05, ts: 131, now: 133),
        ]
        queue = R.Queue(songs: songs)
        expectEqual(feed(fixedUp).last, fixedUp.last?.names, "iPad 酷狗换歌名兜底: 挑不出、队列里这个歌名记的就是新时长,原样交回")
        queue = R.Queue(songs: songs.filter { $0.title != "安和桥" } + [R.Song(title: "安和桥", artist: "宋冬野", album: "安和桥北", seconds: 241)])
        expectEqual(feed(fixedUp).last, N(title: nil, artist: nil, album: nil, duration: 251),
                    "iPad 酷狗换歌名兜底: 挑不出、队列里这个歌名不是新时长,照旧报空")
        queue = nil
        expectEqual(feed(fixedUp).last, N(title: nil, artist: nil, album: nil, duration: 251), "iPad 酷狗换歌名兜底: 没名单照旧报空")
        expectEqual([R.lists(R.Queue(songs: songs), title: "安和桥", duration: 251.0),
                     R.lists(R.Queue(songs: songs), title: "安和桥", duration: 261.093),
                     R.lists(R.Queue(songs: songs), title: "不在队列", duration: 251.0)],
                    [true, false, false], "iPad 酷狗换歌名兜底: 只认同名且时长对得上的")
    }

    // ---- 换歌名:在名单里挑 ----
    do {
        let a = R.Song(title: "AYOU (重新出发吗)", artist: "叶子舒", album: "AYOU(重新出发吗)", seconds: 204)
        let b = R.Song(title: "雨过后的风景", artist: "Dizzy Dizzo (蔡诗芸)", album: "", seconds: 204)
        let prev = R.Song(title: "安和桥", artist: "宋冬野", album: "安和桥北", seconds: 251)
        let anchor = at(100)
        func pick(_ q: R.Queue) -> String? { R.pick(q, duration: 204.813995, previousTitle: "安和桥", at: anchor)?.title }
        expectEqual(pick(R.Queue(songs: [prev, a])), a.title, "iPad 酷狗挑歌: 只有一首时长对得上就是它")
        expectEqual(pick(R.Queue(songs: [b, a, prev])), nil, "iPad 酷狗挑歌: 两首对得上、没有别的线索认不出")
        expectEqual(pick(R.Queue(songs: [b, prev, a])), a.title, "iPad 酷狗挑歌: 几首对得上时取排在上一首后面的")
        expectEqual(pick(R.Queue(songs: [a, prev, b], shuffleCurrent: 0, shuffleAt: 99.5 + 1_795_401_800)), a.title,
                    "iPad 酷狗挑歌: 随机抽取记录这次换歌时改写过、指的那首对得上就是它")
        expectEqual(pick(R.Queue(songs: [a, prev, b], shuffleCurrent: 0, shuffleAt: 90 + 1_795_401_800)), b.title,
                    "iPad 酷狗挑歌: 抽取记录是早先写的不算,退回排在上一首后面的")
        expectEqual(pick(R.Queue(songs: [prev, R.Song(title: "安和桥", artist: "宋冬野", album: "x", seconds: 204)])), nil,
                    "iPad 酷狗挑歌: 跟上一首同名的不算")
        expectEqual(R.pick(R.Queue(songs: [a]), duration: 206, previousTitle: "x", at: anchor), nil, "iPad 酷狗挑歌: 差一秒以上不算")
    }

    // ---- 换歌名:单问那一份、名单文件 ----
    do {
        R.resetForTesting()
        defer { R.resetForTesting() }
        func helper(_ title: String, duration: Double, elapsed: Double, ts: Double) -> Data {
            Data(("{\"bundleIdentifier\":\"\(K.bundleID)\",\"title\":\"\(title)\",\"artist\":\"孙燕姿\",\"album\":\"我要的幸福\","
                + "\"duration\":\(duration),\"playbackRate\":1,\"playing\":true,\"anchorElapsedTime\":\(elapsed),"
                + "\"elapsedTime\":\(elapsed),\"timestamp\":\(ts)}").utf8)
        }
        let first = helper("开始懂了", duration: 271.493, elapsed: 267, ts: 1_795_409_217.6)
        expectEqual(R.repairedPayload(first, now: Date(timeIntervalSince1970: 1_795_409_218)), first, "iPad 酷狗单问换歌名: 平常的原样")
        let stuck = helper("开始懂了", duration: 239.095, elapsed: 0.151, ts: 1_795_409_222.8)
        let out = R.repairedPayload(stuck, now: Date(timeIntervalSince1970: 1_795_409_226))
        let object = (try? JSONSerialization.jsonObject(with: out)) as? [String: Any]
        let hasQueue = FileManager.default.fileExists(atPath: R.stateURL.path)
        if !hasQueue {
            expectEqual([object?["title"] == nil, object?["artist"] == nil, object?["album"] == nil], [true, true, true],
                        "iPad 酷狗单问换歌名: 认不出时去掉歌名、歌手、专辑")
            expectEqual(NowPlayingClientsProbe.decodeSnapshot(stuck) == nil, true, "iPad 酷狗单问换歌名: 解出来当没有")
        }
        expectEqual(R.stateURL.lastPathComponent, "lyrimuse-kugou-ipad-queue.json", "iPad 酷狗换歌名: 名单文件跟引擎写的同名")
    }

    // ---- 接线契约 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func sourceText(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let client = sourceText("LyrimuseCore/Local/MediaControlClient.swift")
        expectEqual([sourceHas(client, "let kugou = KugouIPadNowPlaying.normalized(reportedFrame, bundleID: bundleIdentifier)"),
                     sourceHas(client, "playing = kugou.playing"),
                     sourceHas(client, "playing: playing, elapsed: names.elapsed, timestamp: reportedTimestamp, rate: kugou.rate)"),
                     sourceHas(client, "elapsedNow: !kugouRewrote && plexamp.elapsed == names.elapsed"),
                     sourceHas(client, "rate: rate, playing: playing, duration: names.duration)")],
                    [true, true, true, true, true], "iPad 酷狗接线: 轮询解码补上恢复、外推值作废、带上时长认单曲循环")
        expectEqual([sourceHas(client, "pauseObservedAt: Self.pauseInstant(bundleID: raw.bundleIdentifier, observedAt: Self.lastPauseObservedAt(),"),
                     sourceCount(client, "pauseObservedAt: Self.lastPauseObservedAt()") == 0],
                    [true, true], "酷狗暂停接线: 轮询那一拍的暂停时刻经 pauseInstant(按原样上报的 bundle id 认两家酷狗)")
        expectEqual(sourceHas(sourceText("LyrimuseCore/Local/MusicPlaybackController.swift"),
                              "KugouIPadNowPlaying.noteCommandSent(command, arguments: arguments)"),
                    true, "iPad 酷狗接线: 发出的 media-control 指令记下来(认跳转帧是不是自己发的)")
        let probe = sourceText("LyrimuseCore/Local/NowPlayingClientsProbe.swift")
        expectEqual(sourceHas(probe, "KugouIPadTitleRepair.repairedPayload(KugouIPadNowPlaying.normalizedPayload("), true, "iPad 酷狗接线: 单问那一份整理")
        expectEqual([sourceHas(client, "let kugouNames = KugouIPadTitleRepair.repaired("), sourceHas(client, "title = liteNames?.title ?? kugouNames.title"),
                     sourceHas(client, "artist = liteNames?.artist ?? kugouNames.artist"), sourceHas(client, "album = kugouNames.album")],
                    [true, true, true, true], "iPad 酷狗接线: 轮询解码认出没报的新歌名")
        expectEqual([sourceHas(sourceText("lyrimuse/Settings/FullDiskAccessPermission.swift"),
                               "PlayerBundleAliases.isInstalledForContainerReads(player)"),
                     PlayerBundleAliases.containerReadClients.contains(K.bundleID)],
                    [true, true], "iPad 酷狗接线: 完全磁盘访问那一行算它(引擎读它的容器)")
        let watcher = sourceText("LyrimuseCore/Local/MediaControlStreamWatcher.swift")
        expectEqual([sourceHas(watcher, "let identity = BodianPlayerInfo.normalizedFields(KugouIPadNowPlaying.normalizedFields("),
                     sourceHas(watcher, "let timestamp = identity[\"timestamp\"] as? String"),
                     sourceHas(watcher, "if KugouIPadNowPlaying.normalizes(bundleID: next[\"bundleIdentifier\"] as? String) {")],
                    [true, true, true], "iPad 酷狗接线: 事件流判恢复、算锚点身份用整理过的,两个版本都存速率")
        expectEqual([sourceHas(client, "if bundleIdentifier == KugouIPadNowPlaying.bundleID { KugouIPadNowPlaying.notePolledStart(reportedFrame, now: Date()) }"),
                     sourceHas(watcher, "KugouIPadNowPlaying.noteReported(timestamp: MediaControlClient.parseTimestamp(next[\"timestamp\"] as? String))")],
                    [true, true], "iPad 酷狗接线: 事件流每一行都记时刻,轮询解码时补记漏了的开播")
    }
}
