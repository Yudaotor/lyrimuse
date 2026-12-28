import Foundation
import LyrimuseCore

private typealias S = LyricLineSeek

/// 按句跳(重听这句 / 上一句 / 下一句)跳到哪、连着按怎么数。
func runLyricLineSeekTests() {
    let now = Date(timeIntervalSince1970: 1_000_000)

    /// 三句:10 秒、14 秒、30 秒;第二句唱到 18 秒,后面是间奏。偏移 0。
    let lines = [S.Line(startMs: 10_000, seekMs: 10_000), S.Line(startMs: 14_000, leavesAtMs: 19_200, seekMs: 14_000),
                 S.Line(startMs: 30_000, seekMs: 30_000)]
    func press(_ c: S.Command, at pos: Int, _ l: [S.Line]? = nil, recent: Int? = nil) -> S.Resolution {
        S.resolve(c, in: l ?? lines, atMs: pos, recentLine: recent)
    }

    // ---- 句子里、边界上 ----
    expectEqual([press(.replay, at: 15_000), press(.previous, at: 15_000), press(.next, at: 15_000)],
                [.jump(toMs: 14_010), .jump(toMs: 10_010), .jump(toMs: 30_010)], "按句跳: 句子中间")
    expectEqual([press(.replay, at: 14_000), press(.previous, at: 14_000), press(.previous, at: 13_999)],
                [.jump(toMs: 14_010), .jump(toMs: 10_010), .jump(toMs: 10_010)], "按句跳: 正好在一句的起点上算这一句")
    expectEqual([press(.replay, at: 9_999), press(.previous, at: 9_999), press(.next, at: 9_999)],
                [.refused(.beforeFirstLine), .refused(.beforeFirstLine), .jump(toMs: 10_010)],
                "按句跳: 第一句之前没有这句和上一句,下一句是第一句")
    expectEqual(press(.previous, at: 12_000), .jump(toMs: 10_010), "按句跳: 第一句上按上一句回到它的开头")
    expectEqual([press(.next, at: 31_000), press(.next, at: 600_000), press(.replay, at: 600_000), press(.previous, at: 31_000)],
                [.refused(.atLastLine), .refused(.atLastLine), .jump(toMs: 30_010), .jump(toMs: 14_010)],
                "按句跳: 最后一句和曲末没有下一句,不跳到歌的结尾")
    expectEqual([press(.replay, at: 25_000), press(.previous, at: 25_000), press(.next, at: 25_000)],
                [.jump(toMs: 14_010), .jump(toMs: 14_010), .jump(toMs: 30_010)],
                "按句跳: 间奏中上一句是刚唱完的那句")
    expectEqual([press(.previous, at: 19_199), press(.previous, at: 19_200)], [.jump(toMs: 10_010), .jump(toMs: 14_010)],
                "按句跳: 从让开那一刻起算间奏")
    expectEqual(S.Command.replay == .replay && press(.next, at: 0, []) == .refused(.noLyrics), true, "按句跳: 没有句子不跳")

    // ---- 跳得到的句子 ----
    let withBlank = S.playable([S.Line(startMs: 0, seekMs: 0, isBlank: true), S.Line(startMs: 1_000, seekMs: 1_000),
                                S.Line(startMs: 5_000, seekMs: 5_000, isBlank: true), S.Line(startMs: 9_000, seekMs: 9_000)],
                               durationMs: 60_000)
    expectEqual(withBlank, [S.Line(startMs: 1_000, leavesAtMs: 5_000, seekMs: 1_000), S.Line(startMs: 9_000, seekMs: 9_000)],
                "按句跳: 空行、占位行不算一句,它前面那句到它为止")
    expectEqual([press(.next, at: 2_000, withBlank), press(.previous, at: 6_000, withBlank), press(.previous, at: 9_500, withBlank)],
                [.jump(toMs: 9_010), .jump(toMs: 1_010), .jump(toMs: 1_010)], "按句跳: 跨过空行")
    expectEqual(S.playable([S.Line(startMs: 1_000, seekMs: 1_000), S.Line(startMs: 1_000, seekMs: 1_000),
                            S.Line(startMs: 70_000, seekMs: 70_000)], durationMs: 60_000).count, 1,
                "按句跳: 同一刻开始的只算一句,曲长之外的不算")
    expectEqual(S.playable([S.Line(startMs: 1_000, seekMs: -4_000), S.Line(startMs: 3_000, seekMs: -2_000),
                            S.Line(startMs: 6_000, seekMs: 1_000)], durationMs: nil).map(\.startMs), [3_000, 6_000],
                "按句跳: 位置 0 时已经唱过去的跳不到")

    // ---- 落点:扣掉偏移,落在目标那句里,不越到下一句 ----
    for offset in [-1_500, 0, 2_300] {
        let shifted = lines.map { S.Line(startMs: $0.startMs, leavesAtMs: $0.leavesAtMs, seekMs: $0.startMs - offset) }
        for (command, expected) in [(S.Command.replay, 1), (.previous, 0), (.next, 2)] {
            guard case let .jump(toMs) = press(command, at: 15_000, shifted) else {
                expectEqual(true, false, "按句跳: 偏移 \(offset) 跳得了")
                continue
            }
            expectEqual(S.spot(in: shifted, atMs: toMs + offset), .on(expected), "按句跳: 偏移 \(offset) 跳完亮的是目标那句")
            // 播放器回报的位置按浮点秒截断、早一毫秒,亮的仍是目标那句。
            expectEqual(S.spot(in: shifted, atMs: toMs + offset - 1), .on(expected), "按句跳: 偏移 \(offset) 读数早一毫秒仍在目标那句")
        }
    }
    let tight = [S.Line(startMs: 1_000, seekMs: 1_000), S.Line(startMs: 1_004, seekMs: 1_004)]
    expectEqual(S.spot(in: tight, atMs: S.seekPosition(of: 0, in: tight)), .on(0), "按句跳: 极短的一句落点不越到下一句")
    expectEqual(S.seekPosition(of: 0, in: [S.Line(startMs: 500, seekMs: -300)]), 0, "按句跳: 落点不早于开头")

    // ---- 连着按 ----
    /// 每隔 `gap` 秒按一下,播放器回报的位置一直停在按第一下之前;给出每一下跳到第几句。
    func presses(_ command: S.Command, _ n: Int, from pos: Int, gap: TimeInterval, in l: [S.Line], trackKeys: [String] = []) -> [Int?] {
        var recent: RecentSeek?
        return (0..<n).map { i in
            let at = now.addingTimeInterval(Double(i) * gap)
            let key = trackKeys.indices.contains(i) ? trackKeys[i] : "k"
            let position = recent?.position(reportedMs: pos, trackKey: key, advancing: true, now: at) ?? pos
            guard case let .jump(toMs) = S.resolve(command, in: l, atMs: position,
                                                   recentLine: recent?.lineIndex(in: l, trackKey: key, now: at)) else { return nil }
            recent = RecentSeek(trackKey: key, targetMs: toMs, at: at)
            return l.indices.first { S.seekPosition(of: $0, in: l) == toMs }
        }
    }
    // 每句 0.4 秒,比按的间隔还短:按位置数会一直回到同一句。
    let short = (0..<8).map { S.Line(startMs: 1_000 + $0 * 400, seekMs: 1_000 + $0 * 400) }
    expectEqual(presses(.previous, 3, from: 1_000 + 6 * 400 + 50, gap: 0.5, in: short), [5, 4, 3], "连着按: 三次上一句往回走三句")
    expectEqual(presses(.next, 3, from: 1_050, gap: 0.5, in: short), [1, 2, 3], "连着按: 三次下一句往后走三句")
    expectEqual(presses(.previous, 2, from: 1_000 + 6 * 400 + 50, gap: 0.5, in: short, trackKeys: ["a", "b"]), [5, 5],
                "连着按: 换了歌从位置重新数")
    let recent = RecentSeek(trackKey: "k", targetMs: 1_410, at: now)
    expectEqual([recent.lineIndex(in: short, trackKey: "k", now: now.addingTimeInterval(1)),
                 recent.lineIndex(in: short, trackKey: "k", now: now.addingTimeInterval(1.01)),
                 RecentSeek(trackKey: "k", targetMs: 1_500, at: now).lineIndex(in: short, trackKey: "k", now: now)], [1, nil, nil],
                "连着按: 只认一秒以内、跳到句首的那一次")
    /// 快退快进连着按:读数没跟上也往前累加。
    func steps(_ forward: Bool, _ n: Int, from pos: Int, gap: TimeInterval) -> [Int] {
        var recent: RecentSeek?
        return (0..<n).map { i in
            let at = now.addingTimeInterval(Double(i) * gap)
            let base = recent?.position(reportedMs: pos, trackKey: "k", advancing: true, now: at) ?? pos
            let target = NotchQuickAction.seekTarget(from: base, forward: forward, durationMs: 200_000)
            recent = RecentSeek(trackKey: "k", targetMs: target, at: at)
            return target
        }
    }
    expectEqual(steps(true, 3, from: 50_000, gap: 0.5), [60_000, 70_500, 81_000], "连着按: 快进三次累加")
    expectEqual(steps(false, 3, from: 50_000, gap: 0.5), [40_000, 30_500, 21_000], "连着按: 快退三次累加")
    expectEqual([recent.position(reportedMs: 9, trackKey: "k", advancing: false, now: now.addingTimeInterval(0.5)),
                 recent.position(reportedMs: 9, trackKey: "k", advancing: true, now: now.addingTimeInterval(1.5))], [1_410, 9],
                "连着按: 暂停着不加时间,隔久了用读数")

    // ---- 排在队里、被后一次盖过的跳转不发 ----
    let queue = SeekQueue()
    let first = queue.enqueue(.appleMusicScript)
    expectEqual(first(), false, "跳转排队: 只有一次就发")
    let second = queue.enqueue(.appleMusicScript)
    let third = queue.enqueue(.appleMusicScript)
    expectEqual([first(), second(), third()], [true, true, false], "跳转排队: 连着三次只发最后一次")
    let other = queue.enqueue(.spotifyScript)
    expectEqual([third(), other()], [false, false], "跳转排队: 换了播放器,前一次照发")
    let controller = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("LyrimuseCore/Local/MusicPlaybackController.swift"), encoding: .utf8)) ?? ""
    expectEqual(controller.components(separatedBy: "commandQueue.async {\n            guard superseded?() != true else { return }").count - 1, 2,
                "跳转排队: 脚本和 media-control 两条通路发之前都看有没有被盖过")
    expectEqual(sourceHas(controller, "let superseded = mediaControlCommand == \"seek\" ? seekQueue.enqueue(route) : nil"), true,
                "跳转排队: 只有跳转会被盖过,切歌、播放 / 暂停一次不少")

    // ---- 引擎给的句子:断句、间奏、提前亮下一句 ----
    let engine = LyricsSyncEngine()
    let yrc = """
    [1000,2000](1000,1000,0)Hello (2000,1000,0)there
    [4000,4000](4000,1000,0)one (5000,1000,0)two (6000,1000,0)three (7000,1000,0)four
    [30000,2000](30000,1000,0)after (31000,1000,0)gap
    """
    engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc, lineBreaks: .all)
    engine.offsetMs = 500
    let whole = engine.seekLines(surface: nil, revealsNextEarly: false, trackEndMs: 60_000) { $0 - 500 }
    expectEqual(whole, [S.Line(startMs: 1_000, seekMs: 500), S.Line(startMs: 4_000, leavesAtMs: 9_200, seekMs: 3_500),
                        S.Line(startMs: 30_000, seekMs: 29_500)], "按句跳取句: 没指定面按歌词行,够长的间奏才算让开")
    engine.setLayoutBudget(LineLayoutBudget(key: "t", main: .init(maxWidth: 11, measure: { CGFloat($0.count) })), for: .overlay)
    let overlay = engine.seekLines(surface: .overlay, revealsNextEarly: false, trackEndMs: 60_000) { $0 }
    let shown = engine.surfaceWindowLines(.overlay, idPrefix: "s").map(\.timeMs)
    expectEqual(overlay.map(\.startMs), shown, "按句跳取句: 按那个面断好的段")
    expectEqual(shown.count > whole.count, true, "按句跳取句: 这份样本确实拆出了更多段")
    expectEqual(overlay.filter { $0.leavesAtMs != nil }.map(\.leavesAtMs), [9_200], "按句跳取句: 拆开的一行只有最后一段后面是间奏")
    for (i, line) in overlay.enumerated() {
        expectEqual(engine.surfaceTick(.overlay, atMs: S.seekPosition(of: i, in: overlay) - 500, trackEndMs: 60_000).lineIndex, i,
                    "按句跳取句: 跳到第 \(i) 段(\(line.startMs))屏上亮的就是它")
    }
    let early = engine.seekLines(surface: .overlay, revealsNextEarly: true, trackEndMs: 60_000) { $0 }
    for t in stride(from: 900, through: 31_900, by: 100) {
        let tick = engine.surfaceTick(.overlay, atMs: t - 500, trackEndMs: 60_000)
        let expected: S.Spot = tick.lineIndex.map { tick.compactLineIndex == $0 ? .on($0) : .after($0) } ?? .beforeFirst
        if S.spot(in: early, atMs: t) != expected {
            expectEqual(S.spot(in: early, atMs: t), expected, "按句跳取句: \(t) 毫秒跟单行面显示的一致")
        }
    }

    // ---- MV 夹着插段 ----
    if let mv = MusicVideoTimeline.make(cuts: [.init(start: 0, end: 10), .init(start: 100, end: 130)], videoDurationSecs: 240,
                                        songDurationSecs: 200) {
        expectEqual([0, 50_000, 90_000, 90_001, 150_000].map(mv.videoMs(atSongMs:)), [10_000, 60_000, 100_000, 130_001, 190_000],
                    "MV 时间轴: 歌曲时间换回视频时间,跨过插段")
        expectEqual([20_000, 60_000, 135_000, 200_000].allSatisfy { mv.videoMs(atSongMs: $0 + mv.offsetMs(atVideoMs: $0)) == $0 }, true,
                    "MV 时间轴: 插段之外来回换算不变")

        // ---- 点一句歌词:落点只看那一句,跟此刻放到哪没关系 ----
        /// 视频放到 `now` 毫秒时点歌词时间轴上的各句,`steady` 是基准、单曲微调、歌词自带的那些偏移。
        func taps(_ lines: [Int], now: Int, steady: Int) -> [Int] {
            let mvOffset = mv.offsetMs(atVideoMs: now)
            let clock = LyricsPlaybackClock(totalOffsetMs: steady + mvOffset, musicVideoOffsetMs: mvOffset, timeline: mv)
            let targets = lines.map(clock.playbackMs(atLyricsMs:))
            expectEqual(targets.map(clock.lyricsMs(atPlaybackMs:)), lines, "点歌词: MV 放到 \(now)、偏移 \(steady) 时落点上唱的就是点的那句")
            return targets
        }
        for now in [3_000, 60_000, 115_000, 180_000] {
            expectEqual(taps([20_000, 80_000, 95_000, 150_000], now: now, steady: 0), [30_000, 90_000, 135_000, 190_000],
                        "点歌词: MV 放到 \(now) 时点,跨过插段加上那段、没跨过不加")
            expectEqual(taps([20_000, 80_000, 95_000, 150_000], now: now, steady: 1_500), [28_500, 88_500, 133_500, 188_500],
                        "点歌词: MV 放到 \(now) 时点,歌词偏移 +1.5 秒照样减回")
            expectEqual(taps([20_000, 80_000, 95_000, 150_000], now: now, steady: -700), [30_700, 90_700, 135_700, 190_700],
                        "点歌词: MV 放到 \(now) 时点,歌词偏移 -0.7 秒照样加回")
        }
    } else {
        expectEqual(true, false, "MV 时间轴: 样本过时长检查")
    }
    for offset in [0, 1_500, -700] {
        let song = LyricsPlaybackClock(totalOffsetMs: offset, musicVideoOffsetMs: 0, timeline: nil)
        expectEqual([20_000, 95_000].map(song.playbackMs(atLyricsMs:)), [20_000 - offset, 95_000 - offset], "点歌词: 不是 MV 时只减偏移(\(offset))")
        expectEqual([20_000, 95_000].map(song.lyricsMs(atPlaybackMs:)), [20_000 + offset, 95_000 + offset], "点歌词: 不是 MV 时只加偏移(\(offset))")
    }

    // ---- 点歌词的各处都经同一个入口换算 ----
    expectEqual(appCodeOccurrences(of: "PlaybackCoordinator.shared.seek(toLyricsMs:"),
                ["lyrimuse/LyricsManager/LyricsManagerView.swift", "lyrimuse/LyricsManager/LyricsSearchSheet.swift",
                 "lyrimuse/UI/LyricsWindowView.swift", "lyrimuse/UI/LyricsWindowView.swift",
                 "lyrimuse/UI/NotchExpandedLyricList.swift", "lyrimuse/WebLyrics/WebLyricsScreen.swift"],
                "点歌词接线: 歌词窗口两版、灵动岛、副屏、歌词管理、搜索候选都交歌词时间")
    expectEqual(["- PlaybackCoordinator.shared.currentLyricsOffsetMs", "- highlight.offsetMs", "seek(toMs: max(0,"].flatMap(appCodeOccurrences(of:)), [],
                "点歌词接线: 没有哪一处自己减偏移再按播放位置跳")
    let playbackSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift"), encoding: .utf8)) ?? ""
    expectEqual(sourceHas(sourceBody("public func seek(toLyricsMs ms: Int, totalOffsetMs: Int? = nil) -> Bool {", in: playbackSource),
                          "seek(toMs: lyricsClock(totalOffsetMs: totalOffsetMs).playbackMs(atLyricsMs: ms))")
                && sourceHas(playbackSource, "LyricsPlaybackClock(totalOffsetMs: totalOffsetMs ?? currentLyricsOffsetMs, musicVideoOffsetMs: musicVideoOffsetMs,\n timeline: activeMusicVideoTimeline, heardOffsetMs: heard.isEmpty ? 0 : heardOffsetMs, heard: heard,")
                && sourceHas(playbackSource, "seekMs: clock.playbackMs(atLyricsMs:)),"), true,
                "点歌词接线: 点歌词和按句跳用同一份换算,带上 MV 时间轴")
}
