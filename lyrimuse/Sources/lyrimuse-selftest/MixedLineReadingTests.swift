import Foundation
import LyrimuseCore

// 日文行里夹英文时日文段单独分词、英文照原文;括号里写着唱法的按括号读一次(10 章决策 120)。由 runRomanizationTests 开头调。

/// 句子 → 标准读音。比对时不看空格、撇号:分词器怎么断词不是这里要管的。
private let mixedLines: [(line: String, reading: String)] = [
    ("Oh darling darling 止まらない dance", "Oh darling darling tomaranai dance"),
    ("Baby 君と歩いた道", "Baby kimi to aruita michi"),
    ("Don't stop 悩んでばかり my love", "Don't stop nayande bakari my love"),
    ("Hold me now 信じたいのに", "Hold me now shinjitai noni"),
    ("I miss you 今日も明日も待っている", "I miss you kyou mo asu mo matte iru"),
    ("夜の空へ fly away", "yoru no sora e fly away"),
    ("君の声が聞こえる in my heart", "kimi no koe ga kikoeru in my heart"),
    ("Stay with me 朝が来るまで", "Stay with me asa ga kuru made"),
    ("手をつないで walking down the street", "te o tsunaide walking down the street"),
    ("涙が落ちる before you go", "namida ga ochiru before you go"),
    ("Hey boy 忘れないで", "Hey boy wasurenaide"),
    ("忘れない forever and ever", "wasurenai forever and ever"),
    ("星が光る tonight", "hoshi ga hikaru tonight"),
    ("One more time 抱きしめたい", "One more time dakishimetai"),
    ("You and me 二人の世界", "You and me futari no sekai"),
    ("生きている I'm alive", "ikite iru I'm alive"),
    ("生まれた日から it's my life", "umareta hi kara it's my life"),
    ("Just a dream 夢を見ていた", "Just a dream yume o mite ita"),
    ("海へ行こう let's go to the beach", "umi e ikou let's go to the beach"),
    ("Rainy day 雨が降る前に", "Rainy day ame ga furu mae ni"),
    ("風に乗って we can fly", "kaze ni notte we can fly"),
    ("Tell me why 言えない言葉", "Tell me why ienai kotoba"),
    ("消えない傷 deep inside", "kienai kizu deep inside"),
    ("Kiss me 目を閉じて", "Kiss me me o tojite"),
    ("空を見上げて looking for the light", "sora o miagete looking for the light"),
    ("Shining star 遠くの海へ", "Shining star tooku no umi e"),
    ("笑って欲しい please smile again", "waratte hoshii please smile again"),
    ("Good morning 新しい朝", "Good morning atarashii asa"),
    ("走り出した on the road", "hashiridashita on the road"),
    ("Never let you go 離さない", "Never let you go hanasanai"),
    ("心の奥で crying for you", "kokoro no oku de crying for you"),
    ("My girl 花が咲いた", "My girl hana ga saita"),
    ("変わらない味 sweet and sour", "kawaranai aji sweet and sour"),
    ("Dance with me 踊り続けよう", "Dance with me odoritsudzukeyou"),
    ("帰りたい場所 is home", "kaeritai basho is home"),
    ("月の下で under the moonlight", "tsuki no shita de under the moonlight"),
    ("Baby 静かに眠る街 good night", "Baby shizuka ni nemuru machi good night"),
    ("Oh yeah 待っている人 can you hear me", "Oh yeah matte iru hito can you hear me"),
    ("Believe in 自分の力 all the way", "Believe in jibun no chikara all the way"),
    ("Love 時が流れる forever", "Love toki ga nagareru forever"),
    ("We are 探している鍵 and the door", "We are sagashite iru kagi and the door"),
    ("Hello 終わらない旅 goodbye", "Hello owaranai tabi goodbye"),
    ("Baby 2人だけの世界 tonight", "Baby futari dake no sekai tonight"),
    ("I love you 愛してる and you", "I love you aishiteru and you"),
    ("Say 上を向いて walk on", "Say ue o muite walk on"),
    ("Go 前へ進め step by step", "Go mae e susume step by step"),
]

private func flat(_ s: String) -> String { s.filter { !$0.isWhitespace && $0 != "'" } }

private func reading(_ line: String, marks: [KanaAnnotation.Mark] = [], japaneseSong: Bool = true) -> String {
    Romanizer.lineReading(line, songLooksJapanese: japaneseSong,
                          segments: Romanizer.japaneseSegments(line, marks: marks, songLooksJapanese: japaneseSong)) ?? line
}

func checkMixedLineReading() {
    expectEqual(mixedLines.count >= 40, true, "日英混排: 样例够数")
    for (line, expected) in mixedLines {
        expectEqual(flat(reading(line)), flat(expected), "日英混排: \(line)")
        // 整行兜底不并「2人」这类数量词。
        guard !line.contains(where: \.isNumber) else { continue }
        expectEqual(Romanizer.romanize(line, japanese: true).map(flat), flat(expected), "日英混排: 整行兜底同样 \(line)")
    }

    // 日文段跟单独一行读得一样;换个位置、换种字母都不影响。
    for japanese in ["止まらない", "君と歩いた道", "悩んでばかり", "目を閉じて", "2人だけの世界", "新しい朝"] {
        let alone = reading(japanese)
        for (before, after) in [("Baby ", ""), ("", " tonight"), ("I'm, ", " (yeah)"), ("Ｂａｂｙ ", " café"), ("R&B ", " U2")] {
            expectEqual(reading(before + japanese + after), before + alone + after, "日英混排: 日文段等于单独一行 \(before + japanese + after)")
        }
    }
    // 紧挨着、没有空格的也分开;数字跟着字母走,挨着汉字的归日文。
    expectEqual(reading("Tシャツを着て"), "T shatsu o ki te", "日英混排: 字母紧挨着片假名")
    expectEqual(reading("CDを買った"), "CD o katta", "日英混排: 缩写照原文")
    expectEqual(reading("3Dメガネ"), "3D megane", "日英混排: 数字连着字母")
    expectEqual(reading("君はmy friendだよ"), "kimi wa my friend da yo", "日英混排: 句中紧挨着")
    expectEqual(reading("あっ baby"), "a baby", "日英混排: 促音不双写英文首字母")
    // 片段位置对得上原文,逐词读音靠它。
    let line = "Baby 君と dance 夜に" as NSString
    for seg in Romanizer.japaneseSegments(line as String) {
        let piece = line.substring(with: NSRange(location: seg.utf16Start, length: seg.utf16Length))
        expectEqual(["Baby": "Baby", "君": "kimi", "と": "to", "dance": "dance", "夜": "yoru", "に": "ni"][piece], seg.latin,
                    "日英混排: 片段位置 \(piece)")
    }
    expectEqual(Romanizer.kanaReading("Baby 君と歩いた道", segments: Romanizer.japaneseSegments("Baby 君と歩いた道")),
                "Baby きみとあるいたみち", "日英混排: 假名读音")
    // 不夹拉丁字母的行整行交给分词器,切法一个词都不变。
    for text in ["君の手、離さない。", "大丈夫 大丈夫", "三更半夜 さびし的我", "ロシア Щука", "사랑해 愛", "20人で"] {
        expectEqual(Romanizer.scriptRuns(in: text).count, 1, "日英混排: 没有拉丁字母不分段 \(text)")
    }

    // 存量:早先预生成的那份,混排行再多也认得出是我们生成的、整份换成现在的读法;歌词源给的不动。
    let lyrics = "[00:01.00]君の声が\n[00:02.00]夜の空へ\n[00:03.00]手を伸ばして\n[00:04.00]Baby 君と歩いた道\n[00:05.00]Don't stop 悩んで"
    let fresh = LyricsRomanization.romanizeLRC(lyrics) ?? ""
    expectEqual(fresh.contains("[00:04.00]Baby kimi to arui ta michi"), true, "日英混排: 预生成跟现算一样")
    let steady = fresh.split(separator: "\n").prefix(3).joined(separator: "\n")
    let old = steady + "\n[00:04.00]Baby kun to arui ta michi\n[00:05.00]Don't stop  nō nde"
    expectEqual(LyricsRomanization.refreshedGeneratedRomanization(old, lyrics: lyrics), fresh, "日英混排: 存量按新读法重算")
    let source = "[00:01.00]kimi no koega\n[00:02.00]yorunosorae\n[00:03.00]te wo nobashite\n[00:04.00]Baby kimito aruita michi"
    expectEqual(LyricsRomanization.refreshedGeneratedRomanization(source, lyrics: lyrics), nil, "日英混排: 歌词源给的读音不换")

    // 折行的词界同一套切法:不在「止まら」中间断。
    let breaks = LyricsSegmenter.WordBreaks(text: "Oh darling darling 止まらない dance", script: .japanese)
    expectEqual((20 ... 21).map { breaks?.penalty(at: $0) == nil }, [true, true], "日英混排: 折行不断在日文词中间")

    checkGlossedReading()
}

private func checkGlossedReading() {
    for (line, expected) in [
        ("運命(さだめ)に抗う", "sadame ni aragau"), ("運命（さだめ）に抗う", "sadame ni aragau"),
        ("抱(いだ)いて", "idai te"), ("宇宙(そら)へ fly away", "sora e fly away"), ("瞬間(とき)を止めて", "toki o tome te"),
        ("良(い)い夜", "ii yoru"), ("千本桜(せんぼんざくら)", "senbonzakura"), ("女(ひと)の声", "hito no koe"),
        ("永遠(とわ)に", "towa ni"), ("時代(とき)が過ぎ運命(さだめ)を知る", "toki ga sugi sadame o shiru"),
        ("大人(おとな)気ない", "otona ki nai"), ("心(こころ)中で", "kokoro naka de"), ("人(ひと)気のない", "hito ki no nai"),
        ("今日(きょう)明日(あした)", "kyou ashita"),
        ("本気(マジ)で", "maji de"), ("二人運命(さだめ)", "futari sadame"), ("愛(あい)を", "ai o"), ("母(はは)の手", "haha no te"),
    ] {
        expectEqual(flat(reading(line)), flat(expected), "括号唱法: \(line)")
        expectEqual(Romanizer.romanize(line, japanese: true).map(flat), flat(expected), "括号唱法: 整行兜底同样 \(line)")
    }
    // 和声、感叹、补充的助词、译名、隔着空格的、括号里不全是假名的:照旧各读各的。
    for (line, kept) in [
        ("愛(ラララ)", "rarara"), ("君(ねえ)", "nee"), ("空(ああ)", "a"), ("君(だけ)を", "dake"), ("夢(なのに)", "nanoni"),
        ("君(だけを)", "dakeo"), ("運命 (さだめ)", "sadame"), ("運命(destiny)", "destiny"), ("さよなら(サヨナラ)", "sayonara"),
        ("運命(さだめ!)", "sadame"), ("君(ずっとまっていた)", "matte"), ("夢(ウォウウォウ)", "(u"), ("想う(君を)", "kimi"),
    ] {
        let read = flat(reading(line))
        let head = flat(reading(String(line.prefix { $0 != "(" && $0 != " " })))
        expectEqual(read.hasPrefix(head) && read.contains(kept), true, "括号唱法: 不当读音 \(line) → \(read)")
        expectEqual(read.contains("("), true, "括号唱法: 括号留着 \(line) → \(read)")
    }

    // 假名读音:括号里的已经标在汉字上,不再写一遍。
    let line = "運命(さだめ)に抗う"
    let segs = Romanizer.japaneseSegments(line)
    expectEqual(Romanizer.kanaReading(line, segments: segs), "さだめにあらがう", "括号唱法: 假名读音只写一次")
    expectEqual(segs.map { [$0.utf16Start, $0.utf16End] }.prefix(3).map { $0 }, [[0, 2], [2, 7], [7, 8]], "括号唱法: 片段位置是原文的")
    // 逐词:读音标在汉字那一组,括号下面空着。
    let words = ["運命", "(さだめ)", "に", "抗う"].enumerated().map { SyncedLyricWord(text: $1, startMs: $0 * 100, durationMs: 100) }
    let groups = LyricsSyncEngine.buildWordGroups(words: words, line: line, japanese: true) ?? []
    expectEqual(groups.map(\.romanization), ["sadame", nil, "ni", "aragau"], "括号唱法: 逐词读音")
    // 源标注让给括号,用户手改的不让。
    let marked = KanaAnnotation.Mark(utf16Start: 0, utf16Length: 2, reading: "うんめい")
    expectEqual(reading(line, marks: [marked]), "sadame ni aragau", "括号唱法: 比源标注优先")
    expectEqual(reading(line, marks: [marked.writtenByUser()]), "unmei ni aragau", "括号唱法: 用户手改的读音优先")
    let across = KanaAnnotation.Mark(utf16Start: 0, utf16Length: 8, reading: "うんめいのひと", fromUser: true)
    expectEqual(reading("運命(さだめ)人よ", marks: [across]), "unmeinohito yo", "括号唱法: 用户的标注盖过括号也算数")
    expectEqual(reading("運命(さだめ)人よ", marks: [KanaAnnotation.Mark(utf16Start: 0, utf16Length: 8, reading: "うんめいのひと")])
        .hasPrefix("sadame"), true, "括号唱法: 源标注盖过括号的不算")
    for (text, start, length, kana, expected) in [
        ("運命の人よ", 0, 4, "うんめいのひと", "unmeinohito yo"), ("千本桜が咲く", 0, 3, "せんぼんざくら", "senbonzakura ga saku"),
        ("大人気ない", 0, 2, "おとな", "otona ki nai"), ("1人で", 0, 2, "ひとり", "hitori de"),
    ] {
        let mark = KanaAnnotation.Mark(utf16Start: start, utf16Length: length, reading: kana)
        expectEqual(flat(reading(text, marks: [mark.writtenByUser()])), flat(expected), "手改振假名: 盖着几个词、或只标一个词的一部分也生效 \(text)")
        expectEqual(flat(UserReading.romaji(text, marks: [mark]) ?? ""), flat(expected), "手改振假名: 编辑时的预览一致 \(text)")
    }
    let pair = [KanaAnnotation.Mark(utf16Start: 0, utf16Length: 1, reading: "おと"), KanaAnnotation.Mark(utf16Start: 1, utf16Length: 1, reading: "な")]
    expectEqual(Romanizer.japaneseSegments("大人の", marks: pair.map { $0.writtenByUser() }).map(\.utf16Length),
                Romanizer.japaneseSegments("大人の", marks: pair).map(\.utf16Length), "手改振假名: 一个词逐字标齐的不拆开")
    expectEqual(UserReading.romaji(line, marks: [marked]), "unmei ni aragau", "括号唱法: 编辑时的预览跟播放一致")
    expectEqual(UserReading.effectiveMarks(line, annotation: nil).first,
                KanaAnnotation.Mark(utf16Start: 0, utf16Length: 2, reading: "さだめ"), "括号唱法: 编辑振假名的底稿")
    // 中文歌里夹的一句:有假名注音的汉字不换成拼音。
    expectEqual(reading("運命(さだめ)", japaneseSong: false), "sadame", "括号唱法: 中文歌里也按括号读")
}
