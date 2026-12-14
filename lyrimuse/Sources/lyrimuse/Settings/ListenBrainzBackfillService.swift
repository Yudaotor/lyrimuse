import Foundation
import LyrimuseCore
import OSLog

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "backfill")

/// ListenBrainz 页「规则」段「补交本机记录」那一行的状态机,驱动引擎的 `backfill-listenbrainz` 子命令(lbbackfill.go):本机收听日志里
/// ListenBrainz 还没有的收听按 import 交上去。
///
/// 跟 Last.fm 那份(`ScrobbleBackfillService`)同样两次调用:`-dry-run` 只数、不发请求,打开「规则」段、收听日志又写过时重数;点「补交」
/// 才真交。跟 Last.fm 不同的是 ListenBrainz 对同一份载荷(listened_at + msid)只存一条,中途停手留下的下次原样接着交,不会重复。
/// `debug/listenbrainz-server` 换上了本机假服务器时,子命令也发往那里(`-api-root` / `-user`,令牌经环境变量给),写只在它上面验。
/// 见 12 章决策 129。
@MainActor
final class ListenBrainzBackfillService: ObservableObject {
    static let shared = ListenBrainzBackfillService()

    /// 子命令的一行结果,字段跟引擎 `lbBackfillOutcome` 的 JSON 一致(lbbackfill_test.go 对着这几行核)。
    struct Outcome: Decodable, Equatable {
        /// 待补清单里的一条(`-dry-run -list` 才有,引擎 `lbBackfillItem`)。
        struct Item: Decodable, Equatable {
            var uts: Int64
            var artist: String
            var title: String
            var album: String?
            var player: String?

            private enum CodingKeys: String, CodingKey {
                case uts
                case artist = "ar"
                case title = "ti"
                case album = "al"
                case player = "p"
            }
        }

        var eligible = 0
        var oldest: Int64 = 0
        var newest: Int64 = 0
        var accepted = 0
        var alreadyThere = 0
        var rejected = 0
        var remaining = 0
        var abortedReason: String?
        var items: [Item]?

        init() {}

        private enum CodingKeys: String, CodingKey {
            case eligible
            case oldest
            case newest
            case accepted
            case alreadyThere
            case rejected
            case remaining
            case abortedReason
            case items
        }

        // Go 那边带 omitempty 的字段缺 key 时不能 throw,一律 decodeIfPresent(同 ScrobbleBackfillService.Outcome)。
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            eligible = try c.decodeIfPresent(Int.self, forKey: .eligible) ?? 0
            oldest = try c.decodeIfPresent(Int64.self, forKey: .oldest) ?? 0
            newest = try c.decodeIfPresent(Int64.self, forKey: .newest) ?? 0
            accepted = try c.decodeIfPresent(Int.self, forKey: .accepted) ?? 0
            alreadyThere = try c.decodeIfPresent(Int.self, forKey: .alreadyThere) ?? 0
            rejected = try c.decodeIfPresent(Int.self, forKey: .rejected) ?? 0
            remaining = try c.decodeIfPresent(Int.self, forKey: .remaining) ?? 0
            abortedReason = try c.decodeIfPresent(String.self, forKey: .abortedReason)
            items = try c.decodeIfPresent([Item].self, forKey: .items)
        }
    }

    /// 进度文件一份(引擎 `lbBackfillProgress`)。`phase` 为 `ListenBrainzBackfillRunning.readPhase` 时在读 ListenBrainz 上已有的收听,
    /// `read` 是这一批读到的条数;为 `lookupPhase` 时在查匹配条目,这一批要查 `lookupTotal` 首、查完 `lookupDone` 首。
    struct Progress: Decodable, Equatable {
        var total: Int
        var done: Int
        var phase: String?
        var read: Int?
        var lookupDone: Int?
        var lookupTotal: Int?

        var running: ListenBrainzBackfillRunning {
            ListenBrainzBackfillRunning.state(total: total, done: done, phase: phase, read: read ?? 0, lookupDone: lookupDone ?? 0,
                                              lookupTotal: lookupTotal ?? 0)
        }
    }

    /// 空跑得到的待补(nil = 还没数过)。
    @Published private(set) var pending: Outcome?
    /// 真跑之后的结果。
    @Published private(set) var lastRun: Outcome?
    /// 真跑那次没跑成(子进程起不来、非零退出、输出解不出)。
    @Published private(set) var lastRunFailed = false
    @Published private(set) var busy = false
    @Published private(set) var running = false
    @Published private(set) var progress: Progress?
    /// 待补交清单浮层的清单(按收听时刻从新到旧);nil = 正在读或没读过。
    @Published private(set) var listedItems: [Outcome.Item]?
    /// 读清单失败(子进程起不来、输出解不出)。
    @Published private(set) var listFailed = false
    /// 页头待补交胶囊的清单浮层开着没有;`debug/listenbrainz-backfill?list=1` 也能开。
    @Published var listPresented = false {
        didSet { if listPresented, !oldValue { loadList() } }
    }
    /// `debug/listenbrainz-backfill` 盖着的状态;nil = 照真的。
    @Published private(set) var debugPreview: ListenBrainzBackfillPreview?

    /// 子命令写进度的文件(lbbackfillcli.go 的 lbBackfillProgressPath,两边必须一致),跑完它自己删。
    static let progressURL = LyrimusePaths.configFile("lyrimuse-lb-backfill-progress.json")
    private static let subcommand = "backfill-listenbrainz"
    /// 盖着调试待补时清单浮层最多列几条造出来的。
    private static let debugListLimit = 1000

    private var refreshQueued = false
    /// 上一次重数时收听日志的修改时刻(debug/state 读)。
    private(set) var countedLogAt: Date?
    /// 上一次空跑重数完成的时刻(debug/state 读)。
    private(set) var countedAt: Date?

    private init() {}

    /// 此刻界面上要画的状态(盖着调试状态时取那一份)。
    var shown: (pending: Int?, running: Bool, progress: Progress?, lastRun: Outcome?) {
        switch debugPreview {
        case .pending(let count)?:
            return (count, false, nil, nil)
        case .running?:
            return (12, true, Progress(total: 12, done: 5), nil)
        case .reading?:
            return (12, true, Progress(total: 12, done: 0, phase: ListenBrainzBackfillRunning.readPhase, read: 3000), nil)
        case .lookingUp?:
            return (12, true, Progress(total: 12, done: 3, phase: ListenBrainzBackfillRunning.lookupPhase, lookupDone: 4, lookupTotal: 9), nil)
        case .done?:
            var o = Outcome()
            o.accepted = 12
            o.alreadyThere = 3
            return (0, false, nil, o)
        case .aborted?:
            var o = Outcome()
            o.accepted = 12
            o.rejected = 2
            o.remaining = 5
            o.abortedReason = "HTTP 429"
            return (5, false, nil, o)
        case nil:
            return (pending?.eligible, running, progress, lastRun)
        }
    }

    /// 收听日志写过才重数(页面出现时、页面开着时每 5 秒盯它)。正忙(补交、删除、重数)时不数、也不记下这次的修改时刻,
    /// 下一拍再看,同 Last.fm 页那段。
    func refreshIfLogChanged() {
        guard !busy else { return }
        let modified = ScrobbleBackfillService.listenLogModifiedAt()
        guard pending == nil || modified != countedLogAt else { return }
        countedLogAt = modified
        refreshPending()
    }

    /// 重数一次待补。空跑,不发请求;正忙时记下、忙完再数。
    func refreshPending() {
        guard !busy else {
            refreshQueued = true
            return
        }
        busy = true
        Task { @MainActor in
            pending = await Self.run(dryRun: true, list: false, server: nil)
            countedAt = Date()
            finishBusy()
        }
    }

    /// 清单那一趟的代数:又点了一次「查看…」时,还没回来的上一趟作废,晚到的旧清单不盖新的。
    private var listGeneration = 0

    /// 读一次待补清单(空跑加 `-list`,不发请求)给待补交的清单浮层。不占 busy:跟重数、补交各跑各的子进程,只读日志。
    /// 盖着 `debug/listenbrainz-backfill?state=pending` 时列造出来的那几条(歌手 `Lyrimuse测试`、专辑 `Debug Album`),不跑引擎。
    func loadList() {
        listGeneration += 1
        let gen = listGeneration
        listedItems = nil
        listFailed = false
        if case .pending(let count)? = debugPreview {
            let now = Int64(Date().timeIntervalSince1970)
            listedItems = (0..<min(count, Self.debugListLimit)).map {
                Outcome.Item(uts: now - Int64($0 + 1) * 600, artist: "Lyrimuse测试", title: "Debug \($0 + 1)", album: "Debug Album", player: nil)
            }
            return
        }
        Task { @MainActor in
            let out = await Self.run(dryRun: true, list: true, server: nil)
            guard gen == listGeneration else { return }
            listedItems = out.map { ($0.items ?? []).reversed() }
            listFailed = (out == nil)
        }
    }

    /// 从 ListenBrainz 的待补里拿掉一条(引擎 `dismiss-listen -service listenbrainz`),Last.fm 那边的待补不动。删完重读清单和条数。
    /// 盖着 `debug/listenbrainz-backfill?state=pending` 时只从造出来的清单里拿掉、条数减一,不碰引擎。
    func deleteListen(uts: Int64) {
        if case .pending(let count)? = debugPreview {
            listedItems?.removeAll { $0.uts == uts }
            debugPreview = .pending(count: max(count - 1, 0))
            return
        }
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            let ok = await ScrobbleBackfillService.runDismiss(service: "listenbrainz", uts: uts)
            // 不管成没成都按磁盘重读:界面显示的是日志里的真实状态,不是以为删掉之后的样子。
            refreshQueued = false
            let out = await Self.run(dryRun: true, list: true, server: nil)
            if let out {
                pending = out
                listedItems = (out.items ?? []).reversed()
            }
            finishBusy()
            logger.notice("dismiss listen listenbrainz uts=\(uts, privacy: .public) ok=\(ok, privacy: .public)")
        }
    }

    /// `debug/pending-listen?page=listenbrainz&delete=N`:清单浮层第 N 行(0 起,从新到旧)走删除按钮。浮层没读出清单时不动。
    func debugDelete(index: Int) {
        guard let items = listedItems, items.indices.contains(index) else {
            logger.notice("debug pending delete listenbrainz index=\(index, privacy: .public) out of range")
            return
        }
        deleteListen(uts: items[index].uts)
    }

    /// 真补交。完成后重数一次;收下了就让 ListenBrainz 统计强刷。
    func runBackfill() {
        guard !busy, debugPreview == nil else { return }
        busy = true
        running = true
        lastRun = nil
        lastRunFailed = false
        _ = FileIO.remove(Self.progressURL)
        let progressURL = Self.progressURL
        let server = ListenBrainzStatsService.shared.debugServer
        let poll = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let p = await Task.detached(priority: .utility) { FileIO.decodeJSON(Progress.self, from: progressURL) }.value
                if let p, p.total > 0, !Task.isCancelled { self?.progress = p }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        Task { @MainActor in
            let out = await Self.run(dryRun: false, list: false, server: server)
            poll.cancel()
            progress = nil
            running = false
            lastRun = out
            lastRunFailed = (out == nil)
            refreshQueued = false
            pending = await Self.run(dryRun: true, list: false, server: nil)
            finishBusy()
            logger.notice("""
                listenbrainz backfill finished: accepted=\(out?.accepted ?? -1, privacy: .public) \
                already=\(out?.alreadyThere ?? -1, privacy: .public) rejected=\(out?.rejected ?? -1, privacy: .public) \
                remaining=\(out?.remaining ?? -1, privacy: .public) aborted=\(out?.abortedReason ?? "-", privacy: .public)
                """)
            if let out, out.accepted > 0 {
                ListenBrainzStatsService.shared.refreshBaseline(force: true)
                ListenBrainzStatsService.shared.history.rescan(from: out.oldest, to: out.newest)
            }
        }
    }

    /// `debug/listenbrainz-backfill?action=run`:只在换上了本机假服务器时跑。
    func runAgainstDebugServer() {
        guard ListenBrainzStatsService.shared.debugServer != nil else {
            logger.notice("debug listenbrainz backfill run refused: no debug server")
            return
        }
        runBackfill()
    }

    func dismissLastRun() {
        lastRun = nil
        lastRunFailed = false
    }

    /// `debug/listenbrainz-backfill?state=…`:盖上 / 交还(交还时重数)。
    func setDebugPreview(_ preview: ListenBrainzBackfillPreview?) {
        debugPreview = preview
        if preview == nil { refreshPending() }
    }

    private func finishBusy() {
        busy = false
        if refreshQueued {
            refreshQueued = false
            refreshPending()
        }
    }

    private static func run(dryRun: Bool, list: Bool, server: ListenBrainzEndpoint?) async -> Outcome? {
        let path = LyrimusePaths.bundledEnginePath
        return await Task.detached(priority: .userInitiated) { () -> Outcome? in
            var args = [subcommand]
            if dryRun { args.append("-dry-run") }
            if dryRun, list { args.append("-list") }
            var env = LyrimusePaths.engineProcessEnvironment()
            if let server, !dryRun {
                args += ["-api-root", server.root, "-user", server.user]
                env["LISTENBRAINZ_TOKEN"] = server.token
            }
            // 真跑一批 1000 条、比对再交,几千条也要几分钟;超时只杀进程不重试(已交的已记标记,没交的下次接着交)。
            let timeout: TimeInterval = dryRun ? 20 : 20 * 60
            guard let result = ProcessRunner.run(path, args, timeout: timeout, environment: env, captureStderr: true) else {
                logger.error("listenbrainz backfill spawn failed: \(path, privacy: .public)")
                return nil
            }
            guard result.succeeded else {
                logger.error("listenbrainz backfill exited \(result.status, privacy: .public) timedOut=\(result.timedOut, privacy: .public): \(result.stderrText, privacy: .public)")
                return nil
            }
            do {
                return try JSONDecoder().decode(Outcome.self, from: result.stdout)
            } catch {
                logger.error("listenbrainz backfill decode failed dryRun=\(dryRun, privacy: .public): \(String(describing: error), privacy: .public)")
                return nil
            }
        }.value
    }
}
