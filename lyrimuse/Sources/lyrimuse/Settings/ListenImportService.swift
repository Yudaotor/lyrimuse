import AppKit
import Foundation
import LyrimuseCore
import OSLog
import UniformTypeIdentifiers

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "listen-import")

/// ListenBrainz 页「规则」段「从文件导入」那一行的状态机,驱动引擎 `sync-listens -dir lfm2lb -file <路径>`(listenimportfile.go):
/// 选了文件就空跑预览(解析文件、读 ListenBrainz 那一段、按「从 Last.fm 同步」的口径判重),点「补交」才真交,可中途停止,
/// 停下或中断后「继续」= 重跑一轮(交过的由台账和 ListenBrainz 上的同一秒排除)。只读用户选的那个文件,不碰 Last.fm 账号。
/// `debug/listenbrainz-server` 换上本机假服务器时子命令也发往那里。见 12 章决策 171。
@MainActor
final class ListenImportService: ObservableObject {
    static let shared = ListenImportService()

    @Published private(set) var fileURL: URL?
    @Published private(set) var preview: ListenSyncService.Outcome?
    @Published private(set) var previewing = false
    @Published private(set) var previewFailed = false
    /// 这一轮(预览或补交)读 ListenBrainz 读到的条数。
    @Published private(set) var readCount = 0
    @Published private(set) var running = false
    @Published private(set) var progress: ListenSyncService.Progress?
    @Published private(set) var lastRun: ListenSyncService.Outcome?
    /// 文件里没有日期、不导入的次数(补交完看结果那份,之前看预览那份)。
    var undated: Int { (lastRun ?? preview)?.file?.undated ?? 0 }
    @Published private(set) var runFailed = false
    /// 「查看…」浮层的清单(从新到旧);nil = 正在读或没读过。
    @Published private(set) var listedItems: [ListenSyncService.Outcome.Item]?
    @Published private(set) var listFailed = false
    @Published var listPresented = false {
        didSet { if listPresented, !oldValue { loadList() } }
    }

    /// 正在跑的子命令(点「停止」时发 SIGTERM,引擎收到后停在这一批、照常报结果)。
    private let child = ChildPID()
    /// 换文件、回到没选文件时加一,旧的预览回来就丢掉。
    private var generation = 0
    /// 清单那一趟的代数:换了文件、又点了一次「查看…」或开始补交时作废还没回来的那一趟。
    private var listGeneration = 0
    /// 清单那一趟的子命令(每趟一个):作废时发 SIGTERM 停掉。不停的话它接着把文件那一整段 ListenBrainz 收听翻完(超时一小时),
    /// 连开几次浮层再点补交,几个进程一起按每秒一次读,补交那一趟撞上 429 整轮中断。
    private var listChild: ChildPID?
    private static let subcommand = "sync-listens"

    private init() {}

    static func progressURL(debug: Bool) -> URL {
        LyrimusePaths.configFile(debug ? "lyrimuse-listen-import-progress-debug.json" : "lyrimuse-listen-import-progress.json")
    }

    var busy: Bool { previewing || running }

    var state: ListenImportRowState {
        ListenImportRules.rowState(previewing: previewing, readCount: readCount, preview: preview.map(Self.previewSummary),
                                   previewFailed: previewFailed, running: running,
                                   progress: progress.map { (done: $0.done, total: $0.total) }, lastRun: lastRun?.runResult,
                                   runFailed: runFailed)
    }

    static func previewSummary(_ o: ListenSyncService.Outcome) -> ListenImportPreview {
        ListenImportPreview(listens: o.file?.listens ?? 0, eligible: o.eligible, already: o.matched + o.excluded + o.inFlight,
                            oldest: o.oldest, newest: o.newest, blocked: o.blocked,
                            fileError: o.fileError.map(ListenImportFileError.init(code:)), aborted: o.abortedReason,
                            servicesUnknown: o.servicesUnknown)
    }

    /// 点「选择文件…」:只给选 JSON、CSV。
    func chooseFile() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ListenImportRules.fileExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.prompt = L10n.t("选择")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    /// 选了文件:马上预览。
    func open(_ url: URL) {
        guard !busy else { return }
        reset()
        fileURL = url
        startPreview()
    }

    /// 预览没读出来时用同一个文件再读一次。
    func retryPreview() {
        guard let url = fileURL, case .loadFailed = state else { return }
        open(url)
    }

    /// 回到没选文件。
    func reset() {
        guard !busy else { return }
        generation += 1
        cancelList()
        fileURL = nil
        preview = nil
        previewFailed = false
        lastRun = nil
        runFailed = false
        listedItems = nil
        listPresented = false
    }

    private func startPreview() {
        guard let url = fileURL, !busy else { return }
        generation += 1
        let gen = generation
        previewing = true
        readCount = 0
        let poll = pollProgress()
        Task { @MainActor in
            let out = await run(url, dryRun: true, list: false)
            poll.cancel()
            progress = nil
            guard gen == generation else { return }
            previewing = false
            preview = out
            previewFailed = (out == nil)
            ListenBrainzLastfmHistoryStore.shared.noteImport(state)
        }
    }

    func loadList() {
        guard let url = fileURL else { return }
        cancelList()
        let gen = listGeneration
        let lc = ChildPID()
        listChild = lc
        listedItems = nil
        listFailed = false
        Task { @MainActor in
            let out = await run(url, dryRun: true, list: true, listChild: lc)
            guard gen == listGeneration else { return }
            listedItems = out.map { ($0.items ?? []).reversed() }
            listFailed = (out == nil)
        }
    }

    /// 点「补交」或「继续」。
    func startImport() {
        guard let url = fileURL, !busy else { return }
        let state = state
        guard ListenImportRules.canImport(state) || ListenImportRules.canResume(state) else { return }
        running = true
        readCount = 0
        lastRun = nil
        runFailed = false
        listPresented = false
        cancelList()
        let poll = pollProgress()
        Task { @MainActor in
            let out = await run(url, dryRun: false, list: false)
            poll.cancel()
            progress = nil
            running = false
            lastRun = out
            runFailed = (out == nil)
            preview = nil
            listedItems = nil
            // 按这次补交完的状态记:上面的 `state` 是开始补交前的那份。
            ListenBrainzLastfmHistoryStore.shared.noteImport(self.state)
            logger.notice("""
                listen import finished accepted=\(out?.accepted ?? -1, privacy: .public) rejected=\(out?.rejected ?? -1, privacy: .public) \
                unknown=\(out?.unknown ?? -1, privacy: .public) remaining=\(out?.remaining ?? -1, privacy: .public) \
                aborted=\(out?.abortedReason ?? "-", privacy: .public)
                """)
            if let out, out.accepted > 0 {
                ListenBrainzStatsService.shared.refreshBaseline(force: true)
                ListenBrainzStatsService.shared.history.rescan(from: out.oldest, to: out.newest)
            }
        }
    }

    /// 点「停止」:引擎交完手上这一批就停,报的中断原因是 `ListenImportRules.cancelledReason`。
    func stop() {
        guard running, let pid = child.pid else { return }
        kill(pid, SIGTERM)
        logger.notice("listen import stop requested pid=\(pid, privacy: .public)")
    }

    /// `debug/listen-import`:真补交只在换上假 ListenBrainz 时认。
    func debug(_ action: ListenImportDebugAction) {
        switch action {
        case let .open(path): open(URL(fileURLWithPath: path))
        case let .list(on): listPresented = on
        case .start:
            guard ListenBrainzStatsService.shared.debugServer != nil else {
                logger.notice("debug listen import refused: no debug listenbrainz server")
                return
            }
            startImport()
        case .stop: stop()
        case .reset: reset()
        }
    }

    /// 每半秒读一次进度文件(预览时是读 ListenBrainz 的条数,补交时是交到第几条)。
    private func pollProgress() -> Task<Void, Never> {
        let url = Self.progressURL(debug: ListenBrainzStatsService.shared.debugServer != nil)
        _ = FileIO.remove(url)
        return Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let p = await Task.detached(priority: .utility) { FileIO.decodeJSON(ListenSyncService.Progress.self, from: url) }.value
                if let p, !Task.isCancelled {
                    if p.phase == ListenBrainzBackfillRunning.readPhase {
                        self?.readCount = p.done
                    } else if p.total > 0 {
                        self?.progress = p
                    }
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    /// 作废还没回来的清单那一趟,并停掉它的子命令。
    private func cancelList() {
        listGeneration += 1
        listChild?.terminate()
        listChild = nil
    }

    private func run(_ file: URL, dryRun: Bool, list: Bool, listChild: ChildPID? = nil) async -> ListenSyncService.Outcome? {
        let path = LyrimusePaths.bundledEnginePath
        // 预览要读 ListenBrainz 上文件那一整段(一页 1000 条、页间隔 1 秒);补交还要再读一遍再按批交。
        let seconds = dryRun ? 3600 : 3 * 3600
        var args = [Self.subcommand, "-dir", ListenSyncDirection.lastfmToListenBrainz.rawValue, "-file", file.path, "-timeout", String(seconds)]
        if dryRun { args.append("-dry-run") }
        if dryRun, list { args.append("-list") }
        var env = LyrimusePaths.engineProcessEnvironment()
        if let lb = ListenBrainzStatsService.shared.debugServer {
            args += ["-api-root", lb.root, "-user", lb.user]
            env["LISTENBRAINZ_TOKEN"] = lb.token
        }
        let child = list ? listChild : (dryRun ? nil : child)
        return await Task.detached(priority: .userInitiated) { () -> ListenSyncService.Outcome? in
            let result = ProcessRunner.run(path, args, timeout: TimeInterval(seconds + 60), environment: env, captureStderr: true,
                                           onLaunch: { child?.set($0) })
            child?.set(nil)
            guard let result else {
                logger.error("listen import spawn failed: \(path, privacy: .public)")
                return nil
            }
            guard result.succeeded else {
                logger.error("listen import exited \(result.status, privacy: .public) timedOut=\(result.timedOut, privacy: .public): \(result.stderrText, privacy: .public)")
                return nil
            }
            do {
                return try JSONDecoder().decode(ListenSyncService.Outcome.self, from: result.stdout)
            } catch {
                logger.error("listen import decode failed: \(String(describing: error), privacy: .public)")
                return nil
            }
        }.value
    }
}

/// 正在跑的子命令的 pid:起进程的回调在后台线程上写,「停止」、作废清单在主线程上读。补交和收听同步(`ListenSyncService`)共用。
final class ChildPID: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int32?

    var pid: Int32? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ pid: Int32?) {
        lock.lock()
        value = pid
        lock.unlock()
    }

    /// 还在跑就发 SIGTERM(引擎收到后照常收尾退出)。
    func terminate() {
        guard let pid else { return }
        kill(pid, SIGTERM)
    }
}
