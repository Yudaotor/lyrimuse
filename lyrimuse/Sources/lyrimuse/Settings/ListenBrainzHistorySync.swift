import Combine
import Foundation
import LyrimuseCore
import os

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "listenbrainz-history")

/// ListenBrainz 收听历史的汇总(按天、按钟点、按写法计数,每种写法带逐次收听;`ListenBrainzHistory`),「第 N 次听」、合并明细、
/// 热力图、停播页走势图用。
///
/// - 首次全量:建导出任务(`POST /1/export/`,带令牌)→ 轮询到完成 → 下载 ZIP → 解出
///   `listens/<年>/<月>.jsonl` 记进汇总 → 删掉这份导出。建不了、做失败、15 分钟没做完、下载或解包失败,都退回往回翻 `listens`
///   (每页 1000 条,经同一个限速闸,断点落盘,中断后接着翻)。ListenBrainz 每做完一次导出发一封邮件:这个账号在本机建成过
///   (`builtAccountKey`,存在 UserDefaults、系统清缓存删不掉)时,缓存被删、自动重建都只逐页读,只有用户手动重新读取照旧导出
///   (`ListenBrainzHistory.exportDecision`)。从头建的原因、导出的每一步写进 `ListenBrainzHistoryEventLog`。
/// - 之后每轮只重数尾段(`listens?min_ts=<定账水位>`),早于三天前的并进定账。没有新收听时(汇总内容没变)不换版,
///   文件隔 `coverageSaveInterval` 才重写一次(只为让引擎看到尾段盖到了哪)。
/// - 早于尾段的变化:补交本机记录后把补交的那一段往回翻一遍、缺的并进定账(`rescan`);服务端 `listen-count` 隔一小时两次都比本机
///   多出一大截(网站上导入历史、别的客户端补交旧收听)时后台重建一次(`observeServerCount`,同首次全量那条路,先导出、不行再翻页),
///   重建期间照常用手上那份,建成再换。
/// - 汇总和断点落盘(`lyrimuse-listenbrainz-history.json` / `-checkpoint.json`),换账号整份丢。连着本机假服务器
///   (`debug/listenbrainz-server`)时不落盘。
/// - 读到只有次数的旧格式(schema 1):照常拿它显示,后台按逐页读取重建一份带逐条的,建成后先把旧文件拷成
///   `lyrimuse-listenbrainz-history-v1.json` 再写回。
/// - 删掉的收听(`removeListen`)本机当场减掉;服务端整点才真删,这之前尾段重数、重建时按身份挡掉。
/// 见 12 章决策 127、135、155、203。
@MainActor
final class ListenBrainzHistorySync: ObservableObject {
    enum Phase: Equatable {
        case idle
        /// 导出任务排队或在做;服务端给的进度说明。
        case exporting(String?)
        case downloading
        /// 往回翻 listens:第几页 / 大约共几页。
        case paging(page: Int, total: Int?)
        case done
        case failed
    }

    @Published private(set) var phase: Phase = .idle
    /// 这一轮首次全量是导出失败后改成逐页读取的。
    @Published private(set) var exportFellBack = false
    /// 被限速停着时到什么时候;没停着 nil。
    @Published private(set) var rateLimitedUntil: Date?
    @Published private(set) var dailyCounts: [String: Int] = [:]
    @Published private(set) var hourlyCounts: [String: [Int]] = [:]
    /// 写法族 → 次数和最早 / 最近一次(`ListenBrainzHistory.familyIndex`)。
    @Published private(set) var families: [String: ListenBrainzHistory.FamilyStat] = [:]
    /// 写法族 → 族里各种写法(合并明细用),跟 `families` 一起建。
    private(set) var familyMembers: [String: [ListenBrainzHistory.FamilyMember]] = [:]
    /// 汇总带逐次收听了(合并明细看它;旧格式重建完之前为假)。
    @Published private(set) var detailReady = false
    /// 汇总建成过(首次全量做完)。
    @Published private(set) var ready = false
    /// 正在后台自动重建(服务端多出一大截);手上那份照常用。
    @Published private(set) var rebuilding = false
    /// 写法族索引按当前汇总建好了(「第 N 次」看它,建好之前不显示)。
    @Published private(set) var indexReady = false
    /// 汇总里一共多少条收听。
    @Published private(set) var listenCount = 0
    /// 尾段最近一次取全的时刻(秒):在它之后进 LB 的收听汇总里还没有。
    @Published private(set) var coveredThrough: Int64?
    @Published private(set) var lastSyncedAt: Date?
    /// `debug/listenbrainz-history` 盖着的状态;nil = 照真的。
    @Published private(set) var debugPreview: ListenBrainzHistoryPreview?

    /// 导出最多等多久,超了按失败算、改逐页读取。
    nonisolated static let exportTimeout: TimeInterval = 15 * 60
    nonisolated static let exportPollInterval: TimeInterval = 5
    /// 尾段两次刷新的最短间隔(强刷除外)。
    static let tailTTL: TimeInterval = 30
    /// 逐页读取时每翻几页落一次断点。
    static let checkpointEvery = 5

    private struct Stored: Codable {
        var schema: Int
        var user: String
        var settled: ListenBrainzHistory.Aggregate
        var settledThrough: Int64
        var tail: ListenBrainzHistory.Aggregate
        var coveredThrough: Int64?
        var syncedAt: Date?
        /// 首次全量是怎么建的:export / paging。
        var source: String
        /// 本机删掉、服务端还没删的收听。
        var deleted: [ListenBrainzHistory.DeletedListen]?
        /// 自动重建的观测(`ListenBrainzHistory.RebuildWatch`)。
        var rebuild: ListenBrainzHistory.RebuildWatch?
        /// 汇总内容最近一次换版的时刻(秒)。引擎拿它判 App 榜单缓存跟上了没有(只为写 `coveredThrough` 重写文件时它不动)。
        var changedAt: Int64?
    }

    /// 首次全量那条路的三种用法:从头建、只有次数的旧格式升级(只读翻页,不建导出)、服务端多出一大截时自动重建。
    /// 后两种手上那份照常显示,建成再换。
    private enum SyncMode {
        case fresh
        case upgrade
        case rebuild

        init(_ reason: ListenBrainzHistory.FirstSyncReason) {
            switch reason {
            case .upgrade: self = .upgrade
            case .rebuild: self = .rebuild
            case .noFile, .accountChanged, .manual: self = .fresh
            }
        }
    }

    private struct Checkpoint: Codable {
        /// 跟 `ListenBrainzHistorySync.schema` 不同(含没有)的断点不接着用:旧格式的半份汇总没有逐条。
        var schema: Int?
        var user: String
        var cutoff: Int64
        var exportID: Int?
        var exportRequestedAt: Date?
        var exportFellBack: Bool
        var pager: ListenBrainzHistory.BackfillPager?
    }

    /// 2 = 每种写法带逐次收听;1 = 只有次数,读进来照用、后台重建。
    private static let schema = 2
    /// 这个进程里请 Last.fm 那边套用过别名表了(只请一次:算一次要几秒 CPU)。
    private static var aliasesRequested = false
    private static let storeURL = LyrimusePaths.cacheFile("lyrimuse-listenbrainz-history.json")
    private static let checkpointURL = LyrimusePaths.cacheFile("lyrimuse-listenbrainz-history-checkpoint.json")
    /// 旧格式重建完、写回之前,原文件拷到这里(已有就不覆盖)。
    private static let legacyBackupURL = LyrimusePaths.cacheFile("lyrimuse-listenbrainz-history-v1.json")
    /// 这个账号在本机建成过收听历史(`ListenBrainzHistory.builtKey`)。机器状态:不用 `np:` 前缀,不随配置导出。
    static let builtAccountKey = "listenBrainzHistoryBuiltAccount"

    private unowned let owner: ListenBrainzStatsService
    private var stored: Stored?
    private var loadedUser: String?
    private var loading = false
    private var epoch = 0
    private var syncTask: Task<Void, Never>?
    private var tailTask: Task<Void, Never>?
    /// 最近一次取全的尾段原样(新到旧),基线的「今天」和第 1 页从它出(`tailForBaseline`)。
    private var lastTail: (listens: [ListenBrainzReadAPI.Listen], at: Int64, epoch: Int)?
    private var rescanTask: Task<Void, Never>?
    /// 最近一次换版(`publish`)的时刻,写盘时记成 `Stored.changedAt`。
    private var publishedAt: Int64?
    /// 最近一次写盘的 `coveredThrough`。
    private var savedCoveredThrough: Int64?
    /// 汇总内容没变时,隔多久才为 `coveredThrough` 重写一次文件(引擎按它判日报、月报的期末盖到没有)。
    static let coverageSaveInterval: Int64 = 900
    /// 整份汇总换掉(首次全量、升级、重建建成)一次加一;尾段、重扫回来时对不上就丢掉,别把旧那份写回去。
    private var generation = 0
    /// 重扫、首轮同步跑着时又来的区间,跑完接着一段一段扫(相交的并起来,不相连的分开,`ListenBrainzHistory.addRescanRange`)。
    private var pendingRescan: [ClosedRange<Int64>] = []
    private var lastTailAt: Date?
    private var pendingEnsure = false
    private var indexTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    /// 断点的写、删串成一条链(`saveCheckpoint`)。
    private var checkpointTask: Task<Void, Never>?
    /// `stored` 两段相加的结果,发布时算一次。本机算榜读它(`ListenBrainzChartsModel`)。
    private(set) var merged = ListenBrainzHistory.Aggregate()
    /// `merged` 每换一次加一,本机算榜按它判要不要重算。
    private(set) var revision = 0
    /// 本机删掉、还在挡着的收听(`ListenBrainzHistory.deleteHold`)。换账号清空,重新同步不清。
    private var deletes: [ListenBrainzHistory.DeletedListen] = []
    /// 自动重建的观测,跟汇总一起落盘。换账号读那个账号的,重新同步不清。
    private var watch = ListenBrainzHistory.RebuildWatch()
    /// 最近一次观测算出的差额和门槛(只给 `debug/state` 看)。
    private var lastObserved: (excess: Int, threshold: Int, server: Int)?
    /// `debug/listenbrainz-rebuild` 改的两次观测间隔、两次重建间隔(秒);只在连着本机假服务器时用。
    private var debugRebuildTiming: (confirm: Int64, interval: Int64)?
    /// 盘上读不到这个账号的汇总时从头建的原因(读盘时定)。
    private var freshReason: ListenBrainzHistory.FirstSyncReason = .noFile
    /// 连着本机假服务器时「建成过」的标记只在内存里(不落盘,同汇总)。
    private var debugBuiltKey: String?

    init(owner: ListenBrainzStatsService) {
        self.owner = owner
    }

    /// 首次全量在跑(汇总还不完整,按天算的数不能用)。
    var fullSyncing: Bool {
        switch phase {
        case .exporting, .downloading, .paging: return !ready
        default: return false
        }
    }

    var pagingProgress: (page: Int, total: Int)? {
        if case .paging(let page, let total) = phase, let total { return (page, max(total, page)) }
        return nil
    }

    /// 设置 ListenBrainz 页页头的收听历史胶囊;同步好了是 nil,页头不出现(`ListenBrainzHistory.headerStatus`)。
    var headerStatus: ListenBrainzHistory.HeaderStatus? {
        let stage: ListenBrainzHistory.SyncStage
        switch phase {
        case .idle: stage = .idle
        case .exporting, .downloading: stage = .exporting
        case let .paging(page, total): stage = .paging(page: page, total: total)
        case .done: stage = .done
        case .failed: stage = .failed
        }
        return ListenBrainzHistory.headerStatus(stage: stage, ready: ready, rebuilding: rebuilding,
                                                rateLimited: rateLimitedUntil != nil, exportFellBack: exportFellBack)
    }

    /// 统计卡右键「重新读取全部收听历史」能不能点:建成了、没有同步在跑(`resync` 同一个条件)。
    var canResync: Bool {
        ready && debugPreview == nil && syncTask == nil && owner.endpoint != nil
    }

    // MARK: - 账号

    /// 账号变了(连上、断开、换人、切到假服务器):清空,有账号就读盘上那份。
    func accountChanged(user: String?) {
        let next = user?.lowercased()
        guard next != loadedUser else { return }
        epoch += 1
        syncTask?.cancel()
        syncTask = nil
        tailTask?.cancel()
        tailTask = nil
        rescanTask?.cancel()
        rescanTask = nil
        pendingRescan = []
        indexTask?.cancel()
        if ListenBrainzHistory.clearsBuiltMarker(previous: loadedUser, next: next),
           UserDefaults.standard.string(forKey: Self.builtAccountKey) != nil {
            UserDefaults.standard.removeObject(forKey: Self.builtAccountKey)
            ListenBrainzHistoryEventLog.append("built-marker-cleared", [("to", next == nil ? "disconnected" : "another-account")])
        }
        loadedUser = next
        freshReason = .noFile
        stored = nil
        watch = .init()
        lastObserved = nil
        rebuilding = false
        lastTailAt = nil
        phase = .idle
        exportFellBack = false
        rateLimitedUntil = nil
        dailyCounts = [:]
        hourlyCounts = [:]
        families = [:]
        familyMembers = [:]
        merged = .init()
        revision += 1
        deletes = []
        ready = false
        indexReady = false
        detailReady = false
        listenCount = 0
        coveredThrough = nil
        lastSyncedAt = nil
        loading = false
        guard let next, owner.persists else { return }
        loading = true
        let e = epoch
        let url = Self.storeURL
        Task.detached(priority: .utility) { [weak self] in
            let snap = FileIO.read(url).flatMap { FileIO.decodeJSON(Stored.self, from: $0, source: url) }
            await self?.finishLoad(snap, user: next, epoch: e)
        }
    }

    private func finishLoad(_ snap: Stored?, user: String, epoch e: Int) {
        guard e == epoch else { return }
        loading = false
        if let snap, snap.schema == Self.schema || snap.schema == 1, snap.user == user {
            stored = snap
            deletes = ListenBrainzHistory.activeDeletes(snap.deleted ?? [], now: Self.now())
            watch = snap.rebuild ?? .init()
            // 读回来不算换版:发布后换版时刻沿用文件里的,盘上已有的盖到哪也不为它重写。
            publish(snap)
            publishedAt = snap.changedAt
            savedCoveredThrough = snap.coveredThrough
            phase = .done
            // 有这个账号的汇总就是建成过:升级上来、还没有标记的账号在这里补上。
            if let ep = owner.endpoint, ep.user.lowercased() == user { markBuilt(ep) }
        } else {
            freshReason = snap != nil && snap?.user != user ? .accountChanged : .noFile
        }
        if pendingEnsure {
            pendingEnsure = false
            ensureSynced(force: false)
        }
        // 上次退出时自动重建还没建完:接着建(断点里有导出任务就接着等它)。
        if watch.running == true, stored != nil, syncTask == nil, owner.endpoint != nil { startFirstSync(.rebuild) }
    }

    // MARK: - 对外

    /// 没建过就开始首次全量(或接着断点);建过就按节流重数尾段。
    func ensureSynced(force: Bool) {
        guard debugPreview == nil, owner.endpoint != nil else { return }
        guard !loading else {
            pendingEnsure = true
            return
        }
        if stored != nil {
            refreshTail(force: force)
        } else if syncTask == nil {
            startFirstSync(freshReason)
        }
    }

    /// 丢掉汇总,从头再建一次。
    func resync() {
        guard debugPreview == nil, owner.endpoint != nil, syncTask == nil else { return }
        tailTask?.cancel()
        tailTask = nil
        rescanTask?.cancel()
        rescanTask = nil
        pendingRescan = []
        watch.overSince = nil
        watch.running = nil
        stored = nil
        ready = false
        indexReady = false
        dailyCounts = [:]
        hourlyCounts = [:]
        families = [:]
        familyMembers = [:]
        merged = .init()
        revision += 1
        detailReady = false
        listenCount = 0
        coveredThrough = nil
        indexTask?.cancel()
        if owner.persists {
            // 删除排在还没落盘的写后面:不然先删、后写,旧汇总 / 旧断点又落回盘上(同 saveCheckpoint)。
            let store = Self.storeURL, checkpoint = Self.checkpointURL, legacy = Self.legacyBackupURL
            let previousSave = saveTask
            saveTask = Task.detached(priority: .utility) {
                await previousSave?.value
                FileIO.remove(store)
                FileIO.remove(legacy)
            }
            let previousCheckpoint = checkpointTask
            checkpointTask = Task.detached(priority: .utility) {
                await previousCheckpoint?.value
                FileIO.remove(checkpoint)
            }
        }
        // 族索引清空了:本机算榜、第 N 次那些读它的地方跟着撤(同调试预览、accountChanged)。
        owner.historyIndexChanged()
        startFirstSync(.manual)
    }

    // MARK: - 发布

    private func publish(_ s: Stored) {
        let merged = s.settled.merged(with: s.tail)
        self.merged = merged
        revision += 1
        publishedAt = Self.now()
        detailReady = s.schema == Self.schema
        dailyCounts = merged.days
        hourlyCounts = merged.hours
        listenCount = merged.count
        coveredThrough = s.coveredThrough
        lastSyncedAt = s.syncedAt
        ready = true
        rebuildFamilies(merged)
    }

    /// 写法族索引在后台建(几千种写法 × 每种几次 ICU 繁简变换)。别名表也读 `PlayCountFold` 全局那份,跟 Last.fm 同一把尺子。
    private func rebuildFamilies(_ aggregate: ListenBrainzHistory.Aggregate) {
        if !Self.aliasesRequested {
            Self.aliasesRequested = true
            LastfmStatsService.shared.ensureLocalAliasesApplied()
        }
        indexTask?.cancel()
        let e = epoch
        indexTask = Task { [weak self] in
            let index = await Task.detached(priority: .utility) { ListenBrainzHistory.familyIndexWithMembers(aggregate) }.value
            guard let self, !Task.isCancelled, e == self.epoch else { return }
            self.familyMembers = index.members
            self.families = index.stats
            self.indexReady = true
            self.owner.historyIndexChanged()
        }
    }

    /// 别名表换了一版:按现有汇总重建族索引。
    func aliasTablesChanged() {
        guard stored != nil else { return }
        rebuildFamilies(merged)
    }

    /// `backingUpLegacy`:写之前把盘上的旧格式文件拷成 `legacyBackupURL`(已有就不拷)。
    private func save(_ s: Stored, backingUpLegacy: Bool = false) {
        guard owner.persists else { return }
        var s = s
        s.deleted = deletes.isEmpty ? nil : deletes
        s.rebuild = watch == .init() ? nil : watch
        if let publishedAt { s.changedAt = publishedAt }
        savedCoveredThrough = s.coveredThrough
        saveTask?.cancel()
        let url = Self.storeURL
        let backup = Self.legacyBackupURL
        let previous = saveTask
        saveTask = Task.detached(priority: .utility) {
            await previous?.value
            if backingUpLegacy, !FileManager.default.fileExists(atPath: backup.path),
               FileManager.default.fileExists(atPath: url.path) {
                do {
                    try FileManager.default.copyItem(at: url, to: backup)
                } catch {
                    logger.error("listenbrainz: history legacy backup failed, keeping the old file")
                    return
                }
            }
            guard let data = try? JSONEncoder().encode(s) else { return }
            FileIO.write(data, to: url)
        }
    }

    private static func now() -> Int64 { Int64(Date().timeIntervalSince1970) }

    // MARK: - 合并明细与删除

    /// 一个写法族里的各种写法和各自的逐次收听(新的在前,次数多的写法在前)。还没有逐条、族索引没建好时 nil。
    func familyPlays(familyKey: String) -> [(artist: String, title: String, plays: [(t: Int64, album: String?)])]? {
        guard detailReady, indexReady else { return nil }
        return (familyMembers[familyKey] ?? []).compactMap { m in
            guard let plays = merged.form(artist: m.artist, title: m.title)?.playsNewestFirst() else { return nil }
            return (m.artist, m.title, plays)
        }
    }

    /// 本机汇总里全部收听的时刻,新的在前(输页码跳页估 `max_ts` 用)。还没有逐条或盖着调试状态时 nil。
    func listenTimesNewestFirst() -> [Int64]? {
        guard detailReady, debugPreview == nil, merged.hasPlays, merged.count > 0 else { return nil }
        var out: [Int64] = []
        out.reserveCapacity(merged.count)
        for bucket in merged.forms.values {
            for form in bucket { out.append(contentsOf: (form.plays ?? []).map(\.t)) }
        }
        return out.sorted(by: >)
    }

    /// 这条收听本机删过、还在挡着(最近记录不显示它)。
    func isDeleted(id: String) -> Bool {
        deletes.contains { $0.id == id }
    }

    /// 同 `isDeleted`,给今天、近 7 天计数整批挡掉用。
    var deletedIDs: Set<String> { Set(deletes.map(\.id)) }

    /// 服务端已接下删除:本机汇总当场减掉这一条,整点前尾段重数、重建都挡掉它。
    func removeListen(ts: Int64, artist: String, title: String, msid: String?) {
        let now = Self.now()
        let id = ListenBrainzHistory.identity(ts: ts, msid: msid, artist: artist, title: title)
        deletes = ListenBrainzHistory.activeDeletes(deletes, now: now).filter { $0.id != id }
            + [ListenBrainzHistory.DeletedListen(id: id, ts: ts, artist: artist, title: title, at: now)]
        guard var s = stored else { return }
        var removed: Bool
        if ts <= s.settledThrough {
            removed = s.settled.remove(ts: ts, artist: artist, title: title, calendar: .current)
        } else {
            removed = s.tail.remove(ts: ts, artist: artist, title: title, calendar: .current)
        }
        if !removed { removed = s.settled.remove(ts: ts, artist: artist, title: title, calendar: .current) }
        stored = s
        if removed { publish(s) }
        save(s)
        logger.notice("listenbrainz: history removed a deleted listen counted=\(removed, privacy: .public)")
    }

    /// 重建出来的定账里减掉还在挡着的删除(服务端还没删)。
    private func applyDeletes(to settled: inout ListenBrainzHistory.Aggregate, through: Int64) {
        deletes = ListenBrainzHistory.activeDeletes(deletes, now: Self.now())
        for d in deletes where d.ts <= through {
            _ = settled.remove(ts: d.ts, artist: d.artist, title: d.title, calendar: .current)
        }
    }

    /// 写、删按调用顺序落盘(串在 `checkpointTask` 上,同 `save`):各起一个不排队的任务时,编码整份历史的写(几十到几百毫秒)
    /// 会落在紧接着的删除之后,同步建成了盘上却留着一份做完的断点,下次重建拿它当现成结果、定账退回旧快照。
    private func saveCheckpoint(_ cp: Checkpoint?) {
        guard owner.persists else { return }
        let url = Self.checkpointURL
        let previous = checkpointTask
        checkpointTask = Task.detached(priority: .utility) {
            await previous?.value
            guard let cp, let data = try? JSONEncoder().encode(cp) else {
                FileIO.remove(url)
                return
            }
            FileIO.write(data, to: url)
        }
    }

    // MARK: - 尾段

    /// 手上是旧格式时改去重建(尾段等重建完再数)。
    func refreshTail(force: Bool) {
        if debugPreview == nil, let s = stored, s.schema != Self.schema {
            if syncTask == nil, owner.endpoint != nil { startFirstSync(.upgrade) }
            return
        }
        if debugPreview == nil, stored != nil, watch.running == true, syncTask == nil, owner.endpoint != nil {
            startFirstSync(.rebuild)
            return
        }
        guard debugPreview == nil, let s = stored, tailTask == nil, syncTask == nil || rebuilding, let ep = owner.endpoint else { return }
        if !force, let last = lastTailAt, Date().timeIntervalSince(last) < Self.tailTTL { return }
        lastTailAt = Date()
        let e = epoch
        let g = generation
        let limiter = owner.limiter
        tailTask = Task { [weak self] in
            let result = await Self.collectTail(endpoint: ep, from: s.settledThrough, limiter: limiter)
            await self?.finishTail(result, base: s, generation: g, epoch: e)
        }
    }

    /// 基线用:交回 `since` 之后开始取、取全了的尾段(新到旧)。已经有一次在跑就等它;手上那份早于 `since` 才强刷。
    /// 没刷成、被截断、刷新被挡(旧格式改去重建等)时 nil,调用方照原来的请求数。见 12 章决策 185。
    func tailForBaseline(since: Int64) async -> [ListenBrainzReadAPI.Listen]? {
        if let running = tailTask { await running.value }
        if !hasTail(since: since) {
            refreshTail(force: true)
            if let running = tailTask { await running.value }
        }
        guard hasTail(since: since), let t = lastTail else { return nil }
        return t.listens
    }

    private func hasTail(since: Int64) -> Bool {
        guard let t = lastTail else { return false }
        return t.epoch == epoch && t.at >= since
    }

    /// 基线开始前多久内开始取的尾段可以直接复用。须小于 `ListenBrainzStatsService.submitNudgeDelay`,
    /// 交收听后那一轮才不会拿到交收听之前取的尾段。
    static let baselineTailReuse: TimeInterval = 5

    private nonisolated static func collectTail(endpoint: ListenBrainzEndpoint, from settledThrough: Int64,
                                                limiter: ListenBrainzRateLimiter)
        async -> Result<(listens: [ListenBrainzReadAPI.Listen], at: Int64, complete: Bool), ListenBrainzStatsService.FetchError> {
        let startedAt = Int64(Date().timeIntervalSince1970)
        var collector = ListenBrainzHistory.TailCollector(settledThrough: settledThrough)
        var minTs: Int64? = collector.firstMinTs
        while let m = minTs, !Task.isCancelled {
            let url = ListenBrainzReadAPI.listensURL(root: endpoint.root, user: endpoint.user, count: ListenBrainzHistory.pageSize, minTs: m)
            switch await ListenBrainzStatsService.fetch(url, operation: "listens-history-tail", limiter: limiter,
                                                        parse: { ListenBrainzReadAPI.parseListens($0) }) {
            case .success(let page): minTs = collector.add(page.listens, requested: ListenBrainzHistory.pageSize)
            case .failure(let e): return .failure(e)
            }
        }
        return .success((collector.listens, startedAt, !collector.truncated && !Task.isCancelled))
    }

    private func finishTail(_ result: Result<(listens: [ListenBrainzReadAPI.Listen], at: Int64, complete: Bool),
                                             ListenBrainzStatsService.FetchError>,
                            base: Stored, generation g: Int, epoch e: Int) {
        tailTask = nil
        guard e == epoch, g == generation, debugPreview == nil, var s = stored, s.settledThrough == base.settledThrough else { return }
        switch result {
        case .success(let r):
            let cutoff = Int64(Date().timeIntervalSince1970 - ListenBrainzHistory.tailWindow)
            deletes = ListenBrainzHistory.activeDeletes(deletes, now: Self.now())
            let next = ListenBrainzHistory.settle(settled: s.settled, settledThrough: s.settledThrough, tailListens: r.listens,
                                                  cutoff: cutoff, excluding: Set(deletes.map(\.id)), calendar: .current)
            // 没有新收听时汇总内容不变:不换版(本机榜单、地区不重算),文件隔 coverageSaveInterval 才为 coveredThrough 重写。见 12 章决策 154。
            let sameSplit = next.settled.count == s.settled.count && next.tail == s.tail
            let sameContent = sameSplit || next.settled.merged(with: next.tail) == merged
            s.settled = next.settled
            s.settledThrough = next.settledThrough
            s.tail = next.tail
            s.coveredThrough = r.at
            s.syncedAt = Date()
            stored = s
            rateLimitedUntil = nil
            lastTail = r.complete ? (ListenBrainzReadAPI.newestFirst(r.listens), r.at, e) : nil
            let settling = watch.residualPending
            if settling { watch.settleResidual(localCount: next.settled.merged(with: next.tail).count, heldDeletes: heldDeleteCount) }
            if sameContent {
                coveredThrough = s.coveredThrough
                lastSyncedAt = s.syncedAt
                if settling || r.at - (savedCoveredThrough ?? 0) >= Self.coverageSaveInterval { save(s) }
                return
            }
            publish(s)
            save(s)
        case .failure(let err):
            if case .rateLimited = err { rateLimitedUntil = Date().addingTimeInterval(ListenBrainzStatsService.maxRateWait) }
            logger.notice("listenbrainz: history tail refresh failed")
        }
    }

    // MARK: - 首次全量

    /// `.upgrade`:手上是旧格式的汇总,照常显示着,只走逐页读取(不建导出)重建一份带逐条的。`.rebuild`:手上那份照常显示着、
    /// 尾段照常重数,建成再换。建不建导出看 `ListenBrainzHistory.exportDecision`:建成过的账号只逐页读。
    private func startFirstSync(_ reason: ListenBrainzHistory.FirstSyncReason) {
        guard let ep = owner.endpoint else { return }
        let mode = SyncMode(reason)
        let e = epoch
        let persists = owner.persists
        let limiter = owner.limiter
        let builtBefore = isBuilt(ep)
        let writesAllowed = owner.allowsWrites(to: ep)
        let decision = ListenBrainzHistory.exportDecision(reason: reason, builtBefore: builtBefore, writesAllowed: writesAllowed)
        phase = .idle
        rateLimitedUntil = nil
        rebuilding = mode == .rebuild
        syncTask = Task { [weak self] in
            var cp: Checkpoint?
            if persists {
                let url = Self.checkpointURL
                cp = await Task.detached(priority: .utility) {
                    FileIO.read(url).flatMap { FileIO.decodeJSON(Checkpoint.self, from: $0, source: url) }
                }.value
            }
            guard let self else { return }
            let usable = cp?.user == ep.user.lowercased() && cp?.schema == Self.schema
            let resume = !usable ? "no" : cp?.pager != nil ? "paging" : cp?.exportID != nil ? "export" : "start"
            ListenBrainzHistoryEventLog.append("first-sync", [("reason", reason.rawValue), ("built-before", builtBefore ? "yes" : "no"),
                                                              ("export", decision.rawValue), ("resume", resume),
                                                              ("server", ep.isDebugServer ? "debug" : "listenbrainz")])
            await self.runFirstSync(endpoint: ep, checkpoint: usable ? cp : nil, decision: decision, writesAllowed: writesAllowed,
                                    reason: reason, limiter: limiter, epoch: e)
        }
    }

    private func runFirstSync(endpoint ep: ListenBrainzEndpoint, checkpoint: Checkpoint?, decision: ListenBrainzHistory.ExportDecision,
                              writesAllowed: Bool, reason: ListenBrainzHistory.FirstSyncReason, limiter: ListenBrainzRateLimiter, epoch e: Int) async {
        let mode = SyncMode(reason)
        let upgrading = mode == .upgrade
        let user = ep.user.lowercased()
        var cp = checkpoint ?? Checkpoint(schema: Self.schema, user: user,
                                          cutoff: Int64(Date().timeIntervalSince1970 - ListenBrainzHistory.tailWindow),
                                          exportID: nil, exportRequestedAt: nil, exportFellBack: false, pager: nil)
        var settled: ListenBrainzHistory.Aggregate?
        var source = "paging"
        if cp.pager == nil, !cp.exportFellBack {
            let triesExport = ListenBrainzHistory.usesExport(decision, resumingExport: cp.exportID != nil) && !ep.token.isEmpty
            if triesExport {
                settled = await runExport(endpoint: ep, checkpoint: &cp, limiter: limiter, epoch: e, deletesAfter: writesAllowed)
                source = "export"
            } else {
                logger.notice("listenbrainz: history export skipped, reading pages")
            }
            guard e == epoch, !Task.isCancelled else { return }
            if settled == nil {
                cp.exportFellBack = triesExport
                cp.exportID = nil
                cp.pager = ListenBrainzHistory.BackfillPager(cutoff: cp.cutoff)
                saveCheckpoint(cp)
            }
        }
        exportFellBack = cp.exportFellBack
        if settled == nil {
            source = "paging"
            settled = await runPaging(endpoint: ep, checkpoint: &cp, limiter: limiter, epoch: e)
        }
        guard e == epoch, !Task.isCancelled else { return }
        syncTask = nil
        rebuilding = false
        guard var settled else {
            // 升级、自动重建没成:手上那份照用。升级下一轮接着断点翻;自动重建等 `minInterval` 过了、差额还在才再试。
            phase = mode != .fresh && stored != nil ? .done : .failed
            if mode == .rebuild {
                watch.finished(succeeded: false)
                saveCheckpoint(nil)
                if let s = stored { save(s) }
                logger.notice("listenbrainz: history rebuild failed, keeping the current history")
            }
            ListenBrainzHistoryEventLog.append("first-sync-failed", [("reason", reason.rawValue)])
            drainPendingRescan()
            return
        }
        applyDeletes(to: &settled, through: cp.cutoff)
        let s = Stored(schema: Self.schema, user: user, settled: settled, settledThrough: cp.cutoff, tail: .init(),
                       coveredThrough: nil, syncedAt: Date(), source: upgrading ? (stored?.source ?? source) : source)
        if mode == .rebuild { watch.finished(succeeded: true) }
        generation += 1
        stored = s
        markBuilt(ep)
        saveCheckpoint(nil)
        publish(s)
        save(s, backingUpLegacy: upgrading)
        phase = .done
        logger.notice("listenbrainz: history synced source=\(source, privacy: .public) mode=\(String(describing: mode), privacy: .public) listens=\(settled.count, privacy: .public)")
        ListenBrainzHistoryEventLog.append("first-sync-done", [("reason", reason.rawValue), ("source", source), ("listens", "\(settled.count)")])
        refreshTail(force: true)
        drainPendingRescan()
    }

    /// 走导出接口拿全量;任何一步不成返回 nil(调用方改逐页读取)。`deletesAfter` 为假(写闸挡着)时用完不删那份导出。
    private func runExport(endpoint ep: ListenBrainzEndpoint, checkpoint cp: inout Checkpoint, limiter: ListenBrainzRateLimiter,
                           epoch e: Int, deletesAfter: Bool) async -> ListenBrainzHistory.Aggregate? {
        phase = .exporting(nil)
        var task: ListenBrainzHistory.ExportTask?
        if let id = cp.exportID {
            task = ListenBrainzHistory.ExportTask(id: id, status: nil, progress: nil)
            ListenBrainzHistoryEventLog.append("export-resumed", [("id", "\(id)")])
        } else {
            var created = "error"
            switch await ListenBrainzStatsService.send(Self.authorized(ListenBrainzHistory.exportCreateURL(root: ep.root), ep, method: "POST"),
                                                       operation: "export-create", limiter: limiter, priority: .background) {
            case .success(let r) where (200..<300).contains(r.status):
                task = ListenBrainzHistory.parseExportTask(r.data)
                created = "created"
            case .success(let r) where r.status == 400:
                // 这个账号已经有一个排着或在做的导出:接着等它。
                if case .success(let list) = await ListenBrainzStatsService.send(
                    Self.authorized(ListenBrainzHistory.exportListURL(root: ep.root), ep, method: "GET"),
                    operation: "export-list", limiter: limiter, priority: .background), (200..<300).contains(list.status) {
                    task = ListenBrainzHistory.pendingExport(inList: list.data)
                }
                created = "pending"
            case .success(let r):
                created = "status-\(r.status)"
            default:
                break
            }
            guard let t = task else {
                logger.notice("listenbrainz: history export could not be created")
                ListenBrainzHistoryEventLog.append("export-not-created", [("result", created)])
                return nil
            }
            ListenBrainzHistoryEventLog.append(created == "pending" ? "export-joined" : "export-created", [("id", "\(t.id)")])
            cp.exportID = t.id
            cp.exportRequestedAt = Date()
            saveCheckpoint(cp)
        }
        guard let id = task?.id else { return nil }
        let deadline = (cp.exportRequestedAt ?? Date()).addingTimeInterval(Self.exportTimeout)
        var completed = false
        while !completed {
            guard e == epoch, !Task.isCancelled else { return nil }
            guard Date() < deadline else {
                logger.notice("listenbrainz: history export timed out id=\(id, privacy: .public)")
                ListenBrainzHistoryEventLog.append("export-failed", [("id", "\(id)"), ("why", "timeout")])
                return nil
            }
            switch await ListenBrainzStatsService.send(Self.authorized(ListenBrainzHistory.exportTaskURL(root: ep.root, id: id), ep, method: "GET"),
                                                       operation: "export-status", limiter: limiter, priority: .background) {
            case .success(let r) where (200..<300).contains(r.status):
                let t = ListenBrainzHistory.parseExportTask(r.data)
                switch t?.status {
                case .completed: completed = true
                case .failed:
                    logger.notice("listenbrainz: history export failed on the server id=\(id, privacy: .public)")
                    ListenBrainzHistoryEventLog.append("export-failed", [("id", "\(id)"), ("why", "server")])
                    return nil
                default:
                    phase = .exporting(t?.progress)
                }
            case .success(let r) where r.status == 404:
                ListenBrainzHistoryEventLog.append("export-failed", [("id", "\(id)"), ("why", "gone")])
                return nil
            case .failure(.rateLimited):
                // 换账号 / 重建时取消了还在限速闸里排队的这一个:闸交回的「没排上」不是真被限速,不挂提示。
                guard e == epoch, !Task.isCancelled else { return nil }
                rateLimitedUntil = await limiter.cooldownUntil() ?? Date().addingTimeInterval(ListenBrainzStatsService.maxRateWait)
            default:
                break
            }
            if !completed { try? await Task.sleep(for: .seconds(Self.exportPollInterval)) }
        }
        rateLimitedUntil = nil
        phase = .downloading
        ListenBrainzHistoryEventLog.append("export-completed", [("id", "\(id)")])
        guard case .success(let file) = await ListenBrainzStatsService.download(
            Self.authorized(ListenBrainzHistory.exportDownloadURL(root: ep.root, id: id), ep, method: "GET"),
            operation: "export-download", limiter: limiter, priority: .background)
        else {
            ListenBrainzHistoryEventLog.append("export-failed", [("id", "\(id)"), ("why", "download")])
            return nil
        }
        let cutoff = cp.cutoff
        let parsed: ListenBrainzHistory.Aggregate? = await Task.detached(priority: .utility) {
            defer { FileIO.remove(file) }
            guard let data = FileIO.read(file) else { return nil }
            do {
                return try ListenBrainzHistory.aggregateExport(data, cutoff: cutoff, calendar: .current).settled
            } catch {
                return nil
            }
        }.value
        guard let parsed else {
            logger.notice("listenbrainz: history export archive unreadable id=\(id, privacy: .public)")
            ListenBrainzHistoryEventLog.append("export-failed", [("id", "\(id)"), ("why", "archive")])
            return nil
        }
        // 用完删掉这份导出(LB 设置页导出列表里不留它);删不掉不影响结果。
        guard deletesAfter else {
            ListenBrainzHistoryEventLog.append("export-kept", [("id", "\(id)"), ("listens", "\(parsed.count)")])
            return parsed
        }
        let deleted = await ListenBrainzStatsService.send(
            Self.authorized(ListenBrainzHistory.exportDeleteURL(root: ep.root, id: id), ep, method: "POST"),
            operation: "export-delete", limiter: limiter, priority: .background)
        let deleteOK: Bool
        if case .success(let r) = deleted { deleteOK = (200..<300).contains(r.status) } else { deleteOK = false }
        ListenBrainzHistoryEventLog.append("export-deleted", [("id", "\(id)"), ("ok", deleteOK ? "yes" : "no"), ("listens", "\(parsed.count)")])
        return parsed
    }

    /// 往回翻 listens 直到最早一条。限速就等解禁接着翻;别的失败连续 3 次停下(断点留着,下次接着翻)。
    private func runPaging(endpoint ep: ListenBrainzEndpoint, checkpoint cp: inout Checkpoint, limiter: ListenBrainzRateLimiter,
                           epoch e: Int) async -> ListenBrainzHistory.Aggregate? {
        guard var pager = cp.pager else { return nil }
        var failures = 0
        let total = owner.overview.map { max(1, ($0.total + ListenBrainzHistory.pageSize - 1) / ListenBrainzHistory.pageSize) }
        phase = .paging(page: pager.pages, total: total)
        while !pager.done {
            guard e == epoch, !Task.isCancelled else { return nil }
            let url = ListenBrainzReadAPI.listensURL(root: ep.root, user: ep.user, count: ListenBrainzHistory.pageSize, maxTs: pager.nextMaxTs)
            switch await ListenBrainzStatsService.fetch(url, operation: "listens-history", limiter: limiter, priority: .background,
                                                        parse: { ListenBrainzReadAPI.parseListens($0) }) {
            case .success(let page):
                failures = 0
                rateLimitedUntil = nil
                pager.add(page.listens, requested: ListenBrainzHistory.pageSize, calendar: .current)
                phase = .paging(page: pager.pages, total: total)
                if pager.pages % Self.checkpointEvery == 0 {
                    cp.pager = pager
                    saveCheckpoint(cp)
                }
            case .failure(.rateLimited):
                guard e == epoch, !Task.isCancelled else { return nil }
                let until = await limiter.cooldownUntil() ?? Date().addingTimeInterval(ListenBrainzStatsService.maxRateWait)
                rateLimitedUntil = until
                cp.pager = pager
                saveCheckpoint(cp)
                try? await Task.sleep(for: .seconds(max(1, min(300, until.timeIntervalSinceNow))))
            case .failure:
                failures += 1
                cp.pager = pager
                saveCheckpoint(cp)
                guard failures < 3 else {
                    logger.notice("listenbrainz: history paging stopped page=\(pager.pages, privacy: .public)")
                    ListenBrainzHistoryEventLog.append("paging-stopped", [("page", "\(pager.pages)")])
                    return nil
                }
                try? await Task.sleep(for: .seconds(Double(5 * failures)))
            }
        }
        cp.pager = pager
        return pager.partial
    }

    /// 这个账号(这个服务端)在本机建成过收听历史。连着本机假服务器时只看内存里那份。
    private func isBuilt(_ ep: ListenBrainzEndpoint) -> Bool {
        let key = ListenBrainzHistory.builtKey(root: ep.root, user: ep.user)
        return (owner.persists ? UserDefaults.standard.string(forKey: Self.builtAccountKey) : debugBuiltKey) == key
    }

    private func markBuilt(_ ep: ListenBrainzEndpoint) {
        let key = ListenBrainzHistory.builtKey(root: ep.root, user: ep.user)
        guard owner.persists else {
            debugBuiltKey = key
            return
        }
        guard UserDefaults.standard.string(forKey: Self.builtAccountKey) != key else { return }
        UserDefaults.standard.set(key, forKey: Self.builtAccountKey)
    }

    private nonisolated static func authorized(_ url: URL?, _ ep: ListenBrainzEndpoint, method: String) -> URLRequest? {
        guard let url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.setValue("Token " + ep.token, forHTTPHeaderField: "Authorization")
        return req
    }

    // MARK: - 早于尾段的变化

    /// 本机删掉、服务端还没删的条数(`listen-count` 里还算着):只算最近一个整点之后删的(`ListenBrainzHistory.uncountedDeleteCount`)。
    var heldDeleteCount: Int { ListenBrainzHistory.uncountedDeleteCount(deletes, now: Self.now()) }

    /// 尾段数完多久之内的本机汇总才拿来跟服务端比。
    private static let observeFreshness: Int64 = 3600

    /// 服务端 `listen-count` 的一次读数(没跟本机汇总对过账的原数)。隔 `RebuildWatch.confirmAfter` 两次都多出一大截,
    /// 就后台重建一次(先导出、不行再翻页),手上那份照常用,建成再换。见 12 章决策 155。
    func observeServerCount(_ serverCount: Int) {
        guard debugPreview == nil, ready, detailReady, syncTask == nil, let s = stored, s.schema == Self.schema,
              let covered = s.coveredThrough, Self.now() - covered < Self.observeFreshness else { return }
        let local = listenCount
        let held = heldDeleteCount
        let now = Self.now()
        let timing = owner.persists ? nil : debugRebuildTiming
        var w = watch
        let fire = w.observe(serverCount: serverCount, localCount: local, heldDeletes: held, now: now,
                             confirmAfter: timing?.confirm ?? ListenBrainzHistory.RebuildWatch.confirmAfter,
                             minInterval: timing?.interval ?? ListenBrainzHistory.RebuildWatch.minInterval)
        lastObserved = (w.excess(serverCount: serverCount, localCount: local, heldDeletes: held),
                        ListenBrainzHistory.RebuildWatch.threshold(localCount: local), serverCount)
        let changed = w != watch
        watch = w
        guard fire, owner.endpoint != nil else {
            if changed { save(s) }
            return
        }
        watch.started(now: now, serverCount: serverCount)
        save(s)
        logger.notice("listenbrainz: history rebuild started server=\(serverCount, privacy: .public) local=\(local, privacy: .public) held=\(held, privacy: .public)")
        ListenBrainzHistoryEventLog.append("rebuild-triggered", [("server", "\(serverCount)"), ("local", "\(local)"), ("held", "\(held)")])
        startFirstSync(.rebuild)
    }

    /// 补交了本机记录(时刻多半早于尾段):把 `[from, to]` 里定账那一截往回翻一遍,定账里缺的补上。跑着时又来的区间并成一段接着扫。
    func rescan(from: Int64, to: Int64) {
        guard from > 0, to >= from, debugPreview == nil else { return }
        // 首轮同步、自动重建跑着时先记下,建成(或没成)之后接着扫(`drainPendingRescan`):它读的导出或逐页多半早于这批补交,
        // 丢掉的话这一截从此缺在定账里,差额又不够再触发一次重建。
        if syncTask != nil {
            pendingRescan = ListenBrainzHistory.addRescanRange(pendingRescan, from...to)
            return
        }
        guard let s = stored, s.schema == Self.schema, s.settled.hasPlays else { return }
        let hi = min(to, s.settledThrough)
        guard from <= hi else { return }
        if rescanTask != nil {
            pendingRescan = ListenBrainzHistory.addRescanRange(pendingRescan, from...hi)
            return
        }
        guard syncTask == nil, let ep = owner.endpoint else { return }
        let e = epoch
        let g = generation
        let limiter = owner.limiter
        rescanTask = Task { [weak self] in
            let result = await Self.collectRange(endpoint: ep, from: from, to: hi, limiter: limiter)
            await self?.finishRescan(result, from: from, to: hi, generation: g, epoch: e)
        }
    }

    private nonisolated static func collectRange(endpoint: ListenBrainzEndpoint, from: Int64, to: Int64, limiter: ListenBrainzRateLimiter)
        async -> Result<ListenBrainzHistory.RangeCollector, ListenBrainzStatsService.FetchError> {
        var collector = ListenBrainzHistory.RangeCollector(from: from, to: to)
        var maxTs: Int64? = collector.nextMaxTs
        while let m = maxTs, !Task.isCancelled {
            let url = ListenBrainzReadAPI.listensURL(root: endpoint.root, user: endpoint.user, count: ListenBrainzHistory.pageSize, maxTs: m)
            switch await ListenBrainzStatsService.fetch(url, operation: "listens-history-rescan", limiter: limiter, priority: .background,
                                                        parse: { ListenBrainzReadAPI.parseListens($0) }) {
            case .success(let page): maxTs = collector.add(page.listens, requested: ListenBrainzHistory.pageSize)
            case .failure(let e): return .failure(e)
            }
        }
        return .success(collector)
    }

    private func finishRescan(_ result: Result<ListenBrainzHistory.RangeCollector, ListenBrainzStatsService.FetchError>,
                              from: Int64, to: Int64, generation g: Int, epoch e: Int) {
        rescanTask = nil
        guard e == epoch else { return }
        // 扫的时候定账换了一份(重建建成):这一截按新的那份再扫一遍,新那份读的导出或逐页不一定带着这批补交。
        if g != generation {
            pendingRescan = ListenBrainzHistory.addRescanRange(pendingRescan, from...to)
        }
        if g == generation, debugPreview == nil, var s = stored {
            switch result {
            case .success(let c):
                deletes = ListenBrainzHistory.activeDeletes(deletes, now: Self.now())
                let r = ListenBrainzHistory.mergeRescan(settled: s.settled, settledThrough: s.settledThrough, listens: c.listens,
                                                        excluding: Set(deletes.map(\.id)), calendar: .current)
                logger.notice("listenbrainz: history rescan pages=\(c.pages, privacy: .public) listens=\(c.listens.count, privacy: .public) added=\(r.added, privacy: .public) truncated=\(c.truncated, privacy: .public)")
                if r.added > 0 {
                    s.settled = r.settled
                    stored = s
                    publish(s)
                    save(s)
                }
            case .failure:
                logger.notice("listenbrainz: history rescan failed")
            }
        }
        drainPendingRescan()
    }

    /// 跑着时记下的区间接着扫。
    private func drainPendingRescan() {
        // 定账还没建成(首轮同步、旧格式升级没成):区间留着,下一次建成之后再扫,别在这里清掉(rescan 的守卫会把它丢了)。
        guard let s = stored, s.schema == Self.schema, s.settled.hasPlays else { return }
        // 一段扫不起来(整段晚于定账)就接着下一段,直到有一段真的开扫或者没了。
        while syncTask == nil, rescanTask == nil, let next = pendingRescan.popLast() {
            rescan(from: next.lowerBound, to: next.upperBound)
        }
    }

    // MARK: - 调试

    /// `debug/listenbrainz-rebuild?confirm=<秒>&interval=<秒>`:改自动重建的两次观测间隔、两次重建间隔;nil 交还。只在连着本机假服务器时生效。
    func setDebugRebuildTiming(confirm: Int64?, interval: Int64?) {
        guard let confirm, let interval else {
            debugRebuildTiming = nil
            return
        }
        debugRebuildTiming = (max(0, confirm), max(0, interval))
    }

    /// `debug/listenbrainz-history?state=…`:当作这种状态来画,只改内存、不发请求;nil(`auto`)交还。已同步、重建中两档在本机有一份、
    /// 被前一档清掉时先把那一份重新发布。交还时预览盖过的标记(`rebuilding` 等)一律清掉,被它掐断的升级、重建由 `ensureSynced` 接着做,
    /// 别只重新发布那一份:`rebuilding` 留着为真,页头会一直报「正在补入」(12 章决策 177)。
    func setDebugPreview(_ preview: ListenBrainzHistoryPreview?) {
        debugPreview = preview
        guard let preview else {
            rateLimitedUntil = nil
            exportFellBack = false
            rebuilding = false
            if let s = stored {
                publish(s)
                phase = .done
                ensureSynced(force: false)
            } else {
                ready = false
                indexReady = false
                dailyCounts = [:]
                hourlyCounts = [:]
                families = [:]
                phase = .idle
                ensureSynced(force: true)
            }
            return
        }
        syncTask?.cancel()
        syncTask = nil
        rebuilding = false
        tailTask?.cancel()
        tailTask = nil
        rateLimitedUntil = nil
        exportFellBack = false
        switch preview.state {
        case .exporting:
            phase = .exporting(nil)
            ready = false
        case .paging:
            let total = 14
            phase = .paging(page: max(1, Int((Double(total) * preview.progress).rounded())), total: total)
            ready = false
        case .exportFailed:
            exportFellBack = true
            phase = .paging(page: 3, total: 14)
            ready = false
        case .rateLimited:
            phase = .paging(page: 6, total: 14)
            rateLimitedUntil = Date().addingTimeInterval(60)
            ready = false
        case .failed:
            phase = .failed
            ready = false
        case .rebuilding:
            if let s = stored, !ready { publish(s) }
            phase = .paging(page: 5, total: 14)
            rebuilding = ready
        case .done:
            phase = .done
            if let s = stored {
                if !ready { publish(s) }
            } else {
                ready = !dailyCounts.isEmpty
            }
        }
        if !ready {
            dailyCounts = [:]
            hourlyCounts = [:]
            families = [:]
            indexReady = false
        }
        owner.historyIndexChanged()
    }

    var debugState: [String: Any] {
        var out: [String: Any] = [
            "ready": ready,
            "listens": listenCount,
            "days": dailyCounts.count,
            "families": families.count,
            "detailReady": detailReady,
            "deletes": deletes.count,
            "exportFellBack": exportFellBack,
            "preview": debugPreview.map { $0.state.rawValue as Any } ?? NSNull(),
            "freshReason": freshReason.rawValue,
            "builtBefore": owner.endpoint.map { isBuilt($0) } ?? false,
        ]
        switch phase {
        case .idle: out["phase"] = "idle"
        case .exporting(let p): out["phase"] = "exporting"; out["exportProgress"] = p ?? NSNull()
        case .downloading: out["phase"] = "downloading"
        case .paging(let page, let total): out["phase"] = "paging"; out["page"] = page; out["totalPages"] = total ?? NSNull()
        case .done: out["phase"] = "done"
        case .failed: out["phase"] = "failed"
        }
        if let s = stored {
            out["settledThrough"] = s.settledThrough
            out["source"] = s.source
            out["schema"] = s.schema
        }
        if let c = coveredThrough { out["coveredThrough"] = c }
        var rebuild: [String: Any] = [
            "rebuilding": rebuilding,
            "running": watch.running ?? false,
            "overSince": watch.overSince.map { $0 as Any } ?? NSNull(),
            "lastStartedAt": watch.lastStartedAt.map { $0 as Any } ?? NSNull(),
            "residual": watch.residual.map { $0 as Any } ?? NSNull(),
            "heldDeletes": heldDeleteCount,
            "rescanning": rescanTask != nil,
        ]
        if let o = lastObserved {
            rebuild["server"] = o.server
            rebuild["excess"] = o.excess
            rebuild["threshold"] = o.threshold
        }
        if let t = debugRebuildTiming {
            rebuild["debugConfirm"] = t.confirm
            rebuild["debugInterval"] = t.interval
        }
        out["rebuild"] = rebuild
        if let until = rateLimitedUntil { out["rateLimitedUntil"] = ISO8601DateFormatter().string(from: until) }
        return out
    }
}
