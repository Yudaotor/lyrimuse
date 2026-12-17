import Foundation
import LyrimuseCore

// ListenBrainz 榜单与足迹:各档对应的 range、统计回包解析(含 204 和 1000 封顶)、名次升降、「统计更新于」之外的落后提示、
// 重取判据、歌手地区(artist-map)、实体页地址、收听时段的自然月 / 年范围;以及足迹数据从哪来、右键切换统计来源、
// 共用展示面(网页歌词、歌词窗口「你的常听」、窄窗停播页、灵动岛「收听统计」键)只经数据源读的接线契约。见 12 章决策 128。

private typealias S = ListenBrainzStats

/// 公开账号(`mr_monkey` / `rob`)实测回包裁出来的。
private let artistsWeekFixture = #"""
{"payload":{"artists":[{"artist_mbid":"42689657-cbec-4f66-a9ed-80f939ea23ed","artist_name":"Morphine","listen_count":16},
{"artist_mbid":null,"artist_name":"Saint Howl","listen_count":5},{"artist_name":"","listen_count":3}],"count":3,"from_ts":1795392000,
"last_updated":1796689351,"offset":0,"range":"week","source":"spark","to_ts":1795996800,"total_artist_count":31,"user_id":"mr_monkey"}}
"""#

private let releaseGroupsFixture = #"""
{"payload":{"count":2,"from_ts":1796083200,"last_updated":1796686589,"offset":0,"range":"this_month","release_groups":[
{"artist_mbids":["42689657-cbec-4f66-a9ed-80f939ea23ed"],"artist_name":"Morphine","caa_id":14670890955,
 "caa_release_mbid":"c6f2297e-4083-439e-b141-f947de988576","listen_count":18,"release_group_mbid":"c27c4bc3-98da-33ea-ad7a-5a765ccf9580",
 "release_group_name":"Cure for Pain"},
{"artist_mbids":[],"artist_name":"Path Of Doom Radio","artists":null,"caa_id":null,"caa_release_mbid":null,"listen_count":11,
 "release_group_mbid":null,"release_group_name":"STOP WAR IN UKRAINE! (open charity compilation / 500)"}],
"source":"spark","to_ts":1798761600,"total_release_group_count":85,"user_id":"mr_monkey"}}
"""#

private let recordingsAllTimeFixture = #"""
{"payload":{"count":1,"from_ts":1009843200,"last_updated":1790515522,"offset":0,"range":"all_time","recordings":[
{"artist_mbids":["3fa17b15-b8d1-46c4-a0e3-6e0f2a064a1d"],"artist_name":"TM Juke","caa_id":3246868285,
 "caa_release_mbid":"d3654b5e-160f-4a96-bacf-aea5242a2df0","listen_count":243,"recording_mbid":"586a6fc2-804e-4e60-a115-217d8ae9e90d",
 "release_mbid":"d3654b5e-160f-4a96-bacf-aea5242a2df0","release_name":"Maps From the Wilderness","track_name":"Just for a Day (Sunday)"}],
"source":"spark","to_ts":1790468020,"total_recording_count":33900,"user_id":"rob"}}
"""#

private let artistMapFixture = #"""
{"payload":{"artist_map":[{"artist_count":72,"artists":[{"artist_name":"Skinshape","listen_count":59},{"artist_name":"HENGE","listen_count":29},
{"artist_name":"Massive Hassle","listen_count":23}],"country":"GBR","listen_count":334},
{"artist_count":133,"artists":[{"artist_name":"Elder","listen_count":35},{"artist_name":"Morphine","listen_count":159},
{"artist_name":"All Them Witches","listen_count":29}],"country":"USA","listen_count":671},
{"artist_count":1,"artists":[],"country":"FRA","listen_count":0}],
"from_ts":1767225600,"last_updated":1789530634,"range":"this_year","to_ts":1798761600,"user_id":"mr_monkey"}}
"""#

@MainActor
func runListenBrainzChartsTests() {
    print("\n== ListenBrainz 榜单与足迹 ==")
    runListenBrainzChartBuildChecks()
    runListenBrainzLocalChartsChecks()

    // ---- 各档对应的 range ----
    do {
        expectEqual(["7day", "1month", "12month", "overall", "bogus"].map { S.range(forPeriod: $0)?.rawValue },
                    ["this_week", "this_month", "this_year", "all_time", nil], "范围: 四档对应自然周、月、年、全部,认不出的没有")
        expectEqual(S.Range.allCases.map { $0.previous?.rawValue }, ["week", "month", "year", nil, nil, nil, nil],
                    "范围: 当期档的上一期是上一个完整周期,「全部」和上一期档自己没有")
        expectEqual(ListeningHours.Span.allCases.map { S.range(forSpan: $0).rawValue }, ["this_month", "this_year", "all_time"],
                    "范围: 歌手地区三档")
        expectEqual(["artists", "albums", "tracks", "x"].map { S.Entity(chartKind: $0)?.rawValue },
                    ["artists", "release-groups", "recordings", nil], "范围: 榜单种类对应接口")
        let url = S.chartURL(root: "https://api.listenbrainz.org/", user: "a b", entity: .releaseGroups, range: .thisMonth, count: 500)
        expectEqual(url?.absoluteString, "https://api.listenbrainz.org/1/stats/user/a%20b/release-groups?range=this_month&count=100&offset=0",
                    "地址: 根地址规整、用户名转义、条数夹到 100")
        expectEqual(S.artistMapURL(root: "", user: "u", range: .allTime)?.absoluteString,
                    "https://api.listenbrainz.org/1/stats/user/u/artist-map?range=all_time", "地址: artist-map")
        expectEqual(S.chartURL(root: "", user: " ", entity: .artists, range: .thisWeek, count: 1) == nil, true, "地址: 空用户名不拼")
    }

    // ---- 回包解析 ----
    do {
        guard case .ready(let artists)? = S.parseChart(Data(artistsWeekFixture.utf8), status: 200, entity: .artists) else {
            expectEqual(false, true, "解析: 歌手榜")
            return
        }
        expectEqual(artists.rows.map(\.name), ["Morphine", "Saint Howl"], "解析: 歌手榜,没名字的行不要")
        expectEqual(artists.rows.map(\.artist), ["", ""], "解析: 歌手榜没有署名")
        expectEqual(artists.rows.map(\.mbid), ["42689657-cbec-4f66-a9ed-80f939ea23ed", nil], "解析: 歌手 MBID,null 当没有")
        expectEqual(artists.meta, S.Meta(lastUpdated: Date(timeIntervalSince1970: 1796689351), from: Date(timeIntervalSince1970: 1795392000),
                                         to: Date(timeIntervalSince1970: 1795996800), total: 31), "解析: 算出来的时刻、范围、总数")
        expectEqual(artists.listens, 21, "解析: 这一档取回来的收听合计")
        guard case .ready(let albums)? = S.parseChart(Data(releaseGroupsFixture.utf8), status: 200, entity: .releaseGroups) else {
            expectEqual(false, true, "解析: 专辑榜")
            return
        }
        expectEqual(albums.rows.first, S.Row(name: "Cure for Pain", artist: "Morphine", count: 18,
                                             mbid: "c27c4bc3-98da-33ea-ad7a-5a765ccf9580",
                                             caaReleaseMBID: "c6f2297e-4083-439e-b141-f947de988576",
                                             artistMBIDs: ["42689657-cbec-4f66-a9ed-80f939ea23ed"]), "解析: 专辑组的名字、署名、MBID、封面发行")
        expectEqual(albums.rows.last?.mbid == nil && albums.rows.last?.caaReleaseMBID == nil, true, "解析: 没映射上的专辑组")
        guard case .ready(let tracks)? = S.parseChart(Data(recordingsAllTimeFixture.utf8), status: 200, entity: .recordings) else {
            expectEqual(false, true, "解析: 歌曲榜")
            return
        }
        expectEqual(tracks.meta.total, 1000, "解析: 歌曲榜「全部」只算前 1000 首,总数封顶")
        expectEqual(S.parseChart(Data(releaseGroupsFixture.utf8), status: 200, entity: .releaseGroups).flatMap {
            if case .ready(let c) = $0 { return c.meta.total } else { return nil }
        }, 85, "解析: 当期档的总数不封顶")
        expectEqual(tracks.rows.first?.name == "Just for a Day (Sunday)" && tracks.rows.first?.artist == "TM Juke", true, "解析: 歌曲名和署名")
        expectEqual(S.parseChart(Data(), status: 204, entity: .artists), .computing, "解析: 204 = 还在算")
        expectEqual(S.parseChart(Data(), status: 200, entity: .artists), .computing, "解析: 空正文当还在算")
        expectEqual(S.parseChart(Data(#"{"payload":{}}"#.utf8), status: 200, entity: .artists) == nil
                    && S.parseChart(Data("nope".utf8), status: 200, entity: .artists) == nil, true, "解析: 认不出的形状")
        expectEqual(S.parseChart(Data(artistsWeekFixture.utf8), status: 200, entity: .recordings) == nil, true, "解析: 种类对不上的回包不认")
    }

    // ---- 名次升降 ----
    do {
        let cur = [S.Row(name: "A", artist: "", count: 9, mbid: "00000000-0000-0000-0000-00000000000a"),
                   S.Row(name: "b", artist: "X", count: 8), S.Row(name: "New", artist: "", count: 7)]
        let prev = [S.Row(name: "B", artist: "x", count: 5), S.Row(name: "renamed", artist: "", count: 4, mbid: "00000000-0000-0000-0000-00000000000A")]
        expectEqual(S.previousRanks(current: cur, previous: prev), [2, 1, 0],
                    "名次: MBID 对齐(换了写法也认),没 MBID 按署名 + 名称不分大小写,上一期没有的是 0")
        expectEqual(S.previousRanks(current: cur, previous: nil), [nil, nil, nil], "名次: 没有上一期(全部、还在算)时不画升降")
        let entries = ListeningChartMovementProbe.movements(S.previousRanks(current: cur, previous: prev))
        expectEqual(entries, ["▲1", "▼1", "新"], "名次: 交给 ChartMovement 后的样子")
    }

    // ---- 落后提示、重取 ----
    do {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
        expectEqual([S.lagging(range: .thisWeek, lastUpdated: ago(1), now: now), S.lagging(range: .thisWeek, lastUpdated: ago(3.1), now: now),
                     S.lagging(range: .allTime, lastUpdated: ago(6), now: now), S.lagging(range: .allTime, lastUpdated: ago(44), now: now),
                     S.lagging(range: .thisMonth, lastUpdated: nil, now: now)],
                    [false, true, false, true, false],
                    "落后: 当期档晚一天正常、超过 3 天才提;「全部」超过 7 天才提;不知道什么时候算的不提")
        expectEqual(S.needsRefetch(fetchedAt: nil, lastUpdated: nil, now: now), true, "重取: 没取过")
        expectEqual(S.needsRefetch(fetchedAt: now.addingTimeInterval(-600), lastUpdated: ago(30), now: now), false, "重取: 15 分钟内不重取")
        expectEqual(S.needsRefetch(fetchedAt: now.addingTimeInterval(-3600), lastUpdated: now.addingTimeInterval(-2 * 3600), now: now), false,
                    "重取: 手上那份算出来不到 6 小时不重取")
        expectEqual(S.needsRefetch(fetchedAt: now.addingTimeInterval(-3600), lastUpdated: now.addingTimeInterval(-7 * 3600), now: now), true,
                    "重取: 算出来超过 6 小时、上次取过 15 分钟以上就重取")
        expectEqual(S.needsRefetch(fetchedAt: now.addingTimeInterval(-3600), lastUpdated: nil, now: now), true,
                    "重取: 上次是 204(没有算出来的时刻)只看 15 分钟")
        expectEqual(S.needsRefetch(fetchedAt: now.addingTimeInterval(3600), lastUpdated: nil, now: now), true, "重取: 时钟回拨(落在未来)当过期")
    }

    // ---- 歌手地区 ----
    do {
        guard case .ready(let r)? = S.parseArtistMap(Data(artistMapFixture.utf8), status: 200, namesPerRegion: 2) else {
            expectEqual(false, true, "地区: 解析")
            return
        }
        expectEqual(r.period.regions.map(\.code), ["USA", "GBR"], "地区: 按收听数从多到少,0 次的不要")
        expectEqual(r.period.regions.first?.artists, ["Morphine", "Elder"], "地区: 每个地区列收听最多的几位")
        expectEqual(r.period.covered, 1005, "地区: 合计")
        expectEqual(r.period.pending + r.period.unresolved + r.period.topArtists, 0, "地区: ListenBrainz 没有「查询中」「未查到」和前 N 位")
        expectEqual(r.meta.lastUpdated, Date(timeIntervalSince1970: 1789530634), "地区: 算出来的时刻")
        expectEqual(Locale(identifier: "zh-Hans").localizedString(forRegionCode: "GBR")?.isEmpty == false, true, "地区: 三位国家码系统认得")
        expectEqual(S.parseArtistMap(Data(), status: 204), .computing, "地区: 204 = 还在算")
        let encoded = (try? JSONEncoder().encode(r.period)).flatMap { try? JSONDecoder().decode(ArtistRegions.Period.self, from: $0) }
        expectEqual(encoded, r.period, "地区: 能存盘再读回来(缓存用)")
    }

    // ---- 实体页 ----
    do {
        let id = "C27C4BC3-98DA-33EA-AD7A-5A765CCF9580"
        expectEqual([S.pageURL(entity: .artists, mbid: id), S.pageURL(entity: .releaseGroups, mbid: id),
                     S.pageURL(entity: .recordings, mbid: id)].map { $0?.absoluteString },
                    ["https://listenbrainz.org/artist/c27c4bc3-98da-33ea-ad7a-5a765ccf9580/",
                     "https://listenbrainz.org/album/c27c4bc3-98da-33ea-ad7a-5a765ccf9580/",
                     "https://musicbrainz.org/recording/c27c4bc3-98da-33ea-ad7a-5a765ccf9580"],
                    "实体页: 歌手、专辑组去 ListenBrainz,录音去 MusicBrainz")
        expectEqual(S.pageURL(entity: .artists, mbid: nil) == nil && S.pageURL(entity: .artists, mbid: "../x") == nil, true,
                    "实体页: 没有 MBID、不是 UUID 形状的不拼")
        func query(_ url: URL?) -> [String: String] {
            Dictionary(uniqueKeysWithValues: (url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? [])
                .map { ($0.name, $0.value ?? "") })
        }
        expectEqual(query(S.searchURL(entity: .recordings, name: " Shape of You ", artist: "Ed Sheeran")),
                    ["type": "recording", "method": "advanced",
                     "query": "recording:\"Shape of You\" AND (artist:\"Ed Sheeran\" OR artistname:\"Ed Sheeran\")"],
                    "实体页: 没有 MBID 的歌曲按歌名、歌手两个短语去 MusicBrainz 高级搜索,歌手连别名(artistname)一起比")
        expectEqual(query(S.searchURL(entity: .releaseGroups, name: "葉惠美", artist: "周杰倫")),
                    ["type": "release_group", "method": "advanced",
                     "query": "releasegroup:\"葉惠美\" AND (artist:\"周杰倫\" OR artistname:\"周杰倫\")"],
                    "实体页: 没有 MBID 的专辑按专辑组搜")
        expectEqual(query(S.searchURL(entity: .artists, name: "Khalil Fong", artist: "")), ["type": "artist", "query": "Khalil Fong"],
                    "实体页: 歌手走普通搜索(连别名一起搜)")
        expectEqual(query(S.searchURL(entity: .recordings, name: "Say \"Hi\" \\ +1", artist: "")),
                    ["type": "recording", "method": "advanced", "query": "recording:\"Say \\\"Hi\\\" \\\\ +1\""],
                    "实体页: 没有歌手只写歌名短语,引号、反斜杠转义")
        let plusQuery = S.searchURL(entity: .recordings, name: "C+ +1", artist: "").flatMap {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedQuery } ?? ""
        expectEqual(plusQuery.contains("C%2B%20%2B1") && !plusQuery.contains("+"), true,
                    "实体页: 加号编成 %2B(裸加号会被服务端当成空格)")
        expectEqual(S.searchURL(entity: .recordings, name: "  ", artist: "x") == nil
                    && S.pageOrSearchURL(entity: .artists, mbid: id, name: "x", artist: "")?.host == "listenbrainz.org"
                    && S.pageOrSearchURL(entity: .artists, mbid: nil, name: "x", artist: "")?.path == "/search", true,
                    "实体页: 名字是空的不搜;有 MBID 去实体页,没有才搜")
        // 收听行点开去哪:映射的录音 → 提交时带的录音 → ISRC 唯一命中的录音 → ISRC 页 → 搜索。
        let mapped = "76374c7b-113a-4f86-973a-3f9389337cf6", other = "11111111-2222-3333-4444-555555555555"
        func rec(_ mappedMBID: String?, _ submitted: String?, _ isrc: String?, known: [String: String] = [:]) -> String? {
            S.recordingPageURL(mappedMBID: mappedMBID, submittedMBID: submitted, isrc: isrc, title: "多远都要在一起", artist: "邓紫棋",
                               isrcRecording: { known[$0] })?.absoluteString
        }
        expectEqual([rec(mapped, other, "HKI111500001"), rec(nil, mapped, "HKI111500001", known: ["HKI111500001": other]),
                     rec(nil, nil, " hki111500001 ", known: ["HKI111500001": mapped]), rec(nil, nil, "HKI111500001"),
                     rec(nil, "not-a-uuid", "HKI111500001", known: ["HKI111500001": mapped])],
                    ["https://musicbrainz.org/recording/\(mapped)", "https://musicbrainz.org/recording/\(mapped)",
                     "https://musicbrainz.org/recording/\(mapped)", "https://musicbrainz.org/isrc/HKI111500001",
                     "https://musicbrainz.org/recording/\(mapped)"],
                    "收听行: 映射的录音、提交时带的录音、ISRC 唯一命中的录音依次往下,号没问过去 ISRC 页")
        expectEqual([rec(nil, nil, nil), rec(nil, nil, "HKI11150000X"), rec(nil, nil, "")].map { $0?.contains("/search?") },
                    [true, true, true], "收听行: 没有号、号不像 ISRC 的按名字搜")
        let mbFile = FileManager.default.temporaryDirectory.appendingPathComponent("mb-recordings-\(UUID().uuidString).json")
        try? Data(#"{"version":1,"isrcs":{"HKI111500001":{"recording":"\#(mapped)","recordings":1,"checked":1},"USUM71814888":{"recordings":2,"checked":1}}}"#.utf8).write(to: mbFile)
        expectEqual([MusicBrainzISRCRecordings.recording(forISRC: "hki111500001", file: mbFile),
                     MusicBrainzISRCRecordings.recording(forISRC: "USUM71814888", file: mbFile),
                     MusicBrainzISRCRecordings.recording(forISRC: "XX0000000001", file: mbFile)], [mapped, nil, nil],
                    "收听行: 读引擎的 ISRC 补扫结论,只认唯一命中")
        try? Data(#"{"version":2,"isrcs":{"HKI111500001":{"recording":"\#(mapped)","recordings":1}}}"#.utf8).write(to: mbFile)
        expectEqual(MusicBrainzISRCRecordings.recording(forISRC: "HKI111500001", file: mbFile), nil, "收听行: 文件改了重读,版本对不上当空表")
        try? FileManager.default.removeItem(at: mbFile)
        let page = ListenBrainzReadAPI.parseListens(Data(#"{"payload":{"listens":[{"listened_at":1796811932,"track_metadata":{"track_name":"多远都要在一起","artist_name":"邓紫棋","additional_info":{"recording_mbid":"\#(mapped)","isrc":"HKI111500001"},"mbid_mapping":null}}]}}"#.utf8))
        let row = page.flatMap { ListenBrainzReadAPI.recentTracks($0.listens).first }
        expectEqual([row?.recordingMBID, row?.submittedRecordingMBID, row?.isrc], [nil, mapped, "HKI111500001"],
                    "收听行: 提交时带的录音、ISRC 另记,不当服务端映射(喜欢 / 反馈按映射认)")
        let exported = ListenBrainzHistory.parseExportLine(Data(#"{"listened_at":1796811932,"track_metadata":{"track_name":"T","artist_name":"A","additional_info":{"isrc":"HKI111500001","recording_mbid":"\#(mapped)"}}}"#.utf8))
        expectEqual([exported?.isrc, exported?.submittedRecordingMBID], ["HKI111500001", mapped], "收听行: 导出包同样解")
        let entry = try? JSONDecoder().decode(EnrichCacheEntry.self, from: Data(#"{"isrcs":["HKI111500002","HKI111500001","HKI111500003"],"isrc_levels":{"HKI111500001":"verified","HKI111500002":"player","HKI111500003":"searched"}}"#.utf8))
        let searchedOnly = try? JSONDecoder().decode(EnrichCacheEntry.self, from: Data(#"{"isrcs":["HKI111500003"],"isrc_levels":{"HKI111500003":"searched"}}"#.utf8))
        expectEqual([entry.flatMap(EnrichCacheReader.confidentISRC(in:)), searchedOnly.flatMap(EnrichCacheReader.confidentISRC(in:))],
                    ["HKI111500002", nil], "收听行: 本机记下的 ISRC 只认 player / verified 级,player 优先(同引擎)")
    }

    // ---- 收听时段的自然月 / 年 ----
    do {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 15))!
        let f = DateFormatter()
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.dateFormat = "yyyy-MM-dd"
        func key(_ d: Date) -> String { f.string(from: d) }
        expectEqual(ListeningHours.firstDay(span: .month, today: today, natural: true, calendar: cal).map(key), "2026-12-01", "时段: 本月从 1 日起")
        expectEqual(ListeningHours.firstDay(span: .year, today: today, natural: true, calendar: cal).map(key), "2026-01-01", "时段: 今年从 1 月 1 日起")
        expectEqual(ListeningHours.firstDay(span: .month, today: today, natural: false, calendar: cal).map(key), "2026-11-09",
                    "时段: Last.fm 的近 30 天往回数(含今天)")
        expectEqual(ListeningHours.firstDay(span: .overall, today: today, natural: true, calendar: cal) == nil, true, "时段: 全部没有起点")
        var row = [Int](repeating: 0, count: 24)
        row[9] = 3
        let hourly = ["2026-11-30": row, "2026-12-02": row]
        expectEqual(ListeningHours.summarize(hourly: hourly, span: .month, today: today, natural: true, calendar: cal, dayKey: key)?.total, 3,
                    "时段: 本月不含上月末")
        expectEqual(ListeningHours.summarize(hourly: hourly, span: .month, today: today, natural: false, calendar: cal, dayKey: key)?.total, 6,
                    "时段: 近 30 天含上月末")
    }

    // ---- 接线契约 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            strippingCommentLines((try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "")
        }
        // 共用展示面(含这一期新接的)不直接读 LastfmStatsService.shared(方案风险 R9)。
        let surfaces = ["lyrimuse/UI/RecentListensPanel.swift", "lyrimuse/UI/IdleStandbyView.swift",
                        "lyrimuse/MenuBar/MenuBarPanelVolume.swift", "lyrimuse/MenuBar/MenuBarPanel.swift",
                        "lyrimuse/UI/MenuBarPanelLayoutSettings.swift", "lyrimuse/UI/LyricsWindowView.swift",
                        "lyrimuse/WebLyrics/WebLyricsScreen.swift", "lyrimuse/WebLyrics/WebLyricsChrome.swift",
                        "lyrimuse/UI/NotchLyricsView+Expanded.swift", "lyrimuse/UI/NotchEarExtras.swift",
                        "lyrimuse/UI/ListenMilestoneCenter.swift", "lyrimuse/UI/LyricsMoreMenuModel.swift",
                        "lyrimuse/ListeningFootprintView.swift", "lyrimuse/ListeningHeatmapView.swift",
                        "lyrimuse/ListeningHoursView.swift", "lyrimuse/ListeningArtistRegionsView.swift",
                        "lyrimuse/ListenBrainzStatsSection.swift", "lyrimuse/UI/ListeningSourceBadge.swift"]
        for rel in surfaces {
            let text = code(rel)
            expectEqual(!text.isEmpty && !sourceBytes(text, contain: "LastfmStatsService.shared"), true,
                        "数据源接线: \(rel) 不直接读 LastfmStatsService.shared")
        }
        let window = code("lyrimuse/UI/LyricsWindowView.swift")
        let idle = sourceBody("private struct IdleLastfmSection: View {", in: window)
        expectEqual(sourceHas(idle, "if let stats = hub.source {") && sourceHas(idle, "MiniHeatmapStrip(dailyCounts: stats.dailyCounts)")
                    && sourceHas(idle, "if let day = stats.onThisDay") && sourceHas(idle, "stats.refreshOnThisDay(force: false)"), true,
                    "窄窗停播页: 今天 / 本周、那年今日、迷你热力图三样读同一个数据源")
        let panel = sourceBody("private struct ChartsPanelView: View {", in: window)
        expectEqual(sourceHas(panel, "private var stats: (any ListeningStatsSource)? { hub.source }")
                    && sourceHas(panel, "label: { stats?.chartPeriodName($0) ?? $0.displayName }")
                    && sourceHas(panel, "stats?.chartComputing(kind, period) == true"), true,
                    "「你的常听」: 读统计来源那一边,档名跟着它,ListenBrainz 还在算时写一句")
        expectEqual(sourceHas(window, "if ListeningStatsHub.shared.source != nil { MoreMenuRow(title: L10n.t(\"你的常听\"))"), true,
                    "「⋯」: 有统计来源就有「你的常听」这一行")
        let web = code("lyrimuse/WebLyrics/WebLyricsScreen.swift")
        expectEqual(sourceHas(web, "guard let stats = ListeningStatsHub.shared.source else {")
                    && sourceHas(web, "periodNames: ListeningChartPeriod.allCases.map { stats.chartPeriodName($0) })")
                    && sourceHas(web, "if ListeningStatsHub.shared.source != nil { items.append(row(L10n.t(\"你的常听\"), .showCharts)) }"), true,
                    "网页歌词: 榜单和「你的常听」读统计来源那一边")
        // 右键切换统计来源:四处共用卡片都挂同一个菜单,两个账号都连着时才挂,写的是同一个偏好。
        let menuHosts = [("lyrimuse/UI/IdleStandbyView.swift", "停播页收听总览"), ("lyrimuse/UI/RecentListensPanel.swift", "播放记录卡头"),
                         ("lyrimuse/UI/LyricsWindowView.swift", "窄窗停播页、「你的常听」")]
        for (rel, name) in menuHosts {
            expectEqual(sourceHas(code(rel), ".contextMenu { if hub.bothConnected { ListeningSourceMenu() } }"), true,
                        "右键切换来源: \(name) 挂菜单,两个账号都连着时才有")
        }
        let badge = code("lyrimuse/UI/ListeningSourceBadge.swift")
        expectEqual(sourceHas(badge, "ForEach(ListeningStatsSourcePreference.allCases, id: \\.self)")
                    && sourceHas(badge, "AppSettings.shared.listeningStatsSource = preference"), true,
                    "右键切换来源: 三档,写「统计来源」那个偏好(同 ListenBrainz 页「规则」)")
        // 左键点来源小图标弹同一份菜单:盖在图上的 Menu、不带箭头;四处卡片都开,菜单栏「今日收听」格子不开。
        let iconMenu = sourceBody("func settingsIconMenu<", in: code("lyrimuse/Settings/SettingsDesignSystem.swift"))
        expectEqual(sourceHas(sourceBody("if picksSource {", in: badge),
                              "icon.settingsIconMenu(size: size, label: Self.label(service)) { ListeningSourceMenu() }")
                    && sourceHas(iconMenu, ".overlay {") && sourceHas(iconMenu, "Color.clear.frame(width: size, height: size)")
                    && sourceHas(iconMenu, ".menuIndicator(.hidden)") && sourceHas(iconMenu, "NSCursor.pointingHand.push()")
                    && sourceHas(iconMenu, ".help(label)"), true,
                    "左键切换来源: 小图标上盖透明 Menu,菜单同右键那份,不带箭头,悬停手形和「来自 X」")
        let badgeHosts = [("lyrimuse/UI/IdleStandbyView.swift", "ListeningSourceBadge(service: stats.service, picksSource: true)"),
                          ("lyrimuse/UI/RecentListensPanel.swift", "ListeningSourceBadge(service: stats.service, picksSource: true)"),
                          ("lyrimuse/UI/LyricsWindowView.swift", "ListeningSourceBadge(service: stats.service, picksSource: true)"),
                          ("lyrimuse/UI/LyricsWindowView.swift", "ListeningSourceBadge(service: service, picksSource: true)")]
        for (rel, call) in badgeHosts {
            expectEqual(sourceHas(code(rel), call), true, "左键切换来源: \(rel) 的小图标开左键菜单")
        }
        let tile = code("lyrimuse/MenuBar/MenuBarPanelVolume.swift")
        expectEqual(sourceHas(tile, "ListeningSourceBadge(service: stats.service)") && !sourceHas(tile, "picksSource"), true,
                    "左键切换来源: 菜单栏「今日收听」格子的小图标不开(点格子去设置页)")
        // 灵动岛「收听统计」键:去统计来源那一边的页。
        let notch = code("lyrimuse/UI/NotchLyricsView+Expanded.swift")
        expectEqual(sourceHas(notch, "case .lastfm: return ListeningStatsHub.shared.source != nil")
                    && sourceHas(notch, "AppActions.shared.requestSettings(.account(ListeningStatsHub.shared.source?.accountDestination ?? .lastfm))"),
                    true, "灵动岛: 收听统计键连着任一个账号就有,点了去统计来源那一边的页")
        // 足迹数据从哪来:按天、按钟点读收听历史汇总(本地,比离线统计新),歌手地区读 artist-map,那年今日、点开那天读 listens(实时)。
        let service = code("lyrimuse/Settings/ListenBrainzStatsService.swift")
        let charts = code("lyrimuse/Settings/ListenBrainzChartsModel.swift")
        expectEqual(sourceHas(service, "return ListenBrainzStats.pageOrSearchURL(entity: entity, mbid: entry.mbid, name: entry.name, artist: entry.detail)")
                    && sourceHas(service, "return ListenBrainzStats.recordingPageURL(mappedMBID: track.recordingMBID, submittedMBID: track.submittedRecordingMBID,")
                    && sourceHas(service, "isrcRecording: { MusicBrainzISRCRecordings.recording(forISRC: $0) })")
                    && sourceHas(charts, "ListenBrainzStats.pageOrSearchURL(entity: .recordings, mbid: recordingMBIDs[period.rawValue]?[track.artist + \"\\u{1F}\" + track.name], name: track.name, artist: track.artist)")
                    && sourceHas(code("lyrimuse/LastfmStatsSection.swift"),
                                 ": ListenBrainzStats.pageURL(entity: .artists, mbid: e.mbid) == nil ? L10n.t(\"在 MusicBrainz 上搜索\") : L10n.t(\"在 ListenBrainz 上打开\")"), true,
                    "实体页: 榜单、最近记录、歌手展开里的歌,没有 MBID 时都点得开(去 MusicBrainz 搜)")
        expectEqual(sourceHas(service, "var dailyCounts: [String: Int] { debugPreview == .empty ? [:] : history.dailyCounts }")
                    && sourceHas(service, "var hourlyCounts: [String: [Int]] { history.hourlyCounts }")
                    && sourceHas(service, "var footprintNaturalSpans: Bool { !chartsModel.localMode }")
                    && sourceHas(charts, "ListenBrainzStats.artistMapURL(root: ep.root, user: ep.user, range: range)")
                    && sourceHas(charts, "let windows = OnThisDayPlanner.plan(today: now, years: 3, dailyCounts: history.dailyCounts, synced: true,")
                    && sourceHas(charts, #"operation: "listens-day""#), true,
                    "足迹来源: 热力图、收听时段读本地汇总,歌手地区读 artist-map,那年今日按日桶挑天、读实时的 listens")
        expectEqual(sourceHas(charts, "if !local, case .success(.ready) = current.map(\\.outcome), let prev = range.previous {")
                    && sourceHas(charts, "ListenBrainzStats.needsRefetch(fetchedAt: fetchedAt[key], lastUpdated: meta[key]?.lastUpdated, now: Date())"),
                    true, "榜单: 当期取到了才取上一期排升降,按算出来的时刻判要不要重取")
        // 视图复用:两个详情页同一份视图,Last.fm 专属的按服务开。
        let lastfmSection = code("lyrimuse/LastfmStatsSection.swift")
        let lbSection = code("lyrimuse/ListenBrainzStatsSection.swift")
        expectEqual(sourceHas(lastfmSection, "ListeningChartCard(stats: stats, keys: .lastfm,")
                    && sourceHas(lastfmSection, "ListeningFootprintView(stats: stats, keys: .lastfm, heatmapYear: $heatmapYear)")
                    && sourceHas(lbSection, "ListeningChartCard(stats: stats, keys: .listenBrainz,")
                    && sourceHas(lbSection, "ListeningFootprintView(stats: stats, keys: .listenBrainz, heatmapYear: $heatmapYear)")
                    && !sourceBytes(lastfmSection, contain: "stats as? LastfmStatsService"), true,
                    "视图复用: 榜单卡、足迹两个详情页共用,不按服务开关功能")
        // 喜欢写失败的提示音:三处都走同一个入口,本机验证时能压住。
        let lbLove = code("lyrimuse/Settings/ListenBrainzLoveModel.swift")
        let lfLove = code("lyrimuse/Settings/LastfmLoveModel.swift")
        expectEqual(!sourceBytes(lfLove, contain: "NSSound.beep()") && lbLove.components(separatedBy: "NSSound.beep()").count == 2
                    && sourceBytes(lbLove, contain: "ListeningFailureBeep.play()") && sourceBytes(lfLove, contain: "ListeningFailureBeep.play()")
                    && sourceHas(lbLove, "if d.bool(forKey: DebugDeepLinks.enabledKey), d.bool(forKey: muteKey) { return }"), true,
                    "喜欢失败提示音: Last.fm、ListenBrainz 都经 ListeningFailureBeep,只在调试开关开着时能压住")
    }
}

/// 名次升降交给 `ChartMovement` 后在榜单上画成什么(▲n / ▼n / 新 / –)。
private enum ListeningChartMovementProbe {
    static func movements(_ previous: [Int?]) -> [String] {
        previous.enumerated().map { i, p in
            switch ChartMovement.of(rank: i + 1, previousRank: p) {
            case .up(let n)?: return "▲\(n)"
            case .down(let n)?: return "▼\(n)"
            case .new?: return "新"
            case .same?: return "–"
            case nil: return ""
            }
        }
    }
}
