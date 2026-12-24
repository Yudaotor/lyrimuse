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

    let adjacent = UserReading.parseFuriganaMarkup("今日《きょう》明日《あした》")
    expectEqual(adjacent?.text, "今日明日", "标注文本: 紧挨着的两处,正文")
    expectEqual(adjacent?.marks.map { [$0.utf16Start, $0.utf16End] }, [[0, 2], [2, 4]], "标注文本: 紧挨着的两处各标各的,不写｜也行")
    expectEqual(UserReading.parseFuriganaMarkup("明日《あ》《い》") == nil, true, "标注文本: 同一处标两遍算写法不对")
    expectEqual(UserReading.parseFuriganaMarkup("明日《》今日《きょう》")?.marks.map(\.utf16Start), [2], "标注文本: 前一处留空也隔得开")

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
    // 同一句唱两遍,一处改了标注、一处清空:后处理到的清空算数,读音那一列两行都退回原来的,不留刚改的那份。
    let twice = LyricsEditableLines(body: "[00:01.00]明日へ\n[00:03.00]明日へ")
    let twiceKana = LyricsEditableLines(body: "[00:01.00]明日《あす》へ\n[00:03.00]明日《あす》へ")
    let twiceRoma = "[00:01.00]asu e\n[00:03.00]asu e"
    if case .resolved(let user, let roma) = LyricsKanaEdit.resolve(
        kana: twiceKana.replacing(0, text: "明日《みょうにち》へ").replacing(1, text: ""), kanaBase: twiceKana, main: twice,
        storedUser: "[kana:2あす]\n[00:00.00]明日へ", roma: twiceRoma, romaBase: twiceRoma, lrc: "[kana:2あした]\n[00:01.00]明日へ") {
        expectEqual(user, "", "存盘: 同一句一处改一处清空,手改去掉")
        expectEqual(roma.map { LyricsEditableLines(body: $0).lines.map(\.text) }, ["ashita e", "ashita e"], "存盘: 同一句一处改一处清空,罗马音退回原来的读音")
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

    // 清空手改:照手改算出来的罗马音跟着退回,用户另写的不动。
    let storedKana = "[kana:2あした]\n[00:00.00]明日へ"
    let mineBase = kanaBase.replacing(0, text: "明日《あした》へ")
    func cleared(_ first: String, text: String = "", lrc: String = "", donor: String = "") -> String? {
        let body = "[00:01.00]\(first)\n[00:03.00]kimi to"
        guard case .resolved("", let roma) = LyricsKanaEdit.resolve(kana: mineBase.replacing(0, text: text), kanaBase: mineBase, main: main,
                                                                    storedUser: storedKana, roma: body, romaBase: body, lrc: lrc, donor: donor)
        else { return "没去掉手改" }
        return roma.map { LyricsEditableLines(body: $0).lines[0].text }
    }
    expectEqual([cleared("ashita e"), cleared("ashita e", text: "明日へ")], ["asu e", "asu e"], "存盘: 清空手改后罗马音退回分词器的读音")
    expectEqual(cleared("ashita e", donor: "[kana:2みょうにち]\n[00:00.00]明日へ"), "myounichi e", "存盘: 清空手改后退回借来的标注")
    expectEqual(cleared("ashi ta e"), nil, "存盘: 清空手改不动用户另写的罗马音")

    // 只跟着正文挪了时间戳的句子不算改过;正文同时改了字也不能报写法不对。
    let movedMain = main.replacing(0, stamps: "[00:01.50]")
    let movedKana = kanaBase.restamped(from: main, to: movedMain)
    for body in [movedMain, movedMain.replacing(0, text: "今日へ")] {
        expectEqual(LyricsKanaEdit.resolve(kana: movedKana, kanaBase: kanaBase, main: body, storedUser: "", roma: nil, romaBase: ""),
                    .resolved(user: "", romaBody: nil), "存盘: 只挪了时间戳不算改过振假名")
    }
    let spaced = LyricsEditableLines(body: "[00:01.00] 明日へ\n[00:03.00]君と")
    expectEqual(LyricsKanaEdit.resolve(kana: kanaBase.replacing(1, text: "|君《くん》と"), kanaBase: kanaBase, main: spaced,
                                       storedUser: "[kana:2あす]\n[00:00.00]明日へ", roma: nil, romaBase: ""),
                .resolved(user: "[kana:2あす1くん]\n[00:00.00]明日へ\n[00:00.00]君と", romaBody: nil),
                "存盘: 行首有空格的句子原来的手改照留,半角 | 也认")
    expectEqual(UserReading.furiganaDraft("少女《しょうじょ》へ", annotation: nil), "", "预填: 正文自己带《》的不给底稿")
    expectEqual(UserReading.furiganaDraft("新録|夢", annotation: nil).contains("|"), true, "预填: 正文里的半角 | 原样留着")

    // ---- 用户写的罗马音 ----
    expectEqual(UserReading.romaLineDigest("watashi "), "bc04493d", "用户读音指纹: 跟引擎 romaLineDigest 同一个值")
    let lyrics = "[00:01.00]明日が僕らを呼んだって\n[00:05.00]君が僕らを呼んだって\n[kana:2あした1ぼく1よ1きみ1ぼく1よ]"
    func timed(_ at: Int, _ head: String) -> String {
        "[\(at),3000](\(at),300,0)\(head)(\(at + 300),200,0)が(\(at + 500),300,0)僕(\(at + 800),200,0)ら(\(at + 1000),200,0)を"
            + "(\(at + 1200),300,0)呼ん(\(at + 1500),500,0)だって"
    }
    let yrc = timed(1000, "明日") + "\n" + timed(5000, "君")
    func loaded(_ first: String, digests: String) -> LyricsSyncEngine {
        let engine = LyricsSyncEngine()
        engine.load(lyrics: lyrics, lyricsTr: "", lyricsRoma: "[00:01.00]\(first)\n[00:05.00]kimiga bokurao yondatte", lyricsYRC: yrc,
                    romaUser: digests, romanizationScripts: [.japanese])
        return engine
    }
    func groups(_ engine: LyricsSyncEngine, _ ms: Int) -> [String]? {
        engine.activeLine(atMs: ms)?.wordGroups?.compactMap(\.romanization)
    }
    let auto = loaded("asuga bokurao yondatte", digests: "")
    expectEqual(groups(auto, 1500)?.first, "ashita", "用户读音: 不是用户写的照旧按标注标")
    let mine = loaded("asuga bokurao yondatte", digests: UserReading.romaLineDigest("asuga bokurao yondatte"))
    expectEqual(mine.activeLine(atMs: 1500)?.romanization, "asuga bokurao yondatte", "用户读音: 整行照原样")
    expectEqual(Array((groups(mine, 1500) ?? []).prefix(2)), ["asu", "ga"], "用户读音: 断词跟分词器不同也逐词标上")
    expectEqual(groups(mine, 5500), groups(auto, 5500), "用户读音: 没改的句子逐词读音不受影响")
    expectEqual(mine.activeLine(atMs: 5500)?.romanization, auto.activeLine(atMs: 5500)?.romanization, "用户读音: 没改的句子整行不受影响")
    let other = loaded("la la la la la la", digests: UserReading.romaLineDigest("la la la la la la"))
    expectEqual(groups(other, 1500), nil, "用户读音: 差得太多不分组")
    expectEqual(other.activeLine(atMs: 1500)?.romanization, "la la la la la la", "用户读音: 不分组时整行显示用户写的")
    let partial = LyricsSyncEngine()
    partial.load(lyrics: "[00:01.00]明日へ\n[00:03.00]君と\n[00:05.00]空へ\n[00:07.00]海へ\n[00:09.00]星へ",
                 lyricsTr: "", lyricsRoma: "[00:01.00]asu e", lyricsYRC: "", romaUser: UserReading.romaLineDigest("asu e"),
                 romanizationScripts: [.japanese])
    expectEqual(partial.activeLine(atMs: 1500)?.romanization, "asu e", "用户读音: 整份覆盖不够弃用时手改的那句留着")
    expectEqual(partial.activeLine(atMs: 3500)?.romanization?.isEmpty, false, "用户读音: 别的句子照常现算")
    let segs: [Romanizer.JapaneseSegment] = [.init(utf16Start: 0, utf16Length: 1, latin: "to~tsu"),
                                             .init(utf16Start: 1, utf16Length: 1, latin: "ta"),
                                             .init(utf16Start: 2, utf16Length: 1, latin: ","),
                                             .init(utf16Start: 3, utf16Length: 1, latin: "wo")]
    let cut = UserReading.segments(segs, adoptingReading: "totta, o")
    expectEqual(cut?.map(\.utf16Start), [0, 1, 2, 3], "用户读音: 标点片段照旧")
    expectEqual(cut?.last?.latin, "o", "用户读音: wo 写成 o 也对得上")
    expectEqual(UserReading.segments(segs, adoptingReading: "a"), nil, "用户读音: 字母不够分时不分")
}
