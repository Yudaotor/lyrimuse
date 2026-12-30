import Foundation
@testable import LyrimuseCore

private typealias S = ReampStreamSession

/// reAMP 2.x 放网络电台:会话里挂着上一首的时长、换标题进度不归零,换成没有时长、按标题起算。读数照真机录到的(1.7.0 与 2.1.0)。
@MainActor
func runReampStreamSessionTests() {
    let t0 = Date(timeIntervalSince1970: 9_000)
    /// 逐份喂进去,返回每一份的「是不是流、进度减多少(毫秒)」。`opened`:那时开没开着本地媒体文件。
    func feed(_ rows: [(title: String, duration: Double?, elapsed: Double?, playing: Bool, at: Double, opened: Bool?)]) -> [String] {
        var state = S.State()
        return rows.map { row in
            state = S.next(state, reading: .init(title: row.title, duration: row.duration, elapsed: row.elapsed, playing: row.playing),
                           now: t0.addingTimeInterval(row.at), openedLocalMedia: { row.opened })
            return state.inStream ? "流 \(Int((S.offset(state) * 1000).rounded()))" : "歌 \(Int((S.offset(state) * 1000).rounded()))"
        }
    }
    let connecting = "[connecting to host] http://127.0.0.1:18765/radio"
    let one = "台 - 第一段 (Lyrimuse Test Radio)", two = "台 - 第二段 (Lyrimuse Test Radio)", three = "台 - 第三段 (Lyrimuse Test Radio)"

    expectEqual(feed([("王菲 - 红豆", 256, 68.115, false, 0, true), (connecting, 256, 0, false, 0.5, false), (connecting, 256, 0, true, 0.7, false),
                      (one, 256, 0.087, true, 1.2, false), (two, 256, 16.363, true, 17, false), (two, 256, 16.363, true, 30, false),
                      (three, 256, 36.325, true, 37, false), (three, 256, 50, false, 51, false), ("Click C", 150, 0, true, 60, true)]),
                ["歌 0", "流 0", "流 0", "流 87", "流 16363", "流 16363", "流 36325", "流 36325", "歌 0"],
                "reAMP 电台: 2.1.0 先放过本地歌,从连接那一拍起都是流,每个标题从出现那一刻起算,换回本地歌就不是")
    expectEqual(feed([(connecting, nil, 0, true, 0, false), (two, nil, 16.21, true, 16, false), (three, nil, 36.168, true, 36, false),
                      ("Click C", 150, 0, true, 45, true), (connecting, 150, 0, false, 58, true), (two, 150, 15.863, true, 74, false)]),
                ["流 0", "流 16210", "流 36168", "歌 0", "流 0", "流 15863"], "reAMP 电台: 2.1.0 冷启动直接开台没有时长,进度照样不归零")
    expectEqual(feed([(connecting, nil, 0, true, 0, false), (one, nil, 0, true, 0.5, false), (two, nil, 0, true, 16, false),
                      (two, nil, 12, false, 28, false)]),
                ["流 0", "流 0", "流 0", "流 0"], "reAMP 电台: 1.7.0 换标题归零的不动")
    expectEqual(feed([(one, nil, 30, true, 0, nil), (one, nil, 4, true, 5, nil)]), ["流 30000", "流 4000"],
                "reAMP 电台: 同一个标题进度往回走的,起点跟着往回,不出负数")
    expectEqual(feed([(connecting, 256, 0, true, 0, false), (one, 256, 0.1, true, 1, false), ("另一首", 256, 0, true, 9, true)]).last, "歌 0",
                "reAMP 电台: 换成时长一样的本地歌,按它开着文件认出来")
    expectEqual(feed([(connecting, 256, 0, true, 0, false), (one, 256, 0.1, true, 1, nil)]).last, "流 100",
                "reAMP 电台: 看见过连接那一拍、读不到开着的文件时照旧算流")
    expectEqual(feed([(connecting, 256, 0, true, 0, false), (one, 256, 0.1, true, 1, false), ("另一首", 150, 0, true, 9, nil)]).last, "歌 0",
                "reAMP 电台: 换成时长不一样的歌,读不到开着的文件也不算流")
    expectEqual(feed([(connecting, 256, 0, true, 0, false), (one, nil, 0.1, true, 1, false), ("另一首", 256, 0, true, 9, nil)]).last, "歌 0",
                "reAMP 电台: 时长已经没了的,之前挂着的那个数不再认")
    // 没看见连接那一拍。
    expectEqual(feed([(two, 256, 16.363, true, 0, false), (two, 256, 16.363, true, 1.9, false), (two, 256, 16.363, true, 2, false)]),
                ["歌 0", "歌 0", "流 16363"], "reAMP 电台: 半路看到的,末尾带台名、没开着文件,连着 2 秒才算流")
    expectEqual(feed([(two, 256, 16.363, true, 0, false), (three, 256, 36, true, 1.9, false), (three, 256, 36, true, 3, false),
                      (three, 256, 36, true, 3.9, false)]).map { String($0.prefix(1)) }, ["歌", "歌", "歌", "流"],
                "reAMP 电台: 半路看到的换了标题重新数")
    expectEqual(feed([(two, 256, 16, true, 0, false), (two, 256, 16, true, 1, true), (two, 256, 16, true, 2.5, false)]).last, "歌 0",
                "reAMP 电台: 中间开过文件的重新数")
    expectEqual(feed([("台 - 没有台名", 256, 258.1, true, 0, false), ("台 - 没有台名", 256, 258.1, true, 2, false)]).last, "流 258100",
                "reAMP 电台: 不带台名的,进度超过时长也算")
    for (row, why) in [(("歌手 - 歌名 (Live)", 256.0, 3.0, true, true as Bool?), "开着文件的本地歌"),
                       (("歌手 - 歌名 (Live)", 256.0, 3.0, true, nil as Bool?), "读不到开着的文件"),
                       (("歌手 - 歌名 (Live)", 256.0, 3.0, false, false as Bool?), "没在放的"),
                       (("歌手 - 歌名", 256.0, 257.0, true, false as Bool?), "没带括号、没超过时长"),
                       (("歌手 - 歌名 (http://www.example.com)", 256.0, 3.0, true, true as Bool?), "标签里带网址的本地歌")] {
        expectEqual(feed([(row.0, row.1, row.2, row.3, 0, row.4), (row.0, row.1, row.2, row.3, 60, row.4)]), ["歌 0", "歌 0"],
                    "reAMP 电台: \(why)不算流")
    }
    expectEqual(["/a/b.MP3", "/a/b.mkv", "/a/b.caf", "/a/playlist.m3u", "/a/MediaLibrary.rmldb", "/a/b"].map(S.isLocalMedia),
                [true, true, true, false, false, false], "reAMP 电台: 本地媒体文件的扩展名")

    // ---- 单问那条路整条走一遍:解码 → 拆标题 → 延迟线 ----
    do {
        S.reset()
        PlayerTitleSplit.resetStreamDelayLine()
        defer { S.reset(); PlayerTitleSplit.resetStreamDelayLine() }
        func read(_ title: String, _ anchor: Double, _ now: Double, at: Double, bundleID: String = PlaybackPlayer.reamp.bundleIdentifier)
            -> MediaControlSnapshot? {
            let payload = SafeSerialization.jsonData(["bundleIdentifier": bundleID, "title": title, "playing": true, "duration": 256.0,
                                                      "anchorElapsedTime": anchor, "timestamp": 9_000 + at - (now - anchor), "elapsedTime": now]
                                                     as [String: Any]) ?? Data()
            return NowPlayingClientsProbe.decodeSnapshot(payload)?.snapshot
        }
        func shown(_ s: MediaControlSnapshot?, at: Double) -> String {
            guard let s else { return "无" }
            if PlayerTitleSplit.streamPlaceholder(bundleID: s.bundleIdentifier, title: s.title, artist: s.artist, duration: s.duration,
                                                  playing: s.playing) { return "不是歌" }
            let out = PlayerTitleSplit.applied(to: s, now: t0.addingTimeInterval(at))
            return "\(out?.artist ?? "")|\(out?.title ?? "")|\(out?.duration.map { "\($0)" } ?? "-")|"
                + (out?.elapsedTime.map { "\(Int(($0 * 10).rounded()))" } ?? "-")
        }
        expectEqual([shown(read(connecting, 0, 0.2, at: 0), at: 0), shown(read(one, 0.087, 5.087, at: 5), at: 5),
                     shown(read(two, 16.363, 17.363, at: 17), at: 17), shown(read(two, 16.363, 26.363, at: 26), at: 26)],
                    ["不是歌", "台|第一段|-|-", "台|第一段|-|-", "台|第二段|-|71"],
                    "reAMP 电台 出口: 跟 1.7.0 一样,连接那拍不是歌、台名去掉、没有时长、换标题晚 2.9 秒、进度从出声起算")
        let other = read(one, 1, 2, at: 0, bundleID: PlaybackPlayer.vox.bundleIdentifier)
        expectEqual([other?.duration, other?.elapsedTime, other?.anchorElapsedTime], [256, 2, 1], "reAMP 电台: 别的播放器原样")
        let main = S.adapted(bundleID: PlaybackPlayer.vox.bundleIdentifier, title: one, duration: 256, elapsed: 1, playing: true, pid: nil)
        expectEqual([main.duration, main.offset], [256, 0], "reAMP 电台: 主路上别的播放器也原样")
    }

    // ---- 接线 ----
    let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local")
    func source(_ name: String) -> String { (try? String(contentsOf: core.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    let client = source("MediaControlClient.swift")
    expectEqual([sourceHas(source("MediaControlStreamWatcher.swift"), "ReampStreamSession.noteStreamLine(merged: digest.merged, playing: lastPlaying)"),
                 sourceHas(client, "let reampStream = ReampStreamSession.adapted("),
                 sourceHas(client, "duration = reampStream.duration"),
                 sourceHas(client, "elapsed: ytmRs.elapsed.map { $0 - reampStream.offset }, timestamp: reampTimestamp,")],
                [true, true, true, true], "reAMP 电台接线: 流监听、主路解码")
}
