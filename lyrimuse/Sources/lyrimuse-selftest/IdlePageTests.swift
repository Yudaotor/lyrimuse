import LyrimuseCore
import Foundation

// 停播页:第 N 次听换算 / 收听总览 / 选句 / 平台链接。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里(顺序执行,失败只计
// 数不中断)。要开新的一组见 main.swift 顶部说明。

private typealias G = KugouEditorialInfo
private typealias K = KuwoEditorialInfo
private typealias P = PlatformLinks
private typealias Q = LyricQuotePicker

@MainActor
func runIdlePageTests() {
    // MARK: - 停播页:「你的常听」口径、30 天日均、唱片墙分格
    do {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 1, minute: 20))!
        expectEqual(IdleListeningStats.weekWindowStart(today: today, calendar: cal),
                    cal.date(from: DateComponents(year: 2026, month: 12, day: 9))!,
                    "你的常听: 窗口从今天往回 7 个自然日的零点起(同「近 7 天」)")
        expectEqual(IdleListeningStats.windowAverage([0, 3, 4]), 2, "30 天日均: 图上这几天的平均,四舍五入")
        expectEqual(IdleListeningStats.windowAverage([0, 0]) == nil && IdleListeningStats.windowAverage([]) == nil, true,
                    "30 天日均: 全 0 或没数据时不画虚线")

        let tally = IdleListeningStats.artistTally(["Prince", "方大同", "Prince", " ", "陶喆", "方大同", "Prince"])
        expectEqual(tally.map { "\($0.name)=\($0.count)" }, ["Prince=3", "方大同=2", "陶喆=1"],
                    "你的常听: 逐条数歌手写法,空名不计,同数按先出现的排")
        let rows = [("Prince", 48), ("方大同", 44), ("陶喆", 14), ("Michael Jackson", 7), ("Other", 2)]
        expectEqual(IdleListeningStats.topArtists(rows, count: { $0.1 }, weekTotal: 124).map(\.0),
                    ["Prince", "方大同", "陶喆", "Michael Jackson"], "你的常听: 取前 4 位")
        expectEqual(IdleListeningStats.topArtists(rows, count: { $0.1 }, weekTotal: 100).isEmpty, true,
                    "你的常听: 几位加起来超过「近 7 天」时说明口径不一,整行不画")
        expectEqual(IdleListeningStats.topArtists(rows, count: { $0.1 }, weekTotal: nil).isEmpty, true,
                    "你的常听: 没有「近 7 天」时不画")
        expectEqual(IdleListeningStats.topArtists([("A", 0), ("B", 3)], count: { $0.1 }, weekTotal: 3).map(\.0), ["B"],
                    "你的常听: 0 次的不上")

        func track(_ title: String, _ artist: String, _ album: String?, _ minute: Int) -> ListeningRecentTrack {
            ListeningRecentTrack(dup: nil, title: title, artist: artist, album: album, imageURL: nil,
                                 date: Date(timeIntervalSince1970: 1_796_745_600 + Double(minute) * 60))
        }
        let page = [track("Kiss", "Prince", "Parade", 50), track("Darling Nikki", "Prince", "Purple Rain", 40),
                    track("Mountains", "Prince", "Parade ", 30), track("Single", "陶喆", nil, 20),
                    track("Single", "陶喆", "", 10), track("Other", "陶喆", nil, 5)]
        let tiles = RecentAlbumWall.tiles(page, range: 0..<page.count)
        expectEqual(tiles.map { "\($0.album ?? "-")|\($0.rows)" },
                    ["Parade|[0, 2]", "Purple Rain|[1]", "-|[3, 4]", "-|[5]"],
                    "唱片墙: 同一天同专辑并一格(专辑名首尾空白不算差别),没写专辑的按同一首并,格子按最近一次收听排")
        expectEqual(tiles.map(\.plays) + [tiles[0].latest, tiles[0].earliest, RecentAlbumWall.albumCount(tiles)],
                    [2, 1, 2, 1, 0, 2, 2], "唱片墙: 格子的次数、最近 / 最早一行,组头只数专辑格")
        expectEqual(RecentAlbumWall.tiles(page, range: 1..<3).map(\.rows), [[1], [2]], "唱片墙: 只并 range 里的行")
    }

    // MARK: - 停播页:唱片墙按卡片大小摆满、按格子翻页(RecentAlbumWall.Layout / page)
    do {
        expectEqual([RecentAlbumWall.Layout(width: 600, height: 0).columns, RecentAlbumWall.Layout(width: 500, height: 0).columns,
                     RecentAlbumWall.Layout(width: 100, height: 0).columns, RecentAlbumWall.Layout(width: 2000, height: 0).columns], [5, 4, 1, 17],
                    "唱片墙布局: 列数 = 一格至少 104、格距 14 摆得下几格")
        expectEqual([RecentAlbumWall.Layout(width: 600, height: 0).tile, RecentAlbumWall.Layout(width: 100, height: 0).tile, RecentAlbumWall.Layout(width: 220, height: 0).tile],
                    [108, 100, 200], "唱片墙布局: 格宽平分整行、最多 200")
        // 600 宽 5 列、格高 108+37;三天各 7、3、12 格。
        let counts = [7, 3, 12]
        let short = RecentAlbumWall.Layout(width: 600, height: 400), tall = RecentAlbumWall.Layout(width: 600, height: 800)
        func walk(_ layout: RecentAlbumWall.Layout) -> [RecentAlbumWall.Page] {
            var pages: [RecentAlbumWall.Page] = [], anchor = 0
            while pages.count < 50 {
                let p = RecentAlbumWall.page(containing: anchor, dayTileCounts: counts, layout: layout)
                pages.append(p)
                guard p.filled else { break }
                anchor = p.tiles.upperBound
            }
            return pages
        }
        let pages = walk(short)
        expectEqual(pages.map(\.tiles), [0 ..< 7, 7 ..< 15, 15 ..< 22], "唱片墙分页: 一页摆到高度用完(组头 + 整行),下一天摆不下一行就翻页")
        expectEqual(pages.map(\.filled) + [pages.last!.missingTiles > 0], [true, true, false, true],
                    "唱片墙分页: 格子不够摆满最后一页时报没摆满、还差几格(找服务补取)")
        let tiles = pages.flatMap { Array($0.tiles) }
        expectEqual(tiles == Array(0 ..< 22) && pages.map(\.index) == [0, 1, 2], true,
                    "唱片墙分页: 按格子翻页,每格只在一页出现、一格不漏")
        expectEqual(pages.map(\.previousStart), [nil, 0, 7], "唱片墙分页: 上一页的第一格,往回翻回到同一页")
        expectEqual(walk(tall).map(\.tiles), [0 ..< 15, 15 ..< 22], "唱片墙分页: 窗口变高一页摆得多")
        expectEqual([RecentAlbumWall.page(containing: 9, dayTileCounts: counts, layout: tall).tiles, RecentAlbumWall.page(containing: 9, dayTileCounts: counts, layout: short).tiles],
                    [0 ..< 15, 7 ..< 15], "唱片墙分页: 高度变了翻到含当前第一格的那页,变回原高度还是原来那页")
        expectEqual(RecentAlbumWall.page(containing: 30, dayTileCounts: counts, layout: short).tiles, 15 ..< 22, "唱片墙分页: 锚点超出手上的格子停在最后一页")
        let tiny = walk(RecentAlbumWall.Layout(width: 600, height: 10))
        expectEqual(tiny.map(\.tiles), [0 ..< 5, 5 ..< 7, 7 ..< 10, 10 ..< 15, 15 ..< 20, 20 ..< 22], "唱片墙分页: 再矮一页也摆一行,翻得动")
        expectEqual(RecentAlbumWall.pageCount(dayTileCounts: counts, layout: short), 3, "唱片墙分页: 取到头时的总页数")
        expectEqual(RecentAlbumWall.slices(5 ..< 12, dayTileCounts: counts), [RecentAlbumWall.Slice(day: 0, tiles: 5 ..< 7), RecentAlbumWall.Slice(day: 1, tiles: 0 ..< 3), RecentAlbumWall.Slice(day: 2, tiles: 0 ..< 2)],
                    "唱片墙分页: 一页里各天占的格子,切开的那天只摆本页那几格")
        expectEqual([RecentAlbumWall.rowsWanted(rows: 40, tiles: 10, missingTiles: 5), RecentAlbumWall.rowsWanted(rows: 40, tiles: 10, missingTiles: 50),
                     RecentAlbumWall.rowsWanted(rows: 0, tiles: 0, missingTiles: 1)], [60, 140, 20],
                    "唱片墙补取: 按每格平均几条估还差几条,一次补 20~100 条")

        // 拆天:一天摆不完时这一页先摆整行,下一页接着摆、组头写接续;条数只写在这天开头那段。
        let headers = pages.map { p in
            RecentAlbumWall.slices(p.tiles, dayTileCounts: counts).map { RecentAlbumWall.header($0, closed: $0.day < counts.count - 1) }
        }
        expectEqual(headers, [[.dateWithTotals], [.dateWithTotals, .date], [.continued]],
                    "唱片墙组头: 取全的那天开头那段写条数(切开了也写),下一页接着摆的那段写接续,还没取全的那天只写日期")
        expectEqual(RecentAlbumWall.slices(15 ..< 22, dayTileCounts: counts).map(\.continues) + RecentAlbumWall.slices(7 ..< 15, dayTileCounts: counts).map(\.continues),
                    [true, false, false], "唱片墙组头: 这一天前面几格在上一页时算接续")
        expectEqual([RecentAlbumWall.page(containing: 0, dayTileCounts: [10], layout: RecentAlbumWall.Layout(width: 600, height: 335)).tiles,
                     RecentAlbumWall.page(containing: 0, dayTileCounts: [10], layout: RecentAlbumWall.Layout(width: 600, height: 334)).tiles],
                    [0 ..< 10, 0 ..< 5], "唱片墙分页: 页底不算天与天之间的格距,高度正好够组头加两行就摆两行")
        let orphan = RecentAlbumWall.Layout(width: 600, height: 300)
        expectEqual([RecentAlbumWall.page(containing: 0, dayTileCounts: [5, 5], layout: orphan).tiles, RecentAlbumWall.page(containing: 5, dayTileCounts: [5, 5], layout: orphan).tiles],
                    [0 ..< 5, 5 ..< 10], "唱片墙分页: 页底放得下下一天的组头、放不下它的一行时不摆组头,整天挪到下一页")

        // 守卫:各种宽高、各种每天格数下一页页翻到底,格子按顺序每格只出现一次;每页算出的高度不超过可用高度(只有一行时除外),
        // 而且是贪心摆满的:下一行(或下一天的组头加一行)真放不下才翻页;一天只在页尾被切开,切口在整行上。
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func roll(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % n
        }
        var guardFailures: [String] = []
        for width in [300.0, 600.0, 1000.0] {
            for height in stride(from: 120.0, through: 900.0, by: 37.0) {
                let layout = RecentAlbumWall.Layout(width: width, height: height), cols = layout.columns
                let days = (0 ..< 6).map { _ in 1 + roll(23) }
                let total = days.reduce(0, +)
                var seen: [Int] = [], anchor = 0
                for _ in 0 ..< 200 {
                    let p = RecentAlbumWall.page(containing: anchor, dayTileCounts: days, layout: layout)
                    seen += Array(p.tiles)
                    let parts = RecentAlbumWall.slices(p.tiles, dayTileCounts: days)
                    var used = 0.0
                    for (i, part) in parts.enumerated() {
                        let rows = (part.tiles.count + cols - 1) / cols
                        used += RecentAlbumWall.Layout.headerHeight + Double(rows) * layout.tileHeight + Double(rows - 1) * RecentAlbumWall.Layout.spacing
                        if i < parts.count - 1 { used += RecentAlbumWall.Layout.dayGap }
                        if part.tiles.lowerBound % cols != 0 { guardFailures.append("\(width)x\(height) \(days) 切口不在整行上 \(part)") }
                        if i < parts.count - 1, part.tiles.upperBound != days[part.day] { guardFailures.append("\(width)x\(height) \(days) 页中间的一天没摆完 \(part)") }
                    }
                    let oneRow = parts.count == 1 && parts[0].tiles.count <= cols
                    if used > layout.height, !oneRow { guardFailures.append("\(width)x\(height) \(days) 第 \(p.index + 1) 页超高 \(used)") }
                    if p.filled, p.tiles.upperBound < total, let last = parts.last {
                        let next = last.tiles.upperBound < days[last.day]
                            ? used + RecentAlbumWall.Layout.spacing + layout.tileHeight
                            : used + RecentAlbumWall.Layout.dayGap + RecentAlbumWall.Layout.headerHeight + layout.tileHeight
                        if next <= layout.height { guardFailures.append("\(width)x\(height) \(days) 第 \(p.index + 1) 页没摆满") }
                    }
                    guard p.filled, p.tiles.upperBound < total else { break }
                    anchor = p.tiles.upperBound
                }
                if seen != Array(0 ..< total) { guardFailures.append("\(width)x\(height) \(days) 翻页重复或漏格") }
                if RecentAlbumWall.pageCount(dayTileCounts: days, layout: layout) != RecentAlbumWall.page(containing: total - 1, dayTileCounts: days, layout: layout).index + 1 {
                    guardFailures.append("\(width)x\(height) \(days) 总页数跟翻到底的页数不一致")
                }
            }
        }
        expectEqual(guardFailures.prefix(5).joined(separator: "\n"), "", "唱片墙分页(守卫): 各种宽高下拆天翻页不重复不漏、不超高、摆满才翻、切口在整行上")

        // 视图契约:唱片墙按同一份布局常量摆(算页和画出来对得上),不走列表那条按条数的翻页。
        let panel = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/RecentListensPanel.swift"), encoding: .utf8)) ?? ""
        let wall = sourceBody("private func albumWallPage(_ feed: ListeningWallRows, size: CGSize) -> some View {", in: panel)
        let tileBody = sourceBody("private func albumTile(_ tile: RecentAlbumWall.Tile, rows: [ListeningRecentTrack], dayID: String, size: CGFloat) -> some View {", in: panel)
        expectEqual(sourceHas(panel, "if style == .list, stats.recentTotalPages > 1 {")
                    && sourceHas(wall, "RecentAlbumWall.page(containing: anchor, dayTileCounts: counts, layout: layout)")
                    && sourceHas(wall, "WindowPoll(\"recent-wall\", every: Self.wallRetryInterval) { if want > 0 { stats.extendWallRows(to: want) } }")
                    && !wall.contains("while !Task.isCancelled")
                    && sourceHas(sourceBody(".task(id: hub.currentService) {", in: panel), "wallAnchor = 0")
                    && sourceHas(wall, ".frame(height: RecentAlbumWall.Layout.headerTextHeight, alignment: .leading)\n.padding(.top, 10)\n.padding(.bottom, 8)")
                    && sourceHas(wall, "HStack(alignment: .top, spacing: RecentAlbumWall.Layout.spacing) {")
                    && sourceHas(wall, ".padding(.bottom, slice == slices.last ? 0 : RecentAlbumWall.Layout.dayGap)")
                    && sourceHas(wall, "RecentAlbumWall.header(slice, closed: slice.day < days.count - 1 || feed.exhausted)")
                    && sourceHas(panel, "case .continued: return String(format: L10n.t(\"%@（续）\"), day.label)")
                    && sourceHas(tileBody, ".frame(width: size, height: size)")
                    && sourceHas(tileBody, ".frame(height: RecentAlbumWall.Layout.titleHeight, alignment: .leading)\n.padding(.top, 7)")
                    && sourceHas(tileBody, ".frame(height: RecentAlbumWall.Layout.detailHeight, alignment: .leading)\n.padding(.top, 1)")
                    && !sourceHas(panel, "LazyVGrid("),
                    true, "唱片墙(契约): 组头、格子、字行、格距按 RecentAlbumWall.Layout 的尺寸摆,跟分页算的一致(页底那天不留格距);组头按 RecentAlbumWall.header 写接续;列表翻页条只在列表模式出;不够摆时隔一阵再补取;换数据源回第一页")

        let mini = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/MiniIdleStandby.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(sourceBody("@MainActor static func playedAtText(_ date: Date) -> String {", in: mini), "playedAtFormatter.string(from: date)")
                    && sourceHas(mini, "if let cached = playedAtFormatterCache, cached.id == locale.identifier { return cached.formatter }"),
                    true, "上次播放时刻(契约): 格式器按界面语言缓存,不每次重画新建")
        let hours = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/ListeningHoursView.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(sourceBody("@MainActor static var weekdayNames: [String] {", in: hours),
                              "if let cached = weekdayNamesCache, cached.id == locale.identifier { return cached.names }"),
                    true, "足迹星期名(契约): 按界面语言缓存,不每次重画新建格式器")

        // 唱片墙接续串:起串时那份第 1 页留在串里,进来几条新收听、第 1 页最旧那条被挤出去也接得上;超过一页才重起。
        do {
            func row(_ ts: Int) -> ListeningRecentTrack {
                ListeningRecentTrack(dup: nil, title: "t\(ts)", artist: "a", album: nil, imageURL: nil, date: Date(timeIntervalSince1970: TimeInterval(ts)))
            }
            let page1 = (91 ... 100).reversed().map(row)
            var chain = ListeningWallChain(head: [ListeningRecentTrack(dup: nil, title: "np", artist: "a", album: nil, imageURL: nil, date: nil)] + page1)!
            expectEqual([chain.newest, chain.oldest ?? -1], [100, 91], "唱片墙接续串: 起串时的第 1 页(不带时刻的正在播放不收)")
            chain.append((81 ... 90).reversed().map(row), exhausted: false)
            let after3 = (94 ... 103).reversed().map(row)
            let oldest3 = 94
            expectEqual(chain.continues(headOldest: Int64(oldest3)), true, "唱片墙接续串: 进来 3 条新收听仍接得上")
            expectEqual((after3 + chain.tail(below: Int64(oldest3))).map { Int($0.date!.timeIntervalSince1970) }, Array((81 ... 103).reversed()),
                        "唱片墙接续串: 被挤出第 1 页的 3 条从串里接上,不重不漏")
            expectEqual(chain.continues(headOldest: 101), false, "唱片墙接续串: 第 1 页最旧那条比串最新那条还新(超过一页)接不上")
            expectEqual(chain.continues(headOldest: 100), true, "唱片墙接续串: 正好挨着也接得上")
            expectEqual(chain.exhausted, false, "唱片墙接续串: 取满了不算到头")
            chain.append([row(80)], exhausted: true)
            expectEqual([chain.oldest ?? -1], [80], "唱片墙接续串: 补取的接在串尾")
            expectEqual(chain.exhausted, true, "唱片墙接续串: 没取满算到头")
            expectEqual(ListeningWallChain(head: []) == nil, true, "唱片墙接续串: 第 1 页空的不起串")
        }
    }

    // MARK: - 停播页:最近记录「第 N 次听」的换算(RecentPlayOrdinal,从 UI 下沉)
    do {
        // 站位的 playCountKey:跟真实那个(LastfmStatsService.playCountKey)同口径 —— 只
        // trim + 小写,**不折叠任何写法变体**。这正是测试的重点:表是按这把「不折叠」的尺子
        // 建的,而「比这一行更新的同曲收听」必须按 familyKey 的折叠族数,两把尺子不能混用。
        let key: (String, String) -> String = { a, t in
            (a.trimmingCharacters(in: .whitespaces) + "|" + t.trimmingCharacters(in: .whitespaces))
                .lowercased()
        }

        // 同一首歌连着听三次(列表倒序:最新在前),总数 10 → 10 / 9 / 8
        let three = [(artist: "方大同", title: "月亮代表我的心"),
                     (artist: "方大同", title: "月亮代表我的心"),
                     (artist: "方大同", title: "月亮代表我的心")]
        expectEqual(RecentPlayOrdinal.ordinals(rows: three,
                                               totals: [key("方大同", "月亮代表我的心"): 10],
                                               playCountKey: key),
                    [10, 9, 8], "第 N 次听:同一首连听三次逐次递减")

        // 回归「第 15 次听下面紧跟第 21 次听」那个缺陷:同一首歌的两种写法在
        // 表里是两个不同的 playCountKey(各自存着**整族合并后**的同一个总数),但它们属于同
        // 一个折叠族 —— 按 playCountKey 去数「更新的同曲收听」会一次都减不掉,两行显示同一
        // 个 N。必须按 familyKey 数,后面那行才会 −1。
        let twoForms = [(artist: "周杰倫", title: "一路向北"),
                        (artist: "周杰伦", title: "一路向北")]
        expectEqual(RecentPlayOrdinal.ordinals(
            rows: twoForms,
            totals: [key("周杰倫", "一路向北"): 16, key("周杰伦", "一路向北"): 16],
            playCountKey: key),
                    [16, 15], "第 N 次听:繁简两种写法同页时按折叠族递减,不是两行同一个 N")

        // 查不到总数 → nil(宁可不显示)
        expectEqual(RecentPlayOrdinal.ordinals(rows: [(artist: "无名", title: "无此曲")],
                                               totals: [:], playCountKey: key),
                    [nil], "第 N 次听:表里没有这首就不显示")

        // 竞态:窗口里的同族收听比总数还多 → 算出 ≤0 的位置一律 nil,不显示「第 0 次」
        expectEqual(RecentPlayOrdinal.ordinals(rows: three,
                                               totals: [key("方大同", "月亮代表我的心"): 2],
                                               playCountKey: key),
                    [2, 1, nil], "第 N 次听:算出 ≤0 时留空,不显示错的")
    }

    // MARK: - 最近记录:连续听同一首折成一组(RecentRepeatRuns)
    do {
        let rows = [(artist: "周深", title: "奔赴超无限"),
                    (artist: "周杰倫", title: "一路向北"),
                    (artist: "周杰伦", title: "一路向北"),   // 繁简两种写法:同一首
                    (artist: "周杰伦", title: "一路向北"),
                    (artist: "陶喆", title: "爱很简单"),
                    (artist: "周杰伦", title: "一路向北")]  // 中间隔了别的歌:另起一组
        expectEqual(RecentRepeatRuns.runs(rows: rows), [0..<1, 1..<4, 4..<5, 5..<6],
                    "连续同曲:按折叠族连续合并,繁简算同一首,隔开的不合并")
        expectEqual(RecentRepeatRuns.runs(rows: []), [], "连续同曲:空列表")
        expectEqual(RecentRepeatRuns.runs(rows: [(artist: "陶喆", title: "爱很简单")]), [0..<1],
                    "连续同曲:单行就是一个长度 1 的区间")
        expectEqual(RecentRepeatRuns.runs(rows: Array(repeating: (artist: "陶喆", title: "爱很简单"), count: 3)),
                    [0..<3], "连续同曲:整页都是同一首时只有一组")
    }

    // MARK: - 停播页:收听总览的派生算术(IdleListeningStats)
    do {
        let cal = Calendar.current
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let dayKey: (Date) -> String = { fmt.string(from: $0) }
        // 固定时刻,断言不随运行日漂移
        let today = Date(timeIntervalSince1970: 1_787_000_000)
        func off(_ n: Int) -> String { dayKey(cal.date(byAdding: .day, value: n, to: today)!) }

        let counts = [off(0): 5, off(-1): 3, off(-3): 7]
        expectEqual(IdleListeningStats.series(dailyCounts: counts, endingAt: today, days: 5,
                                              calendar: cal, dayKey: dayKey),
                    [0, 7, 0, 3, 5], "走势序列:正序、缺的天补 0(桶只存非零天)")

        // 环比:前一个 7 天 100 → 最近 7 天 113
        let wow = IdleListeningStats.weekOverWeekDelta(
            dailyCounts: [off(-13): 100, off(-6): 113], today: today, calendar: cal, dayKey: dayKey)
        expectEqual(wow.map { Int(($0 * 100).rounded()) } ?? -999, 13, "环比:113 比 100 = +13%")
        expectEqual(IdleListeningStats.weekOverWeekDelta(
            dailyCounts: [off(-2): 5], today: today, calendar: cal, dayKey: dayKey) == nil,
                    true, "环比:上一个 7 天为 0 时不给百分比(不显示 ∞/0%)")

        // lastSevenDays:界面上「近 7 天」的数值从 API 的滚动 168 小时改成
        // 这个自然日对齐口径,为的是跟紧挨着的环比百分比同源(两处显示同一个名字的数字,
        // 口径必须一致)。
        expectEqual(IdleListeningStats.lastSevenDays(
            dailyCounts: [off(0): 5, off(-1): 3, off(-6): 7, off(-7): 999],
            today: today, calendar: cal, dayKey: dayKey),
                    15, "近7天:只数今天往回 7 个自然日(第 8 天的 999 不计入)")
        expectEqual(IdleListeningStats.lastSevenDays(
            dailyCounts: [off(-1): 3], today: today, todayCount: 20,
            calendar: cal, dayKey: dayKey),
                    23, "近7天:今天那一格用实时值补(桶里没有今天)")
        expectEqual(IdleListeningStats.lastSevenDays(
            dailyCounts: [off(0): 999, off(-1): 3], today: today, todayCount: 20,
            calendar: cal, dayKey: dayKey),
                    23, "近7天:今天以实时值为准,不跟桶里的值相加")

        // todayCount:桶同步到昨天为止,今天那一格通常不存在。不补的话今天
        // 被当成 0 计进最近 7 天,把环比系统性拉低——走势图早就在补这一格,这里以前没补。
        expectEqual(IdleListeningStats.weekOverWeekDelta(
            dailyCounts: [off(-13): 100, off(-6): 100], today: today,
            calendar: cal, dayKey: dayKey).map { Int(($0 * 100).rounded()) } ?? -999,
                    0, "环比:不传 todayCount 时今天算 0(维持旧行为)")
        expectEqual(IdleListeningStats.weekOverWeekDelta(
            dailyCounts: [off(-13): 100, off(-6): 100], today: today, todayCount: 20,
            calendar: cal, dayKey: dayKey).map { Int(($0 * 100).rounded()) } ?? -999,
                    20, "环比:补上今天的实时值(100+20 比 100 = +20%)")
        // 只盖今天那一格,历史那些天桶里是权威的,不能被顺手改掉。
        expectEqual(IdleListeningStats.weekOverWeekDelta(
            dailyCounts: [off(-13): 100, off(-6): 100, off(0): 999], today: today, todayCount: 20,
            calendar: cal, dayKey: dayKey).map { Int(($0 * 100).rounded()) } ?? -999,
                    20, "环比:今天那一格以实时值为准,不是跟桶里的值相加")

        expectEqual(IdleListeningStats.dailyAverage(dailyCounts: ["a": 1, "b": 4])?.average, 3,
                    "日均:5 ÷ 2 四舍五入")
        expectEqual(IdleListeningStats.dailyAverage(dailyCounts: ["a": 1, "b": 4])?.days, 2,
                    "有记录天数 = 桶里的键数")
        expectEqual(IdleListeningStats.dailyAverage(dailyCounts: [:]) == nil, true,
                    "空桶:算不出日均")

        // 走势图要按下标反查「这一根是哪天」(标峰值日期 / 悬停读数)。日期序列必须跟 series
        // **同一套对齐口径**,否则图上第 N 根和报出来的日期会错位。
        let ds = IdleListeningStats.days(endingAt: today, days: 5, calendar: cal)
        expectEqual(ds.count, 5, "日期序列:长度与 series 一致")
        expectEqual(ds.map(dayKey), (-4 ... 0).map(off), "日期序列:正序、末位是今天,与 series 对齐")

    }

    // MARK: - 停播页:选句(LyricQuotePicker,现象是「经常只显示半句」后重做)
    do {
        func L(_ ms: Int, _ t: String) -> LyricQuotePicker.Line {
            LyricQuotePicker.Line(timeMs: ms, text: t)
        }

        // 核心回归:一句话被拆到两行上时必须并回来。单摆「我们」没有任何意义,
        // 这正是现象是的形状(LRC 的行是打轴单位、不是句子单位)。
        expectEqual(Q.phrases([L(20_000, "我们"), L(20_800, "都有难忘的回忆"),
                               L(28_000, "这一句自己就能站住不必再并")]),
                    [["我们", "都有难忘的回忆"], ["这一句自己就能站住不必再并"]],
                    "选句:碎片行并回整句,本身成话的行不动它")

        // 以悬挂词(在)结尾的行,并上下一行之后就完整了 —— 这是「修好」而不是「弃用」
        expectEqual(Q.phrases([L(0, "我把所有的回忆都留在"), L(9_000, "另一个夏天的午后阳光里")]),
                    [["我把所有的回忆都留在", "另一个夏天的午后阳光里"]],
                    "选句:悬挂结尾能并到下一行就并,不直接丢")

        // 并不上(整首只有这一行)时宁可整条弃用,绝不摆一句以「在」结尾的半句
        expectEqual(Q.phrases([L(0, "我把所有的回忆都留在")]), [],
                    "选句:修不好的悬挂结尾整条弃用")

        // 以附着成分开头 = 这是被切下来的尾巴
        expectEqual(Q.phrases([L(0, "的时候我们都还很年轻啊")]), [],
                    "选句:以「的」开头的尾巴不摆")

        // 噪音:段落标记 / 字符复读 / 整行括号伴唱
        expectEqual(Q.phrases([L(0, "Rap2："), L(1_000, "面面面面面"),
                               L(2_000, "（和声重复的伴唱）"), L(3_000, "这一句是正常的歌词内容")]),
                    [["这一句是正常的歌词内容"]],
                    "选句:段落标记/复读/括号伴唱全部挡掉")

        // 「歌名 - 歌手」被当正文存进来的抬头行。判据收得很窄:整行归一化后**正好等于**
        // 歌名+歌手才算,不能用「包含歌名」——那会把《成都》里「如果你正好在成都」一起杀掉。
        expectEqual(Q.phrases([L(0, "天气先生 - 方大同"), L(4_000, "这一句是正常的歌词内容")],
                              trackTitle: "天气先生", trackArtist: "方大同"),
                    [["这一句是正常的歌词内容"]], "选句:抬头行挡掉,正常歌词留下")
        expectEqual(Q.phrases([L(0, "如果你正好在成都的街头走一走")], trackTitle: "成都"),
                    [["如果你正好在成都的街头走一走"]], "选句:含歌名的正常歌词不能被误杀")

        // 一行带多个时间戳(副歌复用)时 LRCParser 按**文件顺序**各生成一条,数组并不按时间
        // 有序。不先排序,行间时间差会算出负数、断句全乱 —— 这条断言钉的就是「已经排过序」。
        expectEqual(Q.phrases([L(90_000, "副歌这一句在第二次出现"),
                               L(10_000, "开头这一句才是最早的"),
                               L(11_000, "紧跟着的短句")]),
                    [["开头这一句才是最早的", "紧跟着的短句"], ["副歌这一句在第二次出现"]],
                    "选句:先按时间排序再断句(多时间戳行不是有序的)")

        // 同一句在不同时间重复出现只留一条
        expectEqual(Q.phrases([L(0, "重复出现的同一句歌词"), L(20_000, "重复出现的同一句歌词")]),
                    [["重复出现的同一句歌词"]], "选句:同文本去重")
    }

    // MARK: - 停播页:按段挑(LyricQuotePicker.passages,宽窗唱片卡)
    do {
        func L(_ ms: Int, _ t: String) -> LyricQuotePicker.Line {
            LyricQuotePicker.Line(timeMs: ms, text: t)
        }
        let say = "All I wanna say", care = "Is that they don't really care about us"
        // 《They Don't Care About Us》开头(本机缓存原样的起点):一句话拆在两行上,按句挑只能摆出前半句。
        let mj = [L(30, "作词：Michael Jackson"), L(40, "作曲：Michael Jackson"),
                  L(4_040, say), L(5_230, care), L(8_740, say), L(9_730, care), L(13_630, say), L(14_770, care),
                  L(45_200, "Skinhead deadhead everybody gone bad"), L(47_890, "Situation aggravation everybody allegation"),
                  L(50_480, "In the suite on the news everybody dog"), L(53_030, "Food bang bang"),
                  L(54_480, "Shock dead everybody's gone mad"), L(55_970, "All I wanna say is"),
                  L(57_170, "That they don't really care about us")]
        let mjTr = [L(0, "作词：Michael Jackson"), L(4_040, "我想说的只是"), L(5_230, "他们根本不关心我们的死活"),
                    L(8_740, "我想说的只是"), L(9_730, "他们根本不关心我们的死活"),
                    L(55_970, "我想说的只是"), L(57_170, "他们根本不关心我们的死活")]
        expectEqual(Q.phrases(mj).contains([say]), true, "按段挑(前提): 按句挑会摆出半句「All I wanna say」")
        let mjPassages = Q.passages(mj, translation: mjTr, trackTitle: "They Don't Care About Us", trackArtist: "Michael Jackson")
        expectEqual(mjPassages.first, Q.Passage(lines: [say, care], translation: ["我想说的只是", "他们根本不关心我们的死活"], shortCount: 2),
                    "按段挑: 英文歌半句补齐,段内重复的副歌行只留一次,整段配上译文")
        expectEqual(mjPassages.filter { $0.lines == [say, care] }.count, 1, "按段挑: 整段一样的副歌只留一段")
        expectEqual(mjPassages.map(\.lines).contains(["All I wanna say is", "That they don't really care about us"]), true,
                    "按段挑: 以悬挂词结尾的行不当切点(「is」后面那行跟着走)")
        expectEqual(mjPassages.allSatisfy { $0.lines.count >= 2 && $0.lines.count <= 4 }, true, "按段挑: 每段 2~4 行")
        expectEqual(mjPassages.contains { $0.lines.contains { $0.hasPrefix("作词") } }, false, "按段挑: 署名行照样挡掉")
        expectEqual(mjPassages.first { $0.lines.first?.hasPrefix("Skinhead") == true }?.translation == nil, true,
                    "按段挑: 段里有一行配不上译文就整段不带")

        // 中文歌:第 3 行以「在」结尾、后面空档最大,也不能从它后面切开。
        let zh = [L(0, "第一行歌词在这里唱"), L(2_500, "第二行歌词也在这里"), L(5_000, "我把所有的回忆都留在"),
                  L(8_500, "另一个夏天的午后"), L(11_000, "阳光照进来的地方")]
        expectEqual(Q.passages(zh).map(\.lines),
                    [["第一行歌词在这里唱", "第二行歌词也在这里"], ["我把所有的回忆都留在", "另一个夏天的午后", "阳光照进来的地方"]],
                    "按段挑(中文): 一节超过 4 行时在说完话的地方切,不切在悬挂词后面")
        expectEqual(Q.passages(zh)[1].shortCount, 2, "按段挑(中文): 第一行以「在」结尾,矮窗摆前两行")
        expectEqual(Q.passages([L(0, "我把所有的回忆都留在"), L(2_500, "另一个夏天里我们的"), L(5_000, "阳光照进来的地方")]).first?.shortCount, 0,
                    "按段挑(中文): 前一行、前两行都停在悬挂词上时矮窗不摆这段")
        let zhShort = Q.passages([L(10_000, "我们"), L(10_800, "都有难忘的回忆"), L(13_000, "走过的街和看过的海")])
        expectEqual(zhShort.map(\.lines), [["我们", "都有难忘的回忆", "走过的街和看过的海"]], "按段挑(中文): 短碎片跟后面的行同一段")
        expectEqual(zhShort.first?.shortCount, 2, "按段挑(中文): 矮窗摆前两行")
        let tooShortHead = Q.passages([L(0, "好吧好吧"), L(2_500, "我把所有的回忆都留在"), L(5_000, "另一个夏天的午后")])
        expectEqual(tooShortHead.map(\.lines), [["好吧好吧", "我把所有的回忆都留在", "另一个夏天的午后"]], "按段挑(中文): 短头一行跟后面同一段")
        expectEqual(tooShortHead.first?.shortCount, 0, "按段挑(中文): 矮窗只能摆的那一行不够 8 个字时不摆这段")
        let fewWords = Q.passages([L(0, "Oh darling"), L(2_500, "I can see it in the"), L(5_000, "light of the morning sun")])
        expectEqual(fewWords.first.map { [$0.lines.count, $0.shortCount] }, [3, 0], "按段挑(英文): 矮窗只能摆的那一行凑不够 3 个词时不摆这段")
        expectEqual(zhShort.first?.translation == nil, true, "按段挑: 没有译文时只给原文")
        expectEqual(Q.passages([L(0, "第一句歌词"), L(2_000, "第二句歌词还在唱")],
                               translation: [L(0, "第一句歌词"), L(2_000, "第二句歌词还在唱")]).first?.translation == nil, true,
                    "按段挑: 译文跟原文一模一样时不带")

        // 极长行:不进段,当断点。
        let long = String(repeating: "很长", count: 40)
        expectEqual(Q.passages([L(0, "短的一行歌词在这里"), L(2_000, long), L(4_000, "后面这一行歌词也不短"),
                                L(6_000, "最后再来一行歌词收尾")]).map(\.lines),
                    [["后面这一行歌词也不短", "最后再来一行歌词收尾"]], "按段挑: 极长行不进段,只剩一行的段在有多行段时不给")
        let wide = (0 ..< 4).map { L($0 * 2_000, "Line number \($0) keeps going on and on with many words") }
        expectEqual(Q.passages(wide).first?.lines.count, 2, "按段挑: 一段总宽超过上限(150)时从尾巴往回收")
        expectEqual(Q.passages([L(0, "这一句自己就能站住不必再并")]).map(\.lines), [["这一句自己就能站住不必再并"]],
                    "按段挑: 整首只有一行时退回单行段")
        expectEqual(Q.passages([]).isEmpty, true, "按段挑: 没有歌词时为空(唱片卡不画摘录区)")

        // 断点判据(runsOn):下面几组都是本机缓存里的原样歌词和起点,只截几行。
        // 英文:后一行以系动词 + that 从句起头。矮窗摆前两行会停在「All I wanna say」(07 章决策 235)。
        let hit = "Hit me kick me you can never get me"
        let bridge = [L(162_680, "Skinhead deadhead everybody gone bad"), L(165_070, "Situation speculation everybody litigation"),
                      L(167_820, "Beat me bash me you can never trash me"), L(170_610, hit), L(173_310, say), L(174_500, care)]
        let bridgeTr = [L(162_680, "伪君子 行尸走肉 每个人都变得好坏"), L(165_070, "牆头草 猜忌 每个人都该被被起诉"),
                        L(167_820, "扁我 殴我 但你却无法贬损我"), L(170_610, "矇骗我 踹我 但你却无法让我屈服"),
                        L(173_310, "我想说的只是"), L(174_500, "他们根本不关心我们的死活")]
        let bridgePassages = Q.passages(bridge, translation: bridgeTr)
        expectEqual(bridgePassages.last, Q.Passage(lines: [hit, say, care], translation: ["矇骗我 踹我 但你却无法让我屈服", "我想说的只是",
                                                                                            "他们根本不关心我们的死活"], shortCount: 1),
                    "按段挑(英文): 下一行以「Is that they」接上半句时,矮窗不停在「All I wanna say」")
        expectEqual(Q.compactIndex(bridgePassages, from: bridgePassages.count - 1), 0, "按段挑: 矮窗换到能停在两行的那段")
        // 英文:行尾 realize 等一个从句,下一行以主语起头。
        let realize = "But I hope in time that she will finally realize"
        let heart = [L(82_680, "I was surprised that I was caught inside"), L(86_140, "Now she's thinkin' that I will never know"),
                     L(89_600, "She'll keep playin' until I let her go"), L(92_950, realize),
                     L(96_410, "I'm onto her game and she'll get played the same"), L(100_610, "That girl, I can't take her")]
        expectEqual(Q.passages(heart).map(\.shortCount), [2, 1], "按段挑(英文): 行尾 realize 后面接主语,矮窗只摆一行")
        expectEqual(Q.passages([L(73_800, "human curiosity Controversy"), L(79_830, "Was it good for you"),
                                L(81_740, "Was I what you wanted me to be")]).first?.lines,
                    ["human curiosity Controversy", "Was it good for you"],
                    "按段挑(英文): 下一行是系动词倒装的问句(Was I …),能停在上一行")
        // 英文:整行是 If 起头的前置从句,主句在下一行。
        expectEqual(Q.passages([L(47_110, "Then let me take a bite"), L(50_960, "If they say why why why why"),
                                L(54_500, "Tell them that it's human nature"), L(56_990, "Why why why why does he do me that way")])
                        .first?.shortCount, 1,
                    "按段挑(英文): 矮窗不停在前置从句「If they say why」上")
        // 逗号结尾:不在「soon,」后面切;一段总宽超过上限时收到最近一处说完的地方,译文跟着原文一起收。
        let soon = "If I don't find my destiny soon,", die = "I'll die in your arms under the cherry moon"
        let cherry = [L(41_170, "How can I stand to stay where I am?"), L(49_330, "Poor butterfly who don't understand"),
                      L(57_490, "Why can't I fly away in a special sky?"), L(65_400, soon), L(74_520, die),
                      L(82_250, "I want to live life to the ultimate high")]
        let cherryTr = [L(41_170, "我该如何忍受停驻原地"), L(49_330, "可怜的蝴蝶 仍未明白道理"), L(57_490, "为何不能飞向那片专属天际"),
                        L(65_400, "若我迟迟寻不到命运轨迹"), L(74_520, "我将在你臂弯 樱月下逝去"), L(82_250, "我渴望活得出类拔萃的绚丽")]
        let cherryPassages = Q.passages(cherry, translation: cherryTr)
        expectEqual(cherryPassages.contains { $0.lines.last == soon }, false, "按段挑(英文): 不停在逗号结尾的行上")
        expectEqual(cherryPassages.last, Q.Passage(lines: ["Why can't I fly away in a special sky?", soon, die],
                                                   translation: ["为何不能飞向那片专属天际", "若我迟迟寻不到命运轨迹", "我将在你臂弯 樱月下逝去"],
                                                   shortCount: 1),
                    "按段挑: 总宽超限时收到说完的地方,译文跟着原文一起收")
        // 中文:「只要……」没有主句,主句在下一行。
        let simple = [L(116_340, "BABY"), L(118_520, "失去你"), L(125_030, "不可能更快乐"), L(128_260, "只要能在一起"),
                      L(132_050, "做什么都可以"), L(137_250, "虽然世界变个不停")]
        expectEqual(Q.passages(simple).map(\.lines).last, ["只要能在一起", "做什么都可以", "虽然世界变个不停"],
                    "按段挑(中文): 不在「只要能在一起」后面切")
        // 中文:下一行以「才」起头,主语在上一行。
        expectEqual(Q.passages([L(68_640, "它生长在高高的悬崖"), L(70_600, "在最高的山顶"), L(72_530, "才听得见回答")]).first?.shortCount, 1,
                    "按段挑(中文): 下一行以「才」起头时,矮窗不停在「在最高的山顶」")
        expectEqual(Q.passages([L(68_640, "它生长在悬崖"), L(70_600, "在最高的山顶"), L(72_530, "才听得见回答")]).first?.shortCount, 0,
                    "按段挑(中文): 矮窗只能停在第一行、它又不够 8 个字时不摆这段")
    }

    // MARK: - 停播页:矮窗只摆前几行时用哪一段(LyricQuotePicker.compactIndex)
    do {
        func p(_ n: Int) -> LyricQuotePicker.Passage { .init(lines: ["a", "b", "c"], translation: nil, shortCount: n) }
        expectEqual(LyricQuotePicker.compactIndex([p(0), p(1), p(2), p(2)], from: 0), 2, "紧凑段: 从当前段往后找第一段能停在两行的")
        expectEqual(LyricQuotePicker.compactIndex([p(2), p(0), p(1)], from: 1), 0, "紧凑段: 往后找到头就绕回开头")
        expectEqual(LyricQuotePicker.compactIndex([p(0), p(1), p(0)], from: 2), 1, "紧凑段: 没有能停在两行的就找能停在一行的")
        expectEqual(LyricQuotePicker.compactIndex([p(0), p(0)], from: 3), 1, "紧凑段: 都停不住时用当前段(下标按段数取余)")
        expectEqual(LyricQuotePicker.compactIndex([p(2), p(2)], from: 1), 1, "紧凑段: 当前段能停就不换")
        expectEqual(LyricQuotePicker.compactIndex([], from: 5), 0, "紧凑段: 空表")
    }

    // MARK: - 停播页:左列降级阶梯(IdleCardLadder)
    do {
        let ladder = IdleCardLadder.ladder(width: 650)
        func tier(_ f: IdleCardLadder.Fit) -> String {
            "\(Int(f.cover)) \(f.quote) \(f.chart.map { String(Int($0)) } ?? "-") \(f.artists ? "A" : "-")"
        }
        expectEqual(ladder.map(tier), [
            "236 passage 92 A",
            "236 lead 92 A", "200 lead 92 A", "180 lead 92 A", "160 lead 92 A", "140 lead 92 A", "120 lead 92 A", "96 lead 92 A",
            "96 leadOnly 92 A", "96 leadOnly 92 -", "96 leadOnly 72 -", "96 leadOnly 52 -", "96 leadOnly - -",
            "96 short - -", "96 hidden - -",
        ], "阶梯: 最大封面试整段 → 每档封面前两行 → 收译文 → 收「你的常听」→ 压走势 → 不画走势 → 两行缩小 → 收歌词")
        expectEqual(ladder.count <= 16, true, "阶梯: ViewThatFits 每次重绘都量一遍各档,档数要收着")
        let firstNoArtists = ladder.firstIndex { !$0.artists }
        expectEqual(firstNoArtists.map { ladder[$0].quote == .leadOnly && ladder[$0].chart == 92 }, true,
                    "阶梯: 先收「你的常听」(这时段落已收成两行,走势图还在 92)")
        expectEqual(ladder.filter { $0.chart != nil }.allSatisfy { $0.quote != .short && $0.quote != .hidden }, true,
                    "阶梯: 走势图整个收掉之前两行歌词保持原字号")
        expectEqual(ladder.filter { $0.quote == .hidden }.count == 1 && ladder.last?.quote == .hidden && ladder.last?.chart == nil, true,
                    "阶梯: 那两行歌词最后才收,在走势图去掉之后")
        expectEqual(ladder.filter { ($0.chart ?? 0) < 92 }.allSatisfy { !$0.artists }, true,
                    "阶梯: 走势图压矮之前「你的常听」已经收掉")
        expectEqual(IdleCardLadder.ladder(width: 420).map(\.cover).first, 120, "阶梯: 封面只试给文字列留得出 210pt 的几档")
        expectEqual(IdleCardLadder.ladder(width: 300).first?.cover, 96, "阶梯: 窄到放不下任何一档封面时只用最小那档")
        expectEqual(IdleCardLadder.ladder(width: 420).first?.buttonsBelow, true, "阶梯: 文字列放不下按钮排时按钮挪到卡底")
    }

    // MARK: - 各平台跳转链接的纯判据(PlatformLinks)
    do {
        // 搜索兜底 vs 真·歌曲页。判据与引擎的 isQQSearchFallbackURL 同源(qq.go:49-54)——
        // 把兜底链接当"这首歌的页面"给出去,用户点了会被丢到搜索结果页还得再点一次。
        expectEqual(P.isQQSearchFallback("https://y.qq.com/n/ryqq/search?w=%E7%A8%BB%E9%A6%99"), true,
                    "QQ 链接:搜索兜底认得出来")
        expectEqual(P.isQQSearchFallback("https://y.qq.com/n/ryqq/songDetail/000FTx4w1obE49"), false,
                    "QQ 链接:真·歌曲页不算兜底")
        expectEqual(P.isQQSearchFallback(""), false, "QQ 链接:空串不算兜底")

        expectEqual(P.qqAlbumURL(mid: "002B4bAK3AC0Cw")?.absoluteString,
                    "https://y.qq.com/n/ryqq/albumDetail/002B4bAK3AC0Cw", "QQ 专辑页 URL")
        expectEqual(P.qqArtistURL(mid: "0025NhlN2yWrP4")?.absoluteString,
                    "https://y.qq.com/n/ryqq/singer/0025NhlN2yWrP4", "QQ 歌手页 URL")
        expectEqual(P.qqAlbumURL(mid: "") == nil, true, "缺 mid 就不给链接(调用方据此隐藏入口)")

        // mid 形状闸。y.qq.com 是 SPA 空壳、**假 mid 也会 302**,服务端不校验 —— 链接对不对
        // 没有任何远端反馈,只能在本地把明显不是 mid 的东西挡掉。
        expectEqual(P.isPlausibleQQMid("002B4bAK3AC0Cw"), true, "mid 闸:正常 mid 通过")
        expectEqual(P.isPlausibleQQMid("abc/def"), false, "mid 闸:带斜杠的路径片段挡掉")
        expectEqual(P.isPlausibleQQMid("abc?x=1"), false, "mid 闸:带查询串挡掉")
        expectEqual(P.isPlausibleQQMid(String(repeating: "a", count: 33)), false, "mid 闸:超长挡掉")
        expectEqual(P.isPlausibleQQMid("a_b-c"), true, "mid 闸:下划线与短横线是合法字符")

        expectEqual(PlatformLinks(appleMusic: nil, qqSong: nil, qqAlbum: nil,
                                  qqArtist: nil, neteaseSong: nil).isEmpty, true,
                    "一个链接都没有时 isEmpty")
        expectEqual(PlatformLinks(appleMusic: nil, qqSong: nil, qqAlbum: nil, qqArtist: nil, neteaseSong: nil,
                                  spotifySong: URL(string: "https://open.spotify.com/track/1")).isEmpty, false,
                    "只有 Spotify 曲目页也不算 isEmpty(2026-09-10 新字段要进判据)")

        // Spotify 曲目 ID 形状闸(与引擎的 spotifyTrackIDFromURI 同源:22 位 base62)。
        expectEqual(P.spotifyTrackURL(id: "1Xyo4u8uXC1ZmMpatF05PJ")?.absoluteString,
                    "https://open.spotify.com/track/1Xyo4u8uXC1ZmMpatF05PJ", "Spotify 曲目页 URL")
        expectEqual(P.spotifyTrackURL(id: "") == nil, true, "Spotify ID:空串不给链接")
        expectEqual(P.spotifyTrackURL(id: "missing value") == nil, true, "Spotify ID:脚本回声挡掉")
        expectEqual(P.spotifyTrackURL(id: "1Xyo4u8uXC1ZmMpatF05P") == nil, true, "Spotify ID:21 位挡掉")
        expectEqual(P.spotifyTrackURL(id: "1Xyo4u8uXC1ZmMpatF05P/") == nil, true, "Spotify ID:带斜杠挡掉")

        // 「网页」行只给当前播放器自己那个平台的歌曲页。
        let am = URL(string: "music://music.apple.com/cn/album/x/1?i=2")!
        let qq = URL(string: "https://y.qq.com/n/ryqq/songDetail/004Yi5BD3ksoAN")!
        let ne = URL(string: "https://music.163.com/song?id=277787")!
        let sp = URL(string: "https://open.spotify.com/track/1Xyo4u8uXC1ZmMpatF05PJ")!
        let all = PlatformLinks(appleMusic: am, qqSong: qq, qqAlbum: nil, qqArtist: nil, neteaseSong: ne, spotifySong: sp)
        expectEqual(all.songLink(forPlayerBundleID: PlaybackPlayer.appleMusic.bundleIdentifier)?.url, am,
                    "网页行:Apple Music 播放 → Apple Music 曲目页")
        expectEqual(all.songLink(forPlayerBundleID: PlaybackPlayer.appleMusic.bundleIdentifier)?.platform, .appleMusic,
                    "网页行:Apple Music 播放 → 平台身份也对")
        expectEqual(all.songLink(forPlayerBundleID: PlaybackPlayer.qqMusic.bundleIdentifier)?.url, qq,
                    "网页行:QQ 音乐播放 → 只给 QQ 歌曲页")
        expectEqual(all.songLink(forPlayerBundleID: PlaybackPlayer.netease.bundleIdentifier)?.url, ne,
                    "网页行:网易云播放 → 只给网易云歌曲页")
        expectEqual(all.songLink(forPlayerBundleID: PlaybackPlayer.spotify.bundleIdentifier)?.url, sp,
                    "网页行:Spotify 原生播放 → Spotify 曲目页")
        expectEqual(all.songLink(forPlayerBundleID: "com.google.Chrome", webPlatformID: "spotifyWeb")?.platform, .spotify,
                    "网页行:浏览器里放 Spotify 网页版 → 按 Spotify 算(bundle id 是浏览器,靠平台 id 认)")
        expectEqual(all.songLink(forPlayerBundleID: "com.google.Chrome", webPlatformID: "youtubeMusic") == nil, true,
                    "网页行:YouTube Music 没存链接 → 整行不出现,不拿别的平台顶上")
        expectEqual(all.songLink(forPlayerBundleID: "com.google.Chrome") == nil, true,
                    "网页行:认不出在放哪个网页平台的浏览器 → nil")
        expectEqual(all.songLink(forPlayerBundleID: PlaybackPlayer.kugou.bundleIdentifier) == nil, true,
                    "网页行:酷狗播放 → nil(引擎没存酷狗歌曲页;用户那张截图的场景)")
        let kkApp = P.kkboxAppURL(songPage: "https://www.kkbox.com/tw/tc/song/4s7gyziTOGRFhEcFQf")
        expectEqual(kkApp?.absoluteString, "kkbox://song/4s7gyziTOGRFhEcFQf#view", "KKBOX 歌曲页 → 进 App 的深链")
        expectEqual(P.kkboxAppURL(songPage: "https://www.kkbox.com/tw/tc/album/X") == nil, true, "KKBOX:不是 song 页挡掉")
        expectEqual(P.kkboxAppURL(songPage: "https://evil.example.com/tw/tc/song/X") == nil, true, "KKBOX:别的域名挡掉")
        expectEqual(P.kkboxAppURL(songPage: "") == nil, true, "KKBOX:空串不给链接")
        let withKK = PlatformLinks(appleMusic: am, qqSong: qq, qqAlbum: nil, qqArtist: nil, neteaseSong: ne, kkboxSong: kkApp)
        expectEqual(withKK.songLink(forPlayerBundleID: PlaybackPlayer.kkbox.bundleIdentifier)?.platform, .kkbox,
                    "网页行:KKBOX 播放 → 在 KKBOX 里打开这首")
        expectEqual(all.songLink(forPlayerBundleID: PlaybackPlayer.kkbox.bundleIdentifier) == nil, true,
                    "网页行:KKBOX 播放但没存它的歌曲页 → nil,不拿别的平台顶上")
        expectEqual(all.songLink(forPlayerBundleID: nil) == nil, true, "网页行:还没认出播放器 → nil")
        expectEqual(all.songLink(forPlayerBundleID: "") == nil, true, "网页行:.auto 的空 bundle id → nil")
        // 播放器认得出、但这首歌在它那个平台上没链接:同样 nil,不退到别的平台。
        let noNetease = PlatformLinks(appleMusic: am, qqSong: qq, qqAlbum: nil, qqArtist: nil, neteaseSong: nil)
        expectEqual(noNetease.songLink(forPlayerBundleID: PlaybackPlayer.netease.bundleIdentifier) == nil, true,
                    "网页行:网易云播放但没有网易云链接(周杰伦那类版权下架)→ nil,不拿 QQ / AM 顶上")
        expectEqual(noNetease.songLink(forPlayerBundleID: PlaybackPlayer.spotify.bundleIdentifier) == nil, true,
                    "网页行:Spotify 播放但缓存里只有搜索页兜底、没有真 ID → nil")

        // 汽水歌曲页,以及各家的专辑页 / 歌手页:id 的形状闸与引擎同源(playercatalog.go playerCatalogIDOK、
        // kasetalbum.go ytmusicBrowseIDOK)。
        let soda = P.sodaTrackURL("https://music.douyin.com/qishui/share/track?track_id=7687935075879012369")
        expectEqual(soda?.absoluteString, "https://music.douyin.com/qishui/share/track?track_id=7687935075879012369",
                    "汽水歌曲页:数字曲目 id 认")
        for bad in ["https://music.douyin.com/qishui/share/track?track_id=", "https://music.douyin.com/qishui/share/track?track_id=1&x=2",
                    "https://evil.example.com/qishui/share/track?track_id=1", ""] {
            expectEqual(P.sodaTrackURL(bad) == nil, true, "汽水歌曲页:\(bad) 不认")
        }
        expectEqual(P.sodaAlbumURL(id: "7687934888654342145")?.absoluteString,
                    "https://music.douyin.com/qishui/share/album?album_id=7687934888654342145", "汽水专辑页 URL")
        expectEqual(P.sodaArtistURL(id: "6841932444073986049")?.absoluteString,
                    "https://music.douyin.com/qishui/share/artist?artist_id=6841932444073986049", "汽水歌手页 URL")
        expectEqual(P.sodaAlbumURL(id: "a") == nil, true, "汽水专辑 id:不是数字挡掉")
        expectEqual(P.kkboxAlbumAppURL(id: "DY_DcEg9I9ARV8260S")?.absoluteString, "kkbox://album/DY_DcEg9I9ARV8260S#view",
                    "KKBOX 专辑 → 进 App 的深链")
        expectEqual(P.kkboxArtistAppURL(id: "CpWsMZtnOiWI4EO-Ej")?.absoluteString, "kkbox://artist/CpWsMZtnOiWI4EO-Ej#view",
                    "KKBOX 歌手 → 进 App 的深链")
        expectEqual(P.kkboxAlbumAppURL(id: "a/b") == nil, true, "KKBOX id:带斜杠挡掉")
        expectEqual(P.kkboxArtistAppURL(id: "") == nil, true, "KKBOX id:空串不给链接")
        expectEqual(P.amazonAlbumURL(asin: "B0DVKJ3PKW")?.absoluteString, "https://music.amazon.com/albums/B0DVKJ3PKW",
                    "Amazon 专辑页 URL")
        expectEqual(P.amazonArtistURL(asin: "B001KX03JE")?.absoluteString, "https://music.amazon.com/artists/B001KX03JE",
                    "Amazon 歌手页 URL")
        expectEqual(P.amazonAlbumURL(asin: "b0dvkj3pkw") == nil, true, "Amazon ASIN:小写挡掉")
        expectEqual(P.spotifyAlbumURL(id: "1e8cp3UgVJORQmHWHjvRiq")?.absoluteString,
                    "https://open.spotify.com/album/1e8cp3UgVJORQmHWHjvRiq", "Spotify 专辑页 URL")
        expectEqual(P.spotifyArtistURL(id: "72NhFAGG5Pt91VbheJeEPG")?.absoluteString,
                    "https://open.spotify.com/artist/72NhFAGG5Pt91VbheJeEPG", "Spotify 歌手页 URL")
        expectEqual(P.spotifyArtistURL(id: "72NhFAGG5Pt91VbheJeEP") == nil, true, "Spotify id:21 位挡掉")
        expectEqual(P.spotifyArtistID(fromPage: P.spotifyArtistURL(id: "72NhFAGG5Pt91VbheJeEPG")), "72NhFAGG5Pt91VbheJeEPG",
                    "Spotify 歌手页 → 歌手 ID")
        expectEqual(P.spotifyArtistID(fromPage: P.spotifyAlbumURL(id: "72NhFAGG5Pt91VbheJeEPG")), nil, "Spotify 专辑页不当歌手")
        expectEqual(P.spotifyArtistID(fromPage: URL(string: "https://example.com/artist/72NhFAGG5Pt91VbheJeEPG")), nil,
                    "别的站点不认")
        expectEqual(P.spotifyArtistID(fromPage: nil), nil, "没有歌手页")
        do {
            expectEqual(K.songID(fromSongPage: URL(string: "https://www.kuwo.cn/play_detail/359236703")), "359236703", "酷我歌曲页 → 曲目 id")
            expectEqual(K.songID(fromSongPage: URL(string: "https://www.kuwo.cn/album_detail/50024405")), nil, "酷我专辑页不当歌曲页")
            expectEqual(K.songID(fromSongPage: URL(string: "https://example.com/play_detail/1")), nil, "别的站点不认")
            let dc = #"[{"id":"359236703","name":"LIKE THAT","artistid":"12261004","albumid":"50024405"},{"id":"1","albumid":"0"}]"#
            expectEqual(K.ids(fromDatacenter: Data(dc.utf8), songID: "359236703"), K.IDs(albumID: "50024405", artistID: "12261004"),
                        "酷我数据中心: 按曲目 id 取专辑 id、歌手 id")
            expectEqual(K.ids(fromDatacenter: Data(dc.utf8), songID: "1"), K.IDs(albumID: nil, artistID: nil), "酷我数据中心: id 是 0 当没有")
            expectEqual(K.ids(fromDatacenter: Data(dc.utf8), songID: "2"), K.IDs(albumID: nil, artistID: nil), "酷我数据中心: 没有这首 → 都没有")
            expectEqual(K.ids(fromDatacenter: Data("<html>".utf8), songID: "1") == nil, true, "酷我数据中心: 解不开 → 没问成")
            // 正文是 GBK:「太聪明」「陈绮贞」,「榎」的第二个字节是反斜杠(0x5C),不解码只挑字段会把 JSON 的转义搞乱。
            let gbk: [UInt8] = Array(#"[{"id":"38626603","name":""#.utf8) + [0xCC, 0xAB, 0xB4, 0xCF, 0xC3, 0xF7, 0x98, 0x5C]
                + Array(#"","artist":""#.utf8) + [0xB3, 0xC2, 0xE7, 0xB2, 0xD5, 0xEA] + Array(#"","albumid":"522632","artistid":"7"}]"#.utf8)
            expectEqual(K.ids(fromDatacenter: Data(gbk), songID: "38626603"), K.IDs(albumID: "522632", artistID: "7"),
                        "酷我数据中心: 正文是 GBK(头里写着 UTF-8)也取得到")
            let info = #"{'albumid':'50024405','info':'作为全球游戏规则改变者\n\n发行了《Stuck&nbsp;In&nbsp;The&nbsp;Middle》\'先行曲\' &amp; &#x4E2D;&#25991;','name':'x'}"#
            expectEqual(K.info(fromResponse: Data(info.utf8)), "作为全球游戏规则改变者\n\n发行了《Stuck In The Middle》'先行曲' & 中文",
                        "酷我简介: 转义换行、实体还原、单引号转义")
            expectEqual(K.info(fromResponse: Data(#"{'info':'','name':'x'}"#.utf8)), "", "酷我简介: 空的是没有")
            expectEqual(K.info(fromResponse: Data("forbidden".utf8)) == nil, true, "酷我简介: 没有 info → 没问成")
            expectEqual(K.infoURL(.artist, id: "12261004")?.absoluteString, "https://search.kuwo.cn/r.s?stype=artistinfo&artistid=12261004",
                        "酷我简介: 歌手地址")
            expectEqual(K.infoURL(.album, id: "abc") == nil, true, "酷我简介: id 不是数字不拼")
            expectEqual(K.decodeEntities("A &unknown; B &amp"), "A &unknown; B &amp", "酷我简介: 认不出的实体原样留着")
        }
        do {
            expectEqual(P.kugouAlbumURL(id: "966846")?.absoluteString, "https://www.kugou.com/album/info/966846/", "酷狗专辑页 URL")
            expectEqual(P.kugouAlbumURL(id: "-1") == nil, true, "酷狗专辑页: 本机曲库的 -1 不拼")
            expectEqual(P.kugouAlbumURL(id: nil) == nil, true, "酷狗专辑页: 没有专辑 id")
            expectEqual(G.albumID(fromAlbumPage: P.kugouAlbumURL(id: "966846")), "966846", "酷狗专辑页 → 专辑 id")
            expectEqual(G.albumID(fromAlbumPage: URL(string: "https://www.kugou.com/mixsong/abcd12.html")), nil, "酷狗歌曲页不当专辑页")
            expectEqual(G.albumID(fromAlbumPage: URL(string: "https://example.com/album/info/1/")), nil, "别的站点不认")
            expectEqual(G.albumInfoURL(id: "966846")?.absoluteString, "https://mobileservice.kugou.com/api/v3/album/info?albumid=966846",
                        "酷狗专辑介绍走 https 的 mobileservice")
            expectEqual(G.singerInfoURL(id: "x1") == nil, true, "酷狗歌手介绍: id 不是数字不拼")
            let album = #"{"status":1,"errcode":0,"data":{"albumname":"叶惠美","intro":"⊙历经一年企划\r\n\r\n杰伦 2003 最新专辑","singerid":3520,"singername":" 周杰伦 "}}"#
            expectEqual(G.album(fromResponse: Data(album.utf8)),
                        G.Album(text: "⊙历经一年企划\n\n杰伦 2003 最新专辑", singerID: "3520", singerName: "周杰伦"),
                        "酷狗专辑: 介绍保留分行、取专辑歌手")
            expectEqual(G.album(fromResponse: Data(#"{"status":1,"errcode":0,"data":null}"#.utf8)),
                        G.Album(text: nil, singerID: nil, singerName: nil), "酷狗专辑: data 为 null = 没有这张(实测)")
            expectEqual(G.album(fromResponse: Data(#"{"status":1,"data":{"intro":"","singerid":0}}"#.utf8)),
                        G.Album(text: nil, singerID: nil, singerName: nil), "酷狗专辑: 空介绍是没有,歌手 id 0 不算")
            expectEqual(G.album(fromResponse: Data(#"{"status":0,"error":"参数不合法"}"#.utf8)) == nil, true, "酷狗专辑: status 0 = 没问成")
            expectEqual(G.album(fromResponse: Data("<html>".utf8)) == nil, true, "酷狗专辑: 解不开 = 没问成")
            let singer = #"{"status":1,"data":{"singername":"周杰伦","intro":"周杰伦，英文名字JayChou。"}}"#
            expectEqual(G.singer(fromResponse: Data(singer.utf8)), G.Singer(name: "周杰伦", text: "周杰伦，英文名字JayChou。"),
                        "酷狗歌手: 名字和介绍")
            expectEqual(G.singer(fromResponse: Data(#"{"status":0,"errcode":0,"error":"参数不合法"}"#.utf8)) == nil, true,
                        "酷狗歌手: status 0 = 没问成")
            expectEqual(G.isUsable(uiLanguage: "en"), false, "酷狗简介: 只在中文界面问")
            let menu = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("lyrimuse/UI/LyricsMoreMenuModel.swift"), encoding: .utf8)) ?? ""
            expectEqual(sourceHas(menu, #"if let u = links.kugouAlbum { out.append(.init(id: "kugou-album", title: L10n.t("酷狗音乐专辑页"), url: u)) }"#),
                        true, "「⋯」菜单: 用酷狗放时给酷狗专辑页")
            let reader = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("LyrimuseCore/Local/EnrichCacheReader.swift"), encoding: .utf8)) ?? ""
            expectEqual(sourceHas(reader, "kugouAlbum: PlatformLinks.kugouAlbumURL(id: entry.playerAlbumIDs?[PlaybackPlayer.kugou.bundleIdentifier])")
                        && sourceHas(reader, #"case playerAlbumIDs = "player_album_ids""#), true,
                        "酷狗专辑页: 按缓存里引擎记的 player_album_ids 拼")
        }
        expectEqual(P.youtubeMusicAlbumURL(browseID: "MPREb_OUh6Wf3kq7x")?.absoluteString,
                    "https://music.youtube.com/browse/MPREb_OUh6Wf3kq7x", "YouTube Music 专辑页 URL")
        expectEqual(P.youtubeMusicArtistURL(channelID: "UCZONOh3FvcD-a_b")?.absoluteString,
                    "https://music.youtube.com/channel/UCZONOh3FvcD-a_b", "YouTube Music 歌手页 URL")
        expectEqual(P.youtubeMusicAlbumURL(browseID: "VLPL123") == nil, true, "YouTube Music 专辑页:不是 MPREb_ 开头挡掉")
        expectEqual(P.youtubeMusicArtistURL(channelID: "UC") == nil, true, "YouTube Music 歌手页:只有前缀挡掉")
        expectEqual(P.youtubeMusicArtistURL(channelID: "UC1/../x") == nil, true, "YouTube Music 歌手页:带斜杠挡掉")
        let withSoda = PlatformLinks(appleMusic: am, qqSong: qq, qqAlbum: nil, qqArtist: nil, neteaseSong: ne, sodaSong: soda)
        expectEqual(withSoda.songLink(forPlayerBundleID: PlaybackPlayer.soda.bundleIdentifier)?.platform, .soda,
                    "网页行:汽水播放 → 汽水歌曲页")
        expectEqual(all.songLink(forPlayerBundleID: PlaybackPlayer.soda.bundleIdentifier) == nil, true,
                    "网页行:汽水播放但没存它的歌曲页 → nil,不拿别的平台顶上")
        expectEqual(PlatformLinks(appleMusic: nil, qqSong: nil, qqAlbum: nil, qqArtist: nil, neteaseSong: nil,
                                  kkboxArtist: P.kkboxArtistAppURL(id: "CpWsMZtnOiWI4EO-Ej")).isEmpty, false,
                    "只有歌手页也不算 isEmpty")

        // 「⋯」菜单的 ↗ 只给落到浏览器的链接,进 App 的深链不带(07 章决策 110)。
        for (raw, web) in [("https://y.qq.com/n/ryqq/songDetail/0039MnYb0qxYhV", true), ("http://example.com/a", true),
                           ("kkbox://album/DY_DcEg9I9ARV8260S#view", false), ("music://music.apple.com/cn/album/1", false),
                           ("spotify:track:72NhFAGG5Pt91VbheJeEPG", false)] {
            expectEqual(P.opensInBrowser(URL(string: raw)!), web, "↗ 落点: \(raw)")
        }
        let uiDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        let window = (try? String(contentsOf: uiDir.appendingPathComponent("LyricsWindowView.swift"), encoding: .utf8)) ?? ""
        let menuModel = (try? String(contentsOf: uiDir.appendingPathComponent("LyricsMoreMenuModel.swift"), encoding: .utf8)) ?? ""
        expectEqual(window.isEmpty || menuModel.isEmpty, false, "↗ 落点(契约): 读到源码")
        expectEqual(sourceBytes(menuModel, contain: "PlatformLinks.opensInBrowser(row.url) ? row.title + \" ↗\" : row.title")
                    && sourceBytes(window, contain: "MoreMenuRow(title: LyricsMoreMenuModel.title(of: row)) {"),
                    true, "↗ 落点(契约): 「⋯」菜单按链接判带不带 ↗,不是每行都拼")
        expectEqual(sourceBytes(menuModel, contain: "\"kkbox-song\""), false,
                    "↗ 落点(契约): KKBOX 这首歌不在目录入口里另占一行(跟下面「在 KKBOX 中显示」同名)")
        expectEqual(sourceHas(menuModel, "let song = platformLinks?.kkboxSong {\n            ExternalOpener.open(song)"),
                    true, "↗ 落点(契约): 「在 KKBOX 中显示」有歌曲深链时打开它")

        // 设置页那张歌词窗口预览是 scaleEffect 缩小画的,玻璃里的内容不吃这层缩放和裁切(07 章决策 156)。预览里关玻璃靠
        // `settingsGlassDisabled`,它只管住三个修饰符:停播页这几份视图里出现别的玻璃写法,预览会再次按原尺寸画到框外。
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func source(_ rel: String) -> String {
            (try? String(contentsOf: sources.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let otherGlass = ["glassEffect(", "buttonStyle(.glass)", "buttonStyle(.glassProminent", "lyricsWindowFloatingPanelBackground(",
                          "settingsFloatingBarBackground(", "settingsGlassMenu(", "settingsGlassMenuCapsule(",
                          "editorToolbarButtonStyle(", "onboardingCardBackground("]
        // 宽窗停播页、播放记录卡头的「唱片 / 列表」用 SettingsGlassTabPicker:它的玻璃只来自 settingsCardBackground,
        // 选中胶囊和悬停底是普通填充。迷你窗停播页照旧不用。
        for (rel, allowsTabPicker) in [("UI/IdleStandbyView.swift", true), ("UI/RecentListensPanel.swift", true),
                                       ("UI/MiniIdleStandby.swift", false)] {
            let text = source(rel)
            expectEqual(text.isEmpty, false, "预览关玻璃(契约): 读到 \(rel)")
            let banned = otherGlass + (allowsTabPicker ? [] : ["SettingsGlassTabPicker("])
            expectEqual(banned.filter { sourceBytes(text, contain: $0) }, [],
                        "预览关玻璃(契约): \(rel) 只经 settingsCardBackground / settingsGlassButtons / settingsProminentGlassButton 用玻璃")
        }
        let design = source("Settings/SettingsDesignSystem.swift")
        let tabPicker = sourceBody("struct SettingsGlassTabPicker<T: Hashable>: View {", in: design)
        expectEqual(!tabPicker.isEmpty && sourceBytes(tabPicker, contain: ".settingsCardBackground(")
                    && otherGlass.allSatisfy { !sourceBytes(tabPicker, contain: $0) }, true,
                    "预览关玻璃(契约): SettingsGlassTabPicker 的玻璃只经 settingsCardBackground,停播页挂它时预览照样能关")
        expectEqual(sourceBytes(source("UI/LyricsWindowPreviewStage.swift"), contain: ".environment(\\.settingsGlassDisabled, true)"),
                    true, "预览关玻璃(契约): 歌词窗口预览打开 settingsGlassDisabled")
        // 「你的常听 · 近 7 天」算好的那份带账号代际:换了账号,上一个账号的歌手不画、下一轮重算。
        let weekArtists = source("Settings/IdleWeekArtists.swift")
        expectEqual(sourceHas(weekArtists, "guard let result, result.service == source.service, result.epoch == source.accountEpoch,")
                        && sourceHas(weekArtists, "stamp.service == .listenBrainz, stamp.epoch == epoch,")
                        && sourceHas(weekArtists, "stamp.service == .lastfm, stamp.epoch == epoch,")
                        && sourceHas(weekArtists, "result = Result(service: service, epoch: epoch, windowStart: start, entries: entries)"), true,
                    "近 7 天常听(契约): 算好的结果和节流时间戳都按账号代际认,换账号不显示上一个账号的歌手")
        expectEqual(source("Settings/SettingsDesignSystem.swift")
                        .components(separatedBy: "if #available(macOS 26.0, *), !glassDisabled {").count - 1, 7,
                    "预览关玻璃(契约): 七处(设置页三个 + 玻璃输入框 + 菜单栏面板卡片 + 歌词窗口浮动胶囊 + 关于页点 star 大按钮)都按 settingsGlassDisabled 退回旧系统那一档")
    }

    // MARK: - 停播页「你的常听」:点开歌手页、右键链接
    do {
        let pages = PlatformPagesCache.parse(Data(#"{"artists":{"m-prince":{"apple":"https://music.apple.com/us/artist/prince/155814"}}}"#.utf8))
        let mbids = ["Prince": "m-prince", "王菲": "m-faye"]
        let merged = ChartAppLinks.artist(names: ["Prince and the Revolution", "prince"], serviceMBID: "m-x", mbids: mbids, pages: pages)
        expectEqual([merged?.artistMBID, merged?.artistPages?.appleMusic?.scheme], ["m-prince", "music"],
                    "常听歌手链接: 并进来的写法依次查身份缓存(忽略大小写),查到的那位带上预取好的 Apple Music 歌手页")
        let service = ChartAppLinks.artist(names: ["Nobody"], serviceMBID: "m-x", mbids: mbids, pages: pages)
        expectEqual([service?.artistMBID, service?.artistPages == nil ? "nil" : "pages"], ["m-x", "nil"],
                    "常听歌手链接: 身份缓存里没有时用服务给的 mbid")
        expectEqual([ChartAppLinks.artist(names: ["Nobody"], serviceMBID: nil, mbids: mbids, pages: pages) == nil,
                     ChartAppLinks.artist(names: ["Nobody"], serviceMBID: "", mbids: mbids, pages: pages) == nil], [true, true],
                    "常听歌手链接: 一个 mbid 都没有时没有链接(右键不弹菜单)")

        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func source(_ rel: String) -> String {
            (try? String(contentsOf: app.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let idle = source("UI/IdleStandbyView.swift")
        let row = sourceBody("private struct IdleWeekArtistsRow: View {", in: idle)
        let weekArtists = source("Settings/IdleWeekArtists.swift")
        expectEqual(sourceHas(row, ".onTapGesture { onOpen(entry) }")
                        && sourceHas(row, ".accessibilityAddTraits(.isButton)")
                        && sourceHas(row, ".accessibilityAction { onOpen(entry) }")
                        && sourceHas(row, ".artistAppLinksMenu(links[entry.name], artist: entry.name)")
                        && sourceHas(idle, "onOpen: { onOpenArtist($0.name) })")
                        && sourceHas(source("UI/LyricsWindowView.swift"), "openCatalogPage(title: \"\", artist: artist, target: .artist)"),
                    true, "常听歌手(契约): 点一位打开歌手页(不是歌曲页),读屏可按,右键同歌手榜")
        expectEqual(sourceHas(weekArtists, "ChartAppLinks.artist(names: w.names, serviceMBID: w.mbid, mbids: mbids, pages: pages)")
                        && !sourceHas(weekArtists, "ChartAppLinksResolver.resolve(")
                        && !sourceHas(weekArtists, "EnrichCacheReader."),
                    true, "常听歌手(契约): 链接只读身份缓存和平台主页,不在停播页建整份歌词缓存链接索引")
    }
}
