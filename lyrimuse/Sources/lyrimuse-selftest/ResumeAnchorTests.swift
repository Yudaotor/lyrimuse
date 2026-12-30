import Foundation
import LyrimuseCore

private typealias MC = MediaControlClient

/// 一条录到的恢复:停在 `elapsed`(时刻 `pausedAt`),恢复那份换成 `resumedAt`,都是 1970 年起的微秒。
private struct Resume {
    let name: String, bundleID: String, elapsed: Double, pausedAt: Int64, resumedAt: Int64, duration: Double
}

/// 照事件流的写法一行行喂:先过事件流那一侧,再拿合并出来的状态当 `media-control get` 的回答读一次。
private final class Feed {
    var stream: [String: Any] = [:]
    var merged: [String: Any] = [:]
    func line(_ payload: [String: Any], diff: Bool, at now: Double) -> Double? {
        let date = Date(timeIntervalSince1970: now)
        let raw = (try? JSONSerialization.data(withJSONObject: ["type": "data", "diff": diff, "payload": payload])) ?? Data()
        stream = MediaControlStreamWatcher.digest(line: raw, merged: stream, arrivedAt: date).merged
        merged = diff ? merged.merging(payload) { $1 } : payload
        return read(at: now)
    }
    func read(at now: Double) -> Double? {
        var get = merged
        let elapsed = (merged["elapsedTimeMicros"] as? NSNumber)?.doubleValue ?? 0
        let anchor = (merged["timestampEpochMicros"] as? NSNumber)?.doubleValue ?? 0
        get["elapsedTimeNowMicros"] = elapsed + (now * 1_000_000 - anchor) * ((merged["playbackRate"] as? NSNumber)?.doubleValue ?? 0)
        let data = (try? JSONSerialization.data(withJSONObject: get)) ?? Data()
        return MC.rawSnapshot(fromPayload: data, now: Date(timeIntervalSince1970: now))?.0.elapsedTime
    }
}

/// 恢复播放时先翻成在放、锚点还是暂停那份,随后同一个进度换上新时刻:App 正好读到中间那一下,也不能把暂停的时长算进位置。
/// 每条都从事件流原样的行、报会话的那个 bundle id 起,走完「解码 → 挑锚点 → 算位置」整条路,别直接喂换算过的参数:
/// 判据按本体写、传进来的却是别的版本的标识时,只有这样测得出来(02 章决策 437)。
@MainActor
func runResumeAnchorTests() {
    func micros(_ seconds: Double) -> Int64 { Int64((seconds * 1_000_000).rounded()) }
    func near(_ actual: Double?, _ expected: Double, _ tolerance: Double = 0.02) -> Bool { actual.map { abs($0 - expected) <= tolerance } ?? false }

    /// 放完一次恢复,交回三处的位置减「从恢复那一刻起算」的差:新锚点到了之后、同值又补报一份之后、再过 3 秒。
    func errors(_ r: Resume) -> [Double?] {
        let feed = Feed(), title = "恢复 " + r.name
        let paused = Double(r.pausedAt) / 1e6, resumed = Double(r.resumedAt) / 1e6
        func off(_ position: Double?, at now: Double) -> Double? { position.map { $0 - (r.elapsed + now - resumed) } }
        _ = feed.line(["bundleIdentifier": r.bundleID, "title": title, "artist": "Lyrimuse测试", "album": "恢复", "playing": false,
                       "playbackRate": 0, "durationMicros": micros(r.duration), "elapsedTimeMicros": micros(r.elapsed),
                       "timestampEpochMicros": r.pausedAt], diff: false, at: paused + 0.3)
        _ = feed.line(["playing": true], diff: true, at: resumed + 0.01)
        let fresh = feed.line(["timestampEpochMicros": r.resumedAt, "playbackRate": 1], diff: true, at: resumed + 0.28)
        // 恢复之后同一段在放里又原样补报一份:那份才是陈旧重发。
        let again = feed.line(["timestampEpochMicros": r.resumedAt + 550_000], diff: true, at: resumed + 0.8)
        return [off(fresh, at: resumed + 0.28), off(again, at: resumed + 0.8), off(feed.read(at: resumed + 3.8), at: resumed + 3.8)]
    }

    // ---- 录到的恢复:按新时刻推到下一次暂停,跟播放器自己报的停住位置对得上 ----
    // iPad 版酷狗、Apple Music、Pear 那几份录制只到整秒,统一补 0.12 秒:整秒时刻另按到达时刻估,不是这里要测的。
    let recorded = [
        Resume(name: "网易云", bundleID: "com.netease.163music", elapsed: 56.341882, pausedAt: 1_797_558_038_552_328, resumedAt: 1_797_558_050_790_047, duration: 371.93725),
        Resume(name: "iPad 版网易云", bundleID: "com.netease.cloudmusic", elapsed: 12.06941, pausedAt: 1_793_154_828_182_873, resumedAt: 1_793_154_830_788_848, duration: 191),
        Resume(name: "iPad 版 QQ 音乐", bundleID: "com.tencent.QQMusic", elapsed: 233.299047, pausedAt: 1_798_112_711_197_731, resumedAt: 1_798_112_743_474_806, duration: 289),
        Resume(name: "iPad 版酷狗", bundleID: "com.kugou.kugou1002", elapsed: 74.14, pausedAt: 1_795_402_169_120_000, resumedAt: 1_795_402_183_120_000, duration: 215.160004),
        Resume(name: "酷狗概念版", bundleID: "com.kugou.kgyouth", elapsed: 54.583, pausedAt: 1_797_306_910_593_139, resumedAt: 1_797_307_013_063_106, duration: 259.040985),
        Resume(name: "汽水音乐", bundleID: "com.soda.music", elapsed: 145.4761, pausedAt: 1_797_558_465_172_855, resumedAt: 1_797_558_478_131_147, duration: 247.98),
        Resume(name: "街声", bundleID: "streetvoice.streetvoice.streetvoicecn", elapsed: 20.878295, pausedAt: 1_797_578_650_888_131, resumedAt: 1_797_580_323_258_489, duration: 0),
        Resume(name: "播客", bundleID: "com.apple.podcasts", elapsed: 246.062726, pausedAt: 1_798_120_029_985_237, resumedAt: 1_798_120_042_358_578, duration: 1484.355918),
        Resume(name: "foobar2000", bundleID: "com.foobar2000.mac", elapsed: 151.3, pausedAt: 1_793_280_360_414_699, resumedAt: 1_793_280_365_296_193, duration: 223.453),
        Resume(name: "Apple Music", bundleID: "com.apple.Music", elapsed: 29.394612, pausedAt: 1_795_774_219_120_000, resumedAt: 1_795_774_247_120_000, duration: 184.626667),
        Resume(name: "Pear Desktop", bundleID: "com.github.th-ch.youtube-music", elapsed: 54.06, pausedAt: 1_793_729_783_120_000, resumedAt: 1_793_729_786_120_000, duration: 234),
        Resume(name: "洛雪", bundleID: "cn.toside.music.desktop", elapsed: 126.908, pausedAt: 1_792_374_135_849_193, resumedAt: 1_792_374_146_872_165, duration: 260),
        Resume(name: "Opera GX", bundleID: "com.operasoftware.OperaGX", elapsed: 77.946481, pausedAt: 1_798_309_415_485_653, resumedAt: 1_798_309_418_833_009, duration: 180),
        Resume(name: "reAMP", bundleID: "ru.alexfreud.ReAmp", elapsed: 17.03, pausedAt: 1_798_371_949_617_601, resumedAt: 1_798_371_951_971_151, duration: 150),
        Resume(name: "iPad 版 foobar2000", bundleID: "com.foobar2000.mobile", elapsed: 7.143699, pausedAt: 1_798_357_012_840_831, resumedAt: 1_798_357_015_079_805, duration: 60),
        Resume(name: "Spotube 5.x", bundleID: "oss.krtirtho.spotube", elapsed: 20.17, pausedAt: 1_798_176_853_548_575, resumedAt: 1_798_176_862_784_951, duration: 29.023),
    ]
    // 停得短的:翻成在放那一下离暂停还不到 1 秒,只能靠读到过的暂停帧认。
    let short = Resume(name: "汽水音乐短停", bundleID: "com.soda.music", elapsed: 26.949048, pausedAt: 1_798_261_131_224_987, resumedAt: 1_798_261_131_978_557, duration: 240)
    expectEqual(near(errors(short).first ?? nil, 0), true, "恢复锚点(汽水音乐短停): 停 0.75 秒也不算进位置")
    for r in recorded {
        let off = errors(r)
        expectEqual(near(off[0], 0), true, "恢复锚点(\(r.name)): 读到过「在放、还是暂停那份」,新锚点照收,停着的 \(String(format: "%.1f", Double(r.resumedAt - r.pausedAt) / 1e6)) 秒不算进位置")
        // 收下恢复那份之后,同一段在放里再原样补报的照旧不收。iPad 版 foobar2000、Spotube 整个不按重发判(它们在放时从不补报),不看这条。
        guard !["com.foobar2000.mobile", "oss.krtirtho.spotube"].contains(r.bundleID) else { continue }
        expectEqual([near(off[1], 0), near(off[2], 0)], [true, true], "恢复锚点(\(r.name)): 恢复之后同值又补报一份,还按恢复那一刻起算")
    }

    // ---- 停下时焦点在别家手里,暂停帧一次都没读到过 ----
    // 汽水真机撞上的一次:停在 8.251 时别家占着焦点,恢复那一下焦点交回,头一份就是「在放、速率 0、还是暂停那份」。
    // 概念版、reAMP 不在这里:概念版那一份常不带速率,reAMP 停着也报速率 1,没读到过暂停帧就认不出。
    let unseen = [Resume(name: "汽水音乐真机", bundleID: "com.soda.music", elapsed: 8.251, pausedAt: 1_798_366_804_255_833, resumedAt: 1_798_366_809_655_896, duration: 200)]
        + recorded.filter { !["com.kugou.kgyouth", "ru.alexfreud.ReAmp"].contains($0.bundleID) }.map {
            Resume(name: $0.name, bundleID: $0.bundleID, elapsed: $0.elapsed, pausedAt: $0.pausedAt + 7_000_000_000, resumedAt: $0.resumedAt + 7_000_000_000, duration: $0.duration)
        }
    for r in unseen {
        let feed = Feed(), resumed = Double(r.resumedAt) / 1e6
        _ = feed.line(["bundleIdentifier": r.bundleID, "title": "没读到暂停 " + r.name, "artist": "Lyrimuse测试", "album": "恢复", "playing": true,
                       "playbackRate": 0, "durationMicros": micros(r.duration), "elapsedTimeMicros": micros(r.elapsed),
                       "timestampEpochMicros": r.pausedAt], diff: false, at: resumed + 0.01)
        let fresh = feed.line(["timestampEpochMicros": r.resumedAt, "playbackRate": 1], diff: true, at: resumed + 0.28)
        expectEqual(near(fresh, r.elapsed + 0.28), true, "恢复锚点(\(r.name)): 没读到过暂停帧,头一份就是「在放、还是暂停那份」,停着的时长也不算进位置")
    }

    // ---- 没登记的照旧 ----
    // ytm-rs 短停 0.55 秒:恢复那一刻不报,补来的这份晚半秒,留着的暂停那份才对(下一次暂停核过)。
    let ytm = Resume(name: "ytm-rs", bundleID: "io.github.grapedjuice.ytm-rs", elapsed: 76.389, pausedAt: 1_798_206_572_624_347, resumedAt: 1_798_206_573_171_504, duration: 225)
    expectEqual(near(errors(ytm).first ?? nil, Double(ytm.resumedAt - ytm.pausedAt) / 1e6), true, "恢复锚点(ytm-rs): 没登记,照旧留暂停那份")
    expectEqual(["io.github.grapedjuice.ytm-rs", "com.tencent.QQMusicMac", "com.spotify.client", "com.apple.WebKit.GPU", "com.google.Chrome"]
        .filter(MC.resumesFromPausedElapsed.contains), [], "恢复锚点: 没核出新时刻才对的不登记")

    // 头一次读到时锚点就是 30 秒前的(Lyrimuse 在歌放到一半时打开),随后同值补报:在走的(速率 1)、没登记的播放器都照旧留第一份。
    for (name, id, rate) in [("在走的网易云", "com.netease.163music", 1.0), ("没登记的 QQ 音乐 Mac 版", "com.tencent.QQMusicMac", 0.0)] {
        let feed = Feed(), anchor = 1_798_400_000.5, again = anchor + 31
        _ = feed.line(["bundleIdentifier": id, "title": "放到一半 " + name, "artist": "Lyrimuse测试", "album": "恢复", "playing": true, "playbackRate": rate,
                       "durationMicros": micros(240), "elapsedTimeMicros": micros(88), "timestampEpochMicros": micros(anchor)], diff: false, at: anchor + 30)
        let after = feed.line(["timestampEpochMicros": micros(again), "playbackRate": 1], diff: true, at: again + 0.28)
        expectEqual(near(after, 88 + 31.28), true, "恢复锚点(\(name)): 头一次读到就是旧锚点,同值补报照旧不收")
    }
    // Apple Music 播放中跳转:先报一份刚打的、速率 0,1.73 秒后同值换时刻。哪份对没核清,照旧留第一份。
    do {
        let feed = Feed(), first = 1_798_138_979.064427, second = 1_798_138_980.794373
        func jump(_ ts: Double, rate: Double, diff: Bool) -> Double? {
            feed.line(["bundleIdentifier": "com.apple.Music", "title": "播放中跳转", "artist": "Lyrimuse测试", "album": "恢复", "playing": true, "playbackRate": rate,
                       "durationMicros": micros(269), "elapsedTimeMicros": micros(56.622), "timestampEpochMicros": micros(ts)], diff: diff, at: ts + 0.28)
        }
        _ = jump(first, rate: 0, diff: false)
        _ = feed.read(at: first + 1.5)
        expectEqual(near(jump(second, rate: 1, diff: true), 56.622 + second - first + 0.28), true, "恢复锚点(Apple Music): 播放中跳转先报的那份是刚打的,不当暂停帧")
    }

    // ---- Spotube 三个版本:同一首从头再放,进度逐毫秒相同也是新的一次 ----
    for (name, id) in [("正式版", "org.spotube.spotube"), ("每夜构建", "org.spotube.spotube.nightly"), ("5.x", "oss.krtirtho.spotube")] {
        let feed = Feed(), first = 1_798_307_700.25
        func start(at ts: Double) -> Double? {
            feed.line(["bundleIdentifier": id, "title": "从头再放 " + name, "artist": "Lyrimuse测试", "album": "恢复", "playing": true, "playbackRate": 1,
                       "durationMicros": micros(180), "elapsedTimeMicros": micros(0.251), "timestampEpochMicros": micros(ts)], diff: false, at: ts + 0.3)
        }
        _ = start(at: first)
        expectEqual(near(start(at: first + 30), 0.551, 0.12), true, "Spotube \(name): 放了 30 秒从头再放,从新的开播时刻起算,不超前 30 秒")
    }

    // ---- 判重发按谁算 ----
    expectEqual(["com.foobar2000.mobile", "org.spotube.spotube.nightly", "oss.krtirtho.spotube", "com.netease.cloudmusic", "com.tencent.QQMusic", "com.apple.Music"]
        .map { PlayerBundleAliases.anchorRulePlayer($0) },
                ["com.foobar2000.mac", "org.spotube.spotube", "org.spotube.spotube", "com.netease.cloudmusic", "com.tencent.QQMusic", "com.apple.Music"],
                "判重发按谁算: iPad 版 foobar2000、Spotube 另两版换成本体的,iPad 版网易云不换(开播 0 秒另有一套),别家原样")
    expectEqual(PlayerBundleAliases.anchorRulePlayer(nil), nil, "判重发按谁算: 没报标识的原样")

    // ---- 纯判据:留着的那份不是暂停帧就不放行 ----
    func stale(_ pausedAt: Double?, elapsed: Double = 10, stopped: Bool = false) -> Bool {
        let last = MC.PlayingAnchor(track: "a|b", elapsed: elapsed, timestamp: "@1000000000", instant: Date(timeIntervalSince1970: 1000), stopped: stopped)
        return MC.isStaleAnchorRepublish(last: last, track: "a|b", elapsed: elapsed, timestamp: "@1004000000", duration: 200, bundleID: "com.netease.163music",
                                         now: Date(timeIntervalSince1970: 1004.3), pausedAt: pausedAt.map(Date.init(timeIntervalSince1970:)))
    }
    expectEqual([stale(1000), stale(990), stale(nil), stale(1000, elapsed: 0)], [false, true, true, true],
                "恢复锚点: 留着的正是暂停帧才放行;在放那份、没有暂停帧、0 秒的开播连发照旧当重发")
    expectEqual([stale(nil, stopped: true), stale(nil, elapsed: 0, stopped: true)], [false, true], "恢复锚点: 留着的那份速率报 0 也放行;0 秒的照旧当重发")
}
