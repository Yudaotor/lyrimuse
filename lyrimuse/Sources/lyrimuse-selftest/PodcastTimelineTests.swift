import AVFoundation
import Foundation
import ShazamKit
@testable import LyrimuseCore

// 「播客」文字稿跟插了广告的声音对时:分段、去假匹配、换算、怎么显示、什么时候要材料、真的用指纹比一遍。
// 由 main.swift 的注册表按组调用。

/// 12 集真实单集量出来的差值:每 8 秒(pm1 为 6 秒)一窗,「起-止:差」,止和起一样时只写起。
private struct MeasuredEpisode {
    let name: String
    let duration: Double
    let runs: String
    /// 另行核过的「播放位置:差」;差写成 ad 的那一刻放的是文字稿里没有的广告。
    let truth: String

    var hits: [(from: Double, to: Double, shift: Double)] {
        runs.split(separator: " ").map { item in
            let colon = item.firstIndex(of: ":")!
            let range = item[..<colon].split(separator: "-").map { Double($0)! }
            return (range[0], range[range.count - 1], Double(item[item.index(after: colon)...])!)
        }
    }

    func probe(_ t: Double) -> Double? { hits.first { $0.from <= t && t <= $0.to }?.shift }
}

private let measuredEpisodes = [
    MeasuredEpisode(name: "atp", duration: 7644.7, runs: "0-7632:0.0", truth: "10:0 3000:0 7640:0"),
    MeasuredEpisode(name: "ddies", duration: 2233.47, runs: "0-2224:0.0", truth: "10:0 2200:0"),
    MeasuredEpisode(name: "cj1", duration: 4712.59,
                    runs: "40-64:38.44 96-1200:-25.24 1336-2544:-28.46 2600:22.535 2608-2616:-1246.08 2624:22.53 2632-2664:-1246.08 2672:22.53 2680-3800:-38.20 3808-3880:1230.41 3944-4648:-39.98 4656-4680:4651.74",
                    truth: "45:38.44 100:-25.24 2000:-28.55 2640:ad 2690:-38.2 3850:ad 4000:-40.06 4640:-39.97 4700:ad"),
    MeasuredEpisode(name: "pm1", duration: 1378.82,
                    runs: "18-144:0.485 150:-1115.55 210-930:6.99 1008-1296:31.49 1302:373.01",
                    truth: "20:0.47 180:ad 215:7.08 500:6.94 970:ad 1010:31.46"),
    MeasuredEpisode(name: "upf", duration: 851.62,
                    runs: "0-48:-0.01 88-520:-40.95 552-696:-35.99 704-728:-36.36 736-752:-37.50 760:-45.51 768:717.91 832-840:-18.61",
                    truth: "10:0 70:ad 90:-41.02 556:-35.96 800:ad 834:-18.68"),
    MeasuredEpisode(name: "sm", duration: 4006.61,
                    runs: "0-64:-3928.23 136-1320:-12.19 1384-1408:-2585.71 1480-2544:-26.07 2608-2632:2567.04 2688-3912:-12.29 3920-3936:2542.23 3944:3841.84 3952-3976:2542.23 3984:1305.19 3992-4000:2542.23",
                    truth: "20:ad 145:-12.12 1400:ad 2000:-26.14 2620:ad 3900:-12.42 3960:ad"),
    MeasuredEpisode(name: "ppi", duration: 2254.52,
                    runs: "0-32:-0.01 40-64:-1149.82 72-1064:0.3 1072-1120:-23.6 1192-1224:38.6 1280-2168:63.4 2176-2208:2141.48",
                    truth: "10:-0.04 50:ad 500:0.24 1090:-23.6 1150:ad 2160:63.42 2230:ad"),
    MeasuredEpisode(name: "freak", duration: 3964.06,
                    runs: "0-32:-0.01 112-1864:-11.22 1928-1936:1912.51 1944:1784.94 1984-2928:3.49 2968:2937.48 3000:2969.73 3032:3002.22 3040-3640:75.93 3648:236.55 3656-3808:75.93 3856:3823.99 3928:3899.22",
                    truth: "10:-0.08 60:ad 115:-11.28 1930:ad 2000:3.40 3000:ad 3790:76.02 3900:ad"),
    MeasuredEpisode(name: "trA", duration: 2013.70, runs: "16-136:-4.76 208-1312:-3.88 1360-1936:-22.13 1944:1800.8",
                    truth: "100:-4.76 170:ad 1000:-3.88 1900:-22.13 2000:ad"),
    MeasuredEpisode(name: "trB", duration: 2960.27,
                    runs: "0:-2011.02 8-16:-1247.36 24:-2011.02 32:-1247.36 112-1176:8.54 1208-1216:-818.54 1224:-1631.73 1264:-832.04 1272:1187.85 1280-1288:-832.04 1296-2016:11.46 2056:-797.42 2088:-765.16 2096-2120:2020.27 2128-2856:0.38 2888:34.77 2920:2889.03",
                    truth: "20:ad 600:8.54 1240:ad 1500:11.46 2060:ad 2500:0.38 2900:ad"),
    MeasuredEpisode(name: "dl1", duration: 1609.74, runs: "16-624:-4.74 632:-929.74 696-1024:6.52 1032:-532.73 1072-1576:-0.38",
                    truth: "20:-4.74 660:ad 700:6.48 1050:ad 1080:-0.34 1570:-0.42"),
    MeasuredEpisode(name: "pm2", duration: 2394.88,
                    runs: "16-312:-3.77 320-336:-3.28 344-368:-19.76 384-496:-7.27 504:-10.48 512-1408:-9.63 1416-1448:-9.96 1472-1496:1107.97 1504-2312:-25.07",
                    truth: "20:-3.84 322:-3.34 1000:-9.66 1480:ad 2300:-25.11 2350:ad"),
]

private func podcastReply(_ lrc: String, yrc: String = "", dur: Int? = nil, signature: String? = nil, audio: String? = nil, exact: Bool? = nil) -> Data {
    var o: [String: Any] = ["schema": ApplePodcastTranscripts.replySchema, "episode": "9", "found": true, "lrc": lrc, "yrc": yrc]
    o["dur_ms"] = dur
    o["signature"] = signature
    o["audio"] = audio
    o["audio_exact"] = exact
    return (try? JSONSerialization.data(withJSONObject: o)) ?? Data()
}

/// 每 0.25 秒换一组音的合成声音,够指纹认出是哪一段。`seed` 不同声音就不同。
private func syntheticAudio(seconds: Double, seed: UInt64, rate: Double) -> [Float] {
    var state = seed
    func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 33) / Double(UInt64(1) << 31)
    }
    var out = [Float](repeating: 0, count: Int(seconds * rate))
    let chunk = Int(rate / 4)
    for start in stride(from: 0, to: out.count, by: chunk) {
        for _ in 0..<5 {
            let step = 2 * Double.pi * (300 + next() * 3500) / rate, level = 0.05 + next() * 0.1
            for i in start..<min(start + chunk, out.count) { out[i] += Float(sin(step * Double(i - start)) * level) }
        }
    }
    return out
}

private func pcm(_ samples: ArraySlice<Float>, _ format: AVAudioFormat) -> AVAudioPCMBuffer? {
    guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), let out = b.floatChannelData?[0] else { return nil }
    b.frameLength = b.frameCapacity
    for (i, v) in samples.enumerated() { out[i] = v }
    return b
}

func runPodcastTimelineTests() {
    // ---- 分段:12 集真实数据 ----
    for e in measuredEpisodes {
        var probed = 0
        let timeline = PodcastTimeline.solve(duration: e.duration, window: 3) { probed += 1; return e.probe($0) }
        var wrong: [String] = []
        for item in e.truth.split(separator: " ") {
            let f = item.split(separator: ":"), t = Double(f[0])!
            let got = timeline.segments.first { $0.start <= t && t < $0.end }?.shift
            let ok = f[1] == "ad" ? got == nil : got.map { abs($0 - Double(f[1])!) <= 0.15 } ?? false
            if !ok { wrong.append("\(item) 得到 \(got.map { "\($0)" } ?? "无")") }
        }
        expectEqual(wrong, [], "播客分段: \(e.name) 核过的每一处都对")
        let order = zip(timeline.segments, timeline.segments.dropFirst()).allSatisfy {
            $0.end <= $1.start + 0.001 && $0.transcriptEnd <= $1.transcriptStart + 0.001
        }
        expectEqual([order, timeline.isUsable, probed < Int(e.duration / 8)], [true, true, true],
                    "播客分段: \(e.name) 播放位置和文字稿时间都递增、算得出来、量的窗比逐格少")
    }
    expectEqual(PodcastTimeline.solve(duration: 7644.7, window: 3) { measuredEpisodes[0].probe($0) }.segments,
                [.init(start: 0, end: 7644.7, shift: 0)], "播客分段: 没插广告的整集一段、不差")

    // ---- 分段:边界和特例 ----
    do {
        /// 一窗里至少两秒是节目才对得上。
        func scripted(_ parts: [(start: Double, end: Double, shift: Double)]) -> (Double) -> Double? {
            { t in parts.first { min($0.end, t + 3) - max($0.start, t) >= 2 }?.shift }
        }
        func solve(_ duration: Double, _ parts: [(start: Double, end: Double, shift: Double)]) -> [PodcastTimeline.Segment] {
            PodcastTimeline.solve(duration: duration, window: 3, probe: scripted(parts)).segments
        }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= 1.01 }
        let mid = solve(600, [(0, 203.4, 0.02), (263.4, 600, 60)])
        expectEqual(mid.count == 2 && mid[0].shift == 0 && near(mid[0].end, 203.4) && near(mid[1].start, 263.4) && mid[1].end == 600, true,
                    "播客分段: 中间插一条,边界收到一秒内")
        expectEqual(mid.count == 2 && abs(mid[0].transcriptEnd - mid[1].transcriptStart) < 0.001, true, "播客分段: 文字稿里前后挨着的两段接上、不留缝")
        let same = solve(600, [(0, 200, 0), (230, 600, 0)])
        expectEqual(same.count == 2 && near(same[0].end, 200) && near(same[1].start, 230), true, "播客分段: 换成一样长的广告,中间那截不算")
        expectEqual(solve(600, [(0, 200, 0), (215, 600, 0)]), [.init(start: 0, end: 600, shift: 0)], "播客分段: 中间十几秒对不上不拆")
        let lateStart = solve(600, [(40, 600, 30)])
        expectEqual(lateStart.count == 1 && near(lateStart[0].start, 40), true, "播客分段: 片头广告后面缺了开头十秒,不往广告里延")
        let preroll = solve(600, [(31, 600, 31)])
        expectEqual(preroll, [.init(start: 31, end: 600, shift: 31)], "播客分段: 片头广告后面从文字稿开头接起")
        let once = PodcastTimeline.solve(duration: 600, window: 3) { $0 == 304 ? 90 : $0 < 290 || $0 > 320 ? 0 : nil }
        expectEqual(once.segments.contains { $0.shift == 90 }, false, "播客分段: 只对上一窗的不成段")
        expectEqual(PodcastTimeline.solve(duration: 600, window: 3) { _ in nil }.isUsable, false, "播客分段: 一窗都对不上算没算出来")
        expectEqual([PodcastTimeline(segments: [.init(start: 0, end: 299, shift: 5)], duration: 600).isUsable,
                     PodcastTimeline(segments: [.init(start: 0, end: 300, shift: 5)], duration: 600).isUsable], [false, true],
                    "播客分段: 对上不到一半算没算出来")
        expectEqual(PodcastTimeline.solve(duration: 2, window: 3) { _ in 0 }.segments, [], "播客分段: 比一窗还短的不算")
    }

    // ---- 换算 ----
    let source = ApplePodcastTranscripts.Transcript(
        episode: "9", lrc: "[00:00.00]a\n[00:05.00]b\n[00:12.00]c\n[00:20.00]d\n[00:30.00]e\n",
        yrc: "[0,4000](0,4000,0)a\n[5000,4000](5000,4000,0)b\n[12000,4000](12000,4000,0)c\n[20000,4000](20000,2000,0)d(22000,2000,0) d\n[30000,4000](30000,4000,0)e\n")
    do {
        let plain = PodcastTimeline(segments: [.init(start: 0, end: 90, shift: 0)], duration: 90)
        expectEqual(plain.moved(source), source, "播客换算: 没插广告时一个字节都不动")
        let split = PodcastTimeline(segments: [.init(start: 0, end: 10, shift: 0), .init(start: 40, end: 60, shift: 20)], duration: 90)
        let moved = split.moved(source)
        expectEqual(moved.lrc, "[00:00.00]a\n[00:05.00]b\n[00:10.00]\n[00:40.00]d\n[00:50.00]e\n[01:00.00]\n",
                    "播客换算: 没放出来的那句去掉,广告前和片尾广告前补空行让上一句停下")
        expectEqual(moved.yrc, "[0,4000](0,4000,0)a\n[5000,4000](5000,4000,0)b\n[40000,4000](40000,2000,0)d(42000,2000,0) d\n[50000,4000](50000,4000,0)e\n",
                    "播客换算: 逐字那份丢的是同一句,行和字一起挪")
        expectEqual([moved.silentUntilMs, plain.moved(source).silentUntilMs], [90_000, nil], "播客换算: 片尾有广告时说清楚到会话结尾为止")
        let early = PodcastTimeline(segments: [.init(start: 0, end: 90, shift: -10)], duration: 90).moved(source)
        expectEqual(early.lrc, "[00:02.00]c\n[00:10.00]d\n[00:20.00]e\n", "播客换算: 比文字稿短的往前挪,前面没放的去掉")
        let straddling = PodcastTimeline(segments: [.init(start: 0, end: 7.5, shift: 0), .init(start: 37.5, end: 90, shift: 30)], duration: 90).moved(source)
        expectEqual(straddling.lrc.hasPrefix("[00:00.00]a\n[00:05.00]b\n[00:09.00]\n[00:42.00]c\n"), true, "播客换算: 跨着边界的一句中点在前归前一段,空行不早于它的末尾")
        let later = PodcastTimeline(segments: [.init(start: 0, end: 6.5, shift: 0), .init(start: 36.5, end: 90, shift: 30)], duration: 90).moved(source)
        expectEqual([later.lrc.hasPrefix("[00:00.00]a\n[00:06.50]\n[00:35.00]b\n"), later.yrc.contains("\n[35000,4000](35000,4000,0)b\n")], [true, true],
                    "播客换算: 中点在后归后一段,逐字那份一样")
        let close = PodcastTimeline(segments: [.init(start: 0, end: 10, shift: 0), .init(start: 12, end: 90, shift: 2)], duration: 90).moved(source)
        expectEqual(close.lrc.contains("]\n"), false, "播客换算: 两段隔得很近不补空行")
        let lineOnly = PodcastTimeline(segments: [.init(start: 30, end: 90, shift: 30)], duration: 90)
            .moved(.init(episode: "9", lrc: source.lrc, yrc: ""))
        expectEqual(lineOnly.lrc, "[00:30.00]a\n[00:35.00]b\n[00:42.00]c\n[00:50.00]d\n[01:00.00]e\n", "播客换算: 没有逐字的单集照样挪")
    }

    // ---- 怎么显示 ----
    do {
        let timeline = PodcastTimeline(segments: [.init(start: 0, end: 90, shift: 3)], duration: 90)
        expectEqual([ApplePodcastAligner.display(outcome: .timeline(timeline), sessionDuration: 90, transcriptDuration: 90),
                     ApplePodcastAligner.display(outcome: nil, sessionDuration: 90.9, transcriptDuration: 90),
                     ApplePodcastAligner.display(outcome: nil, sessionDuration: 91.1, transcriptDuration: 90),
                     ApplePodcastAligner.display(outcome: nil, sessionDuration: 88.9, transcriptDuration: 90),
                     ApplePodcastAligner.display(outcome: .failed, sessionDuration: 90, transcriptDuration: 90),
                     ApplePodcastAligner.display(outcome: .failed, sessionDuration: 120, transcriptDuration: 90),
                     ApplePodcastAligner.display(outcome: nil, sessionDuration: nil, transcriptDuration: 90),
                     ApplePodcastAligner.display(outcome: nil, sessionDuration: 90, transcriptDuration: nil)],
                    [.moved(timeline), .original, .hidden, .hidden, .original, .hidden, .hidden, .hidden],
                    "播客显示: 算出来用算的;没算出来只有长度一样才照原样,其余不显示")
    }

    // ---- 什么时候要材料、拿到之后 ----
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("selftest-podalign-\(UUID().uuidString)")
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir); ApplePodcastTranscripts.useDirectory(nil) }
    ApplePodcastTranscripts.useDirectory(dir)
    let requestURL = dir.appendingPathComponent(ApplePodcastTranscripts.requestFileName)
    let replyURL = dir.appendingPathComponent(ApplePodcastTranscripts.replyFileName)
    let t0 = Date(timeIntervalSince1970: 2_000_000), gap = ApplePodcastTranscripts.rerequestInterval
    do {
        let aligner = ApplePodcastAligner()
        aligner.useDirectory(dir)
        func poll(_ seconds: Double, duration: Double? = 120, playing: Bool = true) -> String? {
            ApplePodcastTranscripts.transcript(episode: 9, title: "T", artist: "A", playing: playing, duration: duration,
                                               now: t0 + seconds, aligner: aligner)?.lrc
        }
        /// 这一拍发没发请求,发的话要没要材料。
        func requested() -> Bool? {
            defer { try? fm.removeItem(at: requestURL) }
            guard let data = try? Data(contentsOf: requestURL),
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            return o["align"] as? Bool ?? false
        }
        try? podcastReply(source.lrc, yrc: source.yrc, dur: 90_000).write(to: replyURL)
        _ = poll(0)
        _ = requested()
        expectEqual([poll(1), poll(1, duration: 90.5)], [nil, source.lrc], "播客对时: 长度对不上先不显示,一样长照原样显示")
        expectEqual(requested(), nil, "播客对时: 没人看不要材料")
        aligner.setWatched(true)
        _ = poll(2, playing: false)
        expectEqual(requested(), nil, "播客对时: 暂停着不要材料")
        _ = poll(3)
        expectEqual(requested(), true, "播客对时: 有人看、在放就连材料一起要")
        _ = poll(3 + gap - 1)
        let early = requested()
        _ = poll(3 + gap)
        expectEqual([early, requested()], [nil, true], "播客对时: 材料没到隔一段再要")
        var more = 0
        for i in 2..<30 {
            _ = poll(3 + gap * Double(i))
            if requested() != nil { more += 1 }
        }
        expectEqual(more, ApplePodcastTranscripts.alignRequestLimit - 2, "播客对时: 一集最多要这么多次")

        let timeline = PodcastTimeline(segments: [.init(start: 30, end: 120, shift: 30)], duration: 120)
        aligner.record(.timeline(timeline), for: .init(episode: "9", duration: 120))
        let before = ApplePodcastTranscripts.revision
        expectEqual(poll(9000), timeline.moved(source).lrc, "播客对时: 算好了按对应挪")
        _ = poll(9001)
        expectEqual(ApplePodcastTranscripts.revision, before + 1, "播客对时: 换成挪好的那份只重载一次")
        expectEqual(ApplePodcastTranscripts.lyrics(bundleID: PlaybackPlayer.applePodcasts.bundleIdentifier, title: "T", artist: "A")?.lyrics,
                    timeline.moved(source).lrc, "播客对时: 歌词取到的是挪好的那份")
        expectEqual(poll(9002, duration: 150), nil, "播客对时: 整集长度变了(换了广告)不用旧的对应")
        expectEqual(aligner.wantsMaterial(.init(episode: "9", duration: 120), playing: true), false, "播客对时: 算过的不再要材料")
        aligner.record(.failed, for: .init(episode: "9", duration: 150))
        expectEqual([poll(9003, duration: 150) == nil, aligner.wantsMaterial(.init(episode: "9", duration: 150), playing: true)], [true, false],
                    "播客对时: 算不出来的不显示、不反复算")
        expectEqual(aligner.start(.init(episode: "9", duration: 60), material: .init(signature: "no.sig", audio: "no.mp3")), false,
                    "播客对时: 材料文件不在就不开始")
    }

    // ---- 回复监视:要了材料的,文字稿到了叫一次,材料到了再叫一次才停 ----
    do {
        let watch = ApplePodcastTranscriptReplyWatch.shared
        let fired = DispatchSemaphore(value: 0)
        ApplePodcastTranscripts.setReplySink { fired.signal() }
        defer { ApplePodcastTranscripts.setReplySink(nil) }
        try? fm.removeItem(at: replyURL)
        watch.watch(directory: dir, episode: "9", align: true, until: Date() + 60)
        try? podcastReply("[00:01.00]x\n").write(to: replyURL, options: .atomic)
        let first = fired.wait(timeout: .now() + 5) == .success
        let still = ApplePodcastTranscripts.isWatchingReply
        try? podcastReply("[00:01.00]x\n", signature: "9.shazamsignature", audio: "9.mp3").write(to: replyURL, options: .atomic)
        let second = fired.wait(timeout: .now() + 5) == .success
        expectEqual([first, still, second, ApplePodcastTranscripts.isWatchingReply], [true, true, true, false],
                    "播客对时 监视: 文字稿和材料各叫一次,材料到了才停")
    }

    // ---- 真的用指纹比一遍:合成声音,原版 60 秒,放出来的在第 24 秒插了 20 秒别的 ----
    do {
        let rate = 16_000.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
        let original = syntheticAudio(seconds: 60, seed: 7, rate: rate), ad = syntheticAudio(seconds: 20, seed: 99, rate: rate)
        let cut = Int(24 * rate)
        let played = Array(original[..<cut]) + ad + Array(original[cut...])
        let signature = dir.appendingPathComponent("9.shazamsignature"), audio = dir.appendingPathComponent("9.caf")
        func writeMaterial() {
            let generator = SHSignatureGenerator()
            if let b = pcm(original[...], format) { try? generator.append(b, at: nil) }
            try? NSKeyedArchiver.archivedData(withRootObject: generator.signature(), requiringSecureCoding: true).write(to: signature)
            if let b = pcm(played[...], format), let f = try? AVAudioFile(forWriting: audio, settings: format.settings) { try? f.write(from: b) }
        }
        writeMaterial()
        let segments = (try? PodcastSignatureMatcher.run(signature: signature, audio: audio, sessionDuration: 80, slack: 2, isCancelled: { false }))?.timeline.segments ?? []
        let ok = segments.count == 2 && segments[0].shift == 0 && abs(segments[0].end - 24) < 1.5
            && abs(segments[1].start - 44) < 1.5 && abs(segments[1].shift - 20) < 0.1
        expectEqual(ok, true, "播客指纹: 合成的一集比得出插在哪、插了多久(\(segments))")
        // 系统的比对一直不回来:到点就放手,不把后台队列占住。
        func waited(_ seconds: Double, _ operation: @escaping @Sendable () async -> Double?) -> String {
            do { return try PodcastSignatureMatcher.waiting(seconds: seconds, for: operation).map { "\($0)" } ?? "没对上" } catch { return "\(error)" }
        }
        expectEqual([waited(20) { 7 }, waited(20) { nil }, waited(0.05) { try? await Task.sleep(for: .seconds(60)); return 7 }], ["7.0", "没对上", "stuck"],
                    "播客指纹: 比对卡住时到点放手")
        func failure(_ duration: Double, cancelled: Bool = false, signature s: URL? = nil, audio a: URL? = nil) -> PodcastSignatureMatcher.Failure? {
            do {
                _ = try PodcastSignatureMatcher.run(signature: s ?? signature, audio: a ?? audio, sessionDuration: duration, slack: 2, isCancelled: { cancelled })
                return nil
            } catch { return error as? PodcastSignatureMatcher.Failure }
        }
        expectEqual([failure(83), failure(80, cancelled: true), failure(80, signature: replyURL), failure(80, audio: replyURL),
                     failure(80, audio: dir.appendingPathComponent("none"))],
                    [.otherAudio, .cancelled, .signature, .audio, .missing], "播客指纹: 不是同一份、换集、坏文件、文件不在各有说法")

        let aligner = ApplePodcastAligner()
        aligner.useDirectory(dir)
        let done = DispatchSemaphore(value: 0)
        aligner.setSink { done.signal() }
        let key = ApplePodcastAligner.Key(episode: "9", duration: 80)
        let material = ApplePodcastAligner.Material(signature: "9.shazamsignature", audio: "9.caf")
        expectEqual(aligner.start(key, material: material), true, "播客对时: 材料在就开始算")
        expectEqual(done.wait(timeout: .now() + 20) == .success, true, "播客对时: 算完叫一次")
        if case .timeline(let t)? = aligner.outcome(key) {
            expectEqual(t.segments, segments, "播客对时: 结果记下来")
        } else {
            expectEqual(false, true, "播客对时: 结果记下来")
        }
        expectEqual([signature, audio].map { fm.fileExists(atPath: $0.path) }, [true, false], "播客对时: 算完删掉音频,指纹留着给重启后再算")

        aligner.setWatched(true)
        let again = ApplePodcastAligner.Key(episode: "9", duration: 80.4)
        expectEqual([aligner.outcome(again) == aligner.outcome(key), !aligner.wantsMaterial(again, playing: true),
                     aligner.wantsMaterial(.init(episode: "9", duration: 81), playing: true), aligner.wantsMaterial(.init(episode: "7", duration: 80), playing: true)],
                    [true, true, true, true], "播客对时: 重放时会话长度差零点几秒,还用算过的那份")

        writeMaterial()
        let otherLength = ApplePodcastAligner.Key(episode: "9", duration: 83)
        _ = aligner.start(otherLength, material: material)
        aligner.queue.sync {}
        aligner.setWatched(true)
        expectEqual(aligner.wantsMaterial(otherLength, playing: true), true, "播客对时: 拿错音频没算成,下次还能再要")
        writeMaterial()
        _ = aligner.start(otherLength, material: .init(signature: "9.shazamsignature", audio: "9.caf", exact: true))
        aligner.queue.sync {}
        let estimated: Bool = if case .timeline? = aligner.outcome(otherLength) { true } else { false }
        expectEqual(estimated, true, "播客对时: 确定是这一集的音频,会话报的长度差几秒照样算")
        writeMaterial()
        let replaced = ApplePodcastAligner.Key(episode: "9", duration: 95)
        _ = aligner.start(replaced, material: .init(signature: "9.shazamsignature", audio: "9.caf", exact: true))
        aligner.queue.sync {}
        expectEqual(aligner.wantsMaterial(replaced, playing: true), true, "播客对时: 差出一个广告位的是旧文件,不算")
        expectEqual([true, nil].map { ApplePodcastTranscripts.decodeFullReply(podcastReply("[00:00.00]a\n", signature: "s", audio: "a", exact: $0))?.alignment.material?.exact },
                    [true, false], "播客对时: 回复里没说确定就当猜的")

        writeMaterial()
        let queued = ApplePodcastAligner()
        queued.useDirectory(dir)
        queued.setWatched(true)
        let older = ApplePodcastAligner.Key(episode: "8", duration: 80)
        queued.queue.suspend()
        _ = queued.start(older, material: material)
        _ = queued.start(key, material: material)
        queued.finish(older, generation: 1, result: .failure(PodcastSignatureMatcher.Failure.cancelled), seconds: 0)
        let stillRunning = !queued.wantsMaterial(key, playing: true) && !queued.wantsMaterial(again, playing: true)
        queued.queue.resume()
        queued.queue.sync {}
        expectEqual(stillRunning, true, "播客对时: 换了集,前一集收尾不算新那集停了")
    }

    // ---- 接线 ----
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func text(_ path: String) -> String { (try? String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    expectEqual([sourceHas(sourceBody("public static func applePodcastsContent(", in: text("LyrimuseCore/Local/MediaControlClient.swift")), "duration: snapshot.duration"),
                 sourceHas(text("lyrimuse/Settings/LyricsAudience.swift"), "ApplePodcastAligner.shared.setWatched($0)"),
                 sourceHas(text("lyrimuse/Settings/CacheCleaner.swift"), "ApplePodcastAligner.materialsDirectoryName")], [true, true, true],
                "播客对时 接线: 带上会话长度、按有没有人看、清理缓存带上材料目录")
    expectEqual(sourceHas(text("LyrimuseCore/Local/ApplePodcastTranscripts.swift"), "$0.moved = (source, timeline, result)"), true,
                "播客对时 接线: 挪好的记下来,不每拍重挪")
    expectEqual(sourceHas(sourceBody("private func reloadCurrentLyrics(", in: text("LyrimuseCore/Local/LocalPlaybackSource.swift")),
                          "silentUntilMs: ApplePodcastTranscripts.silentUntilMs("), true, "播客对时 接线: 片尾有广告告诉引擎")
}
