import Foundation
import LyrimuseCore

private typealias R = YtmRsRemote
private typealias T = YtmRsRemote.Tempo

/// ytm-rs 遥控接口:帧解析、封面地址里的 videoId、按整秒帧夹开播时刻(加载中等着出声、系统那份晚了 / 早了改用它的表、
/// 暂停停在哪、另起一段与拖进度)、倍速(按进格的节奏量速度、不超前、调慢 / 迟到 / 跳转 / 系统锚点护栏)、模式换算与命令、
/// 名单与接线契约。帧时刻照真机录到的(取 1796886000 以后的秒;倍速那段取 1796904000 以后的秒)。
@MainActor
func checkYtmRsRemote() {
    func near(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool { abs(a - b) < tol }
    func position(_ reading: R.Reading) -> Double? {
        switch reading {
        case .system: return nil
        case .waiting(let p), .clock(let p), .tempo(let p, _): return p
        }
    }
    let take = R.Frame(title: "Take on Me", artist: "a-ha", playing: false, position: 0)
    let dream = R.Frame(title: "I Can Dream About You", artist: "Dan Hartman", playing: false, position: 0)
    func at(_ base: R.Frame, _ position: Double, playing: Bool = true) -> R.Frame {
        var f = base
        f.position = position
        f.playing = playing
        return f
    }

    // ---- 帧解析 ----
    do {
        let text = #"{"title":"Take on Me","artist":"a-ha","album":"Hunting High and Low","cover_url":"https://i.ytimg.com/vi/djV11Xbc914/hq720.jpg","playing":true,"liked":true,"repeat":"one","shuffle":true,"volume":0.8,"position":23,"duration":225}"#
        expectEqual(R.frame(from: text),
                    R.Frame(title: "Take on Me", artist: "a-ha", coverURL: "https://i.ytimg.com/vi/djV11Xbc914/hq720.jpg", playing: true,
                            liked: true, repeatMode: "one", shuffle: true, volume: 0.8, position: 23, duration: 225),
                    "ytm-rs 遥控: 一帧快照各项")
        expectEqual(R.frame(from: #"{"title":"x","playing":false,"position":0}"#),
                    R.Frame(title: "x", artist: "", playing: false, position: 0), "ytm-rs 遥控: 没给的项用默认值")
        expectEqual([R.frame(from: "pong"), R.frame(from: #"{"playing":true,"position":1}"#),
                     R.frame(from: #"{"title":"x","position":1}"#), R.frame(from: #"{"title":"x","playing":true}"#)],
                    [nil, nil, nil, nil], "ytm-rs 遥控: 不是 JSON、缺歌名 / 在不在放 / 位置的不认")
        expectEqual(R.Frame.song(title: " Take on Me ", artist: "a-ha\n") == at(take, 5).song
                        && R.Frame.song(title: "Take on Me", artist: "A1") != take.song, true,
                    "ytm-rs 遥控: 同一首按歌名歌手去首尾空白认")
    }

    // ---- 封面地址里的 videoId ----
    do {
        expectEqual([R.videoID(fromCoverURL: "https://i.ytimg.com/vi/djV11Xbc914/hq720.jpg?sqp=-oaymwEXCNUGEOADIAQqCwjVARCqCBh4INgESFo"),
                     R.videoID(fromCoverURL: "https://i.ytimg.com/vi_webp/zMUzcRsNxHY/sddefault.webp"),
                     R.videoID(fromCoverURL: "https://i9.ytimg.com/vi/a-_bCdEfGh1/mq1.jpg")],
                    ["djV11Xbc914", "zMUzcRsNxHY", "a-_bCdEfGh1"], "ytm-rs 遥控: 视频缩略图地址带 videoId")
        expectEqual([R.videoID(fromCoverURL: "https://lh3.googleusercontent.com/abc=w544-h544-l90-rj"),
                     R.videoID(fromCoverURL: "http://i.ytimg.com/vi/djV11Xbc914/hq720.jpg"),
                     R.videoID(fromCoverURL: "https://example.com/vi/djV11Xbc914/hq720.jpg"),
                     R.videoID(fromCoverURL: "https://ytimg.com.example.com/vi/djV11Xbc914/hq720.jpg"),
                     R.videoID(fromCoverURL: "https://i.ytimg.com/an/djV11Xbc914/hq720.jpg"),
                     R.videoID(fromCoverURL: "https://i.ytimg.com/vi/djV11Xbc91/hq720.jpg"),
                     R.videoID(fromCoverURL: "https://i.ytimg.com/vi/djV11Xbc91!/hq720.jpg"),
                     R.videoID(fromCoverURL: "https://i.ytimg.com/vi/djV11Xbc914"),
                     R.videoID(fromCoverURL: nil)],
                    [nil, nil, nil, nil, nil, nil, nil, nil, nil],
                    "ytm-rs 遥控: 歌曲版封面、不是 https、别的主机、别的路径、不是 11 位、带别的字符的都不认")
    }

    // ---- 加载中等着出声;加载完用它的开播时刻(真机:第二首取流 32 秒) ----
    do {
        var c = R.Clock()
        expectEqual(c.handle(take, at: 861.342), nil, "ytm-rs 遥控: 连上后的第一帧不发事件")
        expectEqual(c.reading(song: take.song, systemPlaying: true, systemStart: 861.0, now: 870), .waiting(position: 0),
                    "ytm-rs 遥控: 它说没在放、系统那份报在放 = 加载中,停在它的位置等着出声")
        expectEqual(c.reading(song: take.song, systemPlaying: false, systemStart: nil, now: 870), .system,
                    "ytm-rs 遥控: 系统那份也没在放,原样用")
        expectEqual(c.handle(at(take, 0), at: 895.253), .playState(playing: true), "ytm-rs 遥控: 加载完翻成在放")
        expectEqual(c.settled, true, "ytm-rs 遥控: 从 0 秒翻成在放的那一帧算夹准了")
        for (t, p) in [(896.290, 1.0), (897.327, 2.0), (898.343, 3.0), (899.276, 4.0)] {
            expectEqual(c.handle(at(take, p), at: t), nil, "ytm-rs 遥控: 整秒帧不发事件")
        }
        expectEqual(c.startBound.map { near($0, 895.253) }, true, "ytm-rs 遥控: 开播时刻取各帧「到达时刻 − 位置」里最小的")
        expectEqual(c.handle(dream, at: 899.545), .trackChanged, "ytm-rs 遥控: 换歌")
        expectEqual(c.reading(song: dream.song, systemPlaying: true, systemStart: 899.60, now: 920), .waiting(position: 0),
                    "ytm-rs 遥控: 换到的这首取流慢,系统那份早早报在放,停在 0 秒")
        expectEqual(c.reading(song: take.song, systemPlaying: true, systemStart: 895.2, now: 900), .system,
                    "ytm-rs 遥控: 系统那份还是上一首时不插手")
        expectEqual(c.handle(at(dream, 0), at: 931.878), .playState(playing: true), "ytm-rs 遥控: 第二首加载完")
        for (t, p) in [(932.893, 1.0), (933.960, 2.0), (935.049, 3.0), (936.010, 4.0)] {
            expectEqual(c.handle(at(dream, p), at: t), nil, "ytm-rs 遥控: 第二首整秒帧")
        }
        let late = c.reading(song: dream.song, systemPlaying: true, systemStart: 899.60, now: 936.5)
        expectEqual(position(late).map { near($0, 936.5 - 931.878) }, true,
                    "ytm-rs 遥控: 系统那份的开播时刻早了 32 秒(加载前那份锚点),位置按它的开播时刻算")
        expectEqual(late == .clock(position: position(late) ?? -1), true, "ytm-rs 遥控: 这种读数是 clock")
        expectEqual([c.reading(song: dream.song, systemPlaying: true, systemStart: 931.90, now: 936.5),
                     c.reading(song: dream.song, systemPlaying: true, systemStart: 931.878 + R.Clock.lateSlack - 0.01, now: 936.5),
                     c.reading(song: dream.song, systemPlaying: true, systemStart: 931.878 - R.Clock.settledEarlySlack + 0.01, now: 936.5)],
                    [.system, .system, .system], "ytm-rs 遥控: 系统那份落在界内就用它(比整秒帧细)")
        expectEqual([c.reading(song: dream.song, systemPlaying: true, systemStart: 931.878 + R.Clock.lateSlack + 0.01, now: 936.5) == .system,
                     c.reading(song: dream.song, systemPlaying: true, systemStart: 931.878 - R.Clock.settledEarlySlack - 0.01, now: 936.5) == .system,
                     c.reading(song: dream.song, systemPlaying: true, systemStart: nil, now: 936.5) == .system],
                    [false, false, false], "ytm-rs 遥控: 晚过上界、早出夹准的余量、没有位置的都改用它的表")
        expectEqual(c.reading(song: dream.song, systemPlaying: true, systemStart: 899.60, now: 936.010 + R.Clock.staleSecs + 0.1), .system,
                    "ytm-rs 遥控: 在放时几秒没有新帧,这块表不用")
        // 暂停帧只有整秒,停的位置按开播时刻算、夹在这一秒里(真机 955.375 位置 23)。
        for p in stride(from: 5.0, through: 23.0, by: 1.0) { _ = c.handle(at(dream, p), at: 931.95 + p) }
        expectEqual(c.handle(at(dream, 23, playing: false), at: 955.375), .playState(playing: false), "ytm-rs 遥控: 暂停")
        let held = c.reading(song: dream.song, systemPlaying: true, systemStart: 931.9, now: 956)
        expectEqual(position(held).map { near($0, 955.375 - 931.878) }, true, "ytm-rs 遥控: 暂停帧先到时停在按开播时刻算的位置")
        expectEqual(held == .waiting(position: position(held) ?? -1), true, "ytm-rs 遥控: 这种读数是 waiting")
        expectEqual(c.handle(at(dream, 23, playing: false), at: 957), nil, "ytm-rs 遥控: 暂停着、位置没动不发事件")
        expectEqual(c.handle(at(dream, 60, playing: false), at: 958), .seeked, "ytm-rs 遥控: 暂停着拖进度")
        expectEqual(c.reading(song: dream.song, systemPlaying: true, systemStart: 0, now: 959), .waiting(position: 60),
                    "ytm-rs 遥控: 暂停着拖到哪停在哪")
    }

    // ---- 0 秒处暂停再恢复:落在第一秒里的哪儿不知道,不算夹准 ----
    do {
        var c = R.Clock()
        _ = c.handle(take, at: 861.342)
        _ = c.handle(at(take, 0), at: 895.253)
        expectEqual(c.handle(at(take, 0, playing: false), at: 895.853), .playState(playing: false), "ytm-rs 遥控: 第一秒里暂停")
        expectEqual(c.handle(at(take, 0), at: 900.0), .playState(playing: true), "ytm-rs 遥控: 第一秒里恢复")
        expectEqual(c.settled, false, "ytm-rs 遥控: 放起来过的这一首再从 0 秒翻成在放不算夹准")
        var fresh = R.Clock()
        _ = fresh.handle(dream, at: 840)
        _ = fresh.handle(at(dream, 0), at: 850)
        expectEqual(fresh.handle(take, at: 861.342), .trackChanged, "ytm-rs 遥控: 换到加载中的下一首")
        _ = fresh.handle(at(take, 0), at: 895.253)
        expectEqual(fresh.settled, true, "ytm-rs 遥控: 上一首放起来过,换歌后头一回从 0 秒翻成在放照样夹准")
        var gapless = R.Clock()
        _ = gapless.handle(at(dream, 5), at: 850)
        expectEqual(gapless.handle(at(take, 0), at: 861.342), .trackChanged, "ytm-rs 遥控: 换歌时已经在放")
        _ = gapless.handle(at(take, 0, playing: false), at: 861.942)
        _ = gapless.handle(at(take, 0), at: 870.0)
        expectEqual(gapless.settled, false, "ytm-rs 遥控: 换歌时就在放的这一首,第一秒里暂停再恢复不算夹准")
    }

    // ---- 恢复、跳转后的第一帧落在一秒里的哪儿不知道:先放宽,下一个整秒帧夹准 ----
    do {
        var c = R.Clock()
        _ = c.handle(at(take, 23, playing: false), at: 950)
        expectEqual(c.handle(at(take, 23), at: 960.0), .playState(playing: true), "ytm-rs 遥控: 恢复")
        expectEqual(c.settled, false, "ytm-rs 遥控: 曲中翻成在放不算夹准")
        expectEqual([c.reading(song: take.song, systemPlaying: true, systemStart: 936.2, now: 960.3) == .system,
                     c.reading(song: take.song, systemPlaying: true, systemStart: 937.0 - R.Clock.looseEarlySlack - 0.01, now: 960.3) == .system],
                    [true, false], "ytm-rs 遥控: 没夹准时系统那份早出一秒以内照用,再早不用")
        expectEqual(c.handle(at(take, 24), at: 960.6), nil, "ytm-rs 遥控: 上界往早挪不发事件")
        expectEqual([c.startBound.map { near($0, 936.6) }, c.settled], [true, false],
                    "ytm-rs 遥控: 第一帧后不到一秒来的整秒帧把上界挪早,还不算夹准")
        expectEqual(c.handle(at(take, 25), at: 961.6), nil, "ytm-rs 遥控: 隔一秒的整秒帧")
        expectEqual(c.settled, true, "ytm-rs 遥控: 紧跟上一帧走了一秒就夹准")
        expectEqual([c.reading(song: take.song, systemPlaying: true, systemStart: 936.2, now: 962) == .system,
                     c.reading(song: take.song, systemPlaying: true, systemStart: 936.1, now: 962) == .system],
                    [true, false], "ytm-rs 遥控: 夹准后早出的余量收紧")
        expectEqual(c.handle(at(take, 100), at: 962.0), .seeked, "ytm-rs 遥控: 往后拖")
        expectEqual([c.startBound.map { near($0, 862.0) }, c.settled], [true, false], "ytm-rs 遥控: 拖完另起一段")
        expectEqual(c.handle(at(take, 10), at: 963.0), .seeked, "ytm-rs 遥控: 往回拖")
        expectEqual(c.handle(at(take, 11), at: 966.5), nil, "ytm-rs 遥控: 卡了两秒半另起一段,不当拖进度")
        expectEqual(c.startBound.map { near($0, 955.5) }, true, "ytm-rs 遥控: 卡过之后按新的一段算")
        expectEqual(c.handle(at(take, 12), at: 967.5), nil, "ytm-rs 遥控: 之后的整秒帧")
        expectEqual(c.handle(at(take, 13), at: 968.0), nil, "ytm-rs 遥控: 夹准后早半秒多的帧(小步往后跳)另起一段、不发事件")
        expectEqual([c.startBound.map { near($0, 955.0) }, c.settled], [true, false], "ytm-rs 遥控: 小步往后跳后重新夹")
        expectEqual(c.handle(at(take, 20), at: 969.0), .seeked, "ytm-rs 遥控: 没夹准时跳过两秒半照样发拖进度")
    }

    // ---- 倍速:1 倍放着拖到 1.5 倍(真机《Footloose》:61~82 秒 1 倍,83 秒起 1.5 倍) ----
    do {
        let foot = R.Frame(title: "Footloose (Official Video)", artist: "Kenny Loggins", playing: false, position: 0)
        let normal: [Double] = [689.492, 690.493, 691.497, 692.430, 693.481, 694.489, 695.422, 696.426, 697.430, 698.497, 699.430,
                                700.499, 701.432, 702.501, 703.430, 704.499, 705.430, 706.497, 707.499, 708.497, 709.430, 710.425]
        let fast: [Double] = [711.127, 711.796, 712.540, 713.130, 713.864, 714.464, 715.131, 715.864, 716.530, 717.131, 717.800,
                              718.531, 719.197, 719.865, 720.532, 721.203, 721.899, 722.497, 723.163, 723.838, 724.497, 725.097,
                              725.832, 726.499, 727.163, 727.830, 728.563, 729.231, 729.763, 730.497, 731.230, 731.763, 732.431,
                              733.097, 733.830, 734.497, 735.230, 735.897, 736.430, 737.163, 737.830, 738.430, 739.164, 739.897]
        var c = R.Clock()
        _ = c.handle(at(foot, 60, playing: false), at: 680)
        _ = c.handle(at(foot, 60), at: 688.9)
        var events: [R.Event] = []
        for (i, t) in normal.enumerated() {
            if let e = c.handle(at(foot, Double(61 + i)), at: t) { events.append(e) }
        }
        expectEqual([events.isEmpty, c.tempo.rate == nil, c.tempo.steps.count], [true, true, 13] as [AnyHashable],
                    "ytm-rs 倍速: 1 倍时量出来是 1 倍(rate 为 nil),不发事件;窗口留最近 12 秒的格")
        expectEqual([c.reading(song: foot.song, systemPlaying: true, systemStart: 628.43, systemAt: 705, now: 710.6),
                     c.reading(song: foot.song, systemPlaying: true, systemStart: 627.0, systemAt: 705, now: 710.6)],
                    [.system, .clock(position: 710.6 - 628.422)], "ytm-rs 倍速: 1 倍时读数照原来的算")
        // 真值:1.5 倍那一段各帧「到达时刻 − 位置 / 1.5」里最小的 655.763 当歌内 0 秒的时刻。
        let zero = 655.763
        var rates: [Double] = []
        var others: [R.Event] = []
        var firstAt = 0.0, exactAt = 0.0
        var lead = -Double.infinity, lag = Double.infinity, settledLag = Double.infinity
        for (i, t) in fast.enumerated() {
            if let e = c.handle(at(foot, Double(83 + i)), at: t) {
                if e == .rateChanged { rates.append(c.tempo.rate ?? 1) } else { others.append(e) }
            }
            if c.tempo.rate != nil, firstAt == 0 { firstAt = t }
            if c.tempo.rate == 1.5, exactAt == 0 { exactAt = t }
            for now in [t + 0.01, t + 0.3, t + 0.6] {
                guard case .tempo(let p, let rate) = c.reading(song: foot.song, systemPlaying: true, systemStart: nil, now: now) else { continue }
                let off = p - 1.5 * (now - zero)
                lead = max(lead, off)
                lag = min(lag, off)
                if rate == 1.5 { settledLag = min(settledLag, off) }
            }
        }
        expectEqual(rates, [1.4, 1.45, 1.5, 1.45, 1.5], "ytm-rs 倍速: 拖到 1.5 倍后量出来的速度从慢的一侧靠上去,不超过真值")
        expectEqual(others, [], "ytm-rs 倍速: 变速不当成拖进度")
        expectEqual([near(firstAt, 714.464), near(exactAt, 720.532)], [true, true], "ytm-rs 倍速: 攒够 6 格量得出,约 9 秒到 1.5 倍")
        expectEqual([lead <= 1e-9, lag > -0.3, settledLag > -0.2], [true, true, true],
                    "ytm-rs 倍速: 按速度算的位置不超前,落后不到 0.3 秒(lead \(lead) lag \(lag) settled \(settledLag))")
    }

    // ---- 倍速:各档速度、调慢、迟到的帧、位置没变的帧、跳转 / 暂停 / 换歌、系统锚点 ----
    do {
        let song = R.Frame(title: "Tempo", artist: "Test", playing: false, position: 0)
        let late: [Double] = [0.02, 0.11, 0.05, 0.14, 0.0, 0.08, 0.13, 0.03]
        var events: [R.Event] = []
        /// 歌内 0 秒在 `zero`、按 `rate` 匀速放时,`position` 秒那一格的到达时刻(每格晚到一点)。
        func arrival(_ position: Int, rate: Double, zero: Double) -> Double { zero + Double(position) / rate + late[position % late.count] }
        /// 暂停在 `from` 秒处、过了 0.4 秒(歌内)时翻成在放。
        func start(_ c: inout R.Clock, from: Int, rate: Double, zero: Double) {
            _ = c.handle(at(song, Double(from), playing: false), at: zero - 5)
            _ = c.handle(at(song, Double(from)), at: zero + (Double(from) + 0.4) / rate)
        }
        /// 放过 `positions` 这几格,返回每一格之后量出来的速度。
        func feed(_ c: inout R.Clock, _ positions: ClosedRange<Int>, rate: Double, zero: Double) -> [Double?] {
            positions.map { p in
                if let e = c.handle(at(song, Double(p)), at: arrival(p, rate: rate, zero: zero)) { events.append(e) }
                return c.tempo.rate
            }
        }
        func read(_ c: R.Clock, _ now: Double) -> R.Reading { c.reading(song: song.song, systemPlaying: true, systemStart: nil, now: now) }
        func paced(_ reading: R.Reading) -> Bool {
            if case .tempo = reading { return true }
            return false
        }
        /// 按速度算的读数比真值(`rate`、`zero`)差多少;不是这种读数为 nil。
        func off(_ c: R.Clock, now: Double, rate: Double, zero: Double) -> Double? {
            guard case .tempo(let p, _) = read(c, now) else { return nil }
            return p - rate * (now - zero)
        }
        func settled(_ value: Double?) -> Bool { value.map { $0 <= 1e-9 && $0 > -0.1 } ?? false }
        let unmeasured = [Double?](repeating: nil, count: 5)

        var slow = R.Clock()
        start(&slow, from: 10, rate: 0.75, zero: 100)
        expectEqual(feed(&slow, 11...30, rate: 0.75, zero: 100), unmeasured + [Double?](repeating: 0.75, count: 15),
                    "ytm-rs 倍速: 0.75 倍攒够 6 格量得出")
        expectEqual(events, [.rateChanged], "ytm-rs 倍速: 量出来的速度变了才发事件")
        let slowNow = arrival(30, rate: 0.75, zero: 100) + 0.5
        expectEqual([settled(off(slow, now: slowNow, rate: 0.75, zero: 100)), read(slow, slowNow) == .tempo(position: position(read(slow, slowNow)) ?? 0, rate: 0.75)],
                    [true, true], "ytm-rs 倍速: 0.75 倍的位置和速度都按量出来的算")

        var half = R.Clock()
        start(&half, from: 10, rate: 0.5, zero: 500)
        let halfRates = feed(&half, 11...24, rate: 0.5, zero: 500)
        expectEqual([Array(halfRates.prefix(5)) == unmeasured, Set(halfRates.dropFirst(5)) == [0.5]], [true, true], "ytm-rs 倍速: 最慢的 0.5 倍 12 秒窗口里也攒得够格数")

        events = []
        var double = R.Clock()
        start(&double, from: 40, rate: 2, zero: 200)
        let doubleRates = feed(&double, 41...90, rate: 2, zero: 200)
        expectEqual([Array(doubleRates.prefix(5)) == unmeasured, doubleRates[5] == 1.85, doubleRates.compactMap { $0 }.max() == 2, doubleRates.last == 2],
                    [true, true, true, true], "ytm-rs 倍速: 2 倍从慢的一侧靠上去,不超过真值")
        expectEqual(settled(off(double, now: arrival(90, rate: 2, zero: 200) + 0.3, rate: 2, zero: 200)), true, "ytm-rs 倍速: 2 倍量准后位置贴着真值、不超前")

        // 1 倍、每格晚到的时间散得很开:不当成别的速度。
        events = []
        var plain = R.Clock()
        _ = plain.handle(at(song, 0, playing: false), at: 295)
        _ = plain.handle(at(song, 0), at: 300)
        let wide: [Double] = [0, 0.2, 0.05, 0.18, 0.1, 0, 0.2, 0.07]
        var plainRates: [Double?] = []
        for p in 1...60 {
            if let e = plain.handle(at(song, Double(p)), at: 300 + Double(p) + wide[p % wide.count]) { events.append(e) }
            plainRates.append(plain.tempo.rate)
        }
        expectEqual([plainRates.allSatisfy { $0 == nil }, events.isEmpty, paced(read(plain, 360.5))], [true, true, false],
                    "ytm-rs 倍速: 1 倍、各格晚到 0~0.2 秒不当成别的速度")

        events = []
        var fast = R.Clock()
        start(&fast, from: 10, rate: 1.5, zero: 400)
        expectEqual(feed(&fast, 11...26, rate: 1.5, zero: 400), unmeasured + [Double?](repeating: 1.45, count: 4) + [Double?](repeating: 1.5, count: 7),
                    "ytm-rs 倍速: 1.5 倍先量出慢一档再到 1.5")
        expectEqual(events, [.rateChanged, .rateChanged], "ytm-rs 倍速: 每换一档发一次事件")

        // 迟到 0.4 秒的一帧对不上;它后面那一格来得比最快一档还快,从头量。
        var hiccup = fast
        events = []
        if let e = hiccup.handle(at(song, 27), at: arrival(27, rate: 1.5, zero: 400) + 0.4) { events.append(e) }
        let afterLate = hiccup.tempo
        if let e = hiccup.handle(at(song, 28), at: arrival(28, rate: 1.5, zero: 400)) { events.append(e) }
        expectEqual([afterLate.rate == nil, afterLate.steps.count == 17, hiccup.tempo.steps.isEmpty, events == [.rateChanged],
                     paced(read(hiccup, arrival(28, rate: 1.5, zero: 400) + 0.1))], [true, true, true, true, false],
                    "ytm-rs 倍速: 最新一格迟到就不按速度算;紧跟着来得太快的一格从头量")
        var stalled = fast
        _ = stalled.handle(at(song, 27), at: arrival(27, rate: 1.5, zero: 400) + 3)
        expectEqual([stalled.tempo.steps.isEmpty, stalled.tempo.rate == nil], [true, true], "ytm-rs 倍速: 一格走得比最慢一档还慢(卡住了)从头量")
        let recovered = feed(&hiccup, 29...34, rate: 1.5, zero: 400)
        expectEqual([Array(recovered.prefix(5)) == unmeasured, recovered.last.flatMap { $0 }.map { $0 >= 1.3 && $0 <= 1.5 } == true], [true, true],
                    "ytm-rs 倍速: 从头量之后再攒 6 格量得出(\(recovered))")

        var same = fast
        var volume = at(song, 26)
        volume.volume = 0.5
        let dup = same.handle(volume, at: arrival(26, rate: 1.5, zero: 400) + 0.2)
        let dupNext = same.handle(at(song, 27), at: arrival(27, rate: 1.5, zero: 400))
        expectEqual([dup == nil, dupNext == nil, same.tempo.rate == 1.5, same.tempo.steps.count == fast.tempo.steps.count + 1],
                    [true, true, true, true], "ytm-rs 倍速: 位置没变的帧(别的项变了)不算一格、不打断")

        // 调慢到 1 倍:26 秒那一格之后按 1 倍走。
        let lastFast = arrival(26, rate: 1.5, zero: 400)
        expectEqual([settled(off(fast, now: lastFast + 0.5, rate: 1.5, zero: 400)),
                     read(fast, lastFast + 1 / 1.5 + 0.2) == .tempo(position: 27, rate: 1.5),
                     paced(read(fast, lastFast + 1 / 1.5 + 0.26))], [true, true, false],
                    "ytm-rs 倍速: 位置不越过下一格;下一格过了该到的时刻 0.25 秒没来就不按速度算")
        var slowed = fast
        events = []
        var slowedRates: [Double?] = []
        for p in 27...50 {
            if let e = slowed.handle(at(song, Double(p)), at: 400 + 26 / 1.5 + Double(p - 26) + late[p % late.count]) { events.append(e) }
            slowedRates.append(slowed.tempo.rate)
        }
        expectEqual([slowedRates.allSatisfy { $0 == nil }, events == [.rateChanged]], [true, true],
                    "ytm-rs 倍速: 调回 1 倍头一格就不按速度算,之后一直是 1 倍")

        var paused = fast
        let pauseEvent = paused.handle(at(song, 26, playing: false), at: lastFast + 0.3)
        var resumed = paused
        _ = resumed.handle(at(song, 26), at: lastFast + 5)
        _ = resumed.handle(at(song, 27), at: lastFast + 5.4)
        expectEqual([pauseEvent == .playState(playing: false), paused.tempo.steps.isEmpty, paused.tempo.rate == nil, resumed.tempo.steps.count == 1],
                    [true, true, true, true], "ytm-rs 倍速: 暂停从头量;翻成在放那一帧当起点,下一格算第一格")
        var back = fast, forward = fast, hop = fast, changed = fast
        expectEqual([back.handle(at(song, 5), at: lastFast + 0.3), forward.handle(at(song, 80), at: lastFast + 0.3),
                     hop.handle(at(song, 29), at: lastFast + 0.3), changed.handle(at(take, 0), at: lastFast + 0.3)],
                    [.seeked, .seeked, .seeked, .trackChanged], "ytm-rs 倍速: 拖进度、换歌照原来的事件报")
        expectEqual([back.tempo, forward.tempo, hop.tempo, changed.tempo].map { $0.steps.count + ($0.rate == nil ? 0 : 100) }, [0, 0, 0, 0],
                    "ytm-rs 倍速: 拖进度、换歌从头量")
        var loading = fast
        _ = loading.handle(at(take, 0, playing: false), at: lastFast + 0.3)
        expectEqual([loading.tempo.steps.isEmpty, loading.tempo.rate == nil], [true, true], "ytm-rs 倍速: 换到还在加载的一首,上一首量的不留")
        _ = changed.handle(at(take, 1), at: lastFast + 1.3)
        expectEqual(changed.tempo.steps.count, 1, "ytm-rs 倍速: 换歌时已在放的那一帧当起点,下一格算第一格")

        // 系统那份锚点:只在按速度算的位置比它超前时管。
        let now = lastFast + 0.3
        /// 系统那份锚点在 `at`、位置比真值少 `short` 秒时,读数还按不按速度算。
        func withAnchor(short: Double, at: Double, stamped: Bool = true) -> Bool {
            let position = 1.5 * (at - 400) - short
            return paced(fast.reading(song: song.song, systemPlaying: true, systemStart: at - position, systemAt: stamped ? at : nil, now: now))
        }
        let firstStep = fast.tempo.steps.first?.at ?? 0
        expectEqual([withAnchor(short: 0, at: now - 1), withAnchor(short: 0.3, at: now - 1), withAnchor(short: -2, at: now - 1),
                     withAnchor(short: 0.4, at: now - 1), withAnchor(short: 0.5, at: now - 1)], [true, true, true, false, false],
                    "ytm-rs 倍速: 按速度算的位置比系统那份锚点推过来的超前过 0.3 秒,这一拍不按速度算;落后不管")
        expectEqual([withAnchor(short: 0.5, at: now - 1, stamped: false), withAnchor(short: 0.5, at: firstStep - 0.5), withAnchor(short: 0.5, at: now + 1)],
                    [true, true, true], "ytm-rs 倍速: 不知道时刻、早于量速度那几格、晚于此刻的锚点不拿来比")
    }

    // ---- 倍速:几格对不对得上一档速度 ----
    do {
        func steps(_ positions: ClosedRange<Int>, rate: Double, late: [Int: Double] = [:]) -> [T.Step] {
            positions.map { T.Step(at: 50 + Double($0) / rate + (late[$0] ?? 0), position: Double($0)) }
        }
        expectEqual([T.grid.count == 31, T.grid.first == 0.5, T.grid.last == 2, T.grid[10] == 1], [true, true, true, true],
                    "ytm-rs 倍速: 0.5~2 倍、每 0.05 一档")
        let few = T.measure(steps(1...6, rate: 1.5)), many = T.measure(steps(1...18, rate: 1.5)), one = T.measure(steps(1...12, rate: 1))
        expectEqual([few?.rate, many?.rate, one?.rate], [1.4, 1.5, 1], "ytm-rs 倍速: 取对得上的最慢一档,格数多了才分得清相邻两档")
        expectEqual([near(many?.start ?? 0, 50), near(one?.start ?? 0, 50)], [true, true], "ytm-rs 倍速: 歌内 0 秒的时刻")
        let ambiguous = steps(1...6, rate: 1, late: [6: 0.05])
        expectEqual([T.start(of: ambiguous, rate: 0.95) != nil, T.measure(ambiguous)?.rate == 1], [true, true],
                    "ytm-rs 倍速: 1 倍对得上就是 1 倍,不取更慢的")
        expectEqual([T.start(of: steps(1...8, rate: 1.5, late: [8: 0.3]), rate: 1.5) == nil,
                     T.start(of: steps(1...8, rate: 1.5, late: [8: 0.2]), rate: 1.5) != nil,
                     T.start(of: steps(1...8, rate: 1.5, late: [4: 0.3]), rate: 1.5).map { near($0, 50) } == true,
                     T.start(of: steps(1...8, rate: 1.5, late: [4: 0.3, 5: 0.3]), rate: 1.5) == nil,
                     T.start(of: steps(1...7, rate: 1.5, late: [4: 0.3]), rate: 1.5) == nil], [true, true, true, true, true],
                    "ytm-rs 倍速: 最新一格晚出 0.25 秒以上不算对得上;中间迟到的格每 8 格容一格")
        expectEqual([T.start(of: steps(1...8, rate: 1.5, late: [5: 0.1, 6: 0.1, 7: 0.1, 8: 0.1]), rate: 1.5).map { near($0, 50.1) },
                     T.start(of: steps(1...8, rate: 1.5, late: [5: 0.1, 6: 0, 7: 0.1, 8: 0.1]), rate: 1.5).map { near($0, 50) }], [true, true],
                    "ytm-rs 倍速: 歌内 0 秒的时刻取最近 4 格里最早的")
        var tempo = T()
        for step in steps(1...19, rate: 1.5) { tempo.observe(position: step.position, at: step.at) }
        let last = 50 + 19 / 1.5
        expectEqual([tempo.reading(at: last + 0.3).map { near($0.position, 19.45) && $0.rate == 1.5 } == true,
                     tempo.reading(at: last + 0.9).map { near($0.position, 20) } == true,
                     tempo.reading(at: last + 1 / 1.5 + 0.26) == nil, T().reading(at: 0) == nil], [true, true, true, true],
                    "ytm-rs 倍速: 读数按速度外推、不越过下一格、下一格逾期不给;没量出来不给")
    }

    // ---- 模式换算与命令 ----
    do {
        func frame(_ repeatMode: String, _ shuffle: Bool) -> R.Frame {
            R.Frame(title: "x", artist: "y", playing: true, repeatMode: repeatMode, shuffle: shuffle, position: 0)
        }
        expectEqual([R.playbackMode(of: frame("off", false)), R.playbackMode(of: frame("off", true)), R.playbackMode(of: frame("all", false)),
                     R.playbackMode(of: frame("all", true)), R.playbackMode(of: frame("one", true))],
                    [.list, .shuffle, .repeatAll, .shuffle, .repeatOne], "ytm-rs 遥控: 循环档 + 随机换算成播放模式(同 Kaset)")
        func plan(_ repeatMode: String, _ shuffle: Bool, _ target: MusicPlaybackController.MusicPlaybackMode) -> String {
            let p = R.modeCommands(from: frame(repeatMode, shuffle), to: target)
            return p.commands.joined(separator: " ") + " => \(p.shuffle) \(p.repeatMode)"
        }
        expectEqual([plan("one", false, .list), plan("all", true, .list), plan("off", false, .shuffle), plan("one", true, .shuffle),
                     plan("off", true, .repeatOne), plan("all", false, .repeatAll), plan("off", true, .repeatAll)],
                    [#"{"cmd":"repeat","value":"off"} => false off"#, #"{"cmd":"shuffle"} => false all"#, #"{"cmd":"shuffle"} => true off"#,
                     #"{"cmd":"repeat","value":"off"} => true off"#, #"{"cmd":"repeat","value":"one"} {"cmd":"shuffle"} => false one"#,
                     " => false all", #"{"cmd":"repeat","value":"all"} {"cmd":"shuffle"} => false all"#],
                    "ytm-rs 遥控: 换模式只发差的那几条(随机只有切换命令),列表 / 随机只关单曲循环")
    }

    // ---- 名单与接线 ----
    do {
        expectEqual([MusicPlaybackController.supportsExtendedControls(.ytmRs), MusicPlaybackController.supportsRepeatOne(.ytmRs),
                     MusicPlaybackController.supportsFavorite(.ytmRs), MusicPlaybackController.hidesFavoriteWhenWriteIgnored(.ytmRs),
                     MusicPlaybackController.shortcutAwaitsFavoriteWrite(.ytmRs),
                     MusicPlaybackController.favoriteSettlesAfterTrackChange(.ytmRs)],
                    [true, true, true, true, true, false],
                    "ytm-rs 遥控: 有模式、单曲循环、音量、喜欢;没登录时喜欢不理就藏心;写入一来一回,快捷键等结果")
        expectEqual(SourceKnockout.Leg.ytmRsRemote.rawValue, "ytm-rs-remote", "ytm-rs 遥控: 拔腿名")
        // 没连上(selftest 里不连它)时各项都给不出,写入不成。
        let idle = YtmRsRemote()
        expectEqual([idle.frame() == nil, idle.liked() == nil, idle.playbackMode() == nil, idle.volume() == nil,
                     idle.setLiked(true), idle.setPlaybackMode(.shuffle), idle.setVolume(50),
                     idle.videoID(forTrackKey: "a|b") == nil, idle.withholds(title: "a", artist: "b")],
                    [true, true, true, true, false, false, false, true, false], "ytm-rs 遥控: 没连上时读不到、写不成、不拦这一首")
        expectEqual(idle.reading(trackKey: "a|b", title: "a", artist: "b", playing: true, elapsed: 3, capturedAt: nil), .system,
                    "ytm-rs 遥控: 没连上时系统那份原样用")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ name: String) -> String { (try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        let client = src("LyrimuseCore/Local/MediaControlClient.swift")
        expectEqual(sourceHas(sourceBody("private static func rawSnapshot(", in: client),
                              "YtmRsRemote.shared.keepAlive(wanted: (players.contains(.auto) || players.contains(.ytmRs))\n"
                                  + "&& !NSRunningApplication.runningApplications(withBundleIdentifier: PlaybackPlayer.ytmRs.bundleIdentifier).isEmpty)"),
                    true, "ytm-rs 接线: 每拍维持连接,没选它、它没开时断开")
        expectEqual(sourceHas(sourceBody("private static func adaptedSnapshot(", in: client),
                              "if bundleID == PlaybackPlayer.ytmRs.bundleIdentifier { return ytmRsRemoteReading(mediaControl) }"), true,
                    "ytm-rs 接线: 主路按遥控接口补")
        let probed = sourceBody("private static func ytmRsProbedSnapshot(", in: client)
        expectEqual(sourceHas(probed, "else { return ytmRsRemoteReading(probed, now: now) }")
                        && sourceHas(probed, "return ytmRsRemoteReading(snapshot, now: now)"), true, "ytm-rs 接线: 焦点被占时单问那份同样补")
        let reading = sourceBody("private static func ytmRsRemoteReading(", in: client)
        expectEqual(sourceHas(reading, "out = snapshot.withLXMusicClock(position: position, playing: true, rate: 1, waiting: true)")
                        && sourceHas(reading, "out = snapshot.withPlayerClock(position, capturedAt: now)")
                        && sourceHas(reading, "elapsed: snapshot.elapsedTime, capturedAt: snapshot.capturedAt, now: now)"), true,
                    "ytm-rs 接线: 加载中标成等着出声,开播时刻对不上换成它的表;系统那份的开播时刻按读到的时刻倒推")
        expectEqual(sourceHas(sourceBody("private static func playerContentNotMusic(", in: client),
                              "|| (bundleID == PlaybackPlayer.ytmRs.bundleIdentifier\n&& YtmRsRemote.shared.withholds(title: snapshot.title, artist: snapshot.artist))"),
                    true, "ytm-rs 接线: 播客单集过「不是音乐」那道公共闸(主路和两条回退都过)")
        let remote = src("LyrimuseCore/Local/YtmRsRemote.swift")
        expectEqual(sourceHas(sourceBody("public func keepAlive(", in: remote), "SourceKnockout.isOut(.ytmRsRemote)"), true,
                    "ytm-rs 接线: 拔腿开关断开连接")
        expectEqual(sourceHas(sourceBody("public func setPlaybackMode(", in: remote), "modeGate.lock()\n        defer { modeGate.unlock() }\n        guard let frame = frame()"), true,
                    "ytm-rs 接线: 换模式排队,读帧在排到之后")
        expectEqual(sourceHas(sourceBody("public func withholds(", in: remote), "return verdict != .notPodcast"), true,
                    "ytm-rs 接线: 播客单集和还没问出结论的都不报")
        let source = src("LyrimuseCore/Local/LocalPlaybackSource.swift")
        expectEqual(sourceHas(source, "case PlaybackPlayer.ytmRs.bundleIdentifier: return YtmRsRemote.shared.videoID(forTrackKey: trackKey)"), true,
                    "ytm-rs 接线: videoId 写进播放状态带给引擎")
        expectEqual(sourceHas(source, "YtmRsRemote.shared.setEventHandler { [weak self] event in"), true, "ytm-rs 接线: 帧里的变化叫播放源补查")
        expectEqual(sourceHas(source, "case .trackChanged, .rateChanged:"), true, "ytm-rs 接线: 量出来的速度变了也补查")
        expectEqual(sourceHas(reading, "out = snapshot.withPlayerClock(position, capturedAt: now, rate: rate)"), true,
                    "ytm-rs 接线: 量出来的速度跟位置一起交给下游")
        expectEqual(sourceHas(remote, "systemAt: elapsed == nil ? nil : capturedAt?.timeIntervalSince1970")
                        && sourceHas(remote, "return event ?? (tempo.rate != rate ? .rateChanged : nil)")
                        && sourceHas(remote, #"if let rate = clock.tempo.rate { out["tempoRate"] = rate }"#), true,
                    "ytm-rs 接线: 系统那份锚点的时刻交给读数;速度变了发事件;debug/state 带量出来的速度")
        let controller = src("LyrimuseCore/Local/MusicPlaybackController.swift")
        for call in ["case .ytmRs: return YtmRsRemote.shared.liked()", "return YtmRsRemote.shared.setLiked(value)",
                     "return YtmRsRemote.shared.playbackMode()", "return YtmRsRemote.shared.setPlaybackMode(mode)",
                     "return YtmRsRemote.shared.volume()", "return YtmRsRemote.shared.setVolume(v)",
                     "mode: YtmRsRemote.shared.playbackMode(), volume: YtmRsRemote.shared.volume())"] {
            expectEqual(sourceHas(controller, call), true, "ytm-rs 接线: 播放控制分派 \(call)")
        }
        expectEqual(sourceHas(src("lyrimuse/Settings/DebugDeepLinks.swift"), #""ytmRsRemote": YtmRsRemote.shared.debugState,"#), true,
                    "ytm-rs 接线: debug/state 带遥控接口的状态")
        let settings = src("lyrimuse/SettingsView.swift")
        expectEqual(sourceHas(sourceBody("private func refreshYtmRsRemote()", in: settings), "let link = YtmRsRemote.shared.link()"), true, "ytm-rs 接线: 设置页那一行读连接状态")
    }

    // 设置页分「没开」和「开了连不上」只看 ytm-rs 配置里的那一位,值是带引号的字符串。
    expectEqual([YtmRsRemote.enabled(inSettings: #"{"remote_enabled": "1", "discord_enabled": "0"}"#),
                 YtmRsRemote.enabled(inSettings: #"{"remote_enabled": "0", "discord_enabled": "1"}"#),
                 YtmRsRemote.enabled(inSettings: #"{"discord_enabled": "1"}"#),
                 YtmRsRemote.enabled(inSettings: nil)],
                [true, false, false, false], "ytm-rs 遥控: 配置里 remote_enabled 为 1 才算开了")
}
