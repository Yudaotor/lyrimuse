import Foundation
import LyrimuseCore
import os

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "bergamot-models")

/// Bergamot 翻译模型的下载、删除和当前状态。做在单例里:下载要几十秒,期间设置窗口可以关掉。
/// 一次只下一种语言,其余排队;引擎看模型目录的改动时间自己接上,不用通知它。
@MainActor
final class BergamotModelStore: ObservableObject {
    static let shared = BergamotModelStore()

    enum Problem: Equatable {
        case network, corrupted, disk
        case noSpace(Int64)
    }

    /// 已下载的方向(「ja-en」)。
    @Published private(set) var installed: Set<String> = []
    @Published private(set) var installedBytes: Int64 = 0
    /// 正在下载和排队的源语言 → 已完成的比例;排队的是 0。
    @Published private(set) var progress: [String: Double] = [:]
    @Published private(set) var problem: Problem?
    /// 翻译来源里 Bergamot 那一行下面的模型段展开没有(那一行的下载按钮开合)。放在这里是为了深链 `debug/translation-models`
    /// 和设置搜索能展开它。
    @Published var expanded = false
    @Published var showsAllLanguages = false

    private let root = LyrimusePaths.configFile(BergamotModelInstaller.directoryName)
    private var jobs: [String: Task<Void, Never>] = [:]
    private var lastJob: Task<Void, Never>?
    /// 正在下的那一种;一次只下一种,其余在 jobs 里排队。
    private var running: String?

    nonisolated private static let helperURL = Bundle.main.bundleURL
        .appendingPathComponent("Contents/Resources/lyrics-translate-bergamot")

    /// 这个构建里带没带翻译程序;没带就整段不显示。
    static let isAvailable = FileManager.default.isExecutableFile(atPath: helperURL.path)

    private init() {
        BergamotModelInstaller.sweepStaging(in: root)
        refresh()
    }

    func refresh() {
        installed = BergamotModelInstaller.installed(in: root)
        installedBytes = BergamotModelInstaller.installedBytes(in: root)
    }

    func missing(from source: String, to target: String) -> [BergamotModelPack] {
        BergamotModelCatalog.route(from: source, to: target).filter { !installed.contains($0.id) }
    }

    /// 翻成 target 时列出几种歌词语言、其中几种的模型已下齐(两跳的两个都在才算)。
    func readiness(to target: String) -> (ready: Int, total: Int) {
        let all = BergamotModelCatalog.sources(for: target)
        return (all.filter { missing(from: $0, to: target).isEmpty }.count, all.count)
    }

    /// 已下载、但翻成 target 用不到的方向。
    func unused(for target: String) -> [BergamotModelPack] {
        let used = Set(BergamotModelCatalog.sources(for: target)
            .flatMap { BergamotModelCatalog.route(from: $0, to: target).map(\.id) })
        return installed.subtracting(used).sorted().compactMap { BergamotModelCatalog.packs[$0] }
    }

    func download(_ source: String, to target: String) {
        guard jobs[source] == nil, !missing(from: source, to: target).isEmpty else { return }
        problem = nil
        progress[source] = 0
        let previous = lastJob
        let job = Task { [weak self] in
            await previous?.value
            // 排队时被取消的不跑:cancel 已经把它从队里撤掉,这里再跑 run 会把同一种重新排进来的那份清掉。
            guard !Task.isCancelled else { return }
            await self?.run(source, to: target)
        }
        jobs[source] = job
        lastJob = job
    }

    func cancel(_ source: String) {
        jobs[source]?.cancel()
        // 还在排队的当场撤掉:它的任务要等前面那一种下完才醒。正在下的由 run 收尾时撤。
        guard running != source else { return }
        jobs[source] = nil
        progress[source] = nil
    }

    func remove(_ packs: [BergamotModelPack]) {
        for pack in packs {
            do {
                try BergamotModelInstaller.remove(pack.id, from: root)
                logger.notice("removed model \(pack.id, privacy: .public)")
            } catch {
                problem = .disk
                logger.error("remove model \(pack.id, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            }
        }
        refresh()
    }

    private func run(_ source: String, to target: String) async {
        running = source
        defer {
            running = nil
            jobs[source] = nil
            progress[source] = nil
            refresh()
        }
        // 排到时再算缺哪几个:前面那一种可能已经把共用的英语模型下好了。
        let packs = missing(from: source, to: target)
        let total = max(1, packs.reduce(0) { $0 + $1.downloadSize })
        let installer = BergamotModelInstaller(root: root, fetch: Self.fetch, unpack: Self.unpack)
        var done: Int64 = 0
        do {
            for pack in packs {
                try Task.checkCancellation()
                let base = done
                try await installer.install(pack) { [weak self] received in
                    let fraction = Double(base + received) / Double(total)
                    Task { @MainActor in
                        // 回报是异步到的,收尾之后才到的不能把这一格又点亮。
                        guard let self, let shown = self.progress[source], fraction - shown >= 0.01 else { return }
                        self.progress[source] = fraction
                    }
                }
                done += pack.downloadSize
                refresh()
                logger.notice("installed model \(pack.id, privacy: .public) \(pack.version, privacy: .public)")
            }
        } catch is CancellationError {
            logger.notice("model download for \(source, privacy: .public) cancelled")
        } catch {
            switch error as? BergamotModelInstaller.Failure {
            case .corrupted: problem = .corrupted
            case let .noSpace(needed): problem = .noSpace(needed)
            case .disk: problem = .disk
            case .download, nil: problem = .network
            }
            logger.error("model download for \(source, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - 下载与解压

    nonisolated private static let fetch: BergamotModelInstaller.Fetch = { url, destination, progress in
        let transfer = BergamotTransfer(destination: destination, progress: progress)
        try await withTaskCancellationHandler {
            try await transfer.run(url)
        } onCancel: {
            transfer.cancel()
        }
    }

    /// 解压交给随包的翻译程序(zstd 系统里没有现成的解码)。
    nonisolated private static let unpack: BergamotModelInstaller.Unpack = { input, output in
        let request = try SafeSerialization.jsonDataThrowing(["mode": "unpack", "input": input.path, "output": output.path])
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<ProcessRunner.Result?, Never>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: ProcessRunner.run(helperURL.path, [], timeout: 120, input: request))
            }
        }
        guard let result, result.status == 0 else {
            throw BergamotModelInstaller.Failure.corrupted(String((result?.stdoutText ?? "helper did not start").prefix(200)))
        }
    }
}

/// 一次带进度的下载。`URLSession.download(for:)` 的异步版不回报进度,所以走委托。
private final class BergamotTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var session: URLSession?
    private var cancelled = false
    /// 搬走下好的文件时出的错;`didCompleteWithError` 那时报的是成功。
    private var moveError: Error?

    init(destination: URL, progress: @escaping @Sendable (Int64) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    func run(_ url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 1800
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            lock.lock()
            let stop = cancelled
            if !stop {
                self.continuation = continuation
                self.session = session
            }
            lock.unlock()
            guard !stop else {
                session.invalidateAndCancel()
                continuation.resume(throwing: CancellationError())
                return
            }
            session.downloadTask(with: url).resume()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let session = session
        lock.unlock()
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            moveError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        let cancelled = cancelled
        lock.unlock()
        session.finishTasksAndInvalidate()
        if cancelled {
            continuation?.resume(throwing: CancellationError())
        } else if let failure = error ?? moveError {
            continuation?.resume(throwing: failure)
        } else {
            continuation?.resume()
        }
    }
}
