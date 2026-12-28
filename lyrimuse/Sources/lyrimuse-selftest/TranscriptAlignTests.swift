import Foundation
@testable import LyrimuseCore

// 播客文字稿按声音对时:词流匹配、响静节奏、偏移分段、时间平移、开听停听、录音环。
// 由 main.swift 的注册表按组调用。

private typealias Match = TranscriptSpeechMatch
private typealias Policy = TranscriptListeningPolicy

@MainActor
func runTranscriptAlignTests() {
    // 每个词不重样的文字稿,每 0.4 秒一个词。
    let script = (0..<600).map { (time: Double($0) * 0.4, text: "w\($0) ") }
    let index = Match.Index(tokens: Match.tokens(script))
    func heard(_ range: Range<Int>, offset: Double) -> [Match.Token] {
        Match.tokens(range.map { (time: Double($0) * 0.4 + offset, text: "w\($0) ") })
    }
    func near(_ v: Match.Verdict, _ offset: Double) -> Bool {
        if case .program(let o, _, _) = v { return abs(o - offset) < 0.05 }
        return false
    }

    // ---- 匹配 ----
    do {
        let all = -2.0...600.0
        expectEqual(near(Match.match(heard: heard(100..<120, offset: 108.5), index: index, allowed: all), 108.5), true, "对时 匹配: 说的是文字稿里的话,算得出差多少")
        expectEqual(Match.match(heard: heard(100..<120, offset: 108.5), index: index, allowed: -2...50), .ad, "对时 匹配: 超出总插播时长的偏移不算")
        let ad = Match.tokens((0..<20).map { (time: Double($0), text: "ad\($0) ") })
        expectEqual(Match.match(heard: ad, index: index, allowed: all), .ad, "对时 匹配: 话够多又一句都对不上是广告")
        expectEqual(Match.match(heard: Array(ad.prefix(9)), index: index, allowed: all), .unclear, "对时 匹配: 话太少不说是广告")
        expectEqual(Match.match(heard: [], index: index, allowed: all), .unclear, "对时 匹配: 没有话(音量 0、音乐)看不出来")
        expectEqual(Match.match(heard: heard(100..<105, offset: 0), index: index, allowed: all), .unclear, "对时 匹配: 对上的词不到六个不认")
        expectEqual(Match.match(heard: heard(100..<108, offset: 0) + ad.prefix(12), index: index, allowed: all), .unclear,
                    "对时 匹配: 对上的不到四成半不认,也不当广告")
        // 同一段话在文字稿里出现两次:分不出是哪一处。
        let twice = Match.Index(tokens: Match.tokens(script.prefix(20) + script.prefix(20).map { (time: $0.time + 60, text: $0.text) }))
        expectEqual(Match.match(heard: heard(0..<20, offset: 60), index: twice, allowed: all), .unclear, "对时 匹配: 第二像的位置一样多时不认")
        expectEqual(Match.tokens([(1, " It's"), (2, " Well-known"), (3, "聖誕節。")]).map(\.text), ["its", "well", "known", "聖", "誕", "節"],
                    "对时 匹配: 去标点和大小写,连字符拆开,汉字一字一个")
        let han = Array("今年交換禮物要送什麼呢推薦你們看看這次有質感的香氛暖燈").map(String.init)
        let hanWords = han.enumerated().map { (time: Double($0.offset) * 0.2, text: $0.element) }
        let hanHeard = Match.tokens(hanWords[5..<20].map { (time: $0.time + 30, text: $0.text) })
        expectEqual(near(Match.match(heard: hanHeard, index: Match.Index(tokens: Match.tokens(hanWords)), allowed: all), 30), true, "对时 匹配: 中文按字对")
    }

    // ---- 是不是接着放的 ----
    do {
        let start = Date(timeIntervalSince1970: 1000)
        func moment(_ after: Double, _ seconds: Double, rate: Double = 1) -> TranscriptPlaybackMoment { .init(at: start.addingTimeInterval(after), seconds: seconds, rate: rate) }
        let last = moment(0, 100)
        expectEqual([moment(5, 105).continues(last, playing: true), moment(5, 105.8).continues(last, playing: true), moment(5, 100).continues(last, playing: false)],
                    [true, true, true], "对时 接着放: 照常往前走、位置小幅修正、停着不动都算")
        expectEqual([moment(1, 130).continues(last, playing: true), moment(1, 70).continues(last, playing: true)], [false, false], "对时 接着放: 往前往后拖都不算")
        expectEqual([moment(1, 101.5, rate: 1.5).continues(last, playing: true), moment(1, 101).continues(moment(0, 100, rate: 1.5), playing: true)], [false, false],
                    "对时 接着放: 位置没跳、只换了倍速也不算,之前录的按老速度")
        expectEqual(moment(10, 115, rate: 1.5).continues(moment(0, 100, rate: 1.5), playing: true), true, "对时 接着放: 一直 1.5 倍算接着放")
    }

    // ---- 响静节奏 ----
    do {
        // 说 1～3 秒停 0.6 秒,间隔不规则。
        var words: [Match.Token] = [], t = 0.0, k = 0
        while t < 120 {
            for _ in 0..<(3 + (k * 7) % 6) { words.append(.init(time: t, text: "abcdef")); t += 0.4 }
            t += 0.6 + Double(k % 3) * 0.3
            k += 1
        }
        let activity = TranscriptRhythm.activity(words)
        func levels(from: Double) -> [Float] { let i = Int(from / 0.05); return activity[i..<(i + 200)].map { $0 > 0 ? -20 : -60 } }
        let same = TranscriptRhythm.score(levels: levels(from: 40), activity: activity, transcriptStart: 40) ?? -1
        let other = TranscriptRhythm.score(levels: levels(from: 40), activity: activity, transcriptStart: 73.3) ?? -1
        expectEqual([same > 0.9, other < same], [true, true], "对时 节奏: 同一段像,别的段不如它像")
        expectEqual(TranscriptRhythm.score(levels: [Float](repeating: -30, count: 200), activity: activity, transcriptStart: 40), nil, "对时 节奏: 一直一样响比不了")
        expectEqual(TranscriptRhythm.score(levels: levels(from: 40), activity: activity, transcriptStart: 500), nil, "对时 节奏: 超出文字稿比不了")
    }

    // ---- 偏移分段 ----
    do {
        var map = TranscriptOffsetMap(inserted: 180)
        expectEqual(map.reading(at: 10), .unknown, "对时 分段: 什么都没听到时不知道")
        map.note(offset: 0, from: 20, to: 28)
        expectEqual([map.reading(at: 5), map.reading(at: 25), map.reading(at: 60)], [.program(offset: 0), .program(offset: 0), .unknown],
                    "对时 分段: 偏移是 0 时前面没有插播,后面还不知道")
        map.note(offset: 90, from: 400, to: 408)
        map.note(offset: 90.3, from: 600, to: 608)
        expectEqual([map.segments.count, map.reading(at: 500) == .program(offset: 90) ? 1 : 0, map.reading(at: 300) == .unknown ? 1 : 0], [2, 1, 1],
                    "对时 分段: 两头偏移一样中间就没有插播,两头不一样中间不知道")
        map.extend(offset: 90, to: 700)
        expectEqual([map.reading(at: 690), map.reading(at: 701)], [.program(offset: 90), .unknown], "对时 分段: 节奏还像就往后延")
        map.note(offset: 179.5, from: 900, to: 908)
        expectEqual(map.reading(at: 3000), .program(offset: 179.5), "对时 分段: 插播都放完了,后面全知道")
        expectEqual([map.offset(atTranscript: 100), map.offset(atTranscript: 400), map.offset(atTranscript: 2000)], [0, 90, 179.5], "对时 分段: 文字稿时间换偏移")
        map.note(offset: 40, from: 500, to: 508)
        expectEqual(map.segments.map(\.offset), [0, 40, 179.5], "对时 分段: 跟新听到的矛盾的旧段作废")
        expectEqual(TranscriptOffsetMap(inserted: 0).reading(at: 10), .program(offset: 0), "对时 分段: 没有插播不用听")
    }

    // ---- 时间平移 ----
    do {
        expectEqual(TranscriptShift.lrc("[00:00.27]Hello.\n[59:59.50]End [x]\n说明", offset: { $0 < 10 ? 108.5 : 180 }),
                    "[01:48.77]Hello.\n[62:59.50]End [x]\n说明", "对时 平移: LRC 每行按自己那段挪,认不出的行原样")
        expectEqual(TranscriptShift.yrc("[830,3600](830,640,0)Welcome (1470,120,0)to (a) b\n", offset: { _ in 108.5 }),
                    "[109330,3600](109330,640,0)Welcome (109970,120,0)to (a) b\n", "对时 平移: 逐字的起点一起挪,词里的括号不动")
    }

    // ---- 开听、停听 ----
    do {
        var on = Policy.Situation()
        on.enabled = true; on.recognizerReady = true; on.isPlaying = true; on.hasTranscript = true; on.hasAudience = true; on.insertedSecs = 180
        func mode(_ change: (inout Policy.Situation) -> Void) -> Policy.Mode { var s = on; change(&s); return Policy.mode(s, offset: nil, heardAhead: 0) }
        expectEqual(mode { _ in }, .searching, "对时 开听: 条件都齐了才听")
        let blockers: [(inout Policy.Situation) -> Void] = [
            { $0.enabled = false }, { $0.recognizerReady = false }, { $0.isPlaying = false }, { $0.hasTranscript = false },
            { $0.hasAudience = false }, { $0.insertedSecs = nil }, { $0.insertedSecs = 1.2 },
        ]
        expectEqual(blockers.map { mode($0) }, Array(repeating: Policy.Mode.off, count: blockers.count),
                    "对时 停听: 开关没开、识别没准备好、暂停、没有文字稿、没有界面在用、时长没报、没插广告,任一条就不听")
        expectEqual([Policy.mode(on, offset: 90, heardAhead: 0), Policy.mode(on, offset: 90, heardAhead: 60), Policy.mode(on, offset: 179, heardAhead: 0)],
                    [.watching, .resting, .off], "对时 停听: 知道偏移只看着,听过的那截歇着,插播放完就停")
        var deaf = on
        deaf.canHear = false
        expectEqual([Policy.mode(deaf, offset: nil, heardAhead: 0), Policy.mode(deaf, offset: 90, heardAhead: 0), Policy.mode(deaf, offset: 90, heardAhead: 60),
                     Policy.mode(deaf, offset: 179, heardAhead: 0)], [.deaf, .deaf, .resting, .off], "对时 停听: 读不到声音就不取声")
    }

    // ---- 读不到声音:停下、隔一阵再试、该不该说没授权 ----
    do {
        let t0 = Date(timeIntervalSince1970: 3_000_000)
        func run(_ h: inout TranscriptHearing, _ sound: TranscriptHearing.Sound, outputting: Bool, from: Int, seconds: Int) {
            for i in 0..<seconds { h.heard(sound, outputting: outputting, at: t0 + Double(from + i)) }
        }
        var remote = TranscriptHearing()
        run(&remote, .none, outputting: false, from: 0, seconds: 12)
        expectEqual(remote.phase, .listening, "对时 听不见: 头十来秒先等着")
        run(&remote, .none, outputting: false, from: 12, seconds: 1)
        expectEqual([remote.phase == .deaf, remote.likelyDenied], [true, false], "对时 听不见: 在别的设备上放的,12 秒停下,不说没授权")
        for i in 0..<60 { remote.checked(outputting: false, at: t0 + 20 + Double(i) * 10) }
        expectEqual(remote.phase, .deaf, "对时 听不见: 本机一直没出声就一直不取声")
        remote.checked(outputting: true, at: t0 + 700)
        expectEqual(remote.phase, .trying, "对时 听不见: 本机又出声了马上试")
        run(&remote, .audible, outputting: true, from: 701, seconds: 1)
        expectEqual(remote.phase, .listening, "对时 听不见: 听见就恢复")

        var denied = TranscriptHearing()
        run(&denied, .silent, outputting: true, from: 0, seconds: 13)
        expectEqual([denied.phase == .deaf, denied.likelyDenied], [true, true], "对时 听不见: 在出声却一直是静音,说没授权")
        denied.checked(outputting: true, at: t0 + 22)
        expectEqual(denied.phase, .deaf, "对时 听不见: 一直在出声的不急着再试")
        denied.checked(outputting: true, at: t0 + 42)
        run(&denied, .silent, outputting: true, from: 43, seconds: 4)
        expectEqual([denied.phase == .trying, denied.likelyDenied], [true, true], "对时 听不见: 半分钟试一次,试的时候提示还在")
        run(&denied, .silent, outputting: true, from: 47, seconds: 1)
        expectEqual(denied.phase, .deaf, "对时 听不见: 试几秒还是没有就停")
        denied.checked(outputting: true, at: t0 + 80)
        run(&denied, .audible, outputting: true, from: 81, seconds: 1)
        expectEqual([denied.phase == .listening, denied.likelyDenied], [true, false], "对时 听不见: 授权之后听见了,提示收起")
        run(&denied, .silent, outputting: true, from: 82, seconds: 13)
        expectEqual([denied.phase == .deaf, denied.likelyDenied], [true, false], "对时 听不见: 听见过再变静音是播放器自己调低了,不说没授权")

        var again = TranscriptHearing()
        run(&again, .silent, outputting: true, from: 0, seconds: 13)
        again.restart()
        expectEqual([again.phase == .listening, again.likelyDenied], [true, true], "对时 听不见: 暂停再放从头听,提示不动")
        again.forgetDenial()
        expectEqual(again.likelyDenied, false, "对时 听不见: 换了一集、拨了开关提示收起")
        run(&again, .silent, outputting: true, from: 100, seconds: 10)
        run(&again, .audible, outputting: true, from: 110, seconds: 1)
        run(&again, .none, outputting: true, from: 111, seconds: 12)
        expectEqual(again.phase, .listening, "对时 听不见: 听见一次就重新数")
    }

    // ---- 识别一直不返回 ----
    do {
        let t0 = Date(timeIntervalSince1970: 3_100_000)
        var slot = TranscriptRecognitionSlot()
        let first = slot.begin(at: t0)
        expectEqual([slot.isFree(at: t0 + 5), slot.isFree(at: t0 + 60), slot.isFree(at: t0 + 61)], [false, false, true], "对时 识别: 一分钟没回就放下一段进来")
        let second = slot.begin(at: t0 + 61)
        expectEqual([slot.finish(first), slot.isFree(at: t0 + 62), slot.finish(second), slot.isFree(at: t0 + 62)], [false, false, true, true],
                    "对时 识别: 放弃的那次后来回了不算,也不腾出别人占着的")
    }

    // ---- 识别连着失败就不再听这一集 ----
    do {
        var on = Policy.Situation()
        on.enabled = true; on.recognizerReady = true; on.isPlaying = true; on.hasTranscript = true; on.hasAudience = true; on.insertedSecs = 180
        func mode(_ f: TranscriptRecognitionFailures, offset: Double? = nil, heardAhead: Double = 0) -> Policy.Mode {
            var s = on
            s.recognitionGaveUp = f.gaveUp
            return Policy.mode(s, offset: offset, heardAhead: heardAhead)
        }
        var f = TranscriptRecognitionFailures()
        f.follow(episode: "a")
        let modes = (0..<4).map { _ in f.note(failed: true); return mode(f) }
        expectEqual(modes, [.searching, .searching, .off, .off], "对时 识别失败: 连着三次就不再听")
        f.follow(episode: "a")
        f.follow(episode: nil)
        f.follow(episode: "a")
        expectEqual(mode(f), .off, "对时 识别失败: 同一集重新登记、中间读不到单集,不重新听")
        f.follow(episode: "b")
        expectEqual([mode(f) == .searching, f.inARow == 0], [true, true], "对时 识别失败: 换了一集重新听")
        for _ in 0..<3 { f.note(failed: true) }
        f.forget()
        expectEqual(mode(f), .searching, "对时 识别失败: 重新打开开关,同一集也重新听")
        var mixed = TranscriptRecognitionFailures()
        mixed.follow(episode: "a")
        let gaveUp = [true, true, false, true, true, true].map { failed in mixed.note(failed: failed); return mixed.gaveUp }
        expectEqual(gaveUp, [false, false, false, false, false, true], "对时 识别失败: 中间成功一次重新数")

        // 对上过再一直失败:不取声,确认过的那一截放完就收起,然后连定时器也不留。
        var follower = TranscriptFollower(inserted: 180)
        follower.noteSpeech(.program(offset: 90, from: 95, to: 102), from: 94)
        expectEqual([103.0, 140, 148, 200].map { mode(mixed, offset: follower.offset(at: $0), heardAhead: follower.map.heardAhead(of: $0)) },
                    [.resting, .resting, .off, .off], "对时 识别失败: 文字稿还显示着就看着,收起以后全停")
        expectEqual(mode(mixed, offset: 179), .off, "对时 识别失败: 后面不再有插播的照旧停听")
    }

    // ---- 语言包的状态跟着语言走,不跟着单集走 ----
    expectEqual([TranscriptSpeechPack.resolve(language: "日文", installed: false, downloading: nil), .resolve(language: "日文", installed: false, downloading: 0.4),
                 .resolve(language: "日文", installed: true, downloading: 0.9)],
                [.missing(language: "日文"), .downloading(language: "日文", fraction: 0.4), .ready], "对时 语言包: 正在下的换了一集还是在下")

    // ---- 听声音那一头的接线 ----
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let aligner = strippingCommentLines((try? String(contentsOf: sources.appendingPathComponent("lyrimuse/UI/PodcastTranscriptAligner.swift"), encoding: .utf8)) ?? "")
        let evaluate = sourceBody("private func evaluate()", in: aligner), tick = sourceBody("private func tick()", in: aligner)
        let schedule = sourceBody("private func schedule()", in: aligner)
        expectEqual([sourceHas(evaluate, "situation.canHear = hearing.phase != .deaf"),
                     sourceHas(evaluate, "source.setTranscriptAligning(mode == .searching && hearing.phase == .listening)"),
                     sourceHas(schedule, "case .deaf: ear.stop(); startTimer(every: TranscriptHearing.checkEvery)"),
                     sourceHas(tick, "ear.checkOutputting(bundleID: listeningTo)"), sourceHas(tick, "guard hearing.phase == .listening, let clip")],
                    [true, true, true, true, true], "对时 接线: 听不见时不说正在对时、拆 tap、只看播放器有没有出声")
        let recognize = sourceBody("private func recognize(", in: aligner), adopt = sourceBody("private func adopt(", in: aligner)
        expectEqual([sourceHas(evaluate, "situation.recognitionGaveUp = failures.gaveUp"),
                     sourceHas(recognize, "guard turn == self.generation else { return }\nself.failures.note(failed: result == nil)"),
                     sourceHas(recognize, "if self.failures.gaveUp { self.evaluate() }"),
                     sourceHas(adopt, "target = new\nfailures.follow(episode: new?.episodeID)"),
                     sourceHas(sourceBody("func start()", in: aligner), "self?.failures.forget()"),
                     sourceHas(schedule, "case .resting: ear.stop(); startTimer(every: 5)")],
                    [true, true, true, true, true, true], "对时 接线: 识别成败都记数,到了次数当场停,换集、拨开关重新数")
        expectEqual([sourceHas(evaluate, "if switched { hearing.restart() }"), sourceHas(evaluate, "} else if switched {\nschedule()"),
                     sourceHas(schedule, "ear.listen(bundleID: listeningTo)")], [true, true, true], "对时 接线: 同一集换了播放器接着放,改听新的那个")
        expectEqual([sourceHas(sourceBody("private func checkPack(", in: aligner), "downloading: self.downloads[choice.identifier])"),
                     sourceHas(sourceBody("func downloadPack()", in: aligner), "downloads[id] = 0")], [true, true], "对时 接线: 语言包的下载进度存在单集之外")
    }

    // ---- 听到之后显不显示 ----
    do {
        var f = TranscriptFollower(inserted: 180)
        expectEqual(f.offset(at: 10), nil, "对时 显示: 还没听出来不显示")
        f.noteSpeech(.ad, from: 2)
        f.noteSpeech(.program(offset: 90, from: 95, to: 102), from: 94)
        expectEqual([f.offset(at: 103), f.offset(at: 140), f.offset(at: 150)], [90, 90, nil], "对时 显示: 听出来就显示,太久没再确认就收起")
        f.noteRhythm(0.6, at: 130)
        f.noteRhythm(nil, at: 135)
        expectEqual([f.offset(at: 170), f.map.heardAhead(of: 100)], [90, 30], "对时 显示: 响静还像就接着算数,比不了的不算")
        f.noteSpeech(.ad, from: 140)
        expectEqual(f.offset(at: 148), 90, "对时 收起: 响静还像时一次像广告不收")
        f.noteSpeech(.ad, from: 143)
        expectEqual(f.offset(at: 151), nil, "对时 收起: 连着两次像广告就收")
        f.noteSpeech(.program(offset: 180, from: 240, to: 246), from: 239)
        expectEqual([f.offset(at: 247), f.offset(at: 120), f.offset(at: 200)], [180, 90, nil], "对时 显示: 广告过后按新的,拖回前面按旧的,广告那截不显示")
        var last = TranscriptFollower(inserted: 180)
        last.noteSpeech(.program(offset: 180, from: 240, to: 246), from: 239)
        expectEqual([last.offset(at: 230), last.offset(at: 247), last.offset(at: 900)], [nil, 180, 180], "对时 显示: 最后一段广告后往回拖,不按广告后的偏移")
        var back = Policy.Situation()
        back.enabled = true; back.recognizerReady = true; back.isPlaying = true; back.hasTranscript = true; back.hasAudience = true; back.insertedSecs = 180
        expectEqual([230.0, 247].map { Policy.mode(back, offset: last.offset(at: $0), heardAhead: 0) }, [.searching, .off], "对时 停听: 往回拖到没听过的地方接着听")
        var g = TranscriptFollower(inserted: 180)
        g.noteSpeech(.program(offset: 0, from: 10, to: 16), from: 9)
        g.noteRhythm(0.05, at: 24)
        g.noteSpeech(.unclear, from: 18)
        expectEqual(g.offset(at: 25), 0, "对时 收起: 响静不像但听不清时先不动")
        g.noteSpeech(.ad, from: 20)
        expectEqual(g.offset(at: 27), nil, "对时 收起: 响静也不像,一次像广告就收")
    }

    // ---- 会话时长稳没稳:刚开播先报原长,随后才报连广告一起算的 ----
    do {
        SpotifyEpisodes.reset()
        defer { SpotifyEpisodes.reset() }
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func session(_ duration: Double) -> MediaControlSnapshot {
            .forReplay(title: "Ep", artist: "", album: "", duration: duration, elapsedTime: 1, playing: true, playbackRate: 1,
                       bundleIdentifier: PlaybackPlayer.spotify.bundleIdentifier, anchorElapsedTime: 0)
        }
        let started = SpotifyEpisodes.note(id: "e", title: "Ep", show: "Show", notice: 400.7, now: t0)
        expectEqual([started.sessionSettled(now: t0.addingTimeInterval(4)), started.sessionSettled(now: t0.addingTimeInterval(5))], [false, true],
                    "对时 时长: 会话一直没报的等五秒")
        let first = SpotifyEpisodes.noteSession(session(400.7), forEpisode: "e", now: t0.addingTimeInterval(1))
        expectEqual([first?.timelineMatchesTranscript, first?.sessionSettled(now: t0.addingTimeInterval(1.6))], [true, false], "对时 时长: 刚报原长时先不信")
        let grown = SpotifyEpisodes.noteSession(session(582.7), forEpisode: "e", now: t0.addingTimeInterval(1.6))
        expectEqual([grown?.timelineMatchesTranscript == false, abs((grown?.insertedSecs ?? 0) - 182) < 0.01], [true, true], "对时 时长: 随后变长就是插了广告")
        let same = SpotifyEpisodes.noteSession(session(582.8), forEpisode: "e", now: t0.addingTimeInterval(3.2))
        expectEqual(same?.sessionSettled(now: t0.addingTimeInterval(3.2)), true, "对时 时长: 一秒半没再变就算稳了")
    }

    // ---- 多出一两秒的不算插了广告,照常显示 ----
    do {
        func plan(_ session: Double) -> [Bool] {
            let e = SpotifyEpisodes.Episode(id: "s", title: "T", show: "S", noticeDuration: 600, sessionDuration: session)
            return [e.transcriptPlan(aligning: true) == .asIs, TranscriptOffsetMap(inserted: e.insertedSecs ?? 0).reading(at: 10) == .program(offset: 0)]
        }
        expectEqual([plan(601.4), plan(601.8), plan(602), plan(602.5)], [[true, true], [true, true], [true, true], [false, false]],
                    "对时 时长: 这里算插了广告的,对时那边一定也算")
    }

    // ---- 选哪份语言包 ----
    do {
        func pick(_ language: String, installed: [String], supported: [String] = ["en_AU", "en_GB", "en_US", "zh_CN", "zh_TW", "ja_JP"], region: String = "CN") -> String? {
            TranscriptSpeechLocale.pick(for: Locale.Language(identifier: language), installed: installed.map(Locale.init(identifier:)),
                                        supported: supported.map(Locale.init(identifier:)), region: Locale.Region(region))?.identifier
        }
        expectEqual([pick("en", installed: ["en_NZ", "en_US", "en_GB"]), pick("en", installed: ["en_GB", "en_NZ", "en_US"])], ["en_US", "en_US"], "对时 语言包: 系统列表顺序变了选的还是同一份")
        expectEqual(pick("en", installed: ["en_US", "en_GB"], region: "GB"), "en_GB", "对时 语言包: 先挑系统所在地区的")
        expectEqual(pick("en", installed: ["en_AU", "ja_JP"]), "en_AU", "对时 语言包: 装好的优先于没装的")
        expectEqual(pick("en", installed: ["ja_JP"]), "en_US", "对时 语言包: 都没装就给默认地区那份去下")
        expectEqual([pick("zh-Hant", installed: ["zh_CN", "zh_TW"]), pick("zh-Hans", installed: ["zh_TW", "zh_CN"])], ["zh_TW", "zh_CN"], "对时 语言包: 中文简繁要一致")
        expectEqual(pick("fr", installed: ["en_US"]), nil, "对时 语言包: 系统不支持就没有")
    }

    do {
        func wants(_ original: Double?, _ session: Double?, web: String? = "com.apple.Safari", aligning: Bool) -> Bool {
            SpotifyEpisodes.Episode(id: "w", title: "T", show: "S", webOriginalDuration: original, sessionDuration: session, webBundleID: web)
                .wantsWebTranscript(aligning: aligning)
        }
        expectEqual([wants(739.6, 882, aligning: false), wants(739.6, 882, aligning: true)], [false, true], "对时 网页版: 插了广告的只在跟随声音时去拿文字稿")
        expectEqual([wants(739.6, 739.8, aligning: false), wants(nil, 882, aligning: false)], [true, true], "对时 网页版: 对得上、还不知道原长的照常拿")
        expectEqual([wants(739.6, 30, aligning: true), wants(739.6, 882, web: nil, aligning: true)], [false, false], "对时 网页版: 试听片段、桌面版的不拿")
    }

    // ---- 歌词窗口里没有文字稿时怎么说 ----
    do {
        let page = URL(string: "spotify:episode:abc")!
        func advice(aligning: Bool = false, ads: SpotifyEpisodes.InsertedAds? = nil, canFollow: Bool = true, page: URL?) -> SpotifyEpisodes.MissingTranscriptAdvice {
            .resolve(aligning: aligning, ads: ads, canFollow: canFollow, page: page)
        }
        func ads(found: Bool, follows: Bool = false) -> SpotifyEpisodes.InsertedAds { .init(transcriptFound: found, follows: follows) }
        expectEqual([advice(page: page), advice(page: nil)], [.openInSpotify(page), .none], "没有文字稿 提示: 没插广告的桌面版说「转录」,网页版只有标题")
        expectEqual([advice(ads: ads(found: true), page: page), advice(ads: ads(found: false), page: page), advice(ads: ads(found: false), page: nil)],
                    [.followAudio(transcriptFound: true), .followAudio(transcriptFound: false), .followAudio(transcriptFound: false)],
                    "没有文字稿 提示: 插了广告、没开「跟随声音」指到开关,没拿到过文字稿的不保证有,网页版一样")
        expectEqual([advice(ads: ads(found: true), canFollow: false, page: page), advice(ads: ads(found: false), canFollow: false, page: page)],
                    [.cannotFollow, .cannotFollow], "没有文字稿 提示: 系统没有「跟随声音」时只说原因")
        expectEqual([advice(aligning: true, ads: ads(found: true, follows: true), page: page), advice(aligning: true, page: page)], [.none, .none],
                    "没有文字稿 提示: 正在对时的只有「文字稿对时中…」")
        expectEqual([advice(ads: ads(found: true, follows: true), page: page), advice(ads: ads(found: false, follows: true), page: page),
                     advice(ads: ads(found: false, follows: true), page: nil)], [.adsInserted, .openInSpotify(page), .none],
                    "没有文字稿 提示: 开着「跟随声音」没在对时,有文字稿的只说插了广告,还没有的照旧说「转录」")
        expectEqual([SpotifyEpisodes.MissingTranscriptAdvice.none, .openInSpotify(page), .followAudio(transcriptFound: true), .cannotFollow, .adsInserted].map(\.saysAdsInserted),
                    [false, false, true, true, true], "没有文字稿 提示: 哪几档标题说插了广告")
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ path: String) -> String { strippingCommentLines((try? String(contentsOfFile: sources.appendingPathComponent(path).path, encoding: .utf8)) ?? "") }
        let window = code("lyrimuse/UI/LyricsWindowView.swift")
        expectEqual([sourceHas(sourceBody("static func reveal()", in: code("lyrimuse/Settings/TranscriptFollowCard.swift")),
                               "SettingsSearchRouter.shared.revealEntry(titleKey: SettingsSearchCatalog.transcriptFollowTitleKey)\nAppActions.shared.openSettings?()"),
                     sourceHas(window, "canFollow: PodcastTranscriptAligner.isSupported")
                        && sourceHas(sourceBody("private func button(", in: window), "case .followAudio: return (L10n.t(\"打开设置\"), \"gearshape\", { TranscriptFollowCard.reveal() })"),
                     SettingsSearchCatalog.entries.filter { $0.titleKey == SettingsSearchCatalog.transcriptFollowTitleKey }.count == 1],
                    [true, true, true], "没有文字稿 提示: 按钮翻到设置里「播客文字稿」那一行")
        expectEqual(sourceHas(sourceBody("private func refreshPlayerSubtitles()", in: code("LyrimuseCore/Local/LocalPlaybackSource.swift")),
                              "SpotifyEpisodes.episode(lastSnapshot)?.insertedAds(follows: TranscriptAlignment.isEnabled)")
                        && sourceHas(code("lyrimuse/UI/PodcastTranscriptAligner.swift"), "TranscriptAlignment.setEnabled(on)\nself?.hearing.forgetDenial()\nself?.source.transcriptTimingChanged()"), true,
                    "没有文字稿 提示: 每拍看一次,拨开关当场换")
    }

    // ---- 录音环:报 48k、实际 44.1k ----
    do {
        let ring = TimedSampleRing(seconds: 4, nominalRate: 48_000)
        func at(_ t: Double) -> Date { Date(timeIntervalSince1970: t) }
        let block = [Float](repeating: 0.5, count: 441)
        func feed(_ count: Int, from start: Double) { for i in 0..<count { ring.write(block, frames: 441, stride: 1, at: start + Double(i) * 0.01) } }
        feed(100, from: 1000)
        expectEqual(ring.clip(last: 3, minimum: 2, now: at(1001)) == nil, true, "对时 录音: 没攒够不给")
        feed(500, from: 1001)
        let clip = ring.clip(last: 3, minimum: 2, now: at(1006))
        expectEqual([ring.clip(last: 3, minimum: 2, now: at(1007.5)) == nil, ring.clip(last: 3, minimum: 2, now: at(1008.5)) == nil], [false, true],
                    "对时 录音: 停了两秒以上的旧录音不给")
        expectEqual([abs((clip?.sampleRate ?? 0) - 44_100) < 5, abs((clip?.startedAt.timeIntervalSince1970 ?? 0) - 1003) < 0.02, abs((clip?.duration ?? 0) - 3) < 0.01, clip?.isSilent == false],
                    [true, true, true, true], "对时 录音: 采样率按回调时刻量,说得清哪一刻出的声")
        feed(50, from: 1010)
        expectEqual(ring.clip(last: 3, minimum: 1, now: at(1010.5)) == nil, true, "对时 录音: 断过之后断点前的不要")
        ring.clear()
        expectEqual(ring.clip(last: 3, minimum: 0, now: at(1010.5)) == nil, true, "对时 录音: 清空之后什么都没有")
    }
}
