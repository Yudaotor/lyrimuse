import Foundation
import LyrimuseCore

// ListenBrainz 榜单按本机收听历史算(`ListenBrainzLocalCharts`):滚动窗口与上一期的边界、三种原始行怎么数(合唱署名照原样一行、
// 没写专辑的不进专辑榜)、窗口收听数、平手排序、服务端统计按名字补 MBID 和封面;以及 App 一侧按汇总建成与否切换口径的接线契约。
// 见 12 章决策 139。

private typealias L = ListenBrainzLocalCharts

@MainActor
func runListenBrainzLocalChartsChecks() {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC") ?? .current
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let n = Int64(now.timeIntervalSince1970)
    let day: Int64 = 86_400

    // ---- 窗口边界 ----
    do {
        var agg = ListenBrainzHistory.Aggregate()
        agg.add(ts: n - day, artist: "A", title: "a1", album: "AA", calendar: utc)
        agg.add(ts: n - 7 * day + 1, artist: "A", title: "a1", album: "AA", calendar: utc)
        agg.add(ts: n - 7 * day, artist: "B", title: "b1", calendar: utc)
        agg.add(ts: n - 10 * day, artist: "B", title: "b1", calendar: utc)
        agg.add(ts: n - 14 * day, artist: "C", title: "c1", calendar: utc)
        agg.add(ts: n - 14 * day + 1, artist: "C", title: "c1", calendar: utc)
        let week = L.period(agg, period: "7day", now: now)
        expectEqual(week.current.tracks.map { "\($0.artist)/\($0.name)=\($0.count)" }, ["A/a1=2"],
                    "本机算榜: 近 7 天是 (now-7d, now],刚好 7 天前那条归上一期")
        expectEqual(week.previous?.tracks.map { "\($0.artist)/\($0.name)=\($0.count)" } ?? [], ["B/b1=2", "C/c1=1"],
                    "本机算榜: 上一期是 (now-14d, now-7d],刚好 14 天前那条不算")
        expectEqual(week.current.listens, 2, "本机算榜: 本期收听数")
        expectEqual(week.previous?.listens, 3, "本机算榜: 上一期收听数(ⓘ 里「上一期无收听记录」看它)")
        expectEqual(week.previousFrom, Date(timeIntervalSince1970: TimeInterval(n - 14 * day)), "本机算榜: 上一期起点")
        expectEqual(week.previousTo, Date(timeIntervalSince1970: TimeInterval(n - 7 * day)), "本机算榜: 上一期终点")
        let month = L.period(agg, period: "1month", now: now)
        expectEqual(month.current.listens, 6, "本机算榜: 近 30 天(往回数 30 天,不是自然月)")
        expectEqual(month.previousTo, Date(timeIntervalSince1970: TimeInterval(n - 30 * day)), "本机算榜: 近 30 天的上一期紧挨着它")
        let year = L.period(agg, period: "12month", now: now)
        expectEqual(year.previousFrom, Date(timeIntervalSince1970: TimeInterval(n - 730 * day)), "本机算榜: 近一年是 365 天")
        let all = L.period(agg, period: "overall", now: now)
        expectEqual(all.previous == nil && all.previousFrom == nil, true, "本机算榜: 全部档没有上一期")
        expectEqual(all.current.listens, 6, "本机算榜: 全部档数全部收听")
    }

    // ---- 三种行怎么数 ----
    do {
        var agg = ListenBrainzHistory.Aggregate()
        agg.add(ts: n - 100, artist: "Prince & The Revolution", title: "Purple Rain", album: "Purple Rain", calendar: utc)
        agg.add(ts: n - 200, artist: "Prince & The Revolution", title: "Purple Rain", album: "Purple Rain (Deluxe)", calendar: utc)
        agg.add(ts: n - 300, artist: "Prince", title: "Kiss", album: "Parade", calendar: utc)
        agg.add(ts: n - 400, artist: "Prince", title: "Kiss", calendar: utc)
        agg.add(ts: n - 500, artist: "Prince", title: "Kiss", album: "  ", calendar: utc)
        let t = L.tally(agg, after: n - day, through: nil)
        expectEqual(t.artists.map { "\($0.name)=\($0.count)" }, ["Prince=3", "Prince & The Revolution=2"],
                    "本机算榜: 歌手行是署名原样(合唱归首位交给引擎),不拆出「The Revolution」")
        expectEqual(t.artists.allSatisfy { $0.artist.isEmpty }, true, "本机算榜: 歌手行的 artist 为空")
        expectEqual(t.albums.map { "\($0.artist)/\($0.name)=\($0.count)" }.sorted(),
                    ["Prince & The Revolution/Purple Rain (Deluxe)=1", "Prince & The Revolution/Purple Rain=1", "Prince/Parade=1"],
                    "本机算榜: 专辑行按每次收听记的专辑数,没写专辑、只有空白的不进专辑榜")
        expectEqual(t.tracks.map { "\($0.name)=\($0.count)" }, ["Kiss=3", "Purple Rain=2"], "本机算榜: 歌曲行按写法数")
        expectEqual(t.rows("albums") == t.albums && t.rows("artists") == t.artists && t.rows("tracks") == t.tracks, true,
                    "本机算榜: 按种类取行")
    }

    // ---- 平手排序、老格式 ----
    do {
        var agg = ListenBrainzHistory.Aggregate()
        agg.add(ts: n - 500, artist: "X", title: "old", calendar: utc)
        agg.add(ts: n - 100, artist: "Y", title: "new", calendar: utc)
        agg.add(ts: n - 300, artist: "Z", title: "mid", calendar: utc)
        let t = L.tally(agg, after: nil, through: nil)
        expectEqual(t.tracks.map(\.name), ["new", "mid", "old"], "本机算榜: 次数相同时最近听过的在前")
        var legacy = ListenBrainzHistory.Aggregate()
        legacy.forms["k"] = [ListenBrainzHistory.FormCount(artist: "Old", title: "Form", count: 5, first: n - 10 * day, last: n - day)]
        legacy.count = 5
        expectEqual(L.tally(legacy, after: nil, through: nil).listens, 5, "本机算榜: 只有次数的老写法算进全部档")
        expectEqual(L.tally(legacy, after: n - 30 * day, through: nil).listens, 0, "本机算榜: 只有次数的老写法放不进有界的窗口")
        var blank = ListenBrainzHistory.Aggregate()
        blank.forms["b"] = [ListenBrainzHistory.FormCount(artist: "W", title: "w", count: 3, first: n - 30, last: n - 10,
                                                          plays: [.init(t: n - 30, a: 0), .init(t: n - 20, a: 1), .init(t: n - 10, a: 5)],
                                                          albums: [" ", "Real"])]
        expectEqual(L.tally(blank, after: nil, through: nil).albums.map { "\($0.name)=\($0.count)" }, ["Real=1"],
                    "本机算榜: 文件里存着空白专辑名、专辑号越界的那几次不进专辑榜")
    }

    // ---- 跟上一期比名次 ----
    do {
        var agg = ListenBrainzHistory.Aggregate()
        for i in 0..<3 { agg.add(ts: n - Int64(i + 1) * 3600, artist: "A", title: "x", calendar: utc) }
        for i in 0..<2 { agg.add(ts: n - Int64(i + 1) * 7200, artist: "B", title: "y", calendar: utc) }
        for i in 0..<5 { agg.add(ts: n - 8 * day - Int64(i) * 60, artist: "B", title: "y", calendar: utc) }
        agg.add(ts: n - 9 * day, artist: "A", title: "x", calendar: utc)
        let p = L.period(agg, period: "7day", now: now)
        let rows = ListenBrainzStats.mergedChart(current: p.current.tracks, previous: p.previous?.tracks, limit: 10, key: .songs())
        expectEqual(rows.map { "\($0.name)#\($0.previousRank ?? -1)" }, ["x#2", "y#1"], "本机算榜: 名次升降对的是上一期窗口的名次")
        expectEqual(p.comparablePrevious == p.previous, true, "本机算榜: 上一期有收听就拿来比")
        let short = L.period(agg, period: "12month", now: now)
        expectEqual(short.previous?.listens, 0, "本机算榜: 历史不到两年时近一年的上一期是空的")
        expectEqual(short.comparablePrevious == nil, true, "本机算榜: 上一期一次收听都没有同 Last.fm 不比(不出名次升降)")
    }

    // ---- 服务端补 MBID、封面 ----
    do {
        let server = [ListenBrainzStats.Row(name: "晴天", artist: "周杰倫", count: 9, mbid: "rec-1", caaReleaseMBID: "rel-1"),
                      ListenBrainzStats.Row(name: "No ID", artist: "Nobody", count: 3)]
        let later = [ListenBrainzStats.Row(name: "晴天", artist: "周杰伦", count: 2, mbid: "rec-2")]
        let index = L.serverIndex(kind: "tracks", rows: [server, later])
        expectEqual(index.count, 1, "补 MBID: 没有 MBID、封面的服务端行不收,同一首只收一次")
        expectEqual(L.enrichment(kind: "tracks", artist: "周杰伦", name: "晴天", variants: [], index: index)?.mbid, "rec-1",
                    "补 MBID: 繁简不同也认得出,先给的那份优先")
        expectEqual(L.enrichment(kind: "tracks", artist: "Somebody", name: "Else",
                                 variants: [ChartRow(artist: "周杰倫", name: "晴天", playcount: 1)], index: index)?.caaReleaseMBID,
                    "rel-1", "补 MBID: 显示的写法查不到时按并进来的写法查")
        expectEqual(L.enrichment(kind: "tracks", artist: "Nobody", name: "No ID", variants: [], index: index) == nil, true,
                    "补 MBID: 查不到 nil")
        let artists = L.serverIndex(kind: "artists", rows: [[ListenBrainzStats.Row(name: "Jay Chou", artist: "", count: 4, mbid: "art-1")]])
        let withIDs = L.withMBIDs([ListenBrainzStats.Row(name: "jay chou", artist: "", count: 2),
                                   ListenBrainzStats.Row(name: "Someone", artist: "", count: 1)], kind: "artists", index: artists)
        expectEqual(withIDs.map { $0.mbid ?? "-" }, ["art-1", "-"], "补 MBID: 歌手行按歌手键查(大小写不算)")
        expectEqual(withIDs.map { L.canonicalArtistName($0, index: artists) ?? "-" }, ["Jay Chou", "-"],
                    "规范名: 歌手行查得到服务端那一行的写法")
        expectEqual(L.canonicalArtistName(ListenBrainzStats.Row(name: "Jay Chou", artist: "", count: 1), index: [:]) == nil, true,
                    "规范名: 没有服务端统计时 nil")
        let albums = L.serverIndex(kind: "albums", rows: [[ListenBrainzStats.Row(name: "Parade", artist: "Prince", count: 4, mbid: "rg-1",
                                                                                 caaReleaseMBID: "rel-9")]])
        expectEqual(L.enrichment(kind: "albums", artist: "Prince", name: "Parade (Remastered)", variants: [], index: albums)?.mbid, "rg-1",
                    "补 MBID: 专辑按专辑族键查(再版尾巴不算)")
    }

    // ---- 补号表落盘:重启后不开页面,本机算的榜照样带 MBID、封面(12 章决策 142) ----
    do {
        let overall = [ListenBrainzStats.Row(name: "晴天", artist: "周杰倫", count: 9, mbid: "rec-1", caaReleaseMBID: "rel-1",
                                             artistMBIDs: ["art-1"], credits: ["周杰倫"]),
                       ListenBrainzStats.Row(name: "No ID", artist: "Nobody", count: 3)]
        let week = [ListenBrainzStats.Row(name: "晴天", artist: "周杰倫", count: 2, mbid: "rec-x"),
                    ListenBrainzStats.Row(name: "稻香", artist: "周杰伦", count: 1, caaReleaseMBID: "rel-2")]
        let old = [L.StoredRow(ListenBrainzStats.Row(name: "以前", artist: "某人", count: 1, mbid: "rec-old"))]
        let stored = L.storedServerRows([overall, week], previous: old, limit: 10)
        expectEqual(stored.map(\.name), ["晴天", "稻香", "以前"], "补号表落盘: 只收带 MBID 或封面的行,同署名同名先见到的为准,上回的接在后面")
        expectEqual(L.storedServerRows([overall, week], previous: old, limit: 2).map(\.name), ["晴天", "稻香"], "补号表落盘: 按条数封顶,手上的优先")
        let data = (try? JSONEncoder().encode(stored)) ?? Data()
        let reloaded = ((try? JSONDecoder().decode([L.StoredRow].self, from: data)) ?? []).map(\.row)
        expectEqual(reloaded.first.map { [$0.mbid ?? "", $0.caaReleaseMBID ?? "", $0.artistMBIDs.joined()] }, ["rec-1", "rel-1", "art-1"],
                    "补号表落盘: 往返后 MBID、封面、署名 MBID 都在")
        let local = [ListenBrainzStats.Row(name: "晴天", artist: "周杰伦", count: 5), ListenBrainzStats.Row(name: "稻香", artist: "周杰伦", count: 4)]
        let fresh = L.serverIndex(kind: "tracks", rows: [overall, week])
        let restarted = L.serverIndex(kind: "tracks", rows: [reloaded])
        expectEqual(L.withMBIDs(local, kind: "tracks", index: restarted).map { "\($0.mbid ?? "-")/\($0.caaReleaseMBID ?? "-")" },
                    L.withMBIDs(local, kind: "tracks", index: fresh).map { "\($0.mbid ?? "-")/\($0.caaReleaseMBID ?? "-")" },
                    "补号表落盘: 重启后只有落盘那份,本机行补到的 MBID、封面跟服务端那份在手时一样")
        expectEqual(L.withMBIDs(local, kind: "tracks", index: restarted).first?.mbid, "rec-1", "补号表落盘: 重启后本机行带 MBID")
    }

    // ---- 接线契约 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            strippingCommentLines((try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "")
        }
        let model = code("lyrimuse/Settings/ListenBrainzChartsModel.swift")
        let service = code("lyrimuse/Settings/ListenBrainzStatsService.swift")
        let footprint = code("lyrimuse/ListeningFootprintView.swift")
        expectEqual(sourceHas(model, "var localMode: Bool { !debugComputing && owner.history.ready && owner.history.detailReady }"), true,
                    "本机算榜: 收听历史汇总建成、带逐次收听才切过去")
        expectEqual(sourceHas(model, "static let chartsVersion = 5"), true, "本机算榜: 缓存口径换代")
        let build = sourceBody("nonisolated static func buildLocal(_ i: LocalInput) -> LocalBuild {", in: model)
        expectEqual(sourceHas(build, "let comparable = t.comparablePrevious")
                    && sourceHas(build, "let overall = i.period == .overall ? nil : ListenBrainzLocalCharts.tally(i.aggregate, after: nil, through: nil)")
                    && sourceHas(build, "mergedArtistEntries(current: current, previous: previous, names: overall.map(pool), index: index,")
                    && sourceHas(build, "names: overall.map { Array($0.rows(i.kind.rawValue).prefix(ChartMerge.poolLimit)) })"), true,
                    "本机算榜: 上一期空的不比;三张榜的显示名都按全部档定")
        expectEqual(sourceHas(model, "canonical: { ListenBrainzLocalCharts.canonicalArtistName($0, index: index) }"), true,
                    "本机算榜: 歌手行带上服务端规范名交给引擎排显示名")
        expectEqual(sourceHas(sourceBody("func avatar(for e: ListeningChartEntry) -> URL? {", in: model),
                              "for n in Self.avatarNames(e) { if let u = artistAvatars[n] { return u } }")
                    && sourceHas(service, "func artistAvatar(_ entry: ListeningChartEntry) -> URL? { chartsModel.avatar(for: entry) }")
                    && !sourceHas(model, "resolveAvatars(names: entries.prefix"), true,
                    "本机算榜: 头像按显示名和并进来的写法依次找,补头像也按行补")
        expectEqual(sourceHas(sourceBody("func listens(_ period: ListeningChartPeriod) -> Int? {", in: model),
                              "if localMode { return localListens[period.rawValue] }"), true,
                    "本机算榜: 卡底合计是窗口里的收听数,不设下限")
        expectEqual(sourceHas(model, "if !local, case .success(.ready) = current.map(\\.outcome), let prev = range.previous {")
                    && sourceHas(model, "if local { refreshLocal(key: key, force: force) } else { refreshActivity(period, force: force) }"),
                    true, "本机算榜: 服务端只取当期补 MBID,不取上一期和收听合计")
        expectEqual(sourceHas(sourceBody("private func finishChart(", in: model), "if localMode {\n            loading.remove(key)"), true,
                    "本机算榜: 服务端回来的统计不盖本机算的榜")
        let apply = sourceBody("private func apply(_ cache: Cache?, user: String, epoch e: Int) {", in: model)
        expectEqual(sourceHas(model, "var serverRows: [String: [ListenBrainzLocalCharts.StoredRow]]?")
                    && sourceHas(model, "serverRows: storedServerRows.isEmpty ? nil : storedServerRows)")
                    && sourceHas(apply, "for (k, v) in cache.serverRows ?? [:] where storedServerRows[k] == nil && !v.isEmpty {")
                    && sourceHas(apply, "for key in Set(localStamps.keys).union(charts.keys) { refreshLocal(key: key, force: restored || localStamps[key] == nil) }"),
                    true, "补号表落盘: 存进榜单缓存,读回后缓存里的榜立刻按它重算(停播页、灵动岛读的就是这份)")
        expectEqual(sourceHas(sourceBody("private func serverLists(_ kind: ListeningChartKind) -> [[ListenBrainzStats.Row]] {", in: model),
                              "+ [(storedServerRows[kind.rawValue] ?? []).map(\\.row)]")
                    && sourceHas(model, "server: serverLists(kind),") && sourceHas(model, "serverTracks: serverLists(.tracks),")
                    && sourceHas(sourceBody("private func finishChart(", in: model), "storeServerRows(kind: kind)"), true,
                    "补号表落盘: 本机算榜补号垫上落盘那份,服务端回来就换新")
        expectEqual(sourceHas(sourceBody("func historyChanged() {", in: model), "prefetchServerRowsIfMissing()")
                    && sourceHas(sourceBody("private func prefetchServerRowsIfMissing() {", in: model),
                                 "fetchServerChart(kind: kind, period: .overall)"), true,
                    "补号表落盘: 一种统计一份补号行都没有时后台取一次全部档,不等界面点到")
        expectEqual(sourceHas(sourceBody("private func prefetchServerRowsIfMissing() {", in: model),
                              "if kinds.contains(.artists) { kinds.insert(.tracks) }"), true,
                    "补号表落盘: 手上有歌手榜就连歌曲统计一起补(歌手展开行的录音 MBID)")
        expectEqual(sourceHas(sourceBody("func historyIndexChanged() {", in: service), "chartsModel.historyChanged()"), true,
                    "本机算榜: 汇总换版就重算")
        expectEqual(sourceHas(service, "func chartPeriodName(_ period: ListeningChartPeriod) -> String { chartsModel.localMode ? period.displayName : period.naturalName }")
                    && sourceHas(service, "var footprintNaturalSpans: Bool { !chartsModel.localMode }"), true,
                    "本机算榜: 档名、收听时段跟着换成往回数")
        expectEqual(sourceHas(service, "chartsModel.debugComputing || chartsModel.localMode ? nil : chartsModel.meta[ListenBrainzChartsModel.key(kind, period)]?.lastUpdated"),
                    true, "本机算榜: 没有「统计更新于」")
        let refreshRegions = sourceBody("func refreshRegions(force: Bool = false) {", in: model)
        expectEqual(sourceHas(refreshRegions, "refreshLocalRegions(force: force)") && sourceHas(refreshRegions, "if regionsLocal { return }")
                    && sourceHas(model, "var shownRegions: [String: ArtistRegions.Period] { regionsLocal ? localRegions : regions }")
                    && sourceHas(service, "var artistRegions: [String: ArtistRegions.Period] { chartsModel.debugComputing ? [:] : chartsModel.shownRegions }"),
                    true, "本机算榜: 歌手地区换成引擎按本机歌手榜汇总的那份,出来之前服务端那份垫着")
        let regionsInput = sourceBody("nonisolated static func writeRegionsInput(_ i: RegionsInput) -> Bool {", in: model)
        expectEqual(sourceHas(regionsInput, "let from = ListenBrainzLocalCharts.bounds(period: key, now: i.now).from")
                    && sourceHas(regionsInput, "periods[key] = pool(tally, ListenBrainzStats.artistRegionsPoolCount)")
                    && sourceHas(regionsInput, "names: pool(overall, ListenBrainzStats.artistPoolCount),")
                    && sourceHas(regionsInput, "FileIO.read(i.url) != data"), true,
                    "本机算榜: 歌手地区三档窗口同榜单、显示名按全部档定,内容没变不写(引擎按修改时刻判断重算)")
        expectEqual(sourceHas(sourceBody("func historyChanged() {", in: model), "if localRegionsStamp != nil { refreshLocalRegions(force: false) }")
                    && sourceHas(sourceBody("func aliasTablesChanged() {", in: model), "if localRegionsStamp != nil { refreshLocalRegions(force: true) }"),
                    true, "本机算榜: 汇总换版、别名表换代时歌手地区跟着重写输入")
        expectEqual(sourceHas(service, "chartsModel.regionsLocal ? nil : chartsModel.regionsMeta[ArtistRegions.period(for: span)]?.lastUpdated")
                    && !sourceHas(footprint, "regionsSpanNote") && !sourceHas(footprint, "按 UTC 时间的自然"), true,
                    "本机算榜: 歌手地区同 Last.fm 那张卡,没有「统计更新于」和按自然月年的 ⓘ")
    }

    // ---- 引擎读这份缓存推网页中继的历史 Top10(样例 shared/testdata/listenbrainz-charts-cache.json,引擎测试读同一份) ----
    do {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func text(_ rel: String) -> String {
            strippingCommentLines((try? String(contentsOf: repo.appendingPathComponent(rel), encoding: .utf8)) ?? "")
        }
        let model = text("lyrimuse/Sources/lyrimuse/Settings/ListenBrainzChartsModel.swift")
        let entries = text("lyrimuse/Sources/lyrimuse/Settings/ListeningChartModels.swift")
        let engine = text("lyrimuse-engine/lbtopartistswarm.go")
        let sample = (try? Data(contentsOf: repo.appendingPathComponent("shared/testdata/listenbrainz-charts-cache.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let version = sample["chartsVersion"] as? Int ?? -1
        expectEqual(sourceHas(model, "static let chartsVersion = \(version)") && sourceHas(engine, "const lbChartsCacheVersion = \(version)"), true,
                    "中继 Top10: 样例、App、引擎的缓存口径版本一致(App 换代时引擎和样例一起改)")
        expectEqual(sourceHas(model, "private static let cacheURL = LyrimusePaths.cacheFile(\"lyrimuse-listenbrainz-charts-cache.json\")")
                    && sourceHas(engine, "cacheFilePath(clientName + \"-listenbrainz-charts-cache.json\")"), true,
                    "中继 Top10: 引擎读的就是 App 写的那份缓存")
        expectEqual(sourceHas(sourceBody("private struct Cache: Codable {", in: model), "var user: String\n        var charts: [String: [ListeningChartEntry]]")
                    && sourceHas(sourceBody("struct ListeningChartEntry: Identifiable, Equatable, Codable {", in: entries), "let rank: Int\n    let name: String")
                    && sourceHas(entries, "let playcount: Int")
                    && sourceHas(model, "static func key(_ kind: ListeningChartKind, _ period: ListeningChartPeriod) -> String { \"\\(kind.rawValue)|\\(period.rawValue)\" }")
                    && sourceHas(entries, "case artists, albums, tracks") && sourceHas(entries, "overall = \"overall\""), true,
                    "中继 Top10: 引擎认的字段名(user / chartsVersion / charts / rank / name / playcount)和档名 artists|overall 没变")
        let overall = (sample["charts"] as? [String: Any])?["artists|overall"] as? [[String: Any]] ?? []
        expectEqual(sample["user"] is String && overall.count > 10 && overall.allSatisfy { $0["name"] is String && $0["playcount"] is Int && $0["rank"] is Int }, true,
                    "中继 Top10: 样例里全部档歌手榜超过十行、每行有名次 / 名字 / 收听数")
    }
}
