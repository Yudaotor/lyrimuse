import LyrimuseCore
import Foundation

// Last.fm:第 N 次听 / 写法族 / 分页 / 计次规则 / 最近记录 feed。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里(顺序执行,失败只计
// 数不中断)。要开新的一组见 main.swift 顶部说明。

private typealias B = PlayCountUnavailableBackoff
private typealias F = PlayCountFold
private typealias G = LastfmRequestGate
private typealias I = LastfmImage
private typealias L = CoverUnavailableLedger
private typealias LA = LocalArtistAliases
private typealias O = PlayCountOutcome
private typealias QQ = QQSongPlayLink
private typealias T = ChartMerge
private typealias V = PlayCountVariants

private typealias LastfmComposerIntSource = LastfmPageComposer.Source<Int>

@MainActor
func runLastfmTests() {
    checkScrobbleAudit()
    recentListMemoChecks()
    calendarSpanChecks()

    // ---- 镜像状态文件只在后台读(14 章决策 194)----
    do {
        let file = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/LastfmMirrorStatus.swift"), encoding: .utf8)) ?? ""
        let notifier = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/LastfmMirrorNotifier.swift"), encoding: .utf8)) ?? ""
        let refresh = sourceBody("func refresh()", in: file)
        expectEqual(appCodeOccurrences(of: "LastfmMirrorStatus.current") == ["lyrimuse/Settings/LastfmMirrorStatus.swift"]
                    && sourceHas(refresh, "Task.detached(priority: .utility)")
                    && sourceHas(refresh, "LastfmMirrorStatus.current")
                    && sourceHas(refresh, "guard !readInFlight else { return }")
                    && !sourceHas(sourceBody("static func clear()", in: file), "cached"), true,
                    "镜像状态(契约): 只在观察器的后台读里读文件,面板、设置页、clear 都不在主线程上碰它")
        expectEqual(sourceHas(notifier, "watcher.$fileInfo.combineLatest(watcher.$loaded) .filter { $0.1 }"), true,
                    "镜像状态(契约): 通知等第一次读落下再看,读到之前的 nil 不撤通知")
        // debug/lastfm-status 的覆盖只给界面看:通知读状态文件本身,覆盖撤掉后界面回到状态文件的结论。
        let publish = sourceBody("private func publishInfo()", in: file)
        expectEqual(!sourceHas(notifier, "$info") && sourceHas(publish, "debugOverride ?? fileInfo")
                    && sourceHas(sourceBody("private func finishRead(", in: file), "publishInfo()")
                    && sourceHas(sourceBody("func noteCleared()", in: file), "publishInfo()")
                    && !sourceHas(sourceBody("func setDebugOverride(", in: file), "FileIO"), true,
                    "镜像状态(契约): 调试覆盖不弹通知、不写状态文件,撤掉后交还状态文件")
    }

    // ---- 授权成功后桥接用户名(lastfm_user)跟不跟着换 ----
    do {
        let adopt = LastfmBridgeUser.shouldAdoptAuthorized
        expectEqual(adopt("", ""), true, "桥接用户名: 没填过 → 用授权账号")
        expectEqual(adopt("", "old"), true, "桥接用户名: 没填过(之前授权过)→ 用授权账号")
        expectEqual(adopt("Old", "old"), true, "桥接用户名: 就是上次授权的账号(大小写不计)→ 换成新账号")
        expectEqual(adopt("manual", "old"), false, "桥接用户名: 填的是别的账号 → 保留")
        expectEqual(adopt("manual", ""), false, "桥接用户名: 之前没授权过、手填过 → 保留")
    }

    // ---- 「第 N 次听」的作废判据:按最新一条收听的时刻,而不是页内出现次数 ----
    //
    // 页内出现次数在连播同一首歌时会饱和 —— 新的挤进来、旧的挤出去,页内次数**不再增长**,
    // 不能拿来判断要不要作废旧计次。完整推导见 PlayCountRecency 的注释。
    do {
        func at(_ e: Double) -> Date { Date(timeIntervalSince1970: e) }
        let k = "周杰倫|园游会"

        // 同一个 key 多条 → 取**最新**那条(不是第一条也不是最后一条)
        expectEqual(PlayCountRecency.newest([(k, at(1000)), (k, at(3000)), (k, at(2000))])[k], at(3000),
                    "次数作废: 取同曲最新那条的时刻")

        // 页内条数**饱和**时仍然分辨得出"多听了一次" —— 这正是原判据漏掉的那一类:
        // 两批都是 3 条(条数没变),但最新时刻从 3000 前进到 4000
        let before = PlayCountRecency.newest([(k, at(1000)), (k, at(2000)), (k, at(3000))])
        let after = PlayCountRecency.newest([(k, at(2000)), (k, at(3000)), (k, at(4000))])
        expectEqual(before[k], at(3000), "次数作废: 前一批的最新时刻")
        expectEqual(after[k]! > before[k]!, true,
                    "次数作废: 条数不变(3→3)但最新时刻前进 → 必须判成过期(原判据在这里失效)")

        // date 为 nil 的跳过(「正在播放」那条:还没落库、不在 userplaycount 里)
        expectEqual(PlayCountRecency.newest([(k, at(5000)), (k, nil)])[k], at(5000), "次数作废: 无时间戳的条目不参与")
        expectEqual(PlayCountRecency.newest([(k, nil)]).isEmpty, true, "次数作废: 只有无时间戳条目时不产出基线")
        // 不同 key 各自记账(两个写法在 Last.fm 上确实是两个实体)
        expectEqual(PlayCountRecency.newest([(k, at(100)), ("周杰倫|園遊會", at(200))]).count, 2,
                    "次数作废: 两个写法各自一条")
    }

    // ---- 「第 N 次听」判据③:页内自相矛盾 ----
    //
    // 判据①②都要跟上一轮比,而基线只在内存、次数表却持久化 —— App 重启后基线被重设成
    // 「当下」,那首歌不再被播一次就永远等不到作废。实测:缓存冻在 3、真实 12,那一页有
    // 11 行《开不了口 (live)》,视图侧减法把后 8 行全算成 ≤0,整片空白且不自愈。
    // 这一条只看当下这一页站不站得住,无状态,重启后第一轮就生效。
    do {
        func at(_ e: Double) -> Date { Date(timeIntervalSince1970: e) }
        let now = at(10_000)
        let throttle: TimeInterval = 300

        // 用户那一幕:页内 11 行 vs 缓存 3 → 缓存必错。本进程还没问过(nil)→ 立刻作废,
        // 这正是"重启后第一轮就质疑一次"。
        expectEqual(PlayCountRecency.contradicted(onPage: 11, cachedTotal: 3, lastFetched: nil,
                                   now: now, recheckAfter: throttle), true,
                    "判据③: 页内 11 行 > 缓存 3 且从没问过 → 作废")
        // 页内数 <= 缓存总数 = 没有矛盾。等号也不算 —— 缓存里是"到此刻为止的总数",
        // 页内正好看见这么多次是完全自洽的。
        expectEqual(PlayCountRecency.contradicted(onPage: 3, cachedTotal: 3, lastFetched: nil,
                                   now: now, recheckAfter: throttle), false,
                    "判据③: 页内 3 行 = 缓存 3 → 自洽,不作废")
        expectEqual(PlayCountRecency.contradicted(onPage: 2, cachedTotal: 12, lastFetched: nil,
                                   now: now, recheckAfter: throttle), false,
                    "判据③: 页内比缓存少 → 不作废")
        // 节流:Last.fm 自己的 userplaycount 滞后几分钟,刚问过就再问是每轮白发请求
        expectEqual(PlayCountRecency.contradicted(onPage: 11, cachedTotal: 3, lastFetched: at(9_800),
                                   now: now, recheckAfter: throttle), false,
                    "判据③: 200s 前刚问过(< 300s 节流) → 这一轮不重取")
        expectEqual(PlayCountRecency.contradicted(onPage: 11, cachedTotal: 3, lastFetched: at(9_700),
                                   now: now, recheckAfter: throttle), true,
                    "判据③: 距上次 300s 到点 → 重取")
        // 节流只在真有矛盾时才轮得到判 —— 没矛盾的话多久没问过都不该作废
        expectEqual(PlayCountRecency.contradicted(onPage: 1, cachedTotal: 99, lastFetched: at(0),
                                   now: now, recheckAfter: throttle), false,
                    "判据③: 无矛盾时,再久没问过也不作废")
    }

    // ---- 「第 N 次听」判据④:距离上次验证太久,不看页内次数 ----
    //
    // 根因是判据③的第一道闸 `onPage > cachedTotal`,只能抓"缓存明显偏小"的情况
    // (比如缓存冻结在 1、服务端真实是 31 这种量级差):这首歌很久没被主动播放,这次
    // 只是又听了一次重新出现在页面上,onPage=1 恰好没有超过冻住的旧值 1,③直接判
    // "没问题"、压根不会走到"上次验证是多久以前"这一步。这条判据不依赖页内次数,
    // 只问时间,补上这个盲区。
    do {
        func at(_ e: Double) -> Date { Date(timeIntervalSince1970: e) }
        let now = at(1_000_000)
        let maxAge: TimeInterval = 24 * 60 * 60

        // 从没验证过(nil)→ 无条件过期,宁可多查一次
        expectEqual(PlayCountRecency.stale(lastFetched: nil, now: now, maxAge: maxAge), true,
                    "判据④: 从没验证过(nil) → 过期")
        // 刚验证过 → 不过期
        expectEqual(PlayCountRecency.stale(lastFetched: at(1_000_000 - 60), now: now, maxAge: maxAge), false,
                    "判据④: 1 分钟前刚验证过 → 不过期")
        // 恰好到点(>=)→ 过期;差一点没到 → 不过期(边界值两侧都要对)
        expectEqual(PlayCountRecency.stale(lastFetched: at(1_000_000 - 24 * 60 * 60), now: now, maxAge: maxAge), true,
                    "判据④: 恰好 24 小时前验证过 → 过期(>= 边界)")
        expectEqual(PlayCountRecency.stale(lastFetched: at(1_000_000 - 24 * 60 * 60 + 1), now: now, maxAge: maxAge), false,
                    "判据④: 差 1 秒不到 24 小时 → 还不过期")
        // 核心场景:即使页内次数(1)没有超过缓存总数(旧值 1),只要验证时刻够久,判据④
        // 依然要能独立地判定过期——它完全不看这两个数字,这条断言就是在确认这一点
        // (跟判据③形成对比:同样的 onPage=1/cachedTotal=1,contradicted 会判 false)。
        expectEqual(PlayCountRecency.contradicted(onPage: 1, cachedTotal: 1, lastFetched: nil,
                                   now: now, recheckAfter: 300), false,
                    "对比: 判据③在 onPage=1/cachedTotal=1 时判'没问题'(这正是它的盲点)")
        expectEqual(PlayCountRecency.stale(lastFetched: at(1_000_000 - 2 * 24 * 60 * 60), now: now, maxAge: maxAge), true,
                    "判据④: 同样的场景,只看时间就能判过期,不受 onPage/cachedTotal 影响")
    }

    // ---- nowPlayingCount 追赶 trackPlayCounts ----
    //
    // 实测(《Controversy》):换歌那一刻 nowPlayingCount 取到 16(显示 17),trackPlayCounts
    // 随后追到 27(显示 28)——nowPlayingCount 没有任何自愈机制,永远停在 17,直到下一次换歌。
    // 这组用例钉住"只能涨、不能跌"的取舍。
    do {
        // 这一组的 currentPlayCounted 全传 false = "这一次还没落库",也就是
        // 之前唯一存在的那条路径,行为必须逐字不变(下面第二组管已落库的情形)。
        // 正题:trackPlayCounts 学到了更高的总数 → 采纳,+1 换算成显示值
        expectEqual(PlayCountRecency.reconciledNowPlayingCount(current: 17, freshTotal: 27, currentPlayCounted: false), 28,
                    "nowPlayingCount 追赶: 27+1=28,比当前 17 高 → 采纳")
        // 还没显示过(nil,理论上不该发生在这条路径,但当 0 处理不炸)
        expectEqual(PlayCountRecency.reconciledNowPlayingCount(current: nil, freshTotal: 5, currentPlayCounted: false), 6,
                    "nowPlayingCount 追赶: current 为 nil 时按 0 比较")
        // 只能涨、不能跌 —— 新数字更低时必须按兵不动,不能让显示的数字倒退
        expectEqual(PlayCountRecency.reconciledNowPlayingCount(current: 17, freshTotal: 10, currentPlayCounted: false), nil,
                    "nowPlayingCount 追赶: 新总数更低 → 不采纳,返回 nil")
        // 等于当前值:没有新信息,不该触发一次无意义的写入(SwiftUI 不必要的重渲染)
        expectEqual(PlayCountRecency.reconciledNowPlayingCount(current: 17, freshTotal: 16, currentPlayCounted: false), nil,
                    "nowPlayingCount 追赶: 换算后与当前相等 → 不采纳")
        // 差 1 也要涨 —— 阈值判断用的是 > 不是 >=,别把等于的情况错判成"该涨"
        expectEqual(PlayCountRecency.reconciledNowPlayingCount(current: 17, freshTotal: 17, currentPlayCounted: false), 18,
                    "nowPlayingCount 追赶: 新总数比换算前的 total 还高一点 → 仍要涨")
    }

    // ---- 当前这次播放已经落库时不再 +1 ----
    //
    // 第一次听的歌**必然**中招:正是这次 scrobble 让它第一次出现在最近记录里,新 key
    // 无条件取数,必定撞在"已入账、还在播"的窗口上,把同一次收听算两遍。
    do {
        // 正题:总数已经含这一次 → 不加那个 1,维持原数字
        expectEqual(PlayCountRecency.reconciledNowPlayingCount(current: 1, freshTotal: 1, currentPlayCounted: true), nil,
                    "已落库: 1+0=1 与当前相等 → 不动(改之前这里会抬到 2)")
        // 听过 5 次的老歌正在听第 6 次:换歌时取到 5 显示 6,过门槛后总数变 6 → 仍是 6
        expectEqual(PlayCountRecency.reconciledNowPlayingCount(current: 6, freshTotal: 6, currentPlayCounted: true), nil,
                    "已落库: 老歌过门槛后总数追平显示值 → 不动")
        // 收回本次会话里已经多算出来的那一次 —— 否则"只能涨"会把错数字永久焊住
        expectEqual(PlayCountRecency.reconciledNowPlayingCount(current: 2, freshTotal: 1, currentPlayCounted: true), 1,
                    "已落库: 显示 2 而权威值是 1 → 收回多算的那一次")
        // 但只收回**恰好一次**:再低的跌幅只可能是 Last.fm 返回了陈旧值,采纳会来回闪
        expectEqual(PlayCountRecency.reconciledNowPlayingCount(current: 17, freshTotal: 10, currentPlayCounted: true), nil,
                    "已落库: 跌幅超过一次 → 不采纳(陈旧值,实测过 16 vs 27 那种)")
        // 连播同一首:第二遍落库后总数 2 → 直接涨到 2(换歌那一刻的取数被 key 守卫挡住了)
        expectEqual(PlayCountRecency.reconciledNowPlayingCount(current: 1, freshTotal: 2, currentPlayCounted: true), 2,
                    "已落库: 连播第二遍 → 照常涨")
        // freshTotal 0 且已落库:算出来是 0,不该显示"第 0 次听"
        expectEqual(PlayCountRecency.reconciledNowPlayingCount(current: nil, freshTotal: 0, currentPlayCounted: true), nil,
                    "已落库: 换算成 0 → 不采纳,没有第 0 次听")
    }

    // ---- currentPlayIsScrobbled: 这次播放落库没有 ----
    do {
        func at(_ e: Double) -> Date { Date(timeIntervalSince1970: e) }
        let start = at(1_000_000)
        // Last.fm 的 scrobble 时间戳记的是**开播时刻**,所以两者本该几乎相等
        expectEqual(PlayCountRecency.currentPlayIsScrobbled(newestScrobbleAt: start, playStart: start), true,
                    "落库判定: 时刻完全相等 → 就是这一次")
        expectEqual(PlayCountRecency.currentPlayIsScrobbled(newestScrobbleAt: at(1_000_003), playStart: start), true,
                    "落库判定: 差几秒(锚点外推/时钟偏差)仍算这一次")
        expectEqual(PlayCountRecency.currentPlayIsScrobbled(newestScrobbleAt: at(1_000_119), playStart: start), true,
                    "落库判定: 119 秒仍在 120 秒容差内")
        // 几天前听过同一首歌那条记录,绝不能被当成这一次
        expectEqual(PlayCountRecency.currentPlayIsScrobbled(newestScrobbleAt: at(1_000_000 - 3 * 24 * 60 * 60),
                                             playStart: start), false,
                    "落库判定: 几天前的旧记录不算这一次")
        expectEqual(PlayCountRecency.currentPlayIsScrobbled(newestScrobbleAt: at(1_000_121), playStart: start), false,
                    "落库判定: 超出容差 → 不算")
        // 两个 nil 都按"不知道"处理 = 退回 +1 的老行为,宁可多算也不凭空少算
        expectEqual(PlayCountRecency.currentPlayIsScrobbled(newestScrobbleAt: nil, playStart: start), false,
                    "落库判定: 这首歌还没有任何已落库记录 → 按没入账算")
        expectEqual(PlayCountRecency.currentPlayIsScrobbled(newestScrobbleAt: start, playStart: nil), false,
                    "落库判定: 没有播放锚点 → 按没入账算")
    }

    // ---- LastfmHistoryPaging:历史扫描换页大小时页码按条数换算 ----
    do {
        expectEqual(LastfmHistoryPaging.pageSize % LastfmHistoryPaging.fallbackPageSize, 0, "历史分页: 小页整除大页,换页大小才换算得出同一个起点")
        expectEqual(LastfmHistoryPaging.page(1, convertingFrom: 1000, to: 200), 1, "历史分页: 第 1 页失败 → 小页第 1 页")
        expectEqual(LastfmHistoryPaging.page(3, convertingFrom: 1000, to: 200), 11, "历史分页: 大页第 3 页从第 2001 条起 = 小页第 11 页")
        expectEqual(LastfmHistoryPaging.page(3, convertingFrom: 1000, to: 300), nil, "历史分页: 不整除时不换算")
        expectEqual(LastfmHistoryPaging.page(0, convertingFrom: 1000, to: 200), nil, "历史分页: 页码从 1 起")
        expectEqual(LastfmHistoryPaging.shouldCheckpoint(afterPage: 2, limit: 1000), true, "历史分页: 大页每 2 页落断点")
        expectEqual(LastfmHistoryPaging.shouldCheckpoint(afterPage: 3, limit: 1000), false, "历史分页: 大页单数页不落断点")
        expectEqual(LastfmHistoryPaging.shouldCheckpoint(afterPage: 10, limit: 200), true, "历史分页: 小页(旧断点)仍是每 10 页")
        expectEqual(LastfmHistoryPaging.shouldCheckpoint(afterPage: 15, limit: 200), false, "历史分页: 小页第 15 页不落断点")
    }

    // ---- LastfmRecentTracksPage:合并历史扫描的分页解析 ----
    //
    // ensureTitleFormsIndex(写法索引)和 refreshDailyCounts(热力图)原来各自写了一遍这段
    // 解析,合并成一次扫描后收成一份纯函数。这组用例钉住合并前两处分别覆盖到的行为:
    // 单条时 track 是对象不是数组的怪癖、nowPlaying 行没有 uts 但仍要产出 Row(供写法
    // 索引收割)、totalPages 解析、响应形状不对时返回 nil。
    do {

        func trackObj(name: String, artist: String, uts: String? = nil, nowPlaying: Bool = false) -> [String: Any] {
            var t: [String: Any] = ["name": name, "artist": ["#text": artist]]
            if nowPlaying {
                t["@attr"] = ["nowplaying": "true"]
            } else if let uts {
                t["date"] = ["uts": uts]
            }
            return t
        }

        func page(_ tracks: Any, totalPages: String = "1") -> [String: Any] {
            ["recenttracks": ["@attr": ["totalPages": totalPages], "track": tracks]]
        }

        // 多条:正常数组
        do {
            let json = page([
                trackObj(name: "开不了口", artist: "周杰倫", uts: "1700000000"),
                trackObj(name: "夜曲", artist: "周杰倫", nowPlaying: true),
            ], totalPages: "5")
            let result = LastfmRecentTracksPage.parse(json)
            expectEqual(result?.totalPages, 5, "历史扫描解析: totalPages")
            expectEqual(result?.rows.count, 2, "历史扫描解析: 两行都产出 Row")
            expectEqual(result?.rows[0], .init(artist: "周杰倫", title: "开不了口", uts: 1_700_000_000),
                        "历史扫描解析: 落库的行带 uts")
            expectEqual(result?.rows[1].uts, nil,
                        "历史扫描解析: nowPlaying 行 uts 为 nil,但仍产出 Row(供写法索引收割)")
        }

        // 单条:Last.fm 的怪癖——track 是对象不是数组
        do {
            let json = page(trackObj(name: "十年", artist: "陳奕迅", uts: "1600000000"))
            let result = LastfmRecentTracksPage.parse(json)
            expectEqual(result?.rows.count, 1, "历史扫描解析: 单条 track 是对象也要解出来")
            expectEqual(result?.rows.first?.title, "十年", "历史扫描解析: 单条对象的字段对得上")
        }

        // 畸形行:有 date 但 uts 不是合法数字 —— 仍产出 Row(供收割),uts 为 nil
        do {
            let json = page([["name": "畸形", "artist": ["#text": "X"], "date": ["uts": "not-a-number"]]])
            let result = LastfmRecentTracksPage.parse(json)
            expectEqual(result?.rows.first?.uts, nil, "历史扫描解析: uts 解析失败时为 nil,不是整行丢弃")
            expectEqual(result?.rows.first?.artist, "X", "历史扫描解析: 畸形行仍保留 artist/title 供收割")
        }

        // 没有日期的老收听(接口报成 1970 年前后):仍产出 Row 供收割,不带时刻
        do {
            let json = page([trackObj(name: "老歌", artist: "A", uts: "30540"), trackObj(name: "早一秒", artist: "A", uts: "1033430399"),
                             trackObj(name: "正好", artist: "A", uts: "1033430400")])
            expectEqual(LastfmRecentTracksPage.parse(json)?.rows.map(\.uts), [nil, nil, 1_033_430_400], "历史扫描解析: 没有日期的不进按天次数")
        }
        expectEqual(LastfmUndatedListens.droppingUndated(["1970-01-01": 9, "1999-12-31": 1, "2002-10-01": 2, "2026-12-23": 3]),
                    ["2002-10-01": 2, "2026-12-23": 3], "没有日期: 旧快照里 1970 年那天去掉")
        expectEqual([nil, Date(timeIntervalSince1970: 60), Date(timeIntervalSince1970: 1_700_000_000)].map { LastfmUndatedListens.dated($0) },
                    [nil, nil, Date(timeIntervalSince1970: 1_700_000_000)], "没有日期: 首次、上次听不显示 1970 年")

        // 响应形状不对:调用方应视为这一页失败
        expectEqual(LastfmRecentTracksPage.parse(["unexpected": 1]) == nil, true, "历史扫描解析: 缺 recenttracks 返回 nil")
        expectEqual(LastfmRecentTracksPage.parse(["recenttracks": ["track": []]]) == nil, true, "历史扫描解析: 缺 @attr 返回 nil")

        // 空列表(账号没有任何 scrobble):不是错误,是"这一页零行"
        let empty = LastfmRecentTracksPage.parse(page([]))
        expectEqual(empty?.rows.count, 0, "历史扫描解析: 空 track 数组产出零行,不是 nil")

        // 缺 name/artist 的行整条丢弃,不产出半残的 Row
        let missingField = LastfmRecentTracksPage.parse(page([["artist": ["#text": "只有歌手没有歌名"]]]))
        expectEqual(missingField?.rows.count, 0, "历史扫描解析: 缺 name 的行整条丢弃")
    }

    // ---- Last.fm GET query 的双重编码 ----
    //
    // 端点会对 query value 多解一次码(第二遍是 form-urlencoded 口径,`+` 当空格),所以
    // `+` 和 `%` 必须各多编一层。实测:track=…%2B… → error 6 Track not found;
    // track=…%252B… → 命中 userplaycount=2。用真实存在的乐队 `+44` 独立验证过是端点级行为。
    // URLComponents.queryItems 走的 urlQueryAllowed **放行 `+`**,正是这个坑的入口。
    do {
        expectEqual(LastfmQuery.escape("夜曲+窃爱 (Live)"),
                    "%E5%A4%9C%E6%9B%B2%252B%E7%AA%83%E7%88%B1%20%28Live%29",
                    "lastfm query: 加号编成 %252B(实测这一串才命中)")
        expectEqual(LastfmQuery.escape("+44"), "%252B44", "lastfm query: 乐队名 +44")
        // 百分号同理要多编一层:服务端解两遍才还原成字面 %
        expectEqual(LastfmQuery.escape("100%"), "100%2525", "lastfm query: 百分号编成 %2525")
        // 顺序守卫:先换 % 再换 + —— 反过来的话 %2B 里的 % 会被再啃一遍变成 %2525 2B
        expectEqual(LastfmQuery.escape("a+b%c"), "a%252Bb%2525c", "lastfm query: 加号与百分号同时出现")
        // 不含这两个字符的 value 必须跟标准编码逐字节相同 —— 这是"对既有请求零影响"的依据
        expectEqual(LastfmQuery.escape("开不了口 (live)"),
                    "%E5%BC%80%E4%B8%8D%E4%BA%86%E5%8F%A3%20%28live%29",
                    "lastfm query: 不含 +/% 时与标准编码一致")
        expectEqual(LastfmQuery.escape("Beyond"), "Beyond", "lastfm query: 纯 ASCII 原样")
        // 空格用 %20 而不是 +(用 + 会被第二遍解码当成空格,结果碰巧也对,但两侧口径要一致)
        expectEqual(LastfmQuery.escape("a b").contains("+"), false, "lastfm query: 空格不编成加号")
        expectEqual(LastfmQuery.queryString([("method", "track.getinfo"), ("track", "+44")]),
                    "method=track.getinfo&track=%252B44", "lastfm query: 拼串按传入顺序")
    }

    // ---- LastfmSignature:授权 / 喜欢用的 api_sig ----
    //
    // 跟引擎 lastfmsign_test.go 是同一组向量:两边各算各的签名,任一处的排序或编码分叉,
    // 对应那一侧就红。签错的表现是 Last.fm 报 error 13(Invalid method signature),连不上账号。
    do {
        expectEqual(LastfmSignature.sign(["method": "auth.getsession", "api_key": "KEY", "token": "TOK"], secret: "SECRET"),
                    "7159147741f8ad64a31b34b8a529be00", "lastfm 签名: auth.getsession")
        expectEqual(LastfmSignature.sign(["method": "track.love", "artist": "周杰倫", "track": "晴天", "api_key": "KEY", "sk": "SK"],
                           secret: "SECRET"),
                    "937db1b27d3985a7c3b885731c6f2964", "lastfm 签名: 中文值按 UTF-8 字节拼")
        expectEqual(LastfmSignature.sign(["artist[0]": "A", "artist[10]": "B", "artist[2]": "C", "method": "track.scrobble",
                            "api_key": "KEY", "sk": "SK"], secret: "SECRET"),
                    "5659761ac217b49797f2e0103d7866aa", "lastfm 签名: 键名按字节序,artist[10] 在 artist[2] 前")
        expectEqual(LastfmSignature.sign(["method": "auth.getsession", "api_key": "KEY", "token": "TOK", "format": "json", "callback": "cb"],
                           secret: "SECRET"),
                    "7159147741f8ad64a31b34b8a529be00", "lastfm 签名: format / callback 不进签名,整包传进来也签得对")
    }

    // ---- LastfmImage:图片字段取哪一张、万能占位星当没有 ----
    do {
        let star = "https://lastfm.freetls.fastly.net/i/u/174s/\(I.placeholderHash).png"
        func img(_ size: String, _ url: String) -> [String: Any] { ["size": size, "#text": url] }
        expectEqual(I.pick([img("small", "s"), img("large", "L"), img("extralarge", "XL")]), "L",
                    "lastfm 图: 有 large 取 large")
        expectEqual(I.pick([img("small", "s"), img("extralarge", "XL")]), "XL", "lastfm 图: 没 large 退 extralarge")
        expectEqual(I.pick([img("small", "s"), img("medium", "M")]), "M", "lastfm 图: 都没有退最后一项")
        expectEqual(I.pick([img("large", star)]), nil, "lastfm 图: 占位星当没有图")
        expectEqual(I.pick([img("large", ""), img("extralarge", "XL")]), "XL",
                    "lastfm 图: large 是空串退 extralarge(跟引擎同规则)")
        expectEqual(I.pick([img("large", ""), img("extralarge", ""), img("mega", "MG")]), "MG",
                    "lastfm 图: 前两档都是空串退最后一项")
        expectEqual(I.pick([img("small", ""), img("large", ""), img("extralarge", "")]), nil,
                    "lastfm 图: 全是空串就是没有图")
        expectEqual(I.pick([] as [[String: Any]]), nil, "lastfm 图: 空数组")
        expectEqual(I.pick("not an array"), nil, "lastfm 图: 形状不对")
        expectEqual(I.pick(nil), nil, "lastfm 图: 缺字段")
        expectEqual(I.usable("https://x/a.png"), "https://x/a.png", "lastfm 图: 现成 URL 原样")
        expectEqual(I.usable(star), nil, "lastfm 图: 现成 URL 是占位星")
        expectEqual(I.usable(""), nil, "lastfm 图: 空串")
        expectEqual(I.usable(nil), nil, "lastfm 图: nil")
    }

    // ---- LastfmRecentRows:最近记录逐行解析 + 重复序号 ----
    //
    // dup 是行 id 的一部分:只在「同一时刻 + 同一首歌」之间编号。换成整表行号的话,每来一条新
    // scrobble 后面所有行的 id 全变,列表会被当成整张替换、滚动位置被顶回去。
    do {
        func track(_ title: String, _ artist: String, uts: String?, album: String? = nil,
                   image: String? = nil) -> [String: Any] {
            var t: [String: Any] = ["name": title, "artist": ["#text": artist]]
            if let uts { t["date"] = ["uts": uts] }
            if let album { t["album"] = ["#text": album] }
            if let image { t["image"] = [["size": "large", "#text": image]] }
            return t
        }
        let star = "https://x/\(LastfmImage.placeholderHash).png"
        let json: [String: Any] = ["recenttracks": ["track": [
            track("Now", "A", uts: nil),
            track("Song", "A", uts: "1700000100", album: "Al", image: "https://x/a.png"),
            track("Song", "A", uts: "1700000100"),
            track("Song", "A", uts: "1700000000", image: star),
            track("", "A", uts: "1699999999"),
        ]]]
        let rows = LastfmRecentRows.parse(json)
        expectEqual(rows.count, 4, "最近记录: 没有曲名的行跳过")
        expectEqual(rows.first?.uts, nil, "最近记录: 正在播放那行没有时间")
        expectEqual(rows.map(\.dup), [0, 0, 1, 0], "最近记录: 同一时刻同一首歌才递增序号")
        expectEqual(rows[1], LastfmRecentRows.Row(dup: 0, title: "Song", artist: "A", album: "Al", image: "https://x/a.png",
                                   uts: 1_700_000_100), "最近记录: 字段齐全")
        expectEqual(rows[3].image, nil, "最近记录: 占位星当没有图")
        // 新 scrobble 插在最前面,已有行的 dup 不变(id 稳定)
        var grown = json
        grown["recenttracks"] = ["track": [track("Song", "A", uts: "1700000200")]
            + ((json["recenttracks"] as? [String: Any])?["track"] as? [[String: Any]] ?? [])]
        expectEqual(LastfmRecentRows.parse(grown).dropFirst().map(\.dup), rows.map(\.dup), "最近记录: 头部新增一条,旧行序号不变")
        // 只有一条时 Last.fm 给的是对象不是数组(同 LastfmRecentTracksPage):照样解出这一条。
        expectEqual(LastfmRecentRows.parse(["recenttracks": ["track": ["name": "Solo"]]]).map(\.title), ["Solo"],
                    "最近记录: track 是单个对象时解出这一条")
        expectEqual(LastfmRecentRows.parse(["recenttracks": ["track": "garbage"]]).isEmpty, true,
                    "最近记录: track 既不是数组也不是对象时返回空")
        expectEqual(LastfmRecentRows.parse([:]).isEmpty, true, "最近记录: 缺字段")
    }

    // ---- LastfmRequestGate:App 侧 Last.fm 限速队列的放行顺序与冷却 ----
    do {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var g = G()
        g.enqueue(1, .background, now: t0)
        g.enqueue(2, .background, now: t0)
        g.enqueue(3, .interactive, now: t0)
        g.enqueue(4, .interactive, now: t0)
        var order: [Int] = []
        while let id = g.popNext() { order.append(id) }
        expectEqual(order, [3, 4, 1, 2], "限速队列: 前台先走,同一优先级按排队顺序")
        expectEqual(g.isEmpty, true, "限速队列: 放完即空")
        expectEqual(g.popNext(), nil, "限速队列: 空队列取不到")

        var c = G()
        expectEqual(c.waitBeforeRelease(now: t0), 0, "限速队列: 没有冷却不用等")
        c.extendCooldown(until: t0.addingTimeInterval(60))
        c.extendCooldown(until: t0.addingTimeInterval(10))
        expectEqual(c.waitBeforeRelease(now: t0), 60, "限速队列: 冷却只往后推,较早的不覆盖较晚的")
        c.adoptSharedCooldown(t0.addingTimeInterval(90))
        expectEqual(c.waitBeforeRelease(now: t0), 90, "限速队列: 共享窗口更晚就并入")
        c.adoptSharedCooldown(nil)
        expectEqual(c.waitBeforeRelease(now: t0), 90, "限速队列: 共享窗口没有期限时不动")
        expectEqual(c.waitBeforeRelease(now: t0.addingTimeInterval(100)), 0, "限速队列: 过了冷却期不用等")

        // 传输失败退避:连续 3 次才开始冷却;冷却期内再失败不跳级;过了冷却再失败升一级;拿到响应清零。
        var net = G()
        expectEqual(net.noteTransportFailure(now: t0), nil, "传输退避: 第 1 次失败不冷却")
        expectEqual(net.noteTransportFailure(now: t0), nil, "传输退避: 第 2 次失败不冷却")
        expectEqual(net.noteTransportFailure(now: t0), 15, "传输退避: 连续第 3 次失败冷却 15 秒")
        expectEqual(net.waitBeforeRelease(now: t0), 15, "传输退避: 整条队列一起等")
        expectEqual(net.noteTransportFailure(now: t0.addingTimeInterval(5)), nil,
                    "传输退避: 同一批在途请求在冷却期内接着失败,不跳级")
        expectEqual(net.noteTransportFailure(now: t0.addingTimeInterval(16)), 30, "传输退避: 冷却过后试探还是失败,升到 30 秒")
        for step in 0..<10 { _ = net.noteTransportFailure(now: t0.addingTimeInterval(1_000 + Double(step) * 1_000)) }
        expectEqual(net.noteTransportFailure(now: t0.addingTimeInterval(20_000)), 300, "传输退避: 封顶 5 分钟")
        net.noteResponse()
        expectEqual(net.noteTransportFailure(now: t0.addingTimeInterval(30_000)), nil, "传输退避: 拿到响应后计数清零,重新数 3 次")
        expectEqual(G.isTransportFailure(URLError(.timedOut)), true, "传输退避: 超时算链路失败")
        expectEqual(G.isTransportFailure(URLError(.cancelled)), false, "传输退避: 取消不算")
    }

    // ---- AuditSummaryWindow:高频请求的审计按分钟汇总 ----
    do {
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        var w = AuditSummaryWindow(start: t0)
        expectEqual(w.add(durationMs: 3, now: t0), nil, "审计汇总: 窗口内不出行")
        expectEqual(w.add(durationMs: 9, now: t0.addingTimeInterval(20)), nil, "审计汇总: 不满 60 秒不出行")
        expectEqual(w.add(durationMs: 120, now: t0.addingTimeInterval(59)), nil, "审计汇总: 59 秒仍在窗口里")
        expectEqual(w.add(durationMs: 5, now: t0.addingTimeInterval(61)), "count=3 p50_ms=9 max_ms=120 span_s=61",
                    "审计汇总: 满 60 秒的下一次调用结算旧窗口")
        expectEqual(w.durations, [5], "审计汇总: 这一次记进新窗口")
        var idleWindow = AuditSummaryWindow(start: t0)
        expectEqual(idleWindow.add(durationMs: 4, now: t0.addingTimeInterval(500)), nil,
                    "审计汇总: 空窗口隔了很久才来第一次,从这一次开新窗口,不出空汇总")
    }

    // ---- ChartComparison / ChartMovement:「听得最多」榜单跟上一期比的名次升降 ----
    //
    // 上一期是紧挨着本期之前、同样长的窗口;三个长度跟引擎 topArtistsPeriodSpan 同一组。
    do {
        expectEqual(ChartComparison.span(forPeriod: "7day"), 7 * 86_400, "榜单升降: 近 7 天")
        expectEqual(ChartComparison.span(forPeriod: "1month"), 30 * 86_400, "榜单升降: 近 30 天(跟 Last.fm 1month 滚动榜同口径)")
        expectEqual(ChartComparison.span(forPeriod: "12month"), 365 * 86_400, "榜单升降: 近一年")
        expectEqual(ChartComparison.span(forPeriod: "overall"), nil, "榜单升降: 全部没有上一期")
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let w = ChartComparison.previousWindow(span: 7 * 86_400, now: now)
        expectEqual(w.to, now.addingTimeInterval(-7 * 86_400), "榜单升降: 上一期结束于本期开始")
        expectEqual(w.from, now.addingTimeInterval(-14 * 86_400), "榜单升降: 上一期同样长")

        let cur = [ChartComparison.key(artist: "Prince", name: "Bambi"), ChartComparison.key(artist: "prince", name: "3121"),
                   ChartComparison.key(artist: "A", name: "New Song")]
        let prev = [ChartComparison.key(artist: "PRINCE", name: "3121"), ChartComparison.key(artist: "X", name: "Y"), ChartComparison.key(artist: "Prince", name: "BAMBI"),
                    ChartComparison.key(artist: "Prince", name: "Bambi")]
        expectEqual(ChartComparison.previousRanks(current: cur, previous: prev), [3, 1, 0],
                    "榜单升降: 按歌手+名称对齐,大小写不算差异,重复取靠前,上一期没有为 0")
        expectEqual(ChartComparison.key(artist: "A", name: "B") == ChartComparison.key(artist: "AB", name: ""), false,
                    "榜单升降: 歌手和名称之间有分隔,拼接不会撞键")

        let albums: [String: Any] = ["weeklyalbumchart": ["album": [
            ["name": "Xscape", "playcount": "12", "artist": ["#text": "Michael Jackson"]],
            ["name": "", "playcount": "3", "artist": ["#text": "Nobody"]],
            ["name": "15", "playcount": "5", "artist": ["#text": "方大同"]],
        ]]]
        let parsed = ChartComparison.parseWeeklyChart(albums, container: "weeklyalbumchart", item: "album")
        expectEqual(parsed?.keys, [ChartComparison.key(artist: "Michael Jackson", name: "Xscape"), ChartComparison.key(artist: "方大同", name: "15")],
                    "榜单升降: 周榜按名次取对齐键,没有名称的行跳过")
        expectEqual(parsed?.listens, 17, "榜单升降: 合计次数(判上一期有没有收听)")
        let single: [String: Any] = ["weeklyartistchart": ["artist": ["name": "Alpha", "playcount": "4"]]]
        expectEqual(ChartComparison.parseWeeklyChart(single, container: "weeklyartistchart", item: "artist")?.keys,
                    [ChartComparison.key(artist: "", name: "Alpha")], "榜单升降: 只有一条时是对象也认")
        let empty: [String: Any] = ["weeklytrackchart": ["track": [] as [Any]]]
        expectEqual(ChartComparison.parseWeeklyChart(empty, container: "weeklytrackchart", item: "track")?.listens, 0,
                    "榜单升降: 上一期没有收听 = 合计 0,不是解析失败")
        expectEqual(ChartComparison.parseWeeklyChart(["error": 6], container: "weeklytrackchart", item: "track") == nil, true,
                    "榜单升降: 形状不对当作取数失败")

        expectEqual(ChartMovement.of(rank: 3, previousRank: nil), nil, "榜单升降: 没有可比的上一期不显示")
        expectEqual(ChartMovement.of(rank: 3, previousRank: 0), .new, "榜单升降: 上一期没进榜 = 新")
        expectEqual(ChartMovement.of(rank: 3, previousRank: 3), .same, "榜单升降: 名次没变")
        expectEqual(ChartMovement.of(rank: 2, previousRank: 5), .up(3), "榜单升降: 前进 3 名")
        expectEqual(ChartMovement.of(rank: 5, previousRank: 2), .down(3), "榜单升降: 后退 3 名")
        expectEqual(ChartMovement.up(3).stepText, "3", "榜单升降: 数字")
        expectEqual(ChartMovement.up(99).stepText, "99", "榜单升降: 99 照常显示")
        expectEqual(ChartMovement.up(157).stepText, "99+", "榜单升降: 超过 99 显示 99+")
        expectEqual(ChartMovement.new.stepText, nil, "榜单升降: 新没有数字")
    }

    // ---- ChartMerge:歌曲榜把同一首歌、专辑榜把同一张专辑的不同写法并成一行 ----
    do {
        func r(_ artist: String, _ name: String, _ n: Int) -> ChartRow { ChartRow(artist: artist, name: name, playcount: n) }
        // 键由测试给定,只测排名、显示写法、求和
        let byName = { T.KeyMemo { $0.name.lowercased() } }
        let m = T.merge([r("A", "Love Song", 112), r("A", "頌海", 92), r("B", "x", 90), r("Khalil", "頌海", 58),
                         r("A", "love song", 3)], key: byName())
        expectEqual(m.map(\.playcount), [150, 115, 90], "歌曲榜合并: 次数相加后按合计重新排名")
        expectEqual(m.first.map { "\($0.artist)|\($0.name)" }, "A|頌海", "歌曲榜合并: 显示成员里次数最多的那种写法")
        expectEqual(m.first?.variants, [r("Khalil", "頌海", 58)], "歌曲榜合并: 其余写法留在 variants")
        expectEqual(m.last?.variants, [], "歌曲榜合并: 只有一种写法时 variants 为空")
        let shout = T.merge([r("PRINCE", "1999", 40), r("Prince", "1999", 20), r("Prince", "1999 (Remastered)", 30)], key: byName())
        expectEqual(shout.first.map { "\($0.artist)|\($0.name)|\($0.playcount)" }, "Prince|1999|60",
                    "歌曲榜合并: 只差大小写的写法不挑全大写的(次数多也一样)")
        expectEqual(T.merge([r("JENNIE", "FALLEN ANGEL", 10), r("Jennie", "Fallen Angel", 2)], key: byName()).first?.name, "Fallen Angel",
                    "歌曲榜合并: 歌名全大写同样不挑")
        expectEqual(T.merge([r("DAY6", "x", 3), r("Other", "x", 1)], key: byName()).first?.artist, "DAY6",
                    "歌曲榜合并: 没有只差大小写的另一种写法时全大写照用")
        let sharedSample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("shared/testdata/name-shouts.json")
        let shoutCases = (try? Data(contentsOf: sharedSample)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
        expectEqual(shoutCases.count >= 5, true, "全大写判据: 读到了共用样例")
        expectEqual(shoutCases.filter { T.nameShouts($0["name"] as? String ?? "") != ($0["shouts"] as? Bool) }.map { $0["name"] as? String ?? "" },
                    [], "全大写判据: 跟引擎 artistNameShouts 同一份样例")
        let named = T.chart(current: [r("PRINCE", "1999", 4)], previous: nil, limit: 5, key: byName(),
                            names: [r("Prince", "1999", 20), r("PRINCE", "1999", 4)])
        expectEqual(named.first.map { "\($0.row.artist)|\($0.row.name)|\($0.row.playcount)" }, "Prince|1999|4",
                    "定名档: 显示写法沿用全部档合并出来的,次数仍是本期的")
        expectEqual(named.first?.row.variants, [r("PRINCE", "1999", 4)], "定名档: 本期真听的写法留在 variants")
        expectEqual(T.chart(current: [r("A", "x", 3)], previous: nil, limit: 5, key: byName(), names: [r("B", "y", 9)]).first?.row.artist, "A",
                    "定名档: 全部档里没有这个键照本期自己挑")
        let tie = T.merge([r("X", "同", 5), r("Y", "同", 5), r("Z", "另", 10)], key: byName())
        expectEqual(tie.map(\.artist), ["X", "Z"], "歌曲榜合并: 成员平手显示先出现的;合计平手保持首次出现的先后")
        var calls = 0
        let counting = T.KeyMemo { calls += 1; return $0.name }
        _ = T.merge([r("A", "x", 3), r("A", "x", 2)], key: counting)
        _ = T.merge([r("A", "x", 1)], key: counting)
        expectEqual(calls, 1, "歌曲榜合并: 同一种写法只算一次键(本期和上一期共用一张记忆表)")

        expectEqual(T.merge([r("B", "x", 3), r("A", "x", 9)], key: byName()).first?.artist, "A",
                    "歌曲榜合并: 输入没按次数排时也显示次数最多的写法")

        // 一档榜单:取前 limit 行;上一期按同一把尺子合并之后再排名次(x 在上一期是 3 + 3 = 6 次,排第 1)
        let ranked = T.chart(current: [r("A", "x", 10), r("B", "y", 8), r("C", "z", 1)],
                             previous: [r("B", "y", 5), r("A", "X", 3), r("C", "x", 3)], limit: 2, key: byName())
        expectEqual(ranked.map(\.row.name), ["x", "y"], "歌曲榜合并: 合并后取前 limit 行")
        expectEqual(ranked.map(\.previousRank), [1, 2], "歌曲榜合并: 上一期合并后再对齐名次")
        expectEqual(T.chart(current: [r("A", "x", 1)], previous: [], limit: 50, key: byName()).map(\.previousRank), [0],
                    "歌曲榜合并: 上一期里没有 = 0")
        expectEqual(T.chart(current: [r("A", "x", 1)], previous: nil, limit: 50, key: byName()).map(\.previousRank), [nil],
                    "歌曲榜合并: 没有可比的上一期 = nil")

        // 真的折叠键(「第 N 次听」那一把):繁简、合唱归首位、Remaster 尾巴并成一首;Live 版、别人唱的同名歌不并
        PlayCountFold.setLocalArtistAliases([:])
        PlayCountFold.setLocalTitleAliases([:])
        let real = T.merge([r("方大同", "曇花", 71), r("方大同", "昙花", 60), r("方大同", "流沙 - Live", 20), r("方大同", "流沙", 10),
                            r("Michael Jackson", "Bad", 18), r("方大同", "Bad", 73),
                            r("Prince & The Revolution", "Purple Rain", 67), r("Prince", "Purple Rain", 6),
                            r("宇多田ヒカル", "First Love", 52), r("宇多田ヒカル", "First Love (Remastered 2014)", 39)], key: .songs())
        expectEqual(real.map { "\($0.artist)|\($0.name)|\($0.playcount)" },
                    ["方大同|曇花|131", "宇多田ヒカル|First Love|91", "方大同|Bad|73", "Prince & The Revolution|Purple Rain|73",
                     "方大同|流沙 - Live|20", "Michael Jackson|Bad|18", "方大同|流沙|10"],
                    "歌曲榜合并: 繁简 / 合唱归首位 / 再版尾巴并;Live 版和别人唱的同名歌各是一首")

        // 专辑榜:歌手跟歌曲榜同一把尺子(合唱归首位、罗马字艺名折到中文名),专辑名的繁简、再版 / Explicit 尾巴、
        // 中英双语拼接名并;现场专辑、Deluxe、方括号里的标记不并;歌名别名表不用在专辑名上
        PlayCountFold.setLocalArtistAliases(["khalilfong": "方大同"])
        PlayCountFold.setLocalTitleAliases([PlayCountFold.canonicalArtistKey("方大同"): [PlayCountFold.foldTitle("Love Love Love"): "爱爱爱"]])
        let albums = T.merge([r("方大同", "15", 1061), r("方大同", "愛愛愛", 687), r("Michael Jackson", "Xscape (Deluxe)", 722),
                              r("宇多田ヒカル", "First Love", 474), r("宇多田ヒカル", "First Love (Remastered 2014)", 186),
                              r("丁世光", "實況電影 The Script of Destiny", 161), r("Prince & The Revolution", "Purple Rain", 133),
                              r("丁世光", "实况电影", 79), r("方大同", "爱爱爱", 73), r("方大同", "15 (Live in Hong Kong 2011)", 48),
                              r("Michael Jackson", "Xscape", 26), r("Michael Jackson & Justin Timberlake", "Xscape (Deluxe)", 15),
                              r("Ariana Grande", "petal [Explicit]", 11), r("Prince", "Purple Rain (Explicit)", 9),
                              r("Khalil Fong", "愛愛愛", 5), r("Ariana Grande", "petal", 5), r("方大同", "Love Love Love", 4)],
                             key: .albums())
        expectEqual(albums.map { "\($0.artist)|\($0.name)|\($0.playcount)" },
                    ["方大同|15|1061", "方大同|愛愛愛|765", "Michael Jackson|Xscape (Deluxe)|737", "宇多田ヒカル|First Love|660",
                     "丁世光|實況電影 The Script of Destiny|240", "Prince & The Revolution|Purple Rain|142",
                     "方大同|15 (Live in Hong Kong 2011)|48", "Michael Jackson|Xscape|26", "Ariana Grande|petal [Explicit]|11",
                     "Ariana Grande|petal|5", "方大同|Love Love Love|4"],
                    "专辑榜合并: 繁简 / 罗马字艺名 / 合唱归首位 / 再版与 Explicit 尾巴 / 中英双语名并;现场专辑、Deluxe、方括号标记、歌名别名不并")
        expectEqual(PlayCountFold.albumFamilyKey(artist: "Khalil Fong", album: "愛愛愛"),
                    PlayCountFold.albumFamilyKey(artist: "方大同", album: "爱爱爱"), "专辑榜合并: 罗马字艺名与繁简写法是同一个键")
        expectEqual(T.chart(current: [r("方大同", "愛愛愛", 7), r("方大同", "15", 6), r("Khalil Fong", "爱爱爱", 2)],
                            previous: [r("方大同", "15", 9), r("Khalil Fong", "愛愛愛", 4), r("方大同", "爱爱爱", 3)],
                            limit: 50, key: .albums()).map(\.previousRank), [2, 1],
                    "专辑榜合并: 上一期按同一张专辑合并后再对齐名次")
        PlayCountFold.setLocalArtistAliases([:])
        PlayCountFold.setLocalTitleAliases([:])

        // 周榜逐行:带次数,没有名称的行跳过、也不计入合计
        let weekly: [String: Any] = ["weeklytrackchart": ["track": [
            ["name": "曇花", "playcount": "7", "artist": ["#text": "方大同"]],
            ["name": "", "playcount": "2", "artist": ["#text": "X"]],
            ["name": "昙花", "playcount": "4", "artist": ["#text": "方大同"]],
        ]]]
        let rows = ChartComparison.parseWeeklyChartRows(weekly, container: "weeklytrackchart", item: "track")
        expectEqual(rows?.rows, [r("方大同", "曇花", 7), r("方大同", "昙花", 4)], "周榜逐行: 按名次带出次数")
        expectEqual(rows?.listens, 11, "周榜逐行: 合计次数")
        expectEqual(ChartComparison.parseWeeklyChart(weekly, container: "weeklytrackchart", item: "track")?.keys,
                    [ChartComparison.key(artist: "方大同", name: "曇花"), ChartComparison.key(artist: "方大同", name: "昙花")],
                    "周榜逐行: 专辑榜那条对齐键照旧")

        // 歌手展开行同样合并;引擎算的共几首、共几次不动
        let line = #"{"rows":{"方大同":{"tracks":[{"name":"曇花","artist":"方大同","playCount":71},{"name":"Love Song","artist":"方大同","playCount":65},{"name":"昙花","artist":"方大同","playCount":60}],"trackCount":40,"playCount":900}},"complete":true}"#
        let merged = ArtistTracksBatch.parse(Data(line.utf8))?.mergingSameSong().rows["方大同"]
        expectEqual(merged?.tracks.map { "\($0.name)|\($0.playCount)" }, ["曇花|131", "Love Song|65"], "歌手展开: 同一首歌的写法并成一首")
        expectEqual(merged?.trackCount, 40, "歌手展开: 共几首不动")
        expectEqual(merged?.playCount, 900, "歌手展开: 共几次不动")
    }

    // ---- ChartAppLinks.filling / PlatformPagesWanted:合并行的右键链接、交给引擎的预取清单 ----
    do {
        var pages = ArtistPlatformPages.Pages()
        pages.spotify = URL(string: "spotify:artist:4Gzm9CEWMcN2u3wTEU5FgC")
        let full = ChartAppLinks(appleMusic: URL(string: "music://music.apple.com/us/album/x/1?i=2"),
                                 spotify: URL(string: "spotify:track:6jYG3Ys8OUrB3S7m1LcPo6"),
                                 kkbox: URL(string: "https://www.kkbox.com/tw/tc/song/x"), kaset: URL(string: "kaset://play?x"),
                                 qqSongMID: "003OUlho2HcRHC", artistAlbum: .init(id: 1234, storefront: "us"),
                                 artistMBID: "070d193a-845c-479f-980e-bef15710653e", artistPages: pages)
        expectEqual(Mirror(reflecting: full).children.allSatisfy { Mirror(reflecting: $0.value).children.count == 1 }, true,
                    "右键链接拼合: 样本每个字段都有值(加字段时样本和 filling 一起补)")
        expectEqual(ChartAppLinks().filling(from: full) == full, true, "右键链接拼合: 缺的字段都从另一种写法补上")
        let own = ChartAppLinks(appleMusic: URL(string: "music://own"))
        expectEqual(own.filling(from: full).appleMusic, URL(string: "music://own"), "右键链接拼合: 已有的字段不被别的写法盖掉")
        expectEqual(own.filling(from: full).spotify, full.spotify, "右键链接拼合: 显示的写法没有 Spotify 时用并进来的写法的")
        // 显示的写法只查到 Apple Music,并进来的写法才有 Spotify:两项都要有;几种写法都查不到时没有菜单项
        let bySpelling: [String: ChartAppLinks] = [
            "曇花": ChartAppLinks(appleMusic: URL(string: "music://a")),
            "昙花": ChartAppLinks(appleMusic: URL(string: "music://b"), spotify: URL(string: "spotify:track:3KgByVmDzMkOXwtbqbqjBn")),
        ]
        let combined = ChartAppLinks.merged(artist: "方大同", name: "曇花", variants: [ChartRow(artist: "方大同", name: "昙花", playcount: 1)]) {
            _, name in bySpelling[name] ?? ChartAppLinks()
        }
        expectEqual(combined?.appleMusic, URL(string: "music://a"), "右键链接拼合: 同一项先用显示的写法查到的")
        expectEqual(combined?.spotify, URL(string: "spotify:track:3KgByVmDzMkOXwtbqbqjBn"),
                    "右键链接拼合: 显示的写法缺的那一项用并进来的写法查到的")
        expectEqual(ChartAppLinks.merged(artist: "A", name: "B", variants: []) { _, _ in ChartAppLinks() } == nil, true,
                    "右键链接拼合: 几种写法都查不到时没有菜单项")

        let w = PlatformPagesWanted(albums: [.init(artist: "方大同", name: "愛愛愛"), .init(artist: " 方大同", name: "愛愛愛 "),
                                             .init(artist: "Khalil Fong", name: "愛愛愛"), .init(artist: "X", name: " ")],
                                    tracks: [.init(artist: "方大同", name: "曇花"), .init(artist: "方大同", name: "昙花")])
        expectEqual(w.albums.map(\.artist), ["方大同", "Khalil Fong"], "预取清单: 按给出的先后,同一个键只留第一次,名称为空的不要")
        expectEqual(w.tracks.map(\.name), ["曇花", "昙花"], "预取清单: 繁简不同是两个键,都交给引擎")
        let sampleURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("shared/testdata/platform-pages-wanted.json")
        let sampleData = try? Data(contentsOf: sampleURL)
        let sample = sampleData.flatMap { try? JSONDecoder().decode(PlatformPagesWanted.self, from: $0) }
        expectEqual(sample?.schema, PlatformPagesWanted.currentSchema, "预取清单: 共用样例的版本就是现在写的版本")
        expectEqual((sample?.albums.count ?? 0) > 0 && (sample?.tracks.count ?? 0) > 0, true, "预取清单: 读到了共用样例")
        let rewritten = sample.flatMap { PlatformPagesWanted(albums: $0.albums, tracks: $0.tracks).encoded() }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
        expectEqual(rewritten, sampleData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary },
                    "预取清单: 照样例的内容写出来跟样例一样(字段名、形状两边对得上)")
    }

    // ---- EnrichCacheReader.deriveLocalAliasTables:歌名表按新推出的歌手表分桶,比对的是歌词正文 ----
    do {
        PlayCountFold.setLocalArtistAliases([:])
        // 英文写法署罗马字艺名、中文写法署中文名,两条落到同一个网易云歌曲 id:要按新推出的歌手表分到同一桶
        let caches = LocalArtistAliases.MusicBrainzCaches(aliasCache: ["Khalil Fong": "方大同"])
        let byID = EnrichCacheReader.deriveLocalAliasTables(entries: [
            EnrichTitleAliases.Entry(artist: "Khalil Fong", title: "Love Love Love", neteaseURL: "https://music.163.com/song?id=111", qqMusicURL: nil, durationSecs: 200),
            EnrichTitleAliases.Entry(artist: "方大同", title: "爱爱爱", neteaseURL: "https://music.163.com/song?id=111", qqMusicURL: nil, durationSecs: 200),
        ], caches: caches)
        expectEqual(byID.titles[LocalArtistAliases.canonicalArtistKey("方大同", table: byID.artists)]?[PlayCountFold.foldTitle("Love Love Love")],
                    "爱爱爱", "别名表推导: 歌名表按刚推出的歌手表分桶(罗马字艺名与中文名同一桶)")
        // 同专辑两首不同的歌:时长几乎一样、开头的署名一样,歌词正文不同 —— 不是同一首
        let header = "[00:00.00] 作词 : 某人\n[00:01.00] 作曲 : 方大同\n[00:02.00] 编曲 : 方大同\n[00:03.00] 制作人 : 方大同/某某\n"
        let bodyA = (0..<12).map { "[00:\(10 + $0).00]第一首歌的第\($0)句歌词内容" }.joined(separator: "\n")
        let bodyB = (0..<12).map { "[00:\(10 + $0).00]另一首完全不同的第\($0)行" }.joined(separator: "\n")
        let byLyrics = EnrichCacheReader.deriveLocalAliasTables(entries: [
            EnrichTitleAliases.Entry(artist: "方大同", title: "I Want You Back", neteaseURL: nil, qqMusicURL: nil, durationSecs: 259.613,
              resolvedDurationSecs: 259.613, lyrics: header + bodyA),
            EnrichTitleAliases.Entry(artist: "方大同", title: "爱立刻", neteaseURL: nil, qqMusicURL: nil, durationSecs: 259.64,
              resolvedDurationSecs: 259.64, lyrics: header + bodyB),
        ], caches: .init())
        expectEqual(byLyrics.titles, [:], "别名表推导: 比的是歌词正文,开头署名相同的两首歌不算同一首")

        // 引擎那三份 MusicBrainz 缓存的样子:没有的记空,写出来、改了内容都看得出来。采纳新一版缓存时它们变了,别名表作废。
        let mbDir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-mbstamp-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: mbDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: mbDir) }
        let empty = ArtistIdentityCaches.stamp(directory: mbDir)
        expectEqual(empty == ArtistIdentityCaches.stamp(directory: mbDir), true, "别名表作废: 三份缓存都没有时前后一样")
        let identity = mbDir.appendingPathComponent("lyrimuse-artist-identity-cache.json")
        try? Data(#"{"a":{"zh":"甲"}}"#.utf8).write(to: identity)
        let written = ArtistIdentityCaches.stamp(directory: mbDir)
        expectEqual(written != empty, true, "别名表作废: 引擎写出身份缓存看得出来")
        try? Data(#"{"a":{"zh":"甲"},"b":{"zh":"乙"}}"#.utf8).write(to: identity)
        expectEqual(ArtistIdentityCaches.stamp(directory: mbDir) != written, true, "别名表作废: 身份缓存改了内容看得出来")
        let reader = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local/EnrichCacheReader.swift"), encoding: .utf8)) ?? ""
        expectEqual(reader.contains("if aliasInputsChanged || (cachedAliasTables != nil && ArtistIdentityCaches.stamp() != aliasCachesStamp) {")
                    && reader.contains("aliasCachesStamp = cachesStamp"), true,
                    "别名表作废(契约): 采纳新一版缓存时,条目里的别名输入变了、或者引擎那三份 MusicBrainz 缓存变了都重算")
    }

    // ---- SongEntityFamilies:同一个歌曲实体的写法并进同一族(18 章决策 9) ----
    do {
        let base = { (a: String, t: String) in PlayCountFold.baseFamilyKey(artist: a, title: t, artists: [:], titles: [:]) }
        let en = base("Gareth.T", "polar express"), zh = base("Gareth.T", "去北極忘記你")
        expectEqual(SongEntityFamilies.derive([SongEntityFamilies.Member(song: "s_1", familyKey: en), SongEntityFamilies.Member(song: "s_1", familyKey: zh)]), [en: zh],
                    "实体族: 同一个实体的两种写法并成一族,代表键含汉字的优先")
        let a = base("A", "One"), b = base("A", "Two"), c = base("A", "Three"), d = base("A", "Four")
        let shared = SongEntityFamilies.derive([SongEntityFamilies.Member(song: "s_1", familyKey: a), SongEntityFamilies.Member(song: "s_1", familyKey: b),
                                                SongEntityFamilies.Member(song: "s_2", familyKey: b), SongEntityFamilies.Member(song: "s_2", familyKey: c)])
        expectEqual(shared, [:], "实体族: 两个实体共用的族键不拿来并,不同的歌不经它连成一族")
        let rest = SongEntityFamilies.derive([SongEntityFamilies.Member(song: "s_1", familyKey: a), SongEntityFamilies.Member(song: "s_1", familyKey: b), SongEntityFamilies.Member(song: "s_1", familyKey: d),
                                              SongEntityFamilies.Member(song: "s_2", familyKey: b)])
        expectEqual(Set(rest.keys).union(rest.values), [a, d], "实体族: 共用的键剔掉之后,实体自己的其余写法照并")
        expectEqual(Set(rest.values).count, 1, "实体族: 一组只有一个代表键")
        // 合唱版归首位之后跟独唱版的一条写法同名:「(独唱版)」不并进合唱版那一族
        let duet = base("陶喆 & 卢广仲", "逗阵兄弟"), solo = base("陶喆", "逗阵兄弟"), soloTagged = base("陶喆", "逗阵兄弟 (独唱版)")
        expectEqual(duet, solo, "实体族: 合唱版归首位之后跟独唱版那条写法是同一个族键(前提)")
        expectEqual(SongEntityFamilies.derive([SongEntityFamilies.Member(song: "s_duet", familyKey: duet), SongEntityFamilies.Member(song: "s_solo", familyKey: solo),
                                               SongEntityFamilies.Member(song: "s_solo", familyKey: soloTagged)]), [:],
                    "实体族: 独唱版不经共用的族键并进合唱版")
        expectEqual(SongEntityFamilies.derive([SongEntityFamilies.Member(song: "", familyKey: a), SongEntityFamilies.Member(song: "", familyKey: b),
                                               SongEntityFamilies.Member(song: "s_3", familyKey: c), SongEntityFamilies.Member(song: "s_3", familyKey: c)]), [:],
                    "实体族: 没有实体 id 的不并,只有一种族键的实体不产出")

        // 按参数传表的 baseFamilyKey 跟灌进全局之后的同一把尺子
        let artists = [LocalArtistAliases.artistKey("Khalil Fong"): "方大同"]
        let titles = [LocalArtistAliases.canonicalArtistKey("方大同", table: artists): [PlayCountFold.foldTitle("Love Love Love"): "爱爱爱"]]
        PlayCountFold.setLocalArtistAliases(artists)
        PlayCountFold.setLocalTitleAliases(titles)
        for (artist, title) in [("Khalil Fong", "Love Love Love"), ("方大同 & 薛凯琪", "四人游"), ("Khalil Fong feat. X", "Flow (feat. X)")] {
            expectEqual(PlayCountFold.baseFamilyKey(artist: artist, title: title),
                        PlayCountFold.baseFamilyKey(artist: artist, title: title, artists: artists, titles: titles),
                        "实体族: 两个 baseFamilyKey 同一把尺子(\(artist) / \(title))")
        }
        let k = PlayCountFold.baseFamilyKey(artist: "Khalil Fong", title: "Love Love Love")
        expectEqual(PlayCountFold.familyKey(artist: "Khalil Fong", title: "Love Love Love"), k, "实体族: 没有实体别名时 familyKey 就是 baseFamilyKey")
        PlayCountFold.setEntityFamilyAliases([k: "rep|key"])
        expectEqual(PlayCountFold.familyKey(artist: "Khalil Fong", title: "Love Love Love"), "rep|key", "实体族: familyKey 最后查实体别名表")
        PlayCountFold.setEntityFamilyAliases([:])
        PlayCountFold.setLocalArtistAliases([:])
        PlayCountFold.setLocalTitleAliases([:])

        // 别名表推导带上实体:歌手写法不同(歌手表并不上)、同一个实体 id 的两条并成一族;没有实体 id 的不进
        let tables = EnrichCacheReader.deriveLocalAliasTables(entries: [
            EnrichTitleAliases.Entry(artist: "Abel Tesfaye", title: "Starboy (feat. Daft Punk)", neteaseURL: nil, qqMusicURL: nil, durationSecs: 230, song: "s_9"),
            EnrichTitleAliases.Entry(artist: "The Weeknd", title: "Starboy", neteaseURL: nil, qqMusicURL: nil, durationSecs: 230.45, song: "s_9"),
            EnrichTitleAliases.Entry(artist: "The Weeknd", title: "Die For You", neteaseURL: nil, qqMusicURL: nil, durationSecs: 260),
        ], caches: .init())
        let starboy = [base("Abel Tesfaye", "Starboy (feat. Daft Punk)"), base("The Weeknd", "Starboy")]
        expectEqual(Set(tables.entities.keys).union(tables.entities.values), Set(starboy), "实体族: 别名表推导按实体 id 并族")

        // 里程碑账本:分组变了,报过的档抄到新族键下
        var ledger = ListenMilestoneLedger(celebratedTracks: ["x|a#100", "x|rep#1000"])
        expectEqual(ledger.carryOver(familyAliasesFrom: [:], to: ["x|a": "x|rep"]), 1, "里程碑换键: 并进来时抄一条")
        expectEqual(ledger.celebratedTracks.contains("x|rep#100"), true, "里程碑换键: 并进来的那族报过的档抄到代表键下")
        expectEqual(ledger.carryOver(familyAliasesFrom: [:], to: ["x|a": "x|rep"]), 0, "里程碑换键: 已经有的不重复抄")
        expectEqual(ledger.carryOver(familyAliasesFrom: ["x|a": "x|rep"], to: [:]), 1, "里程碑换键: 拆开时代表键报过的档抄回各族(已有的不重复)")
        expectEqual(ledger.celebratedTracks.contains("x|a#1000"), true, "里程碑换键: 拆出去的那族也算报过")
        var swapped = ListenMilestoneLedger(celebratedTracks: ["y|old#100"])
        _ = swapped.carryOver(familyAliasesFrom: ["y|b": "y|old"], to: ["y|b": "y|new", "y|old": "y|new"])
        expectEqual(swapped.celebratedTracks.contains("y|new#100"), true, "里程碑换键: 换了代表键也抄过去")

        // 契约:开关关着时当空表;实体表变了要标过期、抄里程碑;别名输入比对带上 song
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let stats = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/Settings/LastfmStatsService.swift"), encoding: .utf8)) ?? ""
        expectEqual(stats.contains("if !FeatureSettingsStore.shared.songEntityPhase1Enabled { tables.entities = [:]; tables.withdrawals = [:]; tables.rewrites = [:] }")
                    && stats.contains("PlayCountFold.setEntityFamilyAliases(tables.entities)")
                    && stats.contains("ListenMilestoneCenter.carryOverFamilies(from: oldFamilies, to: newFamilies)")
                    && sourceHas(stats, "baseFamilyKey: PlayCountFold.baseFamilyKey(artist: form.artist, title: form.title),")
                    && stats.contains("return !families.isEmpty && families.contains(baseFamilyKey())"),
                    true, "实体族(契约): 开关、灌表、抄里程碑、标过期四处都接上了")
        let diff = (try? String(contentsOf: root.appendingPathComponent("LyrimuseCore/Local/EnrichIndexDiff.swift"), encoding: .utf8)) ?? ""
        expectEqual(diff.contains("a.song == b.song"), true, "实体族(契约): 条目的 song 变了别名表要重算")
    }

    // ---- 比旧别名表少并的明细(SongEntityFamilies.aliasOnlyMerges,18 章决策 11) ----
    do {
        let artists = [LocalArtistAliases.artistKey("Khalil Fong"): "方大同"]
        let titles = [LocalArtistAliases.canonicalArtistKey("方大同", table: artists): [PlayCountFold.foldTitle("Love Love Love"): "爱爱爱"]]
        let split = SongEntityFamilies.aliasOnlyMerges([
            EnrichTitleAliases.Entry(artist: "Khalil Fong", title: "Love Love Love", neteaseURL: nil, qqMusicURL: nil, durationSecs: nil, song: "s_1"),
            EnrichTitleAliases.Entry(artist: "方大同", title: "爱爱爱", neteaseURL: nil, qqMusicURL: nil, durationSecs: nil, song: "s_2"),
            EnrichTitleAliases.Entry(artist: "周杰倫", title: "晴天", neteaseURL: nil, qqMusicURL: nil, durationSecs: nil, song: "s_3"),
            EnrichTitleAliases.Entry(artist: "周杰伦", title: "晴天", neteaseURL: nil, qqMusicURL: nil, durationSecs: nil, song: "s_4"),
            EnrichTitleAliases.Entry(artist: "方大同", title: "无实体", neteaseURL: nil, qqMusicURL: nil, durationSecs: nil),
        ], artists: artists, titles: titles)
        expectEqual(split.count, 1, "少并明细: 只列靠别名表并起来、实体不同的那一族(繁简这类折叠规则并的不算)")
        expectEqual(split.first?.writings.map(\.song), ["s_1", "s_2"], "少并明细: 整族列出,每条带实体 id")
        let same = SongEntityFamilies.aliasOnlyMerges([
            EnrichTitleAliases.Entry(artist: "Khalil Fong", title: "Love Love Love", neteaseURL: nil, qqMusicURL: nil, durationSecs: nil, song: "s_1"),
            EnrichTitleAliases.Entry(artist: "方大同", title: "爱爱爱", neteaseURL: nil, qqMusicURL: nil, durationSecs: nil, song: "s_1"),
        ], artists: artists, titles: titles)
        expectEqual(same, [], "少并明细: 实体也判成同一首的不列")
        expectEqual(SongEntityFamilies.aliasOnlyMergesText(split).hasPrefix("旧别名表并着、实体判成不同歌的写法族 1 个"), true,
                    "少并明细: 文本开头是条数")
        func blackWhite(_ songs: [(String, String)]) -> [SongEntityFamilies.AliasOnlyMerge] {
            SongEntityFamilies.aliasOnlyMerges(songs.map { EnrichTitleAliases.Entry(artist: $0.0, title: "黑白", neteaseURL: nil, qqMusicURL: nil, durationSecs: nil, song: $0.1) },
                                               artists: artists, titles: titles)
        }
        let keyOnly = blackWhite([("方大同", "s_5"), ("方大同", "s_6"), ("Khalil Fong", "s_6")])
        expectEqual(keyOnly.map(\.countKeyOnly), [true], "少并明细: 原始族键或实体就能把整族连成一片的,记成计数键本身并的")
        expectEqual(split.map(\.countKeyOnly), [false], "少并明细: 靠别名表连起两个实体的不记")
        expectEqual(blackWhite([("方大同", "s_5"), ("方大同", "s_6"), ("Khalil Fong", "s_7")]).map(\.countKeyOnly), [false],
                    "少并明细: 有一片只靠别名表连上的不记")
        let twoSections = SongEntityFamilies.aliasOnlyMergesText(split + keyOnly)
        expectEqual(twoSections.contains("旧别名表并着、实体判成不同歌的写法族 1 个")
                    && twoSections.contains("计数键本身并着、实体判成不同歌的写法族 1 个"), true, "少并明细: 文本分两节,各带条数")
        let exporter = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/DiagnosticsExporter.swift"), encoding: .utf8)) ?? ""
        expectEqual(exporter.contains("files.append((\"song-entity-alias-gaps.txt\", LogRedactor.redactAll(gaps, secrets: secrets)))"), true,
                    "少并明细(契约): 进诊断包,过脱敏")
    }

    // ---- ScrobbleRewriteFamilies:智能档上送的写法并回本机写法那一族(12 章决策 73) ----
    do {
        let base = { (a: String, t: String) in PlayCountFold.baseFamilyKey(artist: a, title: t, artists: [:], titles: [:]) }
        let catalog = Data(#"""
        {"HUSH, 孙盛希\n一分之二":{"verdict":"match","artist":"Shi Shi","track":"一分之二"},
         "陶喆\n那个女孩":{"verdict":"keep","artist":"陶喆","track":"那个女孩"},
         "某人\n某歌":{"verdict":"defer","artist":"某人"},
         "Abel Tesfaye\nAfter Hours":{"verdict":"match","artist":"The Weeknd"},
         "没有换行":{"verdict":"match","artist":"X","track":"Y"}}
        """#.utf8)
        expectEqual(ScrobbleRewriteFamilies.rewrites(fromCatalog: catalog, source: URL(fileURLWithPath: "/dev/null")),
                    [ScrobbleRewriteFamilies.Rewrite(artist: "Abel Tesfaye", title: "After Hours", sentArtist: "The Weeknd", sentTitle: "After Hours"),
                     ScrobbleRewriteFamilies.Rewrite(artist: "HUSH, 孙盛希", title: "一分之二", sentArtist: "Shi Shi", sentTitle: "一分之二")],
                    "上送写法: 只认改写过的(match),上送的曲名省略时按原样,键里没有换行的跳过")

        let hush = ScrobbleRewriteFamilies.Rewrite(artist: "HUSH, 孙盛希", title: "一分之二", sentArtist: "Shi Shi", sentTitle: "一分之二")
        let local = base("HUSH, 孙盛希", "一分之二"), sent = base("Shi Shi", "一分之二")
        expectEqual(local != sent, true, "上送写法: 前提,本机写法和上送写法本来是两族")
        let one = ScrobbleRewriteFamilies.derive([hush], familyKey: base, songs: [local: ["s_1"]])
        expectEqual(Set(one.keys).union(one.values), [local, sent], "上送写法: 本机写法和上送写法并成一族")
        expectEqual(one.count, 1, "上送写法: 一族只有一个代表键")
        expectEqual(ScrobbleRewriteFamilies.derive([
            ScrobbleRewriteFamilies.Rewrite(artist: "A", title: "One", sentArtist: "Z", sentTitle: "Song"),
            ScrobbleRewriteFamilies.Rewrite(artist: "B", title: "Two", sentArtist: "Z", sentTitle: "Song"),
        ], familyKey: base, songs: [:]), [:], "上送写法: 一个上送写法连着两个本机族时分不清是哪一首,不并")
        expectEqual(ScrobbleRewriteFamilies.derive([hush], familyKey: base, songs: [local: ["s_1"], sent: ["s_2"]]), [:],
                    "上送写法: 两边都有实体 id、互不重叠(实体判成不同歌)的不并")
        expectEqual(ScrobbleRewriteFamilies.derive([hush], familyKey: base, songs: [local: ["s_1"], sent: ["s_1", "s_9"]]).count, 1,
                    "上送写法: 两边实体有重叠的照并")
        let partly = ScrobbleRewriteFamilies.derive([
            ScrobbleRewriteFamilies.Rewrite(artist: "A", title: "One", sentArtist: "B", sentTitle: "Two"),
            ScrobbleRewriteFamilies.Rewrite(artist: "D", title: "Four", sentArtist: "A", sentTitle: "One"),
        ], familyKey: base, songs: [base("A", "One"): ["s_1"], base("B", "Two"): ["s_2"]])
        expectEqual(Set(partly.keys).union(partly.values), [base("A", "One"), base("D", "Four")],
                    "上送写法: 实体不同的那一条不连,同一片里其余的照并")
        let unchanged = ScrobbleRewriteFamilies.derive([
            ScrobbleRewriteFamilies.Rewrite(artist: "A", title: "One", sentArtist: "A", sentTitle: "One"),
            ScrobbleRewriteFamilies.Rewrite(artist: "A", title: "Uno", sentArtist: "A", sentTitle: "One"),
        ], familyKey: base, songs: [:])
        expectEqual(Set(unchanged.keys).union(unchanged.values), [base("A", "One"), base("A", "Uno")],
                    "上送写法: 上送写法跟本机写法本来一族的那条不算多连一族,另一条照并")
        let chain = [ScrobbleRewriteFamilies.Rewrite(artist: "A", title: "One", sentArtist: "M", sentTitle: "Mid"),
                     ScrobbleRewriteFamilies.Rewrite(artist: "M", title: "Mid", sentArtist: "C", sentTitle: "Three")]
        expectEqual(ScrobbleRewriteFamilies.derive(chain, familyKey: base, songs: [base("A", "One"): ["s_1"], base("C", "Three"): ["s_2"]]), [:],
                    "上送写法: 连成一片之后片里有两个互不重叠的实体,整片不并")
        let joined = ScrobbleRewriteFamilies.derive(chain, familyKey: base, songs: [base("A", "One"): ["s_1"]])
        expectEqual(Set(joined.keys).union(joined.values), [base("A", "One"), base("M", "Mid"), base("C", "Three")],
                    "上送写法: 连成一片的整片并")
        expectEqual(Set(joined.values).count, 1, "上送写法: 一片只有一个代表键")
        expectEqual(ScrobbleRewriteFamilies.derive([ScrobbleRewriteFamilies.Rewrite(artist: "陶喆", title: "那个女孩", sentArtist: "陶喆", sentTitle: "那個女孩")],
                                                   familyKey: base, songs: [:]), [:], "上送写法: 本来就是一族的(繁简)不产出")
        let rep = ScrobbleRewriteFamilies.derive([ScrobbleRewriteFamilies.Rewrite(artist: "Khalil Fong", title: "Oasis X", sentArtist: "方大同", sentTitle: "Oasis X")],
                                                 familyKey: base, songs: [:])
        expectEqual(rep, [base("Khalil Fong", "Oasis X"): base("方大同", "Oasis X")], "上送写法: 代表键含汉字的优先")

        // familyKey 在实体那一层之后查这一层,按实体那一层给的族键查
        let k = PlayCountFold.baseFamilyKey(artist: "Shi Shi", title: "一分之二")
        PlayCountFold.setScrobbleRewriteAliases([k: "rep|key"])
        expectEqual(PlayCountFold.familyKey(artist: "Shi Shi", title: "一分之二"), "rep|key", "上送写法: familyKey 最后查上送写法别名表")
        PlayCountFold.setEntityFamilyAliases([k: "entity|rep"])
        expectEqual(PlayCountFold.familyKey(artist: "Shi Shi", title: "一分之二"), "entity|rep", "上送写法: 实体那一层给的族键不在表里时不改")
        PlayCountFold.setScrobbleRewriteAliases(["entity|rep": "rep|key"])
        expectEqual(PlayCountFold.familyKey(artist: "Shi Shi", title: "一分之二"), "rep|key", "上送写法: 按实体那一层给的族键查")
        PlayCountFold.setEntityFamilyAliases([:])
        PlayCountFold.setScrobbleRewriteAliases([:])

        // 别名表推导带上编目结论;合起来的映射按最终族键给
        let tables = EnrichCacheReader.deriveLocalAliasTables(entries: [
            EnrichTitleAliases.Entry(artist: "HUSH, 孙盛希", title: "一分之二", neteaseURL: nil, qqMusicURL: nil, durationSecs: 282.8, song: "s_1"),
        ], caches: .init(), rewrites: [hush])
        expectEqual(Set(tables.rewrites.keys).union(tables.rewrites.values), [local, sent], "上送写法: 别名表推导带上编目结论")
        expectEqual(tables.familyAliases[sent] ?? sent, tables.familyAliases[local] ?? local, "上送写法: 合起来的映射里两族指向同一个族键")
        var composed = EnrichCacheReader.LocalAliasTables.empty
        composed.entities = ["x|a": "x|r"]
        composed.rewrites = ["x|r": "x|f"]
        expectEqual(composed.familyAliases, ["x|a": "x|f", "x|r": "x|f"], "上送写法: 实体那一层和这一层合起来按最终族键给")
        composed.rewrites = [:]
        expectEqual(composed.familyAliases, ["x|a": "x|r"], "上送写法: 没有这一层时就是实体那一层")

        // 编目结论文件:读得到、改了看得出来(别名表据此作废)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-rewritestamp-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        expectEqual(ScrobbleRewriteFamilies.stamp(configDir: dir), nil, "上送写法作废: 没有编目结论文件时是 nil")
        let file = dir.appendingPathComponent("lyrimuse-lastfm-catalog.json")
        try? Data("{}".utf8).write(to: file)
        let first = ScrobbleRewriteFamilies.stamp(configDir: dir)
        expectEqual(first != nil, true, "上送写法作废: 引擎写出编目结论看得出来")
        try? catalog.write(to: file)
        expectEqual(ScrobbleRewriteFamilies.stamp(configDir: dir) != first, true, "上送写法作废: 编目结论改了看得出来")
        expectEqual(ScrobbleRewriteFamilies.load(configDir: dir).count, 2, "上送写法: 从配置目录读编目结论")
        // ListenBrainz「匹配条目」档改过的写法(引擎 lbrewrites.go,共用样例跟引擎 Go 单测同一份):并进同一张表、改了看得出来
        let lbSample = (try? Data(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("shared/testdata/listenbrainz-rewrites.json"))) ?? Data()
        expectEqual(ScrobbleRewriteFamilies.rewrites(fromCatalog: lbSample, source: URL(fileURLWithPath: "/dev/null")).first {
            $0.artist == "陈奕迅" && $0.title == "浮夸" }, ScrobbleRewriteFamilies.Rewrite(artist: "陈奕迅", title: "浮夸", sentArtist: "陳奕迅", sentTitle: "浮誇"),
                    "上送写法: 读得懂引擎写的 ListenBrainz 改写文件")
        let beforeLB = ScrobbleRewriteFamilies.stamp(configDir: dir)
        try? lbSample.write(to: dir.appendingPathComponent("lyrimuse-listenbrainz-rewrites.json"))
        expectEqual(ScrobbleRewriteFamilies.stamp(configDir: dir) != beforeLB, true, "上送写法作废: ListenBrainz 改写文件出现了看得出来")
        expectEqual(ScrobbleRewriteFamilies.load(configDir: dir).count, 4, "上送写法: 两份改写结论合起来读")
        try? FileManager.default.removeItem(at: file)
        expectEqual(ScrobbleRewriteFamilies.load(configDir: dir).count, 2, "上送写法: 只有 ListenBrainz 改写文件时照读")
        expectEqual(ScrobbleRewriteFamilies.stamp(configDir: dir) != nil, true, "上送写法作废: 只有 ListenBrainz 改写文件时也有戳")

        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let reader = (try? String(contentsOf: sources.appendingPathComponent("LyrimuseCore/Local/EnrichCacheReader.swift"), encoding: .utf8)) ?? ""
        expectEqual(reader.contains("if cachedAliasTables != nil && ScrobbleRewriteFamilies.stamp() != rewriteCatalogStamp {")
                    && reader.contains("rewriteCatalogStamp = rewriteStamp")
                    && reader.contains("rewrites: ScrobbleRewriteFamilies.load(),"), true,
                    "上送写法(契约): 推导时读编目结论,它变了别名表作废重算")
        let stats = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/Settings/LastfmStatsService.swift"), encoding: .utf8)) ?? ""
        expectEqual(EnrichCacheReader.dropAliasTablesIfSidecarsMoved() == nil, true, "别名表侧文件: 不在一份磁盘状态里不判")
        expectEqual(sourceHas(reader, "fileprivate let aliasCaches: ArtistIdentityCaches.Stamp")
                    && sourceHas(reader, "aliasCaches: ArtistIdentityCaches.stamp(), rewrites: ScrobbleRewriteFamilies.stamp()")
                    && sourceHas(sourceBody("public static func dropAliasTablesIfSidecarsMoved() -> AliasSidecarChange? {", in: reader),
                                 "if disk.rewrites != rewriteCatalogStamp { change = .rewrites }"), true,
                    "别名表侧文件(契约): 后台读磁盘状态时一起读编目结论、MusicBrainz 缓存的戳,在磁盘状态里比")
        let tick = sourceBody("func refreshLocalCachesOnAdvance() {", in: stats)
        expectEqual(sourceHas(tick, "if let change = EnrichCacheReader.dropAliasTablesIfSidecarsMoved(), self.localAliasesFollowCache {")
                    && sourceHas(stats, "self.scheduleLocalAliasRefreshAfterCacheChange(immediately: change == .rewrites)"), true,
                    "别名表侧文件(契约): 5 秒一轮的后台读盘发现侧文件变了就重推别名表,编目结论变了不等节流")
        // 只连 ListenBrainz(没有 Last.fm 凭据)也要跟:那拍挂在共用的 hub 上,别名那一段不看凭据,封面兜底才看。见 12 章决策 142。
        let hub = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/Settings/ListeningStatsHub.swift"), encoding: .utf8)) ?? ""
        let gate = tick.components(separatedBy: "dropAliasTablesIfSidecarsMoved").first ?? ""
        expectEqual(sourceHas(tick, "guard credentials != nil || localAliasesApplied else { return }")
                    && !sourceHas(gate, "self.credentials != nil")
                    && sourceHas(stats, "private var localAliasesFollowCache: Bool { titleFormsLoaded || localAliasesApplied }")
                    && sourceHas(sourceBody("private func refreshLocalAliasesIfCacheAdvanced() {", in: stats),
                                 "if !first { scheduleLocalAliasRefreshAfterCacheChange() }"), true,
                    "别名表(契约): 只连 ListenBrainz 时 5 秒那拍照样跟侧文件和缓存版本重推别名表")
        expectEqual(sourceHas(hub, "HiddenAwarePoller(.statsCache) { [weak self] in self?.lastfm.refreshLocalCachesOnAdvance() }")
                    && sourceHas(sourceBody("private func startCacheTimer() {", in: hub), "cachePoller.start()")
                    && sourceHas(stats, "HiddenAwarePoller(.lastfmFeed) { [weak self] in self?.pollFeedFile() }")
                    && sourceHas(sourceBody("private func startFeedWatcher() {", in: stats), "feedPoller.start()"), true,
                    "别名表(契约): 跟缓存的那拍挂在两边共用的 hub 上,不挂 Last.fm 的 feed 定时器")
        expectEqual(sourceHas(sourceBody("private func scheduleLocalAliasRefreshAfterCacheChange(", in: stats),
                              "guard self.localAliasesFollowCache else { return }")
                    && !sourceHas(sourceBody("private func scheduleLocalAliasRefreshAfterCacheChange(", in: stats), "rebuildFamilies: true"), true,
                    "别名表(契约): 节流到点的那次补算只连 ListenBrainz 也放行,写法索引没读过就不建 Last.fm 的族")
        expectEqual(stats.contains("PlayCountFold.setScrobbleRewriteAliases(tables.rewrites)")
                    && stats.contains("let oldFamilies = old.familyAliases, newFamilies = tables.familyAliases"), true,
                    "上送写法(契约): 灌表,标过期、抄里程碑按合起来的映射比")
    }

    // ---- ScrobbleRewriteDisplay:最近记录里按上送写法记下的行怎么显示、去哪找本机封面(12 章决策 210) ----
    do {
        let catalog = Data(#"""
        {"窦靖童\n狗熊":{"verdict":"keep","artist":"窦靖童","own":{"mbid":"5e95c842","listeners":60}},
         "卢广仲\n我爱你":{"verdict":"keep","artist":"卢广仲","own":{"listeners":1151}},
         "某人\n冷门":{"verdict":"keep","artist":"某人","own":{"listeners":42}},
         "盧廣仲\n大人中":{"verdict":"keep","own":{"listeners":1412}},
         "Somebody\n歌":{"verdict":"match","artist":"王力宏","track":"歌"},
         "无人\n歌":{"verdict":"defer","artist":"无人","own":{"mbid":"x","listeners":9000}},
         "没有换行":{"verdict":"keep","artist":"孤","own":{"mbid":"y"}}}
        """#.utf8)
        expectEqual(ScrobbleRewriteDisplay.cataloguedArtists(fromCatalog: catalog, source: URL(fileURLWithPath: "/dev/null")),
                    ["窦靖童", "卢广仲", "盧廣仲", "王力宏"],
                    "编目正规歌手名: keep 有 mbid 或听众够数的、match 的上送歌手名;听众不够、defer、键里没有换行的不算")
        let catalogued: Set<String> = ["窦靖童", "卢广仲", "周杰伦", "宇多田ヒカル", "아이유", "方大同", "王力宏", "竇靖童"]
        let rw = { (a: String, t: String, sa: String, st: String) in
            ScrobbleRewriteFamilies.Rewrite(artist: a, title: t, sentArtist: sa, sentTitle: st)
        }
        let form = { (a: String, t: String) in ScrobbleRewriteDisplay.Form(artist: a, title: t) }
        let table = ScrobbleRewriteDisplay.derive([
            rw("窦靖童", "Monday (feat. Lionman)", "Leah Dou", "Monday"),
            rw("卢广仲", "无敌铁金刚", "Crowd Lu", "無敵鐵金剛"),
            rw("周杰伦", "七里香 (Official Audio)", "Jay Chou", "七里香"),
            rw("宇多田ヒカル", "First Love", "Hikaru Utada", "First Love"),
            rw("아이유", "Blueming", "IU", "Blueming"),
            rw("方大同, 吴建豪", "蹦蹦", "Van Ness Wu", "蹦蹦"),
            rw("莎拉・布莱曼", "Scarborough Fair", "Sarah Brightman", "Scarborough Fair"),
            rw("卢广仲", "破气球", "盧廣仲", "破氣球"),
            rw("Wang Leehom", "大城小爱", "王力宏", "大城小爱"),
            rw("Taylor Swift (泰勒絲)", "Love Story", "Taylor Swift", "Love Story"),
            rw("竇靖童", "北京！咖啡！", "Leah Dou", "北京!咖啡!"),
            rw("窦靖童", "北京!咖啡!(Live)", "Leah Dou", "北京!咖啡!"),
            rw("abel", "Song", " Abel ", "song"),
        ], catalogued: catalogued)
        let key = { (a: String, t: String) in ScrobbleRewriteDisplay.key(artist: a, title: t) }
        expectEqual(table[key("Leah Dou", "Monday")]?.display, form("窦靖童", "Monday (feat. Lionman)"),
                    "改写显示: 中文署名改成外文署名的按本机写法显示,歌名折叠后相同一起换")
        expectEqual(table[key("Crowd Lu", "無敵鐵金剛")]?.display, form("卢广仲", "无敌铁金刚"), "改写显示: 歌名只差繁简也一起换")
        expectEqual(table[key("Jay Chou", "七里香")]?.display, form("周杰伦", "七里香"), "改写显示: 歌名折叠后不同的留上送的歌名,歌手照换")
        expectEqual(table[key("Hikaru Utada", "First Love")]?.display, form("宇多田ヒカル", "First Love"), "改写显示: 假名署名同样按本机写法")
        expectEqual(table[key("IU", "Blueming")]?.display, form("아이유", "Blueming"), "改写显示: 谚文署名同样按本机写法")
        expectEqual(table[key("Van Ness Wu", "蹦蹦")]?.display, form("方大同, 吴建豪", "蹦蹦"),
                    "改写显示: 合唱串按第一位查编目,逗号空格不算外文")
        expectEqual(table[key("Sarah Brightman", "Scarborough Fair")]?.display, nil, "改写显示: 编目里没有这个中文名(译名)的不换")
        let uncatalogued = ScrobbleRewriteDisplay.derive([rw("窦靖童", "Monday (feat. Lionman)", "Leah Dou", "Monday")], catalogued: [])
        expectEqual(uncatalogued[key("Leah Dou", "Monday")]?.display, nil, "改写显示: 没有编目正规歌手名时一条都不换")
        expectEqual(table[key("盧廣仲", "破氣球")]?.display, nil, "改写显示: 只差繁简的照旧显示上送写法")
        expectEqual(table[key("盧廣仲", "破氣球")]?.locals, [form("卢广仲", "破气球")], "改写显示: 不换显示的照样记本机写法")
        expectEqual(table[key("王力宏", "大城小爱")]?.display, nil, "改写显示: 外文改成中文的照旧显示上送写法")
        expectEqual(table[key("Taylor Swift", "Love Story")]?.display, nil, "改写显示: 本机署名里有外文字母的不换")
        expectEqual(table[key("Leah Dou", "北京!咖啡!")]?.display, nil, "改写显示: 两种本机写法改成同一个上送写法时不换")
        expectEqual(table[key("Leah Dou", "北京!咖啡!")]?.locals, [form("窦靖童", "北京!咖啡!(Live)"), form("竇靖童", "北京！咖啡！")],
                    "改写显示: 几种本机写法按歌手、歌名排好,都留着查封面")
        expectEqual(table[key("abel", "song")], nil, "改写显示: 只差大小写和首尾空白的不算改写")

        expectEqual(ScrobbleRewriteDisplay.cjkOnly("窦靖童") && ScrobbleRewriteDisplay.cjkOnly("方大同, 吴建豪")
                    && !ScrobbleRewriteDisplay.cjkOnly("Taylor Swift (泰勒絲)") && !ScrobbleRewriteDisplay.cjkOnly("2PM")
                    && !ScrobbleRewriteDisplay.cjkOnly("・") && ScrobbleRewriteDisplay.containsCJK("A 和 B")
                    && !ScrobbleRewriteDisplay.containsCJK("Beyoncé") && !ScrobbleRewriteDisplay.containsCJK("ＡＢＣ"), true,
                    "改写显示: 文字判据只看字母,数字、标点、全角拉丁字母不算中日韩")

        let revision = ScrobbleRewriteDisplay.revision
        expectEqual(ScrobbleRewriteDisplay.setTable(table), true, "改写显示: 换表报变了")
        expectEqual(ScrobbleRewriteDisplay.setTable(table) == false && ScrobbleRewriteDisplay.revision == revision &+ 1, true,
                    "改写显示: 同一份表再灌不算变、不加号")
        expectEqual(ScrobbleRewriteDisplay.display(artist: "leah dou ", title: "MONDAY"), form("窦靖童", "Monday (feat. Lionman)"),
                    "改写显示: 查表不看大小写和首尾空白")
        expectEqual(ScrobbleRewriteDisplay.display(artist: "盧廣仲", title: "破氣球"), form("盧廣仲", "破氣球"), "改写显示: 不换显示的原样给回")
        expectEqual(ScrobbleRewriteDisplay.display(artist: "某人", title: "某歌"), form("某人", "某歌"), "改写显示: 不在表里的原样给回")
        expectEqual(ScrobbleRewriteDisplay.coverSpellings(artist: "盧廣仲", title: "破氣球"), [form("盧廣仲", "破氣球"), form("卢广仲", "破气球")],
                    "改写封面: 先查这一行自己的写法,再查改写成它的本机写法")
        expectEqual(ScrobbleRewriteDisplay.coverSpellings(artist: "某人", title: "某歌"), [form("某人", "某歌")], "改写封面: 不在表里的只查自己")

        // 唱片墙:同一张专辑的两种署名在表里换成同一个歌手后并成一格
        let day = { (m: Int) in Date(timeIntervalSince1970: 1_796_745_600 + Double(m) * 60) }
        let wallRows = [ListeningRecentTrack(dup: nil, title: "狗熊", artist: "窦靖童", album: "春游", imageURL: nil, date: day(30)),
                        ListeningRecentTrack(dup: nil, title: "Monday", artist: "Leah Dou", album: "春游", imageURL: nil, date: day(20)),
                        ListeningRecentTrack(dup: nil, title: "早上好", artist: "窦靖童", album: "春游", imageURL: nil, date: day(10))]
        expectEqual(RecentAlbumWall.tiles(wallRows, range: 0..<3).map(\.rows), [[0, 1, 2]], "改写显示: 唱片墙按换过的歌手分专辑格")
        ScrobbleRewriteDisplay.setTable([:])
        expectEqual(RecentAlbumWall.tiles(wallRows, range: 0..<3).map(\.rows), [[0, 2], [1]], "改写显示: 前提,不换时两种署名分两格")

        // 别名表推导带上它;盘上旧表没有这一项时照样读得出
        let tables = EnrichCacheReader.deriveLocalAliasTables(entries: [], caches: .init(),
                                                               rewrites: [rw("窦靖童", "Monday (feat. Lionman)", "Leah Dou", "Monday")],
                                                               cataloguedArtists: ["窦靖童"])
        expectEqual(tables.rewriteDisplay[key("Leah Dou", "Monday")]?.display?.artist, "窦靖童", "改写显示: 别名表推导带上显示写法")
        let roundTrip = (try? JSONEncoder().encode(tables)).flatMap { try? JSONDecoder().decode(EnrichCacheReader.LocalAliasTables.self, from: $0) }
        expectEqual(roundTrip, tables, "改写显示: 别名表编码再解码不变")
        let old = Data(#"{"artists":{"a":"b"},"titles":{},"entities":{},"withdrawals":{},"rewrites":{"x":"y"}}"#.utf8)
        let decodedOld = try? JSONDecoder().decode(EnrichCacheReader.LocalAliasTables.self, from: old)
        expectEqual(decodedOld?.artists, ["a": "b"], "改写显示: 没有显示写法的旧表照样读得出")
        expectEqual(decodedOld?.rewrites, ["x": "y"], "改写显示: 旧表其余几项原样读出")
        expectEqual(decodedOld?.rewriteDisplay, [:], "改写显示: 旧表的显示写法当空表")

        // 契约:套用别名表时灌表;各处最近记录经它换显示写法、按它查本机封面;链接、次数仍按行自己的写法
        let sourcesDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            (try? String(contentsOf: sourcesDir.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let stats = code("lyrimuse/Settings/LastfmStatsService.swift")
        let lfSection = code("lyrimuse/LastfmStatsSection.swift")
        let lbSection = code("lyrimuse/ListenBrainzStatsSection.swift")
        let panel = code("lyrimuse/UI/RecentListensPanel.swift")
        expectEqual(sourceHas(sourceBody("private func commitLocalAliases(", in: stats),
                              "if ScrobbleRewriteDisplay.setTable(tables.rewriteDisplay) { refreshLocalCovers() }")
                    && sourceHas(sourceBody("private func refreshLocalCovers() -> Bool {", in: stats),
                                 #"let keys = ["rewrites\u{1}\(ScrobbleRewriteDisplay.revision)"] + rows.map {"#)
                    && sourceHas(sourceBody("private func refreshLocalCovers() -> Bool {", in: stats),
                                 "let spellings = ScrobbleRewriteDisplay.coverSpellings(artist: r.artist, title: r.title)")
                    && sourceHas(sourceBody("func coverURL(for track: ListeningRecentTrack) -> URL? {", in: code("lyrimuse/Settings/ListenBrainzStatsService.swift")),
                                 "ScrobbleRewriteDisplay.coverSpellings(artist: track.artist, title: track.title)"), true,
                    "改写显示(契约): 套用别名表时灌表、表变了重算列表封面(记住的输入带表的版本),两边最近记录的本机封面按本机写法再查")
        expectEqual(sourceHas(sourceBody("private static func deriveAliasTables() async -> LocalAliasTables? {",
                                         in: code("LyrimuseCore/Local/EnrichCacheReader.swift")),
                              "cataloguedArtists: ScrobbleRewriteDisplay.loadCataloguedArtists(),"), true,
                    "改写显示(契约): 别名表推导读编目里的正规歌手名(编目结论变了别名表本来就作废重算)")
        expectEqual(sourceCount(lfSection, "RecentRowNameColumn(shown: ScrobbleRewriteDisplay.display(") == 2
                    && sourceCount(lbSection, "RecentRowNameColumn(shown: ScrobbleRewriteDisplay.display(") == 2
                    && sourceHas(sourceBody("private func localRow(", in: lfSection),
                                 "let shown = ScrobbleRewriteDisplay.display(artist: row.artist, title: row.title)")
                    && sourceCount(panel, "titleArtist(ScrobbleRewriteDisplay.display(") == 2
                    && sourceHas(panel, "let shown = ScrobbleRewriteDisplay.display(artist: latest.artist, title: latest.title)")
                    && sourceHas(lfSection, "onOpen: Self.trackURL(artist: t.artist, title: t.title)"), true,
                    "改写显示(契约): 两页最近记录、本机记录、播放记录面板和唱片墙经它换写法,点开仍按行自己的写法")
    }

    // ---- 旧别名表并起来、录音对不上的写法撤出来(SongEntityFamilies.withdrawals,18 章决策 19) ----
    do {
        let artists = [LocalArtistAliases.artistKey("Khalil Fong"): "方大同", LocalArtistAliases.artistKey("KF"): "方大同"]
        let fam = { (t: String) in PlayCountFold.baseFamilyKey(artist: "方大同", title: t, artists: artists, titles: [:]) }
        let plain = { (a: String, t: String) in PlayCountFold.plainFamilyKey(artist: a, title: t) }
        func e(_ artist: String, _ title: String, _ secs: Double?, _ song: String) -> EnrichTitleAliases.Entry {
            EnrichTitleAliases.Entry(artist: artist, title: title, neteaseURL: nil, qqMusicURL: nil, durationSecs: secs, song: song)
        }
        expectEqual(plain("方大同 & 薛凯琪", "四人游"), PlayCountFold.baseFamilyKey(artist: "方大同 & 薛凯琪", title: "四人游", artists: [:], titles: [:]),
                    "撤出: plainFamilyKey 就是两张表都给空表时的 baseFamilyKey")
        let live = [e("方大同", "魔术先生", 227.7, "s_1"), e("Khalil Fong", "魔术先生", 193.4, "s_2")]
        let split = SongEntityFamilies.withdrawals(live, artists: artists, titles: [:])
        expectEqual(split, [plain("Khalil Fong", "魔术先生"): .init(family: fam("魔术先生"), key: plain("Khalil Fong", "魔术先生"))],
                    "撤出: 时长对不上、实体不同的那块撤出去,族键那块留下")
        expectEqual(SongEntityFamilies.withdrawals([e("方大同", "A", 230, "s_1"), e("Khalil Fong", "A", 231.9, "s_2")], artists: artists, titles: [:]),
                    [:], "撤出: 时长差在容差以内的不撤")
        expectEqual(SongEntityFamilies.withdrawals([e("方大同", "B", 230, "s_1"), e("Khalil Fong", "B", 260, "s_1")], artists: artists, titles: [:]),
                    [:], "撤出: 同一个实体的不撤")
        expectEqual(SongEntityFamilies.withdrawals([e("方大同", "C", 230, "s_1"), e("Khalil Fong", "C", nil, "s_2")], artists: artists, titles: [:]),
                    [:], "撤出: 没有时长的块判不了,不撤")
        let noFamilyDuration = SongEntityFamilies.withdrawals(
            [e("方大同", "D", nil, "s_1"), e("Khalil Fong", "D", 200, "s_2"), e("Khalil Fong", "D", 200.5, "s_4"), e("KF", "D", 260, "s_3")],
            artists: artists, titles: [:])
        expectEqual(Set(noFamilyDuration.keys), [plain("KF", "D")], "撤出: 族键那块没有时长时,留写法块多的那片")
        let piece = SongEntityFamilies.withdrawals(
            [e("方大同", "E", 200, "s_1"), e("Khalil Fong", "E", 260, "s_2"), e("KF", "E", 260.5, "s_3")], artists: artists, titles: [:])
        expectEqual(Set(piece.keys), [plain("Khalil Fong", "E"), plain("KF", "E")], "撤出: 连着的几块一起撤")
        expectEqual(Set(piece.values.map(\.key)).count, 1, "撤出: 连着的几块撤出后成一族")

        let regroup = split.mapValues(\.key)
        PlayCountFold.setLocalArtistAliases(artists)
        PlayCountFold.setAliasWithdrawals(regroup)
        for (artist, title) in [("Khalil Fong", "魔术先生"), ("方大同", "魔术先生"), ("Khalil Fong", "黑白")] {
            expectEqual(PlayCountFold.baseFamilyKey(artist: artist, title: title),
                        PlayCountFold.baseFamilyKey(artist: artist, title: title, artists: artists, titles: [:], withdrawals: regroup),
                        "撤出: 两个 baseFamilyKey 同一把尺子(\(artist) / \(title))")
        }
        expectEqual(PlayCountFold.baseFamilyKey(artist: "Khalil Fong", title: "魔术先生"), plain("Khalil Fong", "魔术先生"), "撤出: 撤出的写法不套别名表")
        expectEqual(PlayCountFold.baseFamilyKey(artist: "Khalil Fong", title: "黑白"), fam("黑白"), "撤出: 别的写法照旧套别名表")
        PlayCountFold.setAliasWithdrawals([:])
        PlayCountFold.setLocalArtistAliases([:])

        let gaps = SongEntityFamilies.aliasOnlyMerges(live, artists: artists, titles: [:])
        expectEqual(gaps.count, 1, "撤出: 没撤时这一族在少并明细里(前提)")
        expectEqual(SongEntityFamilies.aliasOnlyMerges(live, artists: artists, titles: [:], withdrawals: split), [],
                    "撤出: 撤出之后不再算少并")
        expectEqual(SongEntityFamilies.aliasOnlyMergesText([], withdrawals: split).contains("录音对不上撤出来的写法块 1 个"), true,
                    "撤出: 诊断文本列出撤出来的写法块")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let stats = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/Settings/LastfmStatsService.swift"), encoding: .utf8)) ?? ""
        expectEqual(stats.contains("if !FeatureSettingsStore.shared.songEntityPhase1Enabled { tables.entities = [:]; tables.withdrawals = [:]; tables.rewrites = [:] }")
                    && stats.contains("PlayCountFold.setAliasWithdrawals(tables.withdrawals.mapValues(\\.key))")
                    && stats.contains("for key in Set(old.withdrawals.keys).union(tables.withdrawals.keys) where old.withdrawals[key] != tables.withdrawals[key] {"),
                    true, "撤出(契约): 开关、灌表、标过期三处都接上了")
        let reader = (try? String(contentsOf: root.appendingPathComponent("LyrimuseCore/Local/EnrichCacheReader.swift"), encoding: .utf8)) ?? ""
        expectEqual(reader.contains("artists: artists, titles: titles, withdrawals: regroup))"), true,
                    "撤出(契约): 实体别名表按撤出之后的族键算")
    }

    // ---- 「⋯」菜单链接向同一首歌的其它写法借(EnrichCacheReader.platformLinks(for:siblings:),18 章决策 10) ----
    do {
        func entry(_ json: String) -> EnrichCacheEntry { try! JSONDecoder().decode(EnrichCacheEntry.self, from: Data(json.utf8)) }
        let apple = entry(#"{"song":"s_1","apple_music_url":"https://music.apple.com/cn/album/x/1?i=2","netease_url":"https://music.163.com/song?id=9"}"#)
        let spotify = entry(#"{"song":"s_1","spotify_track_id":"2TeLIzFBe3hxkPR5FIQZut","spotify_album_id":"5Lx9ZsxbdFxZYqmQBvf1Bm","spotify_artist_id":"2wY79sveU1sp5g7SokKOiI","apple_music_url":"https://music.apple.com/us/album/y/3?i=4"}"#)
        let amazonMV = entry(#"{"song":"s_1","amazon_url":"https://music.amazon.com/tracks/B0H9LD5H83","youtube_music_url":"https://music.youtube.com/watch?v=mvmvmvmvmv1","youtube_music_mv":true}"#)
        let youtube = entry(#"{"song":"s_1","youtube_music_url":"https://music.youtube.com/watch?v=audioaudio1"}"#)
        let links = EnrichCacheReader.platformLinks(for: apple, siblings: [apple, spotify, amazonMV, youtube])
        expectEqual(links?.spotifySong?.absoluteString.contains("2TeLIzFBe3hxkPR5FIQZut"), true, "实体链接: 缺 Spotify 歌曲页时向同一首的写法借")
        expectEqual(links?.spotifyAlbum != nil && links?.spotifyArtist != nil, true, "实体链接: 专辑、歌手页跟着歌曲页从同一条借")
        expectEqual(links?.amazonSong != nil, true, "实体链接: Amazon 也借")
        expectEqual(links?.youtubeMusicSong?.absoluteString.contains("audioaudio1"), true, "实体链接: YouTube Music 不借 MV 那一版")
        expectEqual(links?.appleMusicWeb?.absoluteString, "https://music.apple.com/cn/album/x/1?i=2", "实体链接: Apple 用自己的,不借")
        let sameShare = EnrichCacheReader.platformLinks(for: spotify, siblings: [apple, spotify])
        expectEqual(sameShare?.neteaseSong?.absoluteString, "https://music.163.com/song?id=9", "实体链接: 检索配的网易云在同一个共享组里借")
        expectEqual(sameShare?.appleMusicWeb?.absoluteString, "https://music.apple.com/us/album/y/3?i=4", "实体链接: 自己有 Apple 链接的不借")
        let otherShare = entry(#"{"song":"s_1","song_share":1,"spotify_track_id":"1111111111111111111111"}"#)
        let apart = EnrichCacheReader.platformLinks(for: otherShare, siblings: [apple, spotify, otherShare])
        expectEqual(apart?.neteaseSong == nil && apart?.appleMusicWeb == nil, true, "实体链接: 不同共享组不借检索配的 Apple、网易云")
        expectEqual(apart?.spotifySong?.absoluteString.contains("1111111111111111111111"), true, "实体链接: 不同共享组照样用自己的播放器链接")
        let qqSearch = entry(#"{"song":"s_2","qq_music_url":"https://y.qq.com/n/ryqq/search?w=x"}"#)
        let qqReal = entry(#"{"song":"s_2","qq_music_url":"https://y.qq.com/n/ryqq/songDetail/0033Bpvf2kTKXx","qq_album_mid":"002abc"}"#)
        let qqLinks = EnrichCacheReader.platformLinks(for: qqSearch, siblings: [qqSearch, qqReal])
        expectEqual(qqLinks?.qqSong?.absoluteString.contains("0033Bpvf2kTKXx") == true && qqLinks?.qqAlbum != nil, true,
                    "实体链接: 自己只有 QQ 搜索页时从同组借真歌曲页,专辑页跟着借")
        let ownSpotify = entry(#"{"song":"s_1","spotify_track_id":"0000000000000000000000"}"#)
        expectEqual(EnrichCacheReader.platformLinks(for: ownSpotify, siblings: [spotify])?.spotifySong?.absoluteString.contains("0000000000000000000000"), true,
                    "实体链接: 自己有的不被别的写法盖掉")
        let alone = EnrichCacheReader.platformLinks(for: apple, siblings: [])
        expectEqual(alone?.spotifySong == nil && alone?.amazonSong == nil && alone?.appleMusicWeb != nil, true, "实体链接: 没有其它写法时只用自己的")
        let kugou = entry(#"{"song":"s_1","kugou_url":"https://www.kugou.com/mixsong/j2sek95.html"}"#)
        expectEqual(EnrichCacheReader.platformLinks(for: apple, siblings: [apple, kugou])?.kugouSong?.absoluteString,
                    "https://www.kugou.com/mixsong/j2sek95.html", "实体链接: 酷狗网页歌曲页解码出来,缺的时候向同一首借")
        let kugouBad = entry(#"{"song":"s_1","kugou_url":"https://www.kugou.com/song/x.html"}"#)
        expectEqual(EnrichCacheReader.platformLinks(for: kugouBad, siblings: [kugouBad])?.kugouSong == nil, true, "实体链接: 酷狗形状不对不认")
        let kuwoID = PlaybackPlayer.kuwo.bundleIdentifier, lxID = PlaybackPlayer.lxMusic.bundleIdentifier
        let kuwoLender = entry(#"{"song":"s_1","kuwo_url":"https://www.kuwo.cn/play_detail/111"}"#)
        let kuwoOwnID = entry(#"{"song":"s_1","player_song_ids":{"\#(kuwoID)":"222"}}"#)
        let kuwoOwnLX = entry(#"{"song":"s_1","player_song_ids":{"\#(lxID)":"kw_333"}}"#)
        let kuwoOwnURL = entry(#"{"song":"s_1","kuwo_url":"https://www.kuwo.cn/play_detail/444","player_song_ids":{"\#(kuwoID)":"222"}}"#)
        expectEqual([kuwoOwnURL, kuwoOwnID, kuwoOwnLX, apple].map {
                        EnrichCacheReader.platformLinks(for: $0, siblings: [kuwoLender, $0])?.kuwoSong?.absoluteString },
                    ["https://www.kuwo.cn/play_detail/444", "https://www.kuwo.cn/play_detail/222",
                     "https://www.kuwo.cn/play_detail/333", "https://www.kuwo.cn/play_detail/111"],
                    "实体链接: 酷我歌曲页先用本条的 kuwo_url、酷我曲目 id、洛雪 kw_ id,都没有才借别的写法的")
        let mvOwn = EnrichCacheReader.platformLinks(for: amazonMV, siblings: [youtube])
        expectEqual(mvOwn?.youtubeMusicSong?.absoluteString.contains("mvmvmvmvmv1"), true, "实体链接: 自己那条是 MV 的照旧用自己的")
        let reader = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local/EnrichCacheReader.swift"), encoding: .utf8)) ?? ""
        expectEqual(reader.contains("guard borrowsEntityLinks, let song = entry.song, !song.isEmpty, let all = loadEntries() else { return [] }"),
                    true, "实体链接(契约): 开关关着、没有实体 id 时不借")
    }

    // ---- ChartVisibleRows / ArtistTopTracks:「听得最多」显示更多与歌手展开行 ----
    do {
        expectEqual(ChartVisibleRows.choices, [10, 25, 50], "榜单条数: 档位 Top 10 / 25 / 50")
        expectEqual(ChartVisibleRows.choices.max(), ChartVisibleRows.fetchLimit, "榜单条数: 最大一档等于一次取的条数")
        expectEqual(ChartVisibleRows.clamped(25), 25, "榜单条数: 档位内的值原样用")
        expectEqual(ChartVisibleRows.clamped(30), 10, "榜单条数: 不在档位里的偏好值退回 10")

        expectEqual(ArtistTopTracks.isCollaboration("Prince & The Revolution"), true, "歌手展开: 合唱署名要标出来")
        expectEqual(ArtistTopTracks.isCollaboration("Michael Jackson、克里夫兰管弦乐团"), true, "歌手展开: 顿号分隔的合唱")
        expectEqual(ArtistTopTracks.isCollaboration("Drake feat. Rihanna"), true, "歌手展开: feat. 署名")
        expectEqual(ArtistTopTracks.isCollaboration("周杰伦"), false, "歌手展开: 只是繁简不同的单人写法不标")
        expectEqual(ArtistTopTracks.isCollaboration("Anderson .Paak"), false, "歌手展开: 单人名字里的空格不算")

        let line = #"{"rows":{"周杰倫":{"tracks":[{"name":"晴天","artist":"周杰伦","playCount":30}],"trackCount":3,"playCount":43}},"complete":true,"partial":true}"#
        let batch = ArtistTracksBatch.parse(Data(line.utf8))
        expectEqual(batch?.partial, true, "歌手展开: 第 1 页那行带 partial")
        expectEqual(batch?.rows["周杰倫"]?.tracks.first?.artist, "周杰伦", "歌手展开: 保留原始署名")
        expectEqual(batch?.rows["周杰倫"]?.trackCount, 3, "歌手展开: 共几首")
        let final = ArtistTracksBatch.parse(Data(#"{"rows":{},"complete":false}"#.utf8))
        expectEqual(final?.partial, false, "歌手展开: 没有 partial 字段 = 最终结果")
        expectEqual(final?.complete, false, "歌手展开: complete=false 时共几首是下限")
        expectEqual(ArtistTracksBatch.parse(Data("time=... level=INFO".utf8)) == nil, true, "歌手展开: 不是 JSON 的行跳过")

        var q = ArtistTracksQueue()
        expectEqual(q.submit(.init(period: "12month", full: false, force: false)), true, "歌手展开排队: 空闲时直接跑")
        expectEqual(q.submit(.init(period: "12month", full: false, force: false)), false, "歌手展开排队: 同一时段在跑就不再跑")
        expectEqual(q.queued == nil, true, "歌手展开排队: 正在跑的已经够用,不排")
        expectEqual(q.submit(.init(period: "12month", full: true, force: false)), false, "歌手展开排队: 在跑第 1 页时点开,排一个全部分页")
        expectEqual(q.queued?.full, true, "歌手展开排队: 排的是全部分页")
        expectEqual(q.submit(.init(period: "7day", full: false, force: false)), false, "歌手展开排队: 切时段只排不并发")
        expectEqual(q.queued?.period, "7day", "歌手展开排队: 只留最后一个请求")
        expectEqual(q.loadingPeriods, ["12month", "7day"], "歌手展开排队: 在跑的和排着的都算正在读取")
        expectEqual(q.submit(.init(period: "7day", full: false, force: true)), false, "歌手展开排队: 同时段再来")
        expectEqual(q.queued?.force, true, "歌手展开排队: 带上最新的 force")
        let next = q.finish()
        expectEqual(next?.period, "7day", "歌手展开排队: 跑完交出排着的那个")
        expectEqual(q.running == nil && q.queued == nil && q.loadingPeriods.isEmpty, true, "歌手展开排队: 交出后清空")
        var q2 = ArtistTracksQueue()
        _ = q2.submit(.init(period: "1month", full: false, force: false))
        _ = q2.submit(.init(period: "12month", full: true, force: false))
        _ = q2.submit(.init(period: "12month", full: false, force: false))
        expectEqual(q2.queued?.full, true, "歌手展开排队: 同时段排着的全部分页要求不被后来的预取冲掉")
        expectEqual(q2.finish()?.full, true, "歌手展开排队: 交出的仍是全部分页")
    }

    // ---- ChartLinkIndex / ChartSummary:「听得最多」右键进 App 打开与卡底概况 ----
    do {
        let idx = ChartLinkIndex.build([
            .init(key: "Prince|I Wanna Be Your Lover|Prince",
                  appleMusicURL: "https://music.apple.com/us/album/prince/1234?i=5678",
                  spotifyTrackID: "6jYG3Ys8OUrB3S7m1LcPo6", kkboxURL: nil),
            .init(key: "Prince|Sexy Dancer|Prince", appleMusicURL: nil, spotifyTrackID: nil, kkboxURL: nil),
            .init(key: "方大同/薛凯琪|复刻回忆|复刻回忆",
                  appleMusicURL: "https://music.apple.com/cn/album/x/42?i=43", spotifyTrackID: nil, kkboxURL: nil),
            .init(key: "Prince|Kiss|Parade", appleMusicURL: nil, spotifyTrackID: "bad-id", kkboxURL: nil),
        ])
        let track = idx.links(kind: .track, artist: "Prince", name: "I Wanna Be Your Lover")
        expectEqual(track?.appleMusic?.absoluteString, "music://music.apple.com/us/album/prince/1234?i=5678",
                    "榜单进 App: 歌曲的 Apple Music 链接改写成 music://")
        expectEqual(track?.spotify?.absoluteString, "spotify:track:6jYG3Ys8OUrB3S7m1LcPo6", "榜单进 App: Spotify 曲目深链")
        expectEqual(idx.links(kind: .track, artist: "prince", name: "i wanna be your lover") == track, true,
                    "榜单进 App: 歌手 / 歌名大小写不计")
        expectEqual(idx.links(kind: .track, artist: "Prince", name: "Sexy Dancer") == nil, true,
                    "榜单进 App: 没有任何进 App 链接的歌不给菜单项")
        expectEqual(idx.links(kind: .track, artist: "Prince", name: "Kiss") == nil, true,
                    "榜单进 App: 不是合法 Spotify 曲目 ID 的不收")
        expectEqual(idx.links(kind: .album, artist: "Prince", name: "Prince")?.appleMusic?.absoluteString,
                    "music://music.apple.com/us/album/x/1234", "榜单进 App: 专辑页由曲目链接里的专辑 ID 换算")
        expectEqual(idx.links(kind: .artist, artist: "Prince", name: "")?.artistAlbum,
                    AlbumEditorialNotes.AlbumRef(id: 1234, storefront: "us"), "榜单进 App: 歌手取一张 Apple Music 专辑")
        expectEqual(idx.links(kind: .track, artist: "方大同", name: "复刻回忆")?.appleMusic != nil, true,
                    "榜单进 App: 合唱署名按主歌手也能查到")
        expectEqual(idx.links(kind: .artist, artist: "陶喆", name: "") == nil, true, "榜单进 App: 缓存里没有的歌手不给")

        // 榜单行是 Last.fm 上的写法(常是繁体),缓存键是引擎写的(多是简体)。
        let han = ChartLinkIndex.build([
            .init(key: "方大同|因为你|15", appleMusicURL: "https://music.apple.com/cn/album/x/11?i=12",
                  spotifyTrackID: nil, kkboxURL: nil),
            .init(key: "陶喆|不爱|太美丽", appleMusicURL: "https://music.apple.com/cn/album/x/21?i=22",
                  spotifyTrackID: nil, kkboxURL: nil),
            .init(key: "陶喆|不愛|太美麗", appleMusicURL: "https://music.apple.com/tw/album/x/31?i=32",
                  spotifyTrackID: nil, kkboxURL: nil),
            .init(key: "陈柏宇|你瞒我瞒|Close Up - EP", appleMusicURL: "https://music.apple.com/cn/album/x/41?i=42",
                  spotifyTrackID: nil, kkboxURL: nil),
            .init(key: "方大同|JTW西游记|JTW西游记", appleMusicURL: "https://music.apple.com/cn/album/x/51?i=52",
                  spotifyTrackID: nil, kkboxURL: nil),
        ])
        expectEqual(han.links(kind: .track, artist: "方大同", name: "因為你")?.appleMusic?.absoluteString,
                    "music://music.apple.com/cn/album/x/11?i=12", "榜单进 App: 繁体写法查得到简体缓存那条")
        expectEqual(han.links(kind: .track, artist: "陶喆", name: "不爱")?.appleMusic?.absoluteString,
                    "music://music.apple.com/cn/album/x/21?i=22", "榜单进 App: 两种写法都在缓存里时简体行用简体那条")
        expectEqual(han.links(kind: .track, artist: "陶喆", name: "不愛")?.appleMusic?.absoluteString,
                    "music://music.apple.com/tw/album/x/31?i=32", "榜单进 App: 两种写法都在缓存里时繁体行用繁体那条")
        expectEqual(han.links(kind: .track, artist: "方大同", name: "因為愛") == nil, true,
                    "榜单进 App: 繁简归一不把别的歌认成这首")
        expectEqual(han.links(kind: .track, artist: "王力宏", name: "因為你") == nil, true,
                    "榜单进 App: 繁简归一不跨歌手")
        let alias: (String) -> String? = { ["Jason Chan": "陳柏宇", "Khalil Fong": "方大同", "陳柏宇": "陳柏宇"][$0] }
        expectEqual(han.links(kind: .track, artist: "Jason Chan", name: "你瞒我瞒") == nil, true,
                    "榜单进 App: 英文名不给别名时查不到")
        expectEqual(han.links(kind: .track, artist: "Jason Chan", name: "你瞒我瞒", aliasArtist: alias)?.appleMusic?.absoluteString,
                    "music://music.apple.com/cn/album/x/41?i=42", "榜单进 App: 英文名按歌手别名换成中文名再查")
        expectEqual(han.links(kind: .track, artist: "陳柏宇", name: "你瞞我瞞", aliasArtist: alias)?.appleMusic != nil, true,
                    "榜单进 App: 别名跟行名相同时照常按繁简归一查")
        expectEqual(han.links(kind: .album, artist: "Khalil Fong", name: "JTW西遊記", aliasArtist: alias)?.appleMusic?.absoluteString,
                    "music://music.apple.com/cn/album/x/51", "榜单进 App: 专辑行也按歌手别名查")
        expectEqual(han.links(kind: .artist, artist: "Khalil Fong", name: "", aliasArtist: alias)?.artistAlbum,
                    AlbumEditorialNotes.AlbumRef(id: 51, storefront: "cn"), "榜单进 App: 歌手行也按歌手别名查")
        expectEqual(han.links(kind: .album, artist: "Khalil Fong", name: "JTW西遊記") == nil, true,
                    "榜单进 App: 专辑行不给别名时查不到")

        // QQ 音乐:缓存只存 songmid,点击时换数字 ID 拼 qqmusicmac:// playsong。
        expectEqual(PlatformLinks.qqSongMID(songPage: "https://y.qq.com/n/ryqq/songDetail/003Jg0u947uwNr"), "003Jg0u947uwNr",
                    "QQ 播放: 从歌曲页取 songmid")
        expectEqual(PlatformLinks.qqSongMID(songPage: "https://y.qq.com/n/ryqq/search?w=%E5%A4%AA%E5%A4%9A"), nil,
                    "QQ 播放: 搜索兜底链接不算")
        expectEqual(PlatformLinks.qqSongMID(songPage: "https://y.qq.com/n/ryqq/songDetail/a/b"), nil, "QQ 播放: 多段路径不算")
        expectEqual(PlatformLinks.qqSongMID(songPage: "https://y.qq.com/n/ryqq/songDetail/"), nil, "QQ 播放: 空 mid 不算")
        expectEqual(PlatformLinks.qqSongMID(songPage: "https://example.com/n/ryqq/songDetail/003Jg0u947uwNr"), nil,
                    "QQ 播放: 别的域名不算")
        let qqIdx = ChartLinkIndex.build([
            .init(key: "吴若希|越难越爱|", appleMusicURL: nil, spotifyTrackID: nil, kkboxURL: nil,
                  qqMusicURL: "https://y.qq.com/n/ryqq/songDetail/003Jg0u947uwNr"),
            .init(key: "群星|太多|烧的时尚", appleMusicURL: nil, spotifyTrackID: nil, kkboxURL: nil,
                  qqMusicURL: "https://y.qq.com/n/ryqq/search?w=x"),
        ])
        expectEqual(qqIdx.links(kind: .track, artist: "吴若希", name: "越难越爱")?.qqSongMID, "003Jg0u947uwNr",
                    "QQ 播放: 只有 QQ 歌曲页的歌也进右键表")
        expectEqual(qqIdx.links(kind: .track, artist: "群星", name: "太多") == nil, true, "QQ 播放: 只有搜索兜底的歌不给菜单")
        expectEqual(QQ.lookupURL(mid: "003Jg0u947uwNr")?.absoluteString,
                    "https://c.y.qq.com/v8/fcg-bin/fcg_play_single_song.fcg?format=json&platform=yqq&inCharset=utf8&outCharset=utf-8&songmid=003Jg0u947uwNr",
                    "QQ 播放: 查数字 ID 的接口")
        expectEqual(QQ.lookupURL(mid: "a/b"), nil, "QQ 播放: 不像 mid 的不查")
        expectEqual(QQ.parse(Data(#"{"code":0,"data":[{"id":613725928,"type":0,"mid":"003Jg0u947uwNr"}]}"#.utf8)),
                    QQ.Song(id: 613725928, type: 0), "QQ 播放: 取 id 和 type")
        expectEqual(QQ.parse(Data(#"{"code":0,"data":[{"id":5,"type":11}]}"#.utf8))?.type, 11, "QQ 播放: type 照接口给的")
        expectEqual(QQ.parse(Data(#"{"code":-1,"data":[{"id":5,"type":0}]}"#.utf8)), nil, "QQ 播放: code 不是 0 不认")
        expectEqual(QQ.parse(Data(#"{"code":0,"data":[]}"#.utf8)), nil, "QQ 播放: 没有条目不认")
        expectEqual(QQ.parse(Data(#"{"code":0,"data":[{"id":0,"type":0}]}"#.utf8)), nil, "QQ 播放: id 为 0 不认")
        expectEqual(QQ.parse(Data("not json".utf8)), nil, "QQ 播放: 不是 JSON 不认")
        expectEqual(QQ.playURL(QQ.Song(id: 613725928, type: 0))?.absoluteString,
                    "qqmusicmac://QQMusic/?version==1173&&from==y.qq.com&&cmd_count==1&&cmd_0==playsong&&id_0==613725928&&songtype_0==0&&info_0==&&quality_0==quality",
                    "QQ 播放: playsong 链接用 == 和 && 分隔")
        expectEqual(QQ.playURL(QQ.Song(id: 0, type: 0)), nil, "QQ 播放: id 不是正数不拼")

        expectEqual(ChartSummary.topShare(counts: [50, 30, 20], total: 400), 25, "榜单概况: 前 N 名占比四舍五入")
        expectEqual(ChartSummary.topShare(counts: [10], total: nil), nil, "榜单概况: 总次数没取到不显示占比")
        expectEqual(ChartSummary.topShare(counts: [10], total: 0), nil, "榜单概况: 总次数为 0 不显示占比")
        expectEqual(ChartSummary.topShare(counts: [120], total: 100), 100, "榜单概况: 两个接口的数对不齐时封顶 100")

        let mb = #"{"relations":[{"url":{"resource":"https://open.spotify.com/album/1C2h7mLntPSeVYciMRTF4a"}},{"url":{"resource":"https://open.spotify.com/artist/3fMbdgg4jU18AjLCKBhRSm"}},{"url":{"resource":"https://music.apple.com/us/artist/michael-jackson/32940"}},{"url":{"resource":"https://www.deezer.com/artist/259"}}]}"#
        let pages = ArtistPlatformPages.parse(Data(mb.utf8))
        expectEqual(pages.spotify?.absoluteString, "spotify:artist:3fMbdgg4jU18AjLCKBhRSm", "歌手平台页: 取 Spotify 歌手页、跳过专辑链接")
        expectEqual(pages.appleMusic?.absoluteString, "music://music.apple.com/us/artist/michael-jackson/32940",
                    "歌手平台页: Apple Music 歌手页改写成 music://")
        let bad = #"{"relations":[{"url":{"resource":"https://open.spotify.com/artist/short"}},{"url":{"resource":"https://music.apple.com/us/album/x/1"}}]}"#
        expectEqual(ArtistPlatformPages.parse(Data(bad.utf8)), ArtistPlatformPages.Pages(), "歌手平台页: 不合法的 Spotify ID、Apple 专辑页都不收")
        expectEqual(ArtistPlatformPages.parse(Data("not json".utf8)), ArtistPlatformPages.Pages(), "歌手平台页: 返回不是 JSON 时什么都不给")
        expectEqual(ArtistPlatformPages.lookupURL(mbid: "F27EC8DB-af05-4f36-916e-3d57f91ecf5e")?.absoluteString,
                    "https://musicbrainz.org/ws/2/artist/f27ec8db-af05-4f36-916e-3d57f91ecf5e?inc=url-rels&fmt=json",
                    "歌手平台页: 查询地址带 url-rels")
        expectEqual(ArtistPlatformPages.lookupURL(mbid: "../x") == nil, true, "歌手平台页: 不是 mbid 形状的不拼地址")
        let ids = ["周杰倫": "a1", "Prince": "b2"]
        expectEqual(ArtistPlatformPages.mbid(for: "周杰倫", in: ids), "a1", "歌手平台页: 按行名原样查 mbid")
        expectEqual(ArtistPlatformPages.mbid(for: "prince ", in: ids), "b2", "歌手平台页: 忽略大小写与首尾空白")
        expectEqual(ArtistPlatformPages.mbid(for: "陶喆", in: ids) == nil, true, "歌手平台页: 身份缓存里没有的歌手不给")

        expectEqual(PlatformPagesCache.albumKey(artist: " Michael Jackson ", album: "Xscape (Deluxe)"), "michael jackson|xscape (deluxe)",
                    "平台页缓存: 专辑键跟引擎 platformAlbumKey 同一个算法")
        let file = #"{"updated":1,"artists":{"mb-mj":{"spotify":"3fMbdgg4jU18AjLCKBhRSm","apple":"https://music.apple.com/us/artist/michael-jackson/32940","checked":1},"mb-none":{"checked":1}},"albums":{"michael jackson|dangerous":{"spotify":"0oX4SealMgNXrvRDhqqOKg","checked":1},"方大同|15":{"checked":1}},"tracks":{"prince|sexy dancer":{"spotify":"3KgByVmDzMkOXwtbqbqjBn","checked":1},"prince|nowhere":{"checked":1}}}"#
        let cache = PlatformPagesCache.parse(Data(file.utf8))
        expectEqual(cache.artistPages(mbid: "mb-mj")?.spotify?.absoluteString, "spotify:artist:3fMbdgg4jU18AjLCKBhRSm",
                    "平台页缓存: 歌手 Spotify 深链")
        expectEqual(cache.artistPages(mbid: "mb-mj")?.appleMusic?.absoluteString,
                    "music://music.apple.com/us/artist/michael-jackson/32940", "平台页缓存: 歌手 Apple Music 页改写成 music://")
        expectEqual(cache.artistPages(mbid: "mb-none") == nil, true, "平台页缓存: 查过但没登记的歌手不给")
        expectEqual(cache.albumSpotify(artist: "Michael Jackson", album: "Dangerous")?.absoluteString,
                    "spotify:album:0oX4SealMgNXrvRDhqqOKg", "平台页缓存: 专辑按大小写不计的键查到 Spotify 专辑深链")
        expectEqual(cache.albumSpotify(artist: "方大同", album: "15") == nil, true, "平台页缓存: 没登记 Spotify 的专辑不给")
        expectEqual(cache.trackSpotify(artist: "Prince", title: "Sexy Dancer")?.absoluteString,
                    "spotify:track:3KgByVmDzMkOXwtbqbqjBn", "平台页缓存: 歌曲按同一套键查到 Spotify 曲目深链")
        expectEqual(cache.trackSpotify(artist: "Prince", title: "Nowhere") == nil, true, "平台页缓存: 查过没对上的歌不给")
        expectEqual(PlatformPagesCache.parse(Data("oops".utf8)).albumSpotify(artist: "a", album: "b") == nil, true, "平台页缓存: 文件坏了当空表")
    }

    // ---- PlayCountVariants:「第 N 次听」的写法孪生族(括号风格分裂实测) ----
    //
    // 丁世光《神经志》实测:`一口（The Day You Left Me）`全角 2 次/`一口(The Day You Left
    // Me)`半角无空格 25 次/`一口`1 次——Last.fm 按写法各记各的账,合并要把整族都问到。
    do {
        let full = V.siblings(artist: "丁世光", title: "一口（The Day You Left Me）").map(\.title)
        expectEqual(full.contains("一口(The Day You Left Me)"), true, "写法族: 全角→半角无空格")
        expectEqual(full.contains("一口 (The Day You Left Me)"), true, "写法族: 全角→半角带空格")
        expectEqual(full.contains("一口"), true, "写法族: 全角→纯中文名")
        expectEqual(full.contains("一口（The Day You Left Me）"), false, "写法族: 不含本尊")
        expectEqual(full.count <= 6, true, "写法族: 封顶 6 个,实际 \(full.count)")
        // 半角无空格(历史大头写法)反向也要能生成全角
        let half = V.siblings(artist: "丁世光", title: "一口(The Day You Left Me)").map(\.title)
        expectEqual(half.contains("一口（The Day You Left Me）"), true, "写法族: 半角→全角")
        // 纯 ASCII 歌名(E.T./Simon)从不分裂,零候选零请求
        expectEqual(V.siblings(artist: "丁世光", title: "E.T.").isEmpty, true, "写法族: 纯 ASCII 零候选")
        expectEqual(V.siblings(artist: "丁世光", title: "Simon").isEmpty, true, "写法族: Simon 零候选")
        // 纯英文 feat 副题:只补一个「去副题」候选,不生成全角/半角括号族(那套只为
        // 含汉字歌名)。(第二波推翻了此前"各来源写法一致、零候选"的假设 ——
        // 实测同一首歌带/不带 feat 后缀两本账,见 isCatalogNoiseSubtitle。)
        let featSibs = V.siblings(artist: "MJ", title: "Scream (feat. Janet Jackson)")
        expectEqual(featSibs.map(\.title), ["Scream"], "写法族: 纯英文 feat 副题只给去副题候选")
        // 无副题的繁体歌名仍然给繁简孪生
        let han = V.siblings(artist: "方大同", title: "我不是農人")
        expectEqual(han.first?.title ?? "", "我不是农人", "写法族: 无副题繁体名→繁简孪生")
        // 繁体+副题:括号族 + 繁简孪生都要在(封顶 6 装得下)
        let mixed = V.siblings(artist: "丁世光", title: "小師妹（Love Triangle）")
        expectEqual(mixed.count, 4, "写法族: 小師妹给 4 个候选")
        expectEqual(mixed.map(\.title).contains("小師妹(Love Triangle)"), true, "写法族: 半角无空格优先在列")
        expectEqual(mixed.map(\.title).contains("小师妹（Love Triangle）"), true, "写法族: 繁简孪生也在列")
        // 字形变体(麼 U+9EBC/麽 U+9EBD,实测:70 条 scrobble 记在麽形下,
        // 括号/繁简候选全扑空——ICU t2s 两个都折到「么」,s2t 永远只生成「麼」,必须显式列表)
        let mo = V.siblings(artist: "丁世光", title: "愛在什麼地方都有（Love Is Everywhere）").map(\.title)
        expectEqual(mo.contains("愛在什麽地方都有(Love Is Everywhere)"), true,
                    "写法族: 麼→麽 字形变体×半角括号(实测大头写法)")
        expectEqual(mo.count <= 6, true, "写法族: 麽族封顶 6,实际 \(mo.count)")
        expectEqual(V.siblings(artist: "X", title: "為你我受冷風吹").map(\.title).contains("爲你我受冷風吹"),
                    true, "写法族: 无副题歌名也给字形变体(為/爲)")
    }

    // ---- 有上限的记忆表(PlayCountFold.foldTitle 用它记住折叠结果,见 15 章决策 27) ----
    do {
        let memo = BoundedMemo<Int>(limit: 3)
        var computed = 0
        func get(_ key: String) -> Int { memo.value(for: key) { computed += 1; return $0.count } }
        expectEqual([get("a"), get("bb"), get("a")], [1, 2, 1], "记忆表: 结果跟直接算一样")
        expectEqual(computed, 2, "记忆表: 记过的不再算")
        expectEqual(memo.count, 2, "记忆表: 记了两条")
        _ = [get("ccc"), get("dddd")]
        expectEqual(memo.count <= 3, true, "记忆表: 记满就清空,不超过上限")
        expectEqual(get("a"), 1, "记忆表: 清空之后照样算对")
        let titles = ["愛在什麼地方都有（Love Is Everywhere）", "月食 The Weeping Woman", "Song (2014 Remaster)"]
        expectEqual(titles.map(PlayCountFold.foldTitle), titles.map(PlayCountFold.foldTitle), "记忆表: 折叠歌名第二次跟第一次一样")
        expectEqual(PlayCountFold.foldMemo.count > 0, true, "记忆表: 折叠歌名记下来了")
        // 三万首的库约两万八千种歌名写法:上限比它小,别名推断每一轮都把表装满清空、等于没记
        expectEqual(PlayCountFold.foldMemo.limit >= 50_000, true, "记忆表: 折叠歌名的上限装得下大库")
        // 别名推断里的 MusicBrainz 名字只在那一轮记,不占常驻的歌手折叠表
        let folds = PlayCountFold.artistFoldMemo.count
        let names = (0..<40).map { "Aliasmemo \($0)" }
        let derived = LocalArtistAliases.derive(caches: .init(primaryAliases: ["记忆表歌手": names]), entries: [])
        expectEqual(derived.count, 40, "记忆表: 四十个别名都归到同一位歌手")
        expectEqual(PlayCountFold.artistFoldMemo.count, folds, "记忆表: 推歌手别名不往常驻表里加名字")
    }

    // ---- PlayCountFold:写法索引的折叠键(数据驱动合并的地基) ----
    //
    // 把历史上真实出现过的写法按这个键归族,查次数时按族查——取代猜枚举。断言覆盖实测
    // 见过的全部分裂维度;「括号副题不折」是刻意取舍(括号常携带 Live/Remaster 版本信息)。
    do {
        // 实测三形合一:全角麼 / 半角麽 / 简体小写半角(丁世光《愛在什麼地方都有》分裂案)
        let a = F.key(artist: "丁世光", title: "愛在什麼地方都有（Love Is Everywhere）")
        expectEqual(a, F.key(artist: "丁世光", title: "愛在什麽地方都有(Love Is Everywhere)"),
                    "折叠键: 全角麼形 == 半角麽形")
        expectEqual(a, F.key(artist: "丁世光", title: "爱在什么地方都有(love is everywhere)"),
                    "折叠键: == 简体小写半角形")
        // 双语拼接(R1):实测《月食 The Weeping Woman》30 次 vs《月食》6 次两族
        expectEqual(F.key(artist: "丁世光", title: "月食 The Weeping Woman"),
                    F.key(artist: "丁世光", title: "月食"), "折叠键: CJK+拉丁双语拼接取 CJK 段")
        expectEqual(F.key(artist: "X", title: "P.S. 我愛你"),
                    F.key(artist: "X", title: "我爱你"), "折叠键: 拉丁在前 CJK 在后也收敛")
        // 括号副题不折(版本信息)—— 与导出脚本同取舍
        expectNotEqual(F.foldTitle("一口(The Day You Left Me)"), F.foldTitle("一口"),
                       "折叠键: 括号副题不折")
        expectNotEqual(F.foldTitle("好的一天 (Live)"), F.foldTitle("好的一天"),
                       "折叠键: Live 版不并")
        // 空格/大小写/歌手繁简
        expectEqual(F.key(artist: "陶喆", title: "Susan 说"),
                    F.key(artist: "陶喆", title: "susan说"), "折叠键: 空格与大小写")
        expectEqual(F.key(artist: "Gareth.T", title: "\u{2060}千人操"), F.key(artist: "Gareth.T", title: "千人操"),
                    "折叠键: 看不见的字连接符(U+2060)不算")
        expectEqual(F.key(artist: "周\u{200B}杰伦\u{FEFF}", title: "晴\u{200E}天"), F.key(artist: "周杰伦", title: "晴天"),
                    "折叠键: 零宽空格、BOM、方向标记都不算")
        expectEqual(F.foldTitle("a\u{200C}b"), F.foldTitle("ab"), "折叠键: 粘在前一个字上的零宽非连接符也去掉")
        expectEqual(F.familyKey(artist: "Gareth.T", title: "\u{2060}千人操"), F.familyKey(artist: "Gareth.T", title: "千人操"),
                    "折叠键: 写法族同样不看格式字符")
        expectEqual(LocalArtistAliases.artistKey("\u{2060}HUSH, 孙盛希"), LocalArtistAliases.artistKey("HUSH"),
                    "折叠键: 歌手键同样不看格式字符")
        expectEqual(F.key(artist: "陳奕迅", title: "富士山下"),
                    F.key(artist: "陈奕迅", title: "富士山下"), "折叠键: 歌手名繁简")
        // 异体字:ICU 繁简不转「妳」「嶽」,折叠键另过一遍异体字表(12 章决策 95)
        expectEqual(F.key(artist: "方大同", title: "為妳寫的歌"), F.key(artist: "方大同", title: "为你写的歌"),
                    "折叠键: 异体字 妳 == 你")
        expectEqual(F.foldTitle("五嶽"), F.foldTitle("五岳"), "折叠键: 异体字 嶽 == 岳")
        expectEqual(F.key(artist: "劉嶽", title: "X"), F.key(artist: "刘岳", title: "X"), "折叠键: 歌手名的异体字也折")
        expectEqual(F.familyKey(artist: "方大同", title: "為妳寫的歌"), F.familyKey(artist: "方大同", title: "为你写的歌"),
                    "折叠键: 写法族同样折异体字")
        expectNotEqual(F.foldTitle("為妳寫的歌"), F.foldTitle("为她写的歌"), "折叠键: 妳 不折成 她")
        expectNotEqual(F.foldTitle("他的歌"), F.foldTitle("她的歌"), "折叠键: 他 / 她 不互折")
        expectNotEqual(F.foldTitle("感谢祢"), F.foldTitle("感谢你"), "折叠键: 祢 不折成 你(只在搜索对照里算)")
        expectNotEqual(F.foldTitle("奶茶"), F.foldTitle("你茶"), "折叠键: 不相干的字不并")
        expectNotEqual(F.foldTitle("蚊螆"), F.foldTitle("蚊蚝"), "折叠键: 螆 不折成 蚝(08 章决策 69)")
        expectNotEqual(F.foldTitle("十尃"), F.foldTitle("十敷"), "折叠键: 尃 不折成 敷(08 章决策 70)")
        expectEqual(F.key(artist: "張栢芝", title: "X"), F.key(artist: "张柏芝", title: "X"), "折叠键: 栢 == 柏(08 章决策 70)")
        for (src, dst) in [("跴", "踩"), ("恊助", "协助"), ("敁量", "掂量"), ("鸜鹆", "鸲鹆")] {
            expectEqual(F.foldTitle(src), F.foldTitle(dst), "折叠键: \(src) == \(dst)")
        }
        // 段落交错的双语名不收敛(宁可漏合不错合)
        expectNotEqual(F.foldTitle("月食 The 月食 Woman"), F.foldTitle("月食"),
                       "折叠键: CJK/拉丁交错不折")

        // 再版噪音副题折叠(实测:宇多田ヒカル Automatic 两本账)——
        // remaster 家族是同一份录音的目录学差异,折;真版本(Live/Remix)照旧分开。
        expectEqual(F.key(artist: "宇多田ヒカル", title: "Automatic (Remastered 2014)"),
                    F.key(artist: "宇多田ヒカル", title: "Automatic"),
                    "折叠键: (Remastered 2014) 并入本尊")
        expectEqual(F.foldTitle("Song (2014 Remaster)"), F.foldTitle("Song"),
                    "折叠键: 年份在前的 Remaster 也并")
        expectEqual(F.foldTitle("Song (Remastered Version)"), F.foldTitle("Song"),
                    "折叠键: Remastered Version 也并")
        expectEqual(F.foldTitle("月食 (Remastered)"), F.foldTitle("月食"),
                    "折叠键: 中文歌名的再版噪音同样并")
        expectNotEqual(F.foldTitle("Song (Remix)"), F.foldTitle("Song"),
                       "折叠键: Remix 是真版本,不并")
        expectNotEqual(F.foldTitle("Song (Live 2014 Remaster)"), F.foldTitle("Song"),
                       "折叠键: 混着 Live 的副题不并(宁可漏合)")
        // 猜枚举兜底(索引未建成时)也要给纯拉丁歌名补「去副题」候选
        let autoSibs = PlayCountVariants.siblings(artist: "宇多田ヒカル",
                                                  title: "Automatic (Remastered 2014)")
        expectEqual(autoSibs.contains { $0.title == "Automatic" }, true,
                    "写法族: 纯拉丁 + 再版噪音副题给出去副题候选")

        // feat 客串署名家族(第二波实测:王力宏《盖世英雄 (feat. 欧阳靖 &
        // 李岩)》第 2 次 vs《蓋世英雄》几十次)—— 署名是歌手信息不是版本,并入本尊。
        expectEqual(F.key(artist: "王力宏", title: "盖世英雄 (feat. 欧阳靖 & 李岩)"),
                    F.key(artist: "王力宏", title: "蓋世英雄"),
                    "折叠键: (feat. …) 并入本尊(含繁简)")
        expectEqual(F.foldTitle("完美的互动 (feat J-Lim & Rain)"), F.foldTitle("完美的互動"),
                    "折叠键: 无点号的 feat 也并")
        expectEqual(F.foldTitle("Song (featuring X)"), F.foldTitle("Song"),
                    "折叠键: featuring 全拼也并")
        expectEqual(F.foldTitle("Song (ft. X)"), F.foldTitle("Song"),
                    "折叠键: ft. 缩写也并")
        expectNotEqual(F.foldTitle("Song (Feathers)"), F.foldTitle("Song"),
                       "折叠键: feat 开头的普通词不并")
        expectNotEqual(F.foldTitle("Song (feat.)"), F.foldTitle("Song"),
                       "折叠键: 空署名不并")

        // 补齐到参考实现 export-lastfm-tracks.py 的口径。三族都在那份
        // 与用户逐对核定的规则里,Swift 侧此前漏搬 —— 不是新发明的规则。
        //
        // ① bonus track:原案。实测 Last.fm 两个实体「一路向北」14 次、
        //    「一路向北 (bonus track)」2 次,界面只显示 2。
        expectEqual(F.key(artist: "周杰倫", title: "一路向北 (bonus track)"),
                    F.key(artist: "周杰伦", title: "一路向北"),
                    "折叠键: (bonus track) 并入本尊(用户报的原案,含歌手繁简)")
        expectEqual(F.foldTitle("Song (Bonus Track)"), F.foldTitle("Song"),
                    "折叠键: 大写 (Bonus Track) 同并")
        expectEqual(F.foldTitle("Song (Japanese Bonus Track)"), F.foldTitle("Song"),
                    "折叠键: 带地区限定词的附加曲标记同并")
        expectEqual(F.foldTitle("Song (Bonus)"), F.foldTitle("Song"),
                    "折叠键: 光写 (Bonus) 也并")
        // 白名单而不是 \w+ 的理由:带版本信息的必须挡住(宁可漏合)
        expectNotEqual(F.foldTitle("Song (Live Bonus Track)"), F.foldTitle("Song"),
                       "折叠键: 混着 Live 的附加曲标记不并")
        expectNotEqual(F.foldTitle("Song (Bonus Beats)"), F.foldTitle("Song"),
                       "折叠键: (Bonus Beats) 是混音,不并")
        // ② explicit:内容分级标记,无标记本尊通常就是这一版
        expectEqual(F.key(artist: "方大同", title: "无所谓 (Explicit)"),
                    F.key(artist: "方大同", title: "無所謂"),
                    "折叠键: (Explicit) 并入本尊(索引实测碰撞)")
        // 刻意不收 (Clean):消音版是另一份音频。索引里真有《Simple and Clean》,
        // 一旦哪天改成括号内子串匹配就会误伤它 —— 这两条断言就是那道栅栏。
        expectNotEqual(F.foldTitle("Song (Clean)"), F.foldTitle("Song"),
                       "折叠键: (Clean) 是另一份音频,不并")
        expectNotEqual(F.foldTitle("Song (Simple and Clean)"), F.foldTitle("Song"),
                       "折叠键: 副题里含 clean 的普通词不并")
        // ③ (with X):参考实现 T1 一直把 with 与 feat 并列。索引实测 7 例真碰撞
        expectEqual(F.key(artist: "周杰倫", title: "不該 (with aMEI)"),
                    F.key(artist: "周杰倫", title: "不該"),
                    "折叠键: (with X) 客串署名并入本尊(索引实测碰撞)")
        expectEqual(F.foldTitle("Toronto 2014 (with Mustafa)"), F.foldTitle("Toronto 2014"),
                    "折叠键: 纯拉丁歌名的 (with X) 同并")
        // 「前缀后必须跟点/空格」那道守卫要同时挡住 without —— 少了它 (Without You) 会被剥
        expectNotEqual(F.foldTitle("Song (Without You)"), F.foldTitle("Song"),
                       "折叠键: (Without You) 不是署名,不并")
        expectNotEqual(F.foldTitle("Song (with)"), F.foldTitle("Song"),
                       "折叠键: with 后面空署名不并")
        // 参考实现「刻意不做」清单里的,这里也必须不折 —— 防后人顺手加进白名单
        expectNotEqual(F.foldTitle("Xscape (original version)"), F.foldTitle("Xscape"),
                       "折叠键: (original version) 是另一套制作,不并")
        expectNotEqual(F.foldTitle("Rock With You (single version)"), F.foldTitle("Rock With You"),
                       "折叠键: (single version) 单曲剪辑不并(用户未拍板)")
        expectNotEqual(F.foldTitle("愛情轉移(國)"), F.foldTitle("愛情轉移"),
                       "折叠键: (國) 语言标记不立通则(同名國/粵两版是真的两份录音)")
        // 猜枚举兜底同样要给附加曲标记补「去副题」候选(索引未建成时走这条)
        let bonusSibs = PlayCountVariants.siblings(artist: "周杰倫", title: "一路向北 (bonus track)")
        expectEqual(bonusSibs.contains { $0.title == "一路向北" }, true,
                    "写法族: (bonus track) 给出去副题候选")
        // 猜枚举兜底:异体字归一的写法多查一次;跟繁简孪生或本尊一样就不重复生成
        let variantSibs = PlayCountVariants.siblings(artist: "方大同", title: "為妳寫的歌")
        expectEqual(variantSibs.map { "\($0.artist)|\($0.title)" }, ["方大同|爲妳寫的歌", "方大同|为妳写的歌", "方大同|为你写的歌"],
                    "写法族: 繁简孪生之后补异体字归一的写法")
        expectEqual(PlayCountVariants.siblings(artist: "劉嶽", title: "X").map { "\($0.artist)|\($0.title)" },
                    ["刘嶽|X", "刘岳|X"], "写法族: 歌手名的异体字归一同样补一条")
        expectEqual(PlayCountVariants.siblings(artist: "方大同", title: "我不是農人").map(\.title), ["我不是农人"],
                    "写法族: 异体字归一跟繁简孪生相同时不重复")
        expectEqual(PlayCountVariants.siblings(artist: "方大同", title: "为你写的歌").map(\.title), ["為你寫的歌"],
                    "写法族: 本来就是规范字时不多生成")

        // 剥掉目录学噪音之后不能让 R1 再把版本标记当译名吃掉(补 bonus track
        // 那一族时用真索引实测出来的**回归**:方大同《悟空 2003 demo (bonus track)》
        // 剥完成 "悟空 2003 demo",R1 取 CJK 段 -> 并进《悟空》,Demo 是另一份录音)。
        expectNotEqual(F.key(artist: "方大同", title: "悟空 2003 demo (bonus track)"),
                       F.key(artist: "方大同", title: "悟空"),
                       "折叠键: 剥掉附加曲标记后 R1 不许把 Demo 版并进本尊")
        expectNotEqual(F.foldTitle("流沙 Live Version (Remastered)"), F.foldTitle("流沙"),
                       "折叠键: 派生串里的 Live Version 挡住 R1")
        // 但派生串**仍然要**走 R1 —— 这一条是真数据里存在的正例,别为了上面那条把它一起关掉
        expectEqual(F.key(artist: "丁世光", title: "低潮期 Tough Days (feat.葉喜兒)"),
                    F.key(artist: "丁世光", title: "低潮期"),
                    "折叠键: 剥掉 feat 后双语拼接名照旧收敛(实测正例)")
        // ---- 第三批----
        // ⑥ R1 守卫**套到原串**:中文歌名的 Live/Demo 版不再被当译名收进录音室版。
        //    这一条此前反过来钉着「现状」(expectEqual),后翻面 —— 见 foldTitle 注释。
        expectNotEqual(F.key(artist: "陶喆", title: "流沙 - Live"),
                       F.key(artist: "陶喆", title: "流沙"),
                       "折叠键: 中文歌名的 - Live 不再并进本尊")

        // ---- 第二批(并行核实回来之后)----
        // ④ 破折号版本尾缀:参考实现 T2 的另一半(`Bad - 2012 Remaster = Bad`)。
        //    索引里 216 条 ` - ` 尾缀,只有 6 条能过 isCatalogNoiseSubtitle,4 例真并。
        expectEqual(F.key(artist: "Michael Jackson", title: "Bad - 2012 Remaster"),
                    F.key(artist: "Michael Jackson", title: "Bad"),
                    "折叠键: 破折号尾缀 - 2012 Remaster 并入本尊(索引实测碰撞)")
        expectEqual(F.foldTitle("Room 608 - Remastered"), F.foldTitle("Room 608"),
                    "折叠键: 光写 - Remastered 也并")
        // 别把参考实现的 `\s*[-–]\s*` 照抄过来 —— 那个会把 Anti-Remastered 切成 Anti
        expectNotEqual(F.foldTitle("Anti-Remastered"), F.foldTitle("Anti"),
                       "折叠键: 破折号两侧必须有空白(Anti-Remastered 不许切)")
        // 其余 210 条破折号尾缀一条都不许动 —— 它们是真的不同录音
        expectNotEqual(F.foldTitle("Melody - Live"), F.foldTitle("Melody"),
                       "折叠键: - Live 不并(纯拉丁歌名)")
        expectNotEqual(F.foldTitle("Talking - Demo Version"), F.foldTitle("Talking"),
                       "折叠键: - Demo Version 不并")
        expectNotEqual(F.foldTitle("It's All Right With Me - Remastered 2006/Rudy Van Gelder Edition"),
                       F.foldTitle("It's All Right With Me"),
                       "折叠键: remaster 后面还跟别的词的尾缀不并(宁可漏合)")
        // 交替循环 + 剥完 trim 尾部连接符:两层一起掉,不留下 "x -"
        expectEqual(F.foldTitle("Song - 2012 Remaster (feat. Y)"), F.foldTitle("Song"),
                    "折叠键: 破折号尾缀与括号副题交替剥(两层一起掉)")
        // 这一条才真正压在 trimTrailingJoiners 上:剥掉 (2012 Remaster) 之后剩 "Song -",
        // 而 dashSuffixSplit 要求破折号两侧都有空白、切不动它,不 trim 就落成 "song-"
        expectEqual(F.foldTitle("Song - (2012 Remaster)"), F.foldTitle("Song"),
                    "折叠键: 剥完要擦掉本尊尾巴上的连接符")
        // ⑤ (with X) 头词黑名单:当下 0 命中,钉住是为了防将来爵士库那批 "with strings"
        expectEqual(F.foldTitle("不該 (with aMEI)"), F.foldTitle("不該"),
                    "折叠键: 真人署名照旧折(黑名单不许误伤)")
        expectEqual(F.foldTitle("等你下课 (with 杨瑞代)"), F.foldTitle("等你下课"),
                    "折叠键: 中文署名照旧折")
        expectNotEqual(F.foldTitle("Song (with strings)"), F.foldTitle("Song"),
                       "折叠键: (with strings) 是编配、另一份录音,不并")
        expectNotEqual(F.foldTitle("Song (with orchestra)"), F.foldTitle("Song"),
                       "折叠键: (with orchestra) 不并")
        expectNotEqual(F.foldTitle("Song (With or Without You)"), F.foldTitle("Song"),
                       "折叠键: (With or Without You) 是另一首歌的歌名词组,不并")
        expectNotEqual(F.foldTitle("Song (with backing vocals)"), F.foldTitle("Song"),
                       "折叠键: (with backing vocals) 不并")
        // feat 家族不受黑名单影响(它后面语法上只能跟表演者)
        expectEqual(F.foldTitle("Song (feat. The Weeknd)"), F.foldTitle("Song"),
                    "折叠键: feat. 后面跟 The 照旧折(黑名单只管 with)")

        // 第三批续:R1 守卫全覆盖之后的连带断言
        expectNotEqual(F.foldTitle("南音 [Live 08]"), F.foldTitle("南音"),
                       "折叠键: 方括号 Live 尾缀也不并进本尊")
        expectNotEqual(F.foldTitle("飛機場的10:30 - Demo Version"), F.foldTitle("飛機場的10:30"),
                       "折叠键: - Demo Version 不并进本尊")
        expectNotEqual(F.foldTitle("Melody - Live"), F.foldTitle("Melody"),
                       "折叠键: 英文歌名的 - Live 照旧分开(中英口径现在一致)")
        // 两个重度退化键:多首**不同的歌**曾被折进同一族
        expectNotEqual(F.key(artist: "方大同", title: "All Night - Live版"),
                       F.key(artist: "方大同", title: "Ten Reasons - Live版"),
                       "折叠键: 三首 - Live版 不再焊成同一族")
        expectNotEqual(F.foldTitle("All Night - Live版"), F.foldTitle("Live版"),
                       "折叠键: - Live版 不再退化成光剩版本词")
        expectNotEqual(F.foldTitle("Something Stupid [Live 08] featuring 薛凱琪"),
                       F.foldTitle("薛凱琪"),
                       "折叠键: 方括号不在结尾时也不许退化成尾部人名")
        // ⑦ 版本尾缀分隔符归一:分隔符不携带信息,副题内容才携带
        // 裸场次标记**不**归一(并行核实推翻了原设计):album.getinfo 实测
        //    方大同 21 条 `X - Live` 与《This Love Live 2007》21 首曲目完全双射,而 30 条
        //    `X (Live)` 只有 2 首在那张里 —— 两种写法是**两场不同的演唱会**,归一会错并。
        expectNotEqual(F.foldTitle("流沙 - Live"), F.foldTitle("流沙 (Live)"),
                       "折叠键: 裸 Live 不归一(两种写法可能是两场不同演唱会)")
        expectNotEqual(F.foldTitle("南音 [Live]"), F.foldTitle("南音 - Live"),
                       "折叠键: 裸 Live 的方括号形也不归一")
        // 但**带场次信息**的照旧归一 —— 那个内容真的标识了一场演出
        expectEqual(F.foldTitle("南音 [Live 08]"), F.foldTitle("南音 - Live 08"),
                    "折叠键: 带场次信息的版本尾缀照旧归一")
        expectEqual(F.foldTitle("南音 - 15 Khalil Live in HK 2011"),
                    F.foldTitle("南音 (15 Khalil Live in HK 2011)"),
                    "折叠键: 具名演唱会尾缀照旧归一")
        // 两场不同演唱会绝不能并
        expectNotEqual(F.foldTitle("南音 [Live 08]"), F.foldTitle("南音 - Live"),
                       "折叠键: Live 08 与裸 Live 不并")
        expectEqual(F.foldTitle("沙灘 - 鋼琴版"), F.foldTitle("沙滩 (钢琴版)"),
                    "折叠键: 中文版本词的分隔符也归一(整串以「版」收尾)")
        expectEqual(F.foldTitle("Rock With You - Single Version"),
                    F.foldTitle("Rock With You (single version)"),
                    "折叠键: single version 的分隔符归一")
        expectEqual(F.foldTitle("逗陣兄弟 - 獨唱版"), F.foldTitle("逗阵兄弟 (独唱版)"),
                    "折叠键: 獨唱版 分隔符归一")
        expectNotEqual(F.foldTitle("南音 [Live 08]"), F.foldTitle("南音 [Timeless Live 2009]"),
                       "折叠键: 两场不同演唱会不并")
        // 译名尾缀要留给 R1 收敛,不能被分隔符归一截走
        expectEqual(F.foldTitle("月食 - The Weeping Woman"), F.foldTitle("月食"),
                    "折叠键: 破折号接的是**译名**时照旧走 R1 收敛")
        // 单字中文歌名 + 英文尾缀靠 collapseBilingual 里 `han.count >= 2` 那道下限活着,
        // 不是靠版本守卫 —— 那条下限别动(并行核实点出来的)
        expectNotEqual(F.foldTitle("鬼 - Overture"), F.foldTitle("鬼"),
                       "折叠键: 单字中文歌名不被 R1 吞掉(han.count >= 2 下限)")
        // dashSuffixSplit 必须取**最后**一个分隔符:Foundation 里 .backwards 与
        // .regularExpression 同用时不生效,实测返回第一个匹配
        expectEqual(F.foldTitle("苏州河 - 慕容雪 - Mandarin Version"),
                    F.foldTitle("苏州河 - 慕容雪 (Mandarin Version)"),
                    "折叠键: 多破折号时取最后一个分隔符")
        // 中文最常用的 version 一词以「本」收尾,hasSuffix(\"版\") 接不住,要单独判
        expectEqual(F.foldTitle("你不知道的事 - 宋曉青版本"),
                    F.foldTitle("你不知道的事 (宋晓青版本)"),
                    "折叠键: 「…版本」也算版本尾缀")
        // 归一之后必须再剥一次目录学噪音,否则方括号 remaster 会从本尊拆出去
        expectEqual(F.foldTitle("一口 [Remastered 2014]"), F.foldTitle("一口"),
                    "折叠键: 方括号 remaster 归一后被补剥掉,不从本尊拆出去")
        // `Live版` 是一个词,词表接不住 —— 靠「以 版 收尾」这条判据挡住 R1 的退化
        expectNotEqual(F.foldTitle("All Night - Live版"), F.foldTitle("Live版"),
                       "折叠键: Live版 靠「以 版 收尾」判据挡住 R1 退化")
        // ⑧ 歌手写法归并只作用在查族用的 familyKey 上,且**没有手写表**:表由
        // LocalArtistAliases.derive 从本机数据推出来再灌进来。这里用一份最小的 MusicBrainz 缓存
        // 夹具还原这个归并形态,确认覆盖得到。
        let mb = LA.MusicBrainzCaches(
            aliasCache: ["Crowd Lu": "卢广仲", "Khalil Fong": "方大同"],
            identityZh: ["Soft Lipa": "蛋堡"],
            primaryAliases: ["陶喆": ["David Tao"], "周杰伦": ["Jay Chou", "ジェイ・チョウ", "K"],
                             "宇多田ヒカル": ["Hikaru Utada", "Utada", "宇多田光"],
                             "Count Basie": [], "Fantasia": [], "阿肆": ["A Si"]])
        let artistTable = LA.derive(caches: mb, entries: [])
        F.setLocalArtistAliases(artistTable)
        defer { F.setLocalArtistAliases([:]) }
        expectEqual(F.familyKey(artist: "David Tao", title: "找自己"),
                    F.familyKey(artist: "陶喆", title: "找自己"),
                    "查族键: David Tao 与 陶喆 同族(MusicBrainz 别名)")
        expectEqual(F.familyKey(artist: "Jay Chou", title: "不該"),
                    F.familyKey(artist: "周杰倫", title: "不该"),
                    "查族键: Jay Chou 与 周杰倫 同族(叠繁简)")
        expectEqual(F.familyKey(artist: "Hikaru Utada", title: "Automatic"),
                    F.familyKey(artist: "宇多田光", title: "Automatic"),
                    "查族键: 罗马字与汉字写法同族")
        expectEqual(F.familyKey(artist: "宇多田ヒカル", title: "Automatic"),
                    F.familyKey(artist: "宇多田光", title: "Automatic"),
                    "查族键: 片假名与汉字写法同族")
        expectEqual(F.familyKey(artist: "Soft Lipa", title: "偷偷"),
                    F.familyKey(artist: "蛋堡", title: "偷偷"),
                    "查族键: Soft Lipa 与 蛋堡 同族(identity 缓存的 zh;要 ArtistCredit 边界守卫先修好)")
        expectEqual(F.familyKey(artist: "Khalil Fong & Fiona Sit", title: "Oasis"),
                    F.familyKey(artist: "方大同", title: "Oasis"),
                    "查族键: 合唱串先归首位再查别名(Khalil Fong & Fiona Sit → Khalil Fong → 方大同)")
        // 过短的别名不用:去空格后不足 3 个字符的(`K` 这种)撞上别的艺人的概率太高
        expectEqual(F.familyKey(artist: "K", title: "X"), F.key(artist: "K", title: "X"),
                    "查族键: 1 字符的 MusicBrainz 别名 K 不入表")
        // 别名匹配是**整串相等**:索引里真有 Count Basie / Fantasia,不许被 asi 命中
        expectNotEqual(F.familyKey(artist: "Count Basie", title: "X"),
                       F.familyKey(artist: "阿肆", title: "X"),
                       "查族键: 别名整串相等,Count Basie 不许被 asi 命中")
        expectNotEqual(F.familyKey(artist: "Fantasia", title: "X"),
                       F.familyKey(artist: "阿肆", title: "X"),
                       "查族键: Fantasia 也不许被 asi 命中(索引里真有这个艺人)")
        expectEqual(F.familyKey(artist: "A Si", title: "X"), F.familyKey(artist: "阿肆", title: "X"),
                    "查族键: A Si(去空格后 asi,3 字符,刚够)与 阿肆 同族")
        // familyKey 仍要做合唱归首位(那条能力不能丢)
        expectEqual(F.familyKey(artist: "Daniel Caesar & Mustafa", title: "Toronto 2014"),
                    F.familyKey(artist: "Daniel Caesar", title: "Toronto 2014"),
                    "查族键: 合唱 credit 仍归首位")
        // 表里没有的歌手不受影响;表里有的必须真被改写(否则等于没接上)
        expectEqual(F.familyKey(artist: "Michael Jackson", title: "Bad"),
                    F.key(artist: "Michael Jackson", title: "Bad"),
                    "查族键: 不在别名表里的歌手与 key 一致")
        expectNotEqual(F.familyKey(artist: "David Tao", title: "找自己"),
                       F.key(artist: "David Tao", title: "找自己"),
                       "查族键: 在表里的歌手必须真被改写")

        // ⑨ 歌名维度的罗马字/译名别名(有,同样没有手写表):由
        // EnrichTitleAliases.derive 从本机缓存推出来再灌进来。这里直接灌一份结果,只测 familyKey 的
        // 接线与安全约束;推断本身在下面「第三层歌名别名」那组测。
        F.setLocalTitleAliases(["方大同": ["lovelovelove": "爱爱爱", "nanyin": "南音", "blackhole": "黑洞里"]])
        defer { F.setLocalTitleAliases([:]) }
        expectEqual(F.familyKey(artist: "方大同", title: "Love Love Love"),
                    F.familyKey(artist: "方大同", title: "爱爱爱"),
                    "查族键: 方大同《Love Love Love》与《爱爱爱》同族")
        expectEqual(F.familyKey(artist: "Khalil Fong", title: "Love Love Love"),
                    F.familyKey(artist: "方大同", title: "愛愛愛"),
                    "查族键: 罗马字歌手名 + 译名歌名,两层别名叠加也要同族")
        // 核心安全约束:这张表必须按(歌手,歌名)登记,不能是全局 title->title——
        // 王力宏名下真实存在一首同样叫《Love Love Love》的歌,跟方大同《爱爱爱》毫不相干。
        expectNotEqual(F.familyKey(artist: "王力宏", title: "Love Love Love"),
                       F.familyKey(artist: "方大同", title: "爱爱爱"),
                       "查族键: 王力宏《Love Love Love》不该被牵连进方大同《爱爱爱》")
        expectEqual(F.familyKey(artist: "王力宏", title: "Love Love Love"),
                    F.key(artist: "王力宏", title: "Love Love Love"),
                    "查族键: 王力宏这首歌不在别名表覆盖范围内,应与 key 一致(未被改写)")
        expectEqual(F.familyKey(artist: "某歌手", title: "爱爱爱"),
                    F.key(artist: "某歌手", title: "爱爱爱"),
                    "查族键: 不在表里的歌手名下同名歌曲不受影响")
        expectEqual(F.familyKey(artist: "方大同", title: "nanyin"),
                    F.familyKey(artist: "方大同", title: "南音"),
                    "查族键: 方大同《nanyin》与《南音》同族")
        expectEqual(F.familyKey(artist: "方大同", title: "南音"),
                    F.key(artist: "方大同", title: "南音"),
                    "查族键: 用中文本名查询时不会被错误地二次改写")
        expectEqual(F.familyKey(artist: "Khalil Fong", title: "Black Hole"),
                    F.familyKey(artist: "方大同", title: "黑洞裡"),
                    "查族键: 罗马字歌手名 + 英文歌名,叠加繁体写法也要同族")
        expectEqual(F.familyKey(artist: "方大同", title: "Weather Report"),
                    F.key(artist: "方大同", title: "Weather Report"),
                    "查族键: 没被推出别名的歌(Weather Report 61 s 过场曲,时长证伪)不受影响")
    }

    // ---- 歌名别名只查本机推断表(setLocalTitleAliases) ----
    do {
        defer { F.setLocalTitleAliases([:]) }

        F.setLocalTitleAliases(["测试歌手": ["testsong": "测试歌曲"]])
        expectEqual(F.familyKey(artist: "测试歌手", title: "TestSong"),
                    F.familyKey(artist: "测试歌手", title: "测试歌曲"),
                    "本机别名: 注入的映射能让 familyKey 同族")
        expectEqual(F.familyKey(artist: "别的歌手", title: "TestSong"),
                    F.key(artist: "别的歌手", title: "TestSong"),
                    "本机别名: 只在登记的歌手键下生效,不会牵连同名歌名的其它歌手")
    }

    // MARK: - LastfmRecentFeed(引擎落盘的最近记录 feed)
    //
    // 字段名是跟 Go 侧 lastfmfeed.go 的契约;样本 JSON 照 Go 那边 TestWriteLastfmRecentFeedShape
    // 写出来的形状手抄(歌名合成)。
    do {
        let sample = """
        {"username":"KhalilChan3","fetchedAt":1800000000,"total":24271,
         "nowPlaying":{"artist":"A","title":"Now","album":"NP","image":"l-np.png"},
         "tracks":[{"artist":"B","title":"One","album":"Alb","image":"xl1.png","uts":1700000100},
                   {"artist":"C","title":"Two","uts":1700000000}]}
        """
        let feed = LastfmRecentFeed.decode(Data(sample.utf8))
        expectEqual(feed?.username, "KhalilChan3", "feed: username")
        expectEqual(feed?.total, 24271, "feed: total")
        expectEqual(feed?.nowPlaying?.title, "Now", "feed: now-playing 行")
        expectEqual(feed?.nowPlaying?.uts, nil, "feed: now-playing 行没有 uts")
        expectEqual(feed?.tracks.count, 2, "feed: 已完成两条")
        expectEqual(feed?.tracks[1].album, nil, "feed: album 缺省为 nil")
        expectEqual(feed?.tracks[0].uts, 1700000100, "feed: uts 解成秒")
        expectEqual(LastfmRecentFeed.decode(Data("{\"tracks\":[]}".utf8)), nil, "feed: 缺必填字段 → nil")

        let at = Date(timeIntervalSince1970: 1800000000)
        expectEqual(feed?.isFresh(now: at.addingTimeInterval(419)), true, "feed: 7 分钟内算活着(引擎最慢 5 分钟拉一次)")
        expectEqual(feed?.isFresh(now: at.addingTimeInterval(420)), false, "feed: 满 7 分钟算陈旧")
        expectEqual(feed?.isFresh(now: at.addingTimeInterval(-5)), false, "feed: 时间戳在未来(时钟回拨)不算活着")

        expectEqual(LastfmRecentFeed.totalPages(total: 24271, pageSize: 20), 1214, "feed: 总页数向上取整(跟网页 1214 页一致)")
        expectEqual(LastfmRecentFeed.totalPages(total: 40, pageSize: 20), 2, "feed: 整除")
        expectEqual(LastfmRecentFeed.totalPages(total: 0, pageSize: 20), 1, "feed: 0 条也至少 1 页")

        // 今天的派生:todayStart=1000。
        // ① 窗口盖住整天(最旧一行 900 < 1000):数窗口里 ≥1000 的行,精确。
        let r1 = LastfmRecentFeed.todayCount(rowUTS: [1300, 1200, 1100, 900, 800], todayStart: 1000,
                                             countedToday: 99, countedThrough: 0)
        expectEqual(r1.count, 3, "today: 窗口盖住整天 → 数窗口")
        expectEqual(r1.exact, true, "today: 窗口盖住整天 → 精确")
        // ② 窗口盖不住(全是今天的 50 首),但日桶今天同步到 1150:桶 40 + 晚于 1150 的 2 行。
        let r2 = LastfmRecentFeed.todayCount(rowUTS: [1300, 1200, 1100, 1050], todayStart: 1000,
                                             countedToday: 40, countedThrough: 1150)
        expectEqual(r2.count, 42, "today: 日桶 + 同步后新行")
        expectEqual(r2.exact, true, "today: 日桶今天同步过 → 精确")
        // ②' 日桶今天没有条目(nil 当 0)但同步过:同步后的 1 行,不低于窗口里今天的 2 行。
        let r2b = LastfmRecentFeed.todayCount(rowUTS: [1300, 1200], todayStart: 1000,
                                              countedToday: nil, countedThrough: 1200)
        expectEqual(r2b.count, 2, "today: 桶为 nil 当 0,不低于窗口里今天的行数")
        expectEqual(r2b.exact, true, "today: 桶为 nil 但窗口够得着 → 精确")
        // ②'' 日桶同步到 1100 记了 10 首,窗口最旧一行是 1200:1100~1200 之间谁都没数到,
        //      不能当成 10 + 窗口行数的精确值。
        let r2c = LastfmRecentFeed.todayCount(rowUTS: [1400, 1300, 1200], todayStart: 1000,
                                              countedToday: 10, countedThrough: 1100)
        expectEqual(r2c.exact, false, "today: 窗口跟已知计数之间有空档 → 不精确")
        expectEqual(r2c.count, 3, "today: 有空档时只给窗口里的下界")
        // ②''' 最旧一行正好落在 countedThrough 上:没有空档,那一行已经算在已知计数里。
        let r2d = LastfmRecentFeed.todayCount(rowUTS: [1400, 1300, 1200], todayStart: 1000,
                                              countedToday: 10, countedThrough: 1200)
        expectEqual(r2d.count, 12, "today: 边界那一行不重复计")
        expectEqual(r2d.exact, true, "today: 窗口够得着已知计数 → 精确")
        // ③ 两者都不行:窗口全是今天、日桶停在昨天 → 只给下界、不精确。
        let r3 = LastfmRecentFeed.todayCount(rowUTS: [1300, 1200, 1100, 1050], todayStart: 1000,
                                             countedToday: nil, countedThrough: 500)
        expectEqual(r3.count, 4, "today: 退化成下界")
        expectEqual(r3.exact, false, "today: 日桶停在昨天 → 不精确,调用方补一个请求")
        // ④ 空 feed(新账号)+ 今天同步过:0。
        let r4 = LastfmRecentFeed.todayCount(rowUTS: [], todayStart: 1000, countedToday: nil, countedThrough: 1200)
        expectEqual(r4.count, 0, "today: 空窗口")
        expectEqual(r4.exact, true, "today: 空窗口但今天同步过 → 精确 0")
    }

    // MARK: - LastfmPageComposer(按绝对位置拼页)
    //
    // 行用整数模拟(值 = 这条记录的身份),身份闭包直接 String(值)。
    do {
        let ident: (Int) -> String = { String($0) }

        // 起点换算:抓第 3 页时总数 100,现在 103 → 多了 3 条,第 3 页的旧起点 40 现在是 43。
        expectEqual(LastfmPageComposer.firstPosition(page: 3, pageSize: 20, totalAtFetch: 100, totalNow: 103), 43, "拼页: 总数涨 3 → 起点下移 3")
        expectEqual(LastfmPageComposer.firstPosition(page: 1, pageSize: 20, totalAtFetch: 100, totalNow: 100), 0, "拼页: 没涨 → 原位")
        expectEqual(LastfmPageComposer.firstPosition(page: 2, pageSize: 20, totalAtFetch: 100, totalNow: 99), nil, "拼页: 总数变小(删过记录)→ 这份来源作废")

        // 缺哪些位置、该补抓哪几页:feed 盖 0..49,旧第 3 页缓存(总数涨了 20)现在盖 60..79,50..59 谁都没有。
        do {
            let srcs = [LastfmComposerIntSource(firstPosition: 0, rows: Array(0 ..< 50)), LastfmComposerIntSource(firstPosition: 60, rows: Array(60 ..< 80))]
            expectEqual(LastfmPageComposer.missingPositions(lo: 0, hi: 80, sources: srcs), Array(50 ..< 60), "补抓: 新记录把缓存页下推后空出的那段")
            expectEqual(LastfmPageComposer.missingPositions(lo: 0, hi: 50, sources: srcs), [], "补抓: 前面没有空洞")
            expectEqual(LastfmPageComposer.missingPositions(lo: 55, hi: 65, sources: srcs), Array(55 ..< 60), "补抓: 只报区间里的")
            expectEqual(LastfmPageComposer.missingPositions(lo: 10, hi: 10, sources: srcs), [], "补抓: 空区间")
            expectEqual(LastfmPageComposer.missingPositions(lo: 0, hi: 5, sources: [LastfmComposerIntSource(firstPosition: -3, rows: [1, 2, 3, 4, 5])]), [0, 1, 2, 3, 4],
                        "补抓: 起点为负的来源作废,不算覆盖(跟 composeRange 一致)")
            expectEqual(LastfmPageComposer.missingPositions(lo: 0, hi: 4, sources: [LastfmComposerIntSource(firstPosition: 0, rows: [1, 2])]), [2, 3], "补抓: 来源只盖到一半")
            expectEqual(LastfmPageComposer.pagesCovering(positions: Array(50 ..< 60), pageSize: 20), [3], "补抓: 50..59 在第 3 页")
            expectEqual(LastfmPageComposer.pagesCovering(positions: [19, 20, 45, 21], pageSize: 20), [1, 2, 3], "补抓: 跨页、去重、升序")
            expectEqual(LastfmPageComposer.pagesCovering(positions: [5], pageSize: 0), [], "补抓: 页大小非法")
            // 唱片墙的最长连续前缀:到 50 有洞就停;补上 40..59 那页后接到 80;同一条出现两次(错位)停在第二次之前。
            expectEqual(LastfmPageComposer.composePrefix(limit: 80, sources: srcs, identity: ident), Array(0 ..< 50), "唱片墙前缀: 遇洞即停")
            expectEqual(LastfmPageComposer.composePrefix(limit: 80, sources: srcs + [LastfmComposerIntSource(firstPosition: 40, rows: Array(40 ..< 60))],
                                                         identity: ident), Array(0 ..< 80), "唱片墙前缀: 补上的页接得上就一直拼到上限")
            expectEqual(LastfmPageComposer.composePrefix(limit: 30, sources: srcs, identity: ident), Array(0 ..< 30), "唱片墙前缀: 按上限截")
            expectEqual(LastfmPageComposer.composePrefix(limit: 10, sources: [LastfmComposerIntSource(firstPosition: 0, rows: [1, 2]),
                                                                              LastfmComposerIntSource(firstPosition: 2, rows: [2, 3])], identity: ident),
                        [1, 2], "唱片墙前缀: 同一条第二次出现就停,不拼出重复")
            expectEqual(LastfmPageComposer.composePrefix(limit: 10, sources: [LastfmComposerIntSource(firstPosition: -1, rows: [0, 1])], identity: ident),
                        [], "唱片墙前缀: 起点为负的来源作废")
        }

        // feed 给位置 0..49(值 0..49);一个抓取时总数 100、现在 103 的第 3 页缓存(旧位置 40..59
        // 的值 43..62,因为那时的位置 i 对应现在的记录 i+3)。要拼现在的第 3 页 = 位置 40..59。
        let feed = LastfmComposerIntSource(firstPosition: 0, rows: Array(0 ..< 50))
        let cachedP3 = LastfmComposerIntSource(firstPosition: 43, rows: Array(43 ..< 63))
        expectEqual(LastfmPageComposer.compose(page: 3, pageSize: 20, total: 103, sources: [feed, cachedP3], identity: ident),
                    Array(40 ..< 60), "拼页: feed 的 40..49 + 缓存页下移后的 50..59 拼齐")
        // 只有 feed:第 2 页(20..39)拼得齐,第 3 页(40..59)有洞 → nil。
        expectEqual(LastfmPageComposer.compose(page: 2, pageSize: 20, total: 103, sources: [feed], identity: ident),
                    Array(20 ..< 40), "拼页: 只靠 feed 拼第 2 页")
        expectEqual(LastfmPageComposer.compose(page: 3, pageSize: 20, total: 103, sources: [feed], identity: ident),
                    nil, "拼页: 有洞 → nil,交给网络")
        // 最后一页不满 20 行按 total 截。
        let tail = LastfmComposerIntSource(firstPosition: 40, rows: Array(40 ..< 45))
        expectEqual(LastfmPageComposer.compose(page: 3, pageSize: 20, total: 45, sources: [tail], identity: ident),
                    Array(40 ..< 45), "拼页: 最后一页只有 5 行")
        // 超出范围的页 → nil;total 0 → nil。
        expectEqual(LastfmPageComposer.compose(page: 4, pageSize: 20, total: 45, sources: [tail], identity: ident), nil, "拼页: 页码越界")
        expectEqual(LastfmPageComposer.compose(page: 1, pageSize: 20, total: 0, sources: [feed], identity: ident), nil, "拼页: 空账号")
        // 错位检测:总数涨了 3,但其中一条是手机迟到同步**插进 feed 窗口之下**的——比它新的那段
        // 记录真实只下移了 2,缓存页按"下移 3"铺过来就整体偏一格:它的第 8 条(真实记录 49)落到
        // 位置 50,而 feed 的位置 49 已经是记录 49 → 同一条出现两次 → 判错位 → nil。
        let misaligned = LastfmComposerIntSource(firstPosition: 43, rows: Array(42 ..< 62))
        expectEqual(LastfmPageComposer.compose(page: 3, pageSize: 20, total: 103, sources: [feed, misaligned], identity: ident),
                    nil, "拼页: 同一条记录出现两次 → 判错位 → nil")
        // 先到先占:两份来源同一位置不同值时,排前面的赢(调用方按新鲜度排序)。
        let newer = LastfmComposerIntSource(firstPosition: 40, rows: [1000, 1001])
        let older = LastfmComposerIntSource(firstPosition: 40, rows: [2000, 2001] + Array(42 ..< 60))
        expectEqual(LastfmPageComposer.compose(page: 3, pageSize: 20, total: 103, sources: [newer, older], identity: ident)?.prefix(2).map { $0 },
                    [1000, 1001], "拼页: 同一位置以排前面的来源为准")
        // 负起点的来源(理论上不该出现)整份跳过,不崩。
        expectEqual(LastfmPageComposer.compose(page: 1, pageSize: 20, total: 30, sources: [LastfmComposerIntSource(firstPosition: -5, rows: Array(0 ..< 30)), LastfmComposerIntSource(firstPosition: 0, rows: Array(0 ..< 20))], identity: ident),
                    Array(0 ..< 20), "拼页: 负起点来源被跳过")
    }

    // MARK: - ListeningHours(收听时段)
    do {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let fmt = DateFormatter()
        fmt.calendar = cal; fmt.timeZone = cal.timeZone; fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd"
        let key: (Date) -> String = { fmt.string(from: $0) }
        let today = fmt.date(from: "2026-09-27")!.addingTimeInterval(3600 * 18) // 周日 18:00
        func row(_ pairs: [Int: Int]) -> [Int] {
            var r = [Int](repeating: 0, count: ListeningHours.hoursPerDay)
            for (h, n) in pairs { r[h] = n }
            return r
        }
        let hourly: [String: [Int]] = [
            "2026-09-27": row([21: 5]),        // 周日
            "2026-09-21": row([8: 3]),         // 周一
            "2026-08-29": row([10: 1]),        // 周六,近 30 天的第一天
            "2026-08-28": row([23: 4]),        // 周五,刚好在近 30 天外
            "2026-08-01": row([16: 10]),       // 周六
            "2026-07-01": [1, 2, 3],           // 长度不对,整行忽略
        ]
        let month = ListeningHours.summarize(hourly: hourly, span: .month, today: today, calendar: cal, dayKey: key)
        expectEqual(month?.total, 9, "收听时段: 近 30 天含今天、含第 30 天、不含第 31 天")
        expectEqual(month?.peakHour, 21, "收听时段: 近 30 天最常听的钟点")
        expectEqual(month?.weekdays, [3, 0, 0, 0, 0, 1, 5], "收听时段: 星期几周一在前")
        expectEqual(month?.peakWeekday, 6, "收听时段: 近 30 天听得最多是周日")
        expectEqual(month?.quietestHour, 0, "收听时段: 并列最少取最早的钟点")
        let all = ListeningHours.summarize(hourly: hourly, span: .overall, today: today, calendar: cal, dayKey: key)
        expectEqual(all?.total, 23, "收听时段: 全部")
        expectEqual(all?.peakHour, 16, "收听时段: 全部的最常听钟点")
        expectEqual(all?.peakWeekday, 5, "收听时段: 全部里周六最多")
        expectEqual(ListeningHours.summarize(hourly: ["2025-01-01": row([9: 2])], span: .month, today: today,
                                             calendar: cal, dayKey: key) == nil,
                    true, "收听时段: 范围内一次都没有 → nil")
        let tie = ListeningHours.summarize(hourly: ["2026-09-26": row([9: 2, 20: 2])], span: .month, today: today,
                                           calendar: cal, dayKey: key)
        expectEqual(tie?.peakHour, 9, "收听时段: 并列最多取最早的钟点")
    }

    // MARK: - ArtistRegions(歌手来自哪里)
    do {
        let json = """
        {"user":"KhalilChan3","periods":{"1month":{"top_artists":200,"covered":100,"pending":2,"pending_artists":["林宥嘉"],"unresolved":8,"unresolved_artists":["Valorant"],
          "regions":[{"code":"US","plays":40,"artists":["Prince","Michael Jackson","Musiq"]},
                     {"code":"TW","plays":20,"artists":["陶喆"]},{"code":"HK","plays":10,"artists":["方大同"]},
                     {"code":"CN","plays":7,"artists":["丁世光"]},{"code":"JP","plays":5,"artists":["宇多田ヒカル"]},
                     {"code":"KR","plays":4,"artists":["aespa"]},{"code":"GB","plays":3,"artists":["Adele"]},
                     {"code":"CA","plays":3,"artists":["Daniel Caesar"]},{"code":"FR","plays":0,"artists":[]}]},
          "overall":{"covered":5}}}
        """.data(using: .utf8)!
        let parsed = ArtistRegions.parse(json, user: "khalilchan3")
        expectEqual(parsed.keys.sorted(), ["1month", "overall"], "歌手地区: 账号名不分大小写")
        expectEqual(ArtistRegions.parse(json, user: "someone").isEmpty, true, "歌手地区: 别的账号的文件不认")
        expectEqual(ArtistRegions.parse(Data("{}".utf8), user: "x").isEmpty, true, "歌手地区: 没记账号的文件不认")
        expectEqual(parsed["overall"]?.regions.isEmpty, true, "歌手地区: 缺字段按空")
        expectEqual(parsed["1month"]?.topArtists, 200, "歌手地区: 按歌手榜前多少位统计,照引擎写进文件的")
        expectEqual(parsed["overall"]?.topArtists, 0, "歌手地区: 文件里没写位数按 0(卡底那句说明不显示)")
        let rows = ArtistRegions.rows(parsed["1month"]!)
        expectEqual(rows.map(\.kind), [.region("US"), .region("TW"), .region("HK"), .region("CN"), .region("JP"),
                                       .region("KR"), .other, .pending, .unresolved], "歌手地区: 前 6 个地区 + 其他 + 还在查 + 未查到")
        expectEqual(rows[7].artists, ["林宥嘉"], "歌手地区: 还在查列引擎给的名字")
        expectEqual(rows[6].plays, 6, "歌手地区: 其他 = 第 7 名起的合计(次数 0 的不算)")
        expectEqual(rows[6].artists, ["Adele", "Daniel Caesar"], "歌手地区: 其他列各地区第一位")
        expectEqual(rows[8].artists, ["Valorant"], "歌手地区: 未查到列引擎给的名字")
        expectEqual(ArtistRegions.period(for: .year), "12month", "歌手地区: 范围对到 Last.fm 时段名")
        let nullNames = Data(#"{"user":"u","periods":{"1month":{"covered":3,"regions":[{"code":"US","plays":3,"artists":null}]}}}"#.utf8)
        expectEqual(ArtistRegions.parse(nullNames, user: "u")["1month"]?.regions.first?.plays, 3,
                    "歌手地区: 名字列表是 null 时这一行照样读出来")
        expectEqual(ArtistRegions.rows(ArtistRegions.parse(nullNames, user: "u")["1month"]!).map(\.kind), [.region("US")],
                    "歌手地区: 全部查完(没有 pending)就不出「还在查」")
    }

    // MARK: - 目录学噪音副题(共用样例:引擎按同一口径决定收听记到 Last.fm 的哪一条)
    do {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("shared/testdata/catalog-noise-subtitles.json")
        let sample = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let noise = sample["noise"] as? [String] ?? [], notNoise = sample["not_noise"] as? [String] ?? []
        expectEqual(noise.count > 10 && notNoise.count > 10, true, "副题样例: 读到了共用样例")
        expectEqual(noise.filter { !PlayCountVariants.isCatalogNoiseSubtitle($0) }, [], "副题样例: 这些是噪音(剥掉)")
        expectEqual(notNoise.filter { PlayCountVariants.isCatalogNoiseSubtitle($0) }, [], "副题样例: 这些不是噪音(留着)")

        // 影视出处:剥掉之后跟不带出处的写法同一个折叠键;配乐通用叫法、带版本词、没有引号的留着。
        let stripped = sample["film_tail_stripped"] as? [[String]] ?? [], kept = sample["film_tail_kept"] as? [String] ?? []
        expectEqual(stripped.count > 10 && kept.count > 10, true, "影视出处: 读到了共用样例")
        let strip = { (s: String) in PlayCountFold.stripCatalogNoise(PlayCountFold.normalized(s)) }
        expectEqual(stripped.filter { strip($0[0]) != PlayCountFold.normalized($0[1]) }.map { $0[0] }, [], "影视出处: 这些剥掉")
        expectEqual(stripped.filter {
            PlayCountFold.familyKey(artist: "甲", title: $0[0]) != PlayCountFold.familyKey(artist: "甲", title: $0[1])
        }.map { $0[0] }, [], "影视出处: 剥掉后跟不带出处的同一族")
        expectEqual(kept.filter { strip($0) != PlayCountFold.normalized($0) }, [], "影视出处: 这些留着")
        expectEqual(PlayCountFold.familyKey(artist: "甲", title: "Main Theme (From \"Jaws\")")
            == PlayCountFold.familyKey(artist: "甲", title: "Main Theme (From \"Psycho\")"), false, "影视出处: 不同影片的主题曲还是两首")
        expectEqual(PlayCountFold.familyKey(artist: "甲", title: "主題曲 (電影《乙》主題曲)")
            == PlayCountFold.familyKey(artist: "甲", title: "主題曲 (電影《丙》主題曲)"), false, "影视出处: 不同影片的「主題曲」还是两首")
        expectEqual(PlayCountFold.familyKey(artist: "甲", title: "回家之路 I (《乙》電影插曲)")
            == PlayCountFold.familyKey(artist: "甲", title: "回家之路 II (《乙》電影插曲)"), false, "影视出处: 剥掉后只差编号的还是两首")
        expectEqual(PlayCountVariants.siblings(artist: "K", title: "布秧 [電影《地母》主題曲]").first?.title, "布秧",
                    "影视出处: 中文出处猜枚举也查不带出处的写法")
        expectEqual(PlayCountVariants.siblings(artist: "K", title: "Danger Zone (From \"Top Gun\")").map(\.title), ["Danger Zone"],
                    "影视出处: 猜枚举也查不带出处的写法")
        expectEqual(PlayCountVariants.siblings(artist: "K", title: "Main Theme (From \"Jaws\")").map(\.title), [],
                    "影视出处: 主题曲不去查光秃秃的 Main Theme")

        // 方括号里的客串署名跟圆括号一样剥;再版、分级标记在方括号里不剥。
        let credited = sample["bracket_credit_stripped"] as? [[String]] ?? [], bracketKept = sample["bracket_kept"] as? [String] ?? []
        expectEqual(credited.count > 5 && bracketKept.count > 5, true, "方括号客串: 读到了共用样例")
        expectEqual(credited.filter { strip($0[0]) != PlayCountFold.normalized($0[1]) }.map { $0[0] }, [], "方括号客串: 这些剥掉")
        expectEqual(credited.filter {
            PlayCountFold.familyKey(artist: "甲", title: $0[0]) != PlayCountFold.familyKey(artist: "甲", title: $0[1])
        }.map { $0[0] }, [], "方括号客串: 剥掉后跟不带署名的同一族")
        expectEqual((bracketKept + ["Automatic [Explicit]", "Automatic [Remastered 2014]", "Automatic [Bonus Track]"])
            .filter { strip($0) != PlayCountFold.normalized($0) }, [], "方括号客串: 这些留着")
        expectEqual(PlayCountVariants.siblings(artist: "K", title: "Automatic [feat. X]").map(\.title), ["Automatic"],
                    "方括号客串: 猜枚举也查不带署名的写法")
    }

    // MARK: - OnThisDayPlanner / ListeningMilestones(那年今日计划 + 收听足迹)
    do {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let fmt = DateFormatter()
        fmt.calendar = cal; fmt.timeZone = cal.timeZone; fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd"
        let key: (Date) -> String = { fmt.string(from: $0) }
        let today = fmt.date(from: "2026-09-03")!.addingTimeInterval(3600 * 13) // 当天 13:00

        // 计划:去年当天有 → 天窗口;前年当天无、那周有 → 周窗口;3 年前整段都无 → 不发。
        let buckets: [String: Int] = ["2025-09-03": 5, "2024-09-01": 2, "2024-09-06": 7, "2023-08-20": 3]
        let plan = OnThisDayPlanner.plan(today: today, years: 3, dailyCounts: buckets, synced: true, dayKey: key)
        expectEqual(plan.map { "\($0.yearsAgo):\($0.span.rawValue):\($0.expected ?? -1)" },
                    ["1:1:5", "2:7:9"], "那年今日计划: 天有就发天、天空周有就发周、都空不发")
        expectEqual(plan.map { key($0.from) }, ["2025-09-03", "2024-08-31"], "那年今日计划: 周窗口从 -3 天起")
        expectEqual(plan.map { key($0.to) }, ["2025-09-04", "2024-09-07"], "那年今日计划: 窗口终点是开区间的次日 0 点")
        // 日桶没同步过:退回老办法,三年只看当天、都发、expected 未知。
        let blind = OnThisDayPlanner.plan(today: today, years: 3, dailyCounts: [:], synced: false, dayKey: key)
        expectEqual(blind.map { "\($0.yearsAgo):\($0.span.rawValue):\($0.expected == nil)" },
                    ["1:1:true", "2:1:true", "3:1:true"], "那年今日计划: 日桶未同步 → 三年当天全发")
        expectEqual(OnThisDayPlanner.plan(today: today, years: 3, dailyCounts: [:], synced: true, dayKey: key).isEmpty,
                    true, "那年今日计划: 日桶同步过且全空 → 零请求")

        // 足迹:~ 09-02 连续四天,09-03(今天)还没记录 → 当前连续 4;最长 5(08-10~08-14)。
        var days: [String: Int] = [:]
        for d in ["2026-08-10", "2026-08-11", "2026-08-12", "2026-08-13", "2026-08-14"] { days[d] = 10 }
        for d in ["2026-08-30", "2026-08-31", "2026-09-01", "2026-09-02"] { days[d] = 20 }
        days["2026-08-12"] = 209 // 单日最高
        days["2023-01-05"] = 7   // 起点
        days["2023-09-02"] = 40  // 往年同期(1/1~9/3 之内)
        days["2023-12-25"] = 99  // 往年同期之外
        days["2025-11-01"] = 3   // 2025 年有记录但不在同期区间 → 往年同期该跳过 2025 取 2023
        let s = ListeningMilestones.summarize(dailyCounts: days, today: today, calendar: cal, dayKey: key)
        expectEqual(s.firstDay, "2023-01-05", "足迹: 起点是最早一天")
        expectEqual(s.daysSinceFirst, 1338, "足迹: 从起点到今天含两端的天数")
        expectEqual(s.recordedDays, 13, "足迹: 有记录天数 = 非零天数")
        expectEqual(s.peak, .init(day: "2026-08-12", count: 209), "足迹: 单日最高")
        expectEqual(s.currentStreak, 4, "足迹: 今天还没记录时从昨天起算连续")
        expectEqual(s.longestStreak, 5, "足迹: 最长连续")
        expectEqual(s.longestStreakEnd, "2026-08-14", "足迹: 最长连续的最后一天")
        expectEqual(s.yearToDate, 50 + 80 + 209 - 10, "足迹: 今年至今合计")
        expectEqual(s.priorYearSameSpan?.year, 2023, "足迹: 往年同期取最近一个同期有记录的年份(跳过 2025)")
        expectEqual(s.priorYearSameSpan?.count, 47, "足迹: 往年同期只算 1/1~今天月日之内(12-25 不算)")
        // 今天有记录时连续从今天起算。
        var days2 = days; days2["2026-09-03"] = 1
        expectEqual(ListeningMilestones.summarize(dailyCounts: days2, today: today, calendar: cal, dayKey: key).currentStreak,
                    5, "足迹: 今天有记录 → 连续含今天")
        expectEqual(ListeningMilestones.summarize(dailyCounts: [:], today: today, calendar: cal, dayKey: key),
                    .init(firstDay: nil, daysSinceFirst: nil, recordedDays: 0, peak: nil, currentStreak: 0,
                          longestStreak: 0, longestStreakEnd: nil, yearToDate: 0, priorYearSameSpan: nil),
                    "足迹: 空日桶全零")
        // 里程碑步长。
        expectEqual(ListeningMilestones.nextMilestone(total: 24300).target, 25000, "里程碑: 万级按 1000")
        expectEqual(ListeningMilestones.nextMilestone(total: 24300).remaining, 700, "里程碑: 还差")
        expectEqual(ListeningMilestones.nextMilestone(total: 25000).target, 26000, "里程碑: 正好在整点 → 下一个")
        expectEqual(ListeningMilestones.nextMilestone(total: 4321).target, 4500, "里程碑: 千级按 500")
        expectEqual(ListeningMilestones.nextMilestone(total: 42).target, 100, "里程碑: 百以内按 100")
        expectEqual(ListeningMilestones.milestoneProgress(total: 24300), 0.3, "里程碑进度: 万级这一档走了三成")
        expectEqual(ListeningMilestones.milestoneProgress(total: 25000), 0.0, "里程碑进度: 正好在整点 → 新一档从零起")
        expectEqual(ListeningMilestones.milestoneProgress(total: 4250), 0.5, "里程碑进度: 千级按 500 算")
        expectEqual(ListeningMilestones.milestoneProgress(total: 999), 0.99, "里程碑进度: 百级按 100 算")
    }

    // ---- 「那边没有次数」结论的退避重探 ----
    //
    // 陳綺貞《慢歌 3》16:36 落库,五次查 userplaycount 都是 0,过了 15 分钟宽限那一轮把它永久钉进
    // playCountUnavailable、随快照落盘,重启也不重问 —— 而 Last.fm 网页那边已经显示 1 次。
    // 现在"没有"带时间戳:1 h → 6 h → 24 h 封顶,到期重探;拿到正数整套清掉(那部分在
    // LastfmStatsService,这里只钉日程表)。
    do {
        let h = 3600.0
        expectEqual(B.delay(strikes: 1), 1 * h, "次数退避: 第 1 次判没有 → 1 小时后重探")
        expectEqual(B.delay(strikes: 2), 6 * h, "次数退避: 第 2 次 → 6 小时")
        expectEqual(B.delay(strikes: 3), 24 * h, "次数退避: 第 3 次 → 24 小时")
        expectEqual(B.delay(strikes: 9), 24 * h, "次数退避: 之后封顶 24 小时,不再增长")
        expectEqual(B.delay(strikes: 0), 1 * h, "次数退避: 非法的 0 次按第 1 档")
        let t0 = Date(timeIntervalSince1970: 1_788_424_564) // 那条 scrobble 的时刻
        expectEqual(B.isDue(markedAt: t0, strikes: 1, now: t0.addingTimeInterval(59 * 60)), false,
                    "次数退避: 59 分钟还不到期")
        expectEqual(B.isDue(markedAt: t0, strikes: 1, now: t0.addingTimeInterval(60 * 60)), true,
                    "次数退避: 满 1 小时到期(闭区间)")
        expectEqual(B.isDue(markedAt: t0, strikes: 2, now: t0.addingTimeInterval(5 * h)), false,
                    "次数退避: 第 2 次之后 5 小时不到期")
        expectEqual(B.isDue(markedAt: t0, strikes: 2, now: t0.addingTimeInterval(6 * h)), true,
                    "次数退避: 第 2 次之后 6 小时到期")
        expectEqual(B.isDue(markedAt: t0, strikes: 3, now: t0.addingTimeInterval(23 * h)), false,
                    "次数退避: 封顶档 23 小时不到期")
        expectEqual(B.isDue(markedAt: t0, strikes: 7, now: t0.addingTimeInterval(24 * h)), true,
                    "次数退避: 封顶档 24 小时到期")
        expectEqual(B.isDue(markedAt: t0, strikes: 1, now: t0.addingTimeInterval(-10)), false,
                    "次数退避: 时钟倒退(now 早于记录时刻)不算到期")
    }

    // ---- 封面没有的退避 ----
    //
    // getinfo 没给图、Apple Music 目录也对不上的行记下时刻与连续次数,1 天 → 7 天 → 30 天到期才重问,拿到图整条清掉;
    // 随翻页缓存落盘,读盘只补内存里还没有的键(12 章决策 47)。
    do {
        let day = 86_400.0
        expectEqual(L.delay(strikes: 1), 1 * day, "封面退避: 第 1 次判没有 → 1 天后重问")
        expectEqual(L.delay(strikes: 2), 7 * day, "封面退避: 第 2 次 → 7 天")
        expectEqual(L.delay(strikes: 3), 30 * day, "封面退避: 第 3 次 → 30 天")
        expectEqual(L.delay(strikes: 8), 30 * day, "封面退避: 之后封顶 30 天")
        expectEqual(L.delay(strikes: 0), 1 * day, "封面退避: 非法的 0 次按第 1 档")
        let t0 = Date(timeIntervalSince1970: 1_791_180_000)
        var ledger = L()
        expectEqual(ledger.shouldAsk("a|t", now: t0), true, "封面退避: 没判过就问")
        expectEqual(ledger.contains("a|t"), false, "封面退避: 没判过不算判过")
        ledger.mark("a|t", at: t0)
        expectEqual(ledger.contains("a|t"), true, "封面退避: 判过没有")
        expectEqual(ledger.shouldAsk("a|t", now: t0.addingTimeInterval(day - 1)), false, "封面退避: 不到 1 天不问")
        expectEqual(ledger.shouldAsk("a|t", now: t0.addingTimeInterval(day)), true, "封面退避: 满 1 天到期(闭区间)")
        expectEqual(ledger.shouldAsk("a|t", now: t0.addingTimeInterval(-2 * day)), false, "封面退避: 时钟倒退不算到期")
        ledger.mark("a|t", at: t0.addingTimeInterval(day))
        expectEqual(ledger.strikes["a|t"], 2, "封面退避: 再判一次没有,连续次数 +1")
        expectEqual(ledger.shouldAsk("a|t", now: t0.addingTimeInterval(7 * day)), false, "封面退避: 第 2 次之后 6 天不问")
        expectEqual(ledger.shouldAsk("a|t", now: t0.addingTimeInterval(8 * day)), true, "封面退避: 第 2 次之后 7 天到期")
        ledger.mark("b|t", at: t0)
        let saved = ledger.persisted(scope: ["a|t"])
        expectEqual(saved.markedAt, ["a|t": t0.addingTimeInterval(day).timeIntervalSince1970], "封面退避: 落盘只留范围里的键")
        expectEqual(saved.strikes, ["a|t": 2], "封面退避: 落盘带上连续次数")
        ledger.clear("a|t")
        expectEqual(ledger.contains("a|t") || ledger.strikes["a|t"] != nil, false, "封面退避: 拿到图整条清掉")
        var restored = L()
        restored.mark("b|t", at: t0.addingTimeInterval(5))
        restored.restore(markedAt: ["a|t": t0.timeIntervalSince1970, "b|t": t0.timeIntervalSince1970, "c|t": t0.timeIntervalSince1970],
                         strikes: ["a|t": 2, "b|t": 3])
        expectEqual(restored.strikes["a|t"], 2, "封面退避: 读盘恢复连续次数")
        expectEqual(restored.markedAt["b|t"], t0.addingTimeInterval(5), "封面退避: 内存里已有的键以内存为准")
        expectEqual(restored.strikes["b|t"], 1, "封面退避: 内存里已有的键次数也不动")
        expectEqual(restored.strikes["c|t"], 1, "封面退避: 盘上没记次数的按 1 次算")
        restored.restore(markedAt: nil, strikes: nil)
        expectEqual(restored.markedAt.count, 3, "封面退避: 老文件没有这两张表,什么都不动")
    }

    // ---- 封面结论随翻页缓存落盘(契约) ----
    // 主快照只带第一页的封面;翻页缓存里第 2~10 页缺图的行不带这一份,每次启动都要重发 getinfo、重查目录。
    do {
        let src = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/Settings/LastfmStatsService.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(src.isEmpty, false, "封面落盘(契约): 读到源码")
        let restoreAt = src.range(of: "        restoreRecentPageCovers(from: snap)\n")?.lowerBound
        let ruleGuardAt = src.range(of: "guard snap.playCountRule == Self.playCountRuleVersion else { return }")?.lowerBound
        expectEqual(restoreAt != nil && ruleGuardAt != nil && restoreAt! < ruleGuardAt!, true,
                    "封面落盘(契约): 读盘时封面结论排在次数判据版本那道闸前面")
        for (needle, label) in [
            ("coverUnavailable.restore(markedAt: snap.coverUnavailableAt, strikes: snap.coverUnavailableStrikes)", "读盘恢复 getinfo 那级的没有"),
            ("if snap.catalogCoverRule == Self.catalogCoverRuleVersion {\n            catalogCoverUnavailable.restore(markedAt: snap.catalogCoverUnavailableAt, strikes: snap.catalogCoverUnavailableStrikes)",
             "读盘恢复目录那级的没有(判据版本对得上才恢复)"),
            ("recentTrackCovers: recentTrackCovers.filter { scopedKeys.contains($0.key) },", "落盘带 getinfo 取到的图"),
            ("recentAlbumCovers: recentAlbumCovers.filter { scopedAlbumKeys.contains($0.key) },", "落盘带同专辑共用的图"),
            ("catalogCovers: catalogCovers.filter { scopedKeys.contains($0.key) },", "落盘带目录取到的图"),
            ("coverUnavailableAt: noCover.markedAt, coverUnavailableStrikes: noCover.strikes,", "落盘带 getinfo 那级的没有"),
            ("catalogCoverUnavailableAt: noCatalogCover.markedAt, catalogCoverUnavailableStrikes: noCatalogCover.strikes,\n                catalogCoverRule: Self.catalogCoverRuleVersion)", "落盘带目录那级的没有和判据版本"),
            ("let needsCover = !hasCover && coverUnavailable.shouldAsk(key, now: now)", "判过没有的等到期再发 getinfo"),
            ("catalogCoverUnavailable.shouldAsk(key, now: now),", "判过没有的等到期再查目录"),
            ("for k in noCover { coverUnavailable.mark(k, at: markedAt) }", "getinfo 没给图记一次没有"),
            ("for k in covers.keys { coverUnavailable.clear(k) }", "getinfo 给了图清掉没有"),
            ("for k in missed { catalogCoverUnavailable.mark(k, at: markedAt) }", "目录对不上记一次没有"),
            ("if !found.isEmpty || !missed.isEmpty { scheduleRecentPageCacheSave() }", "目录有结论就落盘"),
            ("if !counts.isEmpty || !noCount.isEmpty || !covers.isEmpty || !albumCovers.isEmpty || !noCover.isEmpty {", "getinfo 有封面结论就落盘"),
        ] {
            expectEqual(sourceBytes(src, contain: needle), true, "封面落盘(契约): \(label)")
        }
        // 日志那行次数、封面各数各的分母(只为补封面的行不算进次数的分母)。
        expectEqual(sourceBytes(src, contain: #"counts, \(coversFound, privacy: .public)/\(wantedCovers.count, privacy: .public) covers"#), true,
                    "次数解析日志(契约): 封面单独一个分母")
        expectEqual(sourceBytes(src, contain: #"resolved \(counts.count, privacy: .public)/\(wantedCounts.count, privacy: .public) counts"#), true,
                    "次数解析日志(契约): 次数的分母只数问次数的行")
    }

    // ---- 次数记账三态:字段缺失 ≠ 那边是 0 ----
    //
    // `userplaycount` **字段缺失**(Last.fm 的按用户计数是另一次后端查询,高并发下会静默
    // 缺字段)不等于"那边回答 0 次"——混为一谈会把一次抖动写成定论、随快照落盘,而进了
    // 「那边没有」名单的行连 `···` 占位都不画,看起来就是"这行天生没有次数"。
    do {
        func c(_ ok: Bool, _ n: Int?, _ old: Bool) -> O {
            O.classify(requestSucceeded: ok, reportedCount: n, rowIsOldEnough: old)
        }
        // ① 本次修复的那一条:请求成功、行也够老,但响应没带 userplaycount → 不许记定论
        expectEqual(c(true, nil, true), .unanswered,
                    "次数三态: 成功返回但没带 userplaycount → 没答上来,不记进「那边没有」")
        // ② 那边真的回答 0,且行够老 → 这才是定论
        expectEqual(c(true, 0, true), .definitivelyNone,
                    "次数三态: 够老的行拿到 0 → 那边确实没有")
        // ③ 已知坑:刚 scrobble 完的 0 是"还没并账",不是答案(playCountZeroGraceSecs)
        expectEqual(c(true, 0, false), .unanswered,
                    "次数三态: 行还太新,0 不算数(Last.fm 还没并账)")
        // ④ 正数照常记,新老都一样
        expectEqual(c(true, 18, true), .counted(18), "次数三态: 拿到正数就记(够老的行)")
        expectEqual(c(true, 1, false), .counted(1), "次数三态: 拿到正数就记(刚 scrobble 的行也算)")
        // ⑤ 请求本身失败(超时/限流)一律没答上来 —— 带回来的数无论是什么都不该被采信
        expectEqual(c(false, nil, true), .unanswered, "次数三态: 请求失败 → 没答上来")
        expectEqual(c(false, 0, true), .unanswered, "次数三态: 请求失败时的 0 不算定论")
        expectEqual(c(false, 5, true), .unanswered, "次数三态: 请求失败时的正数也不采信")
        // ⑥ error 6 那条路:调用方传 reportedCount: 0 —— "压根没这个实体"跟"0 次"是同一个答案,
        //    必须仍是定论,否则本机那 7 首有声书章节会每轮重问、永不收敛(的原始动机)
        expectEqual(c(true, 0, true), .definitivelyNone,
                    "次数三态: error 6(按 0 传入)仍是定论,不能退化成每轮重问")
    }

    // ---- 「第 N 次听」合并明细:为什么并进来 + 跨写法合并/编号 ----
    //
    // 弹框上半段每种写法旁边挂的原因标签,由 PlayCountFoldExplainer 沿 PlayCountFold 的真实折叠
    // 步骤逐级比对得出 —— 标签跟规则对不上会比没有标签更误导,所以每一档各钉一条真实分裂形态
    // (全部取自 12 章 §7 记录过的实测案例)。
    do {
        func r(_ a: (String, String), _ b: (String, String)) -> [PlayCountFoldReason] {
            PlayCountFoldExplainer.reasons(base: (artist: a.0, title: a.1), variant: (artist: b.0, title: b.1))
        }
        expectEqual(r(("Prince", "Call My Name"), ("Prince", "Call My Name")), [],
                    "合并原因: 写法完全一致 → 空")
        expectEqual(r(("Prince", "Call My Name"), ("Prince", "Call my name")), [.caseOrSpacing],
                    "合并原因: 只差大小写 → 大小写/空格")
        expectEqual(r(("Prince", "Call My Name"), ("Prince", "CallMyName")), [.caseOrSpacing],
                    "合并原因: 只差空格 → 大小写/空格")
        expectEqual(r(("Gareth.T", "千人操"), ("Gareth.T", "\u{2060}千人操")), [.caseOrSpacing],
                    "合并原因: 只差看不见的格式字符 → 大小写/空格")
        expectEqual(r(("丁世光", "一口(The Day You Left Me)"), ("丁世光", "一口（The Day You Left Me）")), [.fullwidth],
                    "合并原因: 全角括号 → 全角/半角(丁世光《一口》实测)")
        expectEqual(r(("盧廣仲", "我不是农人"), ("盧廣仲", "我不是農人")), [.hanScript],
                    "合并原因: 繁简 → 繁简(《我不是农人》11/3 实测)")
        expectEqual(r(("方大同", "为你写的歌"), ("方大同", "為妳寫的歌")), [.hanScript],
                    "合并原因: 繁简加异体字 → 繁简")
        expectEqual(r(("宇多田ヒカル", "Automatic"), ("宇多田ヒカル", "Automatic (Remastered 2014)")), [.catalogNoise],
                    "合并原因: Remaster 副题 → 目录学噪音")
        expectEqual(r(("王力宏", "蓋世英雄"), ("王力宏", "盖世英雄 (feat. 欧阳靖 & 李岩)")), [.catalogNoise],
                    "合并原因: 繁简 + feat 副题 → 报**更深**的那一档(目录学噪音),不是两个都报")
        expectEqual(r(("方大同", "沙滩 (钢琴版)"), ("方大同", "沙滩 - 钢琴版")), [.versionSuffix],
                    "合并原因: 同一个版本尾缀、分隔符不同 → 版本尾缀写法")
        // 裸 `Live` 刻意**不**归一(两种分隔符实测指向两场不同的演唱会,见 ambiguousConcertMarkers),
        // 所以这两种写法压根不是一族、明细里不会同时出现;真要问也只能是 other —— 钉住这个取舍,
        // 免得哪天有人为了让标签"好看"把它归进版本尾缀那一档。
        expectEqual(r(("方大同", "流沙 (Live)"), ("方大同", "流沙 - Live")), [.other],
                    "合并原因: 裸 Live 的两种分隔符不是一族 → other")
        expectEqual(r(("陳綺貞", "月食"), ("陳綺貞", "月食 The Weeping Woman")), [.bilingualTitle],
                    "合并原因: 双语拼接名 → 双语歌名(《月食》30/6 实测)")
        expectEqual(r(("Daniel Caesar", "Toronto 2014"), ("Daniel Caesar & Mustafa", "Toronto 2014")), [.artistCredit],
                    "合并原因: 合唱署名归首位 → 合唱署名")
        PlayCountFold.setLocalArtistAliases(["davidtao": "陶喆"])
        expectEqual(r(("陶喆", "普通朋友"), ("David Tao", "普通朋友")), [.artistAlias],
                    "合并原因: 罗马字歌手(本机推断的歌手别名表)→ 歌手别名")
        PlayCountFold.setLocalArtistAliases([:])
        expectEqual(r(("陶喆", "普通朋友"), ("David Tao", "普通朋友")), [.other],
                    "合并原因: 没有别名表时 David Tao 与 陶喆 对不上任何一档 → other")
        PlayCountFold.setLocalTitleAliases(["方大同": ["lovelovelove": "爱爱爱"]])
        expectEqual(r(("方大同", "爱爱爱"), ("方大同", "Love Love Love")), [.titleAlias],
                    "合并原因: 歌名别名表(本机推断)→ 歌名别名")
        PlayCountFold.setLocalTitleAliases([:])
        expectEqual(r(("周杰倫", "園遊會"), ("周杰伦 & 派伟俊", "园游会")), [.artistCredit, .hanScript],
                    "合并原因: 歌手、歌名各差一档 → 两条,歌手在前")
        expectEqual(r(("Prince", "Call My Name"), ("Prince", "Kiss")), [.other],
                    "合并原因: 压根不是一族的(规则演进留的缝)→ 报 other,不藏")
    }
    do {
        func at(_ e: Double) -> Date { Date(timeIntervalSince1970: e) }
        func v(_ artist: String, _ title: String, total: Int, isSelf: Bool = false,
               _ times: [Double], failed: Bool = false) -> PlayCountBreakdownMath.VariantInput {
            .init(artist: artist, title: title, total: total, isSelf: isSelf,
                  reasons: isSelf ? [] : [.hanScript],
                  plays: times.map { (date: at($0), album: nil) }, failed: failed)
        }

        // 两种写法各自拉完:合计 = 各自之和,编号从合计往下、按时间倒序
        let two = PlayCountBreakdownMath.build([
            v("周杰倫", "园游会", total: 3, isSelf: true, [3000, 2000, 1000]),
            v("周杰倫", "園遊會", total: 2, [2500, 500]),
        ])
        expectEqual(two.total, 5, "合并明细: 两种写法合计 3 + 2")
        expectEqual(two.plays.map { $0.date.timeIntervalSince1970 }, [3000, 2500, 2000, 1000, 500],
                    "合并明细: 合并后按时间倒序,不管输入顺序")
        expectEqual(two.plays.map(\.variantIndex), [0, 1, 0, 0, 1], "合并明细: 每条记得自己属于哪种写法")
        expectEqual(two.ordinals, [5, 4, 3, 2, 1], "合并明细: 全部拉完时每行都编号")
        expectEqual(two.ordinalCutoff, nil, "合并明细: 全部拉完 → 没有编号截止")
        expectEqual(two.canLoadOlder, false, "合并明细: 全部拉完 → 不给「加载更早的」")
        expectEqual(two.variants.map(\.reasons), [[], [.hanScript]], "合并明细: 本尊无原因,孪生带原因")

        // 跨写法同一时刻**不去重**:卢广仲《Boring》实测 `卢广仲` 13 条 +
        // `Crowd Lu` 5 条里 4 对同一分钟——是同一次收听被两台设备各 scrobble 一次,Last.fm 上 18 条都真实
        // 计数,行上的 18 也是这么加的;去重会制造假的"两边不一致"。同一写法内部同一时刻的多条用 dup 区分。
        let dup = PlayCountBreakdownMath.build([
            v("卢广仲", "Boring", total: 3, isSelf: true, [3000, 2000, 2000]),
            v("Crowd Lu", "Boring", total: 3, [3000, 2000, 100]),
        ])
        expectEqual(dup.total, 6, "合并明细: 合计 = 各写法 total 之和,同秒的双端重复照数")
        expectEqual(dup.plays.count, 6, "合并明细: 列表原样列出全部 6 条")
        expectEqual(dup.plays.map(\.variantIndex), [0, 1, 0, 0, 1, 1],
                    "合并明细: 同秒两条并排(本尊在前),色点各归各的写法")
        expectEqual(Set(dup.plays.map(\.id)).count, 6, "合并明细: 同刻多条靠 dup 序号区分身份")
        expectEqual(dup.ordinals, [6, 5, 4, 3, 2, 1], "合并明细: 编号连续,跟 Last.fm 的计数一致")

        // 有写法没拉完:比它已拉到的最旧一条更早的位置不编号(中间可能藏着它没拉到的收听)
        let partial = PlayCountBreakdownMath.build([
            v("A", "x", total: 300, isSelf: true, [5000, 3000]),   // 没拉完,最旧已拉 3000
            v("A", "X", total: 2, [4000, 1000]),                    // 拉完了
        ])
        expectEqual(partial.ordinalCutoff, at(3000), "合并明细: 截止 = 没拉完那种写法已拉到的最旧一条")
        expectEqual(partial.total, 302, "合并明细: 合计仍按各写法 total 算")
        expectEqual(partial.ordinals, [302, 301, 300, nil], "合并明细: 截止之后的行照常编号,之前的留空")
        expectEqual(partial.canLoadOlder, true, "合并明细: 有没拉完的 → 给「加载更早的」")
        // 两种都没拉完 → 取较晚的那个截止
        let both = PlayCountBreakdownMath.build([
            v("A", "x", total: 300, isSelf: true, [5000, 3000]),
            v("A", "X", total: 300, [4000, 3500]),
        ])
        expectEqual(both.ordinalCutoff, at(3500), "合并明细: 多种都没拉完 → 截止取最晚的")

        // 某写法取数失败:留在清单里、合计不算它、整体不编号(宁可不编号,不编错)
        let failed = PlayCountBreakdownMath.build([
            v("A", "x", total: 2, isSelf: true, [2000, 1000]),
            v("A", "X", total: 0, [], failed: true),
        ])
        expectEqual(failed.hasFailure, true, "合并明细: 失败的写法保留在清单里")
        expectEqual(failed.total, 2, "合并明细: 合计不含失败的写法")
        expectEqual(failed.ordinals, [nil, nil], "合并明细: 有写法失败 → 全部不编号")
        expectEqual(failed.canLoadOlder, false, "合并明细: 失败的写法不算「还能加载」")
        expectEqual(failed.variants[1].exhausted, false, "合并明细: 失败的写法永远不算拉完")

        // total 为 0 的本尊(用户点的那行 Last.fm 说没有):空明细、不崩
        let empty = PlayCountBreakdownMath.build([v("A", "x", total: 0, isSelf: true, [])])
        expectEqual(empty.total, 0, "合并明细: 本尊 0 次 → 合计 0")
        expectEqual(empty.ordinals, [], "合并明细: 没有条目就没有编号")
    }

    // ---- 第三层歌名别名:从本机 enrich 缓存推「英文歌名 → 中文歌名」 ----
    //
    // 用户点开方大同《Oasis》的合并明细问「能不能把中文对应的歌名也合并进来」。本机缓存里
    // `Khalil Fong|Oasis|梦想家 The Dreamer` 与 `方大同|那沙漠里的水|梦想家 The Dreamer` 各自独立解析,
    // 都落到网易云 id 2635125902、时长 161 s —— 这比 Last.fm 整秒 duration 撞相等硬得多。
    do {
        func e(_ artist: String, _ title: String, netease: String? = nil, qq: String? = nil, dur: Double? = nil) -> EnrichTitleAliases.Entry {
            .init(artist: artist, title: title, neteaseURL: netease, qqMusicURL: qq, durationSecs: dur)
        }
        let ne = "https://music.163.com/song?id=2635125902"

        expectEqual(EnrichTitleAliases.songIDs(neteaseURL: ne, qqMusicURL: nil), ["netease:2635125902"], "本机别名: 网易云 id 解析")
        expectEqual(EnrichTitleAliases.songIDs(neteaseURL: "https://music.163.com/#/song?id=42&x=1", qqMusicURL: nil), ["netease:42"],
                    "本机别名: 带 # 路由的网易云地址也认")
        expectEqual(EnrichTitleAliases.songIDs(neteaseURL: nil, qqMusicURL: "https://y.qq.com/n/ryqq/songDetail/002lChJY23SXj7"), ["qq:002lChJY23SXj7"],
                    "本机别名: QQ songDetail 的 mid")
        expectEqual(EnrichTitleAliases.songIDs(neteaseURL: nil, qqMusicURL: "https://y.qq.com/n/ryqq/search?w=Khalil+Fong+Oasis"), [],
                    "本机别名: QQ 搜索页地址不是身份")
        expectEqual(EnrichTitleAliases.songIDs(neteaseURL: "https://open.spotify.com/search/x", qqMusicURL: nil), [],
                    "本机别名: 别的平台的地址不认")

        // 本案:两条不同写法(连歌手写法都不同:Khalil Fong 是罗马字别名)落到同一个网易云 id。
        // 歌手别名同样没有手写表 —— 这里先灌一份本机推断结果(推断本身在下一组测)。
        PlayCountFold.setLocalArtistAliases(["khalilfong": "方大同"])
        defer { PlayCountFold.setLocalArtistAliases([:]) }
        let oasis = EnrichTitleAliases.derive([
            e("Khalil Fong", "Oasis", netease: ne, dur: 161.000022),
            e("方大同", "那沙漠里的水", netease: ne, dur: 161),
            e("方大同", "那沙漠里的水", netease: ne, dur: 161), // 另一张专辑名的同一条,不影响
        ])
        expectEqual(oasis, ["方大同": ["oasis": "那沙漠里的水"]], "本机别名: Oasis → 那沙漠里的水(歌手键折到中文本名)")
        // 灌进 PlayCountFold 之后,两种写法成一族;原因标签两端各一条
        PlayCountFold.setLocalTitleAliases(oasis)
        expectEqual(PlayCountFold.familyKey(artist: "Khalil Fong", title: "Oasis"),
                    PlayCountFold.familyKey(artist: "方大同", title: "那沙漠里的水"),
                    "本机别名: 灌入后 familyKey 相等 → 查次数按一族合并")
        expectEqual(PlayCountFoldExplainer.reasons(base: (artist: "Khalil Fong", title: "Oasis"),
                                                   variant: (artist: "方大同", title: "那沙漠里的水")),
                    [.artistAlias, .titleAlias], "本机别名: 明细里的原因标签 = 歌手别名 + 歌名别名")
        PlayCountFold.setLocalTitleAliases([:])
        expectEqual(PlayCountFold.familyKey(artist: "Khalil Fong", title: "Oasis")
                    == PlayCountFold.familyKey(artist: "方大同", title: "那沙漠里的水"), false,
                    "本机别名: 清空后不再同族(别让这条测试的状态漏给别的断言)")

        // 闸 1:同一个 id 被匹配给两首不同的中文歌 → 整组不采纳
        expectEqual(EnrichTitleAliases.derive([
            e("方大同", "Oasis", netease: ne), e("方大同", "那沙漠里的水", netease: ne), e("方大同", "梦想家", netease: ne),
        ]), [:], "本机别名: 中文侧不唯一 → 不采纳")
        // 闸 2:两侧都有时长且差太多 → 不采纳;一侧缺时长 → 只凭 id 采纳
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Oasis", netease: ne, dur: 161), e("方大同", "那沙漠里的水", netease: ne, dur: 240)]), [:],
                    "本机别名: 时长差 79 s → 不采纳")
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Oasis", netease: ne, dur: 161), e("方大同", "那沙漠里的水", netease: ne, dur: 163)]),
                    ["方大同": ["oasis": "那沙漠里的水"]], "本机别名: 时长差 2 s 在容差内")
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Oasis", netease: ne), e("方大同", "那沙漠里的水", netease: ne, dur: 161)]),
                    ["方大同": ["oasis": "那沙漠里的水"]], "本机别名: 一侧没时长 → 只凭 id")
        // 闸 3:同一个英文键从两个 id 组推出不同的中文名 → 两条都撤
        expectEqual(EnrichTitleAliases.derive([
            e("方大同", "Oasis", netease: ne), e("方大同", "那沙漠里的水", netease: ne),
            e("方大同", "Oasis", qq: "https://y.qq.com/n/ryqq/songDetail/AAA"), e("方大同", "绿洲", qq: "https://y.qq.com/n/ryqq/songDetail/AAA"),
        ]), [:], "本机别名: 同一英文键指向两个不同中文名 → 撤")
        // 「是不是中文名」按主标题判:副题里的一个「版」字 / 一个客串人名不算
        expectEqual(EnrichTitleAliases.isHanTitled("Ten Reasons (Live版)"), false, "本机别名: 副题里的「版」不算中文名")
        expectEqual(EnrichTitleAliases.isHanTitled("All for Joy (feat. 关诗敏)"), false, "本机别名: 客串署名里的汉字不算中文名")
        expectEqual(EnrichTitleAliases.isHanTitled("一口(The Day You Left Me)"), true, "本机别名: 主标题是中文、副题英文 → 中文名")
        expectEqual(EnrichTitleAliases.isHanTitled("刻在我心底的名字 (Your Name Engraved Herein) - 電影<刻在你心底的名字>主題曲"), true,
                    "本机别名: 两层副题剥完主标题是中文 → 中文名")
        expectEqual(EnrichTitleAliases.isHanTitled("Ru Guo Ai"), false, "本机别名: 拼音是英文侧")
        // 实测抓到的两个坑(用真实缓存预演):
        let qqA = "https://y.qq.com/n/ryqq/songDetail/003CDIpG2rBZbT"
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Ten Reasons", qq: qqA), e("方大同", "Ten Reasons (Live版)", qq: qqA)]), [:],
                    "本机别名: 录音室版与 Live 版落到同一个 QQ mid 不构成别名(歌词源分不清版本)")
        expectEqual(EnrichTitleAliases.derive([e("陶喆", "All for Joy", netease: "https://music.163.com/song?id=26425115"),
                              e("陶喆", "All for Joy (feat. 关诗敏)", netease: "https://music.163.com/song?id=26425115")]), [:],
                    "本机别名: 折叠键本来就相等 → 不产出空转别名")
        expectEqual(EnrichTitleAliases.derive([e("陶喆", "I Like It (Ballad Version)", netease: "https://music.163.com/song?id=150540"),
                              e("陶喆", "What Is Love", netease: "https://music.163.com/song?id=150540"),
                              e("陶喆", "我喜欢(Ballad Version)", netease: "https://music.163.com/song?id=150540")]), [:],
                    "本机别名: 英文侧两个不同歌名落到同一 id → 至少一条配错,整组不采纳")
        // 只认英文 → 中文:同 id 下全是中文写法(繁简)不产出别名——那本来就由折叠键管
        expectEqual(EnrichTitleAliases.derive([e("方大同", "小小虫", netease: ne), e("方大同", "小小蟲", netease: ne)]), [:],
                    "本机别名: 中文↔中文不产出(折叠键已经管了)")
        // 中文侧的繁简两种写法折到同一键 → 仍算唯一,照常产出(实测 Playful 与 玩乐/玩樂)
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Playful", netease: ne), e("方大同", "玩乐", netease: ne), e("方大同", "玩樂", netease: ne)]),
                    ["方大同": ["playful": "玩乐"]], "本机别名: 中文侧繁简两写法算一种,取字典序最小的原始写法")
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Oasis", netease: ne), e("方大同", "Oasis (Live)", netease: ne)]), [:],
                    "本机别名: 没有中文侧 → 不产出")
        // 不同歌手名下同一个 id 互不干扰;歌手写法经合唱归首位 + 罗马字折中文后才分桶
        expectEqual(EnrichTitleAliases.derive([e("陶喆", "Oasis", netease: ne), e("方大同", "那沙漠里的水", netease: ne)]), [:],
                    "本机别名: 不同歌手不成组")
        expectEqual(EnrichTitleAliases.derive([e("Khalil Fong & 王力宏", "Oasis", netease: ne), e("方大同", "那沙漠里的水", netease: ne)]),
                    ["方大同": ["oasis": "那沙漠里的水"]], "本机别名: 合唱首位 + 罗马字别名之后同一桶")

        // ISRC(这条录音的国际标准录音编码)跟平台歌曲 id 一样进 E1:英文写法那条没有网易云 / QQ 的 id,ISRC 跟中文写法相同
        func r(_ artist: String, _ title: String, isrcs: [String], dur: Double? = nil, apple: String? = nil) -> EnrichTitleAliases.Entry {
            .init(artist: artist, title: title, neteaseURL: nil, qqMusicURL: nil, durationSecs: dur, appleMusicURL: apple, isrcs: isrcs)
        }
        expectEqual(EnrichTitleAliases.recordingIDs(r("方大同", "听", isrcs: ["hka351501001", "HK-A35-15-01001", "ZZZZZ9999999", "bad"])),
                    ["isrc:HKA351501001"], "本机别名: ISRC 归一(大写、去连字符)、去重,占位符样式和格式不对的不认")
        expectEqual(EnrichTitleAliases.recordingIDs(.init(artist: "方大同", title: "听", neteaseURL: "https://music.163.com/song?id=431855964",
                                         qqMusicURL: nil, durationSecs: nil, isrcs: ["HKA351501001"])),
                    ["netease:431855964", "isrc:HKA351501001"], "本机别名: 平台歌曲 id 在前,ISRC 接在后面")
        expectEqual(EnrichTitleAliases.derive([r("Khalil Fong", "Listen", isrcs: ["HKA351501001"], dur: 281),
                              r("方大同", "听", isrcs: ["HKA351501001"], dur: 281.093)]),
                    ["方大同": ["listen": "听"]], "本机别名: 同一个 ISRC → 英文名并进中文名")
        expectEqual(EnrichTitleAliases.derive([r("Khalil Fong", "Oasis", isrcs: ["HKC382400008"], dur: 161),
                              r("方大同", "那沙漠里的水", isrcs: ["QNSM12400583", "HKC382400008"], dur: 161)]),
                    ["方大同": ["oasis": "那沙漠里的水"]], "本机别名: 一份录音两个 ISRC,有一个对上就认")
        expectEqual(EnrichTitleAliases.derive([r("方大同", "I Want You Back", isrcs: ["HKI491267110"], dur: 259.613),
                              r("方大同", "爱立刻", isrcs: ["HKI491267103"], dur: 259.640)]), [:],
                    "本机别名: ISRC 不同不连(时长只差 0.03 秒的两首歌)")
        expectEqual(EnrichTitleAliases.derive([r("方大同", "Listen", isrcs: ["HKA351501001"], dur: 281),
                              r("方大同", "听", isrcs: ["HKA351501001"], dur: 290)]), [:],
                    "本机别名: ISRC 相同但两边播放器时长差 9 秒 → 不采纳(闸 2)")
        // 否决:同一张 Apple 专辑里歌曲 id 不同的两种写法一定是两首,ISRC 撞上(脏数据)也不连
        let badMode = "https://music.apple.com/jp/album/bad-mode/1604335159?i="
        expectEqual(EnrichTitleAliases.derive([r("宇多田ヒカル", "Find Love", isrcs: ["JPU902200007"], dur: 277.855, apple: badMode + "1604335301"),
                              r("宇多田ヒカル", "キレイな人", isrcs: ["JPU902200007"], dur: 277.860, apple: badMode + "1604335308")]), [:],
                    "本机别名: 同一张专辑里歌曲 id 不同 → 不连,哪怕 ISRC 相同")
        expectEqual(EnrichTitleAliases.derive([r("方大同", "How It Feels", isrcs: ["HKI490867102"], dur: 223,
                                apple: "https://music.apple.com/us/album/wonderland/272875165?i=272875201"),
                              r("方大同", "够不够", isrcs: ["HKI490867102"], dur: 223.159,
                                apple: "https://music.apple.com/cn/album/x/272875165?i=272875201")]),
                    ["方大同": ["howitfeels": "够不够"]], "本机别名: 同一个 Apple 歌曲 id(商店语言不同、标题不同)不否决")
        expectEqual(EnrichTitleAliases.appleSongID("https://music.apple.com/cn/album/%E5%90%AC/1587171414?i=1587171823&uo=4"), "1587171823",
                    "本机别名: Apple 单曲链接里的歌曲 id")
        expectEqual(EnrichTitleAliases.appleSongID("https://music.apple.com/cn/album/x/1587171414"), nil, "本机别名: 专辑链接没有歌曲 id")
        expectEqual(EnrichTitleAliases.appleSongID("https://example.com/album/x/1?i=2"), nil, "本机别名: 别的站的链接不认")
        // 歌手别名推断不用 ISRC:合唱的歌两位歌手共用一个,拿它推歌手别名会把两个人并成一个
        expectEqual(LocalArtistAliases.derive(caches: .init(), entries: [
            r("薛凯琪", "四人游", isrcs: ["HKI490667205"]), r("方大同", "四人游", isrcs: ["HKI490667205"]),
            r("薛凯琪", "合唱二", isrcs: ["HKI490000017"]), r("方大同", "合唱二", isrcs: ["HKI490000017"]),
        ])["薛凯琪"], nil, "歌手别名: 共用 ISRC 不算证据")
    }

    // ---- 歌名别名 E2:时长 + 歌词都对得上(下午,取代手写表 titleAliasesByArtist 的最后一步) ----
    //
    // 旧静态表那 7 条(Black Hole / Small Insects / Black & White / Write A Song For You / Twenty Three /
    // Love Love Love / Nanyin)的英文条目在本机缓存里**都没有**平台 id(早期解析没落链接),E1 够不着;
    // 它们两侧都有播放器时长(毫秒级吻合)和歌词。把它们当回归样本:去掉手工表之后必须还能推出来。
    do {
        // 同一份歌词的两种来源形态:一份简体 LRC 带署名行,一份繁体、行切分不同、带逐字标签
        let lrcHans = """
        [ti:黑洞里]
        [ar:方大同]
        [00:00.50]作词 : 方大同
        [00:01.00]作曲 : 方大同
        [00:12.10]我在黑洞里 找不到出口
        [00:18.30]你说的话 像光一样穿过
        [00:24.00]黑洞里没有时间 只有你的声音
        [00:31.20]我一直往前走 走不到尽头
        [00:38.00]黑洞里没有时间 只有你的声音
        """
        let lrcHant = """
        [00:12.10]<0,300>我<300,300>在<600,300>黑洞裡
        [00:14.00]找不到出口
        [00:18.30]你說的話 像光一樣穿過
        [00:24.00]黑洞裡沒有時間
        [00:26.00]只有你的聲音
        [00:31.20]我一直往前走 走不到盡頭
        [00:38.00]黑洞裡沒有時間 只有你的聲音
        """
        let other = """
        [00:10.00]今天天气很好 我们去公园散步
        [00:15.00]阳光洒在草地上 微风吹过树梢
        [00:20.00]你笑着说这就是幸福 简单而美好
        [00:25.00]我们手牵着手 走过每一个路口
        """
        expectEqual(EnrichTitleAliases.lyricsBody(lrcHans).hasPrefix("我在黑洞里找不到出口"), true, "E2: 正文剥掉头标签/时间戳/署名行")
        expectEqual(EnrichTitleAliases.lyricsSimilarity(EnrichTitleAliases.lyricsBody(lrcHans), EnrichTitleAliases.lyricsBody(lrcHant)) >= EnrichTitleAliases.lyricsSimilarityMin, true,
                    "E2: 繁简 + 行切分不同 + 逐字标签 → 相似度仍过线")
        expectEqual(EnrichTitleAliases.lyricsSimilarity(EnrichTitleAliases.lyricsBody(lrcHans), EnrichTitleAliases.lyricsBody(other)) < 0.2, true,
                    "E2: 两首不同的歌相似度很低")

        func e(_ artist: String, _ title: String, dur: Double?, resolved: Double? = nil, lyrics: String?) -> EnrichTitleAliases.Entry {
            .init(artist: artist, title: title, neteaseURL: nil, qqMusicURL: nil, durationSecs: dur,
                  resolvedDurationSecs: resolved, lyrics: lyrics)
        }
        // 本案形态:Black Hole 213.586666 / 黑洞里 213.586,两边歌词是同一首(一简一繁)
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Black Hole", dur: 213.586666, lyrics: lrcHans),
                              e("方大同", "黑洞里", dur: 213.586, lyrics: lrcHant),
                              e("方大同", "黑洞裡", dur: 213.586, lyrics: lrcHant)]),
                    ["方大同": ["blackhole": "黑洞裡"]], "E2: 时长毫秒级吻合 + 歌词同一首 → 推出(繁简两条中文写法算一种,原始写法取字典序最小的「裡」)")
        // 歌手写法不同时要靠歌手别名表分到同一桶:表为空就分不到一起,推不出来(这是对的——没有证据说
        // Khalil Fong 就是方大同);灌了表就能推
        expectEqual(EnrichTitleAliases.derive([e("Khalil Fong", "Black Hole", dur: 213.586666, lyrics: lrcHans),
                              e("方大同", "黑洞里", dur: 213.586, lyrics: lrcHant)]), [:],
                    "E2: 歌手别名表为空时 Khalil Fong 与 方大同 不在一桶,不推")
        expectEqual(EnrichTitleAliases.derive([e("Khalil Fong", "Black Hole", dur: 213.586666, lyrics: lrcHans),
                              e("方大同", "黑洞里", dur: 213.586, lyrics: lrcHant)],
                             artistKey: { LocalArtistAliases.canonicalArtistKey($0, table: ["khalilfong": "方大同"]) }),
                    ["方大同": ["blackhole": "黑洞里"]], "E2: 传入刚推出的歌手表 → 同桶,推出")
        // 整秒精度的一侧:224 vs 224.499 仍在 0.6 s 容差内(Twenty Three 与 才二十三 实测)
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Twenty Three", dur: 224, lyrics: lrcHans),
                              e("方大同", "才二十三", dur: 224.498992919922, lyrics: lrcHant)]),
                    ["方大同": ["twentythree": "才二十三"]], "E2: 一侧整秒精度,差 0.5 s 仍采纳")
        // 三个条件缺一不可
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Black Hole", dur: 213.586, lyrics: lrcHans),
                              e("方大同", "黑洞里", dur: 215, lyrics: lrcHant)]), [:],
                    "E2: 时长差 1.4 s → 不采纳(歌词再像也不行)")
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Black Hole", dur: 213.586, lyrics: lrcHans),
                              e("方大同", "公园", dur: 213.586, lyrics: other)]), [:],
                    "E2: 时长相等但歌词是两首歌 → 不采纳")
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Black Hole", dur: nil, lyrics: lrcHans),
                              e("方大同", "黑洞里", dur: 213.586, lyrics: lrcHant)]), [:],
                    "E2: 一侧没有时长 → 不采纳(E2 必须两侧都有)")
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Black Hole", dur: 213.586, lyrics: nil),
                              e("方大同", "黑洞里", dur: 213.586, lyrics: lrcHant)]), [:],
                    "E2: 一侧没有歌词 → 不采纳")
        // 歌词可信闸:Weather Report 61 s 过场曲配上了 271 s 那首的词 → 这条的歌词不可信,不参与
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Weather Report", dur: 61.08, resolved: 271.5, lyrics: lrcHans),
                              e("方大同", "天气先生", dur: 61.08, lyrics: lrcHant)]), [:],
                    "E2: 播放器时长与所配歌词时长差 210 s → 歌词不可信,不采纳")
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Black Hole", dur: 213.586, resolved: 214, lyrics: lrcHans),
                              e("方大同", "黑洞里", dur: 213.586, resolved: 213, lyrics: lrcHant)]),
                    ["方大同": ["blackhole": "黑洞里"]], "E2: 所配歌词时长接近 → 可信,照常采纳")
        // 中文候选带版本尾缀的不要:别把英文录音室版并进中文 Live 版
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Black Hole", dur: 213.586, lyrics: lrcHans),
                              e("方大同", "黑洞里 (Live)", dur: 213.586, lyrics: lrcHant)]), [:],
                    "E2: 中文候选带 (Live) 尾缀 → 不采纳")
        // 精度分档:两侧都是毫秒级小数时差 0.3 s 就不算接近(配错词的两首歌时长天然接近,实测差 1 s 那档是错配高发区)
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Black Hole", dur: 213.586, lyrics: lrcHans),
                              e("方大同", "黑洞里", dur: 213.9, lyrics: lrcHant)]), [:],
                    "E2: 两侧都是毫秒级、差 0.3 s → 不采纳(同一份录音差不到 0.01 s)")
        // 同脚本只连"等长且恰好一个字不同":你/祢 这种折叠键折不掉的字形差异成一类,英文名 + 两个中文写法三种写法并到一起;
        // 代表 = 含汉字 → 本机条目多 → 字典序
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Write A Song For You", dur: 197.273696, lyrics: lrcHans),
                              e("方大同", "为你写的歌", dur: 197.273, lyrics: lrcHant),
                              e("方大同", "为祢写的歌", dur: 197.274002, lyrics: lrcHant),
                              e("方大同", "为祢写的歌", dur: 197.274002, lyrics: lrcHant)]),
                    ["方大同": ["writeasongforyou": "为祢写的歌", "为你写的歌": "为祢写的歌"]],
                    "E2: 英文名 + 你/祢 两种中文写法成一类,代表取条目最多的中文写法")
        // 你/妳 折叠键已经折成一个,不用再连,英文名直接指向这一个
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Write A Song For You", dur: 197.273696, lyrics: lrcHans),
                              e("方大同", "为你写的歌", dur: 197.273, lyrics: lrcHant),
                              e("方大同", "为妳写的歌", dur: 197.274002, lyrics: lrcHant)]),
                    ["方大同": ["writeasongforyou": "为你写的歌"]],
                    "E2: 你/妳 是同一个折叠键,只留英文名那一条")
        expectEqual(EnrichTitleAliases.derive([e("方大同", "阿拉斯加海湾", dur: 200.5, lyrics: lrcHans),
                              e("方大同", "阿拉斯加海湾伴奏", dur: 200.5, lyrics: lrcHans)]), [:],
                    "E2: 同脚本、不是单字差异(多出「伴奏」)→ 不连,哪怕时长歌词全一样")
        // 英文歌词的相似度必须按词切:两首不同的英文歌字母二元组大面积重合,词元三元组几乎不重合
        let eng1 = """
        [00:10.00]It's close to midnight and something evil's lurking in the dark
        [00:15.00]Under the moonlight you see a sight that almost stops your heart
        [00:20.00]You try to scream but terror takes the sound before you make it
        [00:25.00]You start to freeze as horror looks you right between the eyes
        """
        let eng2 = """
        [00:10.00]Tell me will you keep the faith when the night is long and the road is rough
        [00:15.00]Hold on to the dream and never let it go although the world may say enough
        [00:20.00]Keep the faith and you will find the light that leads you home again
        [00:25.00]Every step you take is one step closer to the day you win
        """
        expectEqual(EnrichTitleAliases.lyricsSimilarity(EnrichTitleAliases.lyricsBody(eng1), EnrichTitleAliases.lyricsBody(eng2)) < 0.1, true,
                    "E2: 两首不同的英文歌按词元三元组比 → 几乎不重合")
        expectEqual(EnrichTitleAliases.derive([e("Michael Jackson", "Thriller", dur: 357.75, lyrics: eng1),
                              e("Michael Jackson", "驚悚", dur: 357.75, lyrics: eng2)]), [:],
                    "E2: 时长相同但歌词是两首歌 → 不采纳(实测 Keep the Faith / Thriller 都是 5:57)")
        // 正文只在真要比对时才剥:没有可比写法对的条目一份都不剥,混进不相干的条目结果不变
        var stripped = 0
        let countingBody: (String) -> String = { stripped += 1; return EnrichTitleAliases.lyricsBody($0) }
        let lonely = (0..<40).map { e("歌手\($0)", "Song \($0)", dur: 200 + Double($0), lyrics: lrcHans) }
        expectEqual(EnrichTitleAliases.derive(lonely, lyricsBody: countingBody), [:], "E2: 每个歌手只有一种写法 → 不推")
        expectEqual(stripped, 0, "E2: 没有可比的写法对 → 一份正文都不剥")
        stripped = 0
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Black Hole", dur: 213.586666, lyrics: lrcHans),
                              e("方大同", "黑洞里", dur: 213.586, lyrics: lrcHant),
                              e("方大同", "公园", dur: 300, lyrics: other)] + lonely, lyricsBody: countingBody),
                    ["方大同": ["blackhole": "黑洞里"]], "E2: 混进不相干的条目,结果不变")
        expectEqual(stripped, 2, "E2: 只剥进入比对的那两条(时长对不上的「公园」、别的歌手都不剥)")
        expectEqual(EnrichTitleAliases.derive([e("方大同", "Black Hole", dur: 213.586, lyrics: "[00:01.00]作曲 : 方大同\n[00:02.00]啦啦"),
                              e("方大同", "黑洞里", dur: 213.586, lyrics: lrcHant)]), [:],
                    "E2: 一侧正文剥完不够长 → 不采纳")
        // 正文不够长的那条不进分类:半角「ｱｲ」不算中文名、折叠后却跟全角「アイ」同一个键,两者共用并查集里的一个点。
        // 不剔掉的话,正文太短的「アイ」会被并进「ｱｲ ↔ 爱」那一类、按字典序当上代表
        expectEqual(EnrichTitleAliases.derive([e("某歌手", "ｱｲ", dur: 213.586, lyrics: lrcHans),
                              e("某歌手", "爱", dur: 213.586, lyrics: lrcHant),
                              e("某歌手", "アイ", dur: 213.586, lyrics: "[00:01.00]啦啦")]),
                    ["某歌手": ["アイ": "爱"]], "E2: 跟别人共用折叠键、正文不够长的写法不参与选代表")
        // 对唱声部标记跟显示同一套剥法(LyricDuet.plan):行首的 `v1：` 剥掉,独占一行的 `合：` 整行不算
        expectEqual(EnrichTitleAliases.lyricsBody("[00:01.00]v1：我在黑洞里 找不到出口\n[00:02.00]合：\n[00:03.00]v2：你说的话 像光一样穿过"),
                    EnrichTitleAliases.lyricsBody("[00:01.00]我在黑洞里 找不到出口\n[00:03.00]你说的话 像光一样穿过"),
                    "E2: 正文剥掉对唱声部标记,独占一行的标记整行不算")
        // 一份比另一份多出整段:念白每句后面夹一行中文译文。Jaccard 被多出来的那段拉低,较短一份几乎全被另一份包含
        let plain = """
        [00:10.00]窗外的雨下了一整夜没有停
        [00:15.00]我把旧照片一张一张翻出来看
        [00:20.00]那年夏天我们骑车穿过整座城
        [00:25.00]你在后座唱着跑调的老情歌
        [00:30.00]路灯把影子拉得很长很长
        [00:35.00]我说等秋天来了就去看海
        [00:40.00]Every road we took was leading somewhere
        [00:45.00]Every song we sang is still in the air
        [00:50.00]Hold the memory close and never let it fade
        [00:55.00]Some day we will dance in the summer rain
        """
        let interleaved = """
        [00:10.00]窗外的雨下了一整夜没有停
        [00:15.00]我把旧照片一张一张翻出来看
        [00:20.00]那年夏天我们骑车穿过整座城
        [00:25.00]你在后座唱着跑调的老情歌
        [00:30.00]路灯把影子拉得很长很长
        [00:35.00]我说等秋天来了就去看海
        [00:40.00]Every road we took was leading somewhere
        [00:45.00]我们走过的每一条路最后都通往某个没去过的地方
        [00:45.00]Every song we sang is still in the air
        [00:50.00]我们唱过的每一首歌到现在都还轻轻飘在空气里
        [00:50.00]Hold the memory close and never let it fade
        [00:55.00]把这段回忆紧紧抱在怀里永远不要让它褪色
        [00:55.00]Some day we will dance in the summer rain
        [01:00.00]总有一天我们会在夏天的大雨里一起跳舞到天亮
        """
        expectEqual(EnrichTitleAliases.lyricsSimilarity(EnrichTitleAliases.lyricsBody(plain), EnrichTitleAliases.lyricsBody(interleaved)) < EnrichTitleAliases.lyricsSimilarityMin, true,
                    "E2: 夹了逐句译文的那份 Jaccard 过不了线")
        expectEqual(EnrichTitleAliases.lyricsMatch(EnrichTitleAliases.lyricsBody(plain), EnrichTitleAliases.lyricsBody(interleaved)), true,
                    "E2: 较短一份的三元组八成以上出现在另一份里 → 对得上")
        expectEqual(EnrichTitleAliases.derive([e("某歌手", "Summer Rain", dur: 281, lyrics: interleaved),
                              e("某歌手", "夏雨", dur: 281.093, lyrics: plain)]),
                    ["某歌手": ["summerrain": "夏雨"]], "E2: 一份夹了逐句译文 → 按包含度推出")
        // 包含度这条路的两道闸:较短一份不同的三元组太少(满篇重复)不认;只共用开头一段,不到八成不认
        let hook = "[00:01.00]" + Array(repeating: "oh", count: 30).joined(separator: " ")
        expectEqual(EnrichTitleAliases.derive([e("某歌手", "Oh", dur: 200.5, lyrics: hook),
                              e("某歌手", "哦", dur: 200.5, lyrics: plain + "\n[01:00.00]oh oh oh oh oh oh")]), [:],
                    "E2: 满篇重复的短正文被另一份包含 → 不采纳")
        let sharesOpening = """
        [00:10.00]窗外的雨下了一整夜没有停
        [00:15.00]我把旧照片一张一张翻出来看
        [00:20.00]那年夏天我们骑车穿过整座城
        [00:25.00]你在后座唱着跑调的老情歌
        [00:30.00]清晨的站台只剩下我一个人
        [00:35.00]列车开走以后风吹乱了头发
        [00:40.00]Morning light is breaking over the station
        [00:45.00]Every train is leaving with a different destination
        [00:50.00]I keep the ticket folded in my pocket
        [00:55.00]Waiting for the day you finally come back home
        """
        expectEqual(EnrichTitleAliases.derive([e("某歌手", "Station", dur: 200.5, lyrics: sharesOpening),
                              e("某歌手", "夏雨", dur: 200.5, lyrics: plain)]), [:],
                    "E2: 只共用开头一段 → 包含度不到八成,不采纳")
        // 否决同样管 E2:同一张 Apple 专辑里歌曲 id 不同的两条,时长、歌词全对得上也不连
        let orangeMoon = "https://music.apple.com/cn/album/x/313404785?i="
        expectEqual(EnrichTitleAliases.derive([.init(artist: "方大同", title: "Black Hole", neteaseURL: nil, qqMusicURL: nil, durationSecs: 213.586666,
                                    lyrics: lrcHans, appleMusicURL: orangeMoon + "313404859"),
                              .init(artist: "方大同", title: "黑洞里", neteaseURL: nil, qqMusicURL: nil, durationSecs: 213.586,
                                    lyrics: lrcHant, appleMusicURL: orangeMoon + "313404860")]), [:],
                    "E2: 同一张 Apple 专辑里歌曲 id 不同 → 不连")
        expectEqual(EnrichTitleAliases.derive([.init(artist: "方大同", title: "Black Hole", neteaseURL: nil, qqMusicURL: nil, durationSecs: 213.586666,
                                    lyrics: lrcHans, appleMusicURL: orangeMoon + "313404859"),
                              .init(artist: "方大同", title: "黑洞里", neteaseURL: nil, qqMusicURL: nil, durationSecs: 213.586,
                                    lyrics: lrcHant, appleMusicURL: orangeMoon + "313404859")]), ["方大同": ["blackhole": "黑洞里"]],
                    "E2: 同一个 Apple 歌曲 id 不否决")
    }

    // ---- 歌手写法归并的通用推断(LocalArtistAliases，取代手写表 romanizedArtistAliases) ----
    do {
        func e(_ artist: String, _ title: String, netease: String) -> EnrichTitleAliases.Entry {
            .init(artist: artist, title: title, neteaseURL: "https://music.163.com/song?id=" + netease, qqMusicURL: nil, durationSecs: nil)
        }
        // MusicBrainz 三份缓存各给一条,方向不限:alias-cache 原始→中文;identity zh;primary 中文→[英文别名]
        let mb = LA.MusicBrainzCaches(
            aliasCache: ["Crowd Lu": "卢广仲"],
            identityZh: ["Soft Lipa": "蛋堡"],
            primaryAliases: ["周杰伦": ["Jay Chou", "Zhou Jie Lun"], "Will Pan": ["潘瑋柏", "Wilber Pan"]])
        let t = LA.derive(caches: mb, entries: [])
        expectEqual(t["crowdlu"], "卢广仲", "歌手别名: alias-cache 原始标签 → 中文")
        expectEqual(t["softlipa"], "蛋堡", "歌手别名: identity 缓存的 zh")
        expectEqual(t["jaychou"], "周杰伦", "歌手别名: primary 缓存(中文键 → 英文别名)反向也能推")
        expectEqual(t["zhoujielun"], "周杰伦", "歌手别名: 同一块里的每个别名都指向代表")
        expectEqual(t["willpan"], "潘瑋柏", "歌手别名: primary 缓存(英文键 → 中文别名)代表选含汉字那个")
        expectEqual(t["wilberpan"], "潘瑋柏", "歌手别名: 英文键的其它英文别名也指向中文代表")
        expectEqual(t["卢广仲"], nil, "歌手别名: 代表自己不入表")
        expectEqual(t["michaeljackson"], nil, "歌手别名: 没有证据的歌手不入表")

        // 共享的歌:≥ 2 首才算,一首不算(合唱撞一首)
        let two = LA.derive(caches: .init(), entries: [
            e("David Tao", "Regular friends", netease: "150623"), e("陶喆", "普通朋友", netease: "150623"),
            e("David Tao", "Let's Fall in Love", netease: "150560"), e("陶喆", "讨厌红楼梦", netease: "150560"),
            e("方大同", "特别的人", netease: "9001"), e("王诗安", "特别的人 (合唱)", netease: "9001"),
        ])
        expectEqual(two["davidtao"], "陶喆", "歌手别名: 两种写法共享 2 首 → 同一人,代表取含汉字的")
        expectEqual(two["王诗安"], nil, "歌手别名: 只共享 1 首不算")
        expectEqual(two["方大同"], nil, "歌手别名: 只共享 1 首不算(另一侧)")
        func both(_ artist: String, _ title: String, netease: String?, qq: String?) -> EnrichTitleAliases.Entry {
            .init(artist: artist, title: title, neteaseURL: netease.map { "https://music.163.com/song?id=" + $0 },
                  qqMusicURL: qq.map { "https://y.qq.com/n/ryqq/songDetail/" + $0 }, durationSecs: nil)
        }
        // 按首数:同一条目上的网易云 id、QQ id 是同一首
        expectEqual(LA.derive(caches: .init(), entries: [
            both("方大同", "特别的人", netease: "9001", qq: "001AbCdEfGhIjK"),
            both("王诗安", "特别的人 (合唱)", netease: "9001", qq: "001AbCdEfGhIjK"),
        ]), [:], "歌手别名: 一首歌的网易云、QQ 两个 id 只算一首,不够线")
        expectEqual(LA.derive(caches: .init(), entries: [
            both("HUSH, 孙盛希", "一分之二", netease: "1500379461", qq: "002eQ1Mj162MWs"),
            both("孙盛希 & HUSH", "一分之二", netease: "1500379461", qq: "002eQ1Mj162MWs"),
        ]), [:], "歌手别名: 一首合唱两种署名顺序共用两个平台 id,不并")
        let crossed = LA.derive(caches: .init(), entries: [
            both("David Tao", "Regular friends", netease: "150623", qq: nil), both("陶喆", "普通朋友", netease: "150623", qq: nil),
            both("David Tao", "Let's Fall in Love", netease: "150560", qq: "004Kd9xR0bH2Lm"),
            both("陶喆", "讨厌红楼梦", netease: "150561", qq: "004Kd9xR0bH2Lm"),
        ])
        expectEqual(crossed["davidtao"], "陶喆", "歌手别名: 两首各在一个平台上共享也够线,另一个平台的 id 对不上不碍事")
        // 两人合作的歌不算共享:合唱串里两个名字都有,或者歌名里写着另一位
        expectEqual(LA.derive(caches: .init(), entries: [
            both("方大同 & 王诗安", "All Night", netease: "431853949", qq: nil), both("王诗安", "All Night", netease: "431853949", qq: nil),
            both("王诗安/方大同", "一步成诗", netease: "2013726584", qq: nil), both("方大同", "一步成诗", netease: "2013726584", qq: nil),
        ]), [:], "歌手别名: 合唱串里两个名字都署了的歌不算共享,两首合唱不并")
        expectEqual(LA.derive(caches: .init(), entries: [
            both("方大同", "All Night (feat. 王诗安)", netease: "431853949", qq: nil), both("王诗安", "All Night", netease: "431853949", qq: nil),
            both("方大同", "一步成诗 (方大同 Presents 王诗安)", netease: "2013726584", qq: nil),
            both("王诗安", "一步成诗", netease: "2013726584", qq: nil),
        ]), [:], "歌手别名: 歌名里写着另一位的歌也算合作,不算共享")
        let bilingual = LA.derive(caches: .init(), entries: [
            both("JJ Lin", "江南", netease: "11", qq: nil), both("林俊杰", "江南", netease: "11", qq: nil),
            both("JJ Lin 林俊杰", "江南", netease: "11", qq: nil),
            both("JJ Lin", "曹操", netease: "12", qq: nil), both("林俊杰", "曹操", netease: "12", qq: nil),
        ])
        expectEqual(bilingual["jjlin"], "林俊杰", "歌手别名: 单人写法里两个名字都有(英文名 + 中文名)不算合作")
        // 一种写法包含另一种时共享一首就够
        let aka = LA.derive(caches: .init(), entries: [
            both("张韶涵 (Angela Chang)", "隐形的翅膀", netease: "21", qq: "002AbCdEfGhIjK"),
            both("张韶涵", "隐形的翅膀", netease: "21", qq: "002AbCdEfGhIjK"), both("张韶涵", "欧若拉", netease: "22", qq: nil),
            both("Gary 曹格", "背叛", netease: "23", qq: nil), both("曹格", "背叛", netease: "23", qq: nil),
            both("曹格", "Superman", netease: "24", qq: nil), both("Ga", "Other", netease: "35", qq: nil),
        ])
        expectEqual(aka["张韶涵(angelachang)"], "张韶涵", "歌手别名: 一种写法包含另一种(名字后面跟英文名)时共享一首就够")
        expectEqual(aka["gary曹格"], "曹格", "歌手别名: 被包含的在后面(英文名 + 中文名)也算,前面那段只跟够长的写法比")
        let sameBlock = LA.derive(caches: .init(aliasCache: ["Jolin": "蔡依林"]), entries: [
            both("Jolin 蔡依林", "日不落", netease: "33", qq: nil), both("蔡依林", "日不落", netease: "33", qq: nil),
            both("蔡依林", "舞娘", netease: "34", qq: nil),
        ])
        expectEqual(sameBlock["jolin蔡依林"], "蔡依林", "歌手别名: 被包含的前面那段是同一块里的写法时照连")
        expectEqual(LA.derive(caches: .init(), entries: [
            both("张韶涵 (Angela Chang)", "隐形的翅膀", netease: "21", qq: nil), both("张韶涵", "欧若拉", netease: "22", qq: nil),
        ]), [:], "歌手别名: 只是包含、一首都没共享的不并")
        expectEqual(LA.derive(caches: .init(), entries: [
            both("王", "歌", netease: "25", qq: nil), both("王力宏", "歌", netease: "25", qq: nil),
            both("Ja", "Song", netease: "26", qq: nil), both("Ja Rule", "Song", netease: "26", qq: nil),
        ]), [:], "歌手别名: 被包含的太短(一个汉字、不足三个字母)不算包含")
        // 没拆开的合唱串:归到开头那位,不把后面那位连进来
        expectEqual(LA.derive(caches: .init(), entries: [
            both("DAOKO×米津玄師", "打上花火", netease: "27", qq: nil), both("米津玄師", "打上花火", netease: "27", qq: nil),
            both("Daoko", "ShibuyaK", netease: "28", qq: nil),
        ]), [:], "歌手别名: 被包含的不在开头、前面那段是另一位的写法时不连")
        let unsplit = LA.derive(caches: .init(), entries: [
            both("ROSÉ x Bruno Mars", "APT.", netease: "29", qq: nil), both("ROSÉ", "APT.", netease: "29", qq: nil),
            both("Bruno Mars", "APT.", netease: "29", qq: nil), both("ROSÉ", "Gone", netease: "30", qq: nil),
        ])
        expectEqual(unsplit["roséxbrunomars"], "ROSÉ", "歌手别名: 没拆开的合唱串归到开头那位")
        expectEqual(unsplit["brunomars"], nil, "歌手别名: 没拆开的合唱串不把两位歌手连成一块")
        expectEqual(LA.derive(caches: .init(), entries: [
            both("Abc", "One", netease: "31", qq: nil), both("Abcd Ef", "One", netease: "31", qq: nil),
            both("Abcd", "Two", netease: "32", qq: nil), both("Abcd Ef", "Two", netease: "32", qq: nil),
        ]), [:], "歌手别名: 包含着的两种写法分属两块时一个都不连")
        // 代表的选择:都含汉字时取本机曲目数最多的写法;繁简同键不需要别名
        let rep = LA.derive(caches: .init(aliasCache: ["Crowd Lu": "卢广仲"]), entries: [
            e("盧廣仲", "a", netease: "1"), e("盧廣仲", "b", netease: "2"), e("盧廣仲", "c", netease: "3"),
            e("卢广仲", "d", netease: "4"), e("Crowd Lu", "e", netease: "5"),
        ])
        expectEqual(rep["crowdlu"], "盧廣仲", "歌手别名: 代表取本机曲目最多的汉字写法(繁体 3 首 > 简体 1 首)")
        expectEqual(rep["卢广仲"], nil, "歌手别名: 繁简本来就同一个键,不需要别名")
        // MusicBrainz 缓存里的合唱串 / 带逗号的乐队名不当边的端点:归首位会切出碎片(`Earth, Wind & Fire`
        // → `Earth`),拿碎片连边就是乱连(实测推出 earth → アース)
        let duet = LA.derive(caches: .init(aliasCache: ["Khalil Fong & Fiona Sit": "方大同",
                                                       "Earth, Wind & Fire": "アース、ウインド&ファイアー"]), entries: [])
        expectEqual(duet["khalilfong"], nil, "歌手别名: 缓存里的合唱串不当边(首位歌手另有 primary/共现证据)")
        expectEqual(duet["earth"], nil, "歌手别名: 带逗号的乐队名不当边,不产出 earth 这种碎片映射")
        // 短别名不用
        let short = LA.derive(caches: .init(primaryAliases: ["周杰伦": ["K", "Jay"]]), entries: [])
        expectEqual(short["k"], nil, "歌手别名: 1 字符别名不用")
        expectEqual(short["jay"], "周杰伦", "歌手别名: 3 字符别名(去空格后)刚够,整串匹配")
        // canonicalArtistKey(table:) 跟 PlayCountFold 那把尺子一致
        PlayCountFold.setLocalArtistAliases(two)
        expectEqual(LA.canonicalArtistKey("David Tao & 蔡健雅", table: two), PlayCountFold.canonicalArtistKey("David Tao & 蔡健雅"),
                    "歌手别名: 传表版与全局版的 canonicalArtistKey 一致")
        PlayCountFold.setLocalArtistAliases([:])
    }

    // ---- 热力图截断判据(LastfmHeatmapTruncation)----
    //
    // 判截断就会清空按天计数、重跑一百多页的首次全量:误判的代价是白扫一遍,漏判是热力图一直只剩最近几天。
    do {
        expectEqual(LastfmHeatmapTruncation.looksTruncated(dailyTotal: 3_124, reportedTotal: 24_327, rescanAttempted: false), true,
                    "热力图截断: 实测那次(3,124 vs 24,327)判截断")
        expectEqual(LastfmHeatmapTruncation.looksTruncated(dailyTotal: 24_300, reportedTotal: 24_327, rescanAttempted: false), false,
                    "热力图截断: 只差几十条是正常的")
        expectEqual(LastfmHeatmapTruncation.looksTruncated(dailyTotal: 70, reportedTotal: 100, rescanAttempted: false), false,
                    "热力图截断: 正好七成不算截断")
        expectEqual(LastfmHeatmapTruncation.looksTruncated(dailyTotal: 69, reportedTotal: 100, rescanAttempted: false), true,
                    "热力图截断: 不到七成算截断")
        expectEqual(LastfmHeatmapTruncation.looksTruncated(dailyTotal: 0, reportedTotal: 100, rescanAttempted: false), true,
                    "热力图截断: 一条都没有算截断")
        expectEqual(LastfmHeatmapTruncation.looksTruncated(dailyTotal: 0, reportedTotal: nil, rescanAttempted: false), false,
                    "热力图截断: 总数还没取到不判")
        expectEqual(LastfmHeatmapTruncation.looksTruncated(dailyTotal: 0, reportedTotal: 0, rescanAttempted: false), false,
                    "热力图截断: 总数为 0 不判")
        expectEqual(LastfmHeatmapTruncation.looksTruncated(dailyTotal: 3_124, reportedTotal: 24_327, rescanAttempted: true), false,
                    "热力图截断: 这次启动已经重扫过一轮就不再判(免得每 15 分钟重扫一遍)")
    }

    // ---- 本机别名表的重算节流(契约) ----
    // 每次缓存版本推进都整份重算的话,补搜 / 全量扫库期间一个核心断断续续满载(每首约 13 秒推进一次,
    // 一次重算几秒 CPU)。缓存变化那条路必须经节流入口,不能直接调 refreshLocalAliases。
    do {
        let src = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/Settings/LastfmStatsService.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(src.contains("if localAliasesFollowCache { scheduleLocalAliasRefreshAfterCacheChange() }"), true,
                    "别名节流: 缓存变化走节流入口")
        expectEqual(src.contains("if titleFormsLoaded { refreshLocalAliases(rebuildFamilies: true) }")
                    || src.contains("if localAliasesFollowCache { refreshLocalAliases("), false,
                    "别名节流: 没有绕过节流直接重算的缓存变化路径")
    }

    // ---- 右键链接只在统计区在屏上时算(契约) ----
    // 整份建链接索引要几百毫秒主线程,而本机缓存播放中几秒就变一次;设置是 Settings {} 场景、关窗不卸载视图,
    // 不拦的话关着窗也每变一次缓存重建一次。
    do {
        let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let service = (try? String(contentsOf: base.appendingPathComponent("lyrimuse/Settings/LastfmStatsService.swift"),
                                   encoding: .utf8)) ?? ""
        let section = (try? String(contentsOf: base.appendingPathComponent("lyrimuse/LastfmStatsSection.swift"),
                                   encoding: .utf8)) ?? ""
        expectEqual(sourceHas(service, "private func refreshChartAppLinks() {\n        guard chartAppLinksOnScreen else { return }"),
                    true, "右键链接: 统计区不在屏上时不算")
        expectEqual(section.contains(".onChange(of: windowVisible) { _, visible in stats.setChartAppLinksOnScreen(visible) }"),
                    true, "右键链接: 设置窗口看不看得见报给服务")
        expectEqual(section.contains(".onDisappear { stats.setChartAppLinksOnScreen(false) }"), true,
                    "右键链接: 统计区卸载时报不在屏上")
        // 链接索引三万条约 20 MB,只有统计区用;不在屏上时放掉,内存紧张让出缓存时一起清(15 章决策 112)。
        let onScreen = sourceBody("func setChartAppLinksOnScreen(", in: service)
        let reader = (try? String(contentsOf: base.appendingPathComponent("LyrimuseCore/Local/EnrichCacheReader.swift"),
                                  encoding: .utf8)) ?? ""
        let dropped = sourceBody("private static func dropDecoded()", in: reader)
        expectEqual(sourceHas(onScreen, "} else {") && sourceHas(onScreen, "EnrichCacheReader.releaseChartLinkIndex()")
                    && sourceHas(sourceBody("public static func releaseChartLinkIndex()", in: reader), "cachedChartLinkIndex = nil"),
                    true, "右键链接: 统计区不在屏上时放掉链接索引")
        expectEqual(sourceHas(dropped, "cachedChartLinkIndex = nil"), true, "右键链接: 内存紧张让出缓存时链接索引一起清")
        expectEqual(section.contains("if let mid = links?.qqSongMID, Self.isInstalled(.qqMusic) {")
                        && section.contains("|| (links.qqSongMID != nil && Self.isInstalled(.qqMusic))"), true,
                    "右键链接: QQ 音乐那项只在装了 QQ 音乐时出,有它的行才挂菜单")
        expectEqual(section.contains(#"NetworkAuditLog.record(service: "qq", operation: "song.detail""#), true,
                    "右键链接: 查 QQ 数字歌曲 ID 记对外请求日志")
        expectEqual(sourceHas(section, "await launchQQMusicIfNeeded()\n            ExternalOpener.open(url)"), true,
                    "右键链接: QQ 音乐没开着时先启动好再发链接")
    }

    // ---- 最近记录每行的尾格同宽(12 章决策 59) ----
    // 尾格多宽就把「第 N 次听」顶到哪里。宽度按这一格在当前语言下可能放的每一种内容量:两个状态标签,加上
    // 相对时间的每一种写法。取样(RecentRelativeTimeSamples)漏了哪种写法,那种写法所在的行就会单独变宽。
    do {
        let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        // 语言从 catalog 里读:新加的语言自动算进来。
        var languages: Set<String> = []
        let catalogURL = base.deletingLastPathComponent().appendingPathComponent("Localization/Localizable.xcstrings")
        if let data = try? Data(contentsOf: catalogURL),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let strings = root["strings"] as? [String: Any] {
            if let source = root["sourceLanguage"] as? String { languages.insert(source) }
            for case let entry as [String: Any] in strings.values {
                if let localizations = entry["localizations"] as? [String: Any] { languages.formUnion(localizations.keys) }
            }
        }
        expectEqual(languages.isSuperset(of: ["zh-Hans", "zh-Hant", "en"]), true,
                    "最近记录尾格: 从 catalog 读到了全部界面语言(\(languages.sorted()))")
        // 比取样更密、换一个「此刻」:格式器在这些间隔上写出的每一种写法都得已经取到样。
        let minute: TimeInterval = 60, hour: TimeInterval = 3600, day: TimeInterval = 86400
        var dense: [TimeInterval] = []
        dense += stride(from: 1.0, through: 120, by: 1).map { $0 }
        dense += stride(from: 2.0, through: 180, by: 1).map { $0 * minute }
        dense += stride(from: 3.0, through: 72, by: 1).map { $0 * hour }
        dense += stride(from: 3.0, through: 800, by: 1).map { $0 * day }
        dense += stride(from: 800.0, through: 40 * 366, by: 11).map { $0 * day }
        let now = Date(timeIntervalSinceReferenceDate: 812_345_678)
        for code in languages.sorted() {
            let locale = Locale(identifier: code)
            let samples = RecentRelativeTimeSamples.samples(locale: locale)
            let shapes = Set(samples.map(RecentRelativeTimeSamples.shape))
            expectEqual(!samples.isEmpty && shapes.count == samples.count, true,
                        "最近记录尾格: \(code) 的取样非空、每种写法只留一个")
            let formatter = RecentRelativeTimeSamples.formatter(locale: locale)
            var missed: [String] = []
            for offset in dense {
                let text = formatter.localizedString(for: now.addingTimeInterval(-offset), relativeTo: now)
                if !shapes.contains(RecentRelativeTimeSamples.shape(text)), !missed.contains(text) { missed.append(text) }
            }
            expectEqual(missed, [], "最近记录尾格: \(code) 的相对时间每一种写法都取到了样")
        }
        expectEqual(RecentRelativeTimeSamples.shape("22 min. ago"), "00 min. ago", "最近记录尾格: 数字换成 0 再比写法")

        let section = (try? String(contentsOf: base.appendingPathComponent("lyrimuse/LastfmStatsSection.swift"),
                                   encoding: .utf8)) ?? ""
        func count(_ needle: String) -> Int { section.components(separatedBy: needle).count - 1 }
        expectEqual(count("RecentRowTrailingCell {"), 4, "最近记录尾格: 历史行的时间、实时行的两种状态、本机记录行的时间都放进同一种尾格")
        expectEqual(section.contains("content().frame(minWidth: width, alignment: .trailing)")
                    && count("frame(minWidth: recentRowTrailingMinWidth") == 0, true,
                    "最近记录尾格: 尾格的宽度取卡片量出来的那一个")
        expectEqual(section.contains("relFmt = RecentRelativeTimeSamples.formatter(locale: L10n.locale)")
                    && section.contains("relSamples = RecentRelativeTimeSamples.samples(locale: L10n.locale)"), true,
                    "最近记录尾格: 行上的相对时间和取样用同一种格式")
        expectEqual(sourceHas(section, "RecentLiveStatusLabel(confirmed: true)\n            RecentLiveStatusLabel(confirmed: false)\n            ForEach(times, id: \\.self) { Text($0).font(.caption).monospacedDigit() }")
                    && sourceHas(section, "Text(Self.relative(date))\n                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()"), true,
                    "最近记录尾格: 量宽视图里放两个状态标签和每一种相对时间,字体跟行上一样")
        expectEqual(section.contains("RecentTrailingWidthProbe(times: Self.relativeSamples())")
                    && section.contains(".onPreferenceChange(RecentTrailingWidthKey.self) { recentTrailingWidth = max(recentRowTrailingMinWidth, $0) }")
                    && section.contains(".environment(\\.recentTrailingWidth, recentTrailingWidth)"), true,
                    "最近记录尾格: 卡片垫着量宽视图,量出来的宽度传给每一行")
        expectEqual(count("Label(confirmed ? L10n.t(\"正在记录\") : L10n.t(\"正在播放\")"), 1,
                    "最近记录尾格: 状态标签的样式只写一份,量宽视图跟实时行量得一样宽")
    }

    // ---- 本机缓存的派生索引在后台解码时建好(12 章决策 45) ----
    do {
        func entry(_ json: String) -> EnrichCacheEntry {
            try! JSONDecoder().decode(EnrichCacheEntry.self, from: Data(json.utf8))
        }
        // (key, 封面, 封面所属专辑, 其余字段):条目和期望值都从这一份拼
        let spec: [(key: String, cover: String?, album: String?, extra: String)] = [
            ("陈柏宇|你瞒我瞒|Quinquennium (新曲+精选)", "https://cover/a", nil, "\"lyrics\":\"x\""),
            ("陈柏宇|一事无成|Quinquennium (新曲+精选)", "https://cover/b", "Quinquennium (新曲+精选)", "\"lyrics\":\"x\""),
            ("蔡徐坤 & 某某|Jasmine|KUN", "https://cover/kun", "KUN", "\"lyrics\":\"x\""),
            ("K/DA|POP/STARS|POP/STARS", "https://cover/kda", nil, "\"lyrics\":\"x\",\"lyrics_score\":90"),
            ("K/DA|POP / STARS|POP/STARS", nil, nil, "\"lyrics\":\"x\",\"lyrics_score\":95"),
            ("无封面|一首歌|", nil, nil, "\"lyrics\":\"x\""),
        ]
        var all: [String: EnrichCacheEntry] = [:]
        var covers: [String: String] = [:]
        var rows: [(key: String, cover: String, coverAlbum: String?)] = []
        for s in spec {
            var fields = [s.extra]
            if let c = s.cover {
                fields.append("\"cover_url\":\"\(c)\"")
                covers[s.key] = c
                rows.append((s.key, c, s.album))
            }
            if let a = s.album { fields.append("\"cover_album\":\"\(a)\"") }
            all[s.key] = entry("{" + fields.joined(separator: ",") + "}")
        }
        let entries = EnrichEntries(all)
        let d = EnrichCacheReader.buildCoverIndexes(entries)
        expectEqual(d.covers.dictionary, EnrichCacheReader.coverIndexByArtistTitle(covers), "派生索引: 按歌名查封面那份跟现建的一样")
        expectEqual(d.albumCovers.dictionary, EnrichCacheReader.albumCoverIndex(rows), "派生索引: 按专辑查封面那份跟现建的一样")
        let again = EnrichCacheReader.buildCoverIndexes(entries, titleCoverKeyMemo: d.titleCoverKeyMemo, albumCoverKeyMemo: d.albumCoverKeyMemo,
                                                        nameLooseKeyMemo: d.nameLooseKeyMemo)
        expectEqual(again.covers == d.covers && again.albumCovers == d.albumCovers, true, "派生索引: 带着上一版的记忆表再建,结果一样")
    }
    do {
        let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let reader = (try? String(contentsOf: base.appendingPathComponent("LyrimuseCore/Local/EnrichCacheReader.swift"),
                                  encoding: .utf8)) ?? ""
        expectEqual(reader.isEmpty, false, "派生索引(契约): 读到源码")
        expectEqual(sourceHas(reader, "let derived = refresh.flatMap { r in r.derivedInputsChanged ? DerivedIndexes(r.entries, memos: memos) : nil }"),
                    true, "派生索引(契约): 后台解码那一路顺带建索引")
        expectEqual(reader.contains("derived: derived.map(DerivedUpdate.replace) ?? .keep, aliasInputsChanged"), true,
                    "派生索引(契约): 采纳新内容时连同建好的索引一起换上(输入没变的沿用)")
        expectEqual(sourceHas(reader, "case .replace(let d):\nindexInputsGeneration += 1\ninstallLookupIndexes(d.lookups)\ninstallCoverIndexes(d.covers)"),
                    true, "派生索引(契约): 换上的就是后台建的那几份(旧规则宽松索引在内),不在主线程作废重建")
    }

    // ---- 冷启动补本机封面不在主线程整份解码、建索引(12 章决策 97) ----
    do {
        func entry(_ json: String) -> EnrichCacheEntry {
            try! JSONDecoder().decode(EnrichCacheEntry.self, from: Data(json.utf8))
        }
        let all: [String: EnrichCacheEntry] = [
            "陈奕迅|孤独探戈 (Live)|Get A Life": entry("{\"lyrics\":\"x\",\"lyrics_score\":80}"),
            "陈奕迅|孤独探戈|The Easy Ride": entry("{\"lyrics\":\"x\",\"lyrics_score\":90}"),
            "陳奕迅|孤獨探戈|The Easy Ride": entry("{\"lyrics\":\"x\",\"lyrics_score\":95}"),
            "K/DA|POP/STARS|POP/STARS": entry("{\"lyrics\":\"x\"}"),
        ]
        // 掺进几百条:没记过的 key 超过 512 条时分段并行算。
        var many = all
        for i in 0..<700 { many["歌手\(i % 90)|第 \(i) 首\(i % 3 == 0 ? "（副題\(i)）" : "")|專輯\(i % 40)"] = entry("{\"lyrics\":\"x\",\"lyrics_score\":\(i % 97)}") }
        expectEqual(many.keys.contains { EnrichCacheKeys.legacyKey(ofKey: $0) != $0 }, true, "宽松索引: 样本里有旧规则形态不同的 key")
        for (name, rows) in [("几条", all), ("几百条", many)] {
            let library = EnrichEntries(rows)
            let loose = EnrichCacheReader.groupIndex(library) { EnrichCacheKeys.looseKey($0) }
            let legacy = EnrichCacheReader.groupIndex(library) { EnrichCacheKeys.looseKey(EnrichCacheKeys.legacyKey(ofKey: $0)) }
            let built = EnrichCacheReader.buildLookupIndexes(library)
            expectEqual([built.loose.dictionary, built.legacyLoose.dictionary], [loose, legacy], "宽松索引: 后台建的两份跟逐条现算的完全相同(\(name))")
            expectEqual([built.looseKeyMemo.count, built.legacyLooseKeyMemo.count], [library.count, library.count],
                        "宽松索引: 每条 key 的两种宽松 key 都记下(\(name))")
            let again = EnrichCacheReader.buildLookupIndexes(library, looseKeyMemo: built.looseKeyMemo, legacyLooseKeyMemo: built.legacyLooseKeyMemo)
            expectEqual([again.loose.dictionary, again.legacyLoose.dictionary], [loose, legacy], "宽松索引: 带着记忆表再建,结果一样(\(name))")
            let partial = EnrichCacheReader.buildLookupIndexes(library, looseKeyMemo: MemoTable(built.looseKeyMemo.dictionary.filter { $0.key.count % 2 == 0 }))
            expectEqual([partial.loose.dictionary, partial.legacyLoose.dictionary], [loose, legacy], "宽松索引: 记忆表只有一部分时补算,结果一样(\(name))")
        }
    }
    do {
        let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let service = (try? String(contentsOf: base.appendingPathComponent("lyrimuse/Settings/LastfmStatsService.swift"),
                                   encoding: .utf8)) ?? ""
        let reader = (try? String(contentsOf: base.appendingPathComponent("LyrimuseCore/Local/EnrichCacheReader.swift"),
                                  encoding: .utf8)) ?? ""
        expectEqual(service.isEmpty || reader.isEmpty, false, "冷启动补封面(契约): 读到源码")
        let local = sourceBody("private func refreshLocalCovers() -> Bool", in: service)
        let wait = local.range(of: "if !rows.isEmpty, awaitCoverLookups(.recent) { return false }")
        let lookup = local.range(of: "EnrichCacheReader.coverURL(")
        expectEqual(wait != nil && lookup != nil && wait!.lowerBound < lookup!.lowerBound, true,
                    "冷启动补封面(契约): 读回快照后补封面先看本机缓存备好没有,没备好交给后台、不当场逐行查")
        let charts = sourceBody("private func refreshChartLocalCovers()", in: service)
        let chartWait = charts.range(of: "if !wanted.isEmpty, awaitCoverLookups(.charts) { return }")
        let chartLookup = charts.range(of: "EnrichCacheReader.coverURL(")
        expectEqual(chartWait != nil && chartLookup != nil && chartWait!.lowerBound < chartLookup!.lowerBound, true,
                    "冷启动补封面(契约): 榜单本机封面同样等备好")
        expectEqual(sourceHas(service, "if !EnrichCacheReader.hasDecodedEntries, awaitCoverLookups(.cacheAdvance) { return }\n        EnrichCacheReader.refreshIfNeeded()"),
                    true, "冷启动补封面(契约): 5 秒那一拍不在冷启动时让 refreshIfNeeded 在主线程同步解码")
        expectEqual(sourceHas(service, "if !EnrichCacheReader.hasDecodedEntries, awaitCoverLookups(.appLinks) { return }\n        chartAppLinksInputs ="),
                    true, "冷启动补封面(契约): 右键链接同样等解好")
        expectEqual(sourceHas(sourceBody("private func awaitCoverLookups(_ waiter: CoverLookupWaiter) -> Bool", in: service),
                              "guard EnrichCacheReader.prepareCoverLookupsInBackground({ [weak self] in self?.coverLookupsPrepared() }) else {"),
                    true, "冷启动补封面(契约): 交给读取器在后台备")
        let prepared = sourceBody("private func coverLookupsPrepared()", in: service)
        expectEqual(["refreshLocalCoversIfCacheChanged()", "refreshChartAppLinks()", "refreshChartLocalCovers()", "refreshLocalCovers()",
                     "resolvePlayCounts(for: batch.rows, priority: batch.priority)"].allSatisfy { prepared.contains($0) }, true,
                    "冷启动补封面(契约): 备好时等着的几处都补算,等着的补次数原样重发")
        let prepare = sourceBody("public static func prepareCoverLookupsInBackground(", in: reader)
        expectEqual(sourceHas(prepare, "if cachedEntries == nil {\nguard !releasedUnderMemoryPressure, startColdDecode() != nil else { return false }\n}\ncoverLookupWaiters = [done]\nbuildMissingIndexes()")
                        && !prepare.contains("loadEntries()"), true,
                    "冷启动补封面(契约): 还没解过就跟着冷启动那次后台解码,不另解一份、不在主线程等")
        let build = sourceBody("private static func buildMissingIndexes()", in: reader)
        let lookupsAt = build.range(of: "BoundedWaitBackgroundWork(work: {\n                buildLookupIndexes(all,")
        let coversAt = build.range(of: "Task.detached(priority: .userInitiated) {\n                let built = buildCoverIndexes(all,")
        expectEqual(lookupsAt != nil && coversAt != nil && lookupsAt!.lowerBound < coversAt!.lowerBound, true,
                    "索引只在后台建(契约): 先宽松索引、再封面索引,都在后台那一段里")
        expectEqual([sourceCount(reader, "buildLookupIndexes(all,"), sourceCount(reader, "buildCoverIndexes(all,"), sourceCount(reader, "groupIndex(all)")],
                    [2, 2, 2], "索引只在后台建(契约): 整表建索引只有后台重解、冷启动补建两处调用,主线程没有按需现建的路")
    }

    // ---- 本机封面兜底只在有面板在屏上时跟着缓存重算(契约) ----
    // 每行一次缓存查询,缓存一推进还要重建索引,一轮几十毫秒主线程;5 秒的定时器一看到缓存推进就跑一轮,跟歌词滚动抢。
    do {
        let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let service = (try? String(contentsOf: base.appendingPathComponent("lyrimuse/Settings/LastfmStatsService.swift"),
                                   encoding: .utf8)) ?? ""
        let recent = (try? String(contentsOf: base.appendingPathComponent("lyrimuse/UI/RecentListensPanel.swift"),
                                  encoding: .utf8)) ?? ""
        expectEqual(service.isEmpty || recent.isEmpty, false, "本机封面: 读到源码")
        expectEqual(sourceHas(service, "if chartAppLinksOnScreen || !localCoversConsumers.isEmpty { refreshLocalCovers() }\n        if chartAppLinksOnScreen { refreshChartLocalCovers() }"),
                    true, "本机封面: 缓存推进时只在有面板在屏上才重算")
        expectEqual(sourceHas(service, "guard localCoversConsumers.insert(id).inserted else { return }\n            refreshLocalCovers()"),
                    true, "本机封面: 最近听过面板露出来那一刻补算")
        expectEqual(sourceHas(service, "refreshChartAppLinks()\n            refreshLocalCovers()\n            refreshChartLocalCovers()"),
                    true, "本机封面: 统计区露出来那一刻两份都补算")
        expectEqual(sourceHas(service, "备好再判,备好时按原样重发。\n        guard refreshLocalCovers() else {\n            playCountsAwaitingCoverLookups.append((rows, priority))\n            return\n        }"),
                    true, "本机封面: 判「封面还缺」之前先补齐 —— 不然本机给得出封面的行也去发 getinfo,白烧限速额度")
        expectEqual(sourceHas(recent, ".task(id: hub.currentService) {\nhub.setLocalCoversConsumer(coverConsumerID, onScreen: true)"), true,
                    "本机封面: 最近听过面板挂上时(换了数据源时再报一次)报给当前那一份数据源")
        expectEqual(recent.contains("hub.setLocalCoversConsumer(coverConsumerID, onScreen: false)"), true,
                    "本机封面: 面板卸载时报不在屏上")
    }

    // ---- Last.fm 账号连没连 Spotify(spotify_expiry_estimate,见 LastfmSpotifyLink)----
    do {
        func user(_ json: String) -> [String: Any] {
            ((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]) ?? [:]
        }
        let at = Date(timeIntervalSince1970: 1_767_225_600)
        let expiry = LastfmSpotifyLink.expiry(user:)
        expectEqual(expiry(user(##"{"name":"x","registered":{"unixtime":"1037793040","#text":1037793040}}"##)), nil,
                    "Spotify 连接: 没有这个字段 → 没连")
        expectEqual(expiry(user(##"{"spotify_expiry_estimate":{"unixtime":"1767225600","#text":1767225600}}"##)), at,
                    "Spotify 连接: unixtime 是字符串")
        expectEqual(expiry(user(##"{"spotify_expiry_estimate":{"unixtime":"1767225600"}}"##)), at,
                    "Spotify 连接: 只有字符串 unixtime")
        expectEqual(expiry(user(##"{"spotify_expiry_estimate":{"unixtime":1767225600}}"##)), at,
                    "Spotify 连接: unixtime 是数字")
        expectEqual(expiry(user(##"{"spotify_expiry_estimate":{"#text":1767225600}}"##)), at,
                    "Spotify 连接: 只有 #text 也认")
        expectEqual(expiry(user(##"{"spotify_expiry_estimate":"1767225600"}"##)), at,
                    "Spotify 连接: 直接给时间戳也认")
        expectEqual(expiry(user(##"{"spotify_expiry_estimate":{"unixtime":"0"}}"##)), nil, "Spotify 连接: 0 不算")
        expectEqual(expiry(user(##"{"spotify_expiry_estimate":{"unixtime":""}}"##)), nil, "Spotify 连接: 空串不算")
        expectEqual(expiry(user(##"{"spotify_expiry_estimate":{}}"##)), nil, "Spotify 连接: 空对象不算")

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let later = now.addingTimeInterval(86_400), earlier = now.addingTimeInterval(-86_400)
        expectEqual(LastfmSpotifyLink(expiry: nil, now: now), .notLinked, "Spotify 连接: 没有到期时间 → 没连")
        expectEqual(LastfmSpotifyLink(expiry: later, now: now), .linked(expires: later), "Spotify 连接: 到期在后 → 连着")
        expectEqual(LastfmSpotifyLink(expiry: earlier, now: now), .expired(at: earlier), "Spotify 连接: 到期在前 → 过期")
        expectEqual(LastfmSpotifyLink(expiry: now, now: now), .expired(at: now), "Spotify 连接: 正好到点算过期")

        let linked = LastfmSpotifyLink.linked(expires: later), expired = LastfmSpotifyLink.expired(at: earlier)
        expectEqual(linked.playersRowHint(spotifyExcluded: false), .doubleScrobble, "Spotify 提示: 连着又勾着 → 每首记两次")
        expectEqual(linked.playersRowHint(spotifyExcluded: true), nil, "Spotify 提示: 连着、已排除 → 不提示")
        expectEqual(expired.playersRowHint(spotifyExcluded: true), .expiredWhileExcluded(at: earlier),
                    "Spotify 提示: 已排除、连接过期 → 两边都不记")
        expectEqual(expired.playersRowHint(spotifyExcluded: false), nil, "Spotify 提示: 过期但勾着 → 这边在记,不提示")
        expectEqual(LastfmSpotifyLink.notLinked.playersRowHint(spotifyExcluded: false), nil, "Spotify 提示: 没连、勾着 → 不提示")
        expectEqual(LastfmSpotifyLink.notLinked.playersRowHint(spotifyExcluded: true), nil, "Spotify 提示: 没连、已排除 → 不提示")

        let stamp = Int64(earlier.timeIntervalSince1970)
        expectEqual(expired.expiryToAnnounce(spotifyExcluded: true, announced: nil), stamp, "Spotify 通知: 已排除、过期、没弹过 → 弹")
        expectEqual(expired.expiryToAnnounce(spotifyExcluded: true, announced: stamp), nil, "Spotify 通知: 同一次过期只弹一次")
        expectEqual(expired.expiryToAnnounce(spotifyExcluded: true, announced: stamp - 15_552_000), stamp,
                    "Spotify 通知: 弹过的是上一次过期 → 这次再弹")
        expectEqual(expired.expiryToAnnounce(spotifyExcluded: false, announced: nil), nil, "Spotify 通知: 勾着 Spotify → 不弹")
        expectEqual(linked.expiryToAnnounce(spotifyExcluded: true, announced: nil), nil, "Spotify 通知: 还连着 → 不弹")

        let due = LastfmSpotifyLink.checkDue
        expectEqual(due(nil, now, 86_400, false), true, "Spotify 查询: 没查成过 → 查")
        expectEqual(due(now.addingTimeInterval(-3_600), now, 86_400, false), false, "Spotify 查询: 一小时前查过 → 不查")
        expectEqual(due(now.addingTimeInterval(-86_400), now, 86_400, false), true, "Spotify 查询: 满一天 → 查")
        expectEqual(due(now.addingTimeInterval(-60), now, 86_400, true), true, "Spotify 查询: 要弹通知 → 先重查确认")
        expectEqual(due(now.addingTimeInterval(60), now, 86_400, false), true, "Spotify 查询: 时钟倒退 → 查")
    }

    // ---- Last.fm 错误归类:key 被拒(要 Last.fm Pro)和授权失效分开(见 LastfmErrorClassifier,判据同引擎 classifyLastfmError)----
    do {
        let classify = LastfmErrorClassifier.classify(httpStatus:code:message:)
        expectEqual(classify(403, 10, "Invalid API key - You must be granted a valid key by last.fm"), .keyRejected, "Last.fm 归类: 403 + 10")
        expectEqual(classify(403, 26, "Suspended API key"), .keyRejected, "Last.fm 归类: 403 + 26")
        expectEqual(classify(403, 0, ""), .keyRejected, "Last.fm 归类: 认不出的 403(没有码)")
        expectEqual(classify(403, 31, "new"), .keyRejected, "Last.fm 归类: 认不出的 403(新码)")
        expectEqual(classify(400, 6, "Last.fm Pro required"), .keyRejected, "Last.fm 归类: message 提到 Pro")
        expectEqual(classify(200, 9, "Invalid session key"), .sessionInvalid, "Last.fm 归类: 200 + 9 是授权失效")
        expectEqual(classify(403, 9, "Invalid session key"), .sessionInvalid, "Last.fm 归类: 403 + 9 仍是授权失效")
        expectEqual(classify(403, 6, "Invalid parameters"), .other, "Last.fm 归类: 403 + 认得的码不算被拒")
        expectEqual(classify(200, 8, "There was an error processing your request"), .other, "Last.fm 归类: processing 不算提到 Pro")
        let body = Data(#"{"message":"Invalid API key","error":10}"#.utf8)
        let parsed = LastfmErrorClassifier.classify(httpStatus: 403, body: body)
        expectEqual(parsed.0 == .keyRejected && parsed.code == 10 && parsed.message == "Invalid API key", true, "Last.fm 归类: 从 403 应答体读出码和 message")
        expectEqual(LastfmErrorClassifier.classify(httpStatus: 403, body: Data("<html>Forbidden</html>".utf8)).0, .keyRejected,
                    "Last.fm 归类: 403 网页应答体按没有码处理")
        // key 的所有者没订 Pro 时只读接口的拒绝应答(403 + 33);33 不靠 message 也认。
        let proRequired = Data(#"{"message":"Pro Required - The owner of this API key must have an active Pro subscription to call this method","error":33}"#.utf8)
        let proParsed = LastfmErrorClassifier.classify(httpStatus: 403, body: proRequired)
        expectEqual(proParsed.0 == .keyRejected && proParsed.code == 33, true, "Last.fm 归类: 403 + 33 真实应答是 key 被拒")
        expectEqual(classify(200, 33, "Forbidden"), .keyRejected, "Last.fm 归类: 33 不靠 message")
        // 官方错误表逐条配 403:只有 10 / 26 和说明里提到订阅的 12 / 18 算 key 被拒,4 / 9 是授权失效,其余是别的错误。
        // 表跟引擎 lastfmkey_test.go 的 lastfmOfficialErrorMessages 是同一张,改了两边一起改。
        let official: [Int: String] = [
            2: "Invalid service - This service does not exist",
            3: "Invalid Method - No method with that name in this package",
            4: "Authentication Failed - You do not have permissions to access the service",
            5: "Invalid format - This service doesn't exist in that format",
            6: "Invalid parameters - Your request is missing a required parameter",
            7: "Invalid resource specified",
            8: "Operation failed - Most likely the backend service failed. Please try again.",
            9: "Invalid session key - Please re-authenticate",
            10: "Invalid API key - You must be granted a valid key by last.fm",
            11: "Service Offline - This service is temporarily offline. Try again later.",
            12: "Subscribers Only - This station is only available to paid last.fm subscribers",
            13: "Invalid method signature supplied",
            14: "Unauthorized Token - This token has not been authorized",
            15: "This item is not available for streaming.",
            16: "The service is temporarily unavailable, please try again.",
            17: "Login: User requires to be logged in",
            18: "Trial Expired - This user has no free radio plays left. Subscription required.",
            20: "Not Enough Content - There is not enough content to play this station",
            21: "Not Enough Members - This group does not have enough members for radio",
            22: "Not Enough Fans - This artist does not have enough fans for for radio",
            23: "Not Enough Neighbours - There are not enough neighbours for radio",
            24: "No Peak Radio - This user is not allowed to listen to radio during peak usage",
            25: "Radio Not Found - Radio station not found",
            26: "API Key Suspended - This application is not allowed to make requests to the web services",
            27: "Deprecated - This type of request is no longer supported",
            29: "Rate Limit Exceded - Your IP has made too many requests in a short period, exceeding our API guidelines",
        ]
        expectEqual(Set(official.keys), LastfmErrorClassifier.knownCodes, "Last.fm 归类: 已知码表就是官方错误表")
        for (code, message) in official.sorted(by: { $0.key < $1.key }) {
            let want: LastfmErrorClass = [10, 26, 12, 18].contains(code) ? .keyRejected : [4, 9].contains(code) ? .sessionInvalid : .other
            expectEqual(classify(403, code, message), want, "Last.fm 归类: 403 + 官方码 \(code)")
        }
        let unauthorizedToken = LastfmErrorClassifier.classify(httpStatus: 403,
            body: Data(#"{"message":"Unauthorized Token - This token has not been authorized","error":14}"#.utf8))
        expectEqual(unauthorizedToken.0, .other, "Last.fm 归类: 换 session 时 token 还没授权(实测 403 + 14)不报要 Pro")
        let fileRejected = LastfmErrorClassifier.statusFileKeyRejected
        expectEqual(fileRejected("key_rejected", 0, 403, ""), true, "Last.fm 状态文件: reason key_rejected")
        expectEqual(fileRejected("session", 10, nil, ""), false, "Last.fm 状态文件: 有 reason 就按 reason")
        expectEqual(fileRejected(nil, 10, nil, "Invalid API key"), true, "Last.fm 状态文件: 旧文件按码判(10)")
        expectEqual(fileRejected(nil, 9, nil, "Invalid session key"), false, "Last.fm 状态文件: 旧文件按码判(9)")
    }

    // ---- 统计的 track.getinfo(收听次数、封面)被拒后歇 recheck:同一首在歇着时只问一次,问成的照常 ----
    do {
        let t0 = Date(timeIntervalSince1970: 2_000_000_000)
        let who = "user|key"
        // 一问:进门先看歇没歇,排到限速队列(约 4 个 / 秒依次发)发出前再看一次,应答约 0.2 秒后回来。
        // 返回这一问发没发出去。
        func ask(_ hold: inout LastfmKeyPolicy.RejectionHold, _ holder: String, at: TimeInterval, sendAt: TimeInterval, answered: Bool) -> Bool {
            guard !hold.held(holder, now: t0.addingTimeInterval(at)),
                  !hold.held(holder, now: t0.addingTimeInterval(sendAt)) else { return false }
            if answered {
                hold.noteAnswered(holder)
            } else if !hold.held(holder, now: t0.addingTimeInterval(sendAt + 0.2)) {
                hold.noteRejected(holder, now: t0.addingTimeInterval(sendAt + 0.2))
            }
            return true
        }
        // 启动:最近记录 20 行补次数(并发 4 个),同时这首歌的「第 N 次听」(本尊 + 1 个孪生);之后一小时里换 12 次歌,每次 2 问。
        let changes: [TimeInterval] = [30, 90, 200, 420, 700, 1000, 1500, 2000, 2600, 3000, 3400, 3599]
        func run(answered: Bool) -> (startup: Int, sameSong: Int, changes: Int) {
            var hold = LastfmKeyPolicy.RejectionHold()
            var startup = 0
            for i in 0..<22 where ask(&hold, who, at: Double(i / 4) * 0.25, sendAt: Double(i) * 0.25, answered: answered) { startup += 1 }
            var sameSong = 0
            for s in [5.0, 12, 25] where ask(&hold, who, at: s, sendAt: s, answered: answered) { sameSong += 1 }
            var sent = 0
            for s in changes {
                for k in 0..<2 where ask(&hold, who, at: s, sendAt: s + Double(k) * 0.25, answered: answered) { sent += 1 }
            }
            return (startup, sameSong, sent)
        }
        let rejected = run(answered: false)
        expectEqual([rejected.startup, rejected.sameSong, rejected.changes], [1, 0, 0],
                    "统计 track.getinfo 403(要 Pro): 启动 22 问只发 1 个,同一首重问、一小时里换 12 次歌都不再发")
        let ok = run(answered: true)
        expectEqual([ok.startup, ok.sameSong, ok.changes], [22, 3, 24], "统计 track.getinfo 问成的照常:每一问都发")

        var hold = LastfmKeyPolicy.RejectionHold()
        hold.noteRejected(who, now: t0)
        expectEqual([hold.held(who, now: t0.addingTimeInterval(LastfmKeyPolicy.recheck - 1)), hold.held(who, now: t0.addingTimeInterval(LastfmKeyPolicy.recheck))],
                    [true, false], "统计 track.getinfo 被拒: 歇满 recheck(同引擎只读请求)再问")
        expectEqual([hold.held("user|key2", now: t0.addingTimeInterval(1)), hold.held("other|key", now: t0.addingTimeInterval(1))], [false, false],
                    "统计 track.getinfo 被拒: 换了 key 或账号不算歇着")
        hold.noteAnswered("user|key2")
        expectEqual(hold.held(who, now: t0.addingTimeInterval(1)), true, "统计 track.getinfo: 别的 key 问成了不撤这把的歇着")
        hold.noteRejected("user|key2", now: t0.addingTimeInterval(2))
        expectEqual([hold.held("user|key2", now: t0.addingTimeInterval(3)), hold.held(who, now: t0.addingTimeInterval(3))], [true, false],
                    "统计 track.getinfo: 换的 key 也被拒就改记它")
        hold.noteAnswered("user|key2")
        expectEqual(hold.held("user|key2", now: t0.addingTimeInterval(4)), false, "统计 track.getinfo: 问成了撤掉")

        // 接线(契约):统计这边的 track.getinfo 都走 requestTrackInfo;进门和发出前各看一次;没问成且 key 被拒才记;简介兜底不走这里。
        let stats = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/LastfmStatsService.swift"), encoding: .utf8)) ?? ""
        let wrapper = sourceBody("private func requestTrackInfo(", in: stats)
        let request = sourceBody("private func requestDetailed(", in: stats)
        expectEqual([sourceCount(stats, "track.getinfo\"") == 1 && sourceCount(stats, "requestTrackInfo(cred: cred,") == 4,
                     sourceHas(wrapper, "guard !held() else {"),
                     sourceHas(wrapper, "requestDetailed(method: \"track.getinfo\", cred: cred, extra: extra, priority: priority, held: held)"),
                     sourceHas(wrapper, "if res.json != nil || res.notFound {\ntrackInfoHold.noteAnswered(holder)\n} else if keyRejected, !held() {\ntrackInfoHold.noteRejected(holder, now: Date())"),
                     sourceHas(wrapper, "let holder = \"\\(cred.user)|\\(cred.key)\""),
                     sourceHas(request, "await LastfmRateLimiter.shared.acquire(priority: priority)\nif held?() == true { return (nil, false) }"),
                     sourceHas(stats, "return await requestDetailed(method: method, cred: cred, extra: extra, priority: .interactive)")],
                    [true, true, true, true, true, true, true],
                    "统计 track.getinfo 接线: 四处都走 requestTrackInfo、进门和发出前各看歇没歇、问成撤 / 被拒记、按账号和 key 认、简介兜底不走这里")
    }

    // ---- 只读请求被拒(要 Pro)时统计这边歇着:不发请求、不记失败、界面写说明;读通后照常(12 章决策 168) ----
    do {
        let t0 = Date(timeIntervalSince1970: 2_000_000_000)
        let paused = LastfmKeyPolicy.readsPaused
        expectEqual([paused(true, nil, false, t0), paused(true, t0, true, t0), paused(false, nil, false, t0)], [true, true, false],
                    "只读歇着: 引擎结论说都被拒就歇(盖着调试覆盖也照引擎那份),没有结论不歇")
        expectEqual([paused(false, t0, false, t0.addingTimeInterval(LastfmKeyPolicy.recheck - 1)),
                     paused(false, t0, false, t0.addingTimeInterval(LastfmKeyPolicy.recheck)),
                     paused(false, t0, true, t0.addingTimeInterval(1)),
                     paused(false, t0, false, t0.addingTimeInterval(-1))], [true, false, false, false],
                    "只读歇着: 这边被拒歇满 recheck 再放一个探测;盖着调试覆盖不算这边的结果;时钟回拨不歇")
        // 一天里各入口按自己的节奏调(设置页 2 分钟一轮那年今日 + 历史同步,榜单卡 / 你的常听 15 分钟一次,点开 30 个日子),
        // 每一问发出去前看 readsPaused;发出去的被拒就记下那一刻。返回一天发出去几个。
        func day(engineBlocked: Bool, answers: Bool) -> Int {
            var rejectedAt: Date?
            var sent = 0
            var calls: [TimeInterval] = []
            for m in stride(from: 0, to: 86_400, by: 120) { calls.append(TimeInterval(m)); calls.append(TimeInterval(m) + 1) }
            for m in stride(from: 0, to: 86_400, by: 900) { calls.append(TimeInterval(m) + 2) }
            for d in 0..<30 { calls.append(TimeInterval(d * 2_000 + 3)) }
            for at in calls.sorted() {
                let now = t0.addingTimeInterval(at)
                guard !paused(engineBlocked, rejectedAt, false, now) else { continue }
                sent += 1
                rejectedAt = answers ? nil : now
            }
            return sent
        }
        expectEqual(day(engineBlocked: true, answers: false), 0, "只读歇着: 引擎说都被拒时一天里一个只读请求都不发(调研时 24 小时 209 个 403)")
        expectEqual(day(engineBlocked: false, answers: false), 24, "只读歇着: 只有这边撞上被拒时每小时只放一个探测")
        expectEqual(day(engineBlocked: false, answers: true), 1_566, "只读歇着: 读得通时照常,每一问都发")

        let round = LastfmKeyPolicy.ReadRound.classify
        expectEqual([round(3, 3, true), round(0, 3, true), round(2, 3, true), round(0, 3, false), round(0, 1, false)],
                    [.complete, .paused, .paused, .failed, .failed],
                    "只读被拒: 那年今日 / 历史同步 / 某天没拿全时,被拒算暂停(不写未响应、不给重试),别的没回来才算失败;都回来了照常下结论")

        func sourceText(_ path: String) -> String {
            (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        /// `a` 在 `text` 里出现、且在 `b` 之前。
        func appearsBefore(_ a: String, _ b: String, in text: String) -> Bool {
            guard let x = text.range(of: a), let y = text.range(of: b) else { return false }
            return x.lowerBound < y.lowerBound
        }
        let stats = sourceText("lyrimuse/Settings/LastfmStatsService.swift")
        expectEqual(sourceHas(stats, "rejectedByRequestAt: keyRejectedByRequest ? keyRejectedByRequestAt : nil,")
                    && sourceHas(stats, "LastfmKeyPolicy.readsPaused(engineBlocked: engineReadBlock.blocked,")
                    && sourceHas(sourceBody("private func noteKeyRejection(", in: stats), "keyRejectedByRequestAt = rejected ? Date() : nil"), true,
                    "只读歇着(契约): 判据接引擎结论和这边被拒的那一刻,成功一次就撤")
        let request = sourceBody("private func requestDetailed(", in: stats)
        expectEqual(sourceHas(request, "guard !readsPaused else {\nlogger.debug(") && sourceHas(request, "if readsPaused { return (nil, false) }"), true,
                    "只读歇着(契约): 统计这边的每个只读请求进门和排到限速队列之后各看一次,歇着就不发")
        let chart = sourceBody("func refreshChart(kind: ChartKind, period: Period) {", in: stats)
        let onThisDay = sourceBody("func refreshOnThisDay(force: Bool = false) {", in: stats)
        let dayListens = sourceBody("func loadDayListens(_ dayKey: String, force: Bool = false) {", in: stats)
        let history = sourceBody("private func syncHistoryIfNeeded() {", in: stats)
        expectEqual([sourceHas(chart, "// 只读请求歇着(要 Pro):不起引擎进程、不发请求、不记失败,读通后榜单卡露面时照常取。\nguard !readsPaused else { return }\nlet key ="),
                     sourceHas(onThisDay, "guard !readsPaused else { return }\n// 这一轮开始:") && appearsBefore("guard !readsPaused", "fetchedAt[\"onthisday\"] = now", in: onThisDay),
                     sourceHas(dayListens, "guard let cred = credentials, !readsPaused else { return }"),
                     sourceHas(history, "guard !readsPaused else { return }") && appearsBefore("guard !readsPaused", "heatmapLooksTruncated()", in: history)],
                    [true, true, true, true],
                    "只读歇着(契约): 榜单、那年今日(占 TTL 之前)、某天的收听、历史同步(清空自愈之前)在入口就不起这一轮")
        expectEqual([sourceHas(onThisDay, "switch LastfmKeyPolicy.ReadRound.classify(answered: responses, planned: windows.count, readsRejected: keyRejected) {"),
                     sourceHas(onThisDay, "case .paused:\n// 没回来的是被拒(要 Pro),不是没响应:不记失败、交还 TTL,读通后照常再取。\nfetchedAt[\"onthisday\"] = nil\ncase .failed:\nonThisDayOutcome = .failed"),
                     sourceCount(dayListens, "dayListens[dayKey] = dayListensUnanswered()") == 2 && !sourceHas(dayListens, "dayListens[dayKey] = .failed }"),
                     sourceHas(history, "if limit != LastfmHistoryPaging.fallbackPageSize, !keyRejected,"),
                     sourceHas(history, "if paused {\ntitleFormsLastTopUp = nil\n} else {\ndailySyncFailed = true\n}")
                        && sourceHas(history, "bootstrapState = paused ? .notStarted : .failed")],
                    [true, true, true, true, true],
                    "只读被拒(契约): 那年今日、某天的收听、历史同步没拿全时被拒不记失败(不写未响应 / 同步失败),历史同步被拒不换小页重试")

        let section = sourceText("lyrimuse/LastfmStatsSection.swift")
        let body = sourceBody("var body: some View {", in: section)
        expectEqual([sourceHas(body, "keyRejectedNotice\n// 只读请求被拒(要 Pro)时整段只留上面那张说明卡")
                        && sourceHas(body, "if !stats.keyRejected {\nListeningChartCard(stats: stats, keys: .lastfm,"),
                     sourceHas(body, "if stats.keyRejected {\nSettingsCard(cornerRadius: 18) {\nLastfmFootprintNeedsProRow()\n}")
                        && sourceHas(body, "} else {\nListeningFootprintView(stats: stats, keys: .lastfm, heatmapYear: $heatmapYear)\n}"),
                     sourceCount(body, "keyRejectedNotice") == 2],
                    [true, true, true],
                    "只读被拒: 榜单段只留说明卡、足迹段整段换成一句说明;要 Pro 的说明卡只放统计、榜单两段")
        let suggestions = sourceText("lyrimuse/Settings/LastfmAccountSuggestions.swift")
        let needPro = sourceBody("struct LastfmReadsNeedProRow: View {", in: suggestions)
        let lockIcon = sourceBody("struct LastfmProLockIcon: View {", in: suggestions)
        let footprintRow = sourceBody("struct LastfmFootprintNeedsProRow: View {", in: suggestions)
        expectEqual([sourceHas(needPro, "proLock: true) {") && !sourceHas(needPro, "\"exclamationmark\""),
                     sourceHas(sourceBody("struct LastfmSuggestionRowLayout<Actions: View>: View {", in: suggestions), "if proLock {\nLastfmProLockIcon()\n} else {\niconBadge(icon, tint: tint, size: 28, cornerRadius: 7)"),
                     sourceHas(lockIcon, "Image(systemName: \"lock.fill\")") && sourceHas(lockIcon, "Circle().fill(Self.tint.opacity(dark ? 0.34 : 0.15))")
                        && sourceHas(lockIcon, "Circle().strokeBorder(Self.top.opacity(dark ? 0.55 : 0.28)")
                        && sourceHas(lockIcon, ".foregroundStyle(dark ? Color.white.opacity(0.92) : Self.tint)")
                        && sourceHas(lockIcon, "static let tint = settingsHex(0xFF9100)") && !sourceHas(lockIcon, "Gradient") && !sourceHas(lockIcon, ".shadow("),
                     sourceHas(footprintRow, "LastfmProLockIcon()") && sourceHas(footprintRow, "L10n.t(\"收听足迹需要读取 Last.fm 收听记录，开通 Pro 后自动显示\")")
                        && !sourceHas(footprintRow, "ListenBrainz") && !sourceHas(footprintRow, "Button(")],
                    [true, true, true, true],
                    "只读被拒: 说明卡图标是淡橙圆底锁(淡彩画法,无渐变阴影),建议页其余各条照旧实色块;足迹那一句同一个锁、不带按钮、不提 ListenBrainz")
        let lyricsWindow = sourceText("lyrimuse/UI/LyricsWindowView.swift")
        expectEqual(sourceHas(lyricsWindow, "} else if stats?.readsAvailable == false {\n// 只读请求被拒(要 Pro):不发请求,也不写「重试」「暂无数据」。")
                    && appearsBefore("} else if stats?.readsAvailable == false {", "} else if stats?.chartFailed(kind, period) == true {", in: lyricsWindow), true,
                    "只读被拒: 歌词窗口「你的常听」选了 Last.fm 又读不了时写要 Pro,先于「重试」判")
    }

    // ---- key 被拒接到界面(契约):统计请求读非 200 的应答体、账号状态 / 通知 / 页头按 keyRejected 分文案 ----
    do {
        func sourceText(_ path: String) -> String {
            (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let stats = sourceText("lyrimuse/Settings/LastfmStatsService.swift")
        let request = sourceBody("private func requestDetailed(", in: stats)
        expectEqual(sourceHas(request, "LastfmErrorClassifier.classify(httpStatus: status, body: data)")
                    && sourceHas(request, "noteKeyRejection(true, key: fallbackFrom ?? cred.key)") && sourceHas(request, "noteKeyRejection(false)"), true,
                    "key 被拒: 统计请求非 200 也读应答体归类(记下用的是哪把 key),成功复位")
        // 个人 key 被拒、内置的没被拒:当场换内置 key 重发一次(两处被拒出口都换),重发成功不算被拒,之后的请求直接用内置的。
        expectEqual(sourceCount(request, "if let builtinKey = builtinRetryKey(after: cred.key, fallbackFrom: fallbackFrom) {") == 2
                    && sourceCount(request, "priority: priority, fallbackFrom: cred.key, held: held)") == 2
                    && sourceHas(sourceBody("private func builtinRetryKey(", in: stats),
                                 "LastfmKeyPolicy.readRetryKey(rejectedKey: key, builtinFallback: LastfmAppKeys.builtinReadFallback,")
                    && sourceHas(sourceBody("private func builtinRetryKey(", in: stats), "alreadyRetried: fallbackFrom != nil, overridden: readsOverridden)")
                    && sourceHas(sourceBody("private func builtinRetryKey(", in: stats), "LastfmAppKeys.noteOwnReadRejected(key)"), true,
                    "只读被拒(契约): 统计请求个人 key 被拒时换内置 key 重发一次、只换一次,并记下给之后的请求")
        let loveSource = sourceText("lyrimuse/Settings/LastfmLoveModel.swift")
        let sendRead = sourceBody("private static func sendRead(", in: loveSource)
        // 喜欢状态、喜欢列表按真实 HTTP 状态判被拒(认不出的 403 也换 key),盖着 debug/lastfm-reads 时不换,跟统计同一个判据。
        expectEqual(sourceHas(sendRead, "LastfmErrorClassifier.readRejected(httpStatus: first.status, body: first.body)")
                    && sourceHas(sendRead, "LastfmKeyPolicy.readRetryKey(rejectedKey: apiKey, builtinFallback: LastfmAppKeys.builtinReadFallback,")
                    && sourceHas(sendRead, "LastfmMirrorStatusWatcher.shared.readsDebugOverride != nil")
                    && !sourceHas(sendRead, "httpStatus: 200"), true,
                    "只读被拒(契约): 喜欢状态、喜欢列表用真实 HTTP 状态判被拒、换 key 判据跟统计共用、调试覆盖盖着时不换")
        expectEqual(sourceHas(sendRead, "LastfmAppKeys.noteOwnReadRejected(apiKey)")
                    && sourceHas(sourceBody("static func fetchLoved(", in: loveSource), "await sendRead(apiKey: creds.readKey")
                    && sourceHas(sourceBody("static func fetchLovedTracks(", in: loveSource), "apiKey = read.key"), true,
                    "只读被拒(契约): 喜欢状态、喜欢列表的只读请求个人 key 被拒同样换内置 key")
        expectEqual(sourceHas(sourceBody("private func noteKeyRejection(", in: stats), "key == LastfmAppKeys.builtin?.key")
                    && sourceHas(sourceBody("var builtinKeyRejected: Bool", in: stats),
                                 "(engineReadBlock.blocked && engineReadBlock.builtin) || (keyRejectedByRequest && requestRejectedKeyIsBuiltin && !readsOverridden)")
                    && sourceHas(stats, "var keyRejected: Bool { (keyRejectedByRequest && !readsOverridden) || engineReadBlock.blocked }")
                    && sourceHas(stats, "LastfmMirrorStatusWatcher.shared.$keyHealth")
                    && !sourceHas(stats, "$info"), true,
                    "只读被拒: 统计服务看只读请求那条线(key 结论文件 / 这边的请求),不看写入的状态文件;分得出被拒的是内置 key")
        let readBlockSub = sourceBody("private init()", in: stats)
        expectEqual(sourceHas(readBlockSub, "ConfigStore.shared.$lastfmScrobbleAPIKey.map { _ in () }")
                    && sourceHas(readBlockSub, "ConfigStore.shared.$lastfmAPIKey.map { _ in () }")
                    && sourceHas(readBlockSub, "self?.refreshEngineReadBlock()"), true,
                    "只读被拒: 换 / 清个人 key 当场按新 key 重算引擎结论,不等结论文件变")
        let tab = sourceText("lyrimuse/AccountLinkingTab.swift")
        expectEqual(sourceHas(tab, #"mirrorInfo.keyRejected ? L10n.t("需要 Last.fm Pro") : L10n.t("授权已失效")"#), true,
                    "key 被拒: 账号状态红标说要 Pro,不说授权失效")
        let profileActions = sourceBody("private var lastfmProfileActions: some View", in: tab)
        let keyRejectedActions = sourceBody("} else if mirrorStatus.info?.keyRejected == true {", in: profileActions)
        expectEqual(sourceHas(keyRejectedActions, "openLastfmPro()") && sourceHas(keyRejectedActions, "showLastfmDisconnectConfirm = true")
                    && !sourceHas(keyRejectedActions, "openLastfmWizard("), true,
                    "key 被拒: 账号那一行留着「断开…」,不给重新连接")
        expectEqual(sourceHas(profileActions, #"lastfmActionsWrapping { Button(L10n.t("重新登录")) { startLastfmBuiltinLogin() }"#)
                    && sourceHas(profileActions, #"lastfmActionsWrapping { Button(L10n.t("使用自己的 API Key")) { openLastfmWizard(builtin: false) }"#)
                    && sourceHas(profileActions, #"lastfmActionsWrapping { Button(L10n.t("了解 Last.fm Pro")) { openLastfmPro() }"#)
                    && sourceHas(sourceBody("private func lastfmActionsWrapping<", in: tab), "ViewThatFits(in: .horizontal)")
                    && !sourceHas(profileActions, "lastfmStatusDot("), true,
                    "Last.fm 账号那一行: 只放动作、两颗放不下竖着排,状态点不在这里(在页头胶囊)")
        let chipHelp = sourceBody("private var labsChipHelp: String?", in: tab)
        expectEqual(sourceHas(chipHelp, "guard destination == .lastfm, lastfmConnected, let info = mirrorStatus.info else { return nil }")
                    && sourceHas(chipHelp, #"L10n.t("你的 API Key 没有开通 Pro，Last.fm 已停止接收。订阅 Pro 后自动恢复")"#)
                    && sourceHas(chipHelp, #"L10n.t("Last.fm 拒绝写入，Scrobble 已暂停，授权可能已在网站上被撤销")"#)
                    && sourceHas(sourceBody("private var labsStatusChip: some View", in: tab), #".help(labsChipHelp ?? "")"#), true,
                    "Last.fm 页头胶囊: 被拒、授权失效时悬停看原因和出路")
        expectEqual(sourceHas(sourceBody("private func lastfmProNote(", in: tab), ".keepingLastfmTermsTogether")
                    && sourceHas(sourceBody("private func lastfmStatusDot(", in: tab), "Text(text.keepingLastfmTermsTogether)"), true,
                    "Last.fm 说明文字: API Key / Last.fm Pro 折行时不拆开")
        // 说明整段是次要色,链接要自己写回链接色,不然跟着变灰。
        expectEqual(sourceHas(sourceBody("private func lastfmProNote(", in: tab),
                              #"Button(L10n.t("赞助")) { openLyrimuseSponsorPage() } .buttonStyle(.link) .foregroundStyle(Color(nsColor: .linkColor))"#), true,
                    "Last.fm 说明文字: 「赞助」是链接色,不被整段的次要色盖灰")
        let notifier = sourceText("lyrimuse/Settings/LastfmMirrorNotifier.swift")
        expectEqual(sourceHas(notifier, "info.keyRejected ? .keyRejected : .authRevoked") && sourceHas(notifier, #"L10n.t("Last.fm 拒绝了 API Key")"#), true,
                    "key 被拒: 系统通知分文案")
        expectEqual(sourceHas(notifier, "info.ownKeyNeedsRelogin ? .relogin : info.builtinKeyRejected ? .builtinKeyRejected")
                    && sourceHas(notifier, #"L10n.t("重新登录 Last.fm 以继续 Scrobble")"#)
                    && sourceHas(notifier, #"L10n.t("Scrobble 已暂停，内置 API Key 开通 Pro 后自动恢复")"#), true,
                    "key 被拒: 自己的 key 被拒(能改用内置的)和内置 key 被拒各有一条通知,先于笼统的 key 被拒判")
        let section = sourceText("lyrimuse/LastfmStatsSection.swift")
        expectEqual(sourceHas(section, "if stats.keyRejected {")
                    && sourceHas(sourceText("lyrimuse/UI/RecentListensPanel.swift"), "private var showsLocal: Bool { stats.showsLocalFallback }")
                    && sourceHas(sourceText("lyrimuse/Settings/ListeningStatsHub.swift"),
                                 "var showsLocalFallback: Bool { LastfmLocalRecent.source(readsBlocked: keyRejected) == .local }"),
                    true, "key 被拒: 统计页给出说明,最近播放改列本机上传的记录(判据在 Last.fm 那一份数据源上)")
        let notice = sourceBody("private var keyRejectedNotice: some View", in: section)
        expectEqual(sourceHas(notice, "LastfmReadsNeedProRow()")
                    && sourceHas(notice, "} else if stats.readsUseBuiltinKey {") && sourceHas(notice, "LastfmReadsUseBuiltinRow()")
                    && !sourceHas(notice, ".padding("), true,
                    "只读被拒: 统计页说明卡跟账号建议页同一种卡,不再叠一层行距,哪把 key 被拒都同一张;改用内置 key 时换告知那条")
        let suggestionsSource = sourceText("lyrimuse/Settings/LastfmAccountSuggestions.swift")
        let readsRow = sourceBody("struct LastfmReadsNeedProRow: View {", in: suggestionsSource)
        expectEqual([sourceHas(readsRow, #"title: L10n.t("统计类功能需要 Last.fm Pro")"#),
                     sourceHas(readsRow, #"detail: hasBuiltinKey ? L10n.t("Scrobble 照常，内置 API Key 靠赞助开通 Pro 后自动恢复")"#)
                        && sourceHas(readsRow, #": L10n.t("你的 API Key 未开通 Pro，统计类功能已暂停，Scrobble 照常。订阅 Pro 后自动恢复")"#),
                     sourceHas(readsRow, #"if hasBuiltinKey { Button(L10n.t("赞助")) { openLyrimuseSponsorPage() } .settingsProminentGlassButton(tint: .accentColor) }"#)
                        && sourceHas(readsRow, #"} Button(L10n.t("了解 Last.fm Pro")) { openLastfmPro() }"#)
                        && sourceCount(readsRow, "Button(L10n.t(") == 2,
                     sourceHas(readsRow, "var hasBuiltinKey = LastfmAppKeys.builtin != nil")
                        && !sourceHas(readsRow, "requestLastfmWizard") && !sourceHas(readsRow, "builtinAlsoRejected"),
                     sourceHas(sourceBody("func openLyrimuseSponsorPage()", in: suggestionsSource),
                               "ExternalOpener.open(FeedbackLinks.donatePageURL(language: L10n.current))")],
                    [true, true, true, true, true],
                    "只读被拒: 统计、榜单两段顶部同一张 Pro 卡:标题说要 Pro,说明写 Scrobble 照常、内置 key 靠赞助开通后恢复;右边「赞助」强调色玻璃按钮 + 「了解 Last.fm Pro」;没内置 key 的构建只写个人 key 那句、不显示赞助")
        // 均衡折行:按字宽 1pt、空格 1pt 的贪心折行模拟文字排版,行高 10pt。
        func greedyLines(_ words: [String], _ width: CGFloat) -> [String] {
            var lines: [String] = []
            var cur = ""
            for w in words {
                let next = cur.isEmpty ? w : cur + " " + w
                if CGFloat(next.count) <= width || cur.isEmpty { cur = next } else { lines.append(cur); cur = w }
            }
            if !cur.isEmpty { lines.append(cur) }
            return lines
        }
        let balanceWords = "Scrobbling continues; stats resume automatically once sponsors fund Pro for the built-in API key"
            .split(separator: " ").map(String.init)
        let balanceNatural = CGFloat(balanceWords.joined(separator: " ").count)
        var balanceRows: [[Bool]] = []
        for available in [50, 60, 70, 90, 60.5, 71.25, 89.75] as [CGFloat] {
            let greedy = greedyLines(balanceWords, available)
            var calls = 0
            guard let w = BalancedLineWidth.width(available: available, naturalWidth: balanceNatural, height: {
                calls += 1
                return calls > 40 ? 0 : CGFloat(greedyLines(balanceWords, $0).count) * 10
            }), calls <= 40 else {
                balanceRows.append([false]); continue
            }
            let balanced = greedyLines(balanceWords, w)
            let lengths = balanced.map(\.count)
            balanceRows.append([w <= available, balanced.count == greedy.count,
                                greedyLines(balanceWords, w - 1).count > greedy.count,
                                (lengths.max() ?? 0) - (lengths.min() ?? 0) <= (lengths.max() ?? 0) / 2,
                                balanced.last!.split(separator: " ").count >= 2])
        }
        expectEqual(balanceRows, Array(repeating: [true, true, true, true, true], count: 7),
                    "均衡折行: 行数不变、再窄 1pt 就多一行;各行长短接近,末行至少两个词;宽度带小数也在 40 次量高内收住")
        expectEqual([BalancedLineWidth.width(available: 200, naturalWidth: balanceNatural, height: { _ in 10 }) == nil,
                     BalancedLineWidth.width(available: .infinity, naturalWidth: balanceNatural, height: { _ in 10 }) == nil,
                     BalancedLineWidth.width(available: 0, naturalWidth: balanceNatural, height: { _ in 10 }) == nil],
                    [true, true, true], "均衡折行: 一行放得下、宽度无穷或为 0 时照原样排")
        var tightCalls = 0
        let tight = BalancedLineWidth.width(available: 100.5, naturalWidth: 150) {
            tightCalls += 1
            return tightCalls > 40 || $0 >= 100.5 ? 10 : 20
        }
        expectEqual([tight == 100.5, tightCalls <= 40], [true, true],
                    "均衡折行: 一点都窄不了(给的宽度带小数)时原样返回,二分不原地打转")
        let rowLayout = sourceBody("struct LastfmSuggestionRowLayout<Actions: View>: View {", in: suggestionsSource)
        let balancedLayout = sourceBody("struct SettingsBalancedLines: Layout {", in: sourceText("lyrimuse/Settings/SettingsDesignSystem.swift"))
        expectEqual([sourceHas(sourceBody("private var detailText: some View", in: rowLayout),
                               "SettingsBalancedLines { Text(detail.keepingLastfmTermsTogether)"),
                     sourceHas(balancedLayout, "BalancedLineWidth.width(available: width, naturalWidth: text.sizeThatFits(.unspecified).width)")
                        && sourceCount(balancedLayout, "balancedWidth(") == 3],
                    [true, true],
                    "均衡折行: 账号建议 / Pro 卡的说明走 SettingsBalancedLines,量和放用同一个宽度")
        let useBuiltinRow = sourceBody("struct LastfmReadsUseBuiltinRow: View", in: suggestionsSource)
        expectEqual(sourceHas(useBuiltinRow, #"L10n.t("统计已改用内置 API Key")"#)
                    && sourceHas(useBuiltinRow, #"L10n.t("你的 API Key 未开通 Pro，订阅后自动换回")"#), true,
                    "只读被拒: 个人 key 被拒、内置的能用时只告知统计已改用内置 key")
        let statsService = sourceText("lyrimuse/Settings/LastfmStatsService.swift")
        expectEqual(sourceHas(statsService, "var readsUseBuiltinKey: Bool { !keyRejected && (engineReadBlock.fallback || (readsFellBackByRequest && !readsOverridden)) }")
                    && sourceHas(statsService, "var builtinAlsoRejected: Bool { keyRejected && !builtinKeyRejected && engineReadBlock.builtinAlsoRejected }")
                    && sourceHas(statsService, "(keyRejectedByRequest && !readsOverridden) || engineReadBlock.blocked"), true,
                    "只读被拒(契约): 改用内置 / 两把都被拒按引擎结论判,调试覆盖盖着时不看这边请求的真实结果")
        expectEqual(sourceHas(sourceBody("private func refreshEngineReadBlock() {", in: statsService),
                              "if let last = lastOwnReadKey, last != ownKey {\nif readsFellBackByRequest { readsFellBackByRequest = false }"), true,
                    "只读被拒(契约): 个人 key 换了 / 清空了就撤掉「统计已改用内置 key」,清空后请求全走内置 key、等不到复位那一次(12 章决策 123)")
        expectEqual([sourceHas(sourceBody("private func refreshEngineReadBlock() {", in: statsService),
                               "if keyRejectedByRequest { noteKeyRejection(false) }\n}\nlastOwnReadKey = ownKey"),
                     sourceHas(sourceBody("func resetAll() {", in: statsService), "noteKeyRejection(false)")],
                    [true, true], "只读歇着(契约): 换了 key、换了账号就撤掉这边被拒的标记,新 key / 新账号不跟着歇满一小时(12 章决策 168)")
        let statsSection = sourceText("lyrimuse/LastfmStatsSection.swift")
        expectEqual([sourceHas(statsSection, "static func pageInputWidth(totalPages: Int) -> CGFloat {\nCGFloat(max(4, String(max(totalPages, 1)).count)) * 7.5"),
                     sourceHas(statsSection, ".frame(width: Self.pageInputWidth(totalPages: stats.recentTotalPages))\n.settingsGlassTextField()")],
                    [true, true], "最近记录页码框: 宽度按总页数的位数,4 位以内 30pt,5 位页码放得下(12 章决策 125)")
        expectEqual(sourceHas(sourceText("lyrimuse/Settings/LastfmLoveModel.swift"), "await sendRead(apiKey: creds.readKey"), true,
                    "只读被拒(契约): 读喜欢状态跟统计同一把只读 key,个人 key 被拒时换内置的")
        let appKeys = sourceText("lyrimuse/Settings/LastfmAppKeys.swift")
        expectEqual(sourceHas(sourceBody("static func readKey(own: String) -> String", in: appKeys),
                              "LastfmKeyPolicy.readKey(own: own, builtin: builtin?.key, health: readHealth(own: own, now: Date()))"), true,
                    "只读被拒(契约): App 挑只读 key 时叠上这边刚撞上的个人 key 被拒")
        expectEqual(sourceHas(sourceText("lyrimuse/AccountLinkingTab.swift"),
                              ".onChange(of: LastfmKeyPolicy.verdictSignature(mirrorStatus.keyHealth)) { _, _ in backfill.refreshPending() }")
                    && sourceHas(sourceBody("func refreshPending()", in: sourceText("lyrimuse/Settings/ScrobbleBackfillService.swift")), "refreshQueued = true"), true,
                    "补交(契约): key 结论一变就重算「N 条收听状态未知」,正忙时忙完再算")
        let mirror = sourceText("lyrimuse/Settings/LastfmMirrorStatus.swift")
        expectEqual(sourceHas(mirror, "cached = decoded?.by == Info.legacyReadTag ? nil : decoded")
                    && !sourceHas(mirror, "blocksReads")
                    && !sourceHas(sourceText("lyrimuse/Settings/LastfmAppKeys.swift"), "chart.gettopartists")
                    && !sourceHas(tab, "probeBuiltinKeyIfStale"), true,
                    "只读被拒(契约): 状态文件只报写入,旧版读取路径写的不认;欢迎卡不再拿统计类接口探内置 key")
        let watcherSource = sourceText("lyrimuse/Settings/LastfmMirrorStatus.swift")
        expectEqual(sourceHas(sourceBody("private func publishBuiltinKeyState()", in: watcherSource), "builtinLogin")
                    && !sourceHas(sourceBody("private func publishBuiltinKeyState()", in: watcherSource), "keyHealth")
                    && sourceCount(sourceText("lyrimuse/Settings/LastfmAuthFlow.swift"), "LastfmMirrorStatusWatcher.shared.noteBuiltinLogin(rejected: true)") == 2
                    && sourceHas(sourceText("lyrimuse/Settings/LastfmAuthFlow.swift"), "if builtin { LastfmMirrorStatusWatcher.shared.noteBuiltinLogin(rejected: false) }"), true,
                    "只读被拒(契约): 欢迎卡给不给「登录 Last.fm」只看用内置 key 登录(auth.getToken / getSession)的结论,不看只读请求")
        let auth = sourceText("lyrimuse/Settings/LastfmAuthFlow.swift")
        expectEqual(sourceHas(sourceBody("static func message(for error: Error, builtin: Bool) -> String", in: auth),
                              #"if builtin, case .keyRejected? = error as? LastfmAuthError { return L10n.t("内置 API Key 还未开通 Pro，Last.fm 暂停接收 Scrobble。开通后自动恢复，Pro 会员可改用个人 API Key")"#)
                    && auth.components(separatedBy: "let message = LastfmAuthError.message(for: error, builtin: builtin)").count == 3, true,
                    "key 被拒: 连接向导用内置 key 登录被拒时说内置 key 没开通 Pro,不说「你的 API Key」")
    }

    // ---- 「Last.fm 账号建议」排哪几条(见 LastfmAccountSuggestion)----
    do {
        let spotify = LastfmSpotifyLink.PlayersRowHint.doubleScrobble
        func current(_ failure: String?, _ connected: Bool, _ revoked: Bool, _ rejected: Bool,
                     _ spotify: LastfmSpotifyLink.PlayersRowHint?, relogin: Bool = false,
                     builtin: Bool = false) -> [LastfmAccountSuggestion] {
            LastfmAccountSuggestion.current(connectFailure: failure, connected: connected, authRevoked: revoked,
                                            keyRejected: rejected, spotify: spotify, ownKeyNeedsRelogin: relogin,
                                            builtinKeyRejected: builtin)
        }
        expectEqual(current(nil, true, false, false, nil), [], "账号建议: 什么事都没有 → 没有建议")
        expectEqual(current("超时", false, false, false, nil), [.connectFailed("超时")], "账号建议: 连接失败,还没连上也要出")
        expectEqual(current("超时", true, true, false, nil), [.connectFailed("超时")], "账号建议: 连接失败和授权失效只出一条重新连接")
        expectEqual(current(nil, true, true, false, nil), [.authRevoked], "账号建议: 授权失效")
        expectEqual(current(nil, false, true, false, nil), [], "账号建议: 断开后留下的状态文件不算")
        expectEqual(current(nil, true, false, false, spotify), [.spotify(spotify)], "账号建议: Spotify 那条")
        expectEqual(current(nil, true, true, false, spotify), [.authRevoked, .spotify(spotify)], "账号建议: 要紧的在前")
        expectEqual(current(nil, true, false, true, nil), [.keyRejected], "账号建议: key 被拒,出 Pro 那条而不是重新连接")
        expectEqual(current(nil, true, true, true, nil), [.keyRejected], "账号建议: key 被拒压过授权失效")
        expectEqual(current(nil, false, false, true, nil), [], "账号建议: 断开后留下的 key 被拒不算")
        expectEqual(current(nil, true, false, true, nil, relogin: true), [.relogin],
                    "账号建议: 自己的 key 被拒、内置的能用 → 重新登录,不出 Pro 那条")
        expectEqual(current(nil, true, false, true, nil, builtin: true), [.builtinKeyRejected],
                    "账号建议: 被拒的是内置 key → 内置 key 暂未开通 Pro")
        expectEqual(current("超时", true, false, true, nil, relogin: true), [.connectFailed("超时")],
                    "账号建议: 连接失败仍压过重新登录")
        expectEqual(current(nil, false, false, true, nil, relogin: true), [], "账号建议: 断开后留下的不算")
    }

    // ---- 侧栏身份区 Last.fm 那一行的异常提示:哪一种、什么等级(见 LastfmAccountAlert / LastfmRetryQueue,14 章决策 308)----
    do {
        func alert(connected: Bool = true, revoked: Bool = false, rejected: Bool = false, relogin: Bool = false,
                   builtin: Bool = false, scrobbling: Bool = true, backlog: Int = 0, reads: Bool = false) -> LastfmAccountAlert? {
            LastfmAccountAlert.current(connected: connected, authRevoked: revoked, keyRejected: rejected,
                                       ownKeyNeedsRelogin: relogin, builtinKeyRejected: builtin, scrobbling: scrobbling,
                                       scrobbleBacklog: backlog, readsBlocked: reads)
        }
        expectEqual(alert(), nil, "侧栏提示: 一切正常不挂")
        expectEqual(alert(connected: false, revoked: true, rejected: true, backlog: 3, reads: true), nil,
                    "侧栏提示: 没连账号不挂(断开后留下的状态文件、队列都不算)")
        expectEqual(alert(revoked: true), .authRevoked, "侧栏提示: 授权失效")
        expectEqual(alert(rejected: true), .keyRejected, "侧栏提示: 写入用的个人 key 被拒")
        expectEqual(alert(revoked: true, rejected: true), .keyRejected, "侧栏提示: key 被拒压过授权失效(同账号建议)")
        expectEqual(alert(rejected: true, relogin: true), .relogin, "侧栏提示: 个人 key 被拒、内置能用 → 重新登录")
        expectEqual(alert(rejected: true, builtin: true), .builtinKeyRejected, "侧栏提示: 写入用的内置 key 被拒")
        expectEqual(alert(relogin: true, builtin: true), nil, "侧栏提示: 没被拒时细分标记不算")
        expectEqual(alert(backlog: 4), .scrobbleBacklog(4), "侧栏提示: 待重发积压,带条数")
        expectEqual(alert(scrobbling: false, backlog: 4), nil, "侧栏提示: Scrobble 开关关着时积压不算")
        expectEqual(alert(reads: true), .readsNeedPro, "侧栏提示: 只读请求全被拒 → 统计暂停")
        expectEqual(alert(revoked: true, backlog: 4, reads: true), .authRevoked, "侧栏提示: 要动手的压过降级")
        expectEqual(alert(backlog: 2, reads: true), .scrobbleBacklog(2), "侧栏提示: 积压先于统计暂停")
        let all: [LastfmAccountAlert] = [.authRevoked, .keyRejected, .relogin, .builtinKeyRejected, .scrobbleBacklog(1), .readsNeedPro]
        expectEqual(all.map(\.level), [.actionNeeded, .actionNeeded, .actionNeeded, .actionNeeded, .degraded, .degraded],
                    "侧栏提示: Scrobble 停了的四种要动手,积压和统计暂停只是降级")
        expectEqual(Set(all.map(\.id)).count, all.count, "侧栏提示: 每种的名字不重")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let t = Int64(now.timeIntervalSince1970)
        let stuck = Int64(LastfmRetryQueue.stuckAfter)
        expectEqual(LastfmRetryQueue.decode(nil), [], "待重发队列: 文件不在 → 空")
        expectEqual(LastfmRetryQueue.decode(Data("not json".utf8)), [], "待重发队列: 读不出 → 空")
        let file = #"[{"user":"khalilchan3","timestamp":1,"artist":"a","title":"b","queued_at":1799990000},{"user":"other","timestamp":2,"artist":"a","title":"c","queued_at":1799990001}]"#
        expectEqual(LastfmRetryQueue.decode(Data(file.utf8)),
                    [.init(user: "khalilchan3", queuedAt: 1_799_990_000, timestamp: 1, artist: "a", title: "b"),
                     .init(user: "other", queuedAt: 1_799_990_001, timestamp: 2, artist: "a", title: "c")],
                    "待重发队列: 按引擎 lfmRetryItem 的字段名解")
        expectEqual(LastfmRetryQueue.decode(Data(#"[{"user":"u","queued_at":5}]"#.utf8)), [.init(user: "u", queuedAt: 5)],
                    "待重发队列: 收听那几项缺了照样解")
        let fresh = [LastfmRetryQueue.Entry(user: "khalilchan3", queuedAt: t - 60)]
        expectEqual(LastfmRetryQueue.backlog(fresh, user: "KhalilChan3", now: now), 0, "待重发队列: 刚入队、下一轮就交的不算积压")
        let old = [LastfmRetryQueue.Entry(user: "khalilchan3", queuedAt: t - stuck),
                   LastfmRetryQueue.Entry(user: "khalilchan3", queuedAt: t - 5),
                   LastfmRetryQueue.Entry(user: "someone", queuedAt: t - stuck * 10)]
        expectEqual(LastfmRetryQueue.backlog(old, user: " KhalilChan3 ", now: now), 2,
                    "待重发队列: 最早一条排满 stuckAfter 就算,条数只数当前账号(不分大小写、去空白)")
        expectEqual(LastfmRetryQueue.backlog(Array(old.dropFirst()), user: "khalilchan3", now: now), 0,
                    "待重发队列: 别的账号排得再久也不算")
        expectEqual(LastfmRetryQueue.backlog(old, user: "", now: now), 0, "待重发队列: 没有账号名不算")
    }

    // ---- 「最近记录」在只读请求用不了时列本机上传的记录(LastfmLocalRecent,见 12 章决策 121)----
    do {
        expectEqual(LastfmLocalRecent.source(readsBlocked: false), .lastfm, "本机记录: 读接口能用时照旧列 Last.fm 的")
        expectEqual(LastfmLocalRecent.source(readsBlocked: true), .local, "本机记录: 只读请求都被拒时列本机记录")

        expectEqual(LastfmLocalRecent.decode(nil), [], "本机记录: 文件不在 → 空")
        expectEqual(LastfmLocalRecent.decode(Data("[{".utf8)), [], "本机记录: 读不出 → 空")
        let file = #"[{"user":"khalilchan3","timestamp":300,"artist":"A","title":"T3","album":"Al","local_artist":"A feat. B","at":301},{"user":"other","timestamp":200,"artist":"X","title":"Y","at":201}]"#
        let decoded = LastfmLocalRecent.decode(Data(file.utf8))
        expectEqual(decoded, [.init(user: "khalilchan3", timestamp: 300, artist: "A", title: "T3", album: "Al", localArtist: "A feat. B"),
                              .init(user: "other", timestamp: 200, artist: "X", title: "Y")],
                    "本机记录: 按引擎 lastfmScrobbledItem 的字段名解")

        let scrobbled: [LastfmLocalRecent.Entry] = [
            .init(user: "khalilchan3", timestamp: 300, artist: "A", title: "T3", album: "Al", localArtist: "A feat. B"),
            .init(user: "KhalilChan3", timestamp: 100, artist: "A", title: "T1"),
            .init(user: "other", timestamp: 250, artist: "X", title: "Theirs"),
            .init(user: "khalilchan3", timestamp: 0, artist: "A", title: "no time"),
            .init(user: "khalilchan3", timestamp: 90, artist: "A", title: ""),
        ]
        let pending: [LastfmRetryQueue.Entry] = [
            .init(user: "khalilchan3", queuedAt: 400, timestamp: 350, artist: "B", title: "Waiting", album: ""),
            .init(user: "khalilchan3", queuedAt: 400, timestamp: 300, artist: "A", title: "T3"),
            .init(user: "other", queuedAt: 400, timestamp: 360, artist: "X", title: "Their pending"),
            .init(user: "khalilchan3", queuedAt: 400),
        ]
        let rows = LastfmLocalRecent.rows(scrobbled: scrobbled, pending: pending, user: " KhalilChan3 ")
        expectEqual(rows.map(\.title), ["Waiting", "T3", "T1"],
                    "本机记录: 只列当前账号(不分大小写、去空白),从新到旧,缺时刻或歌名的不列,换账号不串")
        expectEqual(rows.map(\.status), [.pending, .scrobbled, .scrobbled], "本机记录: 待重发的标出来,同一时刻同一首以已收下为准")
        expectEqual([rows[1].coverArtist, rows[1].coverTitle, rows[1].album ?? "-"], ["A feat. B", "T3", "Al"],
                    "本机记录: 封面按改写前的写法查,没有改写就用上送写法")
        expectEqual(rows[0].album, nil, "本机记录: 空专辑当没有")
        expectEqual(LastfmLocalRecent.rows(scrobbled: scrobbled, pending: pending, user: ""), [], "本机记录: 没有账号名时为空")
        expectEqual(LastfmLocalRecent.rows(scrobbled: scrobbled, pending: pending, user: "other").map(\.title), ["Their pending", "Theirs"],
                    "本机记录: 换成另一个账号只列那个账号的")

        let many = (1...(LastfmLocalRecent.perUserLimit + 25)).map {
            LastfmLocalRecent.Entry(user: "u", timestamp: Int64($0), artist: "A", title: "T\($0)")
        }
        let capped = LastfmLocalRecent.rows(scrobbled: many, pending: [], user: "u")
        expectEqual([capped.count, Int(capped.first?.timestamp ?? 0), Int(capped.last?.timestamp ?? 0)],
                    [LastfmLocalRecent.perUserLimit, LastfmLocalRecent.perUserLimit + 25, 26],
                    "本机记录: 最多列 perUserLimit 行,留最新的")

        // 统计卡的本机数(12 章决策 122):今天 = 今天零点起,近 7 天 = 今天和前 6 个自然日,同 IdleListeningStats.lastSevenDays。
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 15))!
        let todayStart = cal.startOfDay(for: now)
        func uts(_ d: Date, _ offset: TimeInterval = 0) -> Int64 { Int64(d.timeIntervalSince1970 + offset) }
        let weekStart = cal.date(byAdding: .day, value: -6, to: todayStart)!
        let counted: [LastfmLocalRecent.Entry] = [
            .init(user: "u", timestamp: uts(todayStart), artist: "A", title: "today 00:00"),
            .init(user: "u", timestamp: uts(now, -60), artist: "A", title: "today 14:59"),
            .init(user: "u", timestamp: uts(todayStart, -1), artist: "A", title: "yesterday 23:59:59"),
            .init(user: "u", timestamp: uts(weekStart), artist: "A", title: "6 days ago 00:00"),
            .init(user: "u", timestamp: uts(weekStart, -1), artist: "A", title: "7 days ago 23:59:59"),
            .init(user: "U ", timestamp: uts(now, -120), artist: "A", title: "same account other case"),
            .init(user: "other", timestamp: uts(now, -30), artist: "X", title: "other account"),
            .init(user: "u", timestamp: uts(now, -90), artist: "A", title: ""),
            .init(user: "u", timestamp: uts(now, -60), artist: "A", title: "today 14:59"),
        ]
        let c = LastfmLocalRecent.counts(scrobbled: counted, user: " U", now: now, calendar: cal)
        expectEqual(c, .init(today: .init(value: 3), week: .init(value: 5)),
                    "本机数: 今天零点算今天、前一秒算昨天;近 7 天含第 6 天零点、不含第 7 天;同账号不分大小写,别的账号、缺歌名、重复条不算")
        expectEqual(LastfmLocalRecent.counts(scrobbled: counted, user: "other", now: now, calendar: cal),
                    .init(today: .init(value: 1), week: .init(value: 1)), "本机数: 换账号只数那个账号的")
        expectEqual(LastfmLocalRecent.counts(scrobbled: counted, user: "", now: now, calendar: cal), .zero, "本机数: 没有账号名时为 0")
        let fullWeek = (0..<LastfmLocalRecent.perUserLimit).map {
            LastfmLocalRecent.Entry(user: "u", timestamp: uts(now, -Double($0) * 600), artist: "A", title: "T\($0)")
        }
        let fc = LastfmLocalRecent.counts(scrobbled: fullWeek, user: "u", now: now, calendar: cal)
        expectEqual([fc.today.value, fc.week.value], [91, LastfmLocalRecent.perUserLimit], "本机数: 到上限时照数")
        expectEqual([fc.today.atLeast, fc.week.atLeast], [false, true],
                    "本机数: 到上限、最旧一条仍在近 7 天里 → 近 7 天写成 200+;今天的窗口在最旧一条之后,数是全的")
        let notFull = Array(fullWeek.dropLast())
        expectEqual(LastfmLocalRecent.counts(scrobbled: notFull, user: "u", now: now, calendar: cal).week,
                    .init(value: LastfmLocalRecent.perUserLimit - 1), "本机数: 没到上限不带 +")
        let fullOld = fullWeek.enumerated().map { i, e in
            i < 10 ? e : LastfmLocalRecent.Entry(user: "u", timestamp: uts(weekStart, -Double(i) * 60), artist: "A", title: e.title)
        }
        expectEqual(LastfmLocalRecent.counts(scrobbled: fullOld, user: "u", now: now, calendar: cal).week, .init(value: 10),
                    "本机数: 到上限但最旧一条已在近 7 天之外 → 数是全的,不带 +")
        expectEqual(LastfmLocalRecent.counts(scrobbled: fullWeek + [.init(user: "v", timestamp: uts(now), artist: "A", title: "x")],
                                             user: "v", now: now, calendar: cal).week, .init(value: 1),
                    "本机数: 别的账号到了上限不影响这个账号")

        let p2 = LastfmLocalRecent.page(capped, page: 2, pageSize: 20)
        expectEqual([p2.rows.count, p2.page, p2.totalPages, Int(p2.rows.first?.timestamp ?? 0)],
                    [20, 2, LastfmLocalRecent.perUserLimit / 20, LastfmLocalRecent.perUserLimit + 5], "本机记录: 翻页")
        expectEqual([LastfmLocalRecent.page(capped, page: 99, pageSize: 20).page, LastfmLocalRecent.page([], page: 3, pageSize: 20).page,
                     LastfmLocalRecent.page([], page: 3, pageSize: 20).totalPages], [10, 1, 1], "本机记录: 页码越界夹回")

        expectEqual(LastfmLocalRecent.applying(nil, to: rows), rows, "本机记录: 没盖就原样")
        expectEqual(LastfmLocalRecent.applying(.empty, to: rows), [], "本机记录: 盖成空")
        expectEqual(LastfmLocalRecent.applying(.pending(2), to: Array(rows.dropFirst())).map(\.status), [.pending, .pending],
                    "本机记录: 盖成最新几行待重发")

        func sourceText(_ path: String) -> String {
            (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let section = sourceText("lyrimuse/LastfmStatsSection.swift")
        expectEqual(sourceHas(sourceBody("private var recentCard: some View {", in: section),
                              "switch LastfmLocalRecent.source(readsBlocked: stats.keyRejected) {\ncase .lastfm: lastfmRecentCard\ncase .local: localRecentCard"),
                    true, "本机记录(契约): 最近记录卡按统计页同一个判据(keyRejected)切数据来源")
        let store = sourceText("lyrimuse/Settings/LastfmLocalRecentStore.swift")
        expectEqual(sourceHas(store, "LyrimusePaths.configFile(LastfmLocalRecent.fileName)")
                    && sourceHas(store, "let user = lastfmDisplayName(config: ConfigStore.shared)")
                    && sourceHas(store, "LastfmLocalRecent.rows(scrobbled: fileEntries, pending: LastfmMirrorStatusWatcher.shared.retryQueue,\nuser: user)"),
                    true, "本机记录(契约): 读引擎那份文件,待重发取侧栏提示同一份队列,账号同侧栏提示")
        expectEqual(sourceHas(store, ": preview == .empty ? .zero : LastfmLocalRecent.counts(scrobbled: fileEntries, user: user, now: Date())")
                    && sourceHas(sourceBody("func refresh() {", in: store), "self.publish()"), true,
                    "本机数(契约): 跟列表同一份文件、同一个账号,只数已收下的,每次 refresh 读完按此刻重算(跨零点)")
        // 统计卡:读接口用不了时今天、近 7 天填本机数,总数保持「—」,不画「加载失败 重试」;能读时照旧读 Last.fm。
        let statsCard = sourceBody("private var statsCard: some View {", in: section)
        expectEqual(sourceHas(section, "private var localStats: Bool { LastfmLocalRecent.source(readsBlocked: stats.keyRejected) == .local }")
                    && sourceHas(statsCard, "if localStats {\nstatCell(count: localRecent.counts?.today, label: L10n.t(\"今天\"))")
                    && sourceHas(statsCard, "statCell(count: localRecent.counts?.week, label: L10n.t(\"近 7 天\"))")
                    && sourceHas(statsCard, "} else {\nstatCell(value: stats.overview?.today, label: L10n.t(\"今天\"))")
                    && sourceHas(statsCard, "statCell(value: weekValue, label: L10n.t(\"近 7 天\"))")
                    && sourceHas(statsCard, "statCell(value: localStats ? nil : stats.overview?.total, label: L10n.t(\"总 Scrobble\"))")
                    && sourceHas(statsCard, "if stats.baselineFailed, stats.overview == nil, !localStats {"), true,
                    "本机数(契约): 统计卡按 keyRejected 切本机数,总数保持「—」,读接口用不了时不画重试")
        let countCell = sourceBody("private func statCell(count: LastfmLocalRecent.Count?, label: String) -> some View {", in: section)
        let localLabel = sourceBody("struct LastfmLocalStatLabel: View {", in: section)
        expectEqual(sourceHas(countCell, #"$0.value.formatted() + ($0.atLeast ? "+" : "")"#)
                    && sourceHas(countCell, "LastfmLocalStatLabel(text: label, font: .caption)")
                    && sourceHas(localLabel, #"Text(L10n.t("本机"))"#) && sourceHas(localLabel, #".help(L10n.t("本机上传的收听"))"#),
                    true, "本机数(契约): 到上限写成「N+」,标签后挂「本机」小标签")
        // 停播页「收听总览」:同一个判据,读不了时今天、近 7 天填本机数、挂同一个小标签,累计「—」,环比、日均、走势图不画;
        // 能读时三格照旧读 Last.fm。
        let idleSource = sourceText("lyrimuse/UI/IdleStandbyView.swift")
        let overview = idleSource.components(separatedBy: "private struct IdleOverviewCard: View {").dropFirst().first ?? ""
        let overviewBody = sourceBody("var body: some View {", in: overview)
        let overviewNumbers = sourceBody("private func numbers(spacing: CGFloat, compactTotal: Bool) -> some View {", in: overview)
        expectEqual(sourceHas(overview, "private var localStats: Bool { stats.showsLocalFallback }")
                    && sourceHas(overviewNumbers, "if localStats {\nbigStat(count: localRecent.counts?.week, label: L10n.t(\"近 7 天\"))\nbigStat(value: nil, label: L10n.t(\"累计\"))\nbigStat(count: localRecent.counts?.today, label: L10n.t(\"今天\"))")
                    && sourceHas(overviewNumbers, "} else {\nbigStat(text: weekValue.map {")
                    && sourceHas(overviewNumbers, "bigStat(value: stats.overview?.total, label: compactTotal ? L10n.t(\"累计\") : totalLabel)\nbigStat(value: stats.overview?.today, label: L10n.t(\"今天\"), dim: true)")
                    && sourceHas(overviewBody, ".task(id: localStats) {\nif localStats { localRecent.refresh() }")
                    && sourceHas(overview, "} else if !localStats, stats.hasDailyCounts, !series.isEmpty, series.contains(where: { $0 > 0 }) {\ntrendChart(height: height)")
                    && sourceHas(sourceBody("private var artists: [ListeningChartEntry] {", in: overview), "guard !localStats,"),
                    true, "本机数(契约): 停播页收听总览按 keyRejected 切本机数,累计保持「—」,不写环比、日均,不画走势图和「你的常听」")
        let overviewCount = sourceBody("private func bigStat(count: LastfmLocalRecent.Count?, label: String) -> some View {", in: overview)
        expectEqual(sourceHas(overviewCount, #"Self.grouped($0.value) + ($0.atLeast ? "+" : "")"#)
                    && sourceHas(overviewCount, "LastfmLocalStatLabel(text: label, font: .system(size: 11), alignment: .leading)"),
                    true, "本机数(契约): 停播页收听总览到上限写成「N+」,挂同一个「本机」小标签")
        // 停播页、歌词窗口的「播放记录」(RecentListensPanel,两处连着账号时都挂它)按同一个判据列本机记录。
        let panel = sourceText("lyrimuse/UI/RecentListensPanel.swift").components(separatedBy: "struct PendingListensPanel: View {")[0]
        let panelBody = sourceBody("var body: some View {", in: panel)
        expectEqual(sourceHas(panel, "private var showsLocal: Bool { stats.showsLocalFallback }")
                    && sourceHas(panelBody, "if showsLocal {\nlet paged = LastfmLocalRecent.page(localRecent.rows, page: localPage, pageSize: LastfmStatsService.recentPageSize)\nlocalContent(paged.rows)")
                    && sourceHas(panelBody, "} else {\nGroup {\nif style == .albums { albumWall } else { content }")
                    && sourceHas(sourceBody("private var items: [Item] {", in: panel), "stats.recent.filter")
                    && sourceHas(sourceBody("private func localRow(_ row: LastfmLocalRecent.Row) -> some View {", in: panel),
                                 "CachedImage(url: localRecent.displayCoverURL(for: row))")
                    && sourceHas(panelBody, ".background { if showsLocal { WindowPoll(\"recent-local\", every: 5) { localRecent.refresh() } } }"),
                    true, "本机记录(契约): 播放记录面板能读时列 Last.fm 的,读不了时列本机记录、5 秒盯一次文件,封面同设置页那张卡")
        let localRowBody = sourceBody("private func localRow(_ row: LastfmLocalRecent.Row) -> some View {", in: panel)
        expectEqual(sourceHas(localRowBody, "if row.status == .pending {") && sourceHas(localRowBody, #".help(L10n.t("等待重发"))"#)
                    && !sourceHas(localRowBody, "第 %@ 次"), true, "本机记录(契约): 面板里待重发的行挂图标,没有「第 N 次」")
        let idle = sourceText("lyrimuse/UI/IdleStandbyView.swift")
        let window = sourceText("lyrimuse/UI/LyricsWindowView.swift")
        expectEqual(sourceHas(idle, "if hub.source != nil {\nRecentListensPanel(onOpenTrack: onOpenTrack)")
                    && sourceHas(window, "if hub.source != nil {\nRecentListensPanel(onOpenTrack: onOpenTrack, showsCard: false, onArtwork: onArtwork)"),
                    true, "本机记录(契约): 停播页右列和歌词窗口播放记录连着账号时都挂 RecentListensPanel,本机兜底跟着它走")
        let engine = sourceText("../../lyrimuse-engine/lastfmscrobbled.go")
        expectEqual(LastfmLocalRecent.fileName == "lyrimuse-lastfm-scrobbled.json"
                    && engine.contains("const lastfmScrobbledPerUser = \(LastfmLocalRecent.perUserLimit)")
                    && engine.contains(#"`json:"local_artist,omitempty"`"#) && engine.contains(#"`json:"timestamp"`"#), true,
                    "本机记录(契约): 文件名、条数上限、字段名跟引擎一致")
    }

    // ---- 侧栏身份区异常提示的接线(契约):只在连着时挂、悬停和旁白同一句、颜色按等级、点了进 Last.fm 页 ----
    do {
        func sourceText(_ path: String) -> String {
            (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let chrome = sourceText("lyrimuse/Settings/SettingsSidebarChrome.swift")
        let identity = sourceBody("struct LastfmIdentityRow: View {", in: chrome)
        expectEqual(sourceHas(identity, "Spacer(minLength: 0)\nif connected, let alert = alerts.alert {\nLastfmIdentityAlertBadge(alert: alert)\n}")
                    && sourceHas(identity, "@ObservedObject private var alerts = LastfmAccountAlertStore.shared"), true,
                    "侧栏提示(契约): 身份行连着账号时行尾挂提示")
        let badge = sourceBody("struct LastfmIdentityAlertBadge: View {", in: chrome)
        expectEqual(sourceHas(badge, ".background(Circle().fill(alert.tint))") && sourceHas(badge, ".help(alert.message)")
                    && sourceHas(badge, ".accessibilityLabel(alert.message)") && !sourceHas(badge, ".accessibilityHidden(true)"), true,
                    "侧栏提示(契约): 颜色按等级、悬停说明和旁白是同一句,不对旁白隐藏")
        expectEqual(sourceHas(identity, ".accessibilityElement(children: .combine)"), true,
                    "侧栏提示(契约): 整行合并朗读,提示那句接在副标题后面")
        let suggestions = sourceText("lyrimuse/Settings/LastfmAccountSuggestions.swift")
        let tint = sourceBody("var tint: Color {", in: suggestions)
        expectEqual(sourceHas(tint, "case .actionNeeded: return .red") && sourceHas(tint, "case .degraded: return .orange"), true,
                    "侧栏提示(契约): 要动手的红色、降级的橙色")
        let message = sourceBody("var message: String {", in: suggestions)
        expectEqual([#"case .authRevoked: return L10n.t("授权已失效，Scrobble 已暂停")"#,
                     #"case .keyRejected: return L10n.t("需要 Last.fm Pro，Scrobble 已暂停")"#,
                     #"case .relogin: return L10n.t("需重新登录，Scrobble 已暂停")"#,
                     #"case .builtinKeyRejected: return L10n.t("内置 API Key 未开通 Pro，Scrobble 已暂停")"#,
                     #"return String(format: L10n.plural("Scrobble 发送失败，%@ 首待重发", count: count), count.formatted())"#,
                     #"case .readsNeedPro: return L10n.t("统计类功能已暂停，Scrobble 照常")"#].allSatisfy { sourceHas(message, $0) }, true,
                    "侧栏提示(契约): 每种一句,先说是哪种问题,再说 Scrobble 怎样了")
        let store = sourceBody("final class LastfmAccountAlertStore: ObservableObject {", in: suggestions)
        expectEqual(sourceHas(store, "readsBlocked: LastfmStatsService.shared.keyRejected,")
                    && sourceHas(store, "scrobbling: FeatureSettingsStore.shared.lastfmMirrorScrobble,")
                    && sourceHas(store, "scrobbleBacklog: LastfmMirrorStatusWatcher.shared.scrobbleBacklog,")
                    && sourceHas(sourceText("lyrimuse/Settings/LastfmMirrorStatus.swift"),
                                 "var scrobbleBacklog: Int {\nLastfmRetryQueue.backlog(retryQueue, user: lastfmDisplayName(config: ConfigStore.shared), now: Date())")
                    && sourceHas(store, "watcher.$retryQueue.map")
                    && sourceHas(store, "stats.$engineReadBlock.map") && sourceHas(store, "stats.$keyRejectedByRequest.map")
                    && sourceHas(store, "Timer.publish(every: 60"), true,
                    "侧栏提示(契约): 统计暂停跟统计页同一个判据、积压按队列和账号算,时间一过也重判")
        let watcher = sourceText("lyrimuse/Settings/LastfmMirrorStatus.swift")
        expectEqual(sourceHas(sourceBody("func refresh() {", in: watcher), "let retry = LastfmMirrorStatus.retryEntries")
                    && sourceHas(watcher, "LyrimusePaths.configFile(LastfmRetryQueue.fileName)"), true,
                    "侧栏提示(契约): 待重发队列在后台随状态文件一起读")
        let settingsView = sourceText("lyrimuse/SettingsView.swift")
        expectEqual(sourceHas(settingsView, "Button { selection = .account(.lastfm) } label: {\nLastfmIdentityRow()"), true,
                    "侧栏提示(契约): 点身份行(含提示)进 Last.fm 页")
        expectEqual(sourceHas(settingsView, ".identitySubtitleWithAlert(LastfmIdentityRow.connectedSubtitle)"), true,
                    "侧栏提示(契约): 侧栏宽度按挂着提示算,冒出来时不跳")
        let w = SettingsSidebarWidth.fitting([.identitySubtitleWithAlert("Obliková adresa účtu Last.fm")], sizeMode: 0)
        let plain = SettingsSidebarWidth.fitting([.identitySubtitle("Obliková adresa účtu Last.fm")], sizeMode: 0)
        expectEqual(w - plain, 38, "侧栏提示: 留位 = 文字与提示之间两份 10pt 间距 + 18pt 提示")
        expectEqual(LastfmRetryQueue.fileName, "lyrimuse-lastfm-retry.json", "侧栏提示: 队列文件名跟引擎 lfmRetryPath 一致")
        let retryGo = sourceText("../../lyrimuse-engine/lfmretry.go")
        expectEqual(retryGo.contains(#"`json:"queued_at"`"#) && retryGo.contains(#"`json:"user"`"#)
                    && sourceText("../../lyrimuse-engine/backfillcli.go").contains(#"clientName+"-lastfm-retry.json""#), true,
                    "侧栏提示(契约): 引擎队列的字段名、文件名没变")
    }

    // ---- 内置 Last.fm key 的解码与只读请求挑哪把 key(见 LastfmBuiltinCredentials / LastfmKeyPolicy)----
    do {
        // 跟 lastfm-app-blob.py 和引擎 lastfmbuiltin_test.go 同一个向量,三处解码要一致。
        let vector = "nmefZecDvi3jVld8jZZFIGO+mkCRLz+V46T1hCMHtU65tZpOxaDWXxmr4vcjlyI9qD8HCZxw/IsXpAb7f0dnMqf7CFI="
        let fakeKey = "0123456789abcdef0123456789abcdef", fakeSecret = "fedcba9876543210fedcba9876543210"
        expectEqual(LastfmBuiltinCredentials.decode(Data(vector.utf8)), .init(key: fakeKey, secret: fakeSecret),
                    "内置 key: 解开生成脚本的向量")
        expectEqual(LastfmBuiltinCredentials.encode(key: fakeKey, secret: fakeSecret), vector, "内置 key: 编码同脚本")
        expectEqual(LastfmBuiltinCredentials.decode(Data((vector + "\n").utf8)) != nil, true, "内置 key: 末尾换行不碍事")
        expectEqual(LastfmBuiltinCredentials.decode(Data("v1\n\(fakeKey)\n\(fakeSecret)".utf8)), nil, "内置 key: 没混淆的明文不认")
        expectEqual(LastfmBuiltinCredentials.decode(Data(String(vector.dropLast(48)).utf8)), nil, "内置 key: 截断到 secret 之前的不认")
        expectEqual(LastfmBuiltinCredentials.decode(Data(LastfmBuiltinCredentials.encode(key: "a b", secret: "c").utf8)), nil,
                    "内置 key: 带空白的不认")
        // 同引擎 lastfmAppBlobAccountVector:带上 key 所属账号那一行。
        let accountVector = "nmefZecDvi3jVld8jZZFIGO+mkCRLz+V46T1hCMHtU65tZpOxaDWXxmr4vcjlyI9qD8HCZxw/IsXpAb7f0dnMqf7CFL9ckEaP87gTDOs9pM="
        expectEqual(LastfmBuiltinCredentials.decode(Data(accountVector.utf8)),
                    .init(key: fakeKey, secret: fakeSecret, account: "KhalilChan3"), "内置 key: 解开带账号的向量")
        expectEqual(LastfmBuiltinCredentials.encode(key: fakeKey, secret: fakeSecret, account: "KhalilChan3"), accountVector,
                    "内置 key: 带账号的编码同脚本")
        expectEqual(LastfmBuiltinCredentials.decode(Data(LastfmBuiltinCredentials.encode(key: "k", secret: "s", account: "").utf8)), nil,
                    "内置 key: 账号行为空的不认")
        expectEqual(LastfmBuiltinCredentials.decode(Data(LastfmBuiltinCredentials.encode(key: "k", secret: "s", account: "a b").utf8)), nil,
                    "内置 key: 账号带空白的不认")

        let own = "own-key", builtin = "builtin-key"
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let t = Int64(now.timeIntervalSince1970)
        func health(_ role: String, _ key: String, rejected: Bool, ago: Int64) -> [String: LastfmKeyHealth] {
            [role: LastfmKeyHealth(state: rejected ? "rejected" : "ok", at: t - ago, checked: t - ago,
                                   fp: LastfmKeyPolicy.fingerprint(key))]
        }
        let read = LastfmKeyPolicy.readKey
        expectEqual(LastfmKeyPolicy.fingerprint("abc"), "ba7816bf", "读 key: 指纹是 SHA-256 前 8 位,同引擎")
        expectEqual(read(own, nil, [:]), own, "读 key: 没有内置 key 只用自己的")
        expectEqual(read("", builtin, [:]), builtin, "读 key: 没填自己的用内置的")
        expectEqual(read(own, builtin, [:]), own, "读 key: 自己的优先")
        expectEqual(read(own, builtin, health("own", own, rejected: true, ago: 60)), builtin,
                    "读 key: 自己的刚被拒 → 改用内置的")
        expectEqual(read(own, builtin, health("own", own, rejected: true, ago: 3700)), builtin,
                    "读 key: 过了一小时结论仍是被拒 → 仍用内置的(App 不复探,引擎探通了结论才变),跟 readBlock 的 fallback 一致")
        expectEqual(read(own, builtin, health("own", own, rejected: false, ago: 60)), own, "读 key: 引擎探通了 → 换回自己的")
        expectEqual(read(own, builtin, health("own", "another", rejected: true, ago: 60)), own,
                    "读 key: 记的是另一把 key(用户换过)不认")
        var both = health("own", own, rejected: true, ago: 60)
        both.merge(health("builtin", builtin, rejected: true, ago: 60)) { a, _ in a }
        expectEqual(read(own, builtin, both), own, "读 key: 内置的也在被拒就仍用自己的")
        for (h, label) in [([String: LastfmKeyHealth](), "没有结论"), (health("own", own, rejected: true, ago: 3700), "个人 key 歇满一小时"),
                           (health("own", own, rejected: true, ago: 60), "个人 key 刚被拒"), (both, "两把都被拒"),
                           (health("builtin", builtin, rejected: true, ago: 60), "只有内置的被拒")] {
            let fallback = LastfmKeyPolicy.readBlock(own: own, builtin: builtin, health: h).fallback
            expectEqual(read(own, builtin, h) == builtin, fallback, "读 key: 用内置的 ⇔ 统计页说已改用内置 Key(\(label))")
        }
        // App 自己的请求刚撞上个人 key 被拒(结论文件里还没有):叠上去,一小时内改用内置的;结论文件里更新的结论为准。
        let here = (fp: LastfmKeyPolicy.fingerprint(own), at: now.addingTimeInterval(-60))
        let overlay = { (h: [String: LastfmKeyHealth], at: Date) in LastfmKeyPolicy.overlayOwnRejection(h, own: own, rejectedAt: here, now: at) }
        expectEqual(read(own, builtin, overlay([:], now)), builtin, "读 key: 这边刚撞上个人 key 被拒 → 改用内置的")
        expectEqual(read(own, builtin, overlay([:], now.addingTimeInterval(3600))), own, "读 key: 这边撞上的过了一小时不再算")
        expectEqual(read(own, builtin, overlay(health("own", own, rejected: false, ago: 0), now)), own,
                    "读 key: 结论文件里个人 key 比这边那次更新地探通了 → 用自己的")
        expectEqual(read(own, builtin, overlay(health("builtin", builtin, rejected: true, ago: 60), now)), own,
                    "读 key: 内置的也被拒时这边撞上的不换")
        expectEqual(LastfmKeyPolicy.overlayOwnRejection([:], own: "other", rejectedAt: here, now: now), [:],
                    "读 key: 这边撞上的是另一把 key 不叠")
        let ownHealth = health("own", own, rejected: true, ago: 30)
        expectEqual([LastfmKeyPolicy.overlayOwnRejection(ownHealth, own: own, rejectedAt: nil, now: now),
                     LastfmKeyPolicy.overlayOwnRejection([:], own: "", rejectedAt: here, now: now)], [ownHealth, [:]],
                    "读 key: 这边没撞上过、没填个人 key 时原样返回")
        let policySource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local/LastfmBuiltinCredentials.swift"), encoding: .utf8)) ?? ""
        let overlayBody = sourceBody("public static func overlayOwnRejection(", in: policySource)
        expectEqual(sourceHas(overlayBody, "guard !own.isEmpty, let r = rejectedAt, now.timeIntervalSince(r.at) < recheck, r.fp == fingerprint(own) else { return health }")
                        && sourceCount(overlayBody, "fingerprint(own)") == 1, true,
                    "读 key(契约): 没有被拒记录时不算指纹(每次挑 key 都走这里,一次 SHA-256)")
        // 设置页「N 条收听状态未知」跟着结论重算:只看 state 和指纹,checked 刷新不算变。
        let sig = LastfmKeyPolicy.verdictSignature
        expectEqual(sig(health("own", own, rejected: true, ago: 60)) == sig(health("own", own, rejected: true, ago: 600)), true,
                    "结论签名: 只刷新了 checked 不算变")
        expectEqual(sig(health("own", own, rejected: true, ago: 60)) == sig(health("own", own, rejected: false, ago: 60)), false,
                    "结论签名: 被拒 / 读得通翻转算变")
        expectEqual(sig(health("own", own, rejected: true, ago: 60)) == sig(health("own", "another", rejected: true, ago: 60)), false,
                    "结论签名: 换了 key 算变")
        // 只读请求被拒时换不换内置 key(统计、喜欢状态、喜欢列表共用):按真实应答走一遍。
        let rejected = { (status: Int, body: String) in LastfmErrorClassifier.readRejected(httpStatus: status, body: Data(body.utf8)) }
        let retry = { (r: Bool, used: String, fb: String?, again: Bool, over: Bool) -> String? in
            r ? LastfmKeyPolicy.readRetryKey(rejectedKey: used, builtinFallback: fb, alreadyRetried: again, overridden: over) : nil
        }
        expectEqual(retry(rejected(403, ""), own, builtin, false, false), builtin, "换 key: 403 不带码(认不出的 403)→ 换内置 key")
        expectEqual(retry(rejected(403, "<html>Forbidden</html>"), own, builtin, false, false), builtin, "换 key: 403 应答体不是 JSON → 换内置 key")
        expectEqual(retry(rejected(403, #"{"error":33,"message":"Pro Required"}"#), own, builtin, false, false), builtin, "换 key: 403 + 33 → 换")
        expectEqual(retry(rejected(200, #"{"error":10,"message":"Invalid API key"}"#), own, builtin, false, false), builtin, "换 key: 200 + 10 → 换")
        expectEqual(retry(rejected(403, #"{"error":6,"message":"Track not found"}"#), own, builtin, false, false), nil, "换 key: 403 带官方表里的码(6)不算被拒")
        expectEqual(retry(rejected(200, #"{"track":{"name":"x","userloved":"1"}}"#), own, builtin, false, false), nil, "换 key: 正常应答不换")
        expectEqual(retry(rejected(200, #"{"track":{"name":"Pro"},"message":"subscribe"}"#), own, builtin, false, false), nil,
                    "换 key: 200 不带 error 码的正常应答里出现 Pro / subscribe 不算被拒")
        expectEqual(retry(rejected(403, ""), own, builtin, false, true), nil, "换 key: 盖着 debug/lastfm-reads 不换")
        expectEqual(retry(rejected(403, ""), own, builtin, true, false), nil, "换 key: 已经换过一次不再换")
        expectEqual(retry(rejected(403, ""), own, nil, false, false), nil, "换 key: 内置 key 在结论里被拒(没有可换的)不换")
        expectEqual(retry(rejected(403, ""), builtin, builtin, false, false), nil, "换 key: 被拒的就是内置那把不换")
        // 只读请求那条线(统计类接口要 key 的所有者订 Pro):能用的 key 都被拒才算统计停了,被拒的那一路只走内置 key 时说内置。
        let block = { (o: String, b: String?, h: [String: LastfmKeyHealth]) in LastfmKeyPolicy.readBlock(own: o, builtin: b, health: h) }
        let builtinOnly = health("builtin", builtin, rejected: true, ago: 60)
        expectEqual(block("", builtin, builtinOnly), .init(blocked: true, builtin: true), "只读被拒: 只用内置 key、它被拒 → 统计停,说内置")
        expectEqual(block(builtin, builtin, builtinOnly), .init(blocked: true, builtin: true), "只读被拒: 个人 key 就是内置那把,同上")
        expectEqual(block("", builtin, [:]), .init(blocked: false, builtin: true), "只读被拒: 没有结论不算被拒")
        expectEqual(block("", builtin, health("builtin", builtin, rejected: false, ago: 60)), .init(blocked: false, builtin: true), "只读被拒: 内置 key 读得通")
        expectEqual(block(own, builtin, health("own", own, rejected: true, ago: 60)), .init(blocked: false, builtin: false, fallback: true),
                    "只读被拒: 个人 key 被拒、内置的没被拒 → 只读请求换内置的,统计照常,说已改用内置 key")
        expectEqual(block(own, builtin, health("own", own, rejected: true, ago: 3700)), .init(blocked: false, builtin: false, fallback: true),
                    "只读被拒: 个人 key 歇过一小时还记着被拒,内置的能用就不算停")
        var ownAndBuiltinOK = health("own", own, rejected: true, ago: 60)
        ownAndBuiltinOK.merge(health("builtin", builtin, rejected: false, ago: 60)) { a, _ in a }
        expectEqual(block(own, builtin, ownAndBuiltinOK), .init(blocked: false, builtin: false, fallback: true),
                    "只读被拒: 个人 key 被拒、内置的读得通 → 改用内置 key")
        expectEqual(block(own, builtin, health("builtin", builtin, rejected: true, ago: 60)), .clear,
                    "只读被拒: 个人 key 读得通、只有内置的被拒 → 不停、不说改用")
        expectEqual(block(own, builtin, both), .init(blocked: true, builtin: false, builtinAlsoRejected: true),
                    "只读被拒: 两把都被拒 → 统计停,说个人 key,并写明内置 key 也被拒")
        expectEqual(block(own, nil, health("own", own, rejected: true, ago: 60)), .init(blocked: true, builtin: false),
                    "只读被拒: 没有内置 key 的构建,个人 key 被拒就停")
        expectEqual(block(own, builtin, health("own", "another", rejected: true, ago: 60)), .clear, "只读被拒: 记的是另一把个人 key 不认")
        expectEqual(block("", nil, [:]), .clear, "只读被拒: 两把都没有不算被拒")
        expectEqual(LastfmKeyPolicy.readRejected(builtin, role: "builtin", health: builtinOnly)
                    && !LastfmKeyPolicy.readRejected(builtin, role: "builtin", health: health("builtin", "x", rejected: true, ago: 1)), true,
                    "只读被拒: 单把 key 按指纹认")
        let decoded = try? JSONDecoder().decode([String: LastfmKeyHealth].self,
                                                from: Data(#"{"own":{"state":"rejected","at":1,"checked":2,"error":26,"status":403,"fp":"ab"}}"#.utf8))
        expectEqual(decoded?["own"], LastfmKeyHealth(state: "rejected", at: 1, checked: 2, error: 26, status: 403, fp: "ab"),
                    "读 key: 解得开引擎写的 lyrimuse-lastfm-keys.json")

        // 内置 key 要在整包签名之前写进 Resources(签完再写签名就坏了),发版工作流把仓库 secrets 交给 build.sh。
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let build = (try? String(contentsOf: sources.deletingLastPathComponent().appendingPathComponent("build.sh"), encoding: .utf8)) ?? ""
        let release = (try? String(contentsOf: sources.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".github/workflows/release.yml"), encoding: .utf8)) ?? ""
        let inject = build.range(of: #"python3 scripts/lastfm-app-blob.py "$APP_DIR/Contents/Resources/lastfm-app.dat""#)
        let sign = build.range(of: #"codesign -s "$SIGN_ID" --force --identifier "$LABEL" "$APP_DIR""#)
        expectEqual(inject != nil && sign != nil && inject!.lowerBound < sign!.lowerBound, true,
                    "内置 key(契约): build.sh 在整包签名之前写 lastfm-app.dat")
        expectEqual(release.isEmpty || (sourceHas(release, "LYRIMUSE_LASTFM_API_KEY: ${{ secrets.LYRIMUSE_LASTFM_API_KEY }}")
                    && sourceHas(release, "LYRIMUSE_LASTFM_SHARED_SECRET: ${{ secrets.LYRIMUSE_LASTFM_SHARED_SECRET }}")), true,
                    "内置 key(契约): 发版工作流把 secrets 交给 build.sh")
        expectEqual(LastfmBuiltinCredentials.resourceName + "." + LastfmBuiltinCredentials.resourceExtension, "lastfm-app.dat",
                    "内置 key(契约): App 读的文件名跟 build.sh 写的、引擎 lastfmBuiltinFileName 一致")
    }

    // ---- 账号卡标哪把 key、这把 key 的所有者开没开通 Pro(见 LastfmKeyBadge / LastfmAccountPro)----
    do {
        let sub = LastfmAccountPro.subscriber
        expectEqual(sub(Data(#"{"user":{"name":"KhalilChan3","subscriber":"0","type":"user"}}"#.utf8)), false, "Pro: subscriber 0 = 未开通")
        expectEqual(sub(Data(#"{"user":{"name":"RJ","subscriber":"1"}}"#.utf8)), true, "Pro: subscriber 1 = 已开通")
        expectEqual(sub(Data(#"{"user":{"subscriber":1}}"#.utf8)), true, "Pro: 数字也认")
        expectEqual(sub(Data(#"{"user":{"name":"x"}}"#.utf8)), nil, "Pro: 没有 subscriber 不当作未开通")
        expectEqual(sub(Data(#"{"message":"Invalid API key","error":10}"#.utf8)), nil, "Pro: 错误应答不当作未开通")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fresh = LastfmAccountPro.Verdict(pro: false, at: now.timeIntervalSince1970 - 3600, fp: "aa", account: "KhalilChan3")
        let due = { (cached: LastfmAccountPro.Verdict?, fp: String, failed: Date?, force: Bool) in
            LastfmAccountPro.due(cached: cached, fp: fp, account: "khalilchan3", lastFailure: failed, force: force, now: now)
        }
        expectEqual(due(nil, "aa", nil, false), true, "Pro: 没问过就问")
        expectEqual(due(fresh, "aa", nil, false), false, "Pro: 一小时前问过不再问(账号名不分大小写)")
        expectEqual(due(LastfmAccountPro.Verdict(pro: false, at: now.timeIntervalSince1970 - LastfmAccountPro.ttl, fp: "aa",
                                                  account: "KhalilChan3"), "aa", nil, false), true, "Pro: 旧过缓存时长就再问")
        expectEqual(due(fresh, "bb", nil, false), true, "Pro: 换了内置 key 旧结论不认")
        expectEqual(due(fresh, "aa", nil, true), true, "Pro: 内置 key 刚从被拒恢复,不管缓存先问")
        expectEqual(due(nil, "aa", now.addingTimeInterval(-60), true), false, "Pro: 刚没问成的,过一会儿再问")
        expectEqual(due(nil, "aa", now.addingTimeInterval(-LastfmAccountPro.retryAfterFailure), false), true, "Pro: 没问成过了间隔再问")
        expectEqual(LastfmAccountPro.ttl >= 3600 && LastfmAccountPro.ttl <= 12 * 3600, true, "Pro: 缓存几个小时,不是每次打开都问")

        func badge(_ source: String, own: String = "", builtin: String? = "bk", rejected: Bool = false, pro: Bool? = nil,
                   ownRejected: Bool = false, ownPro: Bool? = nil,
                   builtinReads: Bool = false, ownReads: Bool = false) -> LastfmKeyBadge {
            LastfmKeyBadge.current(sessionSource: source, ownKey: own, builtinKey: builtin, builtinRejected: rejected, builtinPro: pro,
                                   ownRejected: ownRejected, ownPro: ownPro,
                                   builtinReadsRejected: builtinReads, ownReadsRejected: ownReads)
        }
        expectEqual(badge("builtin", builtinReads: true), .builtin(.notPro), "账号卡: 内置 key 只读请求被拒 → 未开通 Pro,不是被拒(打卡照常)")
        expectEqual(badge("builtin", pro: true, builtinReads: true), .builtin(.notPro), "账号卡: 只读被拒压过缓存里的已开通")
        expectEqual(badge("builtin", rejected: true, builtinReads: true), .builtin(.rejected), "账号卡: 写入被拒仍压过只读被拒")
        expectEqual(badge("", own: "mine", ownPro: nil, ownReads: true), .own(.notPro), "账号卡: 个人 key 只读请求被拒 → 未开通 Pro")
        expectEqual(badge("", own: "mine", ownPro: true, builtinReads: true), .own(.pro), "账号卡: 用个人 key 时不看内置 key 的只读结论")
        expectEqual(badge("", own: "mine"), .own(.unknown), "账号卡: 个人 key 换的 session,Pro 还没问到")
        expectEqual(badge("", own: "mine", rejected: true, pro: true), .own(.unknown), "账号卡: 用个人 key 时不标内置 key 的状态")
        expectEqual(badge("", own: "mine", builtin: nil, ownPro: false), .own(.notPro), "账号卡: 个人 key 的账号未开通 Pro")
        expectEqual(badge("", own: "mine", ownPro: true), .own(.pro), "账号卡: 个人 key 的账号已开通 Pro")
        expectEqual(badge("", own: "mine", ownRejected: true, ownPro: true), .own(.rejected), "账号卡: 个人 key 被拒压过查到的 Pro")
        expectEqual(badge("builtin", pro: false, ownRejected: true, ownPro: true), .builtin(.notPro), "账号卡: 用内置 key 时不标个人 key 的状态")
        expectEqual(badge("", own: "mine", ownPro: true).pro, .pro, "账号卡: 两种 key 共用 Pro 状态")
        expectEqual(badge("", own: "bk", pro: true), .builtin(.pro), "账号卡: 自己填的就是内置那把,算内置")
        expectEqual(badge("builtin"), .builtin(.unknown), "账号卡: 内置 key,Pro 还没问到")
        expectEqual(badge("builtin", pro: false), .builtin(.notPro), "账号卡: 内置 key 未开通 Pro")
        expectEqual(badge("builtin", pro: true), .builtin(.pro), "账号卡: 内置 key 已开通 Pro")
        expectEqual(badge("builtin", rejected: true, pro: true), .builtin(.rejected), "账号卡: 内置 key 被拒压过查到的 Pro")
        expectEqual(badge("builtin", builtin: nil, pro: false), .builtin(.notPro), "账号卡: 这次构建没有内置 key,session 仍是内置的")
        let sponsored: [LastfmKeyBadge] = [.builtin(.notPro), .builtin(.rejected)]
        let unsponsored: [LastfmKeyBadge] = [.builtin(.unknown), .own(.notPro), .own(.pro), .own(.unknown), .own(.rejected)]
        expectEqual(sponsored.map { $0.showsSponsorLink(statsNeedPro: false) }, [true, true],
                    "页头赞助: 内置 key 未开通 Pro 或被拒、统计读得通时页头 key 那行带「赞助」")
        expectEqual((sponsored + unsponsored).contains { $0.showsSponsorLink(statsNeedPro: true) }, false,
                    "页头赞助: 统计、榜单有要 Pro 的说明卡时赞助入口在卡上,页头不带「赞助」")
        expectEqual(unsponsored.contains { $0.showsSponsorLink(statsNeedPro: false) }, false,
                    "页头赞助: 内置 key 还没问到、个人 key 都不带「赞助」")
        expectEqual([LastfmKeyBadge.builtin(.pro).showsSponsorLink(statsNeedPro: false),
                     LastfmKeyBadge.builtin(.pro).showsSponsorLink(statsNeedPro: true)],
                    [true, false], "页头赞助: 内置 key 已开通时一直带「赞助」,有说明卡时不带")
        expectEqual([LastfmKeyBadge.builtin(.pro), .builtin(.notPro), .builtin(.rejected)].map { $0.sponsorNote(statsNeedPro: false) },
                    [.pro, .notPro, .rejected], "页头 ⓘ: 已开通、未开通、写入被拒各写各的说明")
        expectEqual((sponsored + unsponsored + [.builtin(.pro)]).allSatisfy {
                        ($0.sponsorNote(statsNeedPro: false) != nil) == $0.showsSponsorLink(statsNeedPro: false)
                            && $0.sponsorNote(statsNeedPro: true) == nil
                    }, true, "页头 ⓘ: 跟「赞助」同进同出,有锁卡、个人 key、还没问到时都没有")

        // ---- 内置 key 的 Pro 到期日(镜像上的发布文件,见 LastfmBuiltinProTerm)----
        do {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
            let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 9))!
            let parsed = LastfmBuiltinProTerm.parse(Data(#"{"account":"KhalilChan3","pro_until":"2027-01-18","checked_at":"2026-12-18T08:40:00+08:00"}"#.utf8),
                                                    fetchedAt: now)
            expectEqual(parsed, LastfmBuiltinProTerm.Term(until: "2027-01-18", checkedAt: now.timeIntervalSince1970 - 20 * 60,
                                                          account: "KhalilChan3", fetchedAt: now.timeIntervalSince1970),
                        "Pro 到期日: 读出到期日、核对时刻、账号")
            let checked = #""checked_at":"2026-12-18T08:40:00Z""#
            let bad = ["{\"account\":\"KhalilChan3\",\"pro_until\":\"2027-02-30\",\(checked)}",
                       "{\"account\":\"KhalilChan3\",\"pro_until\":\"18/01/2027\",\(checked)}",
                       "{\"account\":\"KhalilChan3\",\"pro_until\":\"2027-01-18\"}",
                       "{\"pro_until\":\"2027-01-18\",\(checked)}",
                       "{\"account\":\"KhalilChan3\",\"pro_until\":\"2027-01-18\",\"checked_at\":true}",
                       "<html>404</html>"]
            expectEqual(bad.map { LastfmBuiltinProTerm.parse(Data($0.utf8), fetchedAt: now) == nil }, Array(repeating: true, count: bad.count),
                        "Pro 到期日: 不存在的日子、别的日期写法、缺核对时间或账号、不是 JSON 都不认")
            expectEqual(LastfmBuiltinProTerm.parse(Data(#"{"account":"a","pro_until":"2027-01-18","checked_at":1797000000}"#.utf8), fetchedAt: now)?.checkedAt,
                        1797000000, "Pro 到期日: 核对时间也认 Unix 秒")

            func show(_ until: String, checkedDaysAgo: Double = 0, account: String = "khalilchan3") -> LastfmBuiltinProTerm.Display {
                let term = LastfmBuiltinProTerm.Term(until: until, checkedAt: now.timeIntervalSince1970 - checkedDaysAgo * 86400,
                                                     account: "KhalilChan3", fetchedAt: now.timeIntervalSince1970)
                return LastfmBuiltinProTerm.display(term, account: account, now: now, calendar: cal)
            }
            expectEqual([show("2027-01-18"), show("2026-12-18")],
                        [.until(year: 2027, month: 1, day: 18), .until(year: 2026, month: 12, day: 18)],
                        "Pro 到期日: 到期当天之前都写日期")
            expectEqual([show("2026-12-17"), show("2027-01-18", checkedDaysAgo: 7.1), show("2027-01-18", account: "someone")],
                        [.hidden, .hidden, .hidden], "Pro 到期日: 已过期、核对时间旧过 7 天、账号对不上都不写日期")
            expectEqual(show("2027-01-18", checkedDaysAgo: 6.9), .until(year: 2027, month: 1, day: 18),
                        "Pro 到期日: 核对时间 7 天内照写")
            expectEqual(LastfmBuiltinProTerm.display(nil, account: "KhalilChan3", now: now, calendar: cal), .hidden, "Pro 到期日: 没读到不写")
            let t0 = now
            expectEqual([LastfmBuiltinProTerm.due(lastFetch: nil, lastFailure: nil, now: t0),
                         LastfmBuiltinProTerm.due(lastFetch: t0.addingTimeInterval(-3600), lastFailure: nil, now: t0),
                         LastfmBuiltinProTerm.due(lastFetch: t0.addingTimeInterval(-LastfmAccountPro.ttl), lastFailure: nil, now: t0),
                         LastfmBuiltinProTerm.due(lastFetch: nil, lastFailure: t0.addingTimeInterval(-60), now: t0)],
                        [true, false, true, false], "Pro 到期日: 跟 Pro 查询同频读,没读成 10 分钟内不重读")
            expectEqual(LastfmBuiltinProTerm.url.absoluteString.hasPrefix("https://dl.yudaotor.me/lyrimuse/"), true,
                        "Pro 到期日: 文件在镜像的 /lyrimuse/ 下(WAF 只放行这一段)")
            expectEqual(LastfmBuiltinProTerm.debugTerm(until: "2027-01-18", checkedDaysAgo: 8, account: "KhalilChan3", now: now)
                            .map { LastfmBuiltinProTerm.display($0, account: "KhalilChan3", now: now, calendar: cal) }, .hidden,
                        "Pro 到期日: 调试造的核对时间旧过 7 天同样不写")
        }

        func sourceText(_ path: String) -> String {
            (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let tab = sourceText("lyrimuse/AccountLinkingTab.swift")
        let proTerm = sourceText("LyrimuseCore/Local/LastfmBuiltinProTerm.swift")
        expectEqual(LastfmBuiltinProTerm.gregorian.identifier == .gregorian && LastfmBuiltinProTerm.gregorian.timeZone == .current, true,
                    "Pro 到期日: 默认按公历拼日期、比今天,时区取本机")
        expectEqual(sourceHas(proTerm, "public static func display(_ term: Term?, account: String, now: Date, calendar: Calendar = gregorian) -> Display {")
                        && sourceHas(proTerm, "public static func date(year: Int, month: Int, day: Int, calendar: Calendar = gregorian) -> Date? {"), true,
                    "Pro 到期日(契约): 默认日历不是本机日历(佛历、和历会拼成别的年份)")
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = LastfmBuiltinProTerm.gregorian.timeZone
        expectEqual(LastfmBuiltinProTerm.date(year: 2027, month: 1, day: 18).map { LastfmBuiltinProTerm.gregorian.component(.year, from: $0) }, 2027,
                    "Pro 到期日: 拼出来的是公历 2027 年那一天")
        expectEqual(LastfmBuiltinProTerm.date(year: 2027, month: 1, day: 18, calendar: buddhist).map { LastfmBuiltinProTerm.gregorian.component(.year, from: $0) } == 2027,
                    false, "Pro 到期日: 换成佛历拼就不是那一天(默认日历不能跟着本机)")
        let headerLine = sourceBody("private var lastfmHeaderKeyLine: some View", in: tab)
        let subtitle = sourceBody("private struct LastfmHeaderKeyLine: View {", in: tab)
        expectEqual(sourceHas(sourceBody("private var accountHeaderDetail: some View", in: tab), "case .lastfm: if lastfmConnected { lastfmHeaderKeyLine }")
                    && sourceHas(headerLine, "LastfmHeaderKeyLine(badge: lastfmKeyBadge, proTerm: lastfmProTerm)")
                    && sourceHas(subtitle, "ViewThatFits(in: .horizontal)")
                    && sourceHas(headerLine, "case .builtin: mirrorStatus.refreshBuiltinProIfStale()")
                    && sourceHas(headerLine, "case .own: mirrorStatus.refreshOwnProIfStale(account: lastfmDisplayName, ownKey: lastfmOwnKey)")
                    && sourceHas(headerLine, ".task(id: lastfmProQueryID)"), true,
                    "页头 key 那行(契约): 胶囊下面一行标 key 和 Pro,放不下换行不截断,按标的那把 key 问对应账号的 Pro,换账号 / key 马上重问")
        expectEqual(sourceHas(subtitle, #"L10n.t("个人 API Key")"#) && !sourceHas(tab, #"L10n.t("自己的 API Key")"#)
                    && sourceHas(sourceBody("private var lastfmKeyBadge: LastfmKeyBadge", in: tab),
                                 "ownPro: mirrorStatus.ownPro(account: lastfmDisplayName, ownKey: lastfmOwnKey)"), true,
                    "账号卡(契约): 个人 key 标「个人 API Key」和已连接账号的 Pro 状态")
        expectEqual(sourceHas(subtitle, "let showsKey = badge != .builtin(.rejected)")
                    && sourceHas(subtitle, "if showsKey { key }")
                    && !sourceHas(subtitle, #"L10n.t("Last.fm 账号")"#), true,
                    "页头 key 那行(契约): 内置 key 被拒时胶囊已报,这行不再写 key;不写「Last.fm 账号」(页头就是 Last.fm)")
        let watcher = sourceText("lyrimuse/Settings/LastfmMirrorStatus.swift")
        expectEqual(sourceHas(sourceBody("func refreshBuiltinProIfStale()", in: watcher), "LastfmAccountPro.due(")
                    && sourceHas(sourceBody("func refreshBuiltinProIfStale()", in: watcher), "UserDefaults.standard.set(data, forKey: Self.builtinProDefaultsKey)")
                    && sourceHas(watcher, "if wasRejected, !engineBuiltinReadRejected { builtinProForce = true }"), true,
                    "账号卡(契约): Pro 结论按缓存时长问、落偏好跨启动,内置 key 的只读请求从被拒恢复时重问")
        let ownRefresh = sourceBody("func refreshOwnProIfStale(account: String, ownKey: String)", in: watcher)
        expectEqual(sourceHas(ownRefresh, "LastfmAccountPro.due(")
                    && sourceHas(ownRefresh, "UserDefaults.standard.set(data, forKey: Self.ownProDefaultsKey)")
                    && sourceHas(watcher, #"static let ownProDefaultsKey = "np:lastfmOwnPro""#)
                    && sourceHas(sourceText("lyrimuse/Settings/ConfigPortability.swift"), #""np:lastfmOwnPro","#), true,
                    "账号卡(契约): 个人 key 账号的 Pro 结论按缓存时长问、跟内置那份分开落偏好、不随配置搬家")
        let keys = sourceText("lyrimuse/Settings/LastfmAppKeys.swift")
        let accountPro = sourceBody("static func checkAccountPro(account: String, ownKey: String)", in: keys)
        expectEqual(sourceHas(accountPro, "var keys = [readKey(own: ownKey)]")
                    && sourceHas(accountPro, "builtinUsable { keys.append(b) }")
                    && sourceHas(accountPro, #"URLQueryItem(name: "user", value: account)"#)
                    && sourceHas(accountPro, ".keyRejected { continue }"), true,
                    "账号卡(契约): 查已连接账号的 Pro 先用个人 key,被拒改用内置 key")
        expectEqual(sourceHas(sourceBody("static func checkBuiltinPro()", in: keys), #"URLQueryItem(name: "user", value: builtinAccount)"#)
                    && sourceHas(keys, "builtin?.account ?? LastfmBuiltinCredentials.defaultAccount"), true,
                    "账号卡(契约): 查的是内置 key 所属账号,文件里没写账号用常量")
        expectEqual([sourceHas(subtitle, "let sponsors = badge.showsSponsorLink(statsNeedPro: stats.keyRejected)")
                        && sourceHas(subtitle, "@ObservedObject private var stats = LastfmStatsService.shared")
                        && sourceCount(subtitle, "if sponsors { sponsorLink") == 2,
                     sourceHas(subtitle, "if showsKey || hasPro || sponsors {"),
                     sourceHas(sourceBody("private var sponsorLink: some View", in: subtitle), "Button(L10n.t(\"赞助\")) { openLyrimuseSponsorPage() }")],
                    [true, true, true],
                    "页头 key 那行(契约): 统计读得通时内置 key 已开通 / 未开通都带「赞助」,统计、榜单有要 Pro 的说明卡时不带;什么都不剩时整行不画")
        let sponsorLinkBody = sourceBody("private var sponsorLink: some View", in: subtitle)
        let noteText = sourceBody("private func sponsorNoteText(_ note: LastfmKeyBadge.SponsorNote) -> String", in: subtitle)
        let help = sourceText("lyrimuse/HelpButton.swift")
        let infoButton = sourceBody("struct GlassInfoButton<Actions: View>: View {", in: help)
        expectEqual([sourceHas(sponsorLinkBody, "if let note = badge.sponsorNote(statsNeedPro: stats.keyRejected) {"),
                     sourceHas(sponsorLinkBody, "GlassInfoButton(text: sponsorNoteText(note), diameter: 18, popoverWidth: 300) { close in"),
                     sourceHas(sponsorLinkBody, #"Button(L10n.t("了解 Last.fm Pro")) { close(); openLastfmPro() }"#),
                     sourceHas(sponsorLinkBody, #"Button(L10n.t("赞助")) { close(); openLyrimuseSponsorPage() } .settingsProminentGlassButton(tint: .accentColor)"#),
                     sourceHas(noteText, #"untilDay.map { String(format: L10n.t("内置 API Key 的 Pro 订阅靠赞助支付，有效期至 %@"), $0) } ?? paid"#),
                     sourceHas(noteText, #"lines = [L10n.t("内置 API Key 还未开通 Pro，Last.fm 暂停接收 Scrobble。开通后自动恢复，Pro 会员可改用个人 API Key"), paid]"#),
                     sourceHas(infoButton, ".onHover { popoverHovered = $0; scheduleHover() }"),
                     sourceHas(infoButton, ".settingsGlassButtons()"),
                     sourceHas(infoButton, ".onAppear { applyDebugQuery(DebugDeepLinks.hoverNoteQuery) }")
                        && sourceHas(infoButton, "publisher(for: DebugDeepLinks.hoverNoteNotification)")],
                    Array(repeating: true, count: 9),
                    "页头 ⓘ(契约): 「赞助」前的 ⓘ 浮层写为什么要赞助,到期日跟页头同一格式;底下「了解 Last.fm Pro」「赞助」跟 Pro 卡同样的动作、点了收浮层;"
                        + "指针移进浮层不收;debug/hover-note?q= 弹得出")
        let lastfmDebug = sourceText("lyrimuse/Settings/DebugDeepLinks.swift") + sourceText("LyrimuseCore/Integrations/LyrimuseDeepLink.swift")
        expectEqual([sourceHas(tab, "lastfmSponsorNote"), sourceHas(tab, "sponsorNoteDismissed"), sourceHas(tab, "info.circle"),
                     sourceHas(tab, "lastfmSponsorNoteRestoreButton"), sourceHas(tab, "unbreakable("),
                     sourceHas(watcher, "sponsorNoteDismissedDefaultsKey"), sourceHas(lastfmDebug, "lastfmSponsorNote"),
                     sourceHas(lastfmDebug, "sponsor-note"), sourceHas(lastfmDebug, "sponsorNoteDismissed"),
                     sourceHas(sourceBody("private var lastfmFields: some View", in: tab), "if !lastfmConnected { lastfmWelcomeCard } lastfmSuggestionsGroup")],
                    [false, false, false, false, false, false, false, false, false, true],
                    "赞助入口(契约): 已连接页没有可关的赞助横幅、页头没有找回横幅的 ⓘ,偏好键和调试深链一并去掉;赞助在统计 / 榜单的 Pro 卡和页头 key 那行")
        let retiredKeys = sourceText("lyrimuse/Settings/ConfigPortability.swift")
            .components(separatedBy: "static let obsoleteDefaultsKeys: Set<String> = [").dropFirst().first ?? ""
        expectEqual(sourceHas(retiredKeys, #""np:lastfmSponsorNoteDismissed","#), true,
                    "赞助入口(契约): 横幅「隐藏」写过的偏好键登记成死键,启动时清掉")
        let lastfmL10nLiterals = [tab, sourceText("lyrimuse/Settings/LastfmAccountSuggestions.swift"),
                                  sourceText("lyrimuse/Settings/LastfmAuthFlow.swift"), sourceText("lyrimuse/UI/RecentListensPanel.swift"),
                                  sourceText("lyrimuse/Settings/LastfmMirrorNotifier.swift")]
            .flatMap { $0.components(separatedBy: "L10n.t(\"").dropFirst() }
            .map { literal in String(literal.prefix(while: { $0 != "\"" })) }
        expectEqual(lastfmL10nLiterals.filter { $0.contains("持有人") }, [],
                    "赞助说明(契约): 欢迎卡和 key 被拒的说明(内置 key、个人 key)都不写「API Key 持有人」")
        expectEqual(sourceHas(sourceBody("private func lastfmSponsorBody(builtinRejected: Bool) -> String", in: tab),
                              #"return builtinRejected ? sponsor : L10n.t("内置开发者账号未开通 Pro 时，统计、榜单等功能暂停。") + sponsor"#)
                    && sourceHas(sourceBody("private func lastfmProNote(builtinRejected: Bool) -> some View", in: tab),
                                 "Text(lastfmSponsorBody(builtinRejected: builtinRejected).keepingLastfmTermsTogether)")
                    && sourceHas(sourceBody("private var lastfmWelcomeActions: some View", in: tab), "lastfmProNote(builtinRejected: true)")
                    && sourceHas(sourceBody("private var lastfmKeyBadge: LastfmKeyBadge", in: tab), "builtinRejected: lastfmBuiltinKeyRejected,"), true,
                    "赞助说明(契约): 内置 key 已被拒时欢迎卡只留赞助句,不再说一遍「还未开通 Pro」和「届时」;没被拒时状态句接赞助句")
        expectEqual(sourceHas(sourceBody("private var lastfmWelcomeContent: some View", in: tab),
                              #"accountWelcomeFeatures(submitTitle: L10n.t("自动 Scrobble"))"#)
                    && sourceHas(sourceBody("private func accountWelcomeFeatures(submitTitle: String) -> some View", in: tab),
                                 "ViewThatFits(in: .horizontal) { lastfmWelcomeFeatures(submitTitle: submitTitle, wraps: false) .fixedSize() lastfmWelcomeFeatures(submitTitle: submitTitle, wraps: true) .fixedSize(horizontal: false, vertical: true) }")
                    && sourceHas(sourceBody("private func lastfmWelcomeRow(", in: tab), ".lineLimit(wraps ? nil : 1)"), true,
                    "欢迎卡(契约): 三行说明一行放不下时说明那列折行,不撑出卡片")
        expectEqual(sourceHas(sourceBody("private var listenBrainzFields: some View", in: tab),
                              #"if listenBrainzSavedToken.isEmpty { accountWelcomeFeatures(submitTitle: L10n.t("自动提交")) .padding(.top, 6) }"#), true,
                    "ListenBrainz 账号卡(契约): 没连账号时 Token 那一行下面照 Last.fm 欢迎卡列三行功能介绍")
        let lbLocal = sourceBody("private var listenBrainzLocalListensRow: some View", in: tab)
        expectEqual(sourceHas(sourceBody("private var listenBrainzFields: some View", in: tab),
                              "if listenBrainzSavedToken.isEmpty, (lbBackfill.shown.pending ?? 0) > 0 { listenBrainzLocalListensRow }")
                    && sourceHas(sourceBody("private var lastfmWelcomeCard: some View", in: tab),
                                 "if (backfill.pending?.eligible ?? 0) > 0 { pendingListensRow }")
                    && sourceHas(lbLocal, "localListensPill(count: n, expanded: $lbLocalListensExpanded)")
                    && sourceHas(sourceBody("private var pendingListensRow: some View", in: tab),
                                 "localListensPill(count: items.count, expanded: $pendingListensExpanded)")
                    && sourceHas(lbLocal, "ListenBrainzPendingList(service: lbBackfill, maxHeight: 180)")
                    && sourceHas(sourceBody("private var pendingListensRow: some View", in: tab), "LastfmPendingList(service: backfill, maxHeight: 180)")
                    && sourceHas(tab, "@State private var lbLocalListensExpanded = true")
                    && !lbLocal.contains("runBackfill") && !lbLocal.contains("L10n.t(\"补交\")"), true,
                    "ListenBrainz 账号卡(契约): 没连账号、本机有待补时照 Last.fm 欢迎卡列「本机已记录 N 次收听」胶囊和默认展开的清单,没有「补交」")
        expectEqual(sourceHas(sourceText("lyrimuse/Settings/ConfigPortability.swift"), #""np:lastfmBuiltinPro","#)
                    && sourceHas(watcher, #"static let builtinProDefaultsKey = "np:lastfmBuiltinPro""#)
                    && sourceHas(sourceText("lyrimuse/Settings/ConfigPortability.swift"), #""np:lastfmBuiltinProTerm","#)
                    && sourceHas(watcher, #"static let builtinProTermDefaultsKey = "np:lastfmBuiltinProTerm""#), true,
                    "账号卡(契约): Pro 缓存、Pro 到期日缓存是机器专属的,不随配置搬家")
        let termRefresh = sourceBody("private func refreshBuiltinProTermIfStale()", in: watcher)
        expectEqual([sourceHas(termRefresh, "guard builtinPro == true, builtinProTermDebugOverride == nil"),
                     sourceHas(termRefresh, "LastfmBuiltinProTerm.due("),
                     sourceHas(termRefresh, "UserDefaults.standard.set(data, forKey: Self.builtinProTermDefaultsKey)"),
                     sourceHas(termRefresh, "UserDefaults.standard.removeObject(forKey: Self.builtinProTermDefaultsKey)"),
                     sourceHas(sourceBody("func refreshBuiltinProIfStale()", in: watcher), "refreshBuiltinProTermIfStale()"),
                     sourceHas(sourceBody("static func fetchBuiltinProTerm()", in: sourceText("lyrimuse/Settings/LastfmAppKeys.swift")),
                               "request.httpShouldHandleCookies = false"),
                     sourceHas(tab, "guard lastfmKeyBadge == .builtin(.pro) else { return .hidden }"),
                     sourceHas(tab, "LastfmHeaderKeyLine(badge: lastfmKeyBadge, proTerm: lastfmProTerm)"),
                     sourceHas(sourceBody("private var untilDay: String?", in: subtitle), "locale: L10n.locale")],
                    Array(repeating: true, count: 9),
                    "页头 Pro 到期日(契约): 只在内置 key 已开通时随 Pro 查询读、不带 cookie,读到落偏好、没有就清掉;个人 key 不写;日期按界面语言")
        // 页头:Last.fm 页跟 ListenBrainz 等页同一种居中页头,连接状态只在胶囊里(12 章决策 156);用户名、主页、key 和账号动作
        // 收在胶囊那一块(12 章决策 159),开关在胶囊那一排、待补交在下面,连着时没有「账号信息」卡(12 章决策 169、170)。
        let pageBody = sourceBody("SettingsPageCustomHeader {", in: tab)
        expectEqual(sourceHas(pageBody, "accountIconBadge(destination, size: 52, cornerRadius: 12)")
                    && sourceHas(pageBody, "if destination == .discord { discordAccountChip .padding(.top, 4) } else { accountHeaderStatus .padding(.top, 4) }")
                    && !sourceHas(pageBody, "lastfmWelcomeCard") && !sourceHas(pageBody, "destination == .lastfm")
                    && !sourceHas(pageBody, "destination != .lastfm"), true,
                    "Last.fm 页头(契约): 跟别的账号页同一种居中页头和状态胶囊,不另造一份")
        let welcomeCard = sourceBody("private var lastfmWelcomeCard: some View", in: tab)
        let headerControls = sourceBody("private var accountHeaderControls: some View", in: tab)
        expectEqual(sourceHas(welcomeCard, #"SettingsCard(cornerRadius: 18) { SettingsCardHeader(title: L10n.t("账号信息")) lastfmWelcomeContent"#)
                    && !sourceHas(welcomeCard, "lastfmScrobbleToggle") && !sourceHas(welcomeCard, "lastfmProfileActions")
                    && !sourceHas(welcomeCard, "lastfmHeaderKeyLine")
                    && sourceHas(sourceBody("private var listenBrainzFields: some View", in: tab), #"SettingsCardHeader(title: L10n.t("账号信息"))"#)
                    && sourceHas(sourceBody("private var accountHeaderSubmitToggle: some View", in: tab), "case .lastfm: if lastfmConnected { lastfmScrobbleToggle }")
                    && sourceHas(headerControls, "case .lastfm: if lastfmConnected {") && !sourceHas(headerControls, "lastfmScrobbleToggle")
                    && sourceHas(sourceBody("private var lastfmScrobbleToggle: some View", in: tab), #"accountHeaderToggle(L10n.t("Scrobble 到 Last.fm"), isOn:"#)
                    && !sourceHas(sourceBody("private var lastfmWelcomeContent: some View", in: tab), "accountIconBadge("), true,
                    "Last.fm 页头(契约): 连着时没有「账号信息」卡,开关在页头第一排「断开…」后面(用户名、主页、key、断开在胶囊那一块);没连时卡里是欢迎内容,不再画一遍图标")
        // 待补交在页头第一排下面,胶囊出现时外层条件也成立,浮层开着时胶囊不重建、不被关掉(12 章决策 167)。
        expectEqual(sourceHas(sourceBody("private struct AccountHeaderControlsBlock<Items: View>: View {", in: tab),
                              "if pending || !notes.isEmpty { VStack(spacing: 6) { if pending { items }")
                    && sourceHas(sourceBody("private var lastfmPendingControls: some View", in: tab),
                                 ".popover(isPresented: $backfill.listPresented, arrowEdge: .bottom) { LastfmBackfillListView(service: backfill, summary:")
                    && sourceHas(sourceBody("static func lastfmPendingShowsInHeader(", in: tab), "listOpen || running || eligible > 0")
                    && sourceHas(headerControls, "let pendingShown = Self.lastfmPendingShowsInHeader(eligible: backfill.pending?.eligible ?? 0, running: backfill.shownProgress.running, listOpen: backfill.listPresented) AccountHeaderControlsBlock(pending: pendingShown, notes: lastfmHeaderNotes) { lastfmPendingControls }")
                    && sourceHas(sourceBody("private struct LastfmBackfillListView: View {", in: tab), #"if service.pending?.items.isEmpty ?? true { Text(L10n.t("无待补交的收听"))"#), true,
                    "Last.fm 页头(契约): 待补交胶囊点开是清单浮层,浮层开着时胶囊不收起、删空停在空状态")
        let headerStatus = sourceBody("private var accountHeaderStatus: some View", in: tab)
        let headerActions = sourceBody("private var accountHeaderActions: some View", in: tab)
        let chip = sourceBody("private var labsStatusChip: some View", in: tab)
        let chipAccount = sourceBody("private var labsChipAccount: (name: String, url: URL?, help: String)?", in: tab)
        // 胶囊、账号动作、提交开关一排,放不下从放不下的那一项起折到下一行;换排法不重建子视图(12 章决策 170)。
        let wrapRow = sourceBody("private struct AccountHeaderWrapRow: Layout {", in: tab)
        expectEqual(sourceHas(headerStatus, #"AccountHeaderWrapRow(spacing: 8, lineSpacing: 6) { labsStatusChip accountHeaderActions accountHeaderSubmitToggle } .settingsSearchHighlight(title: accountHeaderReplacesCard ? L10n.t("账号信息") : nil) accountHeaderDetail accountHeaderControls"#)
                    && !sourceHas(headerStatus, "ViewThatFits")
                    && sourceHas(wrapRow, "for index in 1..<sizes.count where lineWidth(sizes[start...index]) > width { result.append(start..<index) start = index }")
                    && sourceHas(wrapRow, "for row in rows where row.count == 1 && sizes[row.lowerBound].width > width {")
                    && sourceHas(wrapRow, "func placeSubviews(")
                    && sourceHas(headerActions, "case .lastfm: if lastfmConnected { lastfmProfileActions }")
                    && sourceHas(chip, "if let account = labsChipAccount { Text(verbatim: account.name) accountProfileLink(account.url, help: account.help)")
                    && sourceHas(chipAccount, #"guard lastfmConnected, !lastfmDisplayName.isEmpty else { return nil } return (lastfmDisplayName, lastfmProfileURL, L10n.t("在 Last.fm 网站查看主页"))"#)
                    && sourceHas(sourceBody("private var labsChipContent:", in: tab),
                                 #"case .listenBrainz, .lastfm, .discord: // 用户名由胶囊打头那一段画(labsChipAccount)。 return (.green, L10n.t("已连接"), nil)"#)
                    && sourceHas(tab, "private var lastfmConnected: Bool { !config.lastfmScrobbleSessionKey.isEmpty && !mirrorStatus.connectionDebugHidden }"), true,
                    "Last.fm 页头(契约): 胶囊连着时写用户名、主页小图标 · 已连接,旁边是账号动作和开关(放不下折到下一行),下面一行 key;debug/lastfm-link 盖着时整页按没连接画")
    }

    // ---- Spotify 连接提示的接线(契约) ----
    // 判据都在上面测了;这几处接线断了,提示和通知就静默不出。
    do {
        let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ rel: String) -> String {
            (try? String(contentsOf: base.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        expectEqual(src("lyrimuse/AppDelegate.swift").contains("LastfmSpotifyLinkMonitor.shared.start()"), true,
                    "Spotify 连接(契约): 启动时开始盯")
        expectEqual(src("lyrimuse/Settings/UnknownPlayerNotifier.swift")
                        .contains("category == LastfmSpotifyLinkMonitor.categoryID"), true,
                    "Spotify 连接(契约): 点通知分流到 Last.fm 账号页")
        let tab = src("lyrimuse/AccountLinkingTab.swift")
        let card = tab.range(of: "private var lastfmFields: some View {")?.upperBound
        let cardEnd = tab.range(of: "/// 规则卡每一行在通用行距之外")?.lowerBound
        let body = card.flatMap { start in cardEnd.map { String(tab[start..<$0]) } } ?? ""
        let groupStart = tab.range(of: "private var lastfmSuggestionsGroup: some View {")?.upperBound
        let group = groupStart.map { String(tab[$0...].prefix(700)) } ?? ""
        expectEqual(group.contains("if let hint = spotifyLink.hint {") && group.contains("LastfmSpotifySuggestionRow(hint: hint)")
                        && sourceHas(group, "accountSuggestionsGroup {")
                        && sourceHas(sourceBody("private var lastfmFields: some View", in: tab), "if !lastfmConnected { lastfmWelcomeCard } lastfmSuggestionsGroup"), true,
                    "Spotify 连接(契约): 建议在页头(没连时欢迎卡)下面单独一组")
        let settingsView = src("lyrimuse/SettingsView.swift")
        expectEqual(settingsView.contains("if !suggestions.items.isEmpty {")
                        && sourceHas(settingsView, "LastfmSuggestionsSidebarRow(count: suggestions.items.count)\n                    .tag(SettingsSidebarItem.lastfmSuggestions)"),
                    true, "Spotify 连接(契约): 侧栏有建议时多一行「Last.fm 账号建议」")
        expectEqual(src("lyrimuse/Settings/SettingsSidebarChrome.swift").contains("SidebarAlertDot"), false,
                    "账号建议(契约): 头像上不再挂标记")
        let suggestionsFile = src("lyrimuse/Settings/LastfmAccountSuggestions.swift")
        let wizardAt = suggestionsFile.range(of: "AppActions.shared.requestLastfmWizard()")?.lowerBound
        let jumpAt = suggestionsFile.range(of: "AppActions.shared.requestSettings(.account(.lastfm))")?.lowerBound
        expectEqual(wizardAt != nil && jumpAt != nil && wizardAt! < jumpAt!, true, "账号建议(契约): 重新连接切到 Last.fm 页并请求打开向导")
        expectEqual(tab.contains(".onReceive(AppActions.shared.lastfmWizardRequests)")
                        && tab.contains("if AppActions.shared.pendingLastfmWizard {"), true,
                    "账号建议(契约): Last.fm 页收到请求就打开向导(开着收广播、新建时读信箱)")
        expectEqual(settingsView.contains("case .lastfmSuggestions: LastfmSuggestionsPage()"), true,
                    "Spotify 连接(契约): 那一行点进建议页")
        expectEqual(body.contains("LastfmSpotifyLinkMonitor.shared.refreshIfStale()"), true,
                    "Spotify 连接(契约): 打开账号页时按需重查")
        let row = src("lyrimuse/Settings/LastfmAccountSuggestions.swift")
        expectEqual(row.contains("Button(L10n.t(\"仅由 Lyrimuse 记录…\")) { openLastfmApplications() }"), true,
                    "Spotify 连接(契约): 重复记那一行能去 Last.fm 断开")
        expectEqual(sourceHas(row, "LastfmSpotifyLinkMonitor.shared.recheckWhenBack()\n        ExternalOpener.open("), true,
                    "Spotify 连接(契约): 去网站之前登记回来重查")
        expectEqual(src("lyrimuse/Settings/LastfmSpotifyLinkMonitor.swift")
                        .contains(".publisher(for: NSApplication.didBecomeActiveNotification)"), true,
                    "Spotify 连接(契约): 回到 App 时重查")
    }

    // ---- 启动时拿盘上记的别名表比,表没变不标过期(12 章决策 87) ----
    do {
        var tables = EnrichCacheReader.LocalAliasTables.empty
        tables.artists = ["jaychou": "周杰倫"]
        tables.titles = ["周杰倫": ["mojito": "Mojito"]]
        tables.entities = ["a|t": "a|r"]
        tables.withdrawals = ["a|w": SongEntityFamilies.AliasWithdrawal(family: "a|f", key: "a|k")]
        tables.rewrites = ["a|r": "a|s"]
        let decoded = (try? JSONEncoder().encode(tables)).flatMap { try? JSONDecoder().decode(EnrichCacheReader.LocalAliasTables.self, from: $0) }
        expectEqual(decoded, tables, "别名表记录: 五张表存盘读回来一样")

        let stats = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/Settings/LastfmStatsService.swift"),
            encoding: .utf8)) ?? ""
        let apply = sourceBody("private func applyLocalAliases(", in: stats)
        let commit = sourceBody("private func commitLocalAliases(", in: stats)
        expectEqual(apply.contains("guard !localAliasesApplied || tables != localAliasTables else { return }")
                    && commit.contains("aliasBaselineSaved = Self.loadAliasBaseline()")
                    && commit.contains("old = aliasBaselineSaved ?? .empty"), true,
                    "别名表记录(契约): 启动后第一次套用跟盘上记的那份比,不跟空表比")
        expectEqual(sourceBody("private static func loadAliasBaseline(", in: stats)
                        .contains("baseline.mergedCountsVersion == mergedCountsVersion, baseline.foldVersion == PlayCountFold.foldVersion"),
                    true, "别名表记录(契约): 口径版本、折叠规则版本对不上时不用,全部标一遍")
        expectEqual(sourceBody("private func saveAliasBaselineIfSettled(", in: stats)
                        .contains("pendingEntityTouched.isEmpty, aliasBaselineSaved != localAliasTables"), true,
                    "别名表记录(契约): 攒着的标记没标完不记")
        expectEqual(sourceBody("private func flushLocalAliasStaleMarks(", in: stats)
                        .contains("defer { saveAliasBaselineIfSettled() }"), true,
                    "别名表记录(契约): 标完过期就记下这份表")
    }

    // ---- 别名表换代时族索引按新表在后台建,建好一次换上(EnrichCacheReader.AliasFamilyKeys,12 章决策 94) ----
    do {
        var tables = EnrichCacheReader.LocalAliasTables.empty
        tables.artists = [LocalArtistAliases.artistKey("Khalil Fong"): "方大同", LocalArtistAliases.artistKey("KF"): "方大同"]
        tables.titles = [LocalArtistAliases.canonicalArtistKey("方大同", table: tables.artists):
                            [PlayCountFold.foldTitle("Love Love Love"): "爱爱爱"]]
        let withdrawn = PlayCountFold.plainFamilyKey(artist: "KF", title: "魔术先生")
        tables.withdrawals = [withdrawn: .init(family: "方大同|魔术先生", key: withdrawn)]
        let jay = PlayCountFold.baseFamilyKey(artist: "周杰倫", title: "晴天", artists: tables.artists, titles: tables.titles)
        tables.entities = [jay: "rep|晴天"]
        tables.rewrites = ["rep|晴天": "final|晴天"]
        let keys = EnrichCacheReader.AliasFamilyKeys(tables)
        expectEqual(keys.familyKey(artist: "周杰倫", title: "晴天"), "final|晴天", "后台建族: 全局还是空表时照样按这份表算(实体、上送写法两层)")
        expectEqual(keys.baseFamilyKey(artist: "KF", title: "魔术先生"), withdrawn, "后台建族: 按这份撤出表撤出")
        expectEqual(keys.familyKey(artist: "Khalil Fong", title: "Love Love Love"), keys.familyKey(artist: "方大同", title: "爱爱爱"),
                    "后台建族: 按这份歌手、歌名表并族")
        expectEqual(keys.canonicalArtistKey("Khalil Fong"), LocalArtistAliases.canonicalArtistKey("方大同", table: [:]),
                    "后台建族: 歌手键按这份歌手表归并")
        expectEqual(keys.familyKey(artist: "Khalil Fong", title: "Love Love Love") != PlayCountFold.familyKey(artist: "Khalil Fong", title: "Love Love Love"),
                    true, "后台建族: 不读全局的别名表")
        PlayCountFold.setLocalArtistAliases(tables.artists)
        PlayCountFold.setLocalTitleAliases(tables.titles)
        PlayCountFold.setEntityFamilyAliases(tables.entities)
        PlayCountFold.setAliasWithdrawals(tables.withdrawals.mapValues(\.key))
        PlayCountFold.setScrobbleRewriteAliases(tables.rewrites)
        for (artist, title) in [("Khalil Fong", "Love Love Love"), ("KF", "Love Love Love"), ("方大同 & 薛凯琪", "四人游"),
                                ("KF", "魔术先生"), ("Khalil Fong", "魔术先生"), ("周杰倫", "晴天"), ("周杰伦", "晴天"),
                                ("Khalil Fong feat. X", "Flow (feat. X)"), ("Unknown", "Song")] {
            expectEqual(keys.familyKey(artist: artist, title: title), PlayCountFold.familyKey(artist: artist, title: title),
                        "后台建族: familyKey 跟灌进全局之后同一把尺子(\(artist) / \(title))")
            expectEqual(keys.baseFamilyKey(artist: artist, title: title), PlayCountFold.baseFamilyKey(artist: artist, title: title),
                        "后台建族: baseFamilyKey 跟灌进全局之后同一把尺子(\(artist) / \(title))")
            expectEqual(keys.canonicalArtistKey(artist), PlayCountFold.canonicalArtistKey(artist),
                        "后台建族: canonicalArtistKey 跟灌进全局之后同一把尺子(\(artist))")
        }
        PlayCountFold.setLocalArtistAliases([:])
        PlayCountFold.setLocalTitleAliases([:])
        PlayCountFold.setEntityFamilyAliases([:])
        PlayCountFold.setAliasWithdrawals([:])
        PlayCountFold.setScrobbleRewriteAliases([:])

        let stats = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/Settings/LastfmStatsService.swift"),
            encoding: .utf8)) ?? ""
        let build = sourceBody("private nonisolated static func buildFamilyIndex(", in: stats)
        expectEqual(!build.isEmpty && !build.contains("PlayCountFold.familyKey(") && !build.contains("PlayCountFold.baseFamilyKey(")
                    && !build.contains("PlayCountFold.canonicalArtistKey(")
                    && sourceHas(build, "insertForm(form, familyKey: keys.familyKey(base: base), into: &index.families)")
                    && sourceHas(build, "canonicalArtistKey: keys.canonicalArtistKey(form.artist),"), true,
                    "后台建族(契约): 族键、标过期用的键只查这份表,不读全局")
        let apply = sourceBody("private func applyLocalAliases(", in: stats)
        expectEqual(sourceHas(apply, "await Task.detached(priority: .utility) { Self.buildFamilyIndex(forms, keys: keys) }.value")
                    && sourceHas(apply, "guard let self, self.familyIndexBuild?.id == id else { return }")
                    && sourceHas(apply, "index: generation == self.titleFormsGeneration ? index : nil, harvested: harvested)")
                    && sourceHas(apply, "if rebuildFamilies && building.tables == tables { return }")
                    && !apply.contains("PlayCountFold.set") && !apply.contains("remergeCharts()"), true,
                    "后台建族(契约): 建好之前什么都不换;后来的表作废在建的那份;titleForms 整份换过就当场重建")
        expectEqual(sourceHas(sourceBody("private func flushLocalAliasStaleMarks(", in: stats),
                              "canonKey: k.canonicalArtistKey, artistKey: k.artistKey, foldedTitle: k.foldedTitle, baseFamilyKey: k.baseFamilyKey,"),
                    true, "后台建族(契约): 标过期按算好的键比,每个键对上同名参数")
        let commit = sourceBody("private func commitLocalAliases(", in: stats)
        expectEqual(sourceHas(commit, "primaryCreditFamilies = index.families flushLocalAliasStaleMarks(precomputed: index.marks) for form in harvested { Self.insertForm(form, into: &primaryCreditFamilies) }")
                    && sourceHas(commit, "guard let index else { rebuildPrimaryCreditFamilies() flushLocalAliasStaleMarks() return }"), true,
                    "后台建族(契约): 换上族索引、按算好的键标过期,建索引期间收割的写法补进去")
        expectEqual(sourceHas(stats, "if familyIndexBuild != nil { formsHarvestedDuringBuild.append(form) }")
                    && sourceCount(stats, "titleFormsGeneration += 1") == 3, true,
                    "后台建族(契约): 建索引期间收割的写法记下;titleForms 整份换(加载、迁移、换账号)都记代际")
    }

    // ---- 别名表日志不带歌名歌手(契约) ----
    do {
        let stats = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/Settings/LastfmStatsService.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(stats.contains("local aliases changed: \\(changedCount(old.artists, tables.artists), privacy: .public) artist"),
                    true, "别名表日志(契约): 只记每张表变了几条")
        expectEqual(stats.contains("local aliases · ") || stats.contains("\\($0.key)→\\($0.value)"), false,
                    "别名表日志(契约): 不再把整张表的条目(歌名、歌手)打进日志")
        // 统计页两条定时刷新走 settingsPolling:设置窗口看不见时整个停掉,不再每 2 分钟 / 45 秒照样发 Last.fm 请求。
        let section = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/LastfmStatsSection.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(section.contains(".settingsPolling(every: 120) {") && section.contains(".settingsPolling(every: 45) {")
                    && !section.contains("Task.sleep(nanoseconds: 120_000_000_000)")
                    && !section.contains("Task.sleep(nanoseconds: 45_000_000_000)"), true,
                    "统计页轮询(契约): 两条定时刷新按设置窗口可见性启停")
        // 热力图点开的那一天:后面几页有一页没取到就记失败,不拿部分结果当取到了(过去那一天取到过就不再重取)。
        if let start = stats.range(of: "func loadDayListens(_ dayKey: String"),
           let end = stats.range(of: "let top = Array(Self.rankDayTracks(rows)", range: start.upperBound..<stats.endIndex) {
            let body = String(stats[start.upperBound..<end.lowerBound])
            expectEqual(body.contains("else { break }"), false, "这一天(契约): 缺页不再 break 后照常存成取到了")
            expectEqual(sourceHas(body, "if epoch == accountEpoch { dayListens[dayKey] = dayListensUnanswered() }\n                        return"),
                        true, "这一天(契约): 缺页记失败(被拒要 Pro 时不记,见 dayListensUnanswered)")
        } else {
            expectEqual(false, true, "这一天(契约): 找不到 loadDayListens")
        }
    }
}
