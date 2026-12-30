import Foundation
import LyrimuseCore

private typealias Frame = KugouIPadNowPlaying.Frame
private typealias K = KugouLiteNowPlaying
private typealias L = LocalPlaybackSource

func runKugouLiteTests() {
    let mac = PlaybackPlayer.kugou.bundleIdentifier
    func at(_ s: Double) -> Date { Date(timeIntervalSince1970: 1_797_306_000 + s) }
    func ms(_ d: Date?) -> Int? { d.map { Int(($0.timeIntervalSince1970 * 1000).rounded()) } }
    func rel(_ d: Date?) -> Int? { d.map { Int((($0.timeIntervalSince1970 - 1_797_306_000) * 1000).rounded()) } }
    func frame(_ title: String = "郑智化 - 水手", elapsed: Double?, ts: Double, rate: Double?, playing: Bool?) -> Frame {
        Frame(title: title, elapsed: elapsed, timestamp: at(ts), rate: rate, playing: playing, duration: 292.866)
    }

    // ---- 按酷狗 Mac 版认,找进程、权限行不算它 ----
    do {
        expectEqual(PlayerBundleAliases.canonical(K.bundleID), mac, "酷狗概念版: bundle id 换成 Mac 版的")
        expectEqual(MediaControlClient.reportingPlayerBundleID(K.bundleID, owner: nil), mac, "酷狗概念版: 系统报上来的一进来就当 Mac 版")
        expectEqual(PlayerBundleAliases.all(for: mac).contains(K.bundleID), true, "酷狗概念版: 判装没装、在不在跑把它算上")
        expectEqual(PlayerBundleAliases.all(for: mac, includingOtherClients: false), [mac], "酷狗概念版: 按本体的菜单、界面、数据做事的地方不算它")
        expectEqual(PlayerProcess.otherClient(reporting: K.bundleID), K.bundleID, "酷狗概念版: 认得出是另一个程序报的")
        expectEqual(PlayerBundleAliases.containerReadClients.contains(K.bundleID), true, "酷狗概念版: 完全磁盘访问那一行算它(引擎读它的歌词缓存和播放队列)")
        defer { MediaControlClient.noteReportingClient(mac, forBundleID: mac) }
        MediaControlClient.noteReportingClient(K.bundleID, forBundleID: mac)
        expectEqual(PlayerProcess.pid(bundleID: mac), nil, "酷狗概念版进程: 会话是它报的,不去找 Mac 版的进程(不按它的菜单)")
        expectEqual(L.resumeReadingNeverLeads(bundleID: mac, client: K.bundleID), true, "酷狗概念版位置: 恢复那一拍原样采信")
        expectEqual(KugouIPadNowPlaying.normalizes(bundleID: K.bundleID), true, "酷狗概念版: 三条路都经 KugouIPadNowPlaying 分派")
    }

    // ---- 拆歌名 ----
    do {
        let a = K.split(title: "郑智化 - 水手", artist: nil, bundleID: K.bundleID)
        expectEqual([a?.artist, a?.title], ["郑智化", "水手"], "酷狗概念版歌名: 「歌手 - 歌名」拆开")
        let b = K.split(title: "颜人中 - 你想要的 - Live", artist: "", bundleID: K.bundleID)
        expectEqual([b?.artist, b?.title], ["颜人中", "你想要的 - Live"], "酷狗概念版歌名: 按第一个分隔拆,歌名里的不动")
        expectEqual([K.split(title: "郑智化 - 水手", artist: "郑智化", bundleID: K.bundleID) == nil,
                     K.split(title: "郑智化 - 水手", artist: nil, bundleID: mac) == nil,
                     K.split(title: "水手", artist: nil, bundleID: K.bundleID) == nil,
                     K.split(title: " - 水手", artist: nil, bundleID: K.bundleID) == nil],
                    [true, true, true, true], "酷狗概念版歌名: 报了歌手、别的播放器、没有分隔、一边为空都不拆")
        let n = K.names(title: "薛之谦 - 认真的雪", artist: nil, bundleID: K.bundleID)
        expectEqual([n.artist, n.title], ["薛之谦", "认真的雪"], "酷狗概念版封面载荷: 歌名拆开")
        let m = K.names(title: "薛之谦 - 认真的雪", artist: nil, bundleID: mac)
        expectEqual([m.artist, m.title], [nil, "薛之谦 - 认真的雪"], "酷狗概念版封面载荷: 别的播放器原样交回")
    }

    // ---- 换歌晚锚点 ----
    do {
        // 自然连播:新歌名那一帧没进度;速率 1 的锚点晚约 0.56 秒(真起点 648.273)。
        var s = K.State()
        let title = frame("草原兄弟 - 秋风知我意", elapsed: nil, ts: 648.222271, rate: nil, playing: false)
        expectEqual(K.normalized(title, state: &s), title, "酷狗概念版换歌: 新歌名那一帧原样")
        let anchor = frame("草原兄弟 - 秋风知我意", elapsed: 0.03, ts: 648.867651, rate: 1, playing: true)
        let fixed = K.normalized(anchor, state: &s)
        expectEqual(rel(fixed.timestamp), 648_308, "酷狗概念版换歌: 速率 1 那份往前挪 0.56 秒(真起点 648.273)")
        expectEqual(rel(K.normalized(anchor, state: &s).timestamp), 648_308, "酷狗概念版换歌: 同一帧再过一次结果不变")
        expectEqual(rel(K.normalized(frame(elapsed: 252.84, ts: 599.0, rate: 1, playing: true), state: &s).timestamp), 599_000,
                    "酷狗概念版换歌: 更早的上一首那一帧不改记住的那份")
        expectEqual(rel(K.normalized(anchor, state: &s).timestamp), 648_308, "酷狗概念版换歌: 整理过上一首之后这一帧照旧")
        let late = frame("草原兄弟 - 秋风知我意", elapsed: 0.03, ts: 650.0, rate: 1, playing: true)
        expectEqual(K.lateStart(late, first: .init(title: "草原兄弟 - 秋风知我意", at: at(648.222271), playingStart: false)), late,
                    "酷狗概念版换歌: 新歌名之后超过 1.5 秒的不挪")
        // 开头那份进度在 0.1 到 0.4 之间:打下时按已经放了 0.5 秒算,跟它报的进度无关。
        func partial(_ elapsed: Double, gap: Double, then: (elapsed: Double, gap: Double)? = nil) -> [Int?] {
            var s = K.State()
            _ = K.normalized(frame("甲 - 乙", elapsed: nil, ts: 100, rate: nil, playing: false), state: &s)
            let f = frame("甲 - 乙", elapsed: elapsed, ts: 100 + gap, rate: 1, playing: true)
            _ = K.normalized(f, state: &s)
            let next = then.map { rel(K.normalized(frame("甲 - 乙", elapsed: $0.elapsed, ts: 100 + $0.gap, rate: 1, playing: true), state: &s).timestamp) }
            return [rel(K.normalized(f, state: &s).timestamp)] + (next.map { [$0] } ?? [])
        }
        expectEqual([partial(0.115, gap: 0.7), partial(0.365, gap: 0.7), partial(0.42, gap: 0.7), partial(0.2, gap: 1.6), partial(0.12, gap: 0.54), partial(0.168, gap: 0.512), partial(0.2, gap: -1)],
                    [[100_315], [100_565], [100_700], [101_600], [100_160], [100_512], [99_000]],
                    "酷狗概念版换歌: 开头那份进度 0.1~0.4 的按放了 0.5 秒算,更大的、1.5 秒以后的、离新歌名不到 0.53 秒的、比新歌名还早的不挪")
        expectEqual(partial(0.2, gap: 0.7, then: (0.3, 1.3)), [100_400, 101_300], "酷狗概念版换歌: 只挪开头那一份,之后的原样")
        let far = frame("草原兄弟 - 秋风知我意", elapsed: 0.03, ts: 648.4, rate: 1, playing: true)
        expectEqual(rel(K.lateStart(far, first: .init(title: "草原兄弟 - 秋风知我意", at: at(648.222271), playingStart: false)).timestamp),
                    648_222, "酷狗概念版换歌: 挪完不早于新歌名那一帧")
        let over = frame("草原兄弟 - 秋风知我意", elapsed: 0.202, ts: 648.8, rate: 1, playing: true)
        expectEqual(K.lateStart(over, first: .init(title: "草原兄弟 - 秋风知我意", at: at(648.222271), playingStart: false)), over,
                    "酷狗概念版换歌: 不是开头那份的,进度超过 0.1 不挪")
        expectEqual(rel(K.lateStart(frame(elapsed: 0.05, ts: 276.4, rate: 1, playing: true),
                                    first: .init(title: "郑智化 - 水手", at: at(275.144861), playingStart: true)).timestamp),
                    275_195, "酷狗概念版点歌: 不是跟来的那份、进度近 0 的,按开播帧加进度起算")
        // 事件流漏了换歌那几行,轮询第一次读到的就是晚的那份。
        func polled(_ elapsed: Double = 0.044, reported: Double?, _ ages: [Double]) -> [Int?] {
            var s = K.State()
            _ = K.normalized(frame(elapsed: 50, ts: 700, rate: 1, playing: true), state: &s, now: at(701))
            s.reported = reported.map(at)
            let f = frame("G.E.M.邓紫棋 - 喜欢", elapsed: elapsed, ts: 800, rate: 1, playing: true)
            return ages.map { rel(K.normalized(f, state: &s, now: at(800 + $0)).timestamp) }
        }
        expectEqual(polled(reported: 700, [1.0, 3.0]), [799_544, 799_544], "酷狗概念版换歌漏事件: 晚的那份打下时按已经放了 0.5 秒算,再读不重复挪")
        expectEqual(polled(reported: 700, [0.5, 2.5]), [800_000, 799_544], "酷狗概念版换歌漏事件: 刚打下的先不挪,下一次读到还没报过再挪")
        expectEqual([polled(reported: 800, [1.0, 3.0]), polled(reported: 801, [1.0, 3.0]), polled(reported: nil, [1.0, 3.0])],
                    [[800_000, 800_000], [800_000, 800_000], [800_000, 800_000]], "酷狗概念版换歌: 事件流报过这一份、一行都没来过的不当漏了")
        expectEqual([polled(0, reported: 700, [1.0]), polled(0.311, reported: 700, [1.0]), polled(0.36, reported: 700, [1.0]), polled(0.311, reported: 800, [1.0])],
                    [[799_500], [799_811], [800_000], [800_000]], "酷狗概念版换歌漏事件: 进度到 0.35 为止都补,没漏的进度超过 0.1 照旧不挪")
        // 先读到新歌名那一帧(不带进度),锚点隔很久才来。
        func polledLate(_ gap: Double, at elapsed: Double = 0.02, played: Double? = nil, _ ages: [Double]) -> [Int?] {
            var s = K.State()
            _ = K.normalized(frame(elapsed: 50, ts: 700, rate: 1, playing: true), state: &s, now: at(701))
            s.reported = at(700)
            _ = K.normalized(frame("甲 - 乙", elapsed: nil, ts: 798, rate: 1, playing: true), state: &s, now: at(798.1))
            if let played { _ = K.normalized(frame("甲 - 乙", elapsed: played, ts: 798.5, rate: 1, playing: true), state: &s, now: at(798.6)) }
            let f = frame("甲 - 乙", elapsed: elapsed, ts: 798 + gap, rate: 1, playing: true)
            return ages.map { rel(K.normalized(f, state: &s, now: at(798 + gap + $0)).timestamp) }
        }
        expectEqual([polledLate(0.6, at: 0.149, [0.4, 2.4]), polledLate(0.6, [0.4, 2.4])], [[798_249, 798_249], [798_040, 798_040]],
                    "酷狗概念版换歌漏事件: 先见过新歌名那一帧的,进度超过 0.1 的也按进度补,不到的照旧挪 0.56 秒")
        expectEqual([polledLate(1.8, [0.4, 2.4]), polledLate(1.8, played: 5, [0.4, 2.4])], [[799_800, 799_320], [799_800, 799_800]],
                    "酷狗概念版换歌漏事件: 新歌名那一帧 1.5 秒之后才来的锚点同样补,这一首已经在放过的不当开播")
        func polledThen(_ first: Double?, age: Double, _ next: (elapsed: Double, ts: Double)) -> Int? {
            var s = K.State()
            _ = K.normalized(frame(elapsed: 50, ts: 700, rate: 1, playing: true), state: &s, now: at(701))
            s.reported = at(700)
            _ = K.normalized(frame("甲 - 乙", elapsed: first, ts: 800, rate: 1, playing: true), state: &s, now: at(800 + age))
            return rel(K.normalized(frame("甲 - 乙", elapsed: next.elapsed, ts: next.ts, rate: 1, playing: true), state: &s, now: at(next.ts + 1.1)).timestamp)
        }
        expectEqual(polledThen(0, age: 0.5, (0.05, 801.2)), 800_050, "酷狗概念版换歌漏事件: 开播那份之后又来的,照旧按开播那份起算")
        expectEqual(polledThen(nil, age: 1.0, (0.02, 800.4)), 800_000, "酷狗概念版换歌漏事件: 先读到的那一帧不带进度,不当漏了的开播锚点")
        K.resetForTesting()
        let shared = Date()
        _ = K.normalized(Frame(title: "甲 - 乙", elapsed: 50, timestamp: shared.addingTimeInterval(-60), rate: 1, playing: true))
        K.noteReported(timestamp: shared.addingTimeInterval(-60))
        let raw = shared.addingTimeInterval(-1.2)
        let movedAt = K.normalized(Frame(title: "丙 - 丁", elapsed: 0.05, timestamp: raw, rate: 1, playing: true)).timestamp
        expectEqual([K.isMissedStartFrame(movedAt), K.isMissedStartFrame(raw), K.isMissedStartFrame(nil)], [true, false, false],
                    "酷狗概念版换歌漏事件: 挪过的时刻认得出,原样的不算")
        K.resetForTesting()
        var mid = K.State()
        _ = K.normalized(frame(elapsed: 50, ts: 700, rate: 1, playing: true), state: &mid)
        expectEqual(rel(K.normalized(frame(elapsed: 0.05, ts: 700.9, rate: 1, playing: true), state: &mid).timestamp), 700_340,
                    "酷狗概念版换歌: 第一帧在放但进度不近 0 的不当点歌,之后进度近 0 的那份按晚锚点挪")

        // 点歌:新歌名那一帧就是在放、进度 0,起点就是它。
        var p = K.State()
        let start = frame(elapsed: 0, ts: 275.144861, rate: 1, playing: true)
        expectEqual(K.normalized(start, state: &p), start, "酷狗概念版点歌: 在放、进度 0 的那一帧原样")
        expectEqual(rel(K.normalized(frame(elapsed: 0.026315, ts: 275.771585, rate: 1, playing: true), state: &p).timestamp), 275_171,
                    "酷狗概念版点歌: 晚到的那份按开播帧起算")

        // 只靠轮询、第一次见到的就是速率 1 那份:不挪。
        var q = K.State()
        let only = frame("颜人中 - 你想要的", elapsed: 0, ts: 839.941032, rate: 1, playing: true)
        expectEqual(K.normalized(only, state: &q), only, "酷狗概念版换歌: 没见过新歌名那一帧时不挪")
        var r = K.State()
        expectEqual(K.normalized(only, state: &r, now: at(840.4)), only, "酷狗概念版换歌: 读到时还在晚锚点该到的时间里,不挪")

        // 点下一首:起播比新歌名晚约 0.5 秒,第一份锚点就是起点,晚的那份 0.67 秒后跟来(暂停帧对出起点约 681.30)。
        var w = K.State()
        _ = K.normalized(frame("梁静茹 - 情歌", elapsed: nil, ts: 680.816649, rate: nil, playing: false), state: &w)
        let startAnchor = frame("梁静茹 - 情歌", elapsed: 0.032, ts: 681.326379, rate: 1, playing: true)
        expectEqual(rel(K.normalized(startAnchor, state: &w).timestamp), 680_817, "酷狗概念版换歌: 第一份锚点先按晚的挪(不早于新歌名)")
        var rawStart = startAnchor
        rawStart.timestamp = startAnchor.timestamp?.addingTimeInterval(0.000001)
        var beforeFollow = w
        expectEqual(K.normalized(rawStart, state: &beforeFollow).timestamp, frame("梁静茹 - 情歌", elapsed: nil, ts: 680.816649, rate: nil, playing: false).timestamp,
                    "酷狗概念版换歌: 单问那份第一份锚点(时刻差 1 微秒)不当跟来的,照样挪到新歌名那一刻")
        let follow = frame("梁静茹 - 情歌", elapsed: 0.070596, ts: 682.000785, rate: 1, playing: true)
        expectEqual(rel(K.normalized(follow, state: &w).timestamp), 681_365, "酷狗概念版换歌: 跟来的那份按第一份起算")
        expectEqual(rel(K.normalized(follow, state: &w).timestamp), 681_365, "酷狗概念版换歌: 跟来的那份再过一次结果不变")
        expectEqual(K.normalized(startAnchor, state: &w), startAnchor, "酷狗概念版换歌: 见过跟来的那份,第一份原样")
        var afterFollow = w
        expectEqual(K.normalized(rawStart, state: &afterFollow), rawStart, "酷狗概念版换歌: 见过跟来的那份,单问那份第一份(时刻差 1 微秒)同样原样")
        let later = frame("梁静茹 - 情歌", elapsed: 0.08, ts: 683.2, rate: 1, playing: true)
        expectEqual(K.normalized(later, state: &w), later, "酷狗概念版换歌: 超过 1 秒才来的不算跟来的,过了窗口原样")

        // 第一份之后 1 秒内又来一份:按两份推出的起点差多少分(暂停帧对出的真起点:0、0、0.201 秒,都从新歌名那一帧算)。
        func pair(_ anchorAt: Double, _ second: (at: Double, elapsed: Double)) -> [Int?] {
            var s = K.State()
            _ = K.normalized(frame("甲 - 乙", elapsed: nil, ts: 0, rate: nil, playing: false), state: &s)
            let a = frame("甲 - 乙", elapsed: 0, ts: anchorAt, rate: 1, playing: true)
            let b = frame("甲 - 乙", elapsed: second.elapsed, ts: anchorAt + second.at, rate: 1, playing: true)
            _ = K.normalized(a, state: &s)
            let start = { (f: Frame) in rel(K.normalized(f, state: &s).timestamp?.addingTimeInterval(-(f.elapsed ?? 0))) }
            return [start(b), start(a), start(b)]
        }
        expectEqual(pair(0.615, (0.819, 0.172)), [615, 615, 615], "酷狗概念版换歌: 第二份起点晚 0.65 秒,进度 0.172 也按第一份起算(《星月原野》)")
        expectEqual(pair(0.741, (0.566, 0)), [741, 741, 741], "酷狗概念版换歌: 第二份进度同为 0、晚 0.57 秒到,按第一份起算(《醉赤壁》)")
        expectEqual(pair(0.734, (0.541, 0.528)), [174, 174, 174], "酷狗概念版换歌: 第二份跟第一份是同一条时间线,按第一份挪过的起点算(《我爱钱 钱爱我》,真起点 201)")
        expectEqual(pair(0.663, (0.575, 0.385)), [103, 103, 103], "酷狗概念版换歌: 第二份少报 0.73 秒、起点晚 0.19 秒,也按第一份挪过的起点算(真起点 126)")
        expectEqual(pair(0.632, (0.9, 0.55)), [982, 72, 982], "酷狗概念版换歌: 起点差 0.35 秒的两种都不算,第二份原样")
        expectEqual(pair(0.6, (1.1, 0.5)), [1200, 40, 1200], "酷狗概念版换歌: 1 秒之后才来的不算跟来的")
        var z = K.State()
        _ = K.normalized(frame("甲 - 乙", elapsed: 0, ts: 0, rate: 1, playing: true), state: &z)
        let onTime = frame("甲 - 乙", elapsed: 0.5, ts: 0.51, rate: 1, playing: true)
        expectEqual(rel(K.normalized(onTime, state: &z).timestamp), 500, "酷狗概念版点歌: 开播帧本身就准的,同一条时间线的第二份按它起算")

        // Lyrimuse 中途启动,读到的是换歌最后那份(不挪时按暂停帧对出慢 0.58 秒)。
        var u = K.State()
        let settled = frame("萧亚轩 - 遗失的心跳", elapsed: 0.020999, ts: 400.592327, rate: 1, playing: true)
        expectEqual(rel(K.normalized(settled, state: &u, now: at(409.0)).timestamp), 400_032,
                    "酷狗概念版换歌: 中途启动读到的晚锚点往前挪 0.56 秒")
        expectEqual(rel(K.normalized(settled, state: &u, now: at(420.0)).timestamp), 400_032,
                    "酷狗概念版换歌: 中途启动读到的那份再过一次结果不变")
        var v = K.State()
        let accurate = frame("张碧晨 - 年轮", elapsed: 0.365146, ts: 125.816416, rate: 1, playing: true)
        expectEqual(K.normalized(accurate, state: &v, now: at(140.0)), accurate,
                    "酷狗概念版换歌: 中途启动读到进度超过 0.1 秒的锚点不挪(晚多少不定)")
    }

    // ---- 晚到的开播锚点不补两次 ----
    do {
        // 《遗失的心跳》:这一份已经挪过 0.56 秒,在放信号又比它早 0.495 秒。
        let lead = { (client: String?) in
            L.lateStartAnchorLead(bundleID: mac, client: client, anchorElapsed: 0.021, rawReported: 0.026, playingSince: 0.5)
        }
        expectEqual(lead(K.bundleID), 0, "酷狗概念版开播: 锚点在 lateStart 挪过,不再按在放信号补一次")
        for other in [mac, KugouIPadNowPlaying.bundleID, nil] {
            expectEqual(abs(lead(other) - 0.495) < 0.0001, true, "酷狗开播: Mac 版、iPad 版、没记过来源的照补(\(other ?? "nil"))")
        }
    }

    // ---- 放着歌跳转 ----
    do {
        var s = K.State()
        _ = K.normalized(frame("薛之谦 - 认真的雪", elapsed: nil, ts: 871.821503, rate: nil, playing: false), state: &s)
        _ = K.normalized(frame("薛之谦 - 认真的雪", elapsed: 0, ts: 872.630233, rate: 1, playing: true), state: &s)
        let seek = frame("薛之谦 - 认真的雪", elapsed: 100, ts: 877.833397, rate: 1, playing: true)
        expectEqual(rel(K.normalized(seek, state: &s).timestamp), 877_933, "酷狗概念版跳转: 跳转帧往后挪 0.1 秒(真起点 877.949)")
        expectEqual(rel(K.normalized(seek, state: &s).timestamp), 877_933, "酷狗概念版跳转: 同一帧再过一次照样挪")
        let steady = frame("薛之谦 - 认真的雪", elapsed: 102, ts: 879.9, rate: 1, playing: true)
        expectEqual(K.normalized(steady, state: &s), steady, "酷狗概念版跳转: 跟着走的锚点刷新不挪")
    }

    // ---- 静默恢复 ----
    do {
        let pause = frame("薛之谦 - 认真的雪", elapsed: 54.583, ts: 910.593139, rate: 0, playing: false)
        var s = K.State()
        expectEqual(K.normalized(pause, state: &s), pause, "酷狗概念版恢复: 暂停帧原样")
        expectEqual(K.noteOutput(running: true, at: at(911), state: &s), .unchanged, "酷狗概念版恢复: 暂停后输出没关过,开着不算恢复")
        expectEqual(K.noteOutput(running: false, at: at(918.1), state: &s), .unchanged, "酷狗概念版恢复: 输出关了先记下")
        expectEqual(K.noteOutput(running: true, at: at(1013.06), state: &s), .resumed, "酷狗概念版恢复: 关过再开就是恢复")
        let resumed = K.normalized(pause, state: &s)
        expectEqual([resumed.rate, resumed.playing == true ? 1 : 0], [1, 1], "酷狗概念版恢复: 那份暂停帧换成在放")
        expectEqual(rel(resumed.timestamp), 1_013_090, "酷狗概念版恢复: 从输出打开加 0.03 秒起算")
        expectEqual(K.noteOutput(running: true, at: at(1014), state: &s), .unchanged, "酷狗概念版恢复: 认出过的不再认")
        var older = s
        let earlier = frame("薛之谦 - 认真的雪", elapsed: 40, ts: 900, rate: 0, playing: false)
        expectEqual(K.normalized(earlier, state: &older), earlier, "酷狗概念版恢复: 比那份暂停帧更早的另一份暂停帧原样")
        var noRate = K.State()
        _ = K.normalized(frame(elapsed: 30, ts: 1500, rate: nil, playing: true), state: &noRate)
        expectEqual(K.outputWatchFrom(noRate, now: at(1501)), nil, "酷狗概念版恢复: 在放、没报速率的一帧不当暂停帧(不读输出)")
        expectEqual([rel(K.outputWatchFrom(s, now: at(1014))), rel(K.outputWatchFrom(s, now: at(1026.3))),
                     rel(K.outputWatchFrom(s, now: at(1026.4)))], [910_593, 910_593, nil],
                    "酷狗概念版恢复: 按输出认出之后接着读输出 13.25 秒(撤回期限 12 秒加关满 1 秒)")
        var w = s
        expectEqual([K.noteOutput(running: false, at: at(1020.2), state: &w), K.noteOutput(running: true, at: at(1020.6), state: &w),
                     K.noteOutput(running: false, at: at(1021), state: &w), K.noteOutput(running: false, at: at(1021.9), state: &w)],
                    [.unchanged, .unchanged, .unchanged, .unchanged], "酷狗概念版撤回: 输出短暂一关、关着不满 1 秒都不撤回")
        expectEqual(K.noteOutput(running: false, at: at(1022.05), state: &w), .withdrawn,
                    "酷狗概念版撤回: 认出恢复之后 12 秒内输出连着关满 1 秒,那段不是歌在放")
        let withdrawn = K.normalized(pause, state: &w)
        expectEqual([withdrawn.elapsed, withdrawn.rate, withdrawn.playing == true ? 1 : 0], [54.583, 0, 0],
                    "酷狗概念版撤回: 撤回后仍是那份暂停帧的进度、没在放")
        expectEqual(rel(withdrawn.timestamp), 1_022_050,
                    "酷狗概念版撤回: 暂停帧时刻换成撤回那一刻(原样的话 App 按撤回前的外推位置停)")
        expectEqual(rel(K.normalized(pause, state: &w).timestamp), 1_022_050, "酷狗概念版撤回: 同一帧再过一次照样换")
        let stopsAt = { (ts: Date?) in
            MediaControlClient.pausedPositionSeconds(elapsedTime: 54.583, anchorTimestamp: ts, lastPlaying: (63.4, at(1021.9)),
                                                     pauseObservedAt: at(1022.07), now: at(1022.5))
                .map { Int(($0 * 1000).rounded()) }
        }
        expectEqual([stopsAt(withdrawn.timestamp), stopsAt(pause.timestamp)], [54_583, 63_570],
                    "酷狗概念版撤回: App 按换过时刻的暂停帧停在原暂停位置(原样那份会按撤回前的外推停)")
        expectEqual(K.noteOutput(running: true, at: at(1030), state: &w), .resumed, "酷狗概念版撤回: 撤回之后输出再开照样认恢复")
        var late = s
        expectEqual([K.noteOutput(running: false, at: at(1025.1), state: &late), K.noteOutput(running: false, at: at(1026.2), state: &late)],
                    [.unchanged, .unchanged], "酷狗概念版撤回: 认出恢复超过 12 秒才关的不撤回(真在放)")
        var cmd = K.State()
        _ = K.normalized(pause, state: &cmd)
        _ = K.noteCommand("play", arguments: [], at: at(920), current: true, state: &cmd)
        expectEqual([rel(K.outputWatchFrom(cmd, now: at(921))), rel(K.outputWatchFrom(cmd, now: at(933.5)))], [910_593, nil],
                    "酷狗概念版撤回: 按指令认出的恢复同样接着读输出到撤回期限")
        var heard = cmd
        expectEqual([K.noteOutput(running: false, at: at(920.1), state: &heard), K.noteOutput(running: true, at: at(920.3), state: &heard),
                     K.noteOutput(running: true, at: at(925), state: &heard)],
                    [.unchanged, .unchanged, .unchanged], "酷狗概念版撤回: 按指令恢复、输出随即开着的不撤回")
        var mv = cmd
        expectEqual(K.noteVideo(at: at(920.6), state: &mv), .withdrawn, "酷狗概念版撤回: 按指令恢复之后见到视频断言(MV 页里放起来的是 MV)当场撤回")
        let mvFrame = K.normalized(pause, state: &mv)
        expectEqual([mvFrame.rate, mvFrame.playing == true ? 1 : 0], [0, 0], "酷狗概念版撤回: 视频撤回之后仍停在那份暂停帧")
        expectEqual(rel(mvFrame.timestamp), 920_600, "酷狗概念版撤回: 视频撤回之后暂停帧时刻换成撤回那一刻")
        var lateVideo = cmd
        expectEqual(K.noteVideo(at: at(932.2), state: &lateVideo), .unchanged, "酷狗概念版撤回: 按指令恢复超过 12 秒才见到视频的不撤回")
        expectEqual(K.noteVideo(at: at(1014), state: &w), .unchanged, "酷狗概念版撤回: 按输出认的见到视频交给输出那道闸,不在这里撤回")
        var silent = cmd
        expectEqual([K.noteOutput(running: false, at: at(921), state: &silent), K.noteOutput(running: false, at: at(922.0), state: &silent),
                     K.noteOutput(running: false, at: at(922.2), state: &silent), K.noteOutput(running: false, at: at(923.1), state: &silent)],
                    [.unchanged, .unchanged, .unchanged, .unchanged], "酷狗概念版撤回: 按指令恢复之后 2 秒内关着不算,之后关着不满 1 秒也不撤回")
        expectEqual(K.noteOutput(running: false, at: at(923.25), state: &silent), .withdrawn,
                    "酷狗概念版撤回: 按指令恢复 2 秒之后输出连着关满 1 秒,撤回")
        var reopened = cmd
        expectEqual([K.noteOutput(running: true, at: at(920.4), state: &reopened), K.noteOutput(running: false, at: at(926), state: &reopened),
                     K.noteOutput(running: false, at: at(927.05), state: &reopened)],
                    [.unchanged, .unchanged, .withdrawn], "酷狗概念版撤回: 按指令恢复、输出开过又很快关掉,撤回")
        expectEqual([K.outputPollInterval(pausedFor: 8), K.outputPollInterval(pausedFor: 599.9), K.outputPollInterval(pausedFor: 600)],
                    [0.1, 0.1, 0.25], "酷狗概念版恢复: 暂停 10 分钟以内每 0.1 秒读一次输出,之后每 0.25 秒")
        func gated(_ r: (running: Bool, at: Date)?) -> String { r.map { "\($0.running) \(rel($0.at) ?? -1)" } ?? "nil" }
        var g = K.OutputGate()
        expectEqual([gated(K.gateOutput(running: true, video: false, at: at(2000), gate: &g)),
                     gated(K.gateOutput(running: true, video: false, at: at(2000.9), gate: &g)),
                     gated(K.gateOutput(running: true, video: false, at: at(2001), gate: &g))],
                    ["nil", "nil", "true 2000000"], "酷狗概念版视频: 输出开满 1 秒没见视频断言才报开着,时刻按第一次读到的")
        g = K.OutputGate()
        expectEqual([gated(K.gateOutput(running: true, video: false, at: at(3000), gate: &g)),
                     gated(K.gateOutput(running: true, video: true, at: at(3000.25), gate: &g)),
                     gated(K.gateOutput(running: true, video: false, at: at(3001.5), gate: &g)),
                     gated(K.gateOutput(running: false, video: false, at: at(3008), gate: &g)),
                     gated(K.gateOutput(running: true, video: false, at: at(3010), gate: &g)),
                     gated(K.gateOutput(running: true, video: false, at: at(3011), gate: &g))],
                    ["nil", "false 3000250", "false 3001500", "false 3008000", "nil", "true 3010000"],
                    "酷狗概念版视频: 开着期间见过视频断言一直报关着(断言撤了也是),输出关过再开重新算")
        // 单问会话(焦点被别家占着时)记下的暂停帧是完整双精度,焦点交回后轮询、事件流报同一份是按微秒取整的。
        var cross = K.State()
        let probed = frame("Coco糖 - 我爱钱 钱爱我", elapsed: 23.950000762939453, ts: 953.13542108, rate: 0, playing: false)
        _ = K.normalized(probed, state: &cross)
        _ = K.noteOutput(running: false, at: at(961), state: &cross)
        expectEqual(K.noteOutput(running: true, at: at(968.4), state: &cross), .resumed, "酷狗概念版焦点交回: 单问那份暂停帧之后照样认出恢复")
        let micros = frame("Coco糖 - 我爱钱 钱爱我", elapsed: 23.950001, ts: 953.135421, rate: 0, playing: false)
        let back = K.normalized(micros, state: &cross)
        expectEqual([back.rate, back.playing == true ? 1 : 0], [1, 1],
                    "酷狗概念版焦点交回: 同一份暂停帧按微秒取整报上来仍当在放(不当新的暂停帧、恢复不丢)")
        expectEqual(rel(back.timestamp), 968_430, "酷狗概念版焦点交回: 仍从认出恢复那一刻起算")
        var crossSeek = K.State()
        _ = K.normalized(frame(elapsed: 50, ts: 1100, rate: 1, playing: true), state: &crossSeek)
        let seekProbed = frame(elapsed: 120.00000041, ts: 1110.42118341, rate: 1, playing: true)
        expectEqual(rel(K.normalized(seekProbed, state: &crossSeek).timestamp), 1_110_521, "酷狗概念版焦点交回: 单问那份跳转帧往后挪")
        expectEqual(rel(K.normalized(frame(elapsed: 120, ts: 1110.421183, rate: 1, playing: true), state: &crossSeek).timestamp),
                    1_110_521, "酷狗概念版焦点交回: 同一份跳转帧按微秒取整报上来照样挪")

        let next = frame("薛之谦 - 认真的雪", elapsed: 60.17, ts: 1018.692946, rate: 0, playing: false)
        expectEqual(K.normalized(next, state: &s), next, "酷狗概念版恢复: 新的暂停帧原样,恢复作废")
        expectEqual(K.normalized(pause, state: &s), pause, "酷狗概念版恢复: 旧暂停帧也不再补")

        var c = K.State()
        _ = K.normalized(pause, state: &c)
        expectEqual(K.noteCommand("toggle-play-pause", arguments: [], at: at(950), current: false, state: &c), false,
                    "酷狗概念版恢复: 系统当前会话不是它时,发出的指令不算")
        expectEqual(K.noteCommand("next-track", arguments: [], at: at(950), current: true, state: &c), false,
                    "酷狗概念版恢复: 切歌不算恢复")
        expectEqual(K.noteCommand("toggle-play-pause", arguments: [], at: at(950), current: true, state: &c), true,
                    "酷狗概念版恢复: 暂停着发出切换就是恢复")
        expectEqual(rel(K.normalized(pause, state: &c).timestamp), 950_130, "酷狗概念版恢复: 从发出时刻加 0.13 秒起算")
        expectEqual(K.noteCommand("toggle-play-pause", arguments: [], at: at(960), current: true, state: &c), false,
                    "酷狗概念版恢复: 认出恢复之后再发切换是暂停,不改恢复时刻(等它的暂停帧)")
        _ = K.noteCommand("seek", arguments: [MusicPlaybackController.seekArgument(forSeconds: 30)], at: at(970), current: true, state: &c)
        let seekFrame = frame("薛之谦 - 认真的雪", elapsed: 30, ts: 970.2, rate: 0, playing: false)
        let seeked = K.normalized(seekFrame, state: &c)
        expectEqual([seeked.rate, seeked.playing == true ? 1 : 0], [1, 1], "酷狗概念版恢复: 恢复之后自己发的跳转那一帧仍当在放")
        expectEqual(rel(seeked.timestamp), 970_280, "酷狗概念版恢复: 跳转帧加 0.08 秒起算")
        let real = frame("薛之谦 - 认真的雪", elapsed: 35, ts: 975.3, rate: 1, playing: true)
        expectEqual(K.normalized(real, state: &c), real, "酷狗概念版恢复: 它自己报了在放就用它的")
        expectEqual(K.normalized(seekFrame, state: &c), seekFrame, "酷狗概念版恢复: 报过在放之后旧帧不再补")

        // 没认出恢复时自己发的跳转:暂停中跳转只是换位置。
        var d = K.State()
        _ = K.normalized(pause, state: &d)
        _ = K.noteCommand("seek", arguments: ["60.000"], at: at(980), current: true, state: &d)
        let paused = frame("薛之谦 - 认真的雪", elapsed: 60, ts: 980.2, rate: 0, playing: false)
        expectEqual(K.normalized(paused, state: &d), paused, "酷狗概念版跳转: 暂停着跳转仍是暂停")
    }

    // ---- 事件流、单问那两份整理 ----
    do {
        K.resetForTesting()
        defer { K.resetForTesting() }
        let fields: [String: Any] = ["bundleIdentifier": K.bundleID, "title": "郑智化 - 水手", "playing": true,
                                     "playbackRate": 1, "elapsedTime": 0, "timestamp": "2026-12-15T03:51:15.144861Z"]
        let out = KugouIPadNowPlaying.normalizedFields(fields)
        expectEqual([out["title"] as? String, out["artist"] as? String], ["水手", "郑智化"], "酷狗概念版事件流: 合并状态里的歌名拆开")
        let payload = Data(#"{"bundleIdentifier":"com.kugou.kgyouth","title":"郑智化 - 水手","duration":292.866}"#.utf8)
        let object = (try? JSONSerialization.jsonObject(with: KugouIPadNowPlaying.normalizedPayload(payload))) as? [String: Any]
        expectEqual([object?["title"] as? String, object?["artist"] as? String], ["水手", "郑智化"], "酷狗概念版单问: 没有锚点的那份也拆歌名")
        let snap = NowPlayingClientsProbe.decodeSnapshot(payload)
        expectEqual([snap?.snapshot.title, snap?.snapshot.artist], ["水手", "郑智化"], "酷狗概念版单问: 解出来的快照是拆开的")
    }

    // ---- 事件流判暂停 ----
    do {
        K.resetForTesting()
        defer { K.resetForTesting() }
        K.noteNowPlayingClient(K.bundleID)
        defer { K.noteNowPlayingClient(nil) }
        func line(_ payload: String, diff: Bool = true) -> Data {
            Data("{\"type\":\"data\",\"diff\":\(diff),\"payload\":{\(payload)}}".utf8)
        }
        // 时刻放在以后:测试里起来的输出轮询读到的都早于暂停帧,不改状态。
        let pausedLine = "\"playbackRate\":0,\"elapsedTimeMicros\":54583000,\"timestampEpochMicros\":1900000000000000"
        let first = MediaControlStreamWatcher.digest(
            line: line("\"bundleIdentifier\":\"\(K.bundleID)\",\"title\":\"薛之谦 - 认真的雪\",\"durationMicros\":292866000,"
                       + "\"playing\":false," + pausedLine, diff: false),
            merged: [:], arrivedAt: Date())
        expectEqual(first.pausedAtArrival, true, "酷狗概念版事件流: 速率 0 的暂停帧报暂停")
        K.noteCommandSent("play", arguments: [])
        let again = MediaControlStreamWatcher.digest(line: line(pausedLine), merged: first.merged, arrivedAt: Date())
        expectEqual(again.pausedAtArrival, false, "酷狗概念版事件流: 认出恢复之后同一份速率 0 的帧整理过是在放,不报暂停")

        // 焦点被别家占着时单问会话先记下这份暂停帧(完整双精度),焦点交回后事件流补发同一份(按微秒取整)。
        K.resetForTesting()
        K.noteNowPlayingClient(K.bundleID)
        let probedPayload = Data((#"{"bundleIdentifier":"com.kugou.kgyouth","title":"Coco糖 - 我爱钱 钱爱我","playing":false,"#
                                  + #""playbackRate":0,"anchorElapsedTime":23.950000762939453,"elapsedTime":23.950000762939453,"#
                                  + #""timestamp":1900000100.13542108,"duration":180}"#).utf8)
        _ = KugouIPadNowPlaying.normalizedPayload(probedPayload)
        K.noteCommandSent("play", arguments: [])
        let regained = MediaControlStreamWatcher.digest(
            line: line("\"bundleIdentifier\":\"\(K.bundleID)\",\"title\":\"Coco糖 - 我爱钱 钱爱我\",\"durationMicros\":180000000,"
                       + "\"playing\":false,\"playbackRate\":0,\"elapsedTimeMicros\":23950001,\"timestampEpochMicros\":1900000100135421",
                       diff: false),
            merged: [:], arrivedAt: Date())
        expectEqual(regained.pausedAtArrival, false, "酷狗概念版焦点交回: 事件流补发单问时记下的那份暂停帧,认出过的恢复不丢、不报暂停")
    }

    // ---- 接线契约 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func sourceText(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let client = sourceText("LyrimuseCore/Local/MediaControlClient.swift")
        expectEqual([sourceHas(client, "let liteNames = KugouLiteNowPlaying.split(title: kugouNames.title, artist: kugouNames.artist,"),
                     sourceHas(client, "KugouLiteNowPlaying.noteNowPlayingClient(reportedBundleID)"),
                     sourceHas(client, "KugouLiteNowPlaying.noteNowPlayingClient(nil)")],
                    [true, true, true], "酷狗概念版接线: 轮询解码拆歌名、每拍记下当前会话是谁报的")
        expectEqual([sourceHas(client, "(keyTitle, keyArtist) = KugouLiteNowPlaying.names(title: keyTitle, artist: keyArtist, bundleID: raw.bundleIdentifier)"),
                     sourceHas(sourceText("LyrimuseCore/Local/NowPlayingClientsProbe.swift"),
                               "(title, artist) = KugouLiteNowPlaying.names(title: title, artist: artist, bundleID: foundID)")],
                    [true, true], "酷狗概念版接线: 两条封面取回路径按拆过的歌名算曲目标识")
        expectEqual(sourceHas(sourceText("LyrimuseCore/Local/MusicPlaybackController.swift"),
                              "KugouLiteNowPlaying.noteCommandSent(command, arguments: arguments)"),
                    true, "酷狗概念版接线: 发出的 media-control 指令记下来")
        expectEqual(sourceHas(sourceText("LyrimuseCore/Local/LocalPlaybackSource.swift"),
                              "KugouLiteNowPlaying.setResumeSink { [weak self] resumed in"),
                    true, "酷狗概念版接线: 认出恢复补一拍")
        expectEqual(sourceHas(sourceText("LyrimuseCore/Local/LocalPlaybackSource.swift"),
                              "Self.lateStartAnchorLead( bundleID: lastSnapshot?.bundleIdentifier, client: MediaControlClient.reportingClient(forBundleID: lastSnapshot?.bundleIdentifier),"),
                    true, "酷狗概念版接线: 开播补偿那一处按会话来源分")
        expectEqual(sourceHas(sourceText("LyrimuseCore/Local/KugouIPadNowPlaying.swift"),
                              "if bundleID == KugouLiteNowPlaying.bundleID { return KugouLiteNowPlaying.normalized(frame) }"),
                    true, "酷狗概念版接线: 整理入口分派给它")
        expectEqual(sourceHas(sourceText("LyrimuseCore/Local/MediaControlStreamWatcher.swift"),
                              "if next[\"bundleIdentifier\"] as? String == KugouLiteNowPlaying.bundleID {"),
                    true, "酷狗概念版接线: 事件流判暂停 / 恢复用整理过的")
        let lite = sourceText("LyrimuseCore/Local/KugouLiteNowPlaying.swift")
        expectEqual(sourceHas(sourceText("LyrimuseCore/Local/MediaControlStreamWatcher.swift"),
                              "KugouLiteNowPlaying.noteReported(timestamp: MediaControlClient.parseTimestamp(next[\"timestamp\"] as? String))"), true,
                    "酷狗概念版接线: 事件流每一行都记时刻")
        expectEqual([sourceHas(lite, "if arm { pollOutput() }"),
                     sourceHas(lite, "let outputting = objects.filter { ProcessAudioOutput.isRunningOutput(object: $0) }"),
                     sourceHas(lite, "AudioObjectAddPropertyListener")],
                    [true, true, false], "酷狗概念版接线: 暂停着轮询输出(这个属性挂监听不回调)")
        expectEqual([sourceHas(lite, "let video = outputting.contains { ProcessAudioOutput.holdsDisplaySleepAssertion(object: $0) }"),
                     sourceHas(lite, "if let report = gateOutput(running: !outputting.isEmpty, video: video, at: at, gate: &gate) {")],
                    [true, true], "酷狗概念版接线: 轮询读到的输出先过视频断言这道闸")
        expectEqual([sourceHas(lite, "if video { videoSeen(at: now) }"), sourceHas(lite, "sink?(true)\n        pollOutput()")],
                    [true, true], "酷狗概念版接线: 按指令认出恢复之后读输出,见到视频断言撤回")
        expectEqual([sourceHas(lite, "let pausedAt = outputWatchFrom(state, now: now)"),
                     sourceHas(lite, "case .unchanged: return") && sourceHas(lite, "sink?(verdict == .resumed)")],
                    [true, true], "酷狗概念版接线: 认出恢复之后接着读输出,撤回也补一拍")
        expectEqual([sourceHas(lite, "logger.notice(\"resume by command"),
                     sourceHas(lite, "logger.notice(\"output held off as video"),
                     sourceHas(lite, "logger.notice(\"resume by output"),
                     sourceHas(lite, "logger.notice(\"resume withdrawn"),
                     sourceHas(lite, "logger.notice(\"resume withdrawn, video playing"),
                     sourceHas(lite, "logger.info(")],
                    [true, true, true, true, true, false], "酷狗概念版诊断日志: 用 notice(info 不落盘,事后 log show 查不到)")
    }
}
