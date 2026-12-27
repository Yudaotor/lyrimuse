import Foundation
@testable import LyrimuseCore

private typealias A = ReampSessionAnchor

/// 一行:歌名、位置、锚点时刻、在不在放、到达时刻(时刻都取相对秒数);`title` 为 nil 是会话空了。
private struct Row {
    var title: String?
    var elapsed: Double?
    var at: Double
    var playing: Bool
    var arrived: Double
    init(_ title: String?, _ elapsed: Double?, _ at: Double, _ playing: Bool, _ arrived: Double) {
        self.title = title
        self.elapsed = elapsed
        self.at = at
        self.playing = playing
        self.arrived = arrived
    }
}

/// reAMP 补报时位置没跟上的锚点:起点按翻「在放」那一刻算、暂停着换歌的从停住位置算、没翻「在放」的按固定值;准的、拖动的不动;
/// 解码和单问两条路都接。行照真机录到的(1.7.0 与 2.1.0)。
@MainActor
func runReampSessionAnchorTests() {
    /// 最后一行那份锚点往前挪了多少(毫秒)。
    func lead(_ rows: [Row]) -> Int {
        var state = A.State()
        var was: Bool?
        for row in rows {
            defer { was = row.playing }
            guard let title = row.title else {
                state = A.left(state, emptiedAt: row.arrived)
                continue
            }
            state = A.next(state, line: .init(title: title, anchor: row.elapsed.map { .init(elapsed: $0, at: row.at) }, playing: row.playing,
                                              started: row.playing && was == false, arrivedAt: row.arrived))
        }
        guard let last = rows.last, let elapsed = last.elapsed else { return 0 }
        return Int(((last.at - A.moved(elapsed: elapsed, at: last.at, state: state)) * 1000).rounded())
    }

    // ---- 要挪的 ----
    let reopened = [Row("C", 0, 1.314, true, 1.365), Row("C", 0, 1.314, false, 7.37), Row("C", 0, 1.314, true, 7.381)]
    expectEqual(lead(reopened + [Row("C", 0.08, 7.985, true, 8.003)]), 524, "reAMP 锚点: 2.1.0 放着重开同一首")
    expectEqual(lead([Row("1", 0, 13.222, true, 13.269), Row("1", 0, 13.222, false, 25.289), Row("1", 0, 13.222, true, 25.301),
                      Row("1", 0.087, 25.885, true, 25.897)]), 497, "reAMP 锚点: 2.1.0 单曲循环绕回")
    expectEqual(lead([Row("别家", 247.4, -9, false, 0), Row(nil, nil, 0, false, 1.302), Row("1", 0.082, 1.891, true, 1.909)]), 507,
                "reAMP 锚点: 刚接手会话的第一首按会话空了那一刻起算")
    expectEqual(lead([Row("3", 0, 16.175, true, 16.194), Row("3", 0, 16.175, false, 21.188), Row("3", 5.005, 21.188, false, 21.2),
                      Row("3", 5.005, 23.176, false, 23.18), Row("3", 5.005, 23.176, true, 23.223), Row("4", 0.085, 23.745, true, 23.755)]), 437,
                "reAMP 锚点: 2.1.0 暂停着按下一首,从 0 起算")
    let parkedNext = [Row("1", 0, 1.406, true, 1.438), Row("1", 0, 1.406, false, 5.55), Row("1", 4.135, 6.908, false, 6.918),
                      Row("1", 4.135, 8.408, false, 8.417), Row("1", 4.135, 8.408, true, 8.555)]
    expectEqual(lead(parkedNext + [Row("2", 4.488, 9.068, true, 9.081)]), 160, "reAMP 锚点: 1.7.0 暂停着按下一首从停住位置接着放,从那里起算")
    expectEqual(lead([Row("1", 0.483, 1.781, true, 1.805), Row("2", 0.092, 7.701, true, 7.711)]), 423, "reAMP 锚点: 1.7.0 放着按下一首、没翻在放")
    expectEqual(lead([Row("1", 0, 0.1, false, 0.1), Row("1", 0, 0.1, true, 0.2), Row("1", 0.483, 0.69, true, 0.7), Row("2", 0.092, 7.701, true, 7.711)]),
                423, "reAMP 锚点: 早就过了的那次翻在放不算数")
    expectEqual(lead([Row("C", 17.32, 1, true, 1), Row("C", 17.32, 1, false, 5), Row("C", 22.1, 6, false, 6), Row("C", 22.1, 6, true, 10),
                      Row("C", 22.18, 10.6, true, 10.61)]), 520, "reAMP 锚点: 恢复播放补报的那份没跟上,从停住位置起算")

    // ---- 准的不动 ----
    expectEqual(lead([Row("B", 16.44, -19.7, false, 0.07), Row("B", 16.44, -19.7, true, 1.26), Row("1", 0.088, 1.303, true, 1.338)]), 0,
                "reAMP 锚点: 紧跟着翻在放来的 0.088 是准的")
    expectEqual(lead(reopened + [Row("C", 0.485, 7.87, true, 7.88)]), 0, "reAMP 锚点: 走够了的不动")
    expectEqual(lead(reopened + [Row("C", 0.09, 8.79, true, 8.8)]), 0, "reAMP 锚点: 离翻在放太久的不算补报")
    expectEqual(lead([Row("C", 0.6, 1.8, true, 1.8), Row("C", 0.055, 5.28, true, 5.289)]), 0, "reAMP 锚点: 拖回开头不动")
    expectEqual(lead([Row("1", 0.483, 1.781, true, 1.805), Row("2", 0, 6.1, true, 6.11)]), 0, "reAMP 锚点: 换歌报 0 的不动")
    expectEqual(lead([Row("1", 0.483, 1.781, true, 1.805), Row("2", 0.245, 7.701, true, 7.711)]), 0, "reAMP 锚点: 换歌那份位置超出范围的不动")
    expectEqual(lead([Row("1", 0.092, 7.701, true, 7.711)]), 0, "reAMP 锚点: 第一次见到、不知道怎么开播的不动")
    // 放着时的旧锚点(0.485)不是停住位置:新一首准的 0.486 比它多不了多少,不能当成没跟上。
    expectEqual(lead([Row("1", 0.485, 1.668, true, 1.682), Row("1", 0.485, 1.668, false, 6.19), Row("1", 0.485, 1.668, true, 6.194),
                      Row("2", 0.486, 6.679, true, 6.687)]), 0, "reAMP 锚点: 一直在放时那份旧锚点不当停住位置")
    expectEqual(lead([Row("C", 17.32, 1, true, 1), Row("C", 17.32, 1, false, 5), Row("C", 22.1, 6, false, 6), Row("C", 22.1, 6, true, 10),
                      Row("C", 22.69, 10.6, true, 10.61)]), 0, "reAMP 锚点: 恢复播放补报准的不动")
    expectEqual(lead([Row("C", 17.32, 1, true, 1), Row("C", 17.32, 1, false, 5), Row("C", 22.1, 6, false, 6), Row("C", 22.1, 6, true, 10),
                      Row("C", 60.1, 10.6, true, 10.61)]), 0, "reAMP 锚点: 恢复后跟着拖到别处的不动")
    expectEqual(lead([Row("C", 17.32, 1, true, 1), Row("C", 17.32, 1, false, 5), Row("C", 22.1, 6, false, 6), Row("C", 22.1, 6, true, 10),
                      Row("C", 5, 10.6, true, 10.61)]), 0, "reAMP 锚点: 恢复后跟着拖回前面的不动")
    // 恢复后先来一份准时锚点(+20ms),之后同一首往回拖或往前小拖都是跳转,不当补报。
    let resumedTimely = [Row("C", 17.32, 1, true, 1), Row("C", 17.32, 1, false, 5), Row("C", 64, 6, false, 6), Row("C", 64, 6, true, 10),
                         Row("C", 64.02, 10.02, true, 10.03)]
    expectEqual([lead(resumedTimely + [Row("C", 0.05, 10.6, true, 10.61)]), lead(resumedTimely + [Row("C", 0, 10.6, true, 10.61)]),
                 lead(resumedTimely + [Row("C", 64.2, 10.6, true, 10.61)]), lead(resumedTimely + [Row("C", 30, 10.6, true, 10.61)])],
                [0, 0, 0, 0], "reAMP 锚点: 恢复后来过准时锚点、再跳转的都不动")
    // 2.1.0 暂停着按下一首、准时报的那份从 0 走起(比停住位置小):之后往回拖同样是跳转。
    let nextTimely = [Row("1", 0, 1.4, true, 1.44), Row("1", 0, 1.4, false, 5.5), Row("1", 4.025, 6.9, false, 6.91), Row("1", 4.025, 6.9, true, 8.0),
                      Row("2", 0.085, 8.096, true, 8.11)]
    expectEqual([lead(nextTimely + [Row("2", 0, 8.6, true, 8.61)]), lead(nextTimely)], [0, 0], "reAMP 锚点: 暂停着换歌来过准时锚点、再跳回开头的不动")
    // 1.7.0 暂停着换歌先报一份「从 0 起」,补报那份仍按停住位置核。
    expectEqual(lead(Array(nextTimely.dropLast()) + [Row("2", 0, 8.002, true, 8.01), Row("2", 4.378, 8.513, true, 8.52)]), 160,
                "reAMP 锚点: 先报的那份从 0 起不算准时,后面没跟上的补报照挪")
    expectEqual(lead(reopened + [Row("C", 0.02, 7.6, true, 7.61)]), 0, "reAMP 锚点: 离翻在放太近的不算补报")
    expectEqual(lead(reopened + [Row("C", 0.08, 7.985, false, 8.003)]), 0, "reAMP 锚点: 停着时的不动")

    // ---- 事件流漏了一行,轮询读到的那份照样判 ----
    do {
        /// 先走完 `rows`,再由轮询读到一份,挪了多少(毫秒)。
        func polledLead(_ rows: [Row], _ elapsed: Double?, _ at: Double) -> Int {
            var state = A.State()
            var was: Bool?
            for row in rows {
                state = A.next(state, line: .init(title: row.title ?? "", anchor: row.elapsed.map { .init(elapsed: $0, at: row.at) },
                                                  playing: row.playing, started: row.playing && was == false, arrivedAt: row.arrived))
                was = row.playing
            }
            state = A.polled(state, elapsed: elapsed, at: at)
            return Int(((at - A.moved(elapsed: elapsed, at: at, state: state)) * 1000).rounded())
        }
        let resumed = [Row("3", 0, 16.108, true, 16.116), Row("3", 0, 16.108, false, 21.117), Row("3", 5.005, 22.136, false, 22.148),
                       Row("3", 5.005, 22.136, true, 23.125)]
        expectEqual([polledLead(resumed, 0.084, 23.652), polledLead(resumed, 0.5, 23.652), polledLead(resumed, 5.005, 22.136),
                     polledLead(resumed, 0.084, 25.2), polledLead(resumed, nil, 23.652), polledLead(Array(resumed.dropLast()), 0.084, 23.652),
                     polledLead([Row("3", 0.483, 1.781, true, 1.805)], 0.092, 7.701)],
                    [443, 0, 0, 0, 0, 0, 0], "reAMP 锚点: 事件流没收到换歌那行时按轮询读到的那份判,准的、太晚的、停着的不动")
        let reopenedLate = reopened + [Row("C", 0.08, 7.985, true, 8.003)]
        expectEqual([polledLead(reopenedLate, 0.08, 7.985), polledLead(reopenedLate, 0.485, 7.87)], [524, 0],
                    "reAMP 锚点: 事件流判过的轮询再读到,结果一样")
    }

    // ---- 流监听记下,解码与单问换掉;焦点让给别家再还回来还认得 ----
    do {
        let ours = PlaybackPlayer.reamp.bundleIdentifier
        func stamp(_ at: Double) -> String { MediaControlMicros.timestampString((1000 + at) * 1_000_000) ?? "" }
        func note(_ bundleID: String?, _ elapsed: Double, _ at: Double, playing: Bool, was: Bool?, arrived: Double) {
            var merged: [String: Any] = ["title": "C", "elapsedTime": NSNumber(value: elapsed), "timestamp": stamp(at)]
            merged["bundleIdentifier"] = bundleID
            A.noteStreamLine(merged: merged, wasPlaying: was, playing: playing, arrivedAt: Date(timeIntervalSince1970: 1000 + arrived))
        }
        note(ours, 0, 1.314, playing: true, was: false, arrived: 1.365)
        note(ours, 0, 1.314, playing: false, was: true, arrived: 7.37)
        note(ours, 0, 1.314, playing: true, was: false, arrived: 7.4)
        note(ours, 0.08, 7.985, playing: true, was: true, arrived: 8.003)
        let moved = stamp(7.48)
        let seen = A.shifted(bundleID: ours, elapsed: 0.08, timestamp: stamp(7.985))
        let foreign = A.shifted(bundleID: PlaybackPlayer.vox.bundleIdentifier, elapsed: 0.08, timestamp: stamp(7.985))
        note(PlaybackPlayer.spotify.bundleIdentifier, 3, 20, playing: true, was: true, arrived: 20)
        note(nil, 3, 20, playing: false, was: true, arrived: 21)
        let returned = A.shifted(bundleID: ours, elapsed: 0.08, timestamp: stamp(7.985))
        let later = A.shifted(bundleID: ours, elapsed: 12, timestamp: stamp(30))
        let again = A.shifted(bundleID: ours, elapsed: 0.08, timestamp: stamp(7.985))
        expectEqual([seen, foreign, returned, later, again], [moved, stamp(7.985), moved, stamp(30), moved],
                    "reAMP 锚点: 只换认出来的那一份,别家占过焦点、读过别的锚点还认得")

        // 事件流只看到翻「在放」,补报那份一次由解码先读到,一次由单问先读到。
        func restart(_ at: Double) {
            note(ours, 12, 30, playing: true, was: true, arrived: at - 2)
            note(ours, 12, 30, playing: false, was: true, arrived: at - 1)
            note(ours, 12, 30, playing: true, was: false, arrived: at)
        }
        restart(41)
        let decoded = A.shifted(bundleID: ours, elapsed: 0.08, timestamp: stamp(41.58)).flatMap(MyGoSessionAnchor.seconds) ?? 0
        restart(51)
        let payload = SafeSerialization.jsonData(["bundleIdentifier": ours, "anchorElapsedTime": 0.08, "timestamp": 1051.58] as [String: Any]) ?? Data()
        let asked = ((try? JSONSerialization.jsonObject(with: A.shiftedPayload(payload))) as? [String: Any])?["timestamp"] as? NSNumber
        expectEqual([decoded, asked?.doubleValue ?? 0].map { Int(($0 * 1000).rounded()) }, [1_041_080, 1_051_080],
                    "reAMP 锚点: 事件流漏掉的那份,解码和单问哪个先读到都挪")
        note(ours, 0, 1.314, playing: true, was: false, arrived: 1.365)
        note(ours, 0, 1.314, playing: false, was: true, arrived: 7.37)
        note(ours, 0, 1.314, playing: true, was: false, arrived: 7.4)
        note(ours, 0.08, 7.985, playing: true, was: true, arrived: 8.003)

        // 轮询先读到没挪的那份、再读到挪过的:不当重发,别的播放器和时刻更晚的照旧算。
        func republished(_ bundleID: String, _ at: Double) -> Bool {
            MediaControlClient.isStaleAnchorRepublish(
                last: .init(track: "C", elapsed: 0.08, timestamp: stamp(7.985), instant: Date(timeIntervalSince1970: 1007.985)),
                track: "C", elapsed: 0.08, timestamp: stamp(at), duration: 150, bundleID: bundleID, now: Date(timeIntervalSince1970: 1009))
        }
        expectEqual([republished(ours, 7.48), republished(ours, 8.5), republished(PlaybackPlayer.vox.bundleIdentifier, 7.48)],
                    [false, true, true], "reAMP 锚点: 挪过之后更早的那份不当重发")

        func probed(_ bundleID: String, playing: Bool) -> [Double] {
            let payload = SafeSerialization.jsonData(["bundleIdentifier": bundleID, "title": "C", "playing": playing, "anchorElapsedTime": 0.08,
                                                      "timestamp": 1007.985, "elapsedTime": 5.08] as [String: Any]) ?? Data()
            let object = (try? JSONSerialization.jsonObject(with: A.shiftedPayload(payload))) as? [String: Any]
            return ["timestamp", "elapsedTime"].map { (((object?[$0] as? NSNumber)?.doubleValue ?? 0) * 1000).rounded() }
        }
        expectEqual([probed(ours, playing: true), probed(ours, playing: false), probed(PlaybackPlayer.vox.bundleIdentifier, playing: true)],
                    [[1_007_480, 5585], [1_007_480, 5080], [1_007_985, 5080]], "reAMP 锚点: 单问那份时刻和此刻的位置一起换")
    }

    // ---- 接线 ----
    let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local")
    func source(_ name: String) -> String { (try? String(contentsOf: core.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    let client = source("MediaControlClient.swift")
    expectEqual([sourceHas(source("MediaControlStreamWatcher.swift"),
                           "ReampSessionAnchor.noteStreamLine(merged: digest.merged, wasPlaying: wasPlaying, playing: lastPlaying, arrivedAt: arrivedAt)"),
                 sourceHas(client, "let reampTimestamp = ReampSessionAnchor.shifted("),
                 sourceHas(client, "playing: playing, elapsed: ytmRs.elapsed.map { $0 - reampStream.offset }, timestamp: reampTimestamp, rate: plexamp.rate,"),
                 sourceHas(source("NowPlayingClientsProbe.swift"), "let data = ReampStreamSession.adaptedPayload(ReampSessionAnchor.shiftedPayload(")],
                [true, true, true, true], "reAMP 锚点接线: 流监听、主路解码、单问")
    expectEqual(sourceHas(client, "ReampSessionAnchor.noteOwnSeek()"), true, "reAMP 锚点接线: 自己发跳转时清起播记录")
}
