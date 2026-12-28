import Foundation

private enum SingleFileAlbumFetchWaitResult<Value: Sendable>: Sendable {
    case value(Value)
    case timedOut
    case cancelled
}

private final class SingleFileAlbumFetchCancelSignal<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var fired: Value?
    private var callbacks: [UUID: @Sendable (Value) -> Void] = [:]

    func subscribe(
        _ callback: @escaping @Sendable (Value) -> Void
    ) -> (id: UUID?, immediate: Value?) {
        lock.lock()
        defer { lock.unlock() }
        if let fired {
            return (nil, fired)
        }
        let id = UUID()
        callbacks[id] = callback
        return (id, nil)
    }

    func unsubscribe(_ id: UUID?) {
        guard let id else { return }
        lock.lock()
        callbacks.removeValue(forKey: id)
        lock.unlock()
    }

    func fire(_ value: Value) {
        lock.lock()
        guard fired == nil else {
            lock.unlock()
            return
        }
        fired = value
        let pending = Array(callbacks.values)
        callbacks.removeAll()
        lock.unlock()
        pending.forEach { $0(value) }
    }
}

private final class SingleFileAlbumFetchWaitGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?
    private var result: Value?
    private var observer: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    func install(_ continuation: CheckedContinuation<Value, Never>) {
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(returning: result)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    func setTasks(observer: Task<Void, Never>, timer: Task<Void, Never>) {
        lock.lock()
        if result == nil {
            self.observer = observer
            self.timer = timer
            lock.unlock()
            return
        }
        lock.unlock()
        observer.cancel()
        timer.cancel()
    }

    func finish(_ result: Value) {
        lock.lock()
        guard self.result == nil else {
            lock.unlock()
            return
        }
        self.result = result
        let continuation = continuation
        self.continuation = nil
        let observer = observer
        self.observer = nil
        let timer = timer
        self.timer = nil
        lock.unlock()

        observer?.cancel()
        timer?.cancel()
        continuation?.resume(returning: result)
    }
}

/// 单文件专辑的异步解析协调器。
///
/// 调用方先 `setCurrentToken`，再 `resolve(token:)`。所有网络结果回到 actor 后都会再次核对
/// `appPID + playSequence + fingerprint`；旧结果返回 `.stale`，既不写入新 token 的缓存，也不会
/// 被当成当前状态。同一指纹的并发请求共享一次网络任务；Apple 优先，只有 Apple 不可达、
/// 明确未命中或拒绝时才继续 MusicBrainz。整次解析有总时限，切换/关闭当前 token 会主动取消
/// 旧任务；超时与取消都不写入负缓存。
public actor SingleFileAlbumResolver {
    public static let defaultTotalTimeout: TimeInterval = 30
    public static let maximumTotalTimeout: TimeInterval = 300

    public enum Outcome: Equatable, Sendable {
        case resolved(SingleFileAlbumPlan)
        case miss
        case stale
        case failed(String)
    }

    private enum FetchOutcome: Equatable, Sendable {
        case resolved(SingleFileAlbumPlan)
        case miss
        case rejected(String)
        case failed(String)
    }

    private struct InFlight {
        let id: UUID
        let task: Task<FetchOutcome, Never>
        let cancelSignal: SingleFileAlbumFetchCancelSignal<
            SingleFileAlbumFetchWaitResult<FetchOutcome>
        >
        let deadline: Date
        var waiters: Int
    }

    private let apple: any SingleFileAlbumProvider
    private let musicBrainz: any SingleFileAlbumProvider
    private let cache: SingleFileAlbumCache
    public let totalTimeout: TimeInterval
    private let clock: @Sendable () -> Date
    private var currentTokenValue: SingleFileAlbumResolutionToken?
    private var currentTokenGeneration: UInt64 = 0
    private var inFlight: [String: InFlight] = [:]

    public init(
        apple: any SingleFileAlbumProvider,
        musicBrainz: any SingleFileAlbumProvider,
        cache: SingleFileAlbumCache,
        totalTimeout: TimeInterval = SingleFileAlbumResolver.defaultTotalTimeout,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.apple = apple
        self.musicBrainz = musicBrainz
        self.cache = cache
        self.totalTimeout = Self.boundedTimeout(totalTimeout)
        self.clock = clock
    }

    public func setCurrentToken(_ token: SingleFileAlbumResolutionToken?) {
        guard currentTokenValue != token else { return }
        currentTokenValue = token
        let jobs = Array(inFlight.values)
        inFlight.removeAll()
        jobs.forEach { job in
            job.cancelSignal.fire(.cancelled)
            job.task.cancel()
        }
    }

    public func advanceCurrentToken(_ token: SingleFileAlbumResolutionToken?, generation: UInt64) {
        guard generation > currentTokenGeneration else { return }
        currentTokenGeneration = generation
        setCurrentToken(token)
    }

    public func clearCurrentToken(ifMatches token: SingleFileAlbumResolutionToken) {
        guard currentTokenValue == token else { return }
        setCurrentToken(nil)
    }

    public func currentToken() -> SingleFileAlbumResolutionToken? {
        currentTokenValue
    }

    public func resolve(token: SingleFileAlbumResolutionToken) async -> Outcome {
        guard currentTokenValue == token else { return .stale }
        let fingerprint = token.fingerprint
        switch cache.lookup(for: fingerprint, now: clock()) {
        case .resolved(let plan):
            return .resolved(plan)
        case .negative:
            return .miss
        case .none:
            break
        }

        let key = fingerprint.cacheKey
        let job: InFlight
        if let existing = inFlight[key] {
            guard Self.remainingTime(until: existing.deadline, now: clock()) > 0 else {
                expireJob(key: key, id: existing.id, task: existing.task)
                return .failed("解析超时")
            }
            var joined = existing
            joined.waiters += 1
            inFlight[key] = joined
            job = joined
        } else {
            let id = UUID()
            let apple = apple
            let musicBrainz = musicBrainz
            let task = Task.detached(priority: .utility) { [fingerprint, apple, musicBrainz] () -> FetchOutcome in
                guard !Task.isCancelled else { return .failed("解析已取消") }
                return await Self.fetch(fingerprint: fingerprint, apple: apple, musicBrainz: musicBrainz)
            }
            job = InFlight(
                id: id,
                task: task,
                cancelSignal: SingleFileAlbumFetchCancelSignal(),
                deadline: clock().addingTimeInterval(totalTimeout),
                waiters: 1
            )
            inFlight[key] = job
        }

        let remaining = Self.remainingTime(until: job.deadline, now: clock())
        guard remaining > 0 else {
            expireJob(key: key, id: job.id, task: job.task)
            return .failed("解析超时")
        }
        let waited = await Self.waitForFetch(
            job.task,
            timeout: remaining,
            cancelSignal: job.cancelSignal
        )
        guard currentTokenValue == token else { return .stale }

        let fetched: FetchOutcome
        switch waited {
        case .value(let value):
            finishWaiter(key: key, id: job.id, cancelUnfinished: false)
            guard Self.remainingTime(until: job.deadline, now: clock()) > 0 else {
                expireJob(key: key, id: job.id, task: job.task)
                return .failed("解析超时")
            }
            guard !Task.isCancelled else { return .failed("解析已取消") }
            fetched = value
        case .timedOut:
            expireJob(key: key, id: job.id, task: job.task)
            return .failed("解析超时")
        case .cancelled:
            finishWaiter(key: key, id: job.id, cancelUnfinished: true)
            return .failed("解析已取消")
        }
        guard currentTokenValue == token else { return .stale }

        switch fetched {
        case .resolved(let plan):
            guard SingleFileAlbumValidator.validate(plan: plan, fingerprint: fingerprint) else {
                return .failed("解析结果未通过父文件指纹校验")
            }
            cache.store(plan: plan, for: fingerprint, now: clock())
            return .resolved(plan)
        case .miss:
            cache.storeMiss(for: fingerprint, now: clock())
            return .miss
        case .rejected(let reason):
            cache.storeRejected(for: fingerprint, reason: reason, now: clock())
            return .miss
        case .failed(let reason):
            return .failed(reason)
        }
    }

    private func expireJob(key: String, id: UUID, task: Task<FetchOutcome, Never>) {
        if inFlight[key]?.id == id {
            inFlight[key]?.cancelSignal.fire(.timedOut)
            inFlight.removeValue(forKey: key)
        }
        task.cancel()
    }

    private func finishWaiter(key: String, id: UUID, cancelUnfinished: Bool) {
        guard var job = inFlight[key], job.id == id else { return }
        job.waiters = max(0, job.waiters - 1)
        if job.waiters == 0 {
            inFlight.removeValue(forKey: key)
            if cancelUnfinished {
                job.task.cancel()
            }
        } else {
            inFlight[key] = job
        }
    }

    private static func boundedTimeout(_ raw: TimeInterval) -> TimeInterval {
        guard raw.isFinite, raw > 0 else { return defaultTotalTimeout }
        return min(raw, maximumTotalTimeout)
    }

    private static func remainingTime(until deadline: Date, now: Date) -> TimeInterval {
        let remaining = deadline.timeIntervalSince(now)
        guard remaining.isFinite, remaining > 0 else { return 0 }
        return min(remaining, maximumTotalTimeout)
    }

    private nonisolated static func waitForFetch(
        _ task: Task<FetchOutcome, Never>,
        timeout: TimeInterval,
        cancelSignal: SingleFileAlbumFetchCancelSignal<
            SingleFileAlbumFetchWaitResult<FetchOutcome>
        >
    ) async -> SingleFileAlbumFetchWaitResult<FetchOutcome> {
        guard timeout.isFinite, timeout > 0 else { return .timedOut }
        let gate = SingleFileAlbumFetchWaitGate<SingleFileAlbumFetchWaitResult<FetchOutcome>>()
        let subscription = cancelSignal.subscribe { result in
            gate.finish(result)
        }
        if let immediate = subscription.immediate {
            return immediate
        }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.install(continuation)
                let observer = Task.detached {
                    gate.finish(.value(await task.value))
                }
                let timer = Task.detached {
                    do {
                        try await Task.sleep(for: .seconds(timeout))
                    } catch {
                        return
                    }
                    gate.finish(.timedOut)
                }
                gate.setTasks(observer: observer, timer: timer)
            }
        } onCancel: {
            gate.finish(.cancelled)
        }
        cancelSignal.unsubscribe(subscription.id)
        return result
    }

    private nonisolated static func fetch(
        fingerprint: SingleFileAlbumFingerprint,
        apple: any SingleFileAlbumProvider,
        musicBrainz: any SingleFileAlbumProvider
    ) async -> FetchOutcome {
        guard !Task.isCancelled else { return .failed("解析已取消") }
        let appleResult = sanitized(await apple.resolve(fingerprint: fingerprint), fingerprint: fingerprint)
        guard !Task.isCancelled else { return .failed("解析已取消") }
        if case .found(let plan) = appleResult {
            return .resolved(plan)
        }

        let appleFailure: String?
        switch appleResult {
        case .unreached(let reason):
            appleFailure = "Apple 不可达：\(reason)"
        case .found, .miss, .rejected:
            appleFailure = nil
        }

        let musicBrainzResult = sanitized(await musicBrainz.resolve(fingerprint: fingerprint), fingerprint: fingerprint)
        guard !Task.isCancelled else { return .failed("解析已取消") }
        switch musicBrainzResult {
        case .found(let plan):
            return .resolved(plan)
        case .unreached(let reason):
            let mbFailure = "MusicBrainz 不可达：\(reason)"
            return .failed([appleFailure, mbFailure].compactMap { $0 }.joined(separator: "；"))
        case .miss, .rejected:
            if let appleFailure {
                let mbMiss = "MusicBrainz 明确未命中"
                return .failed("\(appleFailure)；\(mbMiss)")
            }
        }

        switch (appleResult, musicBrainzResult) {
        case (.rejected(let appleReason), .rejected(let mbReason)):
            return .rejected("Apple：\(appleReason)；MusicBrainz：\(mbReason)")
        case (.rejected(let reason), _), (_, .rejected(let reason)):
            return .rejected(reason)
        default:
            return .miss
        }
    }

    private nonisolated static func sanitized(
        _ result: SingleFileAlbumProviderResult,
        fingerprint: SingleFileAlbumFingerprint
    ) -> SingleFileAlbumProviderResult {
        guard case .found(let plan) = result else { return result }
        guard SingleFileAlbumValidator.validate(plan: plan, fingerprint: fingerprint) else {
            return .rejected("提供方返回的曲目表未通过校验")
        }
        return result
    }
}
