import Foundation
@testable import LyrimuseCore

private typealias A = SodaSessionAnchor

/// 汽水音乐开播那份锚点挪回真起点:换歌的两三份、只报一份、重报、绕回、跳回 0 秒、重启,和接线契约。
@MainActor
func runSodaAnchorTests() {
    let soda = PlaybackPlayer.soda.bundleIdentifier
    let lag = A.startLagSecs
    let t0 = 1_798_000_000.0
    func frame(_ title: String, by artist: String = "甲", duration: Double? = 200, _ elapsed: Double, _ at: Double) -> A.Frame {
        A.Frame(title: title, artist: artist, album: "\(artist)的专辑", duration: duration, elapsed: elapsed, at: t0 + at)
    }
    /// 依次喂帧(每份晚 0.03 秒读到,读到的时刻只往后走),返回每份交出去的(位置, 相对 t0 的时刻)。
    func feed(_ frames: [(A.Frame, Bool)], from state: A.State = A.State(), late: Double = 0.03) -> (out: [(Double, Double)], state: A.State) {
        var state = state
        var now = 0.0
        var out: [(Double, Double)] = []
        for (f, moving) in frames {
            now = max(now, f.at + late)
            let r = A.fill(f, moving: moving, now: now, state: state)
            state = r.state
            out.append((r.elapsed, r.at - t0))
        }
        return (out, state)
    }
    func same(_ a: (Double, Double), _ elapsed: Double, _ at: Double) -> Bool { abs(a.0 - elapsed) < 0.0005 && abs(a.1 - at) < 0.0005 }
    /// 上一首放到一半(锚点在开头)。
    let before = feed([(frame("旧歌", 0, 0), true)]).state

    // ---- 换歌 ----
    do {
        let a = frame("新歌", 0, 100), b = frame("新歌", by: "乙", duration: 180, 0, 100.534), c = frame("新歌", by: "乙", duration: 180, 0, 101.2)
        let run = feed([(a, true), (b, true), (b, true), (c, true), (c, true)], from: before)
        expectEqual([same(run.out[0], 0, 100), same(run.out[1], 0, 100.534 - lag), same(run.out[2], 0, 100.534 - lag),
                     same(run.out[3], 0, 100.534 - lag), same(run.out[4], 0, 100.534 - lag)], [true, true, true, true, true],
                    "汽水换歌: 只换歌名的那份位置给 0、开播那份往前挪、重报的沿用同一份")
        let sameArtist = feed([(frame("新歌", 0, 100), true), (frame("新歌", duration: 180, 0, 100.534), true)], from: before)
        expectEqual(same(sameArtist.out[1], 0, 100.534 - lag), true, "汽水换歌: 同歌手同专辑照样挪")
        let alone = feed([(frame("新歌", by: "乙", duration: 60, 0, 100), true), (frame("新歌", by: "乙", duration: 60, 0, 100.8), true)], from: before)
        expectEqual([same(alone.out[0], 0, 100 - lag), same(alone.out[1], 0, 100 - lag)], [true, true], "汽水换歌: 没有第一份时照样挪,重报的沿用")
        let tiny = feed([(b, true), (frame("新歌", by: "乙", duration: 180, 0.004, 101.2), true)], from: before)
        expectEqual(same(tiny.out[1], 0.004, 100.534 - lag), true, "汽水换歌: 重报的那份位置是 0.004 也算重报")
        let slow = feed([(b, true), (frame("新歌", by: "乙", duration: 180, 0, 108.33), true)], from: before)
        let restarted = feed([(b, true), (frame("新歌", by: "乙", duration: 180, 0, 111), true)], from: before)
        expectEqual([same(slow.out[1], 0, 100.534 - lag), same(restarted.out[1], 0, 111)], [true, true],
                    "汽水换歌: 隔 7.8 秒才来的还是重报,10 秒以上的才是跳回开头")
        let offset = feed([(a, true), (frame("新歌", by: "乙", duration: 180, 0.054, 100.55), true)], from: before)
        expectEqual(same(offset.out[1], 0.054, 100.55 - lag), true, "汽水换歌: 开播那份位置是 0.054 的照样挪")
        let sameLength = feed([(frame("新歌", by: "乙", 0, 100), true)], from: before), sameCredits = feed([(frame("新歌", duration: 180, 0, 100), true)], from: before)
        expectEqual([sameLength.state.torn == nil, sameCredits.state.torn == nil], [true, true], "汽水换歌: 位置 0、歌手或时长已经是新歌的,不等下一份")
        // 旧歌放到半路跳过,第一份带着旧位置。
        let sought = feed([(frame("旧歌", 90, 40), true)], from: before).state
        let carried = feed([(frame("新歌", 90, 100), true), (b, true)], from: sought)
        expectEqual([same(carried.out[0], 0, 100), same(carried.out[1], 0, 100.534 - lag)], [true, true], "汽水换歌: 第一份带的旧位置不当新歌的位置")
        // 试听段时长都是 60 秒、同歌手同专辑:一直等不来下一份。
        let torn = frame("新歌", 0, 100)
        let first = A.fill(torn, moving: true, now: torn.at + 0.1, state: before)
        let waited = A.fill(torn, moving: true, now: torn.at + A.tornMaxAgeSecs + 0.1, state: first.state)
        let again = A.fill(torn, moving: true, now: torn.at + 5, state: waited.state)
        let settled = abs(waited.at - (torn.at - lag)) < 0.0005
        expectEqual([first.at == torn.at, settled, again.at == waited.at, first.state.last == before.last, first.state.start == before.start],
                    [true, true, true, true, true],
                    "汽水换歌: 只换歌名的那份等不来下一份就当开播锚点,等的时候不改状态")
        let trial = feed([(torn, true), (torn, true), (frame("新歌", 0, 100.534), true), (frame("新歌", 0, 101.2), true)], from: before)
        expectEqual([same(trial.out[1], 0, 100), same(trial.out[2], 0, 100.534 - lag), same(trial.out[3], 0, 100.534 - lag), trial.state.torn == nil],
                    [true, true, true, true], "汽水换歌: 开播那份也只有歌名不一样时当场挪,重报的沿用")
        // 流和轮询各读各的:开播那份之后又读到第一份、上一首那份。
        let late = feed([(a, true), (b, true), (a, true), (b, true)], from: before)
        expectEqual([same(late.out[2], 0, 100), same(late.out[3], 0, 100.534 - lag)], [true, true], "汽水换歌: 晚到的旧帧不改挪好的那份")
        // 流已经走到新歌,轮询手里还是上一首(锚点在一两分钟前)。
        let old = frame("旧歌", 0, 0)
        let behind = feed([(a, true), (old, true), (b, true), (old, true), (c, true), (old, true)], from: before)
        expectEqual([same(behind.out[1], 0, -lag), same(behind.out[2], 0, 100.534 - lag), same(behind.out[3], 0, -lag),
                     same(behind.out[4], 0, 100.534 - lag)], [true, true, true, true], "汽水换歌: 中途读到上一首的旧帧,照上一首挪、不当换歌")
        let clockBack = feed([(frame("新歌", by: "乙", 0, -5000), true)], from: before)
        expectEqual(same(clockBack.out[0], 0, -5000 - lag), true, "汽水换歌: 系统时钟往回调过,重新开始认")
    }

    // ---- 刚报过一份就按下一首:第一份压后才发,带着新歌手 ----
    do {
        let lateLag = A.lateStartLagSecs, heldLag = A.heldBackLagSecs, pairLag = A.heldBackPairLagSecs
        let playing = feed([(frame("旧歌", 193, 100), true)], from: before).state
        let ending = feed([(frame("旧歌", 197.7, 104.7), true)], from: playing).state
        let d = frame("新歌", by: "乙", 197.7, 105.3), b = frame("新歌", by: "乙", duration: 180, 0, 105.884)
        let c = frame("新歌", by: "乙", duration: 180, 0, 106.9)
        let old = feed([(d, true), (d, true), (b, true), (b, true), (c, true)], from: ending)
        expectEqual([same(old.out[0], 0, 105.3), same(old.out[1], 0, 105.3), same(old.out[2], 0, 105.884 - lateLag),
                     same(old.out[3], 0, 105.884 - lateLag), same(old.out[4], 0, 105.884 - lateLag)], [true, true, true, true, true],
                    "汽水压后换歌: 第一份带着旧位置时不当新歌的位置,第二份按晚的那个量挪,重报的沿用")
        func zero(_ at: Double) -> A.Frame { frame("新歌", by: "乙", duration: 180, 0, at) }
        let z = zero(105.3)
        let pair = feed([(z, true), (z, true), (b, true), (z, true), (c, true)], from: ending)
        expectEqual([same(pair.out[0], 0, 105.3 - heldLag), same(pair.out[1], 0, 105.3 - heldLag), same(pair.out[2], 0, 105.3 - pairLag),
                     same(pair.out[4], 0, 105.3 - pairLag)], [true, true, true, true],
                    "汽水压后换歌: 第一份位置已经归 0 的少挪;跟着来第二份的按第一份的时刻改挪,再来的沿用")
        let apart = feed([(z, true), (zero(106.95), true)], from: ending), near = feed([(z, true), (zero(106.75), true)], from: ending)
        expectEqual([same(apart.out[1], 0, 105.3 - heldLag), same(near.out[1], 0, 105.3 - pairLag)], [true, true],
                    "汽水压后换歌: 隔 1.6 秒以上的只是重报;隔 1.45 秒的算第二份")
        let onTime = feed([(zero(105.41), true), (zero(105.97), true)], from: ending)
        expectEqual([same(onTime.out[0], 0, 105.41 - lag), same(onTime.out[1], 0, 105.41 - lag)], [true, true],
                    "汽水曲尾换歌: 离上一份 0.7 秒以上的没压后,照开播挪,再来的只是重报")
        let middle = feed([(frame("旧歌", 50, 100), true), (zero(100.689), true)], from: before)
        expectEqual(same(middle.out[1], 0, 100.689 - heldLag), true, "汽水压后换歌: 半路刚跳转就按的一样少挪")
        let tornLag = A.heldBackAfterTornLagSecs, startedLag = A.heldBackAfterStartLagSecs
        let twicePair = feed([(frame("中间", 193, 103), true), (zero(103.6), true), (zero(104.16), true)], from: playing)
        let started = feed([(frame("中间", by: "丙", duration: 170, 0, 103), true), (zero(103.6), true), (zero(104.62), true)], from: playing)
        expectEqual([same(twicePair.out[1], 0, 103.6 - tornLag), same(twicePair.out[2], 0, 103.6 - tornLag)], [true, true],
                    "汽水连按两次下一首: 中间那首只报了歌名的,第一份就按这种的量挪,再来的沿用")
        expectEqual([same(started.out[1], 0, 103.6 - startedLag), same(started.out[2], 0, 103.6 - startedLag)], [true, true],
                    "汽水连按两次下一首: 中间那首报过开播锚点的按那种的量挪,再来第二份也不改挪")
        // 第一份的歌手对、时长还是上一首的:第二份换了时长才算数。
        func halfway(_ elapsed: Double, _ at: Double) -> A.Frame { frame("新歌", by: "乙", duration: 230, elapsed, at) }
        let resized = feed([(frame("中间", 193, 103), true), (halfway(0, 103.53), true), (zero(104.13), true), (zero(104.7), true)], from: playing)
        let paused = feed([(frame("中间", by: "丙", duration: 230, 0, 103), true), (frame("中间", by: "丙", duration: 230, 0, 103), false),
                           (frame("新歌", by: "丙", duration: 230, 0.8, 103.5), false), (halfway(0.8, 104.05), true), (zero(104.6), true)], from: playing)
        expectEqual([same(resized.out[1], 0, 103.53 - tornLag), same(resized.out[2], 0, 104.13 - lateLag), same(resized.out[3], 0, 104.13 - lateLag),
                     same(paused.out[4], 0, 104.6 - lateLag)], [true, true, true, true],
                    "汽水连按两次下一首: 第二份换了时长的按第二份挪,再来的沿用;第一份带着位置的也一样")
        let longAfter = feed([(halfway(5, 110), true), (zero(121), true)], from: playing)
        let settled = feed([(zero(103), true), (frame("新歌", by: "乙", duration: 181, 0, 104), true)], from: before)
        expectEqual([same(longAfter.out[1], 0, 121), same(settled.out[1], 0, 103 - lag)], [true, true],
                    "汽水换时长: 隔 10 秒以上回到开头的是跳转;照平常挪过的开播锚点不因为换时长改挪")
        let mixed = feed([(frame("中间", 193, 103), true), (frame("新歌", by: "丙", duration: 170, 0, 103.6), true),
                          (zero(104.13), true), (zero(104.68), true)], from: playing)
        expectEqual([same(mixed.out[2], 0, 104.13 - lag), same(mixed.out[3], 0, 104.13 - lag)], [true, true],
                    "汽水连按两次下一首: 第一份带着中间那首的歌手时只算换了歌名,后一份照开播挪、重报的沿用")
        let usual = feed([(frame("新歌", 197.7, 105.3), true), (b, true)], from: ending)
        expectEqual(same(usual.out[1], 0, 105.884 - lag), true, "汽水曲尾换歌: 先来只换歌名的,开播那份照平常挪")
        // 停着按下一首:先只换歌名,再换专辑,放起来时位置才归 0。
        func stopped(_ at: Double) -> [(A.Frame, Bool)] {
            var named = frame("新歌", at, 110), renamed = frame("新歌", at, 110.5)
            named.album = "甲的专辑"
            renamed.album = "新专辑"
            var b = frame("新歌", duration: 180, 0, 111.2)
            b.album = "新专辑"
            return [(frame("旧歌", at, 109.95), false), (named, false), (renamed, false), (b, true)]
        }
        expectEqual([same(feed(stopped(11), from: before).out[3], 0, 111.2 - lag), same(feed(stopped(199), from: before).out[3], 0, 111.2 - lag)],
                    [true, true], "汽水换歌: 停着按下一首的照开播挪,停在曲尾也一样")
        let named = frame("新歌", 197.7, 105.3)
        let third = feed([(named, true), (frame("新歌", by: "乙", duration: 180, 0, 105.83), true), (frame("新歌", by: "乙", duration: 180, 0, 106.4), true)], from: ending)
        expectEqual(same(third.out[2], 0, 105.83 - lag), true, "汽水曲尾换歌: 三份的第三份隔得再近也只是重报")
        let sameAlbum = feed([(named, true), (frame("新歌", duration: 180, 0, 105.83), true)], from: ending)
        expectEqual(same(sameAlbum.out[1], 0, 105.83 - lag), true, "汽水曲尾换歌: 同歌手同专辑的照平常挪")
        let stale = feed([(d, true), (frame("旧歌", 197.7, 104.7), true), (b, true)], from: ending)
        expectEqual(same(stale.out[2], 0, 105.884 - lateLag), true, "汽水曲尾换歌: 两份之间读到上一首的旧帧,第二份照样按晚的挪")
        let midway = feed([(frame("新歌", by: "乙", 193, 102), true), (frame("新歌", by: "乙", duration: 180, 0, 102.534), true)], from: playing)
        expectEqual(same(midway.out[1], 0, 102.534 - lag), true, "汽水换歌: 第一份离上一份远,带着新歌手也照开播挪")
        let half = feed([(frame("新歌", by: "乙", duration: 180, 0, 103), true), (frame("新歌", by: "乙", duration: 180, 0, 103.584), true)], from: playing)
        expectEqual([same(half.out[0], 0, 103 - lag), same(half.out[1], 0, 103 - lag)], [true, true], "汽水换歌: 离上一份远、没有第一份的照开播挪")
        let ended = feed([(frame("新歌", by: "乙", duration: 180, 0, 107.5), true), (frame("新歌", by: "乙", duration: 180, 0, 108.046), true)], from: ending)
        expectEqual([same(ended.out[0], 0, 107.5 - lag), same(ended.out[1], 0, 107.5 - lag)], [true, true], "汽水自然连播: 上一首放完接上的,第二份只是重报")
        let normal = feed([(frame("新歌", 0, 100), true), (frame("新歌", by: "乙", duration: 180, 0, 100.534), true),
                           (frame("新歌", by: "乙", duration: 180, 0, 101.08), true)], from: before)
        expectEqual(same(normal.out[2], 0, 100.534 - lag), true, "汽水换歌: 三份的第三份隔得再近也只是重报")
    }

    // ---- 不挪的 ----
    do {
        let start = feed([(frame("歌", 0, 0), true)])
        expectEqual(same(start.out[0], 0, -lag), true, "汽水启动: 刚启动读到在放的开播锚点照样挪")
        let mid = feed([(frame("歌", 50.25, 40), true), (frame("歌", 61.4, 60), false), (frame("歌", 61.4, 90), true), (frame("歌", 0, 120), true)],
                       from: start.state)
        expectEqual([same(mid.out[0], 50.25, 40), same(mid.out[1], 61.4, 60), same(mid.out[2], 61.4, 90), same(mid.out[3], 0, 120)],
                    [true, true, true, true], "汽水: 拖动、暂停、恢复、跳回 0 秒的时刻不动")
        let quick = feed([(frame("歌", 5, 1), true), (frame("歌", 0, 2), true)], from: start.state)
        expectEqual(same(quick.out[1], 0, 2), true, "汽水: 开播两秒内拖走又跳回 0 秒,不当重报")
        let paused = feed([(frame("歌", by: "乙", 0, 100), false), (frame("歌", by: "乙", 0, 130), true)], from: before)
        expectEqual(same(paused.out[0], 0, 100), true, "汽水: 停着的开播锚点不挪")
        // 暂停分两行报:先只报停了、锚点没动,再报停住的位置。
        let first = frame("歌", 0, 0), halted = frame("歌", 11.2, 11.2)
        let pausing = feed([(first, false), (first, true), (halted, false), (first, true)], from: start.state)
        expectEqual([same(pausing.out[1], 0, -lag), same(pausing.out[3], 0, -lag)], [true, true], "汽水暂停: 还没报停住位置时,晚到的那份在走的照挪好的算")
    }

    // ---- 单曲循环绕回 ----
    do {
        let start = feed([(frame("歌", 0, 0), true)]).state
        let wrapped = feed([(frame("歌", 0, 200.1), true), (frame("歌", 0, 200.7), true)], from: start)
        expectEqual([same(wrapped.out[0], 0, 200.1 - lag), same(wrapped.out[1], 0, 200.1 - lag)], [true, true], "汽水单曲循环: 绕回开头那份照开播挪,重报的沿用")
        let stopped = feed([(frame("歌", 50, 50), false), (frame("歌", 0, 260), true)], from: start)
        expectEqual(same(stopped.out[1], 0, 260), true, "汽水单曲循环: 停在半路隔很久从 0 秒放,不当绕回")
        let unknown = feed([(frame("歌", duration: nil, 0, 0), true), (frame("歌", duration: nil, 0, 200.1), true)])
        expectEqual(same(unknown.out[1], 0, 200.1), true, "汽水单曲循环: 不知道时长时不当绕回")
    }

    // ---- 重启 ----
    do {
        let b = A.Start(frame: frame("新歌", 0, 100), at: t0 + 100 - lag)
        let c = A.Start(frame: frame("新歌", 0, 100.8), at: t0 + 100 - lag)
        let zero = A.Start(frame: frame("新歌", 0, 150), at: t0 + 150)
        expectEqual([A.needsRecord(b), A.needsRecord(c), A.needsRecord(zero)], [false, true, true], "汽水重启: 跟开播挪得一样的不记,重报的、跳回去的才记")
        func record(_ s: A.Start, secs: Double? = nil, bundleID: String? = nil) -> AnchorStartCorrectionRecord {
            AnchorStartCorrectionRecord(bundleID: bundleID ?? soda, anchorKey: A.recordKey(s.frame), correctionSecs: secs ?? s.shift, writtenAtMs: 0)
        }
        expectEqual([A.recordedShift(record(c), frame: c.frame) == c.shift, A.recordedShift(record(zero), frame: zero.frame) == 0,
                     A.recordedShift(record(c), frame: b.frame) == nil, A.recordedShift(nil, frame: c.frame) == nil,
                     A.recordedShift(record(c, secs: 12), frame: c.frame) == nil, A.recordedShift(record(c, secs: -0.1), frame: c.frame) == nil,
                     A.recordedShift(record(c, bundleID: PlaybackPlayer.netease.bundleIdentifier), frame: c.frame) == nil],
                    [true, true, true, true, true, true, true], "汽水重启: 只认同一份锚点、同一家、量在范围里的记录")
        let back = A.fill(c.frame, moving: true, now: c.frame.at + 40, recorded: c.shift, state: A.State())
        let known = A.fill(c.frame, moving: true, now: c.frame.at + 40, recorded: c.shift, state: before)
        expectEqual([abs(back.at - c.at) < 0.0005, abs(known.at - (c.frame.at - lag)) < 0.0005], [true, true], "汽水重启: 刚启动那一份按记录挪,之后不看记录")
    }

    // ---- 从系统会话给的字段走到交出去的那份 ----
    do {
        var saved: AnchorStartCorrectionRecord?
        var writes = 0
        let memory = A.RecordStore(read: { saved }, write: { saved = $0; writes += 1 })
        A.restart(store: memory)
        defer { A.restart(store: .file) }
        let base = Date().timeIntervalSince1970.rounded()
        func decode(_ title: String, _ artist: String, _ duration: Double, _ elapsed: Double, _ at: Double, bundleID: String? = nil) -> (elapsed: Double?, timestamp: String?) {
            A.filled(bundleID: bundleID ?? soda, title: title, artist: artist, album: "\(artist)的专辑", playing: true, elapsed: elapsed,
                     timestamp: MediaControlMicros.timestampString((base + at) * 1_000_000), rate: 1, duration: duration,
                     now: Date(timeIntervalSince1970: base + at + 0.03))
        }
        func isAt(_ s: (elapsed: Double?, timestamp: String?), _ want: Double) -> Bool {
            guard let at = MediaControlClient.parseTimestamp(s.timestamp), let elapsed = s.elapsed else { return false }
            return abs(at.timeIntervalSince1970 - elapsed - base - want) < 0.0005
        }
        _ = decode("旧歌", "甲", 200, 0, -150)
        let a = decode("新歌", "甲", 200, 0, 0), b = decode("新歌", "乙", 180, 0, 0.534), c = decode("新歌", "乙", 180, 0, 1.2)
        expectEqual([isAt(b, 0.534 - lag), isAt(c, 0.534 - lag), a.elapsed == 0, writes == 1],
                    [true, true, true, true], "汽水解码: 换歌三份挪到同一个起点,重报的那份记下来")
        A.restart(store: memory)
        expectEqual([isAt(decode("新歌", "乙", 180, 0, 1.2), 0.534 - lag), writes == 1], [true, true], "汽水解码: 重启后读到重报的那份,接着按原来的量挪")
        A.restart(store: A.RecordStore(read: { nil }, write: { _ in }))
        expectEqual(isAt(decode("新歌", "乙", 180, 0, 0.534), 0.534 - lag), true, "汽水解码: 重启后读到开播那份,没有记录也挪")
        // 轮询漏掉开播那份、只读到 0.8 秒后重报的:流逐行喂过就认得出。
        func line(_ json: String, _ merged: [String: Any], _ at: Double) -> [String: Any] {
            let arrived = Date(timeIntervalSince1970: base + at + 0.05)
            let digest = MediaControlStreamWatcher.digest(line: Data(json.utf8), merged: merged, arrivedAt: arrived)
            A.noteStreamLine(merged: digest.merged, arrivedAt: arrived)
            return digest.merged
        }
        func full(_ title: String, _ artist: String, _ duration: Int, _ elapsed: Int, _ at: Double, bundleID: String = PlaybackPlayer.soda.bundleIdentifier) -> String {
            """
            {"type":"data","diff":false,"payload":{"bundleIdentifier":"\(bundleID)","title":"\(title)","artist":"\(artist)","album":"\(artist)的专辑",\
            "playing":true,"playbackRate":1,"durationMicros":\(duration * 1_000_000),"elapsedTimeMicros":\(elapsed * 1_000_000),"timestampEpochMicros":\(Int64((base + at) * 1_000_000))}}
            """
        }
        A.restart(store: A.RecordStore(read: { nil }, write: { _ in }))
        var merged = line(full("旧歌", "甲", 200, 5, -10), [:], -10)
        merged = line(full("新歌", "甲", 200, 5, 0), merged, 0)
        merged = line(full("新歌", "乙", 180, 0, 0.534), merged, 0.534)
        merged = line(#"{"type":"data","diff":true,"payload":{"elapsedTimeMicros":0,"timestampEpochMicros":\#(Int64((base + 1.354) * 1_000_000))}}"#, merged, 1.354)
        expectEqual(isAt(decode("新歌", "乙", 180, 0, 1.354), 0.534 - lag), true, "汽水事件流: 逐行喂过,轮询只读到重报那份也挪回真起点")
        // 放到半路暂停、恢复:停着的那行速率 0。
        merged = line(#"{"type":"data","diff":true,"payload":{"playing":false,"playbackRate":0}}"#, merged, 20)
        expectEqual([(merged["playbackRate"] as? NSNumber)?.doubleValue == 0, merged["playing"] as? Bool == false], [true, true], "汽水事件流: 合并状态留着在放和速率")
        A.restart(store: A.RecordStore(read: { nil }, write: { _ in }))
        _ = line(full("新歌", "乙", 180, 0, 0.534, bundleID: PlaybackPlayer.kkbox.bundleIdentifier), [:], 0.534)
        expectEqual(isAt(decode("新歌", "乙", 180, 0, 1.354), 1.354 - lag), true, "汽水事件流: 别家的行不进状态")
        let other = decode("别的歌", "丙", 180, 0, 50, bundleID: PlaybackPlayer.kkbox.bundleIdentifier)
        expectEqual(isAt(other, 50), true, "汽水解码: 别家的锚点原样")
        // 焦点被占时单问的那份同一套。
        A.restart(store: A.RecordStore(read: { nil }, write: { _ in }))
        func probed(_ playing: Bool, _ elapsed: Double, _ now: Double) -> Double? {
            A.probedPosition(title: "新歌", artist: "乙", album: "乙的专辑", playing: playing, elapsed: elapsed, anchorAt: base, rate: playing ? 1 : 0,
                             duration: 180, now: Date(timeIntervalSince1970: base + now))
        }
        expectEqual([probed(true, 0, 10).map { abs($0 - 10 - lag) < 0.0005 } ?? false, probed(true, 0, 500) == 180], [true, true],
                    "汽水单问: 位置按挪过的时刻推,不超过曲长")
        A.restart(store: A.RecordStore(read: { nil }, write: { _ in }))
        _ = probed(true, 0, 1)
        A.noteOwnSeek()
        let sought = A.probedPosition(title: "新歌", artist: "乙", album: "乙的专辑", playing: true, elapsed: 0, anchorAt: base + 2, rate: 1, duration: 180,
                                      now: Date(timeIntervalSince1970: base + 12))
        expectEqual(sought.map { abs($0 - 10) < 0.0005 }, true, "汽水单问: Lyrimuse 自己跳回 0 秒,不当重报")
    }

    // ---- 接线契约(系统会话那份解码后的字段是私有类型,走的哪道看源码) ----
    do {
        let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LyrimuseCore/Local")
        let client = (try? String(contentsOf: core.appendingPathComponent("MediaControlClient.swift"), encoding: .utf8)) ?? ""
        let decoding = sourceBody("init(from decoder: Decoder) throws {", in: sourceBody("private struct RawPayload: Decodable {", in: client))
        expectEqual([sourceHas(decoding, "bundleID: bundleIdentifier, elapsed: soda.elapsed, timestamp: soda.timestamp)"),
                     sourceHas(decoding, "elapsed: soda.elapsed.map { $0 - reampStream.offset }"),
                     sourceHas(decoding, "spotube.timestamp == mygo.timestamp")], [true, true, true],
                    "汽水接线: 解码吃挪过的位置和时刻,挪过的不再用系统按原锚点推出来的此刻进度")
        expectEqual(client.components(separatedBy: "snapshot = sodaProbedSnapshot(probed.snapshot, anchor: probed.anchor, now: now)").count - 1, 2,
                    "汽水接线: 焦点被占时单问的两条路(暂停焦点顶替、焦点回退第二级)都接")
        expectEqual(sourceHas(sourceBody("public nonisolated static func noteOwnSeek(", in: client), "SodaSessionAnchor.noteOwnSeek()"), true,
                    "汽水接线: 自己发的跳转记下来")
        let watcher = (try? String(contentsOf: core.appendingPathComponent("MediaControlStreamWatcher.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(sourceBody("private func consume(_ chunk: Data, arrivedAt: Date) {", in: watcher),
                              "SodaSessionAnchor.noteStreamLine(merged: digest.merged, arrivedAt: arrivedAt)"), true, "汽水接线: 事件流逐行喂")
        expectEqual(PlaybackPlayer.soda.republishesZeroAnchor, false, "汽水接线: 重报的 0 秒锚点由解码这道处理,不再走旧的时间窗")
    }
}
