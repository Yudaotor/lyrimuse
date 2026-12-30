import Foundation
import LyrimuseCore

// 歌词罗马音预生成小助手。引擎(Go)算不了这一步 —— 日文**必须**走 CFStringTokenizer
// 形态分析(不能用 ICU 通用音译:汉字是中日共用的,Any-Latin 会一律按普通话读,
// 「火曜日の朝は」→"huǒ yào rìno cháoha"),中文走 ICU `.toLatin` 加系统中文分词器(`MandarinReading`),这两样是 Apple 的
// 系统能力,Go 里没有对应物;韩文按读音规则(`KoreanRomanization`),跟 App 现算共用同一份 Swift 实现,
// 也不在 Go 里另写一份。所以拆成一个独立的 Swift 可执行文件打包进
// Contents/Resources/,由引擎按相对路径调用 —— 跟 lyrics-translate / media-control
// 完全同一个形态。
//
// 对照:**粤拼**不走这里。它是纯查表(rime-cantonese 词典 go:embed 进二进制),引擎
// 自己就算得出来,见 jyutping.go。差异从来不是"要不要缓存",是"谁算得出来"。
//
// 为什么值得预生成(而不是继续只靠 App 播放时现算):
//  ① **能导出**。`lyrics_roma` 会被写成 `.roma.lrc` 文件,现算的不会 —— 用户把歌词文件夹
//     拷到别处、或用别的播放器读,罗马音就丢了。这是唯一真正值得为它动手的理由。
//  ② 省掉换歌那一下整首现算的主线程开销(20Hz 热路径本来就有按行记忆化,不是瓶颈)。
//
// 读音本体走 `LyricsRomanization.romanizeLRC` → `Romanizer.lineReading`,跟 App 播放时
// 的客户端兜底**是同一个函数**。预生成的产物必须跟现算逐字一致,否则同一首歌"装了缓存"和
// "现算"读音不一样 —— 那种不一致不报错,只表现成用户偶尔觉得"某句罗马音怎么变了"。
//
// 比 lyrics-translate 简单的地方:CFStringTokenizer / ICU 在任何 macOS 上都有,不像
// Translation.framework 要 macOS 26+,所以这里没有版本兜底、也没有网络退路这两套东西。
//
// 协议(stdin/stdout 各一行 JSON):
//   入:  {"lyrics":"[00:12.34]君の名は\n..."}
//        日文歌可以多带 "kana_donor"(引擎从别的源借来的假名标注 lyrics_kana),正文自己不带 [kana:] 时读音按它标。
//        启动迁移时多带 "stale_roma"(缓存里现有的罗马音):它不是我们早先预生成、按现在的算法已经过时的那份,就回
//        not-stale、不产出(见 LyricsRomanization.refreshedGeneratedRomanization);是就回现在该存的那份,另带
//        "stale_checked":true;现在整首不该有读音、存着的那份是早先给形近字母行生成的,回空读音并带 "stale_cleared":true。
//        或者多带 "legacy_korean_roma"(缓存里现有的罗马音):它不是旧版韩文读音给这份正文算出来的,
//        就回 not-legacy、不产出(见 LyricsRomanization.isLegacyKoreanRomanization);是旧版就照常产出,
//        另带 "legacy_checked":true。引擎只认带了这个标记的回包(不认这个入参的旧 helper 会照常回一份)。
//   出:  {"ok":true,"roma":"[00:12.34]kimi no na wa\n..."}
//        {"ok":true,"roma":"...","legacy_checked":true}
//        {"ok":false,"reason":"no-romanization"}
//        {"ok":false,"reason":"not-legacy"}
//        {"ok":true,"roma":"...","stale_checked":true}
//        {"ok":true,"stale_checked":true,"stale_cleared":true}
//        {"ok":false,"reason":"not-stale"}
//   存量重算(批量,全库几千首时省掉每首起一次进程):
//   入:  {"stale_items":[{"lyrics":…,"stale_roma":…,"kana_donor":…},…]}
//   出:  {"ok":true,"stale_results":[{"roma":"[00:12.34]…"},{"cleared":true},{},…]},跟入参逐条对应;三种依次是
//        换成这一份、清空、不是过时的预生成(不动),判法同上面单条的 "stale_roma"。
//        每个回包都多带 "world_readings":<版本>(这个 helper 会出读音的那套日 / 韩 / 中以外文字的版本)。
//   导出读音(批量,见 LyricsExportRomanization、10 章决策 66):
//   入:  {"export_items":[{"lyrics":…,"roma":…,"yrc":…,"bg":…,"kana_donor":…,"title":…,"artist":…,
//                          "aliases":[["歌名","歌手"],…],"cantonese":false,"hokkien":false},…]}
//        "export_items" 为空数组时只回版本号。
//   出:  {"ok":true,"export_results":[{"same":true},{"roma":"[00:12.34]…"},{"roma":""},…],"export_rules":<版本>}
//        跟入参逐条对应;"roma":"" = 整首屏上不显示读音。

struct Input: Decodable {
    let lyrics: String?
    let kanaDonor: String?
    let legacyKoreanRoma: String?
    let staleRoma: String?
    let exportItems: [ExportItem]?
    let staleItems: [StaleItem]?

    enum CodingKeys: String, CodingKey {
        case lyrics
        case staleItems = "stale_items"
        case kanaDonor = "kana_donor"
        case legacyKoreanRoma = "legacy_korean_roma"
        case staleRoma = "stale_roma"
        case exportItems = "export_items"
    }
}

struct ExportItem: Decodable {
    var lyrics: String = ""
    var roma: String = ""
    var yrc: String = ""
    var bg: String = ""
    var kanaDonor: String = ""
    var title: String = ""
    var artist: String = ""
    var aliases: [[String]] = []
    var cantonese = false
    var hokkien = false

    enum CodingKeys: String, CodingKey {
        case lyrics, roma, yrc, bg, title, artist, aliases, cantonese, hokkien
        case kanaDonor = "kana_donor"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lyrics = try c.decodeIfPresent(String.self, forKey: .lyrics) ?? ""
        roma = try c.decodeIfPresent(String.self, forKey: .roma) ?? ""
        yrc = try c.decodeIfPresent(String.self, forKey: .yrc) ?? ""
        bg = try c.decodeIfPresent(String.self, forKey: .bg) ?? ""
        kanaDonor = try c.decodeIfPresent(String.self, forKey: .kanaDonor) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        aliases = try c.decodeIfPresent([[String]].self, forKey: .aliases) ?? []
        cantonese = try c.decodeIfPresent(Bool.self, forKey: .cantonese) ?? false
        hokkien = try c.decodeIfPresent(Bool.self, forKey: .hokkien) ?? false
    }
}

struct StaleItem: Decodable {
    let lyrics: String
    let staleRoma: String
    let kanaDonor: String?

    enum CodingKeys: String, CodingKey {
        case lyrics
        case staleRoma = "stale_roma"
        case kanaDonor = "kana_donor"
    }
}

struct StaleResult: Encodable {
    var roma: String?
    var cleared: Bool?
}

struct StaleOutput: Encodable {
    var ok = true
    var staleResults: [StaleResult]

    enum CodingKeys: String, CodingKey {
        case ok
        case staleResults = "stale_results"
    }
}

struct ExportResult: Encodable {
    var same: Bool?
    var roma: String?
}

struct ExportOutput: Encodable {
    var ok = true
    var exportResults: [ExportResult]
    var exportRules = LyricsExportRomanization.rulesVersion

    enum CodingKeys: String, CodingKey {
        case ok
        case exportResults = "export_results"
        case exportRules = "export_rules"
    }
}

struct Output: Encodable {
    var ok: Bool
    var roma: String?
    var reason: String?
    var legacyChecked: Bool?
    var staleChecked: Bool?
    var staleCleared: Bool?
    /// 每个回包都带:这个 helper 会出读音的那套日 / 韩 / 中以外文字的版本,引擎补存量时靠它认出旧 helper。
    /// 加了文字就 +1,跟引擎的 migrationWorldRomaVersion 同一个数。
    var worldReadings: Int? = 2

    enum CodingKeys: String, CodingKey {
        case ok, roma, reason
        case legacyChecked = "legacy_checked"
        case staleChecked = "stale_checked"
        case staleCleared = "stale_cleared"
        case worldReadings = "world_readings"
    }
}

func emit(_ out: Output) -> Never {
    if let data = try? JSONEncoder().encode(out), let s = String(data: data, encoding: .utf8) {
        print(s)
    }
    // 退出码非 0 表示"没产出",但原因写在 stdout 的 JSON 里 —— 调用方先解析再判错,
    // 别把"这首歌本来就是拉丁字母、没什么可注音的"报成执行失败。同 lyrics-translate。
    exit(out.ok ? 0 : 1)
}

let data = PipeRead.toEnd(FileHandle.standardInput)
guard let input = try? JSONDecoder().decode(Input.self, from: data) else {
    emit(Output(ok: false, reason: "bad-input"))
}
if let items = input.exportItems {
    let results = items.map { item -> ExportResult in
        let aliases = item.aliases.compactMap { pair in
            pair.count == 2 ? LRCParser.HeaderIdentity(title: pair[0], artist: pair[1]) : nil
        }
        let result = LyricsExportRomanization.compute(.init(
            lyrics: item.lyrics, roma: item.roma, yrc: item.yrc, bg: item.bg, kanaDonor: item.kanaDonor,
            title: item.title, artist: item.artist, headerAliases: aliases,
            cantonese: item.cantonese, hokkien: item.hokkien))
        switch result {
        case .sameAsStored: return ExportResult(same: true)
        case let .final(roma): return ExportResult(roma: roma)
        }
    }
    if let data = try? JSONEncoder().encode(ExportOutput(exportResults: results)), let s = String(data: data, encoding: .utf8) {
        print(s)
    }
    exit(0)
}
if let items = input.staleItems {
    let results = items.map { item in
        autoreleasepool { () -> StaleResult in
            guard let roma = LyricsRomanization.refreshedGeneratedRomanization(
                item.staleRoma, lyrics: item.lyrics, kanaDonor: item.kanaDonor ?? "")
            else { return StaleResult() }
            return roma.isEmpty ? StaleResult(cleared: true) : StaleResult(roma: roma)
        }
    }
    if let data = try? JSONEncoder().encode(StaleOutput(staleResults: results)), let s = String(data: data, encoding: .utf8) {
        print(s)
    }
    exit(0)
}
guard let lyrics = input.lyrics, !lyrics.isEmpty else {
    emit(Output(ok: false, reason: "empty-input"))
}
if let stored = input.staleRoma {
    guard let roma = LyricsRomanization.refreshedGeneratedRomanization(
        stored, lyrics: lyrics, kanaDonor: input.kanaDonor ?? "")
    else {
        emit(Output(ok: false, reason: "not-stale"))
    }
    if roma.isEmpty {
        emit(Output(ok: true, staleChecked: true, staleCleared: true))
    }
    emit(Output(ok: true, roma: roma, staleChecked: true))
}
var legacyChecked: Bool?
if let stored = input.legacyKoreanRoma {
    guard LyricsRomanization.isLegacyKoreanRomanization(stored, lyrics: lyrics) else {
        emit(Output(ok: false, reason: "not-legacy"))
    }
    legacyChecked = true
}
guard let roma = LyricsRomanization.romanizeLRC(lyrics, kanaDonor: input.kanaDonor ?? "") else {
    emit(Output(ok: false, reason: "no-romanization"))
}
emit(Output(ok: true, roma: roma, legacyChecked: legacyChecked))
