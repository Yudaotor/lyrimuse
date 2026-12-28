import Foundation
import LyrimuseCore

// 普通话读音按词读(`MandarinReading`,10 章决策 126)。由 runRomanizationTests 开头调。

private typealias M = MandarinReading

/// 把一句按 `|` 切开当成分词结果,每个词的读音照给:「听|得|懂」+「tīng|de|dǒng」。规则的测试用它,不靠系统词典。
private func fakeWords(_ words: String, _ readings: String) -> (String) -> [M.Word] {
    { _ in
        var at = 0
        return zip(words.split(separator: "|"), readings.split(separator: "|")).map { word, latin in
            defer { at += word.utf16.count }
            return M.Word(start: at, end: at + word.utf16.count, latin: String(latin))
        }
    }
}

@MainActor
func checkMandarinReading() {
    // ---- 规则:分词结果照给,不靠系统词典 ----
    func ruled(_ text: String, _ words: String, _ readings: String) -> String {
        M.latin(text, words: fakeWords(words, readings)) ?? "nil"
    }
    expectEqual(ruled("音乐重新开始", "音乐|重新|开始", "yīnyuè|chóngxīn|kāishǐ"), "yīn yuè chóng xīn kāi shǐ",
                "按词读: 多字词用分词器的读音")
    expectEqual(ruled("听得懂", "听|得|懂", "tīng|de|dǒng"), "tīng de dǒng", "按词读: 单字词只收轻声")
    expectEqual(ruled("我还爱你", "我|还|爱|你", "wǒ|huán|ài|nǐ"), "wǒ hái ài nǐ", "按词读: 单字词带声调的读音不收(还 huán)")
    expectEqual(ruled("寂寞的星期天", "寂寞|的|星期天", "jímò|de|xīngqítiān"), "jì mò de xīng qī tiān",
                "按词读: 不是规范读音的不收(台湾审音)")
    expectEqual(ruled("孩子", "孩子", "háizi"), "hái zi", "按词读: 规范读音的轻声收")
    expectEqual(ruled("宇宙", "宇宙", "uchuu"), "yǔ zhòu", "按词读: 日文读音切不成音节,不收")
    expectEqual(ruled("案内", "案内", "annai"), "àn nèi", "按词读: 整个词没有声调又对不上的是日文读音,不收")
    expectEqual(ruled("女孩子", "女孩子", "nv\u{30C}háizi"), "nǚ hái zi", "按词读: v 加声调是 ü")
    expectEqual(ruled("地球", "", ""), "de qiú", "按词读: 分词器什么都没给,留逐字转写")
    expectEqual(M.latin("地球", words: { _ in [M.Word(start: 0, end: 9, latin: "dìqiú")] }), "de qiú",
                "按词读: 区间越界的词不要")

    // 原位换:不能换到英文里同名的那几个字母上。
    expectEqual(ruled("hide 地球", "hide |地球", "hide|dìqiú"), "hide dì qiú", "按词读: 英文里的 de 不动")
    expectEqual(ruled("我love你的音乐", "我|love|你|的|音乐", "wǒ|love|nǐ|de|yīnyuè"), "wǒlove nǐ de yīn yuè",
                "按词读: 中英混排只换汉字的音节")
    expectEqual(ruled("重庆的长江", "重庆|的|长江", "chóngqìng|de|chángjiāng"), "chóng qìng de cháng jiāng",
                "按词读: ICU 自己按整词读的(重庆)照样对得上位")
    expectEqual(ruled("𠮷野家觉得", "𠮷|野|家|觉得", "jí|yě|jiā|juéde"), "𠮷yě jiā jué de", "按词读: 扩展区汉字占两个 UTF-16 单元")
    // 每一处改动都不许改变音节数和汉字以外的内容。
    for line in ["Ｗow，音乐３號「觉得」！", "我 3 次重新开始", "第12章：长大", "你…觉得·音乐〜", "地\u{3000}球觉得", "(觉得)音乐's"] {
        let old = M.latin(line, style: .perCharacter) ?? "", new = M.latin(line) ?? ""
        expectEqual(new.split(separator: " ").count, old.split(separator: " ").count, "按词读: 音节数不变 \(line)")
        expectEqual(new.contains("jué dé") || new.contains("yīn lè"), false, "按词读: 标点、全角、数字旁边照样改 \(line): \(new)")
        let bare = { (s: String) in s.filter { !($0.isLetter || $0 == " ") } }
        expectEqual(bare(new), bare(old), "按词读: 标点和数字不动 \(line)")
    }
    // 异体字、繁体。
    expectEqual(ruled("妳的", "你|的", "nǐ|de"), "nǐ de", "按词读: 妳按规范字你读")
    expectEqual(ruled("妳", "", ""), "nǐ", "按词读: 异体字不靠分词器也按规范字读")
    expectEqual(ruled("怎麽", "怎么", "zěnme"), "zěn me", "按词读: 繁体字按简体那个字的规范读音判")
    expectEqual(ruled("人蔘", "", ""), "rén shēn", "按词读: 异体字自己的读音规范字也有,留着")

    // 切音节:切法不止一种取跟逐字转写最像的;切不出给定个数是 nil。
    expectEqual(M.split("xīān", guide: ["xī", "ān"]) ?? [], ["xī", "ān"], "按词读: 切音节 西安")
    expectEqual(M.split("fāngǎn", guide: ["fǎn", "gǎn"]) ?? [], ["fān", "gǎn"], "按词读: 有歧义时跟逐字转写最像")
    expectEqual(M.split("nǎr", guide: ["nǎ", "ér"]) == nil, true, "按词读: 儿化切不出两个音节")
    expectEqual(M.isStandard("dì", for: "地", base: "de"), true, "按词读: 多音字表里有的读音")
    expectEqual(M.isStandard("dí", for: "地", base: "de"), false, "按词读: 表里没有的读音不收")

    // 读音表:多音字数量和几条固定的读音,漏跑生成脚本、手改都会露出来。
    let entries = MandarinReadingsTable.polyphones.split(whereSeparator: \.isWhitespace)
    expectEqual(entries.count, 597, "读音表: 多音字个数")
    expectEqual(Set(entries.compactMap(\.first)).count, entries.count, "读音表: 一个字一条")
    expectEqual(entries.allSatisfy { $0.dropFirst().split(separator: ",").count >= 2 }, true, "读音表: 只收多音字")
    let known = Set(MandarinReadingsTable.syllables.split(whereSeparator: \.isWhitespace).map(String.init))
    expectEqual(entries.allSatisfy { $0.dropFirst().split(separator: ",").allSatisfy { known.contains(M.toneless(String($0))) } },
                true, "读音表: 每个读音的音节都在音节表里")
    expectEqual(entries.contains("得dé,de,děi") && entries.contains("重chóng,zhòng"), true, "读音表: 得、重的读音")

    // ---- 接到整行读音上(系统分词器) ----
    for (line, reading) in [
        ("吹得很轻", "chuī de hěn qīng"), ("听得懂", "tīng de dǒng"), ("觉得", "jué de"),
        ("音乐重新开始", "yīn yuè chóng xīn kāi shǐ"), ("地球", "dì qiú"), ("我还爱你", "wǒ hái ài nǐ"),
        ("寂寞的星期天", "jì mò de xīng qī tiān"), ("妳的微笑", "nǐ de wēi xiào"), ("聽得懂", "tīng de dǒng"),
    ] {
        expectEqual(Romanizer.lineReading(line, songLooksJapanese: false, segments: []), reading, "普通话整行读音: \(line)")
    }
    // 逐字注音把整行读音按空格切开,一个音节对一个字。
    let line = "音乐重新开始"
    let words = line.enumerated().map { SyncedLyricWord(text: String($1), startMs: $0 * 100, durationMs: 100) }
    expectEqual(LyricsSyncEngine.buildWordGroups(
        words: words, line: line, japanese: false,
        hanRomanization: Romanizer.lineReading(line, songLooksJapanese: false, segments: []))?.compactMap(\.romanization) ?? [],
                ["yīn", "yuè", "chóng", "xīn", "kāi", "shǐ"], "普通话逐字读音: 跟整行同一份")
    // 日文句子不变;非日文歌里焊进日文行的中文片段按词读。
    let japanese = "火曜日の朝は"
    expectEqual(Romanizer.lineReading(japanese, songLooksJapanese: true, segments: Romanizer.japaneseSegments(japanese)),
                Romanizer.romanize(japanese, japanese: true), "按词读: 日文行还是日文读音")
    expectEqual(M.latin("地球の"), M.latin("地球の", style: .perCharacter), "按词读: 带假名的不改")
    let mixed = "音乐重新开始 さびし"
    expectEqual(Romanizer.lineReading(mixed, songLooksJapanese: false,
                                      segments: Romanizer.japaneseSegments(mixed, songLooksJapanese: false))?
                    .hasPrefix("yīn yuè chóng xīn kāi shǐ"), true, "按词读: 日文行里的中文片段")
    expectEqual(M.syllables("音乐a") == nil, true, "按词读: 逐字读音只给纯汉字")

    checkStoredMandarinReading()
}

/// 存量判据:早先逐字转写生成的认得出来、换成按词读;歌词源给的不动。
@MainActor
private func checkStoredMandarinReading() {
    let lyrics = ["吹得很轻", "音乐重新开始", "我觉得地球很大", "长大以后天长地久", "我还爱你", "听得懂"]
        .enumerated().map { "[00:0\($0).00]\($1)" }.joined(separator: "\n")
    let old = LyricsRomanization.romanizeLRC(lyrics, mandarin: .perCharacter) ?? ""
    let fresh = LyricsRomanization.romanizeLRC(lyrics) ?? ""
    let oldLines = old.split(separator: "\n"), freshLines = fresh.split(separator: "\n")
    expectEqual(zip(oldLines, freshLines).filter { $0 == $1 }.count * 5 < freshLines.count * 4, true,
                "按词读存量前提: 旧读法跟新读法对得上的不到八成")
    let refreshed = { LyricsRomanization.refreshedGeneratedRomanization($0, lyrics: lyrics) }
    expectEqual(refreshed(old), fresh, "按词读存量: 逐字转写生成的换成按词读")
    expectEqual(refreshed(fresh) == nil, true, "按词读存量: 换过的不再换")
    // 歌词源给的:不带声调;带声调、自己按词读。
    let plain = old.split(separator: "\n").map { $0.prefix(10) + M.toneless(String($0.dropFirst(10))) }.joined(separator: "\n")
    expectEqual(refreshed(plain) == nil, true, "按词读存量: 源给的不带声调的不动")
    let joined = old.split(separator: "\n").map { $0.prefix(10) + $0.dropFirst(10).replacingOccurrences(of: " ", with: "") }
        .joined(separator: "\n")
    expectEqual(refreshed(joined) == nil, true, "按词读存量: 源给的连写的不动")
    // 早先给署名行、对唱署名也转写过:那些行按原文对得上,一样认得出是我们生成的。
    let credited = "[00:00.00]作词：方文山\n[00:00.10]作曲：周杰伦\n[00:00.20]编曲：钟兴民\n"
        + lyrics.split(separator: "\n").map { $0.replacingOccurrences(of: "[00:0", with: "[00:1") }.joined(separator: "\n")
    let creditedOld = credited.split(separator: "\n").compactMap { line in
        M.latin(String(line.dropFirst(10)), style: .perCharacter).map { line.prefix(10) + $0 }
    }.joined(separator: "\n")
    let creditedFresh = LyricsRomanization.romanizeLRC(credited) ?? ""
    expectEqual(creditedFresh.split(separator: "\n").count, 6, "按词读存量前提: 署名行现在不出读音")
    expectEqual(LyricsRomanization.refreshedGeneratedRomanization(creditedOld, lyrics: credited), creditedFresh,
                "按词读存量: 带着署名行读音的旧存量也换")
    // 正文换过时间戳、读音还挂在旧时间上的:按整句内容认。日文行不按内容认。
    let shifted = old.replacingOccurrences(of: ".00]", with: ".37]")
    expectEqual(refreshed(shifted), fresh, "按词读存量: 时间戳对不上的旧存量按内容认出来")
    expectEqual(refreshed(plain.replacingOccurrences(of: ".00]", with: ".37]")) == nil, true, "按词读存量: 源给的换了时间照样不动")
    let ja = ["君の名は", "夢を見ていた", "空が青い", "手を伸ばす", "歌をうたう"].enumerated().map { "[00:0\($0).00]\($1)" }.joined(separator: "\n")
    let jaShifted = (LyricsRomanization.romanizeLRC(ja) ?? "").replacingOccurrences(of: ".00]", with: ".37]")
    expectEqual(LyricsRomanization.refreshedGeneratedRomanization(jaShifted, lyrics: ja) == nil, true, "按词读存量: 日文行只按时间标签认")
    expectEqual(LyricsRomanization.sourceProvidedRomanization(old, lyrics: lyrics), "", "按词读存量: 还没重算的不算源给的")
    expectEqual(LyricsRomanization.sourceProvidedRomanization(fresh, lyrics: lyrics), "", "按词读存量: 重算过的不算源给的")
    expectEqual(LyricsRomanization.sourceProvidedRomanization(plain, lyrics: lyrics), plain, "按词读存量: 源给的照旧算源给的")

    // 正在放的歌读音被换掉:只有读音那一行的字变,行数、时间、原文、哪些行有读音都不变,屏上不会重新排行。
    func shown(_ roma: String) -> [(id: String, timeMs: Int, text: String?, reading: String?)] {
        let engine = LyricsSyncEngine()
        engine.load(lyrics: lyrics, lyricsTr: "", lyricsRoma: roma, lyricsYRC: "", romanizationScripts: .default)
        return engine.allLines(idPrefix: "x").map { ($0.id, $0.timeMs, $0.line.mainText, $0.line.romanization) }
    }
    let before = shown(old), after = shown(fresh)
    expectEqual(before.map { "\($0.id)|\($0.timeMs)|\($0.text ?? "")|\($0.reading == nil)" },
                after.map { "\($0.id)|\($0.timeMs)|\($0.text ?? "")|\($0.reading == nil)" }, "按词读存量: 换读音不动行")
    expectEqual(after.map { $0.reading ?? "" }, freshLines.map { String($0.dropFirst(10)) }, "按词读存量: 屏上是新读音")
}
