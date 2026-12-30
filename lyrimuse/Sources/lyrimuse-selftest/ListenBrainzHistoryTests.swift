import Compression
import Foundation
import LyrimuseCore

// ListenBrainz 收听统计的喜欢与收听历史:喜欢打在哪个录音上(回执 MBID → 回执 msid → 自己发 playing_now 拿 msid)、两边都连着时打哪边、
// 喜欢的请求与回包、引擎回执文件、导出包解析、导出失败后往回翻页与断点续扫、尾段定账、写法族汇总(跟 Last.fm 同一把尺子)、
// 「第 N 次」、热力图排格子、里程碑累计数按服务分开记,以及展示面只经数据源 / 喜欢协调器的接线契约。见 12 章决策 127。

private typealias FB = ListenBrainzFeedback
private typealias H = ListenBrainzHistory
private typealias W = ListenBrainzHistory.RebuildWatch
private typealias Listen = ListenBrainzReadAPI.Listen
private typealias R = ListeningLoveRouting
private typealias L = ListenBrainzHistoryEventLog

/// listenbrainz-server 的导出包形状(Python zipfile、ZIP_DEFLATED 写):user.json、listens/2025/12.jsonl、listens/2026/1.jsonl、
/// feedback.jsonl。listened_at 有带小数的、有整数的;含一条完全重复的、一条没歌手的、一行坏 JSON、一条在截止时刻之后的。
private let exportFixtureBase64 = "UEsDBBQAAAAIAHx0iF1umMGnKAAAACwAAAAJAAAAdXNlci5qc29uq1YqLU4tis9MUbJSMNRRAPPyEnNTgVylnMqizFyggG5aYnaqUi0XAFBLAwQUAAAACAB8dIhdLAJZv0IBAADIBAAAFQAAAGxpc3RlbnMvMjAyNS8xMi5qc29ubO1TPUvEQBDt/RVhayOXy32Av8FKhCtElrnsqIvZzZHdFBJSCgeCVhaCYKG2FoJg5685vfsXzianRrwcCmrl6/LezGTe292cSW0wtSg4WLbuBf1ep9vpt1vhqsdiaSzqT1JrrUViilGSCqn3uDJSkM5UwIi3KUQHXKEFARaIzxmkliZxDQpd3ex8PLk5mz4evZe/Sk/3t5PrB1aOjxEMvimbjgQhpJWJhphLvZuUw002VNIYYnkUS9RuVbZxmEqVGWQFdamhFFzBaETLkqizOC6KlXyB814Y9hqcl1Kj8/bXnD+fHE9P7xbYvhjPri69rX30BohuT2+QKNC/G0RedzKsnARz+G2CHxL8DsHv1sA+ZPAdD/O/uBNwJqpwHGmI3d4hLgLg9Rr3vay7aiz+z3P5xXavtiGIUmqIIfyJGP7E9AtQSwMEFAAAAAgAfHSIXSS4+IIAAQAAcgIAABQAAABsaXN0ZW5zLzIwMjYvMS5qc29ubL2QPU7EQAyFe04RTY1QWNiNoItoEQUXGDk7DjLMz2rGKVCUEnECCg5AQ0GDqDkNaLkFTgSsRIK0FVO+z2O/91pFPmFkNBpYHWf7xaKYzeaL/GA3U5YSox+hfC8XGHEZoiF/oV0iI1y5QyU6R1heaYcMBhhEbxVElk3ag8N+7uP++e3hbv16sxn/Ru8vT+vHWzWstwgJf8h5L4IxxBQ8WE2+DsPy1FSOUhJVLy2h762q0+tIrkmoOvnlKjLawWolZgX6xtqu22mn4xX5dLgKzHbpxqHOQlYOM0rO+sDZZQpe7v9u/igf3lTzX+jP5ufbeSvH5sqaMWYnDYe6/pfePwFQSwMEFAAAAAgAfHSIXUB+UR0kAAAAJQAAAA4AAABmZWVkYmFjay5qc29ubKtWKkpNzi9KycxLj88tzkxRslJQyjVU0lFQKgYKpwK5hrVcAFBLAQIUAxQAAAAIAHx0iF1umMGnKAAAACwAAAAJAAAAAAAAAAAAAACAAQAAAAB1c2VyLmpzb25QSwECFAMUAAAACAB8dIhdLAJZv0IBAADIBAAAFQAAAAAAAAAAAAAAgAFPAAAAbGlzdGVucy8yMDI1LzEyLmpzb25sUEsBAhQDFAAAAAgAfHSIXSS4+IIAAQAAcgIAABQAAAAAAAAAAAAAAIABxAEAAGxpc3RlbnMvMjAyNi8xLmpzb25sUEsBAhQDFAAAAAgAfHSIXUB+UR0kAAAAJQAAAA4AAAAAAAAAAAAAAIAB9gIAAGZlZWRiYWNrLmpzb25sUEsFBgAAAAAEAAQA+AAAAEYDAAAAAA=="

private func shanghai() -> Calendar {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return cal
}

private func listen(_ ts: Int64, _ artist: String, _ title: String, msid: String? = nil) -> Listen {
    Listen(listenedAt: ts, title: title, artist: artist, recordingMSID: msid)
}

/// 只用存储方法(0)拼一个 ZIP,测解包的存储分支和坏包。
private func storedZip(_ files: [(String, Data)]) -> Data {
    var out = Data()
    var central = Data()
    func put16(_ d: inout Data, _ v: Int) { d.append(contentsOf: [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)]) }
    func put32(_ d: inout Data, _ v: Int) {
        d.append(contentsOf: [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)])
    }
    for (name, body) in files {
        let offset = out.count
        let n = Data(name.utf8)
        put32(&out, 0x0403_4b50)
        for v in [20, 0, 0, 0, 0] { put16(&out, v) }
        put32(&out, 0)
        put32(&out, body.count)
        put32(&out, body.count)
        put16(&out, n.count)
        put16(&out, 0)
        out.append(n)
        out.append(body)
        put32(&central, 0x0201_4b50)
        for v in [20, 20, 0, 0, 0, 0] { put16(&central, v) }
        put32(&central, 0)
        put32(&central, body.count)
        put32(&central, body.count)
        for v in [n.count, 0, 0, 0, 0] { put16(&central, v) }
        put32(&central, 0)
        put32(&central, offset)
        central.append(n)
    }
    let cdOffset = out.count
    out.append(central)
    put32(&out, 0x0605_4b50)
    for v in [0, 0, files.count, files.count] { put16(&out, v) }
    put32(&out, central.count)
    put32(&out, cdOffset)
    put16(&out, 0)
    return out
}

@MainActor
func runListenBrainzHistoryTests() {
    print("\n== ListenBrainz 喜欢与收听历史 ==")

    // ---- 喜欢:打在哪个录音上(降级链)----
    do {
        let receipt = ListenBrainzReceipts.NowPlaying(artist: "王菲", title: "红豆", recordingMSID: "msid-1", recordingMBID: "mbid-1", at: 1)
        expectEqual(FB.resolveCurrent(receipt: receipt, artist: "王菲", title: "红豆"), .ref(.mbid("mbid-1"), .receiptMBID),
                    "喜欢降级链: 回执里有窄路径的 MBID 先用它")
        var msidOnly = receipt
        msidOnly.recordingMBID = nil
        expectEqual(FB.resolveCurrent(receipt: msidOnly, artist: "王菲", title: "红豆"), .ref(.msid("msid-1"), .receiptMSID),
                    "喜欢降级链: 没有 MBID 用回执里的 msid")
        var empty = receipt
        empty.recordingMBID = " "
        empty.recordingMSID = ""
        expectEqual(FB.resolveCurrent(receipt: empty, artist: "王菲", title: "红豆"), .needsPlayingNow,
                    "喜欢降级链: 回执里两个号都空,点的时候发 playing_now 拿 msid")
        expectEqual(FB.resolveCurrent(receipt: receipt, artist: "王菲", title: "流年"), .needsPlayingNow,
                    "喜欢降级链: 回执说的是别的歌,不拿它的号")
        expectEqual(FB.resolveCurrent(receipt: nil, artist: "王菲", title: "红豆"), .needsPlayingNow, "喜欢降级链: 没有回执")
        expectEqual(FB.resolveCurrent(receipt: receipt, artist: " 王菲 ", title: "红豆 "), .ref(.mbid("mbid-1"), .receiptMBID),
                    "喜欢降级链: 歌手、歌名忽略首尾空白对回执")
        let latin = ListenBrainzReceipts.NowPlaying(artist: "Röyksopp", title: "Tell Him", recordingMSID: "m", recordingMBID: nil, at: 1)
        expectEqual(FB.receiptMatches(latin, artist: "röyksopp", title: "TELL HIM"), true, "喜欢降级链: 忽略大小写对回执")
        expectEqual(FB.resolveCurrent(receipt: receipt, artist: "", title: "红豆") == nil
                    && FB.resolveCurrent(receipt: receipt, artist: "王菲", title: " ") == nil, true,
                    "喜欢降级链: 歌名或歌手空着不给喜欢")
        expectEqual([FB.rowRef(mbid: "b", msid: "s"), FB.rowRef(mbid: nil, msid: "s"), FB.rowRef(mbid: " ", msid: nil)],
                    [.mbid("b"), .msid("s"), nil], "喜欢: 最近记录的行服务端映射的 MBID 优先,没有用 msid,都没有不给点")
    }

    // ---- 喜欢:请求与回包 ----
    do {
        func json(_ d: Data) -> [String: AnyHashable] {
            ((try? JSONSerialization.jsonObject(with: d)) as? [String: AnyHashable]) ?? [:]
        }
        expectEqual(json(FB.submitBody(.mbid("b"), loved: true)), ["recording_mbid": "b", "score": 1], "喜欢写: 按 MBID 打 score 1")
        expectEqual(json(FB.submitBody(.msid("s"), loved: false)), ["recording_msid": "s", "score": 0], "喜欢写: 撤销是 score 0,只带一个号")
        expectEqual(FB.submitURL(root: "http://127.0.0.1:8765/")?.absoluteString, "http://127.0.0.1:8765/1/feedback/recording-feedback",
                    "喜欢写: 地址走配置的根地址")
        let url = FB.readURL(root: "", user: "a b", refs: [.msid("s1"), .mbid("b1"), .msid("s1")])
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        expectEqual(url.map { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath }, "/1/feedback/user/a%20b/get-feedback-for-recordings",
                    "喜欢读: 用户名转义进路径")
        expectEqual(Set(items.map { "\($0.name)=\($0.value ?? "")" }), ["recording_msids=s1", "recording_mbids=b1"], "喜欢读: msid、MBID 分开传、去重")
        let many = (0..<100).map { FB.RecordingRef.msid("s\($0)") }
        let capped = FB.readURL(root: "", user: "u", refs: many).flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        expectEqual(capped?.first?.value?.split(separator: ",").count, FB.maxBatch, "喜欢读: 一次最多问 75 个号")
        expectEqual(FB.readURL(root: "", user: "u", refs: []) == nil && FB.readURL(root: "", user: " ", refs: [.msid("s")]) == nil, true,
                    "喜欢读: 没有号、没有用户名不发")
        let body = #"{"feedback":[{"recording_mbid":null,"recording_msid":"s1","score":1},{"recording_mbid":"b1","recording_msid":null,"score":0},{"recording_mbid":"b2","recording_msid":null,"score":-1}]}"#
        let scores = FB.parseScores(Data(body.utf8))
        expectEqual(scores, [.msid("s1"): 1, .mbid("b1"): 0, .mbid("b2"): -1], "喜欢读: 按号解出分数,null 的号不算")
        expectEqual(FB.lovedRefs(scores ?? [:], among: [.msid("s1"), .mbid("b1")]), [.msid("s1")], "喜欢读: 任一个号是 1 就算喜欢")
        expectEqual(FB.lovedRefs(scores ?? [:], among: [.mbid("b2")]).isEmpty, true, "喜欢读: 讨厌(-1)不算喜欢")
        expectEqual(FB.parseScores(Data("{}".utf8)) == nil, true, "喜欢读: 不是这个形状时 nil")
        let t0 = Date(timeIntervalSince1970: 1_796_000_000)
        expectEqual(FB.rowsToRead([.msid("a"), .msid("b"), .msid("a"), .msid("c")],
                                  readAt: [.msid("a"): t0.addingTimeInterval(-FB.rowTTL + 1), .msid("b"): t0.addingTimeInterval(-FB.rowTTL)], now: t0),
                    [.msid("b"), .msid("c")], "行喜欢: 没读过的、读过超过 600 秒的重读,没过期的不读,去重")
        expectEqual(FB.rowsToRead(many, readAt: [:], now: t0).count, FB.maxBatch, "行喜欢: 一次最多问 75 个号")
        expectEqual(FB.rowStates(asked: [.msid("s1"), .mbid("b1"), .msid("x")], scores: scores ?? [:],
                                 touchedAt: [.msid("x"): t0.addingTimeInterval(-FB.rowOverrideWindow + 1), .mbid("b1"): t0.addingTimeInterval(-FB.rowOverrideWindow)], now: t0),
                    [.msid("s1"): true, .mbid("b1"): false], "行喜欢: 读回来按分数 1 算喜欢;本机 600 秒内点过的不盖,过了窗口以服务端为准")
        expectEqual(FB.unloveRefs(write: .mbid("b"), lovedRefs: []), [.mbid("b")], "撤销: 不知道当初打在哪时打在这次的号上")
        expectEqual(FB.unloveRefs(write: .mbid("b"), lovedRefs: [.msid("s"), .mbid("b")]), [.mbid("b"), .msid("s")],
                    "撤销: 按 msid 和按 MBID 喜欢过的各撤一条")
        expectEqual(FB.playingNowURL(root: "")?.absoluteString, "https://api.listenbrainz.org/1/submit-listens?return_msid=true",
                    "拿 msid: playing_now 带 return_msid=true")
        let pn = (try? JSONSerialization.jsonObject(with: FB.playingNowBody(artist: "A", title: "T", album: ""))) as? [String: Any]
        let meta = ((pn?["payload"] as? [[String: Any]])?.first?["track_metadata"]) as? [String: String]
        expectEqual(pn?["listen_type"] as? String, "playing_now", "拿 msid: 发的是 playing_now")
        expectEqual(meta, ["artist_name": "A", "track_name": "T"], "拿 msid: 只带歌手、歌名(空专辑不带)")
        expectEqual([FB.parseSubmitReceipt(Data(#"{"status":"ok","recording_msid":"m"}"#.utf8)),
                     FB.parseSubmitReceipt(Data(#"{"status":"ok"}"#.utf8))], ["m", nil], "拿 msid: 读回执里的 recording_msid")
    }

    // ---- 两边都连着时喜欢打哪边:只打统计来源那边 ----
    do {
        expectEqual(R.service(statsSource: .listenBrainz, lastfmCanWrite: true, listenBrainzCanWrite: true), .listenBrainz,
                    "D5: 统计来源是 ListenBrainz 就打 ListenBrainz,不两边一起打")
        expectEqual(R.service(statsSource: .lastfm, lastfmCanWrite: true, listenBrainzCanWrite: true), .lastfm, "D5: 统计来源是 Last.fm 打 Last.fm")
        expectEqual(R.service(statsSource: .lastfm, lastfmCanWrite: false, listenBrainzCanWrite: true), nil,
                    "D5: 统计来源那边写不了时不给喜欢,不改打另一边")
        expectEqual(R.service(statsSource: .listenBrainz, lastfmCanWrite: true, listenBrainzCanWrite: false), nil, "D5: ListenBrainz 没令牌不给喜欢")
        expectEqual(R.service(statsSource: nil, lastfmCanWrite: true, listenBrainzCanWrite: true), nil, "D5: 两边都没连")
        // 自动档:Last.fm 只读请求被拒(要 Pro)时统计落到 ListenBrainz,喜欢跟着打 ListenBrainz。
        let auto = ListeningStatsSourcePreference.auto.resolve(lastfmConnected: true, lastfmReadable: false, listenBrainzConnected: true)
        expectEqual(R.service(statsSource: auto, lastfmCanWrite: true, listenBrainzCanWrite: true), .listenBrainz,
                    "D5: 自动档落到哪边就打哪边")
        let autoOK = ListeningStatsSourcePreference.auto.resolve(lastfmConnected: true, lastfmReadable: true, listenBrainzConnected: true)
        expectEqual(R.service(statsSource: autoOK, lastfmCanWrite: true, listenBrainzCanWrite: true), .lastfm, "D5: 自动档 Last.fm 能读时打 Last.fm")
    }

    // ---- 引擎回执文件 ----
    do {
        let raw = #"{"schema":1,"now_playing":{"artist":"A","title":"T","album":"R","recording_msid":"m","recording_mbid":"b","at":5},"last_listen":{"artist":"A","title":"T","listened_at":3,"submitted_at":4}}"#
        let file = ListenBrainzReceipts.parse(Data(raw.utf8))
        expectEqual(file?.nowPlaying, ListenBrainzReceipts.NowPlaying(artist: "A", title: "T", album: "R", recordingMSID: "m", recordingMBID: "b", at: 5),
                    "回执: 按引擎的字段名解正在播放")
        expectEqual(file?.lastListen, ListenBrainzReceipts.LastListen(artist: "A", title: "T", listenedAt: 3, submittedAt: 4), "回执: 最近交上的收听")
        expectEqual(ListenBrainzReceipts.parse(Data(#"{"schema":2}"#.utf8)) == nil && ListenBrainzReceipts.parse(Data("x".utf8)) == nil, true,
                    "回执: 版本不对、读不出当没有")
        expectEqual(ListenBrainzReceipts.parse(Data(#"{"schema":1}"#.utf8))?.nowPlaying == nil, true, "回执: 两段都可缺")
    }

    // ---- 导出包 ----
    do {
        let zip = Data(base64Encoded: exportFixtureBase64) ?? Data()
        let reader = try? ZipArchiveReader(data: zip)
        expectEqual(reader?.entries.map(\.name), ["user.json", "listens/2025/12.jsonl", "listens/2026/1.jsonl", "feedback.jsonl"],
                    "导出包: Python zipfile 写的中央目录读得出")
        expectEqual(reader?.entries.filter { H.isListenFile($0.name) }.count, 2, "导出包: 只认 listens/<年>/<月>.jsonl")
        let cutoff: Int64 = 1_780_000_000
        let result = try? H.aggregateExport(zip, cutoff: cutoff, calendar: shanghai())
        expectEqual(result?.settled.count, 4, "导出包: 完全重复的一条只算一次,没歌手、坏行、截止时刻之后的不算")
        expectEqual(result?.files, 2, "导出包: 读了两个收听文件")
        expectEqual(result?.newest, 1_790_000_000, "导出包: 包里最新一条的时刻(含截止之后的)")
        expectEqual(result?.settled.days["2025-12-01"], 1, "导出包: 按本地时区分天(UTC 零点是上海早八点)")
        expectEqual(result?.settled.hours["2025-12-01"]?[8], 1, "导出包: 按本地钟点计数")
        let fams = H.familyIndex(result?.settled ?? .init())
        expectEqual(fams[PlayCountFold.familyKey(artist: "陈奕迅", title: "浮夸")]?.count, 2, "导出包: 繁简两种写法并成一族")
        expectEqual(fams[PlayCountFold.familyKey(artist: "王菲", title: "月食")]?.count, 2, "导出包: 「中文名 + 英文名」和中文名并成一族")
        expectEqual(H.parseExportLine(Data(#"{"listened_at":1700000000.9,"track_metadata":{"artist_name":"A","track_name":"T"}}"#.utf8))?.listenedAt,
                    1_700_000_000, "导出行: 带小数的时刻向下取整")
        expectEqual(H.parseExportLine(Data(#"{"listened_at":"1700000000","track_metadata":{"artist_name":"A","track_name":"T"}}"#.utf8))?.listenedAt,
                    1_700_000_000, "导出行: 字符串时刻也认")
        expectEqual(["1e300", "\"1e300\"", "\"nan\""].map { H.parseExportLine(Data("{\"listened_at\":\($0),\"track_metadata\":{\"artist_name\":\"A\",\"track_name\":\"T\"}}".utf8)) == nil },
                    [true, true, true], "导出行: 时刻大到装不下、不是数的不要,不崩")
        var threw = false
        do { _ = try H.aggregateExport(Data("not a zip".utf8), cutoff: cutoff, calendar: shanghai()) } catch { threw = true }
        expectEqual(threw, true, "导出包: 不是 ZIP 抛错(调用方改逐页读取)")
        let stored = storedZip([("listens/2026/2.jsonl", Data(#"{"listened_at":1770000000,"recording_msid":"z","track_metadata":{"artist_name":"A","track_name":"T"}}"#.utf8))])
        expectEqual((try? H.aggregateExport(stored, cutoff: cutoff, calendar: shanghai()))?.settled.count, 1, "导出包: 存储方法的条目也解得出")
        var empty = false
        do { _ = try H.aggregateExport(storedZip([("readme.txt", Data("x".utf8))]), cutoff: cutoff, calendar: shanghai()) } catch { empty = true }
        expectEqual(empty, true, "导出包: 包里既没有 user.json 也没有收听文件,当读不了")
        var zip64 = storedZip([("a", Data("x".utf8))])
        zip64.replaceSubrange((zip64.count - 6)..<(zip64.count - 2), with: Data([0xff, 0xff, 0xff, 0xff]))
        var unsupported = false
        do { _ = try ZipArchiveReader(data: zip64) } catch ZipArchiveReader.ZipError.unsupported { unsupported = true } catch {}
        expectEqual(unsupported, true, "导出包: ZIP64 不认,抛 unsupported")
        let task = H.parseExportTask(Data(#"{"export_id":7,"status":"in_progress","progress":"Exporting user listens"}"#.utf8))
        expectEqual(task, H.ExportTask(id: 7, status: .inProgress, progress: "Exporting user listens"), "导出任务: 编号、状态、进度说明")
        let list = #"[{"export_id":9,"status":"completed"},{"export_id":8,"status":"waiting"},{"export_id":7,"status":"in_progress"}]"#
        expectEqual(H.pendingExport(inList: Data(list.utf8))?.id, 8, "导出任务: 已经有一个排着时接着等最新那个没做完的")
        expectEqual(H.exportDownloadURL(root: "http://127.0.0.1:1/", id: 8)?.absoluteString, "http://127.0.0.1:1/1/export/8/download",
                    "导出任务: 下载地址")
    }

    // ---- 导出失败后往回翻 listens:接缝去重、到底、断点续扫 ----
    do {
        let cal = shanghai()
        // 30 条,时刻 1000…1029,其中 1020 那一秒有三条;每页 10 条。
        var all: [Listen] = (0..<28).map { i in listen(1000 + Int64(i < 20 ? i : i + 2), "A\(i % 3)", "T\(i % 5)", msid: "m\(i)") }
        all += [listen(1020, "B", "X", msid: "x1"), listen(1020, "B", "Y", msid: "x2")]
        all.append(listen(5000, "Late", "After", msid: "late"))
        func page(maxTs: Int64, count: Int) -> [Listen] {
            Array(all.filter { ($0.listenedAt ?? 0) < maxTs }.sorted { ($0.listenedAt ?? 0) > ($1.listenedAt ?? 0) }.prefix(count))
        }
        var pager = H.BackfillPager(cutoff: 2000)
        expectEqual(pager.nextMaxTs, 2001, "翻页: 第一页从截止时刻往回(max_ts 不含等号,让一秒)")
        var guardCount = 0
        var resumed: H.BackfillPager?
        while !pager.done, guardCount < 50 {
            pager.add(page(maxTs: pager.nextMaxTs, count: 10), requested: 10, calendar: cal)
            guardCount += 1
            if pager.pages == 2, resumed == nil {
                // 断点:整份编码落盘、解回来接着翻。
                resumed = (try? JSONEncoder().encode(pager)).flatMap { try? JSONDecoder().decode(H.BackfillPager.self, from: $0) }
            }
        }
        expectEqual(pager.partial.count, 30, "翻页: 截止之前的 30 条一条不漏、同一秒被页边切开的不重算")
        expectEqual(guardCount < 50, true, "翻页: 到底就停")
        expectEqual(pager.partial.forms.values.flatMap { $0 }.contains { $0.artist == "Late" }, false, "翻页: 截止之后的不记(尾段另取)")
        if var r = resumed {
            while !r.done { r.add(page(maxTs: r.nextMaxTs, count: 10), requested: 10, calendar: cal) }
            expectEqual(r.partial, pager.partial, "断点续扫: 中途落盘、解回来接着翻,结果跟一口气翻完一样")
        } else {
            expectEqual(true, false, "断点续扫: 断点编码失败")
        }
        // 一整页都是同一秒、全记过:往前挪一秒,不原地打转。
        var stuck = H.BackfillPager(cutoff: 100)
        let same = (0..<3).map { listen(50, "S", "S\($0)", msid: "s\($0)") }
        stuck.add(same, requested: 3, calendar: cal)
        stuck.add(same, requested: 3, calendar: cal)
        expectEqual([stuck.partial.count, Int(stuck.nextMaxTs)], [3, 50], "翻页: 整页都是记过的同一秒时跳过这一秒")
    }

    // ---- 尾段:往后翻、定账 ----
    do {
        let cal = shanghai()
        var tail = H.TailCollector(settledThrough: 100)
        let first = (0..<3).map { listen(103 - Int64($0), "A", "T\($0)", msid: "a\($0)") }
        expectEqual(tail.add(first, requested: 3), 102, "尾段: 满一页从这一页最新那一秒的前一秒接着取")
        expectEqual(tail.add([listen(103, "A", "T0", msid: "a0"), listen(104, "A", "T9", msid: "a9")], requested: 3), nil, "尾段: 不满一页就停")
        expectEqual(tail.listens.count, 4, "尾段: 接缝上回来的同一条只收一次")
        let base = H.Aggregate()
        let settled = H.settle(settled: base, settledThrough: 100, tailListens: tail.listens + [listen(90, "Old", "Old", msid: "o")],
                               cutoff: 102, calendar: cal)
        expectEqual([settled.settled.count, settled.tail.count, Int(settled.settledThrough)], [2, 2, 102],
                    "定账: 截止时刻及以前的并进定账,之后的留在尾段,水位前移;定账水位之前的不重算")
        let back = H.settle(settled: settled.settled, settledThrough: 102, tailListens: [], cutoff: 50, calendar: cal)
        expectEqual(back.settledThrough, 102, "定账: 时钟拨回时水位不往回退")
        var a = H.Aggregate()
        a.add(ts: 1_700_000_000, artist: "A", title: "T", calendar: cal)
        var b = H.Aggregate()
        b.add(ts: 1_700_100_000, artist: "A", title: "T", calendar: cal)
        b.add(ts: 1_700_100_001, artist: " ", title: "T", calendar: cal)
        let merged = a.merged(with: b)
        expectEqual([merged.count, merged.forms.values.first?.first?.count ?? 0], [2, 2], "汇总: 两段相加,同一写法次数相加,空歌手不记")
        expectEqual([merged.forms.values.first?.first?.first, merged.forms.values.first?.first?.last], [1_700_000_000, 1_700_100_000],
                    "汇总: 最早取小、最近取大")
    }

    // ---- 早于尾段的变化:区间重扫、并进定账 ----
    do {
        let cal = shanghai()
        var range = H.RangeCollector(from: 100, to: 200)
        expectEqual(range.nextMaxTs, 201, "区间重扫: 第一页 max_ts 取区间末尾加一(max_ts 不含等号)")
        expectEqual(range.add([listen(200, "A", "T", msid: "a"), listen(199, "A", "T", msid: "b"), listen(198, "A", "T", msid: "c")], requested: 3), 199,
                    "区间重扫: 满一页从这一页最早那一秒加一接着取(同一秒拆在两页上不丢)")
        expectEqual(range.add([listen(198, "A", "T", msid: "c"), listen(198, "A", "T", msid: "d"), listen(197, "B", "U", msid: "e")], requested: 3), 198,
                    "区间重扫: 接缝上回来的同一条只收一次")
        expectEqual(range.add([listen(150, "B", "U", msid: "f"), listen(90, "C", "V", msid: "g"), listen(80, "C", "V", msid: "h")], requested: 3), nil,
                    "区间重扫: 翻到比区间开头早就停")
        expectEqual([range.listens.count, range.pages], [6, 3], "区间重扫: 区间外的不收")
        var same = H.RangeCollector(from: 100, to: 200)
        _ = same.add([listen(150, "A", "T", msid: "x"), listen(150, "A", "T", msid: "y")], requested: 2)
        expectEqual(same.add([listen(150, "A", "T", msid: "x"), listen(150, "A", "T", msid: "y")], requested: 2), 150,
                    "区间重扫: 一整页都是收过的同一秒时跳过这一秒,不原地打转")
        var long = H.RangeCollector(from: 1, to: 10_000)
        var next: Int64? = long.nextMaxTs
        while let m = next { next = long.add([listen(m - 1, "A", "T", msid: "p\(m)")], requested: 1) }
        expectEqual([long.pages, long.truncated ? 1 : 0], [H.rangeMaxPages, 1], "区间重扫: 最多翻 rangeMaxPages 页,翻不完记下截断")
        let ranges = H.addRescanRange(H.addRescanRange(H.addRescanRange([], 500...600), 100...200), 150...300)
        expectEqual(ranges, [100...300, 500...600], "待重扫区间: 相交的并起来,不相连的分开放(并成一段会让较早那段被页数上限截掉)")
        expectEqual(H.addRescanRange(ranges, 301...499), [100...600], "待重扫区间: 首尾相接的也并")

        var settled = H.Aggregate()
        settled.add(ts: 100, artist: "A", title: "T", calendar: cal)
        settled.add(ts: 110, artist: "A", title: "T", calendar: cal)
        let server = [listen(100, "A", "T", msid: "a1"), listen(100, " A ", "T", msid: "a2"), listen(110, "A", "T", msid: "a3"),
                      listen(120, "B", "U", msid: "b1"), listen(130, "D", "W", msid: "d1"), listen(300, "C", "V", msid: "c1")]
        let held = H.identity(listen(130, "D", "W", msid: "d1"))!
        let first = H.mergeRescan(settled: settled, settledThrough: 200, listens: server, excluding: [held], calendar: cal)
        expectEqual([first.added, first.settled.count, first.settled.form(artist: "A", title: "T")?.count ?? 0], [2, 4, 3],
                    "并进定账: 同一写法同一时刻服务端多几次补几次;水位之后的、还挡着的删除不记")
        let again = H.mergeRescan(settled: first.settled, settledThrough: 200, listens: server, excluding: [held], calendar: cal)
        expectEqual([again.added, again.settled.count], [0, 4], "并进定账: 同一段并两次不多算")
        var countsOnly = settled
        countsOnly.forms = countsOnly.forms.mapValues { $0.map { var f = $0; f.plays = nil; return f } }
        expectEqual(H.mergeRescan(settled: countsOnly, settledThrough: 200, listens: server, calendar: cal).added, 0,
                    "并进定账: 定账只有次数(对不了时刻)时不动")
    }

    // ---- 服务端多出一大截时自动重建 ----
    do {
        expectEqual([W.threshold(localCount: 1_000), W.threshold(localCount: 14_045), W.threshold(localCount: 0)], [200, 281, 200],
                    "自动重建: 门槛取 200 和本机汇总的 2% 里大的")
        var w = W()
        expectEqual(w.observe(serverCount: 13_794, localCount: 14_045, heldDeletes: 0, now: 0), false, "自动重建: listen-count 落后(比本机少)不算")
        expectEqual(w.observe(serverCount: 14_290, localCount: 14_000, heldDeletes: 30, now: 0), false,
                    "自动重建: 还挡着的删除从服务端的数里扣掉,扣完不够门槛不算")
        expectEqual(w.overSince, nil, "自动重建: 不够门槛不起观测")
        expectEqual(w.observe(serverCount: 14_300, localCount: 14_000, heldDeletes: 10, now: 1_000), false, "自动重建: 第一次多出一大截只记下")
        expectEqual(w.overSince, 1_000, "自动重建: 记下第一次看到的时刻")
        expectEqual(w.observe(serverCount: 14_300, localCount: 14_000, heldDeletes: 10, now: 1_000 + W.confirmAfter - 1), false,
                    "自动重建: 两次观测不到间隔不建")
        var dip = w
        _ = dip.observe(serverCount: 14_100, localCount: 14_000, heldDeletes: 0, now: 2_000)
        expectEqual(dip.overSince, nil, "自动重建: 中间有一次没多出就从头观测")
        expectEqual(w.observe(serverCount: 14_300, localCount: 14_000, heldDeletes: 10, now: 1_000 + W.confirmAfter), true,
                    "自动重建: 隔够间隔两次都多出一大截就建")
        w.started(now: 5_000, serverCount: 14_300)
        expectEqual([w.running == true ? 1 : 0, w.overSince == nil ? 1 : 0, Int(w.lastStartedAt ?? 0)], [1, 1, 5_000], "自动重建: 开始时记下时刻、清掉观测")
        expectEqual(w.observe(serverCount: 15_000, localCount: 14_000, heldDeletes: 0, now: 99_999), false, "自动重建: 建着时不再起")
        w.finished(succeeded: true)
        expectEqual([w.running == nil ? 1 : 0, w.residualPending ? 1 : 0, w.residual ?? -1], [1, 1, -1],
                    "自动重建: 建成时尾段还空着,剩下的差先不记")
        expectEqual([w.observe(serverCount: 20_000, localCount: 14_000, heldDeletes: 0, now: 5_000 + W.minInterval) ? 1 : 0,
                     w.overSince == nil ? 1 : 0], [0, 1], "自动重建: 剩下的差记下之前不观测、不记起点")
        w.settleResidual(localCount: 14_250, heldDeletes: 10)
        expectEqual([w.residualPending ? 1 : 0, w.residual ?? -1, w.triggerServerCount ?? -1], [0, 40, -1],
                    "自动重建: 建成后第一次尾段数完,按总条数记下导出里本来就没有的差")
        w.settleResidual(localCount: 1, heldDeletes: 0)
        expectEqual(w.residual, 40, "自动重建: 剩下的差只记一次")
        expectEqual(w.observe(serverCount: 14_300, localCount: 14_250, heldDeletes: 10, now: 6_000), false, "自动重建: 剩下的差不再触发")
        expectEqual(w.overSince, nil, "自动重建: 扣掉剩下的差后不够门槛")
        _ = w.observe(serverCount: 15_000, localCount: 14_250, heldDeletes: 0, now: 6_000)
        expectEqual(w.observe(serverCount: 15_000, localCount: 14_250, heldDeletes: 0, now: 5_000 + W.minInterval - 1), false,
                    "自动重建: 距上次不到 minInterval(每次导出发一封邮件)不再建")
        expectEqual(w.observe(serverCount: 15_000, localCount: 14_250, heldDeletes: 0, now: 5_000 + W.minInterval), true,
                    "自动重建: 过了 minInterval 差额还在就再建")
        var failed = W()
        failed.started(now: 0, serverCount: 20_000)
        failed.finished(succeeded: false)
        failed.settleResidual(localCount: 10_000, heldDeletes: 0)
        expectEqual([failed.running == nil ? 1 : 0, failed.residual ?? -1, Int(failed.lastStartedAt ?? -1)], [1, -1, 0],
                    "自动重建: 没建成不记剩下的差,开始时刻照样挡着")
        var pending = W()
        pending.started(now: 0, serverCount: 20_000)
        pending.finished(succeeded: true)
        let json = (try? JSONEncoder().encode(pending)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        expectEqual(["lastStartedAt", "triggerServerCount"].allSatisfy { json.contains("\"\($0)\"") }
                    && (try? JSONDecoder().decode(W.self, from: Data(json.utf8)))?.residualPending == true, true,
                    "自动重建: 待记剩下的差随观测落盘,重启后照样等第一次尾段")
        let saved = (try? JSONEncoder().encode(w)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        expectEqual(["overSince", "lastStartedAt", "residual"].allSatisfy { saved.contains("\"\($0)\"") }
                    && (try? JSONDecoder().decode(W.self, from: Data(saved.utf8))) == w, true, "自动重建: 观测落盘的键名不变、读回来一样")
    }

    // ---- 写法族:跟 Last.fm「第 N 次听」同一把尺子 ----
    do {
        let cal = shanghai()
        var agg = H.Aggregate()
        let pairs = [("陈奕迅", "浮夸"), ("陳奕迅", "浮誇"), ("周杰伦", "晴天（Live）"), ("周杰伦", "晴天(Live)"), ("周杰伦", "晴天"), ("A", "Song"), ("a", "song")]
        for (i, p) in pairs.enumerated() { agg.add(ts: 1_700_000_000 + Int64(i), artist: p.0, title: p.1, calendar: cal) }
        let index = H.familyIndex(agg)
        var expected: [String: Int] = [:]
        for p in pairs { expected[PlayCountFold.familyKey(artist: p.0, title: p.1), default: 0] += 1 }
        expectEqual(index.mapValues(\.count), expected, "写法族: 按 PlayCountFold.familyKey 归并,跟 Last.fm 那边逐一相同")
        expectEqual(index[PlayCountFold.familyKey(artist: "周杰伦", title: "晴天(Live)")]?.count, 2, "写法族: 全角半角括号并一族,(Live) 跟原版不并")
        expectEqual(agg.forms[PlayCountFold.key(artist: "A", title: "Song")]?.count, 2, "写法族: 一个折叠键下各写法原样各记一份")
    }

    // ---- 累计:listen-count 落后时取汇总的数 ----
    do {
        expectEqual([H.reconciledTotal(listenCount: 13_744, historyCount: 13_995), H.reconciledTotal(listenCount: 14_000, historyCount: 13_995)],
                    [13_995, 14_000], "累计: listen-count 落后时用汇总的数,汇总旧了用 listen-count")
    }

    // ---- 「第 N 次」 ----
    do {
        let stat = H.FamilyStat(count: 12, first: 100, last: 900)
        expectEqual(H.knownCount(familyStat: stat, newerRowTimes: [950, 990], coveredThrough: 940), 14, "第 N 次: 汇总之后进来的同族行加上")
        expectEqual(H.knownCount(familyStat: stat, newerRowTimes: [930], coveredThrough: 940), 12, "第 N 次: 汇总已经数过的行不重复加")
        expectEqual(H.knownCount(familyStat: nil, newerRowTimes: [], coveredThrough: 1), 0, "第 N 次: 汇总里没有这首")
        let start = Date(timeIntervalSince1970: 1000)
        expectEqual(H.nowPlayingOrdinal(ready: true, known: 12, newestListenAt: 1050, playStart: start), 12,
                    "第 N 次: 这一次已经进了 LB(最近一条跟开播差 120 秒内)不再 +1")
        expectEqual(H.nowPlayingOrdinal(ready: true, known: 12, newestListenAt: 1200, playStart: start), 13, "第 N 次: 这一次还没进 LB,+1")
        expectEqual(H.nowPlayingOrdinal(ready: true, known: 0, newestListenAt: nil, playStart: nil), 1, "第 N 次: 第一次听")
        expectEqual(H.nowPlayingOrdinal(ready: false, known: 12, newestListenAt: 1050, playStart: start), nil, "第 N 次: 汇总没建成不显示")
    }

    // ---- 热力图 ----
    do {
        let cal = shanghai()
        // 今天是上海时间六月九日。
        let today = Date(timeIntervalSince1970: 1_781_000_000)
        let weeks = ListeningHeatmap.weeks(year: 2026, today: today, calendar: cal)
        expectEqual(weeks.first?.days.prefix(3).allSatisfy { $0 == nil }, true, "热力图: 2026-01-01 是周四,第一列周一到周三空着")
        expectEqual(weeks.first?.days[3]?.key, "2026-01-01", "热力图: 周一为第一行,1 月 1 日在第四行")
        expectEqual(weeks.first?.monthLabel, 1, "热力图: 第一列标 1 月")
        expectEqual(weeks.flatMap { $0.days.compactMap { $0 } }.count, 365, "热力图: 一年每天一格")
        expectEqual(weeks.flatMap { $0.days.compactMap { $0 } }.last?.key, "2026-12-31", "热力图: 排到 12 月 31 日")
        expectEqual(weeks.flatMap { $0.days.compactMap { $0 } }.first { $0.key == "2026-06-10" }?.isFuture, true, "热力图: 今天之后标未来")
        expectEqual(weeks.flatMap { $0.days.compactMap { $0 } }.first { $0.key == "2026-06-09" }?.isFuture, false, "热力图: 今天不算未来")
        expectEqual(weeks.compactMap(\.monthLabel), Array(1...12), "热力图: 每个月标一次")
        let counts = ["2026-01-01": 1, "2026-01-02": 2, "2026-01-03": 3, "2026-01-04": 4, "2025-12-31": 50, "2026-02-01": 0]
        let t = ListeningHeatmap.thresholds(year: 2026, dailyCounts: counts)
        expectEqual(t, [2, 3, 4], "热力图: 门槛是这一年非零值的四分位数,别的年份不算")
        expectEqual(ListeningHeatmap.thresholds(year: 2026, dailyCounts: ["2026-01-01": 5, "2026-01-02": 5]), [5, 6, 7], "热力图: 值挤在一起时门槛往上推一档")
        expectEqual([0, 1, 2, 3, 4, 9].map { ListeningHeatmap.level($0, thresholds: t) }, [0, 1, 1, 2, 3, 4], "热力图: 四档颜色")
        expectEqual(ListeningHeatmap.yearTotal(2026, dailyCounts: counts), 10, "热力图: 一年合计")
        expectEqual(ListeningHeatmap.years(dailyCounts: counts, today: today, calendar: cal), [2026, 2025], "热力图: 有记录的年份加今年,倒序")
        var agg = H.Aggregate()
        // 上海时间元旦零点前一秒、零点整。
        agg.add(ts: 1_767_196_799, artist: "A", title: "T", calendar: cal)
        agg.add(ts: 1_767_196_800, artist: "A", title: "T", calendar: cal)
        expectEqual([agg.days["2025-12-31"], agg.days["2026-01-01"]], [1, 1], "热力图数据: 零点前后一秒分到两天")
        expectEqual([agg.hours["2025-12-31"]?[23], agg.hours["2026-01-01"]?[0]], [1, 1], "热力图数据: 钟点按本地时区")
    }

    // ---- 里程碑:累计数按服务分开记 ----
    do {
        var ledger = ListenMilestoneLedger(lastSeenTotal: 29_990)
        expectEqual(ledger.takeTotalMilestone(ordinal: 13_745, source: "listenbrainz"), nil, "里程碑: 换了统计来源只记下、不报")
        expectEqual(ledger.takeTotalMilestone(ordinal: 19_995, source: "listenbrainz"), nil, "里程碑: 同一来源没到档")
        expectEqual(ledger.takeTotalMilestone(ordinal: 20_000, source: "listenbrainz"), 20_000, "里程碑: 同一来源跨档照常报")
        expectEqual(ledger.takeTotalMilestone(ordinal: 30_000, source: "lastfm"), nil, "里程碑: 换回 Last.fm 也只记下,不拿 LB 的数去比")
        var old = ListenMilestoneLedger(lastSeenTotal: 29_990)
        expectEqual(old.takeTotalMilestone(ordinal: 30_000, source: "lastfm"), 30_000, "里程碑: 没记来源的旧账当 Last.fm,照常报")
        let decoded = try? JSONDecoder().decode(ListenMilestoneLedger.self, from: Data(#"{"celebratedTracks":[],"day":"","shownToday":0,"lastSeenTotal":5}"#.utf8))
        expectEqual(decoded?.totalSource == nil && decoded?.lastSeenTotal == 5, true, "里程碑: 旧账照样解")
    }

    // ---- 逐次收听、合并明细与删除 ----
    do {
        let cal = shanghai()
        var a = H.Aggregate()
        a.add(ts: 1_000, artist: "王菲", title: "红豆", album: "唱游", calendar: cal)
        a.add(ts: 3_000, artist: "王菲", title: "红豆", album: nil, calendar: cal)
        a.add(ts: 2_000, artist: "王菲", title: "红豆", album: " 唱游 ", calendar: cal)
        let form = a.form(artist: "王菲", title: "红豆")
        expectEqual(form?.count == 3 && form?.plays?.count == 3 && form?.albums == ["唱游"], true, "逐次收听: 每次都记,专辑去重存一份")
        expectEqual(form?.playsNewestFirst()?.map(\.t), [3_000, 2_000, 1_000], "逐次收听: 读出来新的在前")
        expectEqual(form?.playsNewestFirst()?.map(\.album), [nil, "唱游", "唱游"], "逐次收听: 没写专辑的是 nil")
        var b = H.Aggregate()
        b.add(ts: 4_000, artist: "王菲", title: "红豆", album: "菲靡靡之音", calendar: cal)
        b.add(ts: 5_000, artist: "王菲", title: "红豆", album: "唱游", calendar: cal)
        let m = a.merged(with: b).form(artist: "王菲", title: "红豆")
        expectEqual(m?.count == 5 && m?.albums == ["唱游", "菲靡靡之音"], true, "逐次收听: 两段相加专辑重新对号")
        expectEqual(m?.playsNewestFirst()?.map { "\($0.t)|\($0.album ?? "-")" },
                    ["5000|唱游", "4000|菲靡靡之音", "3000|-", "2000|唱游", "1000|唱游"], "逐次收听: 相加后每一次的专辑都对")
        var legacy = H.Aggregate()
        legacy.forms = [PlayCountFold.key(artist: "王菲", title: "红豆"): [H.FormCount(artist: "王菲", title: "红豆", count: 7, first: 10, last: 90)]]
        legacy.count = 7
        let mixed = legacy.merged(with: b)
        let mixedBack = b.merged(with: legacy)
        expectEqual(mixed.form(artist: "王菲", title: "红豆")?.count == 9 && mixed.form(artist: "王菲", title: "红豆")?.plays == nil
                    && mixedBack.form(artist: "王菲", title: "红豆")?.count == 9 && mixedBack.form(artist: "王菲", title: "红豆")?.plays == nil
                    && mixedBack.form(artist: "王菲", title: "红豆")?.albums == nil
                    && !mixed.hasPlays && !mixedBack.hasPlays && a.hasPlays && H.Aggregate().hasPlays, true,
                    "逐次收听: 跟只有次数的旧格式相加,结果只有次数,不冒充有逐条")
        let oldJSON = Data(#"{"artist":"王菲","title":"红豆","count":2,"first":1,"last":2}"#.utf8)
        expectEqual((try? JSONDecoder().decode(H.FormCount.self, from: oldJSON))?.plays == nil
                    && (try? JSONDecoder().decode(H.FormCount.self, from: JSONEncoder().encode(form!))) == form, true,
                    "逐次收听: 旧格式照样解,新格式往返不变")

        var r = a.merged(with: b)
        let dayBefore = r.days.values.reduce(0, +)
        expectEqual(r.remove(ts: 4_000, artist: " 王菲", title: "红豆 ", calendar: cal), true, "删除: 找得到就减")
        expectEqual(r.count == 4 && r.form(artist: "王菲", title: "红豆")?.count == 4
                    && r.form(artist: "王菲", title: "红豆")?.playsNewestFirst()?.map(\.t) == [5_000, 3_000, 2_000, 1_000]
                    && r.days.values.reduce(0, +) == dayBefore - 1 && r.hours.values.flatMap { $0 }.reduce(0, +) == 4, true,
                    "删除: 总数、写法、逐条、按天、按钟点各减一")
        expectEqual(r.remove(ts: 4_000, artist: "王菲", title: "红豆", calendar: cal) || r.remove(ts: 5_000, artist: "王菲", title: "流年", calendar: cal),
                    false, "删除: 没有这一次 / 没有这种写法不动")
        expectEqual(r.count, 4, "删除: 没找到时总数不动")
        var one = H.Aggregate()
        one.add(ts: 100, artist: "A", title: "B", calendar: cal)
        expectEqual(one.remove(ts: 100, artist: "A", title: "B", calendar: cal) && one.forms.isEmpty && one.days.isEmpty && one.hours.isEmpty,
                    true, "删除: 减到 0 的写法和日桶整个去掉")
        var first = H.Aggregate()
        first.add(ts: 100, artist: "A", title: "B", calendar: cal)
        first.add(ts: 200, artist: "A", title: "B", calendar: cal)
        _ = first.remove(ts: 100, artist: "A", title: "B", calendar: cal)
        expectEqual(first.form(artist: "A", title: "B").map { [$0.first, $0.last] }, [200, 200], "删除: 最早 / 最近按剩下的重算")

        var fam = H.Aggregate()
        fam.add(ts: 1, artist: "王菲", title: "红豆", calendar: cal)
        fam.add(ts: 2, artist: "王菲", title: "紅豆", calendar: cal)
        fam.add(ts: 3, artist: "王菲", title: "紅豆", calendar: cal)
        fam.add(ts: 4, artist: "王菲", title: "流年", calendar: cal)
        let idx = H.familyIndexWithMembers(fam)
        let key = PlayCountFold.familyKey(artist: "王菲", title: "红豆")
        expectEqual(idx.members[key]?.map { "\($0.title)×\($0.count)" }, ["紅豆×2", "红豆×1"], "合并明细: 族成员带原样写法,次数多的在前")
        expectEqual(idx.stats == H.familyIndex(fam) && idx.stats[key]?.count == 3, true, "合并明细: 族统计跟 familyIndex 同一份")

        let s = H.settle(settled: .init(), settledThrough: 0,
                         tailListens: [listen(10, "A", "B", msid: "m1"), listen(20, "A", "B", msid: "m2"), listen(30, "A", "B")],
                         cutoff: 15, excluding: [H.identity(ts: 20, msid: "m2", artist: "A", title: "B"),
                                                 H.identity(ts: 30, msid: nil, artist: "A", title: "B")], calendar: cal)
        expectEqual(s.settled.count == 1 && s.tail.count == 0, true, "删除: 整点前尾段重数挡掉已删的那条(有 msid、没 msid 都认)")
        let body = (try? JSONSerialization.jsonObject(with: H.deleteListenBody(listenedAt: 1_700_000_000, msid: "abc"))) as? [String: AnyHashable]
        expectEqual(body, ["listened_at": 1_700_000_000, "recording_msid": "abc"], "删除: 正文是 listened_at + recording_msid")
        let req = H.deleteListenRequest(root: "https://api.listenbrainz.org/", token: "tk", listenedAt: 5, msid: "m")
        expectEqual([req?.url?.absoluteString, req?.httpMethod, req?.value(forHTTPHeaderField: "Authorization"),
                     req?.value(forHTTPHeaderField: "Content-Type")],
                    ["https://api.listenbrainz.org/1/delete-listen", "POST", "Token tk", "application/json"], "删除: 带令牌 POST 到 /1/delete-listen")
        expectEqual(H.deleteListenRequest(root: "https://x", token: "", listenedAt: 5, msid: "m") == nil
                    && H.deleteListenRequest(root: "https://x", token: "t", listenedAt: 5, msid: "") == nil, true, "删除: 没令牌、没 msid 不发")
        let held = [H.DeletedListen(id: "a", ts: 1, artist: "A", title: "B", at: 1_000),
                    H.DeletedListen(id: "b", ts: 2, artist: "A", title: "B", at: 1_000 + Int64(H.deleteHold))]
        expectEqual(H.activeDeletes(held, now: 1_000 + Int64(H.deleteHold)).map(\.id), ["b"], "删除: 挡满时长就放开")
        func del(_ id: String, at: Int64) -> H.DeletedListen { H.DeletedListen(id: id, ts: 1, artist: "A", title: "B", at: at) }
        let hourly = [del("before", at: 36_000 - 60), del("after", at: 36_000 + 60)]
        expectEqual([H.uncountedDeleteCount(hourly, now: 36_000 + 900), H.uncountedDeleteCount(hourly, now: 36_000 + 300),
                     H.uncountedDeleteCount(hourly, now: 36_000 + 3_600 + 900)], [1, 2, 0],
                    "删除: listen-count 只扣最近一个整点之后删的(整点已真删的不再扣);刚过整点 10 分钟内上一小时的也扣")

        let caseOnly = PlayCountBreakdownMath.build([
            .init(artist: "Foo", title: "Bar", total: 1, isSelf: true, reasons: [], plays: [(Date(timeIntervalSince1970: 2), nil)]),
            .init(artist: "foo", title: "bar", total: 1, isSelf: false, reasons: [], plays: [(Date(timeIntervalSince1970: 1), nil)]),
        ])
        expectEqual(Set(caseOnly.variants.map(\.id)).count, 2, "合并明细: 只差大小写的两种写法是两条,id 不撞")
    }

    // ---- 页头收听历史胶囊:同步好了不出现,首次同步 / 重建 / 限速 / 失败各报一种(12 章决策 176) ----
    do {
        func status(_ stage: H.SyncStage, ready: Bool = false, rebuilding: Bool = false, limited: Bool = false,
                    fellBack: Bool = false) -> H.HeaderStatus? {
            H.headerStatus(stage: stage, ready: ready, rebuilding: rebuilding, rateLimited: limited, exportFellBack: fellBack)
        }
        expectEqual([status(.done, ready: true), status(.idle, ready: true)], [nil, nil],
                    "页头胶囊: 建成了、没在重建、没失败、没被限速时不出现")
        expectEqual([status(.exporting), status(.paging(page: 3, total: 14)), status(.paging(page: 3, total: 14), fellBack: true),
                     status(.paging(page: 1, total: nil)), status(.idle), status(.done), status(.failed)],
                    [.exporting, .paging(page: 3, total: 14, fellBack: false), .paging(page: 3, total: 14, fellBack: true),
                     .paging(page: 1, total: nil, fellBack: false), .starting, .starting, .failed],
                    "页头胶囊: 首次同步导出中 / 逐页读取(带页数、导出失败改逐页)/ 还没开始 / 失败")
        expectEqual([status(.paging(page: 5, total: 14), ready: true, rebuilding: true), status(.exporting, ready: true, rebuilding: true),
                     status(.done, ready: true, rebuilding: true), status(.exporting, rebuilding: true)],
                    [.rebuilding, .rebuilding, .rebuilding, .exporting],
                    "页头胶囊: 手上有一份时后台重建报正在补入,不管走到导出还是翻页;没有那份时按首次同步报")
        expectEqual([status(.paging(page: 6, total: 14), limited: true), status(.done, ready: true, limited: true),
                     status(.paging(page: 2, total: 9), ready: true, rebuilding: true, limited: true)],
                    [.rateLimited, .rateLimited, .rateLimited],
                    "页头胶囊: 被限速排最前,建成后尾段被限速也报")
        expectEqual(status(.paging(page: 4, total: 9), ready: true), .paging(page: 4, total: 9, fellBack: false),
                    "页头胶囊: 旧格式升级时手上那份照用,页头照报逐页读取的进度")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            strippingCommentLines((try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "")
        }
        let tab = code("lyrimuse/AccountLinkingTab.swift")
        let section = code("lyrimuse/ListenBrainzStatsSection.swift")
        let sync = code("lyrimuse/Settings/ListenBrainzHistorySync.swift")
        let controls = sourceBody("private struct ListenBrainzHeaderControls<Pending: View>: View {", in: tab)
        let pill = sourceBody("private struct ListenBrainzHistoryHeaderPill: View {", in: tab)
        expectEqual(sourceHas(controls, "@ObservedObject var history: ListenBrainzHistorySync")
                    && sourceHas(controls, "let status = history.headerStatus AccountHeaderControlsBlock(pending: pending || status != nil, notes: notes) { AccountHeaderWrapRow(spacing: 8, lineSpacing: 6) { if pending { pendingItems } if let status { ListenBrainzHistoryHeaderPill(status: status) { history.ensureSynced(force: true) } } } }")
                    && !sourceBytes(sourceBody("struct AccountLinkingTab: View {", in: tab), contain: "@ObservedObject private var history"), true,
                    "页头胶囊: 跟待补交同一排、待补交在前(放不下时收听历史折到下一行),自己观察收听历史、整页不跟着刷新")
        expectEqual(sourceHas(pill, #"case .exporting: return L10n.t("正在导出收听历史")"#)
                    && sourceHas(pill, #"let progress = total.map { String(format: L10n.t("首次同步历史中（%1$@/%2$@ 页）"), "\(page)", "\(max($0, page))") } ?? L10n.t("正在同步历史")"#)
                    && sourceHas(pill, #"return fellBack ? L10n.t("导出失败，改为逐页读取") + " · " + progress : progress"#)
                    && sourceHas(pill, #"case .starting: return L10n.t("收听历史") + " · " + L10n.t("正在同步…")"#)
                    && sourceHas(pill, #"case .rateLimited: return L10n.t("收听历史") + " · " + L10n.t("请求过多，稍后将自动重试")"#)
                    && sourceHas(pill, #"case .failed: return L10n.t("收听历史") + " · " + L10n.t("同步失败")"#)
                    && sourceHas(pill, #"if status == .failed { Button(L10n.t("重试"), action: retry)"#)
                    && sourceHas(pill, "default: ProgressView().controlSize(.mini)"), true,
                    "页头胶囊: 各状态的字沿用原来收听历史卡那几句,进行中转圈,失败带「重试」")
        expectEqual(!sourceBytes(section, contain: "historyCard") && !sourceBytes(section, contain: "historySubtitle")
                    && sourceHas(sourceBody("private var statsCard: some View {", in: section),
                                 #".actionContextMenu { Button(L10n.t("重新读取全部收听历史"), systemImage: "arrow.clockwise") { history.resync() } .disabled(!history.canResync) } .settingsSearchHighlight(title: L10n.t("收听历史"))"#)
                    && sourceHas(section, #"statsCard .task(id: stats.user ?? "") { history.ensureSynced(force: false) }"#)
                    && sourceHas(sync, "var canResync: Bool { ready && debugPreview == nil && syncTask == nil && owner.endpoint != nil }"), true,
                    "统计段: 没有收听历史卡;统计卡右键重新读取全部收听历史(同步在跑时不能点),设置搜索「收听历史」落在统计卡;进「统计」段照旧起同步")
        expectEqual(sourceHas(sourceBody("var headerStatus: ListenBrainzHistory.HeaderStatus? {", in: sync),
                              "case .exporting, .downloading: stage = .exporting")
                    && sourceHas(sourceBody("func setDebugPreview(", in: sync), "case .rebuilding: if let s = stored, !ready { publish(s) } phase = .paging(page: 5, total: 14) rebuilding = ready")
                    && sourceHas(sourceBody("func setDebugPreview(", in: sync), "case .done: phase = .done if let s = stored { if !ready { publish(s) } } else {"), true,
                    "页头胶囊: 下载并进导出;调试深链能造出重建中(手上有一份时);先造过没建成的几档再造已同步 / 重建中,本机那一份重新发布")
        expectEqual(sourceHas(sourceBody("func setDebugPreview(", in: sync),
                              "guard let preview else { rateLimitedUntil = nil exportFellBack = false rebuilding = false if let s = stored { publish(s) phase = .done ensureSynced(force: false) } else {"), true,
                    "页头胶囊: 调试深链交还(auto)清掉预览造的重建中,被掐断的升级 / 重建由 ensureSynced 接着做;重建中预览交还后页头不再一直报「正在补入」")
    }

    // ---- 从头建:建成过的账号缓存被删、自动重建只逐页读,手动重新读取照旧导出;关键事件进留得久的日志(12 章决策 203) ----
    do {
        let reasons: [H.FirstSyncReason] = [.noFile, .accountChanged, .rebuild, .manual, .upgrade]
        expectEqual(reasons.map { H.exportDecision(reason: $0, builtBefore: true, writesAllowed: true) },
                    [.builtBefore, .builtBefore, .builtBefore, .allowed, .upgrade],
                    "从头建: 建成过的账号缓存被删、盘上是别的账号那份、自动重建都只逐页读;手动重新读取照旧导出;旧格式升级不导出")
        expectEqual(reasons.map { H.exportDecision(reason: $0, builtBefore: false, writesAllowed: true) },
                    [.allowed, .allowed, .allowed, .allowed, .upgrade],
                    "从头建: 本机从没建成过的账号照旧先导出")
        expectEqual(reasons.map { H.exportDecision(reason: $0, builtBefore: false, writesAllowed: false) },
                    [.writeHold, .writeHold, .writeHold, .writeHold, .upgrade],
                    "从头建: 本机验证的写闸挡着时一律不建导出")
        let decisions: [H.ExportDecision] = [.allowed, .builtBefore, .writeHold, .upgrade]
        expectEqual([decisions.map { H.usesExport($0, resumingExport: false) }, decisions.map { H.usesExport($0, resumingExport: true) }],
                    [[true, false, false, false], [true, true, true, false]],
                    "从头建: 断点里记着建好的导出时,建成过、写闸挡着也接着等它(只发 GET);旧格式升级一直只逐页读")
        expectEqual([H.builtKey(root: "https://api.listenbrainz.org/", user: "YuDaoTor"), H.builtKey(root: "", user: "yudaotor")],
                    ["https://api.listenbrainz.org|yudaotor", "https://api.listenbrainz.org|yudaotor"],
                    "从头建: 建成过的标记按服务端根地址 + 小写用户名记,没配根地址按默认那个")
        expectEqual(H.builtKey(root: "http://127.0.0.1:8765", user: "yudaotor") == H.builtKey(root: "", user: "yudaotor"), false,
                    "从头建: 换了服务端的同名账号不算建成过")
        let moves: [(String?, String?)] = [(nil, "a"), ("a", "a"), ("a", nil), ("a", "b"), ("a", "debug:fake"), ("debug:fake", "a"),
                                           ("debug:fake", nil), ("debug:fake", "debug:other"), (nil, nil)]
        expectEqual(moves.map { H.clearsBuiltMarker(previous: $0.0, next: $0.1) }, [false, false, true, true, false, false, false, false, false],
                    "从头建: 真账号断开、换成另一个真账号时清掉建成过的标记;启动头一次读到账号、换上 / 换下本机假服务器不清")
        expectEqual(H.debugAccountPrefix, "debug:", "从头建: 假服务器账号键前缀跟统计服务一致")

        let t = Date(timeIntervalSince1970: 1_797_000_000)
        expectEqual(L.line(at: t, event: "first-sync", fields: [("reason", "no-file"), ("export", "built-before"), ("note", "a b\nc"), ("empty", "")],
                           timeZone: TimeZone(identifier: "Asia/Shanghai")!),
                    "2026-12-11T22:40:00+08:00 first-sync reason=no-file export=built-before note=a_b_c empty=-",
                    "事件日志: 一行一件事,本地时刻带时区,值里的空白换掉、空值写 -")
        let lines = Data(String(repeating: "0123456789\n", count: 30).utf8)
        expectEqual([L.trimmed(lines, maxBytes: 400, keepBytes: 100), L.trimmed(lines, maxBytes: 200, keepBytes: 100)],
                    [nil, Data(String(repeating: "0123456789\n", count: 9).utf8)],
                    "事件日志: 没超上限不动;超了只留最后一截,从整行开始")
        expectEqual(L.url.lastPathComponent == L.fileName && L.url.deletingLastPathComponent().standardizedFileURL.path == LogFiles.directory.standardizedFileURL.path
                    && !StorageLayout.cacheFileNames.contains(L.fileName), true,
                    "事件日志: 放在日志目录,不在缓存目录、不进「清理缓存」")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lb-history-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent(L.fileName)
        L.appendNow("one", to: file)
        L.appendNow("two", to: file)
        expectEqual(FileIO.readString(file), "one\ntwo\n", "事件日志: 追加写,目录不在时先建")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            strippingCommentLines((try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "")
        }
        let sync = code("lyrimuse/Settings/ListenBrainzHistorySync.swift")
        let start = sourceBody("private func startFirstSync(", in: sync)
        expectEqual(sourceHas(start, "let builtBefore = isBuilt(ep)")
                    && sourceHas(start, "let writesAllowed = owner.allowsWrites(to: ep)\nlet decision = ListenBrainzHistory.exportDecision(reason: reason, builtBefore: builtBefore, writesAllowed: writesAllowed)")
                    && sourceHas(sourceBody("private func runFirstSync(", in: sync), "let triesExport = ListenBrainzHistory.usesExport(decision, resumingExport: cp.exportID != nil) && !ep.token.isEmpty\nif triesExport {\nsettled = await runExport(endpoint: ep, checkpoint: &cp, limiter: limiter, epoch: e, deletesAfter: writesAllowed)")
                    && sourceHas(sourceBody("private func runExport(", in: sync), "guard deletesAfter else {")
                    && sourceCount(sync, "await runExport(") == 1, true,
                    "从头建接线: 建不建导出看 exportDecision 和断点里有没有在等的导出,导出只有这一个入口;写闸挡着时用完不删")
        expectEqual(sourceHas(sourceBody("func ensureSynced(force: Bool) {", in: sync), "} else if syncTask == nil {\nstartFirstSync(freshReason)\n}")
                    && sourceHas(sourceBody("func resync() {", in: sync), "startFirstSync(.manual)")
                    && sourceCount(sync, "startFirstSync(.manual)") == 1
                    && sourceCount(sync, "startFirstSync(.rebuild)") == 3 && sourceCount(sync, "startFirstSync(.upgrade)") == 1
                    && sourceCount(sync, "startFirstSync(") == 7, true,
                    "从头建接线: 盘上没有时按读盘定的原因建,只有右键重新读取算手动,自动重建、旧格式升级各自报原因")
        let load = sourceBody("private func finishLoad(", in: sync)
        expectEqual(sourceHas(load, "phase = .done\nif let ep = owner.endpoint, ep.user.lowercased() == user { markBuilt(ep) }\n} else {\nfreshReason = snap != nil && snap?.user != user ? .accountChanged : .noFile\n}")
                    && sourceHas(sourceBody("private func runFirstSync(", in: sync), "generation += 1\nstored = s\nmarkBuilt(ep)"), true,
                    "从头建接线: 建成时记下建成过;读回这个账号的汇总也补记(升级上来的账号);读不到时分清没有文件还是别的账号的")
        let changed = sourceBody("func accountChanged(user: String?) {", in: sync)
        expectEqual(sourceHas(changed, "if ListenBrainzHistory.clearsBuiltMarker(previous: loadedUser, next: next),\nUserDefaults.standard.string(forKey: Self.builtAccountKey) != nil {\nUserDefaults.standard.removeObject(forKey: Self.builtAccountKey)")
                    && sourceHas(changed, "loadedUser = next\nfreshReason = .noFile")
                    && (changed.range(of: "clearsBuiltMarker")?.lowerBound).map { $0 < changed.range(of: "loadedUser = next")!.lowerBound } == true, true,
                    "从头建接线: 账号切换时按切换前后的账号键判要不要清标记(先判再换),原因回到没有文件")
        expectEqual(sourceHas(sync, #"static let builtAccountKey = "listenBrainzHistoryBuiltAccount""#)
                    && sourceHas(sourceBody("private func isBuilt(", in: sync),
                                 "return (owner.persists ? UserDefaults.standard.string(forKey: Self.builtAccountKey) : debugBuiltKey) == key")
                    && sourceHas(sourceBody("private func markBuilt(", in: sync), "guard owner.persists else {\ndebugBuiltKey = key\nreturn\n}")
                    && sourceHas(code("lyrimuse/Settings/ListenBrainzStatsService.swift"),
                                 "let next = endpoint.map { ($0.isDebugServer ? ListenBrainzHistory.debugAccountPrefix : \"\") + $0.user.lowercased() }"), true,
                    "从头建接线: 标记存 UserDefaults(不用 np: 前缀、不随配置导出、系统清缓存删不掉),假服务器只记内存")
        for event in ["\"first-sync\", [(\"reason\", reason.rawValue)", "created == \"pending\" ? \"export-joined\" : \"export-created\"", "\"export-not-created\"", "\"export-completed\"",
                      "\"export-deleted\"", "\"first-sync-done\", [(\"reason\", reason.rawValue), (\"source\", source)", "\"first-sync-failed\"",
                      "\"built-marker-cleared\"", "\"rebuild-triggered\""] {
            expectEqual(sourceHas(sync, "ListenBrainzHistoryEventLog.append(" + event), true, "从头建接线: 事件日志记 \(event)")
        }
        expectEqual(sourceCount(sync, "ListenBrainzHistoryEventLog.append(\"export-failed\"") == 5, true,
                    "从头建接线: 导出超时、服务端失败、任务没了、下载失败、包解不开都记进事件日志")
    }

    // ---- 接线契约 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            strippingCommentLines((try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "")
        }
        // 正在放的这一首的次数、喜欢:只经数据源 / 喜欢协调器,不直接认 Last.fm。
        let window = code("lyrimuse/UI/LyricsWindowView.swift")
        let badge = sourceBody("private struct NowPlayingCountBadge: View {", in: window)
        let info = sourceBody("private struct InfoPanelRows: View {", in: window)
        let row = sourceBody("private struct ListeningLoveMenuRow: View {", in: window)
        expectEqual(!badge.isEmpty && !sourceBytes(badge, contain: "LastfmStatsService") && sourceHas(badge, "stats.refreshNowPlayingCount(title: title, artist: artist)")
                    && sourceHas(badge, "AppActions.shared.requestSettings(.account(destination))"), true,
                    "接线: 歌词窗口收听次数经数据源取数,点了去那个服务的页")
        expectEqual(!info.isEmpty && !sourceBytes(info, contain: "LastfmStatsService") && sourceHas(info, "if let span = stats.nowPlayingSpanDates {"), true,
                    "接线: 「显示简介」收听档案经数据源")
        expectEqual(!row.isEmpty && !sourceBytes(row, contain: "LastfmLoveModel") && sourceHas(row, "ListeningLoveCoordinator.title(service: service, loved: loved)"), true,
                    "接线: 「⋯」喜欢经协调器,文案带服务名")
        for rel in ["lyrimuse/UI/NotchEarExtras.swift", "lyrimuse/UI/ListenMilestoneCenter.swift"] {
            let text = code(rel)
            expectEqual(!text.isEmpty && !sourceBytes(text, contain: "LastfmStatsService.shared") && sourceBytes(text, contain: "ListeningStatsHub.shared"), true,
                        "接线: \(rel) 经数据源,不直接读 LastfmStatsService.shared")
        }
        expectEqual(sourceHas(code("lyrimuse/UI/ListenMilestoneCenter.swift"), "ledger.takeTotalMilestone(ordinal: total + 1, source: stats.service.rawValue)"), true,
                    "接线: 里程碑累计数带上来源")
        for rel in ["lyrimuse/UI/NotchLyricsView+Expanded.swift", "lyrimuse/UI/NotchLyricsWindowController.swift", "lyrimuse/WebLyrics/WebLyricsScreen.swift"] {
            let text = code(rel)
            expectEqual(!text.isEmpty && !sourceBytes(text, contain: "LastfmLoveModel.shared") && sourceBytes(text, contain: "ListeningLoveCoordinator.shared"), true,
                        "接线: \(rel) 的喜欢经协调器")
        }
        let web = code("lyrimuse/WebLyrics/WebLyricsScreen.swift")
        expectEqual(!sourceBytes(web, contain: "LastfmStatsService.shared.nowPlayingCount") && sourceHas(web, "ListeningStatsHub.shared.nowPlayingSource?.nowPlayingCount"), true,
                    "接线: 网页歌词收听次数经数据源")
        // 有声内容不记收听:正在放的这一首的次数只经 `nowPlayingSource` 读,它在有声内容时是 nil。两个详情页的实时行自己判。
        let hub = code("lyrimuse/Settings/ListeningStatsHub.swift")
        expectEqual(sourceHas(hub, "var nowPlayingSource: (any ListeningStatsSource)? { nowPlayingIsSpoken ? nil : source }")
                    && sourceHas(hub, "LocalPlaybackSource.shared.$isCurrentTrackSpokenAudio\n.removeDuplicates()\n.sink { [weak self] in self?.nowPlayingIsSpoken = $0 }"), true,
                    "有声内容不显示收听次数: 数据源协调器跟着有声内容标记把这一首的次数收掉")
        expectEqual(sourceHas(badge, "if let stats = hub.nowPlayingSource, !title.isEmpty, let n = stats.nowPlayingCount {")
                    && sourceHas(info, "guard let stats = hub.nowPlayingSource else { return [] }"), true,
                    "有声内容不显示收听次数: 歌词窗口时间行、「显示简介」收听档案")
        let countReaders: Set<String> = ["ListeningStatsHub.swift", "LastfmStatsService.swift", "ListenBrainzStatsService.swift",
                                         "LastfmStatsSection.swift", "ListenBrainzStatsSection.swift"]
        var viaSpokenGate: Set<String> = []
        var bypassing: [String] = []
        let appRoot = root.appendingPathComponent("lyrimuse")
        for case let file as URL in FileManager.default.enumerator(at: appRoot, includingPropertiesForKeys: nil) ?? .init()
        where file.pathExtension == "swift" && !countReaders.contains(file.lastPathComponent) {
            guard let raw = try? String(contentsOf: file, encoding: .utf8), sourceBytes(raw, contain: "owPlayingCount") else { continue }
            let text = strippingCommentLines(raw)
            guard sourceBytes(text, contain: ".nowPlayingCount") || sourceBytes(text, contain: ".refreshNowPlayingCount(") else { continue }
            viaSpokenGate.insert(file.lastPathComponent)
            if !sourceBytes(text, contain: "nowPlayingSource") || sourceBytes(text, contain: "source?.nowPlayingCount")
                || !sourceBytes(text, contain: "nowPlayingIsSpoken") {
                bypassing.append(file.lastPathComponent)
            }
        }
        expectEqual(viaSpokenGate, ["LyricsWindowView.swift", "NotchEarExtras.swift", "ListenMilestoneCenter.swift", "WebLyricsScreen.swift"],
                    "有声内容不显示收听次数: 读这一首次数的展示面(多了一处就照 nowPlayingSource 接,再加进来)")
        expectEqual(bypassing, [], "有声内容不显示收听次数: 这几处都经 nowPlayingSource,标记变了重新取数")
        expectEqual(sourceHas(code("lyrimuse/LastfmStatsSection.swift"),
                              "if features.lastfmMirrorScrobble, playback.isPlayingNow, !playback.title.isEmpty,\n!playback.isAdBreak, !playback.isSpokenAudio {"), true,
                    "有声内容不显示收听次数: Last.fm 详情页的「正在播放」行不出现")
        let love = code("lyrimuse/Settings/ListenBrainzLoveModel.swift")
        expectEqual(sourceHas(love, "let next = ListeningLoveRouting.service(statsSource: ListeningStatsHub.shared.currentService,")
                    && sourceHas(love, "guard !(await Self.testPlaybackHeld(artist: target.artist, title: target.title)) else {")
                    && sourceHas(love, "let allowed = stats.allowsWrites(to: ep)"), true,
                    "接线: 喜欢按统计来源选边、测试曲不发 playing_now、本机验证时挡住真账号的写")
        expectEqual(sourceHas(love, "if self.target == target {\nif newValue { self.lovedRefs.insert(r) } else { self.lovedRefs = [] }\n}"), true,
                    "接线: 写排在队里时换了歌,不把上一首的号记进这一首的 lovedRefs")
        for (name, text) in [("ListenBrainz", love), ("Last.fm", code("lyrimuse/Settings/LastfmLoveModel.swift"))] {
            expectEqual(sourceHas(text, "guard pendingWrites == 0 else { return }")
                        && sourceHas(text, "defer {\nself.pendingWrites -= 1\nif self.pendingWrites == 0 { self.loadIfNeeded() }\n}"), true,
                        "接线: \(name) 喜欢有写排着时不读,写全落地后再补读(读回来的旧状态不盖乐观显示)")
        }
        let lbStatsSection = code("lyrimuse/ListenBrainzStatsSection.swift")
        expectEqual(sourceHas(love, "readAt: rowReadAt, now: Date())")
                    && sourceHas(love, "ListenBrainzFeedback.rowStates(asked: refs, scores: s, touchedAt: self.rowTouchedAt, now: now)")
                    && !sourceBytes(love, contain: "self.rowLoved[r] = !newValue")
                    && sourceHas(lbStatsSection, "love.reloadRows([stats.recentPage == 1 ? stats.nowPlaying : nil].compactMap { $0 } + stats.recent)"), true,
                    "接线: 行喜欢按读取时刻过期重读、本机点过的窗口内不盖,手动刷新重读本页")
        let service = code("lyrimuse/Settings/ListenBrainzStatsService.swift")
        expectEqual(sourceHas(service, "return !(d.bool(forKey: DebugDeepLinks.enabledKey) && d.bool(forKey: Self.writeHoldKey))")
                    && sourceHas(service, "if ep.isDebugServer { return true }")
                    && sourceHas(service, "guard persists, let user = loadedUser, recentPage == 1, debugPreview == nil else { return }"), true,
                    "接线: 写闸只在打开调试深链时认,本机假服务器照发、不落盘")
        expectEqual(sourceHas(service, "static let submitNudgeDelay: TimeInterval = 10")
                    && sourceHas(service, "guard let previous = lastListenSubmittedAt, at > previous, isConnected, debugServer == nil else { return }"), true,
                    "接线: 交上一条收听约 10 秒后提前拉一次,第一次读到回执不拉")
        let sync = code("lyrimuse/Settings/ListenBrainzHistorySync.swift")
        expectEqual(sourceHas(sync, "if triesExport {")
                    && sourceHas(sync, "cp.pager = ListenBrainzHistory.BackfillPager(cutoff: cp.cutoff)")
                    && sourceHas(sync, "guard owner.persists else { return }"), true,
                    "接线: 收听历史先走导出、不成退回翻页并落断点,假服务器时不落盘")
        expectEqual(sourceHas(sync, "ListenBrainzHistory.familyIndexWithMembers(aggregate)") && sourceHas(code("lyrimuse/Settings/LastfmStatsService.swift"), "localAliasRevision &+= 1"), true,
                    "接线: 写法族索引跟着 Last.fm 那边的别名表换代重建")
        // 合并明细与删除(12 章决策 135)。
        expectEqual(sourceHas(sync, "if let snap, snap.schema == Self.schema || snap.schema == 1, snap.user == user {")
                    && sourceHas(sync, "ListenBrainzHistory.usesExport(decision, resumingExport: cp.exportID != nil)")
                    && sourceHas(sync, "let usable = cp?.user == ep.user.lowercased() && cp?.schema == Self.schema")
                    && sourceHas(sync, "phase = mode != .fresh && stored != nil ? .done : .failed")
                    && sourceHas(sync, "save(s, backingUpLegacy: upgrading)")
                    && sourceHas(sync, "try FileManager.default.copyItem(at: url, to: backup)")
                    && sourceHas(sync, "if debugPreview == nil, let s = stored, s.schema != Self.schema {\nif syncTask == nil, owner.endpoint != nil { startFirstSync(.upgrade) }"), true,
                    "接线: 只有次数的旧收听历史照用,后台只读翻页重建(不建导出),旧断点不接着用,写回前先拷一份旧文件")
        let tail = sourceBody("private func finishTail(", in: sync)
        expectEqual(sourceHas(tail, "let sameContent = sameSplit || next.settled.merged(with: next.tail) == merged")
                    && sourceHas(tail, "if sameContent {\ncoveredThrough = s.coveredThrough\nlastSyncedAt = s.syncedAt\nif settling || r.at - (savedCoveredThrough ?? 0) >= Self.coverageSaveInterval { save(s) }\nreturn\n}\npublish(s)")
                    && sourceHas(sync, "if let publishedAt { s.changedAt = publishedAt }\nsavedCoveredThrough = s.coveredThrough")
                    && sourceHas(sourceBody("private func finishLoad(", in: sync),
                                 "publish(snap)\npublishedAt = snap.changedAt\nsavedCoveredThrough = snap.coveredThrough")
                    && sourceCount(tail, "publish(s)") == 1, true,
                    "接线: 尾段重数没有新收听时不换版(本机榜单、地区不跟着重算),只隔一刻钟为盖到哪重写一次文件,换版时刻另记给引擎;启动读回不算换版")
        expectEqual(sourceHas(sync, "guard debugPreview == nil, let s = stored, tailTask == nil, syncTask == nil || rebuilding, let ep = owner.endpoint else { return }")
                    && sourceHas(tail, "guard e == epoch, g == generation, debugPreview == nil")
                    && sourceHas(sourceBody("private func finishRescan(", in: sync), "if g == generation, debugPreview == nil, var s = stored {")
                    && sourceCount(sync, "generation += 1") == 1, true,
                    "接线: 自动重建时尾段照常重数,整份换掉后回来的旧尾段、旧重扫丢掉")
        let observe = sourceBody("func observeServerCount(_ serverCount: Int) {", in: sync)
        expectEqual(sourceHas(observe, "guard debugPreview == nil, ready, detailReady, syncTask == nil, let s = stored, s.schema == Self.schema,")
                    && sourceHas(observe, "let timing = owner.persists ? nil : debugRebuildTiming")
                    && sourceHas(observe, "watch.started(now: now, serverCount: serverCount)\nsave(s)")
                    && sourceHas(observe, "startFirstSync(.rebuild)")
                    && sourceHas(service, "if let total = r.total { history.observeServerCount(total) }")
                    && sourceHas(sync, "s.rebuild = watch == .init() ? nil : watch")
                    && sourceHas(sync, "if watch.running == true, stored != nil, syncTask == nil, owner.endpoint != nil { startFirstSync(.rebuild) }"), true,
                    "接线: 服务端原始 listen-count 交给观测,两次都多出一大截才后台重建;观测随汇总落盘、没建完的重启后接着建;调试间隔只认假服务器")
        let apply = sourceBody("private func apply(_ r: BaselineResult, page: Int, cooldown: Date?", in: service)
        expectEqual(sourceHas(apply, "let serverTotal = r.total.map { max(0, $0 - history.heldDeleteCount) }")
                    && sourceHas(apply, "if let total = serverTotal { lastTotal = total }")
                    && !sourceHas(apply, "if let total = r.total { lastTotal = total }")
                    && sourceCount(apply, "r.total ??") == 0, true,
                    "接线: 累计用服务端 listen-count 扣掉本机删了、服务端还没删的条数,删一条后下一轮刷新不跳回去")
        expectEqual(sourceHas(sync, "if mode == .rebuild {\nwatch.finished(succeeded: false)")
                    && sourceHas(sync, "if mode == .rebuild { watch.finished(succeeded: true) }")
                    && sourceHas(sourceBody("private func finishTail(", in: sync),
                                 "if settling { watch.settleResidual(localCount: next.settled.merged(with: next.tail).count, heldDeletes: heldDeleteCount) }")
                    && sourceHas(code("lyrimuse/AccountLinkingTab.swift"), #"case .rebuilding: return L10n.t("正在补入 ListenBrainz 上新增的收听")"#), true,
                    "接线: 自动重建没成照用手上那份;建成后第一次尾段数完记下剩下的差;重建时页头胶囊报正在补入")
        expectEqual(sourceHas(code("lyrimuse/Settings/ListenBrainzBackfillService.swift"),
                              "ListenBrainzStatsService.shared.history.rescan(from: out.oldest, to: out.newest)")
                    && sourceHas(sourceBody("func rescan(from: Int64, to: Int64) {", in: sync), "let hi = min(to, s.settledThrough)")
                    && sourceHas(sourceBody("private func finishRescan(", in: sync), "excluding: Set(deletes.map(\\.id)), calendar: .current)")
                    && sourceHas(code("lyrimuse/Settings/DebugDeepLinks.swift"),
                                 "case let .listenBrainzRescan(from, to):\nguard ListenBrainzStatsService.shared.debugServer != nil else {"), true,
                    "接线: 补交成功后把补交那段里定账的一截重扫;重扫深链只认本机假服务器")
        expectEqual(sourceHas(sourceBody("func rescan(from: Int64, to: Int64) {", in: sync),
                              "if syncTask != nil {\npendingRescan = ListenBrainzHistory.addRescanRange(pendingRescan, from...to)\nreturn\n}\nguard let s = stored,")
                    && sourceHas(sourceBody("private func finishRescan(", in: sync),
                                 "if g != generation {\npendingRescan = ListenBrainzHistory.addRescanRange(pendingRescan, from...to)\n}")
                    && sourceHas(sourceBody("private func drainPendingRescan(", in: sync),
                                 "guard let s = stored, s.schema == Self.schema, s.settled.hasPlays else { return }")
                    && sourceHas(sourceBody("private func runFirstSync(", in: sync), "refreshTail(force: true)\ndrainPendingRescan()")
                    && sourceHas(sourceBody("private func runFirstSync(", in: sync),
                                 "logger.notice(\"listenbrainz: history rebuild failed, keeping the current history\")\n}\nListenBrainzHistoryEventLog.append(\"first-sync-failed\", [(\"reason\", reason.rawValue)])\ndrainPendingRescan()\nreturn"), true,
                    "接线: 首轮同步、自动重建跑着时补交的区间先记下,建成之后接着扫(没建成留着);扫的时候定账换了一份就按新那份再扫")
        expectEqual(sourceHas(sync, "cutoff: cutoff, excluding: Set(deletes.map(\\.id)), calendar: .current)")
                    && sourceHas(sync, "applyDeletes(to: &settled, through: cp.cutoff)")
                    && sourceHas(service, "ListenBrainzReadAPI.recentTracks(listens).filter { !history.isDeleted(id: Self.deleteIdentity($0)) }"), true,
                    "接线: 删掉的收听整点前尾段重数、重建、最近记录都挡掉")
        expectEqual(sourceHas(sourceBody("private func saveCheckpoint(", in: sync), "let previous = checkpointTask\ncheckpointTask = Task.detached(priority: .utility) {\nawait previous?.value")
                    && sourceHas(sourceBody("func resync() {", in: sync), "await previousCheckpoint?.value\nFileIO.remove(checkpoint)")
                    && sourceHas(sourceBody("func resync() {", in: sync), "owner.historyIndexChanged()\nstartFirstSync(.manual)"), true,
                    "接线: 断点的写、删按调用顺序落盘(做完的断点不会晚于删除落回盘上);重新同步清掉族索引后通知本机算榜")
        let delete = sourceBody("func confirmDelete(_ row: ListeningRecentTrack) {", in: service)
        expectEqual(sourceHas(delete, "guard allowsWrites(to: ep),")
                    && sourceHas(delete, "let req = ListenBrainzHistory.deleteListenRequest(root: ep.root, token: ep.token, listenedAt: ts, msid: msid) else {")
                    && sourceHas(delete, #"let result = await Self.send(req, operation: "delete-listen", limiter: limiter)"#)
                    && sourceHas(sourceBody("private func finishDelete(", in: service),
                                 "history.removeListen(ts: ts, artist: row.artist, title: row.title, msid: row.recordingMSID)"), true,
                    "接线: 删除收听带令牌 POST、经写闸和限速闸,成功才减本机汇总")
        expectEqual(sourceHas(sourceBody("private func finishDelete(", in: service),
                              "ListenBrainzReadAPI.windowCountsAfterRemoving(ts: ts, today: o.today, week: o.week, now: Date(), calendar: .current)")
                    && sourceHas(service, "tally.skip = history.deletedIDs"), true,
                    "接线: 删掉的收听今天、近 7 天当场减掉,整点前刷新也不再数回来")
        expectEqual(sourceHas(sourceBody("func debugDelete(index: Int, confirm: Bool) {", in: service),
                              "if confirm {\nguard debugServer != nil else { return }\nconfirmDelete(row)"), true,
                    "接线: 删除深链直接删只认本机假服务器")
        let chartsModel = code("lyrimuse/Settings/ListenBrainzChartsModel.swift")
        expectEqual(sourceHas(sourceBody("func refreshOnThisDay(force: Bool) {", in: chartsModel), "let rows = self.withoutDeleted(fetched)")
                    && sourceHas(sourceBody("func loadDayListens(_ dayKey: String, force: Bool) {", in: chartsModel),
                                 "guard let rows = fetched.map(self.withoutDeleted) else {")
                    && sourceHas(sourceBody("private func withoutDeleted(", in: chartsModel),
                                 "!history.isDeleted(id: ListenBrainzStatsService.deleteIdentity($0))")
                    && sourceHas(sourceBody("private func finishDelete(", in: service), "chartsModel.listenDeleted(at: d)")
                    && sourceHas(sourceBody("func listenDeleted(at date: Date) {", in: chartsModel),
                                 "if dayListens[day] != nil { loadDayListens(day, force: true) }"), true,
                    "接线: 删掉的收听热力图点开那天、那年今日都不再列,删完点开过的那天重取")
        expectEqual(["lyrimuse-listenbrainz-history.json", "lyrimuse-listenbrainz-history-checkpoint.json",
                     "lyrimuse-listenbrainz-history-v1.json"].allSatisfy(StorageLayout.cacheFileNames.contains)
                    && sourceHas(sourceBody("func resync() {", in: code("lyrimuse/Settings/ListenBrainzHistorySync.swift")),
                                 "let store = Self.storeURL, checkpoint = Self.checkpointURL, legacy = Self.legacyBackupURL")
                    && sourceHas(sourceBody("func resync() {", in: code("lyrimuse/Settings/ListenBrainzHistorySync.swift")),
                                 "await previousSave?.value\nFileIO.remove(store)\nFileIO.remove(legacy)"), true,
                    "收听历史: 汇总、断点、旧格式备份都进「清理缓存」;重新同步连旧格式备份一起删")
        let lbSection = code("lyrimuse/ListenBrainzStatsSection.swift")
        let lfSection = code("lyrimuse/LastfmStatsSection.swift")
        expectEqual(sourceHas(lbSection, "hasExtra: stats.canDelete(t)) {")
                    && sourceHas(lbSection, #"Button(L10n.t("删除这条收听…"), systemImage: "trash", role: .destructive) { stats.requestDelete(t) }"#)
                    && sourceHas(lbSection, ".modifier(DeleteListenAlerts(stats: stats))")
                    && sourceHas(lbSection, #"Text(String(format: L10n.t("将从 ListenBrainz 删除「%@」的这次收听，整点后生效"), row.title))"#), true,
                    "接线: ListenBrainz 最近记录右键删除,确认框写明整点后生效")
        expectEqual(sourceCount(lbSection, "service: .listenBrainz)") == 2 && !sourceBytes(lbSection, contain: "ListenBrainzOrdinal")
                    && sourceHas(code("lyrimuse/Settings/PlayCountBreakdownLoader.swift"), "if service == .listenBrainz {\nawait loadListenBrainz(myGeneration)"), true,
                    "接线: ListenBrainz 两种行的「第 N 次」点开合并明细,明细取自本机收听历史")
        let nameColumn = sourceBody("struct RecentRowNameColumn: View {", in: lfSection)
        expectEqual(sourceHas(nameColumn, ".accessibilityElement(children: .combine)") && sourceHas(nameColumn, ".accessibilityAddTraits(.isButton)")
                    && sourceHas(nameColumn, ".accessibilityAction { onOpen() }")
                    && sourceCount(lfSection, "RecentRowNameColumn(") == 2 && sourceCount(lbSection, "RecentRowNameColumn(") == 2
                    && !sourceBytes(lbSection, contain: ".accessibilityElement(children: .combine)")
                    && !sourceBytes(lbSection, contain: ".accessibilityElement(children: .contain)")
                    && !sourceBytes(lfSection, contain: ".accessibilityElement(children: .contain)"), true,
                    "接线: 两页最近记录的名字列读屏可按、按下同点整行,整行不合并")
    }
}
