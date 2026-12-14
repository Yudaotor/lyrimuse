import Foundation
import LyrimuseCore

// ListenBrainz 榜单卡跟 Last.fm 那张对齐的几样:收听合计(listening-activity 解析、按榜单范围相加、落后判据)、专辑 / 歌曲榜的
// 写法合并(折叠键、MBID、上一期对齐、封面兜底)、歌手展开行的归属(MBID、署名里的每一位)、歌曲榜行的署名拆分;
// 歌手榜交给引擎合并的输入输出(共用样例两边对拍)、合并后的行按各写法归歌;
// 以及卡片、服务只经数据源读、右键链接按地方登记的接线契约。见 12 章决策 132、134。

private typealias S = ListenBrainzStats

/// `mr_monkey` 的 listening-activity(this_week)实测回包裁出来的:上一期 7 天 + 当期 7 天,按天。
private let activityWeekFixture = #"""
{"payload":{"from_ts":1794787200,"last_updated":1796689351,"listening_activity":[
{"from_ts":1794787200,"listen_count":11,"time_range":"Monday","to_ts":1794873599},
{"from_ts":1795219200,"listen_count":7,"time_range":"Saturday","to_ts":1795305599},
{"from_ts":1795392000,"listen_count":20,"time_range":"Monday","to_ts":1795478399},
{"from_ts":1795478400,"listen_count":0,"time_range":"Tuesday","to_ts":1795564799},
{"from_ts":1795910400,"listen_count":5,"time_range":"Sunday","to_ts":1795996799}],
"range":"this_week","to_ts":1795996800,"user_id":"mr_monkey"}}
"""#

/// 歌曲榜一行带全的署名(合唱拆成每一位)和歌手 MBID。
private let recordingsCreditsFixture = #"""
{"payload":{"count":1,"from_ts":1795392000,"last_updated":1796689351,"offset":0,"range":"this_week","recordings":[
{"artist_mbids":["8BFAC288-CCC5-448D-9573-C33EA2AA5C30","not-a-uuid"],"artist_name":"Red Hot Chili Peppers feat. Elliott Smith",
 "artists":[{"artist_credit_name":"Red Hot Chili Peppers","artist_mbid":"8bfac288-ccc5-448d-9573-c33ea2aa5c30","join_phrase":" feat. "},
 {"artist_credit_name":"Elliott Smith","artist_mbid":"03ad1736-b7c9-412a-b442-82536d63a5c4","join_phrase":""}],
 "caa_release_mbid":null,"listen_count":4,"recording_mbid":"00000000-0000-0000-0000-000000000001","track_name":"Song"}],
"source":"spark","to_ts":1795996800,"total_recording_count":1,"user_id":"mr_monkey"}}
"""#

@MainActor
func runListenBrainzChartBuildChecks() {
    // ---- 收听合计 ----
    do {
        guard case .ready(let a)? = S.parseActivity(Data(activityWeekFixture.utf8), status: 200) else {
            expectEqual(false, true, "收听合计: 解析")
            return
        }
        expectEqual(a.buckets.count, 5, "收听合计: 每个桶都收(次数 0 的也收)")
        expectEqual(a.lastUpdated, Date(timeIntervalSince1970: 1796689351), "收听合计: 算出来的时刻")
        expectEqual(S.parseActivity(Data(), status: 204), .computing, "收听合计: 204 = 还在算")
        expectEqual(S.parseActivity(Data("{}".utf8), status: 200) == nil, true, "收听合计: 认不出的形状")
        expectEqual(S.activityURL(root: "", user: "u", range: .thisWeek)?.absoluteString,
                    "https://api.listenbrainz.org/1/stats/user/u/listening-activity?range=this_week", "收听合计: 地址")
        let chart = S.Meta(lastUpdated: Date(timeIntervalSince1970: 1796689351), from: Date(timeIntervalSince1970: 1795392000),
                           to: Date(timeIntervalSince1970: 1795996800), total: 31)
        expectEqual(S.periodListens(activity: a, chart: chart), 25, "收听合计: 只加起点落在榜单范围里的桶(上一期的不算)")
        let fresher = S.Meta(lastUpdated: chart.lastUpdated.map { $0.addingTimeInterval(S.activityLagTolerance - 60) },
                             from: chart.from, to: chart.to, total: nil)
        expectEqual(S.periodListens(activity: a, chart: fresher), 25, "收听合计: 比榜单旧但在容差内照用")
        let lagging = S.Meta(lastUpdated: chart.lastUpdated.map { $0.addingTimeInterval(S.activityLagTolerance + 60) },
                             from: chart.from, to: chart.to, total: nil)
        expectEqual(S.periodListens(activity: a, chart: lagging), nil, "收听合计: 比榜单旧过容差不写(会少算、占比偏高)")
        let unbounded = S.Meta(lastUpdated: chart.lastUpdated, from: nil, to: nil, total: nil)
        expectEqual(S.periodListens(activity: a, chart: unbounded), 43, "收听合计: 没有范围时全加")
        expectEqual(S.periodListens(activity: a, chart: chart, floor: 25), 25, "收听合计: 等于榜单已经数到的次数照写")
        expectEqual(S.periodListens(activity: a, chart: chart, floor: 26), nil,
                    "收听合计: 比榜单已经数到的次数还少 = 两份统计没算同一批收听,不写")
        expectEqual(S.listensFloor(entity: .recordings, counts: [10, 9, 3]), 22, "收听合计下限: 歌曲榜各行相加")
        expectEqual(S.listensFloor(entity: .releaseGroups, counts: [4, 4]), 8, "收听合计下限: 专辑榜各行相加")
        expectEqual(S.listensFloor(entity: .artists, counts: [12, 11, 8]), 12, "收听合计下限: 歌手榜合唱算给每一位,只取最多那一位")
        expectEqual(S.listensFloor(entity: .artists, counts: []), 0, "收听合计下限: 没有行是 0")
    }

    // ---- 歌曲榜行的署名 ----
    do {
        guard case .ready(let c)? = S.parseChart(Data(recordingsCreditsFixture.utf8), status: 200, entity: .recordings),
              let r = c.rows.first else {
            expectEqual(false, true, "署名: 解析")
            return
        }
        expectEqual(r.credits, ["Red Hot Chili Peppers", "Elliott Smith"], "署名: 合唱拆成每一位")
        expectEqual(r.artistMBIDs, ["8bfac288-ccc5-448d-9573-c33ea2aa5c30"], "署名: 歌手 MBID 规整成小写、认不出的丢掉")
    }

    // ---- 写法合并 ----
    do {
        let id = "00000000-0000-0000-0000-0000000000b1"
        let cover = "00000000-0000-0000-0000-0000000000c1"
        let current = [
            S.Row(name: "Song A", artist: "Band", count: 10),
            S.Row(name: "Other", artist: "Band", count: 9),
            S.Row(name: "song a", artist: "band", count: 3, caaReleaseMBID: cover),
            S.Row(name: "Renamed", artist: "Band", count: 2, mbid: id),
            S.Row(name: "Totally Different", artist: "Band", count: 1, mbid: id),
        ]
        let merged = S.mergedChart(current: current, previous: nil, limit: 50, key: .songs())
        expectEqual(merged.map(\.name), ["Song A", "Other", "Renamed"], "合并: 同一首歌的不同写法并成一行,按合计重排")
        expectEqual(merged.map(\.count), [13, 9, 3], "合并: 次数相加")
        expectEqual(merged.first?.variants.map(\.name), ["song a"], "合并: 并进来的写法留着(右键、封面兜底要用)")
        expectEqual(merged.first?.caaReleaseMBID, cover, "合并: 显示的写法没封面时取并进来的写法的")
        expectEqual(merged.last?.mbid, id, "合并: 名字不像但 MBID 相同的也并")
        expectEqual(merged.map(\.previousRank), [nil, nil, nil], "合并: 没有上一期时不画升降")
        let previous = [S.Row(name: "Other", artist: "Band", count: 8), S.Row(name: "Old Name", artist: "Band", count: 5, mbid: id),
                        S.Row(name: "SONG A", artist: "BAND", count: 1)]
        let ranked = S.mergedChart(current: current, previous: previous, limit: 50, key: .songs())
        expectEqual(ranked.map(\.previousRank), [3, 1, 2], "合并: 上一期按同一把尺子合并后对名次(换了写法、按 MBID 都认)")
        expectEqual(S.mergedChart(current: current, previous: nil, limit: 2, key: .songs()).count, 2, "合并: 合并后再取前 N 行")
        let albums = S.mergedChart(current: [S.Row(name: "First Love (Remastered 2014)", artist: "宇多田ヒカル", count: 4),
                                             S.Row(name: "First Love", artist: "宇多田ヒカル", count: 5),
                                             S.Row(name: "Xscape (Deluxe)", artist: "Michael Jackson", count: 3),
                                             S.Row(name: "Xscape", artist: "Michael Jackson", count: 2)], previous: nil, limit: 50, key: .albums())
        expectEqual(albums.map(\.name), ["First Love", "Xscape (Deluxe)", "Xscape"], "合并: 专辑榜按 Last.fm 那份专辑口径(再版尾巴并,Deluxe 不并)")
    }

    // ---- 歌手展开行 ----
    do {
        let rhcp = "8bfac288-ccc5-448d-9573-c33ea2aa5c30"
        let recordings = [
            S.Row(name: "Under the Bridge", artist: "Red Hot Chili Peppers", count: 9, artistMBIDs: [rhcp]),
            S.Row(name: "Duet", artist: "Someone feat. Elliott Smith", count: 6, credits: ["Someone", "Elliott Smith"]),
            S.Row(name: "Renamed Credit", artist: "RHCP", count: 4, artistMBIDs: [rhcp]),
            S.Row(name: "under the bridge", artist: "red hot chili peppers", count: 2),
            S.Row(name: "Unrelated", artist: "Nobody", count: 50),
        ]
        let artists = [S.ChartArtist(name: "Red Hot Chili Peppers", mbid: rhcp), S.ChartArtist(name: "Elliott Smith", mbid: nil),
                       S.ChartArtist(name: "Missing", mbid: nil)]
        let batch = S.artistTracks(artists: artists, recordings: recordings, complete: true)
        expectEqual(batch.rows["Red Hot Chili Peppers"]?.tracks.map(\.name), ["Under the Bridge", "Renamed Credit"],
                    "展开: 按 MBID 归(署名写法不同也认),同一首歌的写法并成一首")
        expectEqual(batch.rows["Red Hot Chili Peppers"]?.tracks.first?.playCount, 11, "展开: 并起来的次数相加")
        expectEqual(batch.rows["Red Hot Chili Peppers"]?.trackCount, 3, "展开: 共几首按原始行数(合并前)")
        expectEqual(batch.rows["Elliott Smith"]?.tracks.map(\.name), ["Duet"], "展开: 合唱算给署名里的每一位")
        expectEqual(batch.rows["Missing"] == nil, true, "展开: 一首都没有的歌手不在结果里")
        expectEqual(batch.partial, false, "展开: 取全了不算部分")
        expectEqual(S.artistTracks(artists: artists, recordings: recordings, complete: false).partial, true, "展开: 没取全是部分结果")
        expectEqual(S.artistTracks(artists: artists, recordings: recordings, complete: true, perArtist: 1)
            .rows["Red Hot Chili Peppers"]?.tracks.count, 1, "展开: 每位歌手最多收这么多首")
    }

    // ---- 歌手合并(引擎 top-artists -stdin) ----
    do {
        let sampleURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("shared/testdata/top-artists-stdin.json")
        let sample = (try? Data(contentsOf: sampleURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let input = sample["input"] as? [String: Any] ?? [:]
        func rows(_ list: Any?) -> [S.Row] {
            ((list as? [[String: Any]]) ?? []).map {
                S.Row(name: $0["name"] as? String ?? "", artist: "", count: $0["playCount"] as? Int ?? 0, mbid: $0["mbid"] as? String)
            }
        }
        let current = rows(input["rows"])
        let previous = rows(input["previous"])
        let namesPool = rows(input["names"])
        var canonicalByName: [String: String] = [:]
        for raw in (input["rows"] as? [[String: Any]]) ?? [] {
            if let n = raw["name"] as? String, let c = raw["canonical"] as? String { canonicalByName[n] = c }
        }
        expectEqual(current.count, 10, "歌手合并: 读到了共用样例")
        expectEqual(canonicalByName.isEmpty || namesPool.isEmpty, false, "歌手合并: 样例里有规范名和定名档")
        let written = S.artistMergeInput(current: current, previous: previous, names: namesPool, canonical: { canonicalByName[$0.name] })
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
        expectEqual(written, input as NSDictionary, "歌手合并: 照样例的行写出来的输入跟样例一样(字段名、形状两边对得上)")
        let noPrevious = S.artistMergeInput(current: current, previous: nil)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        expectEqual(noPrevious?["previous"] == nil, true, "歌手合并: 没有上一期不写 previous(引擎不出名次)")
        let emptyPrevious = S.artistMergeInput(current: current, previous: [])
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        expectEqual((emptyPrevious?["previous"] as? [Any])?.isEmpty, true, "歌手合并: 上一期一位都没有写空数组(都算新上榜)")

        let output = (sample["output"]).flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        let merged = S.parseArtistMerge(output, current: current) ?? []
        expectEqual(merged.map(\.name), ["周杰伦", "Taylor Swift", "Beta", "DAY6", "Prince"],
                    "歌手合并: 按引擎给的顺序和显示名(全部档定的名、不挑全大写、服务端规范名)")
        expectEqual(merged.map(\.count), [85, 56, 11, 8, 3], "歌手合并: 次数用引擎加好的")
        expectEqual(merged.map(\.previousRank), [2, 1, 0, 0, 0], "歌手合并: 上一期名次用引擎对齐好的")
        expectEqual(merged.first?.names, ["周杰伦", "周杰倫", "Jay Chou"], "歌手合并: 显示名在前,成员下标换成各写法,按次数从多到少")
        expectEqual(merged.last?.names, ["Prince", "PRINCE"], "歌手合并: 显示名不是成员时也在 names 里(头像、展开按它找)")
        expectEqual(merged.first?.mbids, ["mbid-jay"], "歌手合并: 成员的 MBID 去重")
        expectEqual(merged.first?.mbid, "mbid-jay", "歌手合并: 行的 MBID 取成员里第一个有的")
        expectEqual(merged[1].names, ["Taylor Swift", "Taylor Swift (泰勒絲)"], "歌手合并: 双语写法那一行也在成员里")

        let regionsURL = sampleURL.deletingLastPathComponent().appendingPathComponent("listenbrainz-artist-regions-input.json")
        let regionsSample = (try? Data(contentsOf: regionsURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let samplePeriods = regionsSample["periods"] as? [String: [String: Any]] ?? [:]
        var regionCanonical: [String: String] = [:]
        for period in samplePeriods.values {
            for raw in (period["rows"] as? [[String: Any]]) ?? [] {
                if let n = raw["name"] as? String, let c = raw["canonical"] as? String { regionCanonical[n] = c }
            }
        }
        expectEqual(Set(samplePeriods.keys), Set(ListeningHours.Span.allCases.map(ArtistRegions.period(for:))),
                    "歌手地区输入: 共用样例三档,键同 ArtistRegions.period(for:)")
        let regionsWritten = S.artistRegionsInput(user: regionsSample["user"] as? String ?? "",
                                                  periods: samplePeriods.mapValues { rows($0["rows"]) },
                                                  names: rows(samplePeriods["overall"]?["names"]),
                                                  canonical: { regionCanonical[$0.name] })
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
        expectEqual(regionsWritten, regionsSample as NSDictionary,
                    "歌手地区输入: 照样例的行写出来的输入跟引擎读的样例一样(lbartistregions.go 同读这份)")

        let odd = Data(#"{"rows":[{"name":"A","playCount":3,"members":[0,99]},{"name":"Ghost","playCount":1,"members":[99]},{"name":"B","playCount":2,"members":[1]}]}"#.utf8)
        let two = [S.Row(name: "A", artist: "", count: 3), S.Row(name: "B", artist: "", count: 2)]
        expectEqual(S.parseArtistMerge(odd, current: two)?.map(\.name), ["A", "B"], "歌手合并: 越界的成员忽略,一个成员都对不上的行不要")
        expectEqual(S.parseArtistMerge(odd, current: two)?.first?.previousRank == nil, true, "歌手合并: 回包没有名次就是没有可比的上一期")
        expectEqual(S.parseArtistMerge(Data("oops".utf8), current: two) == nil, true, "歌手合并: 认不出的回包 nil(退回原始行)")

        // 合并后的行按每种写法归歌:引擎靠歌词源署名学到的「王子 → Prince」App 这边的折叠键认不出,只能靠成员写法。
        let prince = "00000000-0000-0000-0000-0000000000aa"
        let wangzi = "00000000-0000-0000-0000-0000000000bb"
        let recs = [S.Row(name: "Purple Rain", artist: "Prince", count: 9, artistMBIDs: [prince]),
                    S.Row(name: "1999 (Edit)", artist: "王子", count: 4),
                    S.Row(name: "Kiss", artist: "Somebody", count: 3, artistMBIDs: [wangzi])]
        let mergedRow = S.ChartArtist(name: "Prince", mbid: prince, names: ["Prince", "王子"], mbids: [prince, wangzi])
        expectEqual(S.artistTracks(artists: [mergedRow], recordings: recs, complete: true).rows["Prince"]?.tracks.map(\.name),
                    ["Purple Rain", "1999 (Edit)", "Kiss"], "歌手合并: 展开把并进来的写法、并进来的 MBID 的歌都归进来")
        expectEqual(S.artistTracks(artists: [S.ChartArtist(name: "Prince", mbid: prince)], recordings: recs, complete: true)
            .rows["Prince"]?.tracks.map(\.name), ["Purple Rain"], "歌手合并: 没合并的行只认它自己")
        expectEqual(S.ChartArtist(name: "X", mbid: "m", names: ["X", "Y"], mbids: ["m", "n"]).names, ["X", "Y"],
                    "歌手合并: 显示名在写法里只出现一次")
        // 卡底合计的下限闸:歌手档取合并后最多那一位,合并后那一行比收听合计还多就不报。
        let floor = S.listensFloor(entity: .artists, counts: merged.map(\.count))
        expectEqual(floor, 85, "歌手合并: 合计下限取合并后最多那一位")
        let activity = S.Activity(buckets: [.init(from: Date(timeIntervalSince1970: 100), count: 84)], lastUpdated: nil)
        let meta = S.Meta(lastUpdated: nil, from: nil, to: nil, total: nil)
        expectEqual(S.periodListens(activity: activity, chart: meta, floor: floor) == nil, true,
                    "歌手合并: 合并后最多那一位比合计还多,合计不报")
        expectEqual([S.overallListens(listenCount: 1234, floor: 85), S.overallListens(listenCount: 84, floor: 85)], [1234, nil],
                    "「全部」档合计: 用实时收听总数,比下限小就不报")
    }

    // ---- 接线契约 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            strippingCommentLines((try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "")
        }
        let section = code("lyrimuse/LastfmStatsSection.swift")
        let card = section.range(of: "struct ListeningChartCard<").map { String(section[$0.lowerBound...]) } ?? ""
        expectEqual(!card.isEmpty && !sourceBytes(card, contain: "as? LastfmStatsService") && !sourceBytes(card, contain: "LastfmStatsService."),
                    true, "榜单卡: 两个服务都只经数据源读,不按 Last.fm 开关")
        expectEqual(sourceHas(card, "let expanded = interactive && kind == .artists && expandedArtist == e.name")
                    && sourceHas(card, "stats.loadArtistTracks(period: period, full: true, force: false)")
                    && sourceHas(card, "if artistTracksPrefetchID != nil { stats.loadArtistTracks(period: period, full: false, force: false) }")
                    && sourceHas(card, "if let url = stats.artistTrackURL(period: period, track: t) { NSWorkspace.shared.open(url) }"), true,
                    "榜单卡: 歌手行点开看歌、看榜时预取,两个服务都有")
        expectEqual(sourceHas(card, "let links = stats.appLinks(kind: kind, entry: e)")
                    && sourceHas(card, "if e.imageURL == nil, !e.detail.isEmpty, let cover = stats.chartCover(kind: kind, entry: e) {")
                    && sourceHas(card, "} else if e.imageURL == nil, e.detail.isEmpty, let avatar = stats.artistAvatar(e) {"), true,
                    "榜单卡: 右键链接、本机封面兜底、歌手头像都经数据源")
        let charts = code("lyrimuse/Settings/ListenBrainzChartsModel.swift")
        let service = code("lyrimuse/Settings/ListenBrainzStatsService.swift")
        expectEqual(sourceHas(charts, "let count = kind == .artists ? ListenBrainzStats.artistPoolCount : ChartMerge.poolLimit")
                    && sourceHas(charts, "previous = await Self.fetchPages(ep, entity: entity, range: prev, upTo: count, limiter: limiter, priority: priority)")
                    && sourceHas(charts, "ListenBrainzStats.mergedChart(current: pool.current, previous: pool.previous, limit: ChartVisibleRows.fetchLimit, key: key,"),
                    true, "合并: 原始行取到合并池的上限(本期、上一期一样),合并后取前几十行")
        let engine = (try? String(contentsOf: root.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse-engine/topartistscli.go"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(charts, "ProcessRunner.run(enginePath, [\"top-artists\", \"-stdin\", \"-limit\", String(ChartVisibleRows.fetchLimit)],")
                    && sourceHas(charts, "Self.mergedArtistEntries(current: current, previous: previousRows, names: naming.names, index: naming.index,")
                    && sourceHas(engine, "fromStdin := fs.Bool(\"stdin\", false,")
                    && sourceHas(engine, "buckets, ranks := mergeTopArtistsPeriod(r.entries, r.previous,")
                    && sourceHas(engine, "return mergeTopArtistsPeriodCanonical(entries, nil, previous, nil, comparePrevious, limit, resolve)")
                    && sourceHas(engine, "buckets, ranks := mergeTopArtistsPeriodCanonical(entries, canonical, previous, previousCanonical,"), true,
                    "歌手合并: ListenBrainz 歌手榜交给引擎 -stdin,跟 Last.fm 歌手榜走同一个合并函数")
        // 服务端口径(收听历史没建成时)同样按「全部」档定名、带规范名,各档同名(12 章决策 141、142)。
        let naming = sourceBody("private func serverArtistNaming(key: String)", in: charts)
        expectEqual(sourceHas(naming, "let names = key == overallKey ? nil : overall.map { Array($0.prefix(ListenBrainzStats.artistPoolCount)) }")
                    && sourceHas(naming, "rows: [overall ?? [], serverRows[key] ?? []])")
                    && sourceHas(naming, "if overall == nil, key != overallKey { fetchServerChart(kind: .artists, period: .overall) }")
                    && sourceHas(charts, "for (k, pool) in artistPools where k != key { remergeServerArtists(key: k, pool: pool) }"), true,
                    "歌手合并: 服务端口径也带全部档定名池和规范名,全部档晚到时其它档重并")
        expectEqual(sourceHas(charts, "ListenBrainzStats.ChartArtist(name: $0.name, mbid: $0.mbid, names: $0.artistNames ?? [], mbids: $0.artistMBIDs ?? [])")
                    && sourceHas(charts, "for (k, v) in cache.charts where charts[k] == nil && mergedCurrent {"), true,
                    "歌手合并: 展开按合并后的各写法归歌;缓存口径版本也管歌手榜")
        expectEqual(sourceHas(service, "self?.chartsModel.aliasTablesChanged()")
                    && sourceHas(charts, "return ListenBrainzStats.periodListens(activity: a, chart: m, floor: floor)")
                    && sourceHas(charts, "if period == .overall, let total = owner.overview?.total {")
                    && sourceHas(charts, "return ListenBrainzStats.overallListens(listenCount: total, floor: floor)")
                    && sourceHas(charts, "counts: (charts[Self.key(kind, period)] ?? []).map(\\.playcount))")
                    && sourceHas(service, "func listens(_ period: ListeningChartPeriod) -> Int? { chartsModel.debugComputing ? nil : chartsModel.listens(period) }"),
                    true, "合并: 别名表变了按原始行重合并;卡底合计读收听合计那份统计")
        let refresh = sourceBody("func refreshAppLinks() {", in: service)
        expectEqual(sourceHas(refresh, "chartsModel.refreshLocalCovers()")
                    && sourceHas(refresh, ".init(kind: kind, artist: e.detail, name: e.name, variants: e.variants ?? [], mbid: e.mbid)"), true,
                    "右键链接: ListenBrainz 那份也收全部榜单行(带并进来的写法、歌手 MBID),顺带补本机封面")
        let resolver = code("lyrimuse/Settings/ChartAppLinksResolver.swift")
        expectEqual(sourceHas(resolver, "artist.artistMBID = ArtistPlatformPages.mbid(for: row.name, in: mbids) ?? row.mbid"), true,
                    "右键链接: 身份缓存里没有这位歌手时用榜单给的 MBID")
        let stats = code("lyrimuse/Settings/LastfmStatsService.swift")
        expectEqual(sourceHas(stats, "for source in [{ self.chart($0, $1) }, { lb.chart($0, $1) }] as [(ChartKind, Period) -> [ChartEntry]?] {")
                    && sourceHas(charts, "LastfmStatsService.shared.writePlatformPagesWanted()"), true,
                    "预取清单: 两个服务的专辑 / 歌曲榜一起写,ListenBrainz 榜单变了也写")
        expectEqual(sourceHas(charts, "let map = await LastfmStatsService.lookupAvatars(batch, enginePath: enginePath)")
                    && sourceHas(stats, "let map = await Self.lookupAvatars(batch, enginePath: enginePath)")
                    && sourceHas(charts, "let batches = stride(from: 0, to: missing.count, by: 10).map"), true,
                    "头像: 两个服务同一个引擎查法,10 个名字一批")
    }
}
