import Foundation
@testable import LyrimuseCore

// 听声音对齐歌词:唱词匹配、两窗一致与门槛、行首作证、分段复核、什么时候听、自动那一层、接线。
// 由 main.swift 的注册表按组调用。

private typealias Speech = SongSpeechMatch
private typealias Session = SongAlignSession
private typealias Policy = SongAlignPolicy
private typealias Layer = LyricsAutoAlignment

/// 四十行,每行六个不重样的词,每词 0.4 秒,每 4 秒一行,第一行从第 10 秒起。
private let sungWords: [LyricLineWords] = (0..<40).map { line in
    let start = 10000 + line * 4000
    return LyricLineWords(timeMs: start, words: (0..<6).map { LyricWord(startMs: start + $0 * 400, durationMs: 400, text: "w\(line * 6 + $0) ") })
}
private let sungLines: [LyricLine] = sungWords.map { LyricLine(timeMs: $0.timeMs, text: $0.words.map(\.text).joined()) }

/// 从播放位置 `from` 起 12 秒里听到的词,声音比歌词晚 `late` 秒。
private func sung(from: Double, late: Double) -> [(time: Double, text: String)] {
    sungWords.flatMap(\.words).map { (time: Double($0.startMs) / 1000 + late, text: $0.text) }.filter { $0.time >= from && $0.time < from + 12 }
}

/// 够格的一票;`line` 不给就是行首不够两行。
private func vote(_ diff: Double, line: Double? = nil, heard: Int = 20, hits: Int = 15, runnerUp: Int = 2) -> Speech.Vote {
    .init(heard: heard, hits: hits, runnerUp: runnerUp, offset: diff, lineOffset: line ?? diff, lines: line == nil ? 1 : 3)
}

@MainActor
func runSongAlignTests() {
    if let scenario = ProcessInfo.processInfo.environment[songAlignScenarioKey] { return runSongAlignScenario(scenario) }
    runSongAlignScenarios()
    checkSongAlignRound()
    // ---- 匹配 ----
    do {
        let index = Speech.Index(lines: sungLines, words: sungWords, language: .english)
        func diff(_ index: Speech.Index, _ late: Double, from: Double = 50) -> Double? {
            Speech.offset(of: index.vote(heard: sung(from: from, late: late)), wordTimed: index.wordTimed)
        }
        for late in [0, 0.7, -0.7, 12, -12, 30, -30] {
            expectEqual(diff(index, late).map { abs($0 - late) < 0.05 }, true, "唱词匹配: 声音差 \(late) 秒算得出来,晚是正、早是负")
        }
        expectEqual(diff(index, 45, from: 80), nil, "唱词匹配: 差四十秒以上不找")
        expectEqual([index.firstLine, index.lastLine, index.wordTimed ? 1 : 0], [10, 166, 1], "唱词匹配: 头尾两句的时间")
        let byLine = Speech.Index(lines: sungLines, words: [], language: .english)
        expectEqual([byLine.wordTimed ? 1 : 0, diff(byLine, 2).map { abs($0 - 2) < 0.1 ? 1 : 0 } ?? -1], [0, 1], "唱词匹配: 逐行歌词按行首算")
        let other = (0..<30).map { (time: 50 + Double($0) * 0.4, text: "x\($0) ") }
        expectEqual([Speech.offset(of: index.vote(heard: other), wordTimed: true), Speech.offset(of: index.vote(heard: []), wordTimed: true)], [nil, nil],
                    "唱词匹配: 唱的是别的歌、什么都没听到,不下结论")
        expectEqual([vote(1, hits: 7), vote(1, heard: 60, hits: 20), vote(1, hits: 15, runnerUp: 8), vote(1)].map { Speech.offset(of: $0, wordTimed: true) },
                    [nil, nil, nil, 1], "唱词匹配: 对上太少、占比太低、第二像的位置也多,都不算")
        expectEqual([vote(1), vote(1, line: 1.2)].map { Speech.offset(of: $0, wordTimed: false) }, [nil, 1.2], "唱词匹配: 逐行的要两行行首,取行首的差")
        // 副歌唱两遍,分不出是哪一遍。
        let twice = sungWords.prefix(4) + sungWords.prefix(4).map { line in
            LyricLineWords(timeMs: line.timeMs + 20000, words: line.words.map { LyricWord(startMs: $0.startMs + 20000, durationMs: 400, text: $0.text) })
        }
        expectEqual(diff(Speech.Index(lines: [], words: Array(twice), language: .english), 0, from: 10), nil, "唱词匹配: 两处一样像时不下结论")
        // 汉字按读音比:识别成同音字也对得上,繁简一样。
        let han = Array("今年交換禮物要送什麼呢推薦你們看看這次有質感的香氛暖燈").map(String.init)
        let hanLine = LyricLineWords(timeMs: 0, words: han.enumerated().map { LyricWord(startMs: 20000 + $0.offset * 300, durationMs: 300, text: $0.element) })
        let hanIndex = Speech.Index(lines: [], words: [hanLine], language: .mandarin)
        let homophones = Array("今年交换礼物要送什么呢推荐你们看看这次有质感的香分暖灯").map(String.init)
        let hanVote = hanIndex.vote(heard: homophones.enumerated().map { (time: 21.5 + Double($0.offset) * 0.3, text: $0.element) })
        expectEqual(Speech.offset(of: hanVote, wordTimed: true).map { abs($0 - 1.5) < 0.05 }, true, "唱词匹配: 汉字按读音对,不管繁简和同音字")
        // 繁体字单独的读音常和简体不一样(誰、著、藉、乾、瞭),要先转成简体;一个词只算一票。
        let hant = Array("誰還記得那年我們著急趕路藉口喝乾最後一杯酒瞭解彼此").map(String.init), hans = Array("谁还纪德那年窝门着急感鹿借口喝甘最后衣杯九了解笔此").map(String.init)
        let hantLine = LyricLineWords(timeMs: 0, words: hant.enumerated().map { LyricWord(startMs: 20000 + $0.offset * 300, durationMs: 300, text: $0.element) })
        let hansVote = Speech.Index(lines: [], words: [hantLine], language: .mandarin).vote(heard: hans.enumerated().map { (time: 20 + Double($0.offset) * 0.3, text: $0.element) })
        expectEqual([hansVote.heard, hansVote.hits], [hant.count, hant.count], "唱词匹配: 全是同音字、一繁一简,一个字不漏,也不重复计")
        // 日文按拍比:汉字写成假名、长音写法不同也对得上。
        let kanji = [("今日", 0.6), ("は", 0.2), ("天気", 0.6), ("が", 0.2), ("とても", 0.6), ("良い", 0.4), ("ので", 0.4), ("公園", 0.8), ("を", 0.2), ("散歩", 0.6), ("しました", 0.8)]
        func timed(_ words: [(String, Double)], from start: Double) -> [(time: Double, text: String)] {
            var at = start
            return words.map { word in defer { at += word.1 }; return (at, word.0) }
        }
        let kanjiLine = LyricLineWords(timeMs: 30000, words: timed(kanji, from: 30).map { LyricWord(startMs: Int($0.time * 1000), durationMs: 200, text: $0.text) })
        let kana = kanji.map { ($0.0 == "天気" ? "てんき" : $0.0 == "公園" ? "こうえん" : $0.0 == "散歩" ? "さんぽ" : $0.0, $0.1) }
        let kanaVote = Speech.Index(lines: [], words: [kanjiLine], language: .japanese).vote(heard: timed(kana, from: 28))
        expectEqual(Speech.offset(of: kanaVote, wordTimed: true).map { abs($0 + 2) < 0.15 }, true, "唱词匹配: 日文按拍对,汉字写成假名也认得")
        // 识别器把行间的停顿算进下一行头一个词:行首要往后收,不然逐行歌词没有行首可用。
        let paused = sung(from: 50, late: 2).map { word in (time: (Int(word.text.dropFirst().dropLast()) ?? 1) % 6 == 0 ? word.time - 1.6 : word.time, text: word.text) }
        expectEqual(Speech.offset(of: byLine.vote(heard: paused), wordTimed: false).map { abs($0 - 2) < 0.35 }, true, "唱词匹配: 停顿算进行首词时往后收")
        func language(_ s: LyricScript, hokkien: Bool = false, english: Bool = false) -> Speech.Language? { .of(script: s, isHokkien: hokkien, isEnglish: { english }) }
        expectEqual([language(.chinese), language(.cantonese), language(.japanese), language(.other, english: true)], [.mandarin, .cantonese, .japanese, .english], "唱词语言: 能对的四种")
        expectEqual([language(.korean), language(.other), language(.chinese, hokkien: true)], [nil, nil, nil], "唱词语言: 韩语、别的拉丁字母语言、闽南语不对")
    }

    // ---- 两窗一致与门槛 ----
    do {
        func run(_ trigger: Session.Trigger, words: Bool = true, shown: Double = 0, _ votes: [Speech.Vote?]) -> [Session.Step] {
            var s = Session(trigger: trigger, wordTimed: words)
            return votes.enumerated().map { s.note($0.element, from: Double($0.offset) * 10, shown: shown) }
        }
        expectEqual(run(.button, [vote(3), vote(3.2)]), [.more, .move(diff: 3.1, from: 0)], "两窗: 头一窗不动,第二窗一致才挪,整首按它")
        expectEqual(run(.button, [vote(3), vote(5), vote(3.3)]), [.more, .more, .move(diff: 3.15, from: 0)], "两窗: 中间一窗不一样不算数")
        expectEqual(run(.button, [vote(3), vote(3.4)]), [.more, .more], "两窗: 相差 0.4 秒不算一致")
        expectEqual(run(.button, [vote(3), nil, vote(3)]).last, .move(diff: 3, from: 0), "两窗: 中间有一窗没听出来不影响")
        expectEqual([run(.button, [vote(0.45, line: 0.45), vote(0.45, line: 0.45)]).last, run(.auto, [vote(0.45, line: 0.45), vote(0.45, line: 0.45)]).last],
                    [.move(diff: 0.45, from: 0), .fine], "门槛: 逐字按钮 0.4 秒,自动 0.6 秒")
        expectEqual([run(.button, words: false, [vote(0, line: 0.5), vote(0, line: 0.5)]).last, run(.button, words: false, [vote(0, line: 0.7), vote(0, line: 0.7)]).last],
                    [.fine, .move(diff: 0.7, from: 0)], "门槛: 逐行歌词按钮也是 0.6 秒")
        expectEqual([run(.button, shown: 3, [vote(3), vote(3)]).last, run(.button, shown: -2, [vote(0), vote(0)]).last], [.fine, .move(diff: 0, from: 0)],
                    "门槛: 比的是屏上现在的样子,已经挪对的不动,挪错的挪回来")
        expectEqual(run(.button, Array(repeating: nil, count: 8)), Array(repeating: .more, count: 7) + [.unclear], "两窗: 听满八窗还是看不出就算了")
        var long = Session(trigger: .button, wordTimed: true, introSecs: 100)
        expectEqual((0..<16).filter { long.note(nil, from: Double($0) * 10, shown: 0) == .unclear }, [15], "两窗: 前奏长的多听一会儿")
        // 听出来之后就不再收票。
        var done = Session(trigger: .button, wordTimed: true)
        done.stop()
        expectEqual([done.note(vote(3), from: 0, shown: 0), done.note(vote(3), from: 10, shown: 0)], [.more, .more], "两窗: 停了以后不再下结论")
    }

    // ---- 行首作证 ----
    do {
        func run(_ votes: [Speech.Vote]) -> [Session.Step] {
            var s = Session(trigger: .button, wordTimed: true)
            return votes.enumerated().map { s.note($0.element, from: Double($0.offset) * 10, shown: 0) }
        }
        expectEqual(run([vote(0.5, line: 0.05), vote(0.5, line: 0.05)]).last, .fine, "行首作证: 整窗说差半秒、行首说没差,是字拖长了,不挪")
        expectEqual(run([vote(0.75, line: -0.35), vote(0.75, line: -0.35)]).last, .fine, "行首作证: 行首说的是反方向,不挪")
        expectEqual(run([vote(0.5, line: 0.45), vote(0.5, line: 0.45)]).last, .move(diff: 0.5, from: 0), "行首作证: 行首也差这么多,挪")
        expectEqual(run([vote(-0.5, line: -0.45), vote(-0.5, line: -0.45)]).last, .move(diff: -0.5, from: 0), "行首作证: 往早里挪一样算")
        expectEqual(run([vote(0.5), vote(0.5), vote(0.5, line: 0.5)]), [.more, .more, .move(diff: 0.5, from: 0)], "行首作证: 行首不够两行就再听一窗")
        expectEqual(run([vote(1.2, line: 0.1), vote(1.2, line: 0.1)]).last, .move(diff: 1.2, from: 0), "行首作证: 差一秒以上不用作证")
    }

    // ---- 分段复核 ----
    do {
        func settled(_ diff: Double, shown: Double = 0) -> Session {
            var s = Session(trigger: .auto, wordTimed: true)
            _ = s.note(vote(diff), from: 0, shown: shown)
            _ = s.note(vote(diff), from: 10, shown: shown)
            return s
        }
        var s = settled(5)
        expectEqual([s.phase == .resting(after: 10), s.isListening], [true, false], "复核: 下了结论先歇着")
        s.resume(at: 30)
        expectEqual(s.isListening, false, "复核: 不到三十秒不听")
        s.resume(at: 41)
        expectEqual([s.phase == .checking, s.note(vote(5.3), from: 41, shown: 5) == .more, s.phase == .resting(after: 41)], [true, true, true],
                    "复核: 还是一样就再歇着,不停")
        // 真值前 90 秒差 5、之后差 9,十秒一窗一路放到底:每 30 秒听一窗,后半段变了照样跟上。
        do {
            var song = Session(trigger: .auto, wordTimed: true), at = 0.0, shown = 0.0, moves: [Session.Step] = [], windows = 0
            while at < 240 {
                song.resume(at: at)
                guard song.isListening else { at += 1; continue }
                windows += 1
                if case .move(let diff, let from) = song.note(vote(at < 90 ? 5 : 9), from: at, shown: shown) { shown = diff; moves.append(.move(diff: diff, from: from)) }
                at += song.isListening ? 10 : 13
            }
            expectEqual(moves, [.move(diff: 5, from: 0), .move(diff: 9, from: 100)], "复核: 听过一次一样之后,更后面变了也跟得上")
            expectEqual(windows, 10, "复核: 四分钟的歌一共听 10 窗")
        }
        // 核过的地方不再听:拖回来、单曲循环再放一遍都一样;没核过的地方照听。
        do {
            var song = settled(0)
            for at in [40.0, 70, 100] { song.resume(at: at); _ = song.note(vote(0), from: at, shown: 0) }
            func listens(at position: Double) -> Bool { var s = song; s.jumped(); s.resume(at: position); return s.isListening }
            expectEqual([0, 25, 60, 129, 131].map(listens), [false, false, false, false, true], "复核: 核过的各处 30 秒以内不再听")
            expectEqual([0, 60, 131].map { Session.rest(at: $0, checked: song.checked) }, [130, 70, 0], "复核: 离下一处没核过的还有多久")
            song.resume(at: 131)
            song.jumped()
            song.resume(at: 20)
            expectEqual(song.isListening, false, "复核: 正听着被拖回核过的地方就停下")
        }
        // 拖到了显示成 9 秒的那一段:听出来是 5,跟头一个结论一样,跟屏上不一样,要换。
        var elsewhere = settled(5)
        elsewhere.resume(at: 50)
        expectEqual([elsewhere.note(vote(5), from: 50, shown: 9), elsewhere.note(vote(5), from: 60, shown: 9)], [.more, .move(diff: 5, from: 50)],
                    "复核: 比的是屏上这一段用的数,不是最早那个结论")
        var ended = settled(5)
        ended.stop()
        ended.resume(at: 200)
        expectEqual(ended.isListening, false, "复核: 停了以后不再听")
        var turn = settled(5)
        turn.resume(at: 50)
        expectEqual([turn.note(vote(9), from: 50, shown: 5), turn.note(vote(9), from: 60, shown: 5)], [.more, .move(diff: 9, from: 50)], "复核: 后半段变了,两窗一致才换,从那里起算")
        expectEqual(turn.phase, .resting(after: 60), "复核: 换过一段之后再歇着,后面还核")
        var lost = settled(5)
        lost.resume(at: 50)
        expectEqual((0..<5).map { lost.note(nil, from: 50 + Double($0) * 10, shown: 5) }, Array(repeating: .more, count: 4) + [.finished], "复核: 听不出来保持原样,不报没听出来")
        // 换过一段之后,前一段的票不能拿来跟后面的凑。
        var back = settled(5)
        back.resume(at: 50)
        _ = back.note(vote(9), from: 50, shown: 5)
        _ = back.note(vote(9), from: 60, shown: 5)
        back.resume(at: 100)
        expectEqual(back.note(vote(5), from: 100, shown: 9), .more, "复核: 又变回去也要重新听满两窗")
        // 头一段差得不够门槛没挪,后面差出 0.5 秒:按钮的 0.4 秒只管头一次。
        var slight = Session(trigger: .button, wordTimed: true)
        _ = slight.note(vote(0.3), from: 0, shown: 0)
        _ = slight.note(vote(0.3), from: 10, shown: 0)
        slight.resume(at: 60)
        expectEqual([slight.note(vote(-0.5, line: -0.5), from: 60, shown: 0) == .more, slight.phase == .resting(after: 60)], [true, true], "复核: 后面要差到 0.6 秒才换")
        // 反复拖回同一小段,听到的是同一段声音,不算两份证据;半速放时一窗只占 6 秒,隔 5 秒就是另一窗。
        func again(_ step: Double, span: Double = 12) -> Session.Step {
            var s = Session(trigger: .button, wordTimed: true)
            _ = s.note(vote(3), from: 50, span: span, shown: 0)
            return s.note(vote(3), from: 50 + step, span: span, shown: 0)
        }
        expectEqual([again(0), again(-0.6), again(8), again(10), again(-10), again(5, span: 6)],
                    [.more, .more, .more, .move(diff: 3, from: 0), .move(diff: 3, from: 0), .move(diff: 3, from: 0)], "两窗: 同一段声音听两遍不算两窗一致")
        // 来回变也只换这么多次。
        var flip = settled(5), moves = 1, at = 10.0
        for turn in 0..<10 {
            at += 40
            flip.resume(at: at)
            for _ in 0..<2 {
                if case .move = flip.note(vote(turn % 2 == 0 ? 9 : 5), from: at, shown: turn % 2 == 0 ? 5 : 9) { moves += 1 }
                at += 10
            }
        }
        expectEqual([moves, flip.phase == .done ? 1 : 0], [4, 1], "复核: 一首歌最多换四次")
        var fine = settled(0)
        fine.resume(at: 60)
        expectEqual(fine.phase, .checking, "复核: 头一段本来就对,后面照样核")
    }

    // ---- 什么时候该听 ----
    do {
        var auto = Policy.Situation()
        auto.autoEnabled = true; auto.recognizerReady = true; auto.isPlaying = true; auto.hasTimedSong = true; auto.suspicion = .duration
        auto.hasAudience = true; auto.position = 60; auto.firstLine = 10; auto.lastLine = 200
        func with(_ base: Policy.Situation, _ change: (inout Policy.Situation) -> Void) -> Policy.Mode {
            var s = base
            change(&s)
            return Policy.mode(s, phase: .searching)
        }
        expectEqual(with(auto) { _ in }, .listening, "该不该听: 开着自动、可疑、有人看,听")
        expectEqual([with(auto) { $0.autoEnabled = false }, with(auto) { $0.suspicion = nil }, with(auto) { $0.handTuned = true }, with(auto) { $0.settled = true },
                     with(auto) { $0.hasAudience = false }, with(auto) { $0.isPlaying = false }, with(auto) { $0.hasTimedSong = false },
                     with(auto) { $0.recognizerReady = false }], Array(repeating: .off, count: 8),
                    "该不该听: 没开、不可疑、手调过、听过了、没人看、暂停、没有带时间的歌词、没语言包,都不听")
        expectEqual([with(auto) { $0.position = 211 }, with(auto) { $0.firstLine = 100 }, with(auto) { $0.canHear = false }], [.off, .waiting(secs: 25), .deaf],
                    "该不该听: 唱完了不听,前奏里先等着,读不到声音另算")
        var asked = auto
        asked.autoEnabled = false; asked.requested = true; asked.suspicion = nil; asked.handTuned = true; asked.settled = true
        expectEqual([with(asked) { _ in }, with(asked) { $0.isPlaying = false }, with(asked) { $0.hasTimedSong = false }, with(asked) { $0.hasAudience = false }],
                    [.listening, .off, .off, .off], "该不该听: 点了按钮,手调过、听过了也听;暂停、没有歌词、锁屏没人看照样不听")
        expectEqual([Policy.mode(asked, phase: .checking), Policy.mode(auto, phase: .checking), Policy.mode(auto, phase: .done)], [.listening, .listening, .off],
                    "该不该听: 复核照听,完了就停")
        expectEqual([Policy.mode(auto, phase: .resting(after: 50)), Policy.mode(auto, phase: .resting(after: 20)),
                     Policy.mode(auto, phase: .resting(after: 50), checked: [50, 70, 95])], [.waiting(secs: 20), .listening, .waiting(secs: 65)],
                    "该不该听: 歇着的时候只等,等到没核过的地方")
        var ending = auto
        ending.position = 185
        expectEqual([Policy.mode(ending, phase: .resting(after: 180)), Policy.mode(ending, phase: .resting(after: 150))], [.off, .listening],
                    "该不该听: 下一处要听的已经过了最后一句,连定时器都不留")
        func suspicion(radio: Bool = false, mv: Bool = false, _ lyrics: Double?, _ playing: Double?) -> Policy.Suspicion? {
            Policy.suspicion(isRadio: radio, isMusicVideo: mv, lyricsSecs: lyrics, playingSecs: playing)
        }
        expectEqual([suspicion(200, 203), suspicion(200, 197), suspicion(200, 202.9), suspicion(nil, 200), suspicion(0, 200), suspicion(200, nil)],
                    [.duration, .duration, nil, nil, nil, nil], "可疑: 时长差三秒以上才算,有一头不知道不算")
        expectEqual([suspicion(radio: true, 200, 200), suspicion(mv: true, nil, 200)], [.radio, .musicVideo], "可疑: 电台、MV 不看时长")
    }

    // ---- 自动那一层:怎么叠、正负号 ----
    do {
        func total(_ layer: Layer, at ms: Int, hand: Int, player: Int = 0, companion: @escaping (Int) -> Int = { _ in 0 }) -> Int {
            hand + player + companion(ms) + layer.offsetMs(atMs: ms, companionMs: companion)
        }
        // 声音比歌词晚 2 秒:歌词要退后 2 秒,引擎口径是 -2000。
        let late = Layer(state: .aligned, segments: [.init(fromMs: 0, atMs: 50000, neededMs: -2000)])
        expectEqual(late.offsetMs(atMs: 1000) { _ in 0 }, -2000, "叠加: 声音晚,歌词往后退")
        let onHand = Layer(state: .aligned, segments: [.init(fromMs: 0, atMs: 50000, neededMs: -2000)], manualMs: 700, playerMs: -100)
        expectEqual(total(onHand, at: 0, hand: 700, player: -100), -2000, "叠加: 手调过的歌,加起来正好是听出来的那个数")
        expectEqual(total(onHand, at: 0, hand: 900, player: -100), -1800, "叠加: 之后再调照样看得见")
        expectEqual([total(late, at: 0, hand: 0) { _ in 500 }, total(late, at: 0, hand: 0) { _ in 0 }], [-2000, -2000], "叠加: MV、空间音频的偏移晚到,总和不变")
        // MV 自己分段:在 50 秒处听的,那一段多 300;前面那段少 300,相对关系留着。
        expectEqual([total(late, at: 0, hand: 0) { $0 >= 40000 ? 300 : 0 }, total(late, at: 60000, hand: 0) { $0 >= 40000 ? 300 : 0 }], [-2300, -2000], "叠加: MV 前后段的差别照旧")
        let two = Layer(state: .aligned, segments: [.init(fromMs: 0, atMs: 20000, neededMs: 1000), .init(fromMs: 90000, atMs: 95000, neededMs: 5000)])
        expectEqual([0, 89999, 90000, 200000].map { two.offsetMs(atMs: $0) { _ in 0 } }, [1000, 1000, 5000, 5000], "叠加: 后半段换了值,只从那里起换")
        expectEqual([Layer(state: .fine), Layer(state: .declined, segments: late.segments)].map { $0.offsetMs(atMs: 0) { _ in 0 } }, [0, 0], "叠加: 没挪、撤回过的不加")
    }

    // ---- 自动那一层:存 ----
    do {
        let defaults = InMemoryUserDefaults.make()!
        func key(_ secs: Double?, station: String? = nil, track: String = "a|b|f1") -> String { LyricsAutoAlignStore.key(trackKey: track, stationHash: station, durationSecs: secs) }
        expectEqual([key(200.4), key(nil), key(0), key(200, track: ""), key(200, track: "a|b|")], ["a|b|f1|200", "", "", "", ""], "存 键: 带时长,没有歌词、不知道时长不存")
        expectEqual([key(200, station: "S"), key(nil, station: "S"), key(200, station: "")], ["a|b|f1|@S", "a|b|f1|@S", ""], "存 键: 电台按台,认不出台不存")
        let layer = Layer(state: .aligned, segments: [.init(fromMs: 0, atMs: 1, neededMs: 900)])
        let store = LyricsAutoAlignStore(defaults: defaults)
        store.set(layer, forKey: key(200))
        expectEqual([key(200), key(201), key(199), key(203), key(200, track: "a|b|f2")].map { store.alignment(forKey: $0) == layer }, [true, true, true, false, false],
                    "存: 时长差一秒算同一份录音,换了歌词、换了录音不套用")
        expectEqual([LyricsAutoAlignStore(defaults: defaults).alignment(forKey: key(200)) == layer, store.alignedCount == 1], [true, true], "存: 重开 App 还在")
        expectEqual(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("np:lyrics") }, [LyricsAutoAlignStore.defaultsKey], "存: 只写自己那个键,不碰手调的")
        store.noteMiss(forKey: key(300))
        let once = store.isSettled(forKey: key(300))
        store.noteMiss(forKey: key(300))
        expectEqual([once, store.isSettled(forKey: key(300)), store.isSettled(forKey: key(200))], [false, true, true], "存: 两次没听出来、有过结论的,不再自动听")
        store.removeAll()
        expectEqual([store.alignedCount == 0, store.isSettled(forKey: key(300)), defaults.string(forKey: LyricsAutoAlignStore.defaultsKey) == nil], [true, false, true], "存: 清除全部,一点不剩")
    }

    // ---- 接线 ----
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ path: String) -> String { strippingCommentLines((try? String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)) ?? "") }
        let source = code("LyrimuseCore/Local/LocalPlaybackSource.swift"), aligner = code("lyrimuse/UI/SongLyricsAligner.swift")
        let apply = sourceBody("private func applyOffsets(", in: source)
        expectEqual([sourceHas(apply, "syncEngine.offsetMs = effective + musicVideoOffsetMs + spatialAudioOffsetMs + heardOffsetMs"),
                     sourceHas(apply, "let effectiveWithLRC = effective + musicVideoOffsetMs + spatialAudioOffsetMs + heardOffsetMs + syncEngine.lrcOffsetMs"),
                     sourceHas(apply, "appliedHandOffsetMs = handOffsetMs"), apply.contains("declineHeardAlignment")],
                    [true, true, true, false],
                    "接线: 引擎和对外报的偏移都加上这一层;重算不算用户调过")
        expectEqual(sourceHas(sourceBody("private func scheduleNextTick(", in: source),
                              "if let start = heardSteps.first(where: { $0.fromMs > pos })?.fromMs { next = min(next ?? start, start) }"), true,
                    "接线: 换段那一刻排一拍,不等到下一秒")
        let adopt = sourceBody("public func adoptHeardAlignment(", in: source), undo = sourceBody("public func undoHeardAlignment()", in: source)
        expectEqual([adopt, undo].map { $0.isEmpty || $0.contains("LyricsOffsetStore") }, [false, false], "接线: 听出来的、撤回都不写手调那份")
        expectEqual([sourceHas(adopt, "neededMs: -Int((diff * 1000).rounded())"),
                     sourceHas(sourceBody("public func shownLyricsDelaySecs(", in: source), "-Double(handOffsetMs + playerOwnOffsetMs + companionOffset(atRawMs: rawMs) + heardOffset(atRawMs: rawMs)) / 1000")],
                    [true, true], "接线: 秒差换成偏移要反号,声音晚就是歌词退后")
        let jump = sourceBody("private func noteJump(", in: aligner), drop = sourceBody("private func dropSound()", in: aligner), adoptSong = sourceBody("private func adopt(", in: aligner)
        expectEqual([sourceHas(jump, "dropSound()"), sourceHas(drop, "ear.clear()"), sourceHas(drop, "generation += 1"), sourceHas(adoptSong, "dropSound()"),
                     sourceHas(aligner, "guard turn == self.generation")], [true, true, true, true, true], "接线: 拖动、倍速、换歌都丢掉旧录音,识别到一半的也不算")
        let started = sourceBody("func start()", in: aligner)
        expectEqual([sourceHas(started, "guard let self, self.isEngaged else { return }"), sourceBody("private func evaluate()", in: aligner).contains("primeAuthorization"),
                     sourceBody("private func apply(", in: aligner).contains("primeAuthorization")], [true, false, false], "接线: 没人用时直接返回,自动听不弹授权框")
        var pressed = TranscriptHearing()
        let t0 = Date(timeIntervalSince1970: 5_000_000)
        pressed.heard(.audible, outputting: true, at: t0)
        pressed.restart()
        pressed.forgetDenial()
        for i in 1...13 { pressed.heard(.silent, outputting: true, at: t0 + Double(i)) }
        expectEqual([pressed.phase == .deaf, pressed.likelyDenied], [true, false], "接线: 听到过声音之后再按,读到静音是播放器自己没声,不说没授权")
        let request = sourceBody("func request()", in: aligner)
        expectEqual([sourceHas(request, "hearing.restart()"), sourceHas(request, "hearing.forgetDenial()"), request.contains("TranscriptHearing()"),
                     sourceHas(started, "source.$trackLyricsOffsetMs.removeDuplicates()") && sourceHas(started, "source.$heardAlignmentDeclines.removeDuplicates()")], [true, true, false, true],
                    "接线: 按按钮不忘掉听到过声音,手调一变就重新判断该不该听")
        func playing(video: Bool = false, radio: Bool = false, tuned: Bool = false, secs: Double = 215) -> LocalPlaybackSource.AlignableSong {
            .init(key: "k", trackKey: "t", bundleID: "b", durationSecs: secs, isRadio: radio, isMusicVideo: video, handTuned: tuned)
        }
        expectEqual([playing(video: true), playing(radio: true), playing(tuned: true), playing(secs: 215.2), playing()].map { $0.needsReview(since: playing()) },
                    [true, true, true, false, false], "接线: 后来才认出是 MV、手调改了要重判,时长的零头不算")
        let evaluate = sourceBody("private func evaluate()", in: aligner), noted = sourceBody("private func note(", in: aligner)
        expectEqual([sourceHas(evaluate, "round.session == nil, current.needsReview(since: song)"),
                     sourceHas(sourceBody("private func adopt(", in: aligner), "preparation?.cancel()"),
                     sourceHas(sourceBody("private func lyricsVersionSecs()", in: aligner), "while durationReads < LocalPlaybackSource.musicVideoSongDurationAttempts")],
                    [true, true, true], "接线: 还没开始听就重新备一遍,换歌停掉上一遍,歌曲版时长晚到会再读几次")
        let ready = sourceBody("private func prepareIfNeeded()", in: aligner)
        expectEqual([sourceHas(aligner, "private var isWatched: Bool { source.isPlayingNow && LyricsAudience.isPresent }"),
                     sourceHas(ready, "if !isWatched { guard preparation != nil, round.session == nil else { return } preparation?.cancel()"),
                     sourceCount(aligner, "prepare(") == 2, sourceHas(evaluate, "prepareIfNeeded()")],
                    [true, true, true, true], "接线: 暂停、没人看时不读盘不备歌,备到一半也放下")
        expectEqual([evaluate.range(of: "stopIfDeclined()").map { stop in evaluate.range(of: "round.resume(").map { stop.lowerBound < $0.lowerBound } ?? false } ?? false,
                     noted.range(of: "stopIfDeclined()").map { stop in noted.range(of: "round.note(").map { stop.lowerBound < $0.lowerBound } ?? false } ?? false,
                     sourceHas(sourceBody("private func beginSession()", in: aligner), "declines: source.heardAlignmentDeclines"),
                     sourceHas(evaluate, "let current, let song, current.continues(song)"),
                     sourceHas(aligner, "if broken, self.round.recognitionFailed() { return self.giveUpUnclear() }"),
                     sourceHas(jump, "round.jumped()"), sourceHas(noted, "isFirst: first"),
                     sourceHas(sourceBody("func request()", in: aligner), "guard canRequest, LyricsAudience.isPresent else { return }")],
                    Array(repeating: true, count: 8), "接线: 用户归零先停、再判该不该听;时长抖动不从头来;识别连着失败收手;没人看时按不动")
        let stopped = sourceBody("private func stopIfDeclined()", in: aligner), begun = sourceBody("private func beginSession()", in: aligner)
        expectEqual([sourceHas(stopped, "preparation?.cancel()"), sourceHas(stopped, "needsPreparation = false"),
                     sourceHas(evaluate, "round.resume(at: here, nextSung: sung)"), sourceHas(evaluate, "checked: $0.checked, nextSung: sung)"),
                     sourceHas(noted, "nextSung: nextSung(delay: shown, span: span)"),
                     sourceHas(sourceBody("private func situation(", in: aligner), "s.delay = shownDelay(at: here)"),
                     sourceHas(begun, "introSecs: index.firstLine + shownDelay(at: here) - here")],
                    Array(repeating: true, count: 7), "接线: 停的时候备到一半的也放下;间奏、曲头曲尾都按屏上差的秒数算")
        expectEqual(aligner.contains("AVAudioFile") || aligner.contains("URLSession") || aligner.contains("TelemetryActivity"), false, "接线: 声音不写盘、不上传,也不进遥测")
    }
}
