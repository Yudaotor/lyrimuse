import AppKit
import LyrimuseCore

// ListenBrainz 收听统计(只读)与「收听数据源」:回包解析、限速闸、今天 / 近 7 天的计数窗口、最近收听翻页、
// 「统计来源」自动档的选法、待重发积压、跟 Last.fm 快照共用的模型存盘键,以及共用展示面只经数据源读的接线契约。
// 见 12 章决策 126。

private typealias API = ListenBrainzReadAPI
private typealias Pref = ListeningStatsSourcePreference

/// 公开账号实测回包裁出来的一页(两条,带服务端映射)。
private let listensFixture = #"""
{"payload":{"count":2,"latest_listen_ts":1771414109,"oldest_listen_ts":1160599019,"user_id":"rob","listens":[
{"inserted_at":1771414107,"listened_at":1771414109,"recording_msid":"fd0cad33-ea33-453b-8155-1292379277db",
 "track_metadata":{"additional_info":{"submission_client":"navidrome"},"artist_name":"Röyksopp","release_name":"Profound Mysteries II",
  "track_name":"Some Resolve","mbid_mapping":{"caa_id":32916450708,"caa_release_mbid":"F1418001-7F1E-46AF-BFDB-95FAEDED8841",
  "recording_mbid":"30d08f4c-d825-4ae1-b79c-44242cddd7c0"}}},
{"inserted_at":1771413705,"listened_at":1771413706,"recording_msid":"e0f102e3-e1ea-4b24-8fa7-f7df48f80afc",
 "track_metadata":{"artist_name":"Röyksopp feat. Susanne Sundfør","release_name":"","track_name":"Tell Him"}},
{"listened_at":1771413000,"recording_msid":"x","track_metadata":{"artist_name":"","track_name":"No Artist"}},
{"recording_msid":"y","track_metadata":{"artist_name":"A","track_name":"No Time"}}
]}}
"""#

@MainActor
func runListenBrainzStatsTests() {
    print("\n== ListenBrainz 收听统计 ==")

    // ---- 回包解析 ----
    do {
        let page = API.parseListens(Data(listensFixture.utf8))
        expectEqual(page?.listens.count, 2, "解析: 没有歌手、没有 listened_at 的两条不要")
        expectEqual(page?.latestListenTs, 1771414109, "解析: 页头最新一条的时刻")
        expectEqual(page?.oldestListenTs, 1160599019, "解析: 页头最早一条的时刻")
        let first = page?.listens.first
        expectEqual(first, API.Listen(listenedAt: 1771414109, title: "Some Resolve", artist: "Röyksopp", album: "Profound Mysteries II",
                                      recordingMSID: "fd0cad33-ea33-453b-8155-1292379277db",
                                      recordingMBID: "30d08f4c-d825-4ae1-b79c-44242cddd7c0",
                                      caaReleaseMBID: "F1418001-7F1E-46AF-BFDB-95FAEDED8841"),
                    "解析: 时刻、歌名、歌手、专辑、msid、映射的 mbid 和封面发行")
        expectEqual(page?.listens.last?.album, nil, "解析: 空专辑名当没有")
        expectEqual(page?.listens.last?.caaReleaseMBID, nil, "解析: 没映射上时没有封面发行")
        expectEqual(API.parseListens(Data(#"{"error":"x"}"#.utf8)) == nil && API.parseListens(Data("[]".utf8)) == nil, true,
                    "解析: 不是 listens 的形状")
        expectEqual(API.parseListenCount(Data(#"{"payload":{"count":220287}}"#.utf8)), 220287, "解析: listen-count")
        expectEqual(API.parseListenCount(Data(#"{"payload":{"count":-1}}"#.utf8)) == nil
                    && API.parseListenCount(Data(#"{"payload":{}}"#.utf8)) == nil, true, "解析: listen-count 负数、缺数不认")
        let idle = API.parsePlayingNow(Data(#"{"payload":{"count":0,"listens":[],"playing_now":true,"user_id":"mr_monkey"}}"#.utf8))
        expectEqual(idle.map { $0 == nil }, true, "解析: playing-now 没在放时认得出、内层是空")
        let playing = API.parsePlayingNow(Data(#"{"payload":{"count":1,"listens":[{"playing_now":true,"track_metadata":{"artist_name":"A","track_name":"T"}}],"playing_now":true}}"#.utf8))
        expectEqual(playing??.title == "T" && playing??.listenedAt == nil, true, "解析: playing-now 那一条不要求 listened_at")
        expectEqual(API.parsePlayingNow(Data("nope".utf8)) == nil, true, "解析: playing-now 认不出")

        let rows = API.recentTracks((page?.listens ?? []) + [API.Listen(listenedAt: 1771414109, title: "Some Resolve", artist: "Röyksopp")])
        expectEqual(rows.map(\.dup), [0, 0, 1], "最近收听: 同一时刻同一首重复出现时编号")
        expectEqual(rows.first?.imageURL?.absoluteString, "https://coverartarchive.org/release/f1418001-7f1e-46af-bfdb-95faeded8841/front-250",
                    "最近收听: 封面取 Cover Art Archive,MBID 转小写")
        expectEqual(rows.first?.recordingMSID, "fd0cad33-ea33-453b-8155-1292379277db", "最近收听: 行带 msid(喜欢要用)")
        expectEqual(rows.first?.date, Date(timeIntervalSince1970: 1771414109), "最近收听: 时刻")
        expectEqual(API.recentTracks([API.Listen(listenedAt: nil, title: "T", artist: "A")]), [], "最近收听: 没有时刻的不进列表")
        expectEqual(API.coverURL(caaReleaseMBID: "../../etc") == nil && API.coverURL(caaReleaseMBID: nil) == nil, true,
                    "封面: 不是 UUID 的 MBID 不拼进地址")
    }

    // ---- 地址 ----
    do {
        expectEqual(API.root(""), API.defaultRoot, "根地址: 空的用官方")
        expectEqual(API.root(" https://lb.example.org/api/ "), "https://lb.example.org/api", "根地址: 去空白和结尾的斜杠")
        expectEqual(API.root("ftp://lb.example.org") == API.defaultRoot && API.root("not a url") == API.defaultRoot, true,
                    "根地址: 不是 http(s) 的用官方")
        let url = API.listensURL(root: "", user: "a b/c", count: 5000, maxTs: 20)?.absoluteString
        expectEqual(url, "https://api.listenbrainz.org/1/user/a%20b%2Fc/listens?count=1000&max_ts=20",
                    "地址: 用户名转义、条数夹到 1000、带 max_ts")
        expectEqual(API.listensURL(root: "", user: "rob", count: 1, minTs: 10)?.absoluteString,
                    "https://api.listenbrainz.org/1/user/rob/listens?count=1&min_ts=10", "地址: 带 min_ts")
        expectEqual(API.listensURL(root: "", user: "rob", count: 1, minTs: 10, maxTs: 20), nil, "地址: min_ts、max_ts 同给不发")
        expectEqual(API.listenCountURL(root: "", user: "rob")?.absoluteString, "https://api.listenbrainz.org/1/user/rob/listen-count",
                    "地址: listen-count")
        expectEqual(API.playingNowURL(root: "https://x.org", user: "rob")?.absoluteString, "https://x.org/1/user/rob/playing-now",
                    "地址: playing-now 走配置的根地址")
        expectEqual(API.listensURL(root: "", user: "  ", count: 1), nil, "地址: 没有用户名不发")
    }

    // ---- 限速 ----
    do {
        let h = API.RateHeaders.parse(["X-RateLimit-Remaining": "0", "x-ratelimit-reset-in": "3", "X-RATELIMIT-LIMIT": 30])
        expectEqual(h, API.RateHeaders(limit: 30, remaining: 0, resetIn: 3), "限速头: 头名不分大小写,数字和字符串都认")
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var gate = API.RateGate()
        expectEqual(gate.delay(now: t0), 0, "限速闸: 一开始不用等")
        gate.noteSent(now: t0)
        expectEqual(gate.delay(now: t0), 1, "限速闸: 两次请求至少隔 1 秒")
        expectEqual(gate.delay(now: t0.addingTimeInterval(1)), 0, "限速闸: 隔够了不用等")
        gate.noteResponse(status: 200, headers: API.RateHeaders(remaining: 0, resetIn: 5), now: t0)
        expectEqual(gate.delay(now: t0), 5, "限速闸: 这一窗用完了停到 reset-in 之后")
        expectEqual(gate.isCoolingDown(now: t0), true, "限速闸: 用完一窗算停着")
        gate.noteResponse(status: 200, headers: API.RateHeaders(remaining: 10, resetIn: 5), now: t0.addingTimeInterval(6))
        expectEqual(gate.cooldownUntil == nil && gate.delay(now: t0.addingTimeInterval(6)) == 0, true, "限速闸: 过了解禁时刻撤掉")
        gate.noteResponse(status: 429, headers: API.RateHeaders(resetIn: 3), now: t0)
        expectEqual(gate.delay(now: t0), 10, "限速闸: 429 至少退避 10 秒(reset-in 更短时)")
        gate.noteResponse(status: 429, headers: API.RateHeaders(resetIn: 3), now: t0)
        expectEqual(gate.delay(now: t0), 20, "限速闸: 连续 429 退避翻倍")
        gate.noteResponse(status: 429, headers: API.RateHeaders(resetIn: 120), now: t0)
        expectEqual(gate.delay(now: t0), 120, "限速闸: reset-in 比退避长时按 reset-in")
        for _ in 0..<10 { gate.noteResponse(status: 429, headers: API.RateHeaders(), now: t0) }
        expectEqual(gate.delay(now: t0), API.RateGate.backoffCap, "限速闸: 退避封顶 5 分钟")
        gate.noteResponse(status: nil, headers: API.RateHeaders(), now: t0)
        expectEqual(gate.delay(now: t0), API.RateGate.backoffCap, "限速闸: 没拿到回包不改状态")
        gate.noteResponse(status: 200, headers: API.RateHeaders(remaining: 20), now: t0.addingTimeInterval(400))
        expectEqual(gate.strikes, 0, "限速闸: 成功一次退避清零")

        // 连不上:门槛和档位同 Last.fm 那条队列(LastfmRequestGate),记成连不上、不算限速。
        var net = API.RateGate()
        expectEqual(net.noteTransportFailure(now: t0), nil, "连不上: 第 1 次不停")
        expectEqual(net.noteTransportFailure(now: t0), nil, "连不上: 第 2 次不停")
        expectEqual(net.noteTransportFailure(now: t0), 15, "连不上: 连续第 3 次整条队列停 15 秒")
        expectEqual(net.delay(now: t0), 15, "连不上: 停着时放行前等到冷却结束")
        expectEqual(net.isUnreachable(now: t0) && !net.isCoolingDown(now: t0), true, "连不上: 记成连不上,不算限速(界面不说请求过多)")
        expectEqual(net.noteTransportFailure(now: t0.addingTimeInterval(5)), nil, "连不上: 冷却期内再失败不跳级")
        expectEqual(net.noteTransportFailure(now: t0.addingTimeInterval(16)), 30, "连不上: 冷却过后试探还是失败,升到 30 秒")
        for step in 0..<10 { _ = net.noteTransportFailure(now: t0.addingTimeInterval(1_000 + Double(step) * 1_000)) }
        expectEqual(net.noteTransportFailure(now: t0.addingTimeInterval(20_000)), 300, "连不上: 封顶 5 分钟")
        net.noteResponse(status: nil, headers: API.RateHeaders(), now: t0.addingTimeInterval(20_001))
        expectEqual(net.isUnreachable(now: t0.addingTimeInterval(20_001)), true, "连不上: 没拿到回包不撤冷却")
        net.noteResponse(status: 503, headers: API.RateHeaders(), now: t0.addingTimeInterval(20_001))
        expectEqual(net.isUnreachable(now: t0.addingTimeInterval(20_001)) || net.transportFailures != 0, false,
                    "连不上: 拿到回包(哪怕 5xx)就是通了,计数和冷却清零")
        expectEqual([net.noteTransportFailure(now: t0.addingTimeInterval(20_002)), net.noteTransportFailure(now: t0.addingTimeInterval(20_002)),
                     net.noteTransportFailure(now: t0.addingTimeInterval(20_002))], [nil, nil, 15], "连不上: 清零后重新数 3 次、从 15 秒起")
    }

    // ---- 今天、近 7 天 ----
    do {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 15))!
        let starts = API.windowStarts(now: now, calendar: cal)
        expectEqual(starts.today, cal.date(from: DateComponents(year: 2026, month: 12, day: 8))!, "窗口: 今天零点(本地时区)")
        expectEqual(starts.week, cal.date(from: DateComponents(year: 2026, month: 12, day: 2))!, "窗口: 近 7 天 = 今天和前 6 个自然日")
        func ts(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970) }
        let today = ts(starts.today)
        let week = ts(starts.week)
        var tally = API.WindowTally(todayStart: starts.today, weekStart: starts.week)
        expectEqual(tally.firstMinTs, week - 1, "窗口: 第一页 min_ts 往前让一秒(服务端不含等号)")
        let one = [API.Listen(listenedAt: today + 60, title: "a", artist: "x", recordingMSID: "m1"),
                   API.Listen(listenedAt: today, title: "b", artist: "x", recordingMSID: "m2"),
                   API.Listen(listenedAt: today - 1, title: "c", artist: "x", recordingMSID: "m3"),
                   API.Listen(listenedAt: week, title: "d", artist: "x", recordingMSID: "m4"),
                   API.Listen(listenedAt: week - 1, title: "e", artist: "x", recordingMSID: "m5")]
        expectEqual(tally.add(one, requested: 1000), nil, "窗口: 不满一页就数完了")
        expectEqual(tally.result, API.WindowCount(today: 2, week: 4, atLeast: false),
                    "窗口: 今天含零点那一秒、前一秒算昨天;第 6 天零点算近 7 天,再早一秒不算")

        var paged = API.WindowTally(todayStart: starts.today, weekStart: starts.week)
        let p1 = [API.Listen(listenedAt: week + 100, title: "a", artist: "x", recordingMSID: "m1"),
                  API.Listen(listenedAt: week + 50, title: "b", artist: "x", recordingMSID: "m2")]
        expectEqual(paged.add(p1, requested: 2), week + 99, "窗口: 满一页就从这一页最新那一秒的前一秒接着取")
        let p2 = [API.Listen(listenedAt: today + 5, title: "c", artist: "x", recordingMSID: "m3"),
                  API.Listen(listenedAt: week + 100, title: "a", artist: "x", recordingMSID: "m1")]
        expectEqual(paged.add(p2, requested: 2), today + 4, "窗口: 重复回来的那条不算,还有新的就接着翻")
        expectEqual(paged.add([API.Listen(listenedAt: today + 5, title: "c", artist: "x", recordingMSID: "m3"),
                               API.Listen(listenedAt: today + 5, title: "c", artist: "x", recordingMSID: "m3")], requested: 2), nil,
                    "窗口: 一页全是数过的就停,不会原地打转")
        expectEqual(paged.result, API.WindowCount(today: 1, week: 3, atLeast: false), "窗口: 跨页同一条只算一次")

        var capped = API.WindowTally(todayStart: starts.today, weekStart: starts.week)
        var next: Int64? = capped.firstMinTs
        var rounds = 0
        while let m = next, rounds < 20 {
            rounds += 1
            next = capped.add([API.Listen(listenedAt: m + 2, title: "t\(rounds)", artist: "x", recordingMSID: "r\(rounds)")], requested: 1)
        }
        expectEqual(rounds, API.windowMaxPages, "窗口: 最多翻 \(API.windowMaxPages) 页")
        expectEqual(capped.result.atLeast, true, "窗口: 翻满了还没数完,写成「N+」")

        var held = API.WindowTally(todayStart: starts.today, weekStart: starts.week)
        held.skip = [ListenBrainzHistory.identity(ts: today + 60, msid: "m1", artist: "x", title: "a"),
                     ListenBrainzHistory.identity(ts: week + 9, msid: nil, artist: "x", title: "d")]
        let heldPage = [API.Listen(listenedAt: today + 60, title: "a", artist: "x", recordingMSID: "m1"),
                        API.Listen(listenedAt: today + 30, title: "b", artist: "x", recordingMSID: "m2"),
                        API.Listen(listenedAt: week + 9, title: "d", artist: "x", recordingMSID: nil)]
        expectEqual(held.add(heldPage, requested: 3), today + 59, "窗口: 本机删过的那条照常推进翻页")
        expectEqual(held.add([API.Listen(listenedAt: today + 60, title: "a", artist: "x", recordingMSID: "m1")], requested: 3), nil,
                    "窗口: 只剩删过的那条回来也会停")
        expectEqual(held.result, API.WindowCount(today: 1, week: 1, atLeast: false), "窗口: 本机删过、服务端还没处理的不计数")

        let after = API.windowCountsAfterRemoving(ts: today + 60, today: 3, week: 61, now: now, calendar: cal)
        expectEqual(after.today, 2, "删除: 今天那条,今天减一")
        expectEqual(after.week, 60, "删除: 今天那条,近 7 天也减一")
        let older = API.windowCountsAfterRemoving(ts: today - 1, today: 3, week: 61, now: now, calendar: cal)
        expectEqual([older.today, older.week], [3, 60], "删除: 昨天那条只减近 7 天")
        let outside = API.windowCountsAfterRemoving(ts: week - 1, today: 0, week: 0, now: now, calendar: cal)
        expectEqual([outside.today, outside.week], [0, 0], "删除: 窗口外不减、不会减成负数")
    }

    // ---- 最近收听翻页 ----
    do {
        var cursor = API.RecentCursor(pageSize: 2)
        expectEqual(cursor.query(for: 1), .newest, "翻页: 第 1 页取最新的")
        expectEqual(cursor.query(for: 2), .unknown, "翻页: 前一页没取过时翻不到")
        cursor.record(page: 1, listens: [API.Listen(listenedAt: 300, title: "a", artist: "x"), API.Listen(listenedAt: 200, title: "b", artist: "x")])
        expectEqual(cursor.query(for: 2), .before(200), "翻页: 第 2 页带上一页最早那条的时刻当 max_ts")
        cursor.record(page: 2, listens: [API.Listen(listenedAt: 150, title: "c", artist: "x"), API.Listen(listenedAt: 100, title: "d", artist: "x")])
        expectEqual(cursor.query(for: 3), .before(100), "翻页: 一页一页往前接")
        cursor.record(page: 1, listens: [API.Listen(listenedAt: 400, title: "n", artist: "x"), API.Listen(listenedAt: 300, title: "a", artist: "x")])
        expectEqual(cursor.query(for: 2) == .before(300) && cursor.query(for: 3) == .unknown, true,
                    "翻页: 第 1 页刷新后后面的游标作废(新收听把页边界往后推了)")
        cursor.record(page: 2, listens: [API.Listen(listenedAt: 250, title: "z", artist: "x")])
        expectEqual(cursor.query(for: 3), .unknown, "翻页: 不满一页说明到底了")
        expectEqual(cursor.totalPages(total: 5), 3, "翻页: 总页数按总数向上取整")
        expectEqual(cursor.totalPages(total: 0) == 1 && API.RecentCursor(pageSize: 20).totalPages(total: nil) == 1, true,
                    "翻页: 没有总数时至少 1 页")
        cursor.reset()
        expectEqual(cursor.query(for: 2), .unknown, "翻页: 换账号清空")
    }
    // ---- 输页码跳页: 本机收听时刻估 max_ts ----
    do {
        let times: [Int64] = [1000, 900, 800, 700, 600, 500, 400, 300, 200, 100]
        var cursor = API.RecentCursor(pageSize: 2)
        expectEqual(cursor.estimatedQuery(for: 1, timesNewestFirst: times), .newest, "跳页: 第 1 页照旧取最新")
        expectEqual(cursor.estimatedQuery(for: 3, timesNewestFirst: times), .before(700),
                    "跳页: 从第 1 页数两页,取第 2 页最早那条(第 4 条)")
        expectEqual(cursor.estimatedQuery(for: 6, timesNewestFirst: times), .before(100), "跳页: 数到本机最早那条为止")
        expectEqual(cursor.estimatedQuery(for: 7, timesNewestFirst: times), .unknown, "跳页: 本机不够数时翻不到")
        expectEqual(cursor.estimatedQuery(for: 3, timesNewestFirst: []), .unknown, "跳页: 没有本机记录时翻不到")
        // 远端比本机多两条更新的收听:锚在已知的第 2 页,只从它之前的那段数,本机尾段缺的不带偏。
        cursor.record(page: 1, listens: [API.Listen(listenedAt: 1200, title: "a", artist: "x"), API.Listen(listenedAt: 1100, title: "b", artist: "x")])
        expectEqual(cursor.estimatedQuery(for: 2, timesNewestFirst: times), .before(1100), "跳页: 已知的那页直接用")
        expectEqual(cursor.estimatedQuery(for: 4, timesNewestFirst: times), .before(700),
                    "跳页: 锚在已知最远一页(第 2 页从 <1100 数起),往后数两页")
        cursor.assume(page: 4, maxTs: 700)
        expectEqual(cursor.query(for: 4), .before(700), "跳页: 取成功的估值记下来")
        expectEqual(cursor.estimatedQuery(for: 5, timesNewestFirst: times), .before(500), "跳页: 记下的估值也能当锚")
    }

    // ---- 「统计来源」 ----
    do {
        expectEqual(Pref.allCases.map(\.rawValue), ["auto", "lastfm", "listenbrainz"], "统计来源: 三档存的值")
        expectEqual(Pref.storageKey == "np:listeningStatsSource" && Pref.defaultValue == .auto, true, "统计来源: 键名和默认自动")
        // (Last.fm 连着, 只读能用, ListenBrainz 连着) → 期望
        let cases: [(Pref, Bool, Bool, Bool, ListeningService?)] = [
            (.auto, true, true, true, .lastfm), (.auto, true, false, true, .listenBrainz),
            (.auto, true, true, false, .lastfm), (.auto, true, false, false, .lastfm),
            (.auto, false, false, true, .listenBrainz), (.auto, false, true, true, .listenBrainz), (.auto, false, false, false, nil),
            (.lastfm, true, false, true, .lastfm), (.lastfm, true, true, true, .lastfm), (.lastfm, false, false, true, .listenBrainz),
            (.lastfm, false, false, false, nil),
            (.listenBrainz, true, true, true, .listenBrainz), (.listenBrainz, true, true, false, .lastfm),
            (.listenBrainz, false, false, false, nil),
        ]
        for (pref, l, readable, lb, want) in cases {
            expectEqual(pref.resolve(lastfmConnected: l, lastfmReadable: readable, listenBrainzConnected: lb), want,
                        "统计来源: \(pref.rawValue) Last.fm=\(l) 能读=\(readable) LB=\(lb) → \(want?.rawValue ?? "nil")")
        }
    }

    // ---- 待重发积压 ----
    do {
        let json = #"[{"listened_at":1700000000,"meta":{"track_name":"x"},"queued_at":1000},{"listened_at":1700000100,"meta":{},"queued_at":2000}]"#
        let entries = ListenBrainzRetryQueue.decode(Data(json.utf8))
        expectEqual(entries, [ListenBrainzRetryQueue.Entry(queuedAt: 1000, listenedAt: 1700000000),
                              ListenBrainzRetryQueue.Entry(queuedAt: 2000, listenedAt: 1700000100)], "积压: 按引擎的字段名解")
        expectEqual(ListenBrainzRetryQueue.decode(nil).isEmpty && ListenBrainzRetryQueue.decode(Data("{".utf8)).isEmpty, true,
                    "积压: 文件不在、坏了当空队列")
        let stuck = 1000 + LastfmRetryQueue.stuckAfter
        expectEqual(ListenBrainzRetryQueue.backlog(entries, now: Date(timeIntervalSince1970: stuck - 1)), 0, "积压: 最早那条不到 30 分钟不算")
        expectEqual(ListenBrainzRetryQueue.backlog(entries, now: Date(timeIntervalSince1970: stuck)), 2, "积压: 满 30 分钟报全部条数")
        expectEqual(ListenBrainzRetryQueue.backlog([], now: Date()), 0, "积压: 空队列")
    }

    // ---- 模型:跟 Last.fm 快照共用,存盘键名不变 ----
    do {
        let old = #"{"dup":1,"title":"T","artist":"A","album":"Al","imageURL":"https://x.org/a.jpg","date":12.0}"#
        let decoded = try? JSONDecoder().decode(ListeningRecentTrack.self, from: Data(old.utf8))
        expectEqual(decoded, ListeningRecentTrack(dup: 1, title: "T", artist: "A", album: "Al", imageURL: URL(string: "https://x.org/a.jpg"),
                                                  date: Date(timeIntervalSinceReferenceDate: 12)),
                    "模型: Last.fm 快照里的最近记录照样解")
        let encoded = (try? JSONEncoder().encode(decoded)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        expectEqual(sourceBytes(encoded, contain: "recording"), false, "模型: 没有 msid / mbid 时不往快照里写这两个键")
        let overview = try? JSONDecoder().decode(ListeningOverview.self, from: Data(#"{"total":9,"today":1,"week":3}"#.utf8))
        expectEqual(overview, ListeningOverview(total: 9, today: 1, week: 3), "模型: 统计卡三个数的键名")
    }

    // ---- 最近记录行对齐 Last.fm:连播分组、「正在播放」那一行(12 章决策 130) ----
    do {
        let a = RecentListMemo.Row(artist: "王力宏", title: "戒不了你"), b = RecentListMemo.Row(artist: "陈奕迅", title: "浮夸")
        let rows = [a, a, b, a, a, a]
        let totals: [Int?] = [10, 10, 3, 10, 10, 10]
        let plain = RecentListMemo.compute(rows: rows, rowTotals: totals, preceding: [], hidden: rows.map { _ in false })
        expectEqual(plain.groups, [[0, 1], [2], [3, 4, 5]], "连播分组: 连续同一首折成一组,组里是输入下标、最新在前")
        expectEqual(plain.groups.map { $0.map { plain.counts[$0] } }, [[10, 9], [3], [8, 7, 6]],
                    "连播分组: 组头、明细各取自己那一格的第几次")
        // 第一行是本机这一次(由「正在播放」那一行代表)、不显示:它下面同曲各行照样把它算进去,分组按剩下的相邻关系。
        let hidden = RecentListMemo.compute(rows: rows, rowTotals: totals, preceding: [], hidden: [true] + rows.dropFirst().map { _ in false })
        expectEqual(hidden.groups, [[1], [2], [3, 4, 5]], "连播分组: 被「正在播放」那一行代表的那一行剔掉后再分组,下标仍指输入")
        expectEqual(hidden.groups.map { $0.map { hidden.counts[$0] } }, [[9], [3], [8, 7, 6]],
                    "连播分组: 剔掉的那一行仍算进下面同曲各行的次数")

        expectEqual([RecentLivePlay.kind(rowTitle: "戒不了你", localTitle: "戒不了你", localPlaying: true),
                     RecentLivePlay.kind(rowTitle: " Some Resolve ", localTitle: "some resolve", localPlaying: true),
                     RecentLivePlay.kind(rowTitle: "戒不了你", localTitle: "戒不了你", localPlaying: false),
                     RecentLivePlay.kind(rowTitle: "戒不了你", localTitle: "浮夸", localPlaying: true),
                     RecentLivePlay.kind(rowTitle: "戒不了你", localTitle: "", localPlaying: true)],
                    [.local, .local, .staleLocal, .remote, .remote],
                    "正在播放那一行: 标题对得上本机这首且在放 = 本机;本机停在这一首 = 刚才留下的;对不上 / 本机没歌 = 别的设备")
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        expectEqual([RecentLivePlay.absorbs(rowTitle: "戒不了你", rowDate: start.addingTimeInterval(90), localTitle: "戒不了你", playStart: start),
                     RecentLivePlay.absorbs(rowTitle: "戒不了你", rowDate: start.addingTimeInterval(-300), localTitle: "戒不了你", playStart: start),
                     RecentLivePlay.absorbs(rowTitle: "浮夸", rowDate: start, localTitle: "戒不了你", playStart: start),
                     RecentLivePlay.absorbs(rowTitle: "戒不了你", rowDate: start, localTitle: "戒不了你", playStart: nil)],
                    [true, false, false, false],
                    "正在播放那一行: 最新那条收听跟本次开播差在 120 秒内才算本机这一次(单曲循环的上一次不算)")
        expectEqual(ListenBrainzHistory.nowPlayingOrdinal(ready: true, known: 7, newestListenAt: 1_800_000_000, playStart: nil), 8,
                    "正在播放那一行: 别的设备在放的那一首按还没落进去的这一次算")
    }

    // ---- 接线契约 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            strippingCommentLines((try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "")
        }
        // 共用展示面只经数据源读,不直接认 Last.fm(风险 R9)。
        let surfaces = ["lyrimuse/UI/RecentListensPanel.swift", "lyrimuse/UI/IdleStandbyView.swift",
                        "lyrimuse/MenuBar/MenuBarPanelVolume.swift", "lyrimuse/MenuBar/MenuBarPanel.swift",
                        "lyrimuse/UI/MenuBarPanelLayoutSettings.swift"]
        for rel in surfaces {
            let text = code(rel)
            expectEqual(!text.isEmpty && !sourceBytes(text, contain: "LastfmStatsService.shared")
                        && sourceBytes(text, contain: "ListeningStatsHub.shared"), true,
                        "数据源接线: \(rel) 不直接读 LastfmStatsService.shared,经 ListeningStatsHub")
        }
        let window = code("lyrimuse/UI/LyricsWindowView.swift")
        let pane = sourceBody("private struct ListenHistoryPane: View {", in: window)
        expectEqual(!pane.isEmpty && !sourceBytes(pane, contain: "LastfmStatsService.shared")
                    && sourceHas(pane, "if hub.source != nil { RecentListensPanel("), true,
                    "数据源接线: 歌词窗口「播放记录」按当前数据源挂面板")
        let idle = code("lyrimuse/UI/IdleStandbyView.swift")
        expectEqual(sourceHas(idle, "if hub.source != nil { IdleOverviewCard(")
                    && sourceHas(idle, "} else if !localStats, stats.hasDailyCounts, !series.isEmpty")
                    && sourceHas(idle, "guard stats.hasDailyCounts, !stats.dailyFullSyncing,"), true,
                    "数据源接线: 停播页总览按当前数据源画,没有按天计数时不画走势图、环比、日均")
        let tile = code("lyrimuse/MenuBar/MenuBarPanelVolume.swift")
        expectEqual(sourceHas(tile, #"stats.service == .lastfm ? L10n.t("总 Scrobble") : L10n.t("累计")"#)
                    && sourceHas(tile, ".task(id: hub.currentService) { stats.surfaceAppeared() }"), true,
                    "数据源接线: 今日收听格子 ListenBrainz 不写 Scrobble,翻出来时让数据源刷新")
        // 「近 7 天」跟 Last.fm 同口径:历史汇总建成后按天桶算(跟「较上周」同源),设置页统计卡读同一个数。
        let lbStats = code("lyrimuse/Settings/ListenBrainzStatsService.swift")
        let lbSeven = sourceBody("var lastSevenDaysCount: Int? {", in: lbStats)
        expectEqual(sourceHas(lbSeven, "guard sevenDaysFromHistory else { return overview?.week }")
                    && sourceHas(lbSeven, "IdleListeningStats.lastSevenDays(dailyCounts: dailyCounts, today: Date(), todayCount: overview?.today,")
                    && sourceHas(lbStats, "var lastSevenDaysIsLowerBound: Bool { sevenDaysFromHistory ? false : weekIsLowerBound }")
                    && sourceHas(lbStats, "private var sevenDaysFromHistory: Bool { history.ready && !history.fullSyncing }")
                    && sourceHas(lbStats, "var dailyCounts: [String: Int] { debugPreview == .empty ? [:] : history.dailyCounts }"), true,
                    "数据源接线: ListenBrainz 近 7 天在历史建成后按天桶算,empty 预览桶跟着空")
        let lbWeekCard = sourceBody("private var statsCard: some View {", in: code("lyrimuse/ListenBrainzStatsSection.swift"))
        expectEqual(sourceHas(lbWeekCard, "statCell(stats.lastSevenDaysCount.map { $0.formatted() + (stats.lastSevenDaysIsLowerBound ? \"+\" : \"\") },")
                    && !sourceBytes(lbWeekCard, contain: "$0.week"), true,
                    "数据源接线: ListenBrainz 设置页「近 7 天」读 lastSevenDaysCount,同停播页和菜单栏")
        let hub = code("lyrimuse/Settings/ListeningStatsHub.swift")
        expectEqual(sourceHas(hub, "preference.resolve(lastfmConnected: lastfmConnected, lastfmReadable: lastfm.readsAvailable,")
                    && sourceHas(hub, "var readsAvailable: Bool { !keyRejected }")
                    && sourceHas(hub, "var showsLocalFallback: Bool { LastfmLocalRecent.source(readsBlocked: keyRejected) == .local }")
                    && sourceHas(hub, "if service == currentService { objectWillChange.send() }"), true,
                    "数据源接线: 自动档按 Last.fm 只读请求能不能用切,本机记录兜底留在 Last.fm 那一边,只转发当前那一份的变化")
        let service = code("lyrimuse/Settings/ListenBrainzStatsService.swift")
        expectEqual(sourceHas(service, "guard await limiter.acquire(maxWait: maxRateWait, priority: priority) else { return .failure(await limiter.isUnreachable() ? .transport : .rateLimited) }")
                    && sourceHas(service, #"NetworkAuditLog.record(service: "listenbrainz", operation: operation"#)
                    && !sourceBytes(service, contain: "Authorization"), true,
                    "ListenBrainz 统计: 每个请求经限速闸、记请求审计,读不带令牌(删除收听的请求在 Core 拼)")
        // 侧栏:ListenBrainz 不在实验室里,在身份区 Last.fm 下面的「关联平台」那一行里;积压时那一行行尾报橙(14 章决策 315、317)。
        let sidebar = code("lyrimuse/SettingsView.swift")
        let accounts = code("lyrimuse/AccountLinkingTab.swift")
        let linked = code("lyrimuse/Settings/LinkedPlatformsRow.swift")
        expectEqual(sourceHas(sidebar, ".tag(SettingsSidebarItem.account(.lastfm)) LinkedPlatformsRow(current: currentLinkedPlatform, rowTarget: linkedPlatformTarget) { selection = .account($0) }")
                    && sourceHas(accounts, "case .stateRelay: return true case .listenBrainz, .lastfm, .discord, .bark: return false")
                    && sourceHas(accounts, "static let linkedPlatforms: [AccountDestination] = [.listenBrainz, .discord]")
                    && sourceHas(accounts, "if config.isListenBrainzConfigured, lbSubmitting, lbBacklog > 0 {")
                    && sourceHas(linked, "LinkedPlatformSnapshot.current(config: config, lbInfo: lbStatus.info, lbBacklog: lbStatus.backlog, lbSubmitting: features.listenBrainzSubmit, lbHints: lbServices.hints, lbSync: ListenSyncService.lastfmToListenBrainzAutoProblem)"), true,
                    "侧栏: ListenBrainz 在身份区「关联平台」里、不在实验室里,待重发积压报橙")
        // 最近记录行对齐 Last.fm(12 章决策 130):点开、悬停、右键、连播折组、相对时间,两页同一份小件。
        let lbSection = code("lyrimuse/ListenBrainzStatsSection.swift")
        let lbRow = sourceBody("private func row(_ entry: Entry,", in: lbSection)
        expectEqual(sourceHas(lbRow, "let open: (() -> Void)? = stats.trackPageURL(t).map { url in { ExternalOpener.open(url) } }")
                    && sourceHas(lbRow, ".onTapGesture { open?() }")
                    && sourceHas(lbRow, ".rowHoverHighlight()")
                    && sourceHas(lbRow, ".trackAppLinksMenu(stats.trackAppLinks(artist: t.artist, title: t.title), title: t.title, artist: t.artist, album: t.album,")
                    && sourceHas(lbRow, ".padding(.leading, indented ? 14 + Self.coverSize : 14)"), true,
                    "ListenBrainz 最近记录: 行点开录音页、悬停高亮、右键进 App,明细行缩进一个封面宽")
        let groups = sourceBody("private func recentGroups(", in: lbSection)
        expectEqual(sourceHas(groups, "ordinalMemo.result(") && sourceHas(groups, "hidden: rows.map { $0.id == absorbed })")
                    && sourceHas(groups, "result.groups.map {") && sourceHas(groups, "let absorbed = stats.recentPage == 1 ? stats.liveAbsorbedRecentID : nil")
                    && sourceHas(lbSection, "RecentRowNameColumn(shown: ScrobbleRewriteDisplay.display(artist: track.artist, title: track.title), repeatCount: repeatCount, expanded: expanded, onToggle: onToggleRun, onOpen: onOpen)")
                    && sourceHas(lbSection, "Text(LastfmStatsSection.relative(date))")
                    && sourceHas(lbSection, "RecentTrailingWidthProbe(times: LastfmStatsSection.relativeSamples(), extra: AnyView(ListenBrainzPlayingLabel()))")
                    && !sourceHas(lbSection, "RelativeDayFormat.timeFormatter"), true,
                    "ListenBrainz 最近记录: 连播折组和第几次经 RecentListMemo,剔掉本机这一次;「×N」、相对时间、尾格量宽同 Last.fm")
        let lfSection = code("lyrimuse/LastfmStatsSection.swift")
        expectEqual(sourceHas(sourceBody("private var recentRuns: [RecentRun]", in: lfSection), "result.groups.map {")
                    && sourceHas(lfSection, "RecentRepeatBadge(count: repeatCount, expanded: expanded) { onToggle?() }")
                    && sourceCount(lfSection, ".trackAppLinksMenu(stats.trackAppLinks(") == 2
                    && !sourceHas(lfSection, "private func repeatBadge("), true,
                    "最近记录共用件: Last.fm 页的分组、「×N」、历史行和实时行的右键菜单跟 ListenBrainz 页同一份")
        // 最近记录卡收起、翻页器输页码(同 Last.fm 那张)。
        let lbCard = sourceBody("private var recentCard: some View {", in: lbSection)
        expectEqual(sourceHas(lbSection, #"@AppStorage("np:listenBrainzRecentCollapsed") private var recentCollapsed = false"#)
                    && sourceHas(lbCard, #"LastfmStatsSection.collapsibleHeader(icon: "clock", title: L10n.t("最近收听"),\#ncollapsed: $recentCollapsed, fixedTitle: true) {"#)
                    && sourceHas(lbCard, "if !recentCollapsed {\nCardDivider()\nrecentContent\n}")
                    && sourceHas(lbSection, ".modifier(AppLinksOnScreen(stats: stats, surface: .recent, visible: windowVisible && !recentCollapsed))"), true,
                    "ListenBrainz 最近记录: 卡头点着收起,收起时不挂列表、不登记右键链接")
        let lbPager = sourceBody("private var pager: some View {", in: lbSection)
        let lbSubmit = sourceBody("private func submitPageInput() {", in: lbSection)
        expectEqual(sourceHas(lbPager, "TextField(\"\", text: $pageInput)") && sourceHas(lbPager, ".onSubmit { submitPageInput() }")
                    && sourceHas(lbSubmit, "let target = max(1, min(raw, max(stats.recentTotalPages, 1)))")
                    && sourceHas(lbSubmit, "stats.goToPage(target)\nif !stats.recentPaging { pageInput = \"\\(stats.recentPage)\" }")
                    && sourceHas(lbCard, ".onChange(of: stats.recentPage) { _, page in pageInput = \"\\(page)\" }"), true,
                    "ListenBrainz 翻页器: 页码可输入,越界夹住,没翻成时框里回到实际那页")
        let lbServiceCode = code("lyrimuse/Settings/ListenBrainzStatsService.swift")
        let goTo = sourceBody("func goToPage(_ page: Int) {", in: lbServiceCode)
        expectEqual(sourceHas(goTo, "let (query, assumedTs) = resolvedQuery(for: page)")
                    && sourceHas(sourceBody("private func resolvedQuery(for page: Int)", in: lbServiceCode),
                                 "guard direct == .unknown, let times = history.listenTimesNewestFirst() else { return (direct, nil) }\nlet estimated = cursor.estimatedQuery(for: page, timesNewestFirst: times)")
                    && sourceHas(goTo, "let reachable = (1..<page).last { cursor.query(for: $0) != .unknown } ?? 1")
                    && sourceHas(sourceBody("private func storePage(", in: lbServiceCode), "if let assumed { cursor.assume(page: page, maxTs: assumed) }")
                    && sourceHas(sourceBody("func listenTimesNewestFirst() -> [Int64]? {", in: code("lyrimuse/Settings/ListenBrainzHistorySync.swift")),
                                 "guard detailReady, debugPreview == nil, merged.hasPlays, merged.count > 0 else { return nil }"), true,
                    "ListenBrainz 跳页: 前一页没取过时按本机收听历史估 max_ts,估不出时翻到能翻到的最远一页")
        let playingRow = sourceBody("private struct ListenBrainzPlayingRow: View {", in: lbSection)
        expectEqual(sourceHas(playingRow, "RecentLivePlay.kind(rowTitle: track.title, localTitle: playback.title,")
                    && sourceHas(playingRow, "localPlaying: playback.isPlayingNow && !playback.isAdBreak && !playback.isSpokenAudio)")
                    && sourceHas(playingRow, "case .local: return stats.nowPlayingCount")
                    && sourceHas(playingRow, "case .remote: return stats.remotePlayingOrdinal(artist: track.artist, title: track.title)")
                    && sourceHas(playingRow, "if kind == .staleLocal {\nColor.clear.frame(height: 0)")
                    && sourceHas(playingRow, "love.toggle()") && sourceHas(playingRow, ".onAppear { love.retain() }")
                    && sourceHas(playingRow, ".onDisappear { stats.liveAbsorbedRecentID = nil }")
                    && sourceHas(playingRow, #"L10n.t("ListenBrainz 已确认收到这次播放") : L10n.t("在其他设备上播放，ListenBrainz 已收到")"#)
                    && sourceHas(playingRow, ".trackAppLinksMenu(stats.trackAppLinks(artist: track.artist, title: track.title),"), true,
                    "ListenBrainz 正在播放那一行: 本机在放时带当前这一首的心和次数,别的设备按行自己算,本机停着不显示;悬停说来源、右键进 App")
        let lbService = code("lyrimuse/Settings/ListenBrainzStatsService.swift")
        let lfService = code("lyrimuse/Settings/LastfmStatsService.swift")
        let refresh = sourceBody("func refreshAppLinks() {", in: lbService)
        expectEqual(sourceHas(refresh, "guard appLinksOnScreen else { return }") && sourceHas(refresh, "guard inputs != appLinksInputs else { return }")
                    && sourceHas(refresh, "let out = ChartAppLinksResolver.resolve(rows)")
                    && sourceHas(lfService, "let out = ChartAppLinksResolver.resolve(rows)")
                    && !sourceBytes(lbService, contain: "EnrichCacheReader.chartAppLinks(") && !sourceBytes(lfService, contain: "EnrichCacheReader.chartAppLinks(")
                    && sourceHas(lbSection, ".modifier(AppLinksOnScreen(stats: stats, surface: .recent, visible: windowVisible && !recentCollapsed))")
                    && sourceHas(lbSection, ".modifier(AppLinksOnScreen(stats: stats, surface: .chart, visible: windowVisible))")
                    && sourceHas(lbSection, ".onDisappear { stats.setAppLinksOnScreen(false, surface: surface) }")
                    && sourceHas(lbService, "if onScreen { appLinksSurfaces.insert(surface) } else { appLinksSurfaces.remove(surface) }"), true,
                    "右键链接: 两个服务同一份查法,ListenBrainz 那份只在「统计」「榜单」段在屏上时算(各自登记,切段先后不影响)、输入没变不重算")
        // 连不上时整条队列退避:读统计、收听历史、喜欢、导出下载都经 send / download,两处失败都记进闸,停着时不报成限速。
        let flatService = service.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        expectEqual(flatService.components(separatedBy: "error: error) await noteTransportFailure(error, limiter: limiter) return .failure(.transport)").count - 1 == 2
                    && flatService.components(separatedBy: "else { return .failure(await limiter.isUnreachable() ? .transport : .rateLimited) }").count - 1 == 2
                    && sourceHas(code("LyrimuseCore/Networking/ListenBrainzRateLimiter.swift"),
                                 "guard LastfmRequestGate.isTransportFailure(error) else { return nil } return gate.noteTransportFailure(now: Date())")
                    && sourceHas(service, #"logger.notice("listenbrainz unreachable (repeated"#), true,
                    "连不上(契约): 请求和下载没拿到回包都记进限速闸(取消不算),开始退避记一行日志,停着时报连不上")
        // 最近记录一条都没有且读失败 / 还没取到:同 Last.fm 那张卡的失败行和空状态(12 章决策 157)。
        let recentContent = sourceBody("@ViewBuilder private var recentContent: some View {", in: lbSection)
        expectEqual(sourceHas(recentContent, "} else if stats.baselineFailed {\nLastfmStatsSection.retryRow { stats.refreshBaseline(force: true) }")
                    && sourceHas(recentContent, "} else {\nLastfmStatsSection.placeholderRow(L10n.t(\"暂无收听记录\"))\n}")
                    && !sourceHas(recentContent, "Color.clear"), true,
                    "最近记录(契约): 空列表且读失败时用 Last.fm 的「加载失败 · 重试」,没取到数时给占位,不留空白")
        // 统计卡一个数都没取到:同 Last.fm 那张卡的「加载失败 · 重试」,不提最近记录。
        let lbStatsCard = sourceBody("if stats.baselineFailed, stats.overview == nil, stats.rateLimitedUntil == nil, !stats.refreshing {", in: lbSection)
        expectEqual(sourceHas(lbStatsCard, "CardDivider()\nLastfmStatsSection.retryRow { stats.refreshBaseline(force: true) }")
                    && !sourceHas(lbSection, "L10n.t(\"未能获取最近记录\")"), true,
                    "统计卡(契约): 取数失败用 Last.fm 的失败行,不说「未能获取最近记录」")
        // Spotify 记录两次:两颗按钮留哪一边,同 Last.fm 那条(12 章决策 129)。
        let monitor = code("lyrimuse/Settings/ListenBrainzServicesMonitor.swift")
        let hintRow = sourceBody("struct ListenBrainzServicesHintRow: View {", in: monitor)
        expectEqual(sourceHas(hintRow, #"Button(L10n.t("排除 Spotify")) {"#)
                    && sourceHas(hintRow, #"Button(L10n.t("仅由 Lyrimuse 提交…")) { openMusicServices() }"#)
                    && sourceHas(hintRow, "ListenBrainzServicesMonitor.shared.recheckWhenBack() ExternalOpener.open(ListenBrainzLinks.musicServicesPage)"), true,
                    "重复提示(契约): Spotify 那一条两颗按钮,去网站的那颗点了 10 分钟内回来重查")
        // Dock 菜单:连着 ListenBrainz 时在 Last.fm 下面多一条,去 ListenBrainz 页;Last.fm 那条照旧常驻。
        let dock = code("lyrimuse/MenuBar/DockMenu.swift")
        expectEqual(sourceHas(dock, #"menu.addItem(item("Last.fm", image: lastfmBadgeImage, selector: #selector(openLastfm))) if Self.listsListenBrainz(config: .shared) { menu.addItem(item("ListenBrainz", image: listenBrainzBadgeImage, selector: #selector(openListenBrainz))) } return menu"#)
                    && sourceHas(dock, "static func listsListenBrainz(config: ConfigStore) -> Bool { config.isListenBrainzConfigured }")
                    && sourceHas(dock, "@objc private func openListenBrainz() { AppActions.shared.requestSettings(.account(.listenBrainz))"), true,
                    "Dock 菜单(契约): 连着 ListenBrainz 才在 Last.fm 下面多一条,点了去 ListenBrainz 页")
        // 先后:歌词窗口、歌词管理、设置,再是两个平台,跟菜单栏右键菜单前三条一致。
        let dockItems = [#"L10n.t("歌词窗口…")"#, #"L10n.t("歌词管理…")"#, #"L10n.t("设置…")"#, #"item("Last.fm""#, #"item("ListenBrainz""#]
            .compactMap { dock.range(of: $0)?.lowerBound }
        expectEqual(dockItems.count == 5 && dockItems == dockItems.sorted(), true, "Dock 菜单(契约): 歌词窗口、歌词管理、设置、Last.fm、ListenBrainz")
        // 品牌图是按原图尺寸载进来的,菜单照图自己的尺寸画:进菜单前都拷一份定成 16pt。菜单里别处直接给图的只有自带尺寸的主题色块和 SF Symbol。
        expectEqual(sourceHas(dock, "let size = NSSize(width: Self.brandIconSize, height: Self.brandIconSize) let icon = NSImage(size: size, flipped: false) {")
                    && sourceHas(dock, "yRadius: rect.width * 0.22).addClip() image.draw(in: rect) return true } return makeItem(title, image: icon, selector: selector)")
                    && dock.contains("private static let brandIconSize: CGFloat = 16")
                    && dock.components(separatedBy: "enuItem.image = ").count == 2, true, "Dock 菜单(契约): 品牌图标定成 16pt、裁掉白角")
        // macOS 27 的菜单默认不画图标:两个右键菜单每一项都要声明,「歌词偏移」那一行自己带图标。
        let statusMenu = code("lyrimuse/MenuBar/MenuBarStatusMenu.swift")
        expectEqual(sourceHas(dock, "menuItem.image = image menuItem.showImageAlways()")
                    && sourceHas(statusMenu, "item.image = NSImage.symbol(named: symbol, pointSize: 14, weight: .regular) item.showImageAlways()")
                    && statusMenu.components(separatedBy: ".image = ").count == 2
                    && code("lyrimuse/MenuBar/MenuItemImageVisibility.swift").contains("#available(macOS 27.0, *)"), true,
                    "右键菜单(契约): 每一项都声明显示图标")
        // 悬浮歌词的 ⚙ 菜单、歌词管理列表的右键菜单同样每一项都声明;⚙ 菜单另外给主题那几项换成色条。
        let gearMenu = code("lyrimuse/UI/OverlayQuickSettingsMenu.swift")
        let songTable = code("lyrimuse/LyricsManager/LyricsManagerSongTable.swift")
        expectEqual(sourceHas(gearMenu, "item.image = .menuIcon(symbol) item.showImageAlways() return item")
                    && gearMenu.components(separatedBy: "NSMenuItem(").count == 3 && gearMenu.components(separatedBy: "item.view = view").count == 2
                    && sourceHas(gearMenu, "let item = makeItem(theme.name, symbol: \"\", selector: #selector(applyColorTheme(_:))) item.representedObject = theme item.image = theme.swatchImage()")
                    && sourceHas(songTable, "item.image = .menuIcon(symbol) item.showImageAlways() return item")
                    && songTable.components(separatedBy: "NSMenuItem(").count == 2, true, "⚙ 菜单、歌词管理右键菜单(契约): 每一项都声明显示图标")
        // 全仓自己建的菜单项只有这几处,新加的要一起声明。
        let menuItemFiles = appCodeFiles.filter { $0.label.hasPrefix("lyrimuse/") && sourceBytes($0.text, contain: "NSMenuItem(title:") }
        expectEqual(menuItemFiles.map { ($0.label as NSString).lastPathComponent }.sorted(), ["DockMenu.swift", "LyricsManagerSongTable.swift", "MenuBarStatusMenu.swift", "OverlayQuickSettingsMenu.swift"],
                    "菜单图标(契约): 自己建菜单项的只有这四个文件")
        expectEqual(menuItemFiles.filter { !strippingCommentLines($0.text).contains(".showImageAlways()") }.map(\.label), [], "菜单图标(契约): 自己建的菜单项都声明显示图标")
        // 同一个菜单里要么每项都有图标、要么都没有:⚙ 菜单不配图标的只有取值那两个子菜单和换成色条的主题;右键菜单的图标名是必填参数。
        let withoutIcon = ["private func chineseVariantMenu(_ settings: AppSettings) -> NSMenu {", "private func placementMenu(_ settings: AppSettings) -> NSMenu {",
                           "private func colorThemeItem(_ theme: ColorTheme, checked: Bool) -> NSMenuItem {"]
            .map { sourceBody($0, in: gearMenu).components(separatedBy: "symbol: \"\"").count - 1 }
        expectEqual(withoutIcon == [3, 3, 1] && gearMenu.components(separatedBy: "symbol: \"\"").count - 1 == 7, true, "⚙ 菜单(契约): 除了取值的子菜单,每一项都有图标")
        // 两个菜单、菜单栏右键菜单用到的图标都画得出来、有尺寸。
        let symbolSource = [gearMenu, statusMenu, dock, sourceBody("private func listMenu(_ keys: Set<String>) -> [LyricsManagerListMenuItem] {", in: code("lyrimuse/LyricsManager/LyricsManagerView.swift")),
                            sourceBody("private func singleItemMenu(_ summary: EnrichCacheStore.Summary) -> [LyricsManagerListMenuItem] {", in: code("lyrimuse/LyricsManager/LyricsManagerView.swift")),
                            sourceBody("private func multiItemMenu(_ keys: [String]) -> [LyricsManagerListMenuItem] {", in: code("lyrimuse/LyricsManager/LyricsManagerView.swift"))].joined(separator: "\n")
        let symbols = Set(symbolSource.matches(of: #/(?:symbol|icon): "([a-z0-9.]+)"/#).map { String($0.output.1) })
        expectEqual(symbols.isSuperset(of: ["timer", "textformat.size", "magnifyingglass", "pianokeys", "trash", "checklist"]) && symbols.count > 20, true, "菜单图标: 认得出各菜单用的图标")
        expectEqual(symbols.filter { name in
            guard let size = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.size else { return true }
            return size.width < 4 || size.height < 4 || size.width > 40 || size.height > 40
        }.sorted(), [], "菜单图标: 每个名字都画得出图、有尺寸")
        // 自己画的那两行(偏移、字号)带图标,按有没有勾选列摆;textformat 一族钉成拉丁样式,不然中日韩系统上画成汉字、列宽跟着变。
        expectEqual(sourceHas(gearMenu, "let column: MenuStepperRowView.IconColumn = menu.items.contains { $0.state == .on } ? .quickSettingsChecked : .quickSettings")
                    && sourceHas(gearMenu, "[stepperItem(offsetRow(column)), stepperItem(fontSizeRow(column)), .separator()].enumerated() { menu.insertItem(item, at: index) }")
                    && sourceHas(gearMenu, "iconView.centerXAnchor.constraint(equalTo: leadingAnchor, constant: column.iconCenter)")
                    && sourceHas(gearMenu, "titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: column.titleInset)")
                    && sourceHas(gearMenu, "title: L10n.t(\"歌词偏移\"), icon: \"timer\", column: column,") && sourceHas(gearMenu, "title: L10n.t(\"字号\"), icon: \"textformat.size\", column: column,")
                    && code("lyrimuse/MenuBar/MenuItemImageVisibility.swift").contains(#"name.hasPrefix("textformat") ? image.withLocale(Locale(identifier: "en")) : image"#), true,
                    "⚙ 菜单(契约): 偏移、字号两行的图标和标题跟别的项对齐")
        // SwiftUI 菜单里配了图标的也要声明,不然只出字。
        expectEqual(sourceHas(code("lyrimuse/LyricsManager/LyricsManagerView.swift"), "libraryMenu.labelStyle(.titleAndIcon)")
                    && sourceHas(code("lyrimuse/LyricsManager/LyricsSearchSheet.swift"), #"Label(L10n.t("导入文件…"), systemImage: "square.and.arrow.down").labelStyle(.titleAndIcon)"#), true,
                    "「⋯」菜单(契约): 歌词库和搜索歌词的「⋯」显示配好的图标")
        // 详情页那颗「⋯」:声明图标和文字一起画,每一项都带图标,跟列表右键菜单同名的动作用同一枚。
        let managerView = code("lyrimuse/LyricsManager/LyricsManagerView.swift")
        let detailMore = sourceBody("private func detailMoreMenu(_ summary: EnrichCacheStore.Summary) -> some View", in: managerView)
        expectEqual(sourceHas(managerView, "detailMoreMenu(summary).labelStyle(.titleAndIcon)"), true, "详情页「⋯」(契约): 声明图标和文字都要")
        let detailIcons = detailMore.matches(of: #/Button\(L10n\.t\("([^"]+)"\), systemImage: "([a-z0-9.]+)"/#).map { (String($0.output.1), String($0.output.2)) }
        expectEqual(detailIcons.count == detailMore.components(separatedBy: "Button(").count - 1 && detailIcons.count == 10
                    && !detailMore.contains(" Menu(") && !detailMore.contains(" Menu {") && !detailMore.contains("Picker(") && !detailMore.contains("Toggle("), true, "详情页「⋯」(契约): 每一项都带图标")
        let listMenuCode = sourceBody("private func singleItemMenu(_ summary: EnrichCacheStore.Summary) -> [LyricsManagerListMenuItem] {", in: managerView)
        let listIcons = Dictionary(listMenuCode.matches(of: #/L10n\.t\("([^"]+)"\), symbol: "([a-z0-9.]+)"/#).map { (String($0.output.1), String($0.output.2)) }, uniquingKeysWith: { first, _ in first })
        let shared = detailIcons.filter { listIcons[$0.0] != nil }
        expectEqual(shared.count == 6 && shared.allSatisfy { listIcons[$0.0] == $0.1 }, true, "详情页「⋯」(契约): 跟右键菜单同名的动作同一枚图标")
        expectEqual(detailIcons.map(\.1).filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }, [], "详情页「⋯」: 每个图标名都画得出图")
        // 「锁定位置」是桌面悬浮歌词的,紧跟它那一条。
        let quickItems = [#"L10n.t("显示桌面悬浮歌词")"#, #"L10n.t("锁定位置")"#, #"L10n.t("显示灵动岛歌词")"#].compactMap { statusMenu.range(of: $0)?.lowerBound }
        expectEqual(quickItems.count == 3 && quickItems == quickItems.sorted(), true, "右键菜单(契约): 锁定位置紧跟显示桌面悬浮歌词")
        // 待补交的收听:两颗连接按钮,窄到放不下退成一颗「连接账号…」进 Last.fm 页。
        let recentPanel = code("lyrimuse/UI/RecentListensPanel.swift")
        let pendingHeader = sourceBody("private var header: some View {", in: sourceBody("struct PendingListensPanel: View {", in: recentPanel))
        expectEqual(sourceHas(pendingHeader, #"ViewThatFits(in: .horizontal) { HStack(spacing: 6) { connectButton(L10n.t("连接 Last.fm…"), to: .lastfm) connectButton(L10n.t("连接 ListenBrainz…"), to: .listenBrainz) } connectButton(L10n.t("连接账号…"), to: .lastfm) connectIconButton }"#)
                    && sourceHas(recentPanel, "AppActions.shared.requestSettings(.account(destination))"), true,
                    "待补交(契约): 卡头两颗连接按钮,放不下退成一颗进 Last.fm 页,再窄只留图标")
        // 统计来源:在设置「歌词窗口」页「全部设置」抽屉「内容」组的末尾,只在两个账号都连着时;两个账号页的「规则」段、「歌词窗口 [打开]」那张卡、工具栏「内容」浮层都不放(12 章决策 169、211)。
        let accountsTab = code("lyrimuse/AccountLinkingTab.swift")
        let settingsView = code("lyrimuse/SettingsView.swift")
        expectEqual(sourceHas(accountsTab, "if lastfmSection == .settings { lastfmScrobbleSettingsCard }")
                    && sourceHas(lbSection, "case .settings: EmptyView()")
                    && !sourceHas(accountsTab, "ListeningStatsSource")
                    && sourceHas(settingsView, #"SettingsRow(icon: "macwindow", title: L10n.t("歌词窗口")) {"#)
                    && !sourceHas(settingsView, ".buttonBorderShape(.capsule) } ListeningStatsSourceRow() }")
                    && sourceHas(settingsView, #"SettingsGroupCard(title: L10n.t("内容")) { SettingsRowGroupStack { lyricsWindowContentRows ListeningStatsSourceRow() } }"#)
                    && sourceHas(settingsView, #"SettingsPopoverShell(title: L10n.t("内容"), width: 440) { VStack(spacing: 0) { lyricsWindowContentRows } }"#)
                    && sourceHas(lbSection, "if hub.bothConnected { SettingsRowGroup { SettingsRow(icon: \"chart.bar.xaxis\", title: L10n.t(\"统计来源\"),")
                    && sourceHas(lbSection, "SettingsGlassTabPicker(selection: $settings.listeningStatsSource,"), true,
                    "统计来源(契约): 在歌词窗口页抽屉「内容」组、两个账号都连着才有,账号页规则段和工具栏浮层不放")
        // 引擎写的待重发队列文件名、入队时刻字段跟 App 读的一样。
        let engine = root.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lyrimuse-engine")
        func engineCode(_ name: String) -> String { (try? String(contentsOf: engine.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        expectEqual(sourceBytes(engineCode("main.go"), contain: "clientName+\"-lb-retry.json\"")
                    && ListenBrainzRetryQueue.fileName == "lyrimuse-lb-retry.json"
                    && sourceBytes(engineCode("lbretry.go"), contain: "`json:\"queued_at\"`"), true,
                    "积压: 引擎写的队列文件名、入队时刻字段跟 App 读的一样")
    }
}
