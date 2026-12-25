import Foundation
import LyrimuseCore

private typealias R = YtmRsRemote
private typealias T = YtmRsRemote.Tempo

private extension YtmRsRemote.Reading {
    /// 是按速度算的读数,位置差不到 1e-6、速度一样。
    func tempoNear(position: Double, rate: Double) -> Bool {
        guard case .tempo(let p, let r) = self else { return false }
        return abs(p - position) < 1e-6 && r == rate
    }
}

/// 0.5.0 起窗口看不见时的一段合成播放:它一秒才看一次位置、收到命令当场再看一次,位置本身 0.1 秒更新一次;这边照 `askAt` 问、照
/// `overdueAt` 查逾期,每 0.05 秒读一次。先按 `from` 倍放 `turn` 秒,再按 `to` 倍放 40 秒。
private struct YtmTickRun {
    var clock = YtmRsRemote.Clock()
    /// 调速之后读数比真值差的(排好序);最后 10 秒落后最多的。
    var offs: [Double] = []
    var settledLag = Double.infinity
    /// 真是 1 倍时按速度算的读数有几拍;逾期了几回;问了几次。
    var falseTempo = 0
    var expirations = 0
    var asks = 0
    /// 调速后多久读数按的速度头一回跟新速度差不到一档。
    var foundAfter: Double?

    var lead: Double { offs.last ?? .infinity }
    var lag: Double { offs.first ?? -.infinity }
    var middle: Double { offs.isEmpty ? .infinity : offs[offs.count / 2] }

    init(from: Double, to: Double, turn: Double = 20, hidden: Bool, answer: ClosedRange<Double> = 0.01...0.06, asking: Bool = true, seed: UInt64) {
        var state = seed &* 7919 &+ 13
        func random(_ range: ClosedRange<Double>) -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return range.lowerBound + (range.upperBound - range.lowerBound) * Double(state >> 40) / Double(1 << 24)
        }
        _ = random(0...1)
        let base = 60 + random(0...0.99), phase = random(0...0.1), end = turn + 40
        func truth(_ t: Double) -> Double { t <= turn ? base + from * t : base + from * turn + to * (t - turn) }
        func shown(_ t: Double) -> Double { truth(max(0, ((t - phase) / 0.1).rounded(.down) * 0.1 + phase)) }
        func frame(_ position: Double, playing: Bool = true) -> R.Frame { R.Frame(title: "Tick", artist: "Test", playing: playing, position: position, ticks: true) }
        let song = frame(0).song
        var clock = R.Clock()
        _ = clock.handle(frame(base.rounded(.down), playing: false), at: -5)
        var anchor = (start: -base, at: 0.0), looks = 0.0, pushed = -1.0, answers: [Double] = [], due: Double?, read = 0.0
        func plan(_ now: Double, after floor: Double) {
            let next = [asking ? clock.askAt : nil, clock.overdueAt.map { $0 + R.overdueMarginSecs }].compactMap { $0 }.filter { $0 > floor }.min()
            due = next.map { max($0, now) + random(0...0.01) }
        }
        while true {
            let t = min(looks, answers.min() ?? .infinity, due ?? .infinity, read)
            if t > end { break }
            if t == read {
                read += 0.05
                let reading = clock.reading(song: song, systemPlaying: true, systemStart: anchor.start, systemAt: anchor.at, now: t)
                let position: Double, rate: Double
                switch reading {
                case .system: (position, rate) = (t - anchor.start, 1)
                case .waiting(let p), .clock(let p): (position, rate) = (p, 1)
                case .tempo(let p, let r): (position, rate) = (p, r)
                }
                if (t < turn ? from : to) == 1, t < turn || from == 1, clock.tempo.offUnit { falseTempo += 1 }
                guard t >= turn else { continue }
                offs.append(position - truth(t))
                if t > end - 10 { settledLag = min(settledLag, position - truth(t)) }
                if foundAfter == nil, clock.tempo.offUnit ? clock.tempo.rate != nil && abs(rate - to) < 0.051 : to == 1 { foundAfter = t - turn }
            } else if t == due {
                due = nil
                if clock.expire(at: t) != nil {
                    expirations += 1
                } else if asking, let ask = clock.askAt, t >= ask {
                    clock.asked(at: t)
                    asks += 1
                    answers.append(t + random(answer))
                }
                plan(t, after: t)
            } else {
                answers.removeAll { $0 <= t }
                looks = t + (hidden ? 1 + random(0...0.07) : 0.1)
                if abs(shown(t) - (t - anchor.start)) > 1 { anchor = (t - shown(t), t) }
                let position = shown(t).rounded(.down)
                guard position != pushed else { continue }
                pushed = position
                _ = clock.handle(frame(position), at: t)
                plan(t, after: 0)
            }
        }
        self.clock = clock
        offs.sort()
    }
}

/// 一段中途调速的合成播放跑下来的结果。
private struct YtmShift {
    var clock = YtmRsRemote.Clock()
    var events: [YtmRsRemote.Event] = []
    /// 调速之后读数比真值超前的最大值;其中头一回落到最慢一档之后的。
    var lead = -Double.infinity
    var leadOnceSlow = -Double.infinity
    /// 最后 5 秒读数比真值落后最多的。
    var settledLag = Double.infinity
    /// 调速后多久头一回落到最慢一档;之后读数用过的最快速度。
    var slowAfter: Double?
    var fastestOnceSlow = 0.0
    /// 调速之后逾期了几回。
    var expirations = 0
    /// 调速后多久读数用的速度头一回到新速度的 0.15 以内。
    var caughtUpAfter: Double?
    /// 确认回到 1 倍的那一格之后、下一格之前,上界算不算夹准。
    var settledOnReturn: Bool?
}

/// ytm-rs 遥控接口:帧解析、封面地址里的 videoId、按整秒帧夹开播时刻(加载中等着出声、系统那份晚了 / 早了改用它的表、
/// 暂停停在哪、另起一段与拖进度)、倍速(按进格的节奏量速度、不超前、迟到 / 跳转 / 系统锚点护栏;调慢时下一格逾期落到
/// 最慢一档、步速只往慢里取、回到 1 倍重夹上界)、模式换算与命令、名单与接线契约。
/// 帧时刻照真机录到的(取 1796886000 以后的秒;倍速那段取 1796904000 以后的秒)。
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
        var heldLate = c
        _ = heldLate.handle(at(dream, 23, playing: false), at: 958)
        expectEqual(heldLate.heldPosition, 24, "ytm-rs 遥控: 暂停帧来得晚,停的位置不越过下一个整秒")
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
        expectEqual(feed(&slow, 11...30, rate: 0.75, zero: 100), [Double?](repeating: nil, count: 7) + [Double?](repeating: 0.75, count: 13),
                    "ytm-rs 倍速: 0.75 倍从晚出的那一格起攒够 6 格量得出")
        expectEqual(events, [.rateChanged, .rateChanged, .rateChanged], "ytm-rs 倍速: 读数用的速度每变一回发一次事件(落到最慢一档、有了步速、量出来)")
        let slowNow = arrival(30, rate: 0.75, zero: 100) + 0.5
        expectEqual([settled(off(slow, now: slowNow, rate: 0.75, zero: 100)), read(slow, slowNow) == .tempo(position: position(read(slow, slowNow)) ?? 0, rate: 0.75)],
                    [true, true], "ytm-rs 倍速: 0.75 倍的位置和速度都按量出来的算")

        var half = R.Clock()
        start(&half, from: 10, rate: 0.5, zero: 500)
        let halfRates = feed(&half, 11...24, rate: 0.5, zero: 500)
        expectEqual([Array(halfRates.prefix(6)) == unmeasured + [nil], Set(halfRates.dropFirst(6)) == [0.5]], [true, true], "ytm-rs 倍速: 最慢的 0.5 倍 12 秒窗口里也攒得够格数")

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
        expectEqual([afterLate.rate == nil, afterLate.effective == 0.5, afterLate.steps.count == 1, hiccup.tempo.steps.isEmpty, events == [.rateChanged],
                     read(hiccup, arrival(28, rate: 1.5, zero: 400) + 0.1).tempoNear(position: 28.05, rate: 0.5)], [true, true, true, true, true, true],
                    "ytm-rs 倍速: 最新一格迟到就落到最慢一档;紧跟着来得太快的一格从头量,还按最慢一档")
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
                     read(fast, lastFast + 1 / 1.5 + 0.26).tempoNear(position: 26 + 0.5 * (1 / 1.5 + 0.26), rate: 0.5)], [true, true, true],
                    "ytm-rs 倍速: 位置不越过下一格;下一格过了该到的时刻 0.25 秒没来就从最近一帧起按最慢一档走")
        var slowed = fast
        events = []
        var slowedRates: [Double?] = [], slowedPaces: [Double?] = []
        for p in 27...50 {
            if let e = slowed.handle(at(song, Double(p)), at: 400 + 26 / 1.5 + Double(p - 26) + late[p % late.count]) { events.append(e) }
            slowedRates.append(slowed.tempo.rate)
            slowedPaces.append(slowed.tempo.effective)
        }
        expectEqual([slowedRates.allSatisfy { $0 == nil }, slowedPaces.first == 0.5, slowedPaces.compactMap { $0 }.max().map { $0 <= 1 } == true,
                     slowedPaces.last == .some(nil), slowed.tempo.offUnit, events.allSatisfy { $0 == .rateChanged }], [true, true, true, true, false, true],
                    "ytm-rs 倍速: 调回 1 倍头一格就落到最慢一档,步速不超过 1,够 6 格回到 1 倍(\(slowedPaces))")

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
        let truth = 1.5 * (now - 400), free = position(read(fast, now)) ?? 0
        /// 系统那份锚点在 `at`、位置比真值少 `short` 秒时,读数是不是 1.5 倍、位置在 `expected`。
        func withAnchor(short: Double, at: Double, stamped: Bool = true, gives expected: Double) -> Bool {
            let position = 1.5 * (at - 400) - short
            return fast.reading(song: song.song, systemPlaying: true, systemStart: at - position, systemAt: stamped ? at : nil, now: now)
                .tempoNear(position: expected, rate: 1.5)
        }
        let firstStep = fast.tempo.steps.first?.at ?? 0
        expectEqual([near(free, truth - 0.03), withAnchor(short: 0, at: now - 1, gives: free), withAnchor(short: 0.3, at: now - 1, gives: free),
                     withAnchor(short: -2, at: now - 1, gives: free), withAnchor(short: 0.4, at: now - 1, gives: truth - 0.4),
                     withAnchor(short: 0.5, at: now - 1, gives: truth - 0.5), withAnchor(short: 0.9, at: now - 1, gives: 26)],
                    [true, true, true, true, true, true, true],
                    "ytm-rs 倍速: 按速度算的位置比系统那份锚点推过来的超前过 0.3 秒,这一拍取它那份、不低于最近一帧的整秒;落后不管")
        expectEqual([withAnchor(short: 0.5, at: now - 1, stamped: false, gives: free), withAnchor(short: 0.5, at: firstStep - 0.5, gives: free),
                     withAnchor(short: 0.5, at: now + 1, gives: free)],
                    [true, true, true], "ytm-rs 倍速: 不知道时刻、早于量速度那几格、晚于此刻的锚点不拿来比")
        // 接线那一层交的是系统原始锚点(位置、发出的时刻);拿读的那一刻和按 1 倍推到那一刻的位置顶替,1 倍外推值会被当成
        // 刚发的锚点,比按速度算的落后过 0.3 秒就被拽回(焦点被占时单问那条路原来就是这样)。
        let oneX = 1.5 * (now - 1 - 400) + 1
        expectEqual([fast.reading(song: song.song, systemPlaying: true, systemStart: now - 1 - (oneX - 1), systemAt: now - 1, now: now)
                        .tempoNear(position: free, rate: 1.5),
                     fast.reading(song: song.song, systemPlaying: true, systemStart: now - oneX, systemAt: now, now: now)
                        .tempoNear(position: free, rate: 1.5)],
                    [true, false], "ytm-rs 倍速: 按原始锚点倒推不拽回;按 1 倍外推到此刻、当成此刻发的会被拽回")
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
    }

    // ---- 倍速:调速。比读数在用的速度慢了(下一格逾期、一格晚出、累计晚出)就落到最慢一档,只从那之后的格重新量 ----
    do {
        let song = R.Frame(title: "Shift", artist: "Test", playing: false, position: 0)
        let late: [Double] = [0.02, 0.11, 0.05, 0.14, 0.0, 0.08, 0.13, 0.03]
        let zero = 1000.0
        /// 从 0 秒起按 `from` 倍放,墙钟 `switchAt` 秒时改成 `to` 倍,放到 `end` 秒。每过一个整秒到一帧(晚到一点);
        /// 过了 `overdueAt` 加余量还没有帧就 `expire`(类里那只定时器做的事);每 0.05 秒读一次。
        func shift(from: Double, to: Double, switchAt: Double = 30.3, end: Double = 60) -> YtmShift {
            let turn = from * switchAt
            func truth(_ t: Double) -> Double { t <= switchAt ? from * t : turn + to * (t - switchAt) }
            func arrival(_ p: Int) -> Double {
                let crossed = Double(p) <= turn ? Double(p) / from : switchAt + (Double(p) - turn) / to
                return crossed + late[p % late.count]
            }
            var out = YtmShift()
            _ = out.clock.handle(at(song, 0, playing: false), at: zero - 5)
            _ = out.clock.handle(at(song, 0), at: zero)
            func expireIfDue(by t: Double) {
                guard let due = out.clock.overdueAt, due + R.overdueMarginSecs <= zero + t,
                      let event = out.clock.expire(at: due + R.overdueMarginSecs) else { return }
                out.events.append(event)
                if t > switchAt { out.expirations += 1 }
            }
            var next = 1
            for tick in 1...Int(end / 0.05) {
                let t = Double(tick) * 0.05
                while arrival(next) <= t {
                    expireIfDue(by: arrival(next))
                    if let event = out.clock.handle(at(song, Double(next)), at: zero + arrival(next)) { out.events.append(event) }
                    next += 1
                }
                expireIfDue(by: t)
                guard t > switchAt else { continue }
                if out.slowAfter == nil, out.clock.tempo.effective == T.grid[0] { out.slowAfter = t - switchAt }
                if out.caughtUpAfter == nil, (out.clock.tempo.effective ?? 1) >= to - 0.151 { out.caughtUpAfter = t - switchAt }
                if out.settledOnReturn == nil, out.clock.unitSince != nil { out.settledOnReturn = out.clock.settled }
                let reading = out.clock.reading(song: song.song, systemPlaying: true, systemStart: nil, now: zero + t)
                guard let p = position(reading) else { continue }
                let off = p - truth(t)
                out.lead = max(out.lead, off)
                if t > end - 5 { out.settledLag = min(out.settledLag, off) }
                guard out.slowAfter != nil else { continue }
                out.leadOnceSlow = max(out.leadOnceSlow, off)
                if case .tempo(_, let rate) = reading { out.fastestOnceSlow = max(out.fastestOnceSlow, rate) } else { out.fastestOnceSlow = max(out.fastestOnceSlow, 1) }
            }
            return out
        }
        // 调慢:落到最慢一档之前的那一小段读数还按旧速度走(不越过下一格),之后不超前、步速不高过真值。
        let slowdowns: [(from: Double, to: Double, within: Double)] = [(1.5, 0.75, 1.2), (1, 0.75, 2.2), (2, 1, 1), (1, 0.5, 1.6), (2, 0.5, 1), (1.5, 1, 1.2),
                                                                      (0.75, 0.5, 2.2), (1, 0.9, 4.2), (1, 0.95, 6.5)]
        for (from, to, within) in slowdowns {
            for switchAt in [30.02, 30.3, 30.62] {
                let run = shift(from: from, to: to, switchAt: switchAt)
                expectEqual([run.slowAfter.map { $0 <= within } ?? false, run.leadOnceSlow <= 1e-9, run.fastestOnceSlow <= to + 1e-9, run.lead < 1,
                             run.settledLag > -0.25, run.events.allSatisfy { $0 == .rateChanged }], [true, true, true, true, true, true],
                            "ytm-rs 调速: \(from)→\(to)(第 \(switchAt) 秒)落到最慢一档之后不超前、步速不高过真值(\(run.slowAfter ?? -1) 秒后落下,之前最多超前 \(run.lead),之后 \(run.leadOnceSlow),步速最快 \(run.fastestOnceSlow),量准后落后 \(run.settledLag))")
                if to == 1 {
                    expectEqual([run.clock.tempo.offUnit, run.clock.tempo.effective == nil && run.clock.tempo.pace == nil, run.clock.unitSince != nil, run.settledOnReturn ?? false],
                                [false, true, true, true],
                                "ytm-rs 调速: \(from)→1(第 \(switchAt) 秒)够 6 格对得上 1 倍就回到 1 倍")
                } else {
                    expectEqual(run.clock.tempo.rate, to, "ytm-rs 调速: \(from)→\(to)(第 \(switchAt) 秒)最后量准")
                }
            }
        }
        // 调快、不变:全程不超前;没有走慢的迹象不逾期。
        for (from, to) in [(0.75, 1.5), (1.0, 2.0), (0.75, 1.0), (0.5, 2.0), (1.0, 1.0), (1.5, 1.5), (0.75, 0.75), (2.0, 2.0)] {
            let run = shift(from: from, to: to)
            expectEqual([run.lead <= 1e-9, run.expirations, run.settledLag > -0.4, run.caughtUpAfter.map { $0 <= 8 } ?? false] as [AnyHashable], [true, 0, true, true],
                        "ytm-rs 调速: \(from)→\(to) 全程不超前、不逾期,8 秒内跟上(最多 \(run.lead),量准后落后 \(run.settledLag),\(run.caughtUpAfter ?? -1) 秒跟上)")
        }
        let plain = shift(from: 1, to: 1)
        expectEqual([plain.events.isEmpty, plain.clock.tempo.offUnit, plain.clock.unitSince == nil], [true, false, true], "ytm-rs 调速: 1 倍匀速放不进变速上下文、不发事件")

        // 回到 1 倍:上界重夹到那一段上;系统那份锚点只认这一段里发的。
        let back = shift(from: 2, to: 1).clock
        let known = back.startBound ?? 0, since = back.unitSince ?? 0
        func adopted(systemAt: Double?) -> Bool {
            back.reading(song: song.song, systemPlaying: true, systemStart: known, systemAt: systemAt, now: zero + 60) == .system
        }
        expectEqual([known >= zero + 30.3 - 60.6 && known < zero + 30.3 - 60.6 + 0.15, back.settled, adopted(systemAt: since - 0.01), adopted(systemAt: since),
                     adopted(systemAt: nil)], [true, true, false, true, false],
                    "ytm-rs 调速: 回到 1 倍时上界重夹、算夹准;变速时发的、不知道时刻的系统锚点不采信,之后发的采信")
        var left = back, sought = back, swapped = back
        _ = left.handle(at(song, back.lastPosition, playing: false), at: back.lastAt + 0.2)
        _ = sought.handle(at(song, 5), at: back.lastAt + 0.2)
        _ = swapped.handle(at(take, 0), at: back.lastAt + 0.2)
        expectEqual([left.unitSince, sought.unitSince, swapped.unitSince], [nil, nil, nil], "ytm-rs 调速: 暂停、拖进度、换歌另起一段,系统锚点照常比")

        // 隔一帧才到一帧(每格走两秒)时,回到 1 倍那一格同样算夹准。
        var sparse = R.Clock()
        _ = sparse.handle(at(song, 0, playing: false), at: 695)
        _ = sparse.handle(at(song, 0), at: 700)
        for p in 1...12 { _ = sparse.handle(at(song, Double(p)), at: 700 + Double(p) / 2) }
        let fastRate = sparse.tempo.rate ?? 0
        let loose = [fastRate >= 1.9, sparse.settled]
        var sparseSteps = 0
        while sparse.unitSince == nil, sparseSteps < 9 {
            sparseSteps += 1
            _ = sparse.handle(at(song, 12 + Double(2 * sparseSteps)), at: 706 + Double(2 * sparseSteps))
        }
        expectEqual(loose + [sparse.tempo.offUnit, sparse.settled, sparse.unitSince != nil], [true, false, false, true, true],
                    "ytm-rs 调速: 2 倍时上界不算夹准;回到 1 倍的那一格(这里隔一帧才到一帧,\(sparseSteps) 格;之前量出 \(fastRate))重夹并算夹准")

        // 0.4.x 窗口看不见时每 0.25 秒看一次位置:头一格准、之后每格都晚出 0.30 秒,不当走慢;真调速照样认得出。
        func polled(_ rate: Double) -> (kinds: Set<Bool>, clock: R.Clock) {
            var clock = R.Clock(), kinds: Set<Bool> = []
            _ = clock.handle(at(song, 0, playing: false), at: 95)
            _ = clock.handle(at(song, 0), at: 100)
            for p in 1...24 {
                let now = 100 + Double(p) / rate + (rate == 1 && p < 3 ? 0.02 : 0.30)
                if let due = clock.overdueAt, due + R.overdueMarginSecs < now { _ = clock.expire(at: due + R.overdueMarginSecs) }
                _ = clock.handle(at(song, Double(p)), at: now)
                kinds.insert(clock.tempo.offUnit)
            }
            return (kinds, clock)
        }
        let lateUnit = polled(1), lateSlow = polled(0.75), lateFast = polled(1.5)
        expectEqual([lateUnit.kinds == [false], lateUnit.clock.startBound.map { near($0, 100) }, lateSlow.clock.tempo.rate == 0.75, lateFast.clock.tempo.rate == 1.5],
                    [true, true, true, true],
                    "ytm-rs 逾期: 帧稳定晚出 0.30 秒不当走慢;0.75、1.5 倍照样量得出(\(lateSlow.clock.tempo.rate ?? -1)、\(lateFast.clock.tempo.rate ?? -1))")

        // 逾期的时刻:当它是 1 倍时按上界算。
        var unit = R.Clock()
        _ = unit.handle(at(song, 0, playing: false), at: 95)
        _ = unit.handle(at(song, 0), at: 100)
        for p in 1...8 { _ = unit.handle(at(song, Double(p)), at: 100 + Double(p) + late[p % late.count]) }
        var early = unit, due = unit, stale = unit, held = unit
        expectEqual([unit.overdueAt.map { near($0, 109.35) }, early.expire(at: 109.349) == nil, early == unit, due.expire(at: 109.351) == .rateChanged],
                    [true, true, true, true], "ytm-rs 逾期: 1 倍时下一帧过了上界推出来的时刻 0.35 秒算逾期,没到不动")
        expectEqual([due.tempo.offUnit, due.tempo.effective == 0.5, due.tempo.rate == nil, due.tempo.steps.isEmpty, due.overdueAt == nil, due.expire(at: 110) == nil],
                    [true, true, true, true, true, true], "ytm-rs 逾期: 逾期后进变速上下文、落到最慢一档、攒下的格清掉,不再逾期")
        func read(_ c: R.Clock, _ now: Double) -> R.Reading { c.reading(song: song.song, systemPlaying: true, systemStart: nil, now: now) }
        expectEqual([position(read(unit, 109.3)).map { near($0, 9.3) } == true, read(due, 109.3).tempoNear(position: 8 + 0.5 * (109.3 - 108.02), rate: 0.5),
                     read(due, 111.4).tempoNear(position: 9, rate: 0.5)], [true, true, true],
                    "ytm-rs 逾期: 逾期后读数从最近一帧的整秒起按最慢一档走,不越过下一个整秒")
        _ = held.handle(at(song, 8, playing: false), at: 108.5)
        expectEqual([stale.expire(at: 108.02 + R.Clock.staleSecs + 0.01) == nil, stale == unit, held.overdueAt == nil, held.expire(at: 110) == nil],
                    [true, true, true, true], "ytm-rs 逾期: 帧断了太久(这块表不用了)、没在放的不算逾期")
        // 逾期之后照 1 倍来的格:两格起有步速(对得上的最慢一档),够 6 格对得上 1 倍才回到 1 倍。
        var paces: [Double?] = [], dues: [Double?] = []
        for p in 9...14 {
            _ = due.handle(at(song, Double(p)), at: 100.9 + Double(p) + late[p % late.count])
            paces.append(due.tempo.effective)
            dues.append(due.overdueAt.map { ($0 - due.lastAt) })
        }
        expectEqual(paces, [0.5, 0.85, 0.85, 0.85, 0.85, nil], "ytm-rs 逾期: 之后的格两格起有步速、只往慢里取,够 6 格回到 1 倍")
        expectEqual([dues[0] == nil, dues[1].map { near($0, 1 / 0.85 + 0.25) }, dues[5].map { $0 > 1.1 && $0 < 1.26 }], [true, true, true],
                    "ytm-rs 逾期: 只有步速时下一格从最近一帧起按步速算;最慢一档不逾期;回到 1 倍按上界")
        expectEqual([due.startBound.map { near($0, 100.9, 0.15) }, due.unitSince.map { near($0, 109.9 + late[9 % late.count]) }], [true, true],
                    "ytm-rs 逾期: 回到 1 倍时上界夹到逾期之后那一段上")

        // 量出速度的:下一格按那条线算。
        var fast = R.Clock()
        _ = fast.handle(at(song, 0, playing: false), at: 395)
        _ = fast.handle(at(song, 0), at: 400)
        for p in 1...26 { _ = fast.handle(at(song, Double(p)), at: 400 + Double(p) / 1.5 + late[p % late.count]) }
        let line = fast.tempo.start + 27 / 1.5 + T.jitter
        var notYet = fast, lapsed = fast
        expectEqual([fast.tempo.rate == 1.5, fast.overdueAt.map { near($0, line) }, notYet.expire(at: line - 0.001) == nil, lapsed.expire(at: line) == .rateChanged,
                     lapsed.tempo.effective == 0.5, lapsed.tempo.steps.isEmpty, lapsed.tempo.rate == nil, lapsed.overdueAt == nil],
                    [true, true, true, true, true, true, true, true],
                    "ytm-rs 逾期: 量出速度的,下一格过了那条线该到的时刻 0.25 秒算逾期")
        // 暂停停在按速度算的位置上;恢复、换歌带着步速。
        var paused = fast
        let pausedAt = fast.lastAt + 0.3
        let paced = position(read(fast, pausedAt)) ?? 0
        _ = paused.handle(at(song, 26, playing: false), at: pausedAt)
        var pausedLate = fast, pausedAhead = fast
        _ = pausedLate.handle(at(song, 26, playing: false), at: fast.lastAt + 3)
        _ = pausedAhead.handle(at(song, 27, playing: false), at: pausedAt)
        expectEqual([near(paced, 26.495), near(paused.heldPosition, paced), near(pausedLate.heldPosition, 27), near(pausedAhead.heldPosition, 27)],
                    [true, true, true, true], "ytm-rs 调速: 暂停停在按速度算的位置,夹在暂停那一帧的整秒和下一个整秒之间(\(paced) \(paused.heldPosition))")
        var resumed = paused
        _ = resumed.handle(at(song, 26), at: pausedAt + 5)
        var swapped2 = fast
        _ = swapped2.handle(at(take, 0), at: pausedAt)
        expectEqual([paused.tempo.offUnit, paused.tempo.effective == 1.5, paused.tempo.rate == nil, resumed.tempo.effective == 1.5, swapped2.tempo.effective == 1.5],
                    [true, true, true, true, true], "ytm-rs 调速: 暂停、换歌不出变速上下文,步速带过去")
        expectEqual([read(resumed, pausedAt + 5.2).tempoNear(position: 26.3, rate: 1.5), read(resumed, pausedAt + 5.9).tempoNear(position: 27, rate: 1.5),
                     read(resumed, pausedAt + 5 + 1 / 1.5 + 0.26).tempoNear(position: 26 + 0.5 * (1 / 1.5 + 0.26), rate: 0.5),
                     resumed.overdueAt.map { near($0, pausedAt + 5 + 1 / 1.5 + T.jitter) } == true], [true, true, true, true],
                    "ytm-rs 调速: 恢复后从那一帧的整秒起按带过来的步速走,不越过下一个整秒;下一格逾期按最慢一档")
    }

    // ---- 倍速:走慢了的迹象、步速 ----
    do {
        func tempo(_ steps: [(at: Double, position: Double)]) -> T {
            var out = T()
            for step in steps { out.observe(position: step.position, at: step.at) }
            return out
        }
        let onTime = tempo([(0, 0), (1, 1), (2, 2), (3.34, 3)]), overGrace = tempo([(0, 0), (1, 1), (2, 2), (3.36, 3)])
        // 知道位置在哪一刻还没到的,不多容那 0.1 秒。
        var lateStep = tempo([(0, 0), (1, 1), (2, 2)])
        lateStep.observe(position: 3, at: 3.26, after: 3.16)
        expectEqual([overGrace.offUnit, overGrace.effective == 0.5, overGrace.steps.count == 1], [true, true, true],
                    "ytm-rs 步速: 帧准时的版本,1 倍时一格晚出 0.35 秒以上才进变速上下文")
        expectEqual([onTime.offUnit, onTime.steps.count == 3, lateStep.offUnit, lateStep.effective == 0.5, lateStep.steps.count == 1],
                    [false, true, true, true, true], "ytm-rs 步速: 1 倍时一格晚出就进变速上下文、落到最慢一档,只留这一格(不知道何时没到的容 0.35 秒,知道的 0.25 秒)")
        var creep = T()
        var crept: [Int] = []
        for p in 0...7 {
            creep.observe(position: Double(p), at: Double(p) * 1.08)
            if creep.offUnit { crept.append(p) }
        }
        expectEqual(crept, [6, 7], "ytm-rs 步速: 每格只晚 0.08 秒,累计比窗口里最早的晚出 0.35 秒也算走慢了")
        func lagging(_ newest: Double) -> Bool { T.lags([T.Step(at: 0.2, position: 0), T.Step(at: 1, position: 1), T.Step(at: newest, position: 2)], rate: 1) }
        expectEqual([lagging(2.24), lagging(2.26)], [false, true], "ytm-rs 步速: 累计晚出跟窗口里折回最早的那一格比,不是跟头一格比")
        var measured = T()
        for p in 1...19 { measured.observe(position: Double(p), at: 50 + Double(p) / 1.5) }
        let last = 50 + 19 / 1.5
        var within = measured, beyond = measured, jumped = measured, kept = measured
        within.observe(position: 20, at: last + 1 / 1.5 + 0.24)
        beyond.observe(position: 20, at: last + 1 / 1.5 + 0.26)
        jumped.observe(position: 30, at: last + 0.5)
        kept.reset()
        expectEqual([measured.rate, within.rate, beyond.rate, beyond.effective, jumped.rate, jumped.effective, kept.rate, kept.effective],
                    [1.5, 1.5, nil, 0.5, nil, 1.5, nil, 1.5], "ytm-rs 步速: 量出速度后一格比按它该到的晚出 0.25 秒就落到最慢一档;跳转、暂停只清格,速度留作步速")
        expectEqual([beyond.steps.count, jumped.steps.count, kept.steps.count, beyond.offUnit ? 1 : 0, kept.offUnit ? 1 : 0], [1, 0, 0, 1, 1],
                    "ytm-rs 步速: 落到最慢一档只留证据那一格;跳转、暂停不出变速上下文")
        var plainReset = tempo([(0, 0), (1, 1), (2, 2)])
        plainReset.reset()
        expectEqual([plainReset.offUnit, plainReset.effective == nil], [false, true], "ytm-rs 步速: 1 倍时暂停不进变速上下文")
        // 步速只往慢里取:之前没有步速的不超过 1,有的不超过它;够 6 格才照量出来的。
        var capped = lateStep, lowered = lateStep
        var cappedPaces: [Double?] = [], loweredPaces: [Double?] = []
        for p in 4...9 {
            capped.observe(position: Double(p), at: 3.26 + Double(p - 3) * 0.5)
            cappedPaces.append(capped.effective)
        }
        lowered.observe(position: 4, at: 4.3)
        loweredPaces.append(lowered.effective)
        for p in 5...8 {
            lowered.observe(position: Double(p), at: 4.3 + Double(p - 4) * 0.5)
            loweredPaces.append(lowered.effective)
        }
        expectEqual(cappedPaces, [1, 1, 1, 1, 1.85, 1.85], "ytm-rs 步速: 之前没有步速的,不够 6 格时不超过 1 倍")
        expectEqual(loweredPaces, [0.8, 0.8, 0.8, 0.8, 0.8], "ytm-rs 步速: 有步速的只往慢里取(对不上时只留最近两格再取)")
        var paceKept = lowered, paceLost = lowered, half = lateStep
        paceKept.observe(position: 9, at: 6.3 + 1 / 0.8 + 0.24)
        paceLost.observe(position: 9, at: 6.3 + 1 / 0.8 + 0.26)
        half.observe(position: 4, at: 3.26 + 2)
        expectEqual([paceKept.effective.map { $0 > 0.5 }, paceLost.effective.map { $0 == 0.5 }, paceLost.steps.count == 1], [true, true, true],
                    "ytm-rs 步速: 一格比按临时步速该到的晚出 0.25 秒同样落到最慢一档、只留这一格(没晚出的 \(paceKept.effective ?? -1),晚出的 \(paceLost.effective ?? -1))")
        expectEqual([half.pace, half.overdueAt], [0.5, nil], "ytm-rs 步速: 临时步速已经是最慢一档时不设逾期时刻")
        expectEqual([measured.pace, capped.pace], [1.5, 1.85], "ytm-rs 步速: 量出速度时步速跟它相等")
        // 读数。
        expectEqual([measured.reading(at: last + 0.3).map { near($0.position, 19.45) && $0.rate == 1.5 },
                     measured.reading(at: last + 0.9).map { near($0.position, 20) && $0.rate == 1.5 },
                     measured.reading(at: last + 1 / 1.5 + 0.24).map { near($0.position, 20) && $0.rate == 1.5 },
                     measured.reading(at: last + 1 / 1.5 + 0.26).map { near($0.position, 19 + 0.5 * (1 / 1.5 + 0.26)) && $0.rate == 0.5 },
                     kept.reading(at: last + 5) == nil, T().reading(at: 0) == nil, onTime.reading(at: 3.5) == nil], [true, true, true, true, true, true, true],
                    "ytm-rs 步速: 读数按速度外推、不越过下一格;下一格逾期按最慢一档从最近一帧走;没有帧、当它是 1 倍时不给")
        expectEqual([lowered.reading(at: 6.3 + 0.5).map { near($0.position, 8.4) && $0.rate == 0.8 },
                     lowered.reading(at: 6.3 + 1 / 0.8 + 0.24).map { near($0.position, 9) && $0.rate == 0.8 },
                     lowered.reading(at: 6.3 + 1 / 0.8 + 0.26).map { near($0.position, 8 + 0.5 * (1 / 0.8 + 0.26)) && $0.rate == 0.5 },
                     lowered.overdueAt.map { near($0, 6.3 + 1 / 0.8 + 0.25) }, lateStep.overdueAt == nil], [true, true, true, true, true],
                    "ytm-rs 步速: 只有步速时读数从最近一帧的整秒起按步速走;下一格过了按步速该到的时刻 0.25 秒按最慢一档;最慢一档不逾期")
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

    // ---- 0.5.0 起窗口看不见时:帧晚近一秒,晚到不当走慢,到点没来先问 ----
    do {
        func frame(_ position: Double, playing: Bool = true, ticks: Bool = true) -> R.Frame {
            R.Frame(title: "Tick", artist: "Test", playing: playing, position: position, ticks: ticks)
        }
        func raw(_ extra: String) -> Bool? {
            R.frame(from: #"{"title":"a","artist":"b","playing":true,"position":1\#(extra)}"#)?.ticks
        }
        expectEqual([raw(""), raw(#","up_next":[]"#)], [false, true], "ytm-rs 帧: 带 up_next 的是 0.5.0 起的快照")

        // 实录:0.5.0 窗口被挡住,1 倍速放着跳到 90 秒,没有人问它。帧的到达时刻(减去 257 秒)和整秒位置;真开播时刻 -89.081。
        let recorded: [(at: Double, position: Double)] = [
            (0.935, 90), (1.984, 91), (3.022, 92), (4.021, 93), (5.029, 94), (6.041, 95), (7.567, 96), (8.146, 97), (9.163, 98), (10.894, 99),
            (11.357, 100), (12.325, 101), (13.331, 102), (14.322, 103), (15.342, 104), (16.357, 105), (17.358, 106), (18.372, 107), (19.396, 108),
            (20.391, 109), (21.380, 110), (22.423, 111), (22.943, 112)]
        func replay(ticks: Bool) -> (worst: Double, tempo: Int, late: Int) {
            var clock = R.Clock()
            _ = clock.handle(frame(29, ticks: ticks), at: 0.004)
            _ = clock.handle(frame(30, ticks: ticks), at: 0.918)
            var next = 0, out = (worst: 0.0, tempo: 0, late: 0)
            for tick in 19...458 {
                let t = Double(tick) * 0.05
                while next < recorded.count, recorded[next].at <= t {
                    _ = clock.handle(frame(recorded[next].position, ticks: ticks), at: recorded[next].at)
                    next += 1
                }
                if clock.expire(at: t) != nil { out.late += 1 }
                let position: Double
                switch clock.reading(song: frame(0).song, systemPlaying: true, systemStart: -89.066, systemAt: 0.934, now: t) {
                case .system: position = t + 89.066
                case .waiting(let p), .clock(let p): position = p
                case .tempo(let p, _): (position, out.tempo) = (p, out.tempo + 1)
                }
                out.worst = max(out.worst, abs(position - (t + 89.081)))
            }
            return out
        }
        let fixed = replay(ticks: true), before = replay(ticks: false)
        expectEqual([fixed.worst < 0.05, fixed.tempo == 0, fixed.late == 0, before.worst > 0.9, before.tempo > 100], [true, true, true, true, true],
                    "ytm-rs 晚到的帧: 0.5.0 看不见时的实录不当成走慢、一直贴着真值(最差 \(fixed.worst));按准时的帧算会落后(\(before))")

        // 1 倍:看不看得见、答得快慢、问不问,都不进变速上下文、不超前、不落后。
        for (hidden, answer, asking) in [(true, 0.01...0.06, true), (true, 0.02...0.2, true), (true, 0.01...0.06, false), (false, 0.01...0.06, true)] {
            for seed in 0..<8 as Range<UInt64> {
                let run = YtmTickRun(from: 1, to: 1, hidden: hidden, answer: answer, asking: asking, seed: seed)
                expectEqual([run.falseTempo, run.expirations], [0, 0], "ytm-rs 晚到的帧: 1 倍不当成走慢(看不见 \(hidden)、答 \(answer)、问 \(asking)、\(seed))")
                expectEqual([run.lead < 0.01, run.lag > -0.05, run.asks <= (!asking ? 0 : answer.upperBound > 0.1 ? 300 : 200)], [true, true, true],
                            "ytm-rs 晚到的帧: 1 倍贴着真值、问得不密(\(run.lag)~\(run.lead),60 秒问 \(run.asks) 次,看不见 \(hidden)、\(seed))")
            }
        }
        // 真调了速:看不看得见都认得出,超前不到一秒,量准后跟得住。
        let shifts: [(from: Double, to: Double, lead: Double, within: Double)] = [
            (1, 0.5, 0.9, 14), (1, 0.8, 0.65, 14), (1, 0.95, 0.6, 20), (1, 1.05, 0.05, 20), (1, 1.25, 0.05, 18), (1, 1.5, 0.05, 18), (1.5, 1, 0.6, 14)]
        for (from, to, lead, within) in shifts {
            for hidden in [true, false] {
                for seed in 0..<4 as Range<UInt64> {
                    let run = YtmTickRun(from: from, to: to, hidden: hidden, seed: seed)
                    expectEqual([run.foundAfter.map { $0 <= within } ?? false, run.lead < lead, run.middle > -0.3, run.middle < 0.1, run.settledLag > -0.8],
                                [true, true, true, true, true],
                                "ytm-rs 晚到的帧: \(from)→\(to) 认得出(看不见 \(hidden)、\(seed):\(run.foundAfter ?? -1) 秒,最多超前 \(run.lead),中位 \(run.middle),最后落后 \(run.settledLag))")
                }
            }
        }

        // 什么时候问:没夹准一路问,夹准了等下一格晚了再问,每 4 格提前问一次;准时的老版本、暂停、断了太久不问。
        func playing(_ last: Int, ticks: Bool = true) -> R.Clock {
            var clock = R.Clock()
            _ = clock.handle(frame(0, playing: false, ticks: ticks), at: 95)
            for p in 0...last { _ = clock.handle(frame(Double(p), ticks: ticks), at: 100 + Double(p)) }
            return clock
        }
        var pinned = playing(5)
        var times: [Double] = []
        while let ask = pinned.askAt, times.count < 8 {
            times.append(((ask - 106) * 1000).rounded() / 1000)
            pinned.asked(at: ask)
        }
        expectEqual(times, [0.05, 0.1, 0.15], "ytm-rs 问位置: 1 倍夹准时下一格晚了 0.05、0.1、0.15 秒各问一次")
        expectEqual([playing(4).askAt.map { near($0, 104.85) }, playing(5, ticks: false).askAt == nil], [true, true],
                    "ytm-rs 问位置: 每 4 格在下一格之前提前问一次;帧准时的版本不问")
        expectEqual([playing(5).overdueAt.map { near($0, 107.3) }, pinned.overdueAt.map { $0 > 106.25 && $0 < 106.45 }, playing(5, ticks: false).overdueAt.map { near($0, 106.35) }],
                    [true, true, true], "ytm-rs 问位置: 没问过的等满 1.3 秒才算逾期,问过两次没动的不用等;帧准时的版本 0.35 秒")
        var resumed = playing(5)
        _ = resumed.handle(frame(5, playing: false), at: 105.4)
        let paused = resumed.askAt
        _ = resumed.handle(frame(5), at: 200)
        let first = resumed.askAt
        for i in 1...4 { resumed.asked(at: 200 + Double(i) * 0.1) }
        let loose = resumed.loose
        _ = resumed.handle(frame(6), at: 200.45)
        expectEqual([paused == nil, first.map { near($0, 200.1) } ?? false, loose, resumed.loose, resumed.settled, resumed.startBound.map { near($0, 194.45) } ?? false],
                    [true, true, true, false, true, true], "ytm-rs 问位置: 暂停时不问;恢复后没夹准,隔 0.1 秒问到下一格来,那一格就夹准")
        var silent = playing(5)
        _ = silent.handle(frame(5, playing: false), at: 105.4)
        _ = silent.handle(frame(5), at: 200)
        silent.asked(at: 200 + R.Clock.staleSecs + 0.01)
        expectEqual(silent.askAt, nil, "ytm-rs 问位置: 断了太久不再问")

        // 逾期要该到之后问过两次、都过了应答的时间;应答多久按最近几格的来定,走慢了重新按最慢算。
        var patient = playing(5)
        patient.asked(at: 106.05)
        patient.asked(at: 106.1)
        let once = patient.overdueAt
        patient.asked(at: 106.15)
        expectEqual([once.map { near($0, 107.3) }, patient.overdueAt.map { near($0, 106.4) }], [true, true],
                    "ytm-rs 问位置: 刚到点那一次不算数,算数的两次都没动才逾期")
        var answered = playing(6)
        answered.asked(at: 107.05)
        _ = answered.handle(frame(7), at: 107.2)
        var slowed = playing(6)
        _ = slowed.expire(at: 108.4)
        _ = slowed.handle(frame(6), at: 108.41)
        expectEqual([playing(5).answerSecs, playing(6).answerSecs, answered.answerSecs, slowed.answerSecs].map { ($0 * 1000).rounded() / 1000 },
                    [0.25, 0.1, 0.2, 0.25], "ytm-rs 问位置: 应答时间先按最慢,准时来的按最快,问出来的多留 0.05 秒;认成走慢后回到最慢")
        expectEqual(answered.asks, [], "ytm-rs 问位置: 走到下一格,上一格问过的不留")

        // 一格的到达时刻知道到多大范围:看过没动的那一刻、按时自己来的、没问过的。
        var seen = playing(5)
        _ = seen.handle(frame(5), at: 105.9)
        _ = seen.handle(frame(6), at: 106.3)
        expectEqual([seen, playing(6)].map { $0.tempo.steps.last.map { ($0.slack * 1000).rounded() / 1000 } }, [0.48, 0.33],
                    "ytm-rs 晚到的帧: 中间看过没动的从那一刻算起;按 1 倍准时来的跟准时的帧一样看")
        var unsure = playing(5)
        _ = unsure.handle(frame(5, playing: false), at: 105.4)
        _ = unsure.handle(frame(5), at: 200)
        _ = unsure.handle(frame(6), at: 200.9)
        expectEqual([unsure.settled, unsure.loose], [false, true], "ytm-rs 晚到的帧: 恢复后没问过的那一格可能晚到 0.9 秒,不算夹准")
        var tardy = playing(6)
        let tardyEvent = tardy.handle(frame(7), at: 108.15)
        expectEqual([tardyEvent == nil, tardy.settled, tardy.startBound.map { near($0, 100) } ?? false], [true, true, true],
                    "ytm-rs 晚到的帧: 晚到 1.15 秒的一格不当卡顿,上界不动")
        var quick = playing(6)
        let calm = quick.chase
        _ = quick.handle(frame(7), at: 106.8)
        expectEqual([calm, quick.chase], [0, R.Clock.chaseSteps - 1], "ytm-rs 晚到的帧: 一格比夹准时的上界早 0.2 秒,就是变快了,接着一路问")
        expectEqual(resumed.reading(song: frame(0).song, systemPlaying: true, systemStart: 194.45 - 0.3, systemAt: 200, now: 201), .system,
                    "ytm-rs 晚到的帧: 恢复后夹准的上界,系统锚点早 0.3 秒照旧采信")
        var back = slowed
        for p in 8...30 where back.tempo.offUnit {
            back.asked(at: 100.2 + Double(p))
            _ = back.handle(frame(Double(p)), at: 100.5 + Double(p))
        }
        expectEqual([back.tempo.offUnit, back.settled, back.loose], [false, true, false], "ytm-rs 晚到的帧: 确认回到 1 倍就算夹准,不再一路问")

        // 量速度:晚多久说不准的格不拿来量 1 倍以外的速度,跳转和走慢都按那一格自己的范围判。
        func tempo(_ steps: [(position: Double, at: Double, loose: Bool)]) -> R.Tempo {
            var tempo = R.Tempo()
            tempo.observe(position: 0, at: 0)
            for step in steps { tempo.observe(position: step.position, at: step.at, after: step.loose ? step.at - 1 : nil) }
            return tempo
        }
        func fast(_ last: Int, loose: Int) -> R.Tempo { tempo((1...last).map { (Double($0), Double($0) / 1.5, $0 <= loose) }) }
        expectEqual([fast(6, loose: 6).rate == nil, fast(6, loose: 3).rate == nil, fast(8, loose: 3).rate == nil, fast(9, loose: 3).rate.map { $0 > 1.3 && $0 <= 1.5 } ?? false,
                     fast(9, loose: 3).steps.count == 6], [true, true, true, true, true],
                    "ytm-rs 晚到的帧: 1.5 倍要攒够 6 格准的才量,量出后不留前面的格")
        expectEqual(tempo([(1, 1, false), (2, 2.9, true), (3, 3, false)]).steps.count, 3, "ytm-rs 晚到的帧: 上一格晚到,这一格紧跟着来,不当跳转")
        let slower = tempo([(1, 1, false), (2, 3.3, true)])
        expectEqual([slower.offUnit, slower.steps.count == 1], [true, true], "ytm-rs 晚到的帧: 晚出自己的范围才是走慢,不当卡顿清掉")

        // 加载完翻成在放那一帧是当场推的:系统那份开播锚点早出 0.3 秒就不用;别处来的上界照旧放宽。
        func opening(_ clock: R.Clock, early: Double) -> R.Reading {
            clock.reading(song: frame(0).song, systemPlaying: true, systemStart: 100 - early, systemAt: 100 - early, now: 103.5)
        }
        expectEqual([opening(playing(3), early: 0.3) == .clock(position: 3.5), opening(playing(3), early: 0.1) == .system,
                     opening(playing(3, ticks: false), early: 0.3) == .system], [true, true, true],
                    "ytm-rs 晚到的帧: 开播那一段系统锚点早 0.3 秒不采信,免得超前;帧准时的版本不变")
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
                     idle.setLiked(true, shown: nil) == .landed, idle.setPlaybackMode(.shuffle), idle.setVolume(50),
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
                        && sourceHas(reading, "let anchor = YtmRsSessionAnchor.latestAnchor(identity: identity)")
                        && sourceHas(reading, "elapsed: snapshot.elapsedTime, capturedAt: snapshot.capturedAt, anchor: anchor, now: now)"), true,
                    "ytm-rs 接线: 加载中标成等着出声,开播时刻对不上换成它的表;系统那份的开播时刻和锚点时刻按解码时记下的原始锚点算")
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
        expectEqual(sourceHas(remote, "let systemAt = anchor?.at.timeIntervalSince1970 ?? (elapsed == nil ? nil : capturedAt?.timeIntervalSince1970)")
                        && sourceHas(remote, "return event ?? (tempo.effective != pace ? .rateChanged : nil)")
                        && sourceHas(remote, #"if let rate = clock.tempo.rate { out["tempoRate"] = rate }"#)
                        && sourceHas(remote, #"if let pace = clock.tempo.effective { out["tempoPace"] = pace }"#), true,
                    "ytm-rs 接线: 系统那份锚点的时刻交给读数;读数用的速度变了发事件;debug/state 带量出来的速度和读数用的速度")
        let check = sourceBody("private func check(_ token: Int)", in: remote)
        let schedule = sourceBody("private func scheduleCheckLocked(after floor: Double = 0)", in: remote)
        expectEqual(sourceHas(sourceBody("private func receive(_ task: URLSessionWebSocketTask)", in: remote), "self.scheduleCheckLocked()")
                        && sourceHas(schedule, "checkToken &+= 1\n")
                        && sourceHas(schedule, "let overdue = clock.overdueAt.map { $0 + Self.overdueMarginSecs }")
                        && sourceHas(check, "guard token == checkToken else {") && sourceHas(check, "let event = clock.expire(at: now)")
                        && sourceHas(sourceBody("private func resetLocked()", in: remote), "checkToken &+= 1"), true,
                    "ytm-rs 接线: 每帧重排逾期检查,到点没有新帧才落到最慢一档;断开连接时作废")
        expectEqual(sourceHas(schedule, "let ask = PlayheadSliderAudience.isAway && !clock.tempo.offUnit ? nil : clock.askAt")
                        && sourceHas(schedule, ".filter({ $0 > floor }).min()") && sourceHas(check, "scheduleCheckLocked(after: now)")
                        && sourceHas(check, "clock.asked(at: now)\naskCount += 1\ntask.send(.string(Self.askCommand)) { _ in }"), true,
                    "ytm-rs 接线: 到点就问、问一次记一次;没有界面在用位置、又没在量速度时不问;检查续排只排之后的")
        let ask = (try? JSONSerialization.jsonObject(with: Data(R.askCommand.utf8))) as? [String: Any]
        expectEqual([ask?["cmd"] as? String == "remove", (ask?["value"] as? Int).map { $0 == Int(UInt32.max) } ?? false, ask?["id"] as? String == "lyrimuse"],
                    [true, true, true], "ytm-rs 遥控: 问位置用的命令指着队列里不会有的一首,什么都不改")
        expectEqual(sourceHas(sourceBody("private func publishPlaybackState(", in: source),
                              "rate: PlaybackStateFile.playbackRate(bundleID: bundleID, anchorRate: anchor?.rate, spotifyEpisode: spotifyEpisode)"), true,
                    "ytm-rs 接线: 量出来的速度写进播放状态带给引擎")
        let controller = src("LyrimuseCore/Local/MusicPlaybackController.swift")
        for call in ["case .ytmRs: return YtmRsRemote.shared.liked()", "return YtmRsRemote.shared.setLiked(value, shown: shown)",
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
