import Foundation
import LyrimuseCore

// 用户手改的读音:振假名标注文本、用户标注逐行优先、用户写的罗马音照原样显示并逐词对回、歌词管理存盘时的处理
// (10 章决策 119)。由 runRomanizationTests 开头调。
private typealias Mark = KanaAnnotation.Mark

func checkUserReading() {
    // ---- 标注文本 ↔ 读音 ----
    let ashita = [Mark(utf16Start: 0, utf16Length: 2, reading: "あした")]
    expectEqual(UserReading.furiganaMarkup("明日へ", marks: ashita), "明日《あした》へ", "振假名: 整段汉字直接写《》")
    let toriatsu = [Mark(utf16Start: 0, utf16Length: 3, reading: "とりあつか")]
    expectEqual(UserReading.furiganaMarkup("取り扱い", marks: toriatsu), "｜取り扱《とりあつか》い", "振假名: 标注里夹假名时起点补｜")
    let tokyo = [Mark(utf16Start: 0, utf16Length: 2, reading: "とうきょう"), Mark(utf16Start: 2, utf16Length: 1, reading: "と")]
    expectEqual(UserReading.furiganaMarkup("東京都", marks: tokyo), "東京《とうきょう》｜都《と》", "振假名: 紧挨着前一段汉字时补｜")
    for (markup, text, marks) in [("明日《あした》へ", "明日へ", ashita), ("｜取り扱《とりあつか》い", "取り扱い", toriatsu),
                                  ("東京《とうきょう》｜都《と》", "東京都", tokyo)] {
        let parsed = UserReading.parseFuriganaMarkup(markup)
        expectEqual(parsed?.text, text, "振假名: 解析回正文 \(markup)")
        expectEqual(parsed?.marks, marks, "振假名: 解析回读音 \(markup)")
    }
    expectEqual(UserReading.parseFuriganaMarkup("明日《アシタ》へ")?.marks.first?.reading, "アシタ", "振假名: 片假名读音也收")
    expectEqual(UserReading.parseFuriganaMarkup("明日《》へ")?.marks, [], "振假名: 读音留空 = 交给分词器")
    for bad in ["明日《ashita》へ", "明日《あした", "明日》へ", "あ《あ》", "｜あ明日《あした》", "明日へ｜", "一二三四五六七八九十《いち》"] {
        expectEqual(UserReading.parseFuriganaMarkup(bad) == nil, true, "振假名: 写法不对 \(bad)")
    }

    // ---- 用户标注存成 lyrics_kana_user,逐行盖在别的标注上 ----
    let sora = [Mark(utf16Start: 0, utf16Length: 2, reading: "とうきょう"), Mark(utf16Start: 4, utf16Length: 1, reading: "そら")]
    let lrc = UserReading.userKanaLRC([("明日へ", ashita), ("東京都の空", sora), ("ない", [])])
    expectEqual(lrc, "[kana:2あした2とうきょう11そら]\n[00:00.00]明日へ\n[00:00.00]東京都の空", "用户标注: 没标的单元写空读音,没标注的行不写")
    let parsedUser = KanaAnnotation.parse(lrc: lrc)
    expectEqual(parsedUser?.marks(forLine: "東京都の空"), sora, "用户标注: 存下的那份按行解析回来")
    let overlaid = KanaAnnotation.parse(lrc: "[00:01.00]明日へ\n[00:03.00]明日の\n[kana:2あす2あす]", donor: "",
                                        user: "[kana:2あした]\n[00:00.00]明日へ")
    expectEqual(overlaid?.marks(forLine: "明日へ").first?.reading, "あした", "用户标注: 盖过正文自带的")
    expectEqual(overlaid?.marks(forLine: "明日の").first?.reading, "あす", "用户标注: 没改的行照旧")
    let effective = UserReading.effectiveMarks(
        "明日が僕らを呼んだって", annotation: KanaAnnotation.parse(lrc: "[00:01.00]明日が僕らを呼んだって\n[kana:2あした1ぼく1よ]"))
    expectEqual(effective.map(\.reading), ["あした", "ぼく", "よ"], "预填: 标注的读音,送假名剥掉")
    expectEqual(UserReading.furiganaMarkup("明日が僕らを呼んだって", marks: effective), "明日《あした》が僕《ぼく》らを呼《よ》んだって",
                "预填: 标注文本")

    // ---- 歌词管理存盘 ----
    let main = LyricsEditableLines(body: "[00:01.00]明日へ\n[00:03.00]君と")
    let kanaBase = LyricsEditableLines(body: "[00:01.00]明日《あした》へ\n[00:03.00]君《きみ》と")
    let romaBody = "[00:01.00]ashita e\n[00:03.00]kimi to"
    let edited = kanaBase.replacing(0, text: "明日《あす》へ")
    switch LyricsKanaEdit.resolve(kana: edited, kanaBase: kanaBase, main: main, storedUser: "", roma: romaBody, romaBase: romaBody) {
    case .resolved(let user, let roma):
        expectEqual(user, "[kana:2あす]\n[00:00.00]明日へ", "存盘: 只交改过的句子")
        expectEqual(roma.map { LyricsEditableLines(body: $0).lines[0].text }, "asu e", "存盘: 改过振假名的句子重算罗马音")
        expectEqual(roma.map { LyricsEditableLines(body: $0).lines[1].text }, "kimi to", "存盘: 别的句子罗马音不动")
    case .invalid(let line):
        expectEqual(line, -1, "存盘: 写法对的不该报错")
    }
    let handRoma = "[00:01.00]ASHITA e\n[00:03.00]kimi to"
    if case .resolved(_, let roma) = LyricsKanaEdit.resolve(kana: edited, kanaBase: kanaBase, main: main, storedUser: "",
                                                          roma: handRoma, romaBase: romaBody) {
        expectEqual(roma, nil, "存盘: 罗马音那一句这次手改过就不重算")
    }
    expectEqual(LyricsKanaEdit.resolve(kana: kanaBase.replacing(1, text: "君《kimi》と"), kanaBase: kanaBase, main: main,
                                       storedUser: "", roma: nil, romaBase: ""), .invalid(line: 2), "存盘: 读音不是假名报第几句")
    expectEqual(LyricsKanaEdit.resolve(kana: kanaBase.replacing(0, text: "今日《きょう》へ"), kanaBase: kanaBase, main: main,
                                       storedUser: "", roma: nil, romaBase: ""), .invalid(line: 1), "存盘: 改了《》外的文字不存")
    expectEqual(LyricsKanaEdit.resolve(kana: kanaBase.replacing(0, text: ""), kanaBase: kanaBase, main: main,
                                       storedUser: "[kana:2あす]\n[00:00.00]明日へ", roma: nil, romaBase: ""),
                .resolved(user: "", romaBody: nil), "存盘: 清空这一句 = 去掉手改")
    expectEqual(LyricsKanaEdit.resolve(kana: kanaBase.replacing(1, text: "君《くん》と"), kanaBase: kanaBase, main: main,
                                       storedUser: "[kana:2あす1き1ぎょう]\n[00:00.00]明日へ\n[00:00.00]消えた行", roma: nil, romaBase: ""),
                .resolved(user: "[kana:2あす1くん]\n[00:00.00]明日へ\n[00:00.00]君と", romaBody: nil),
                "存盘: 原来改过的句子照留,正文里没有了的去掉")

    // ---- 用户写的罗马音 ----
    expectEqual(EnrichCacheReader.romaUserDigest("[00:01.00]watashi"), "ae60948a7111b8dc",
                "用户读音指纹: 跟引擎 romaUserDigest 同一个值")
    let lyrics = "[00:01.00]明日が僕らを呼んだって\n[kana:2あした1ぼく1よ]"
    let yrc = "[1000,3000](1000,300,0)明日(1300,200,0)が(1500,300,0)僕(1800,200,0)ら(2000,200,0)を(2200,300,0)呼ん(2500,500,0)だって"
    let auto = LyricsSyncEngine()
    auto.load(lyrics: lyrics, lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc, romanizationScripts: [.japanese])
    let computed = auto.activeLine(atMs: 1500)?.romanization ?? ""
    expectEqual(computed.hasPrefix("ashita ga "), true, "用户读音: 现算的那份以 ashita 开头 \(computed)")
    let written = computed.replacingOccurrences(of: "ashita", with: "asu")
    let user = LyricsSyncEngine()
    user.load(lyrics: lyrics, lyricsTr: "", lyricsRoma: "[00:01.00]" + written, lyricsYRC: yrc, romaUserWritten: true,
              romanizationScripts: [.japanese])
    let userLine = user.activeLine(atMs: 1500)
    expectEqual(userLine?.romanization, written, "用户读音: 整行照原样")
    expectEqual(userLine?.wordGroups?.first?.romanization, "asu", "用户读音: 逐词按用户写的标")
    let notUser = LyricsSyncEngine()
    notUser.load(lyrics: lyrics, lyricsTr: "", lyricsRoma: "[00:01.00]" + written, lyricsYRC: yrc,
                 romanizationScripts: [.japanese])
    expectEqual(notUser.activeLine(atMs: 1500)?.wordGroups?.first?.romanization, "ashita", "用户读音: 不是用户写的照旧按分词器标")
    let merged = LyricsSyncEngine()
    merged.load(lyrics: lyrics, lyricsTr: "", lyricsRoma: "[00:01.00]asugabokura wo yon datte", lyricsYRC: yrc,
                romaUserWritten: true, romanizationScripts: [.japanese])
    let mergedLine = merged.activeLine(atMs: 1500)
    expectEqual(mergedLine?.wordGroups, nil, "用户读音: 词数对不上不分组")
    expectEqual(mergedLine?.romanization, "asugabokura wo yon datte", "用户读音: 不分组时整行显示用户写的")
    let partial = LyricsSyncEngine()
    partial.load(lyrics: "[00:01.00]明日へ\n[00:03.00]君と\n[00:05.00]空へ\n[00:07.00]海へ\n[00:09.00]星へ",
                 lyricsTr: "", lyricsRoma: "[00:01.00]asu e", lyricsYRC: "", romaUserWritten: true, romanizationScripts: [.japanese])
    expectEqual(partial.activeLine(atMs: 1500)?.romanization, "asu e", "用户读音: 覆盖不到八成也不整份弃用")
    expectEqual(partial.activeLine(atMs: 3500)?.romanization?.isEmpty, false, "用户读音: 没写到的行照常现算")
    let segs: [Romanizer.JapaneseSegment] = [.init(utf16Start: 0, utf16Length: 1, latin: "to~tsu"),
                                             .init(utf16Start: 1, utf16Length: 1, latin: "ta")]
    expectEqual(UserReading.segments(segs, adoptingReading: "totta", line: "取った").map { $0.map(\.latin) }, ["to~tsu", "ta"],
                "用户读音: 跟拼出来的一样原样返回")
    expectEqual(UserReading.segments(segs, adoptingReading: "tokka", line: "取った"), nil,
                "用户读音: 改了的词横跨两个片段时不分")
}
