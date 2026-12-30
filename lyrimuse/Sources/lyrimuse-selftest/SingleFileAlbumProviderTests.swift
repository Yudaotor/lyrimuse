import Foundation
import LyrimuseCore

private final class SFAProviderBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?

    func set(_ value: T) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func get() -> T? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private func sfaBlocking<T: Sendable>(_ body: @escaping @Sendable () async -> T) -> T {
    let box = SFAProviderBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        box.set(await body())
        done.signal()
    }
    done.wait()
    return box.get()!
}

private final class SFATestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ value: Date) {
        self.value = value
    }

    func read() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ date: Date) {
        lock.lock()
        value = date
        lock.unlock()
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        value = value.addingTimeInterval(seconds)
        lock.unlock()
    }
}

private actor SFAAsyncLatch {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        guard !opened else { return }
        opened = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}

private final class SFAFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class SFAHTTPTransportStub: SingleFileAlbumHTTPTransport, @unchecked Sendable {
    enum Outcome: Sendable {
        case response(SingleFileAlbumHTTPResponse)
        case failure(String)
    }

    private let lock = NSLock()
    private var outcomes: [Outcome]
    private var recorded: [SingleFileAlbumHTTPRequest] = []

    init(_ outcomes: [Outcome]) {
        self.outcomes = outcomes
    }

    private func takeOutcome(for request: SingleFileAlbumHTTPRequest) -> Outcome? {
        lock.withLock {
            recorded.append(request)
            return outcomes.isEmpty ? nil : outcomes.removeFirst()
        }
    }

    func send(_ request: SingleFileAlbumHTTPRequest) async throws -> SingleFileAlbumHTTPResponse {
        guard let outcome = takeOutcome(for: request) else {
            throw URLError(.resourceUnavailable)
        }
        switch outcome {
        case .response(let response):
            return response
        case .failure(let message):
            throw NSError(domain: "SFAHTTPTransportStub", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    var requests: [SingleFileAlbumHTTPRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}

private final class SFASequencedProvider: SingleFileAlbumProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [SingleFileAlbumProviderResult]
    private let fallback: SingleFileAlbumProviderResult
    private let started: SFAAsyncLatch?
    private let release: SFAAsyncLatch?
    private let cancelled: SFAFlag?
    private var calls = 0

    init(
        _ results: [SingleFileAlbumProviderResult],
        fallback: SingleFileAlbumProviderResult = .miss,
        started: SFAAsyncLatch? = nil,
        release: SFAAsyncLatch? = nil,
        cancelled: SFAFlag? = nil
    ) {
        self.results = results
        self.fallback = fallback
        self.started = started
        self.release = release
        self.cancelled = cancelled
    }

    private func takeResult() -> SingleFileAlbumProviderResult {
        lock.withLock {
            calls += 1
            return results.isEmpty ? fallback : results.removeFirst()
        }
    }

    func resolve(fingerprint: SingleFileAlbumFingerprint) async -> SingleFileAlbumProviderResult {
        let result = takeResult()
        if let started { await started.open() }
        if let release {
            let cancelled = cancelled
            await withTaskCancellationHandler {
                await release.wait()
            } onCancel: {
                cancelled?.set()
            }
        } else if Task.isCancelled {
            cancelled?.set()
        }
        if Task.isCancelled {
            cancelled?.set()
        }
        return result
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }
}

private func sfaResponse(
    _ json: String,
    status: Int = 200,
    headers: [String: String] = [:]
) -> SingleFileAlbumHTTPResponse {
    SingleFileAlbumHTTPResponse(statusCode: status, headers: headers, body: Data(json.utf8))
}

private func sfaFingerprint(
    artist: String = "Artist",
    album: String = "Album",
    title: String = "Album",
    durationMs: Int64 = 380_000,
    localFile: String? = "/tmp/album.flac"
) -> SingleFileAlbumFingerprint {
    SingleFileAlbumFingerprint(
        player: "TestPlayer",
        bundleIdentifier: "com.example.test",
        title: title,
        artist: artist,
        album: album,
        durationMs: durationMs,
        localFile: localFile
    )
}

private func sfaPlan(
    source: SingleFileAlbumSource,
    artist: String = "Artist",
    album: String = "Album",
    selectedDisc: Int? = 1
) -> SingleFileAlbumPlan {
    SingleFileAlbumPlan(
        artist: artist,
        album: album,
        selectedDisc: selectedDisc,
        tracks: [
            SingleFileAlbumTrack(disc: 1, track: 1, title: "One", durationMs: 180_000, startMs: 0, endMs: 180_000),
            SingleFileAlbumTrack(disc: 1, track: 2, title: "Two", durationMs: 200_000, startMs: 180_000, endMs: 380_000),
        ],
        totalDurationMs: 380_000,
        source: source
    )
}

private func sfaQuery(_ url: URL) -> [String: String] {
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
}

private func sfaContains(_ reason: String, _ needle: String) -> Bool {
    reason.localizedCaseInsensitiveContains(needle)
}

private let sfaAppleSearchJSON = #"""
{"results":[{"wrapperType":"collection","collectionId":99,"collectionName":"Album","artistName":"Artist"}]}
"""#

private let sfaAppleLookupJSON = #"""
{"results":[
  {"wrapperType":"track","kind":"song","collectionId":99,"collectionName":"Album","collectionArtistName":"Artist","trackId":1,"trackName":"One","trackNumber":1,"discNumber":1,"trackTimeMillis":180000},
  {"wrapperType":"track","kind":"song","collectionId":99,"collectionName":"Album","collectionArtistName":"Artist","trackId":2,"trackName":"Two","trackNumber":2,"discNumber":1,"trackTimeMillis":200000}
]}
"""#

private let sfaMusicBrainzSearchJSON = #"""
{"releases":[{"id":"release-1","title":"Album","score":100}]}
"""#

private let sfaMusicBrainzDetailJSON = #"""
{"id":"release-1","artist-credit":[{"name":"Artist","joinphrase":" & ","artist":{"name":"Artist"}},{"name":"Guest","joinphrase":"","artist":{"name":"Guest"}}],"media":[{"position":1,"tracks":[{"position":1,"title":"One","length":180000},{"position":2,"title":"Two","length":200000}]}]}
"""#

@MainActor
func runSingleFileAlbumProviderTests() {
    print("\n== 单文件专辑 provider / 缓存 / resolver ==")

    let tempRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("lyrimuse-selftest-single-file-album-\(getpid())-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let fingerprint = sfaFingerprint()

    // ---- Apple：命中、请求形状与严格证据 ----
    do {
        let transport = SFAHTTPTransportStub([
            .response(sfaResponse(sfaAppleSearchJSON)),
            .response(sfaResponse(sfaAppleLookupJSON)),
        ])
        let provider = AppleCatalogProvider(
            storefronts: ["tw"],
            transport: transport,
            gate: ITunesSearchGate(store: nil),
            clock: { t0 }
        )
        let result: SingleFileAlbumProviderResult = sfaBlocking { await provider.resolve(fingerprint: fingerprint) }
        expectEqual(result, .found(sfaPlan(source: .appleCatalog)), "Apple: 专辑搜索 + lookup 命中并生成完整时间轴")
        expectEqual(transport.requests.count, 2, "Apple: 命中只发搜索和 lookup 两次请求")
        expectEqual(transport.requests.first?.url.host, "itunes.apple.com", "Apple: 请求发往 iTunes Search")
        expectEqual(transport.requests.first?.url.path, "/search", "Apple: 第一跳是专辑搜索")
        expectEqual(sfaQuery(transport.requests[0].url)["entity"], "album", "Apple: 先按 album 搜索")
        expectEqual(sfaQuery(transport.requests[0].url)["country"], "tw", "Apple: 使用配置的 storefront")
        expectEqual(transport.requests[1].url.path, "/lookup", "Apple: 第二跳是按 collection lookup")
        expectEqual(sfaQuery(transport.requests[1].url)["id"], "99", "Apple: lookup 使用搜索结果里的 collectionId")
        expectEqual(sfaQuery(transport.requests[1].url)["entity"], "song", "Apple: lookup 取曲目")
    }

    do {
        let songSearch = #"""
        {"results":[{"wrapperType":"track","kind":"song","collectionId":99,"collectionName":"Album","artistName":"Artist","trackName":"One","trackNumber":1,"trackTimeMillis":180000}]}
        """#
        let transport = SFAHTTPTransportStub([
            .response(sfaResponse(#"{"results":[]}"#)),
            .response(sfaResponse(songSearch)),
            .response(sfaResponse(sfaAppleLookupJSON)),
        ])
        let provider = AppleCatalogProvider(
            storefronts: ["tw"],
            transport: transport,
            gate: ITunesSearchGate(store: nil),
            clock: { t0 }
        )
        let result: SingleFileAlbumProviderResult = sfaBlocking { await provider.resolve(fingerprint: fingerprint) }
        expectEqual(result, .found(sfaPlan(source: .appleCatalog)), "Apple: album 搜索为空时改搜 song 再 lookup")
        expectEqual(transport.requests.map(\.url.path), ["/search", "/search", "/lookup"], "Apple: song 兜底共三跳")
        expectEqual(transport.requests.map { sfaQuery($0.url)["entity"] }, ["album", "song", "song"], "Apple: song 兜底实体顺序")
    }

    do {
        let incomplete = #"""
        {"results":[
          {"wrapperType":"track","kind":"song","collectionId":99,"collectionName":"Album","collectionArtistName":"Artist","trackName":"One","trackNumber":1,"discNumber":1,"trackTimeMillis":180000},
          {"wrapperType":"track","kind":"song","collectionId":99,"collectionName":"Album","collectionArtistName":"Artist","trackName":"Two","trackNumber":2,"discNumber":1}
        ]}
        """#
        let transport = SFAHTTPTransportStub([
            .response(sfaResponse(sfaAppleSearchJSON)),
            .response(sfaResponse(incomplete)),
        ])
        let provider = AppleCatalogProvider(
            storefronts: ["tw"],
            transport: transport,
            gate: ITunesSearchGate(store: nil),
            clock: { t0 }
        )
        let result: SingleFileAlbumProviderResult = sfaBlocking { await provider.resolve(fingerprint: fingerprint) }
        if case .rejected(let reason) = result {
            expectEqual(sfaContains(reason, "缺少标题或时长"), true, "Apple: 曲目缺时长时明确拒绝")
        } else {
            expectEqual(result, .rejected("期望拒绝"), "Apple: 曲目缺时长时明确拒绝")
        }
        expectEqual(transport.requests.count, 2, "Apple: 残缺 lookup 不继续误用")
    }

    do {
        let wrongAlbumLookup = #"""
        {"results":[
          {"wrapperType":"track","kind":"song","collectionId":99,"collectionName":"不同专辑","collectionArtistName":"Artist","trackName":"One","trackNumber":1,"discNumber":1,"trackTimeMillis":180000},
          {"wrapperType":"track","kind":"song","collectionId":99,"collectionName":"不同专辑","collectionArtistName":"Artist","trackName":"Two","trackNumber":2,"discNumber":1,"trackTimeMillis":200000}
        ]}
        """#
        let transport = SFAHTTPTransportStub([
            .response(sfaResponse(sfaAppleSearchJSON)),
            .response(sfaResponse(wrongAlbumLookup)),
        ])
        let provider = AppleCatalogProvider(
            storefronts: ["tw"],
            transport: transport,
            gate: ITunesSearchGate(store: nil),
            clock: { t0 }
        )
        let result: SingleFileAlbumProviderResult = sfaBlocking {
            await provider.resolve(fingerprint: sfaFingerprint(album: "目标专辑", title: "另一个标题"))
        }
        if case .rejected = result {
            expectEqual(true, true, "Apple: 仅总时长相同但标题/专辑无直接证据时拒绝")
        } else {
            expectEqual(result, .rejected("期望拒绝"), "Apple: 仅总时长相同但标题/专辑无直接证据时拒绝")
        }
    }

    do {
        let emptyTransport = SFAHTTPTransportStub([
            .response(sfaResponse(#"{"results":[]}"#)),
            .response(sfaResponse(#"{"results":[]}"#)),
        ])
        let provider = AppleCatalogProvider(
            storefronts: ["tw"],
            transport: emptyTransport,
            gate: ITunesSearchGate(store: nil),
            clock: { t0 }
        )
        expectEqual(sfaBlocking { await provider.resolve(fingerprint: fingerprint) }, .miss,
                    "Apple: album 与 song 均无结果返回 miss")
        expectEqual(emptyTransport.requests.count, 2, "Apple: 空结果走完 album/song 两跳")

        let invalidTransport = SFAHTTPTransportStub([])
        let invalidProvider = AppleCatalogProvider(
            storefronts: ["tw"],
            transport: invalidTransport,
            gate: ITunesSearchGate(store: nil),
            clock: { t0 }
        )
        let invalid = sfaBlocking { await invalidProvider.resolve(fingerprint: sfaFingerprint(artist: " ", durationMs: 0)) }
        if case .rejected(let reason) = invalid {
            expectEqual(sfaContains(reason, "缺少歌手"), true, "Apple: 父文件信息不足时不发网络请求")
        } else {
            expectEqual(invalid, .rejected("期望拒绝"), "Apple: 父文件信息不足时不发网络请求")
        }
        expectEqual(invalidTransport.requests.count, 0, "Apple: 本地拒绝不触发请求")
    }

    do {
        let transport = SFAHTTPTransportStub([
            .response(sfaResponse("", status: 429, headers: ["Retry-After": "60"])),
        ])
        let gate = ITunesSearchGate(store: nil)
        let provider = AppleCatalogProvider(
            storefronts: ["tw"],
            transport: transport,
            gate: gate,
            clock: { t0 }
        )
        let first = sfaBlocking { await provider.resolve(fingerprint: fingerprint) }
        if case .unreached(let reason) = first {
            expectEqual(sfaContains(reason, "HTTP 429"), true, "Apple: 429 返回 unreached 而非 miss")
        } else {
            expectEqual(first, .unreached("期望不可达"), "Apple: 429 返回 unreached 而非 miss")
        }
        expectEqual(gate.coolingDown(now: t0.addingTimeInterval(1)), true, "Apple: 429 写入退避窗口")
        let second = sfaBlocking { await provider.resolve(fingerprint: fingerprint) }
        if case .unreached(let reason) = second {
            expectEqual(sfaContains(reason, "冷却"), true, "Apple: 冷却窗口内不再发请求")
        } else {
            expectEqual(second, .unreached("期望冷却"), "Apple: 冷却窗口内不再发请求")
        }
        expectEqual(transport.requests.count, 1, "Apple: 冷却拒绝没有额外网络请求")
    }

    // ---- MusicBrainz：命中、转义、唱片集与限速 ----
    do {
        let transport = SFAHTTPTransportStub([
            .response(sfaResponse(sfaMusicBrainzSearchJSON)),
            .response(sfaResponse(sfaMusicBrainzDetailJSON)),
        ])
        let pacer = MusicBrainzRequestPacer(interval: 0, store: nil, clock: { t0 })
        let provider = MusicBrainzProvider(transport: transport, pacer: pacer)
        let mbFingerprint = sfaFingerprint(artist: "Artist & Guest", album: "Album", title: "Album")
        let result: SingleFileAlbumProviderResult = sfaBlocking { await provider.resolve(fingerprint: mbFingerprint) }
        expectEqual(
            result,
            .found(sfaPlan(source: .musicBrainz, artist: "Artist & Guest", album: "Album")),
            "MusicBrainz: 解析 artist-credit 并命中"
        )
        expectEqual(transport.requests.count, 2, "MusicBrainz: 命中只发 release 搜索与详情")
        expectEqual(transport.requests.first?.url.host, "musicbrainz.org", "MusicBrainz: 请求发往官方 API")
        expectEqual(transport.requests.first?.url.path, "/ws/2/release", "MusicBrainz: 第一跳搜索 release")
        expectEqual(transport.requests.last?.url.path, "/ws/2/release/release-1", "MusicBrainz: 第二跳读取 release 详情")
        expectEqual(sfaQuery(transport.requests.last?.url ?? URL(fileURLWithPath: "/"))["inc"],
                    "recordings+artist-credits", "MusicBrainz: 详情请求曲目与 artist-credit")
        expectEqual(transport.requests.first?.headers["User-Agent"], MusicBrainzProvider.userAgent,
                    "MusicBrainz: 带稳定的 User-Agent")
    }

    do {
        let multiDiscDetail = #"""
        {"id":"release-multi","title":"Album","artist-credit":[{"name":"Artist","joinphrase":"","artist":{"name":"Artist"}}],"media":[
          {"position":1,"tracks":[{"position":1,"title":"D1-1","length":30000},{"position":2,"title":"D1-2","length":40000}]},
          {"position":2,"tracks":[{"position":1,"title":"D2-1","length":50000},{"position":2,"title":"D2-2","length":60000}]}
        ]}
        """#
        let search = #"{"releases":[{"id":"release-multi","title":"Album","score":99}]}"#
        let transport = SFAHTTPTransportStub([
            .response(sfaResponse(search)),
            .response(sfaResponse(multiDiscDetail)),
        ])
        let provider = MusicBrainzProvider(
            transport: transport,
            pacer: MusicBrainzRequestPacer(interval: 0, store: nil, clock: { t0 })
        )
        let discTwoFingerprint = sfaFingerprint(album: "Album CD2", title: "Album CD2", durationMs: 110_000)
        let expected = SingleFileAlbumPlan(
            artist: "Artist",
            album: "Album",
            selectedDisc: 2,
            tracks: [
                SingleFileAlbumTrack(disc: 2, track: 1, title: "D2-1", durationMs: 50_000, startMs: 0, endMs: 50_000),
                SingleFileAlbumTrack(disc: 2, track: 2, title: "D2-2", durationMs: 60_000, startMs: 50_000, endMs: 110_000),
            ],
            totalDurationMs: 110_000,
            source: .musicBrainz
        )
        expectEqual(sfaBlocking { await provider.resolve(fingerprint: discTwoFingerprint) }, .found(expected),
                    "MusicBrainz: 多碟候选按显式 CD2 选择单碟并重建子时间轴")
    }

    do {
        let transport = SFAHTTPTransportStub([
            .response(sfaResponse(#"{"releases":[]}"#)),
        ])
        let provider = MusicBrainzProvider(
            transport: transport,
            pacer: MusicBrainzRequestPacer(interval: 0, store: nil, clock: { t0 })
        )
        let escapedFingerprint = sfaFingerprint(artist: #"A\B"#, album: #"AC/DC "Live""#, title: #"AC/DC "Live""#, durationMs: 1_000)
        expectEqual(sfaBlocking { await provider.resolve(fingerprint: escapedFingerprint) }, .miss,
                    "MusicBrainz: 空搜索结果返回 miss")
        let query = sfaQuery(transport.requests[0].url)["query"] ?? ""
        expectEqual(query, #"release:"AC/DC \"Live\"" AND artist:"A\\B""#,
                    "MusicBrainz: Lucene 引号与反斜杠正确转义")
    }

    do {
        let malformedID = #"{"releases":[{"id":"../evil","title":"Album","score":100}]}"#
        let transport = SFAHTTPTransportStub([
            .response(sfaResponse(malformedID)),
        ])
        let provider = MusicBrainzProvider(
            transport: transport,
            pacer: MusicBrainzRequestPacer(interval: 0, store: nil, clock: { t0 })
        )
        let result: SingleFileAlbumProviderResult = sfaBlocking { await provider.resolve(fingerprint: fingerprint) }
        if case .rejected(let reason) = result {
            expectEqual(sfaContains(reason, "无效 ID"), true, "MusicBrainz: 非法 release ID 明确拒绝")
        } else {
            expectEqual(result, .rejected("期望拒绝"), "MusicBrainz: 非法 release ID 明确拒绝")
        }
        expectEqual(transport.requests.count, 1, "MusicBrainz: 非法 ID 不拼进详情路径")
    }

    do {
        let missingLength = #"""
        {"id":"release-1","title":"Album","artist-credit":[{"name":"Artist","joinphrase":""}],"media":[{"position":1,"tracks":[{"position":1,"title":"One","length":180000},{"position":2,"title":"Two"}]}]}
        """#
        let transport = SFAHTTPTransportStub([
            .response(sfaResponse(sfaMusicBrainzSearchJSON)),
            .response(sfaResponse(missingLength)),
        ])
        let provider = MusicBrainzProvider(
            transport: transport,
            pacer: MusicBrainzRequestPacer(interval: 0, store: nil, clock: { t0 })
        )
        let result: SingleFileAlbumProviderResult = sfaBlocking { await provider.resolve(fingerprint: sfaFingerprint(artist: "Artist")) }
        if case .rejected(let reason) = result {
            expectEqual(sfaContains(reason, "时长或标题"), true, "MusicBrainz: 任一曲目缺时长时拒绝")
        } else {
            expectEqual(result, .rejected("期望拒绝"), "MusicBrainz: 任一曲目缺时长时拒绝")
        }
    }

    do {
        let clock = SFATestClock(t0)
        let transport = SFAHTTPTransportStub([
            .response(sfaResponse("", status: 429, headers: ["Retry-After": "17"])),
            .response(sfaResponse(#"{"releases":[]}"#)),
        ])
        let pacer = MusicBrainzRequestPacer(interval: 0, store: nil, clock: { clock.read() })
        let provider = MusicBrainzProvider(transport: transport, pacer: pacer)
        let first = sfaBlocking { await provider.resolve(fingerprint: fingerprint) }
        if case .unreached(let reason) = first {
            expectEqual(sfaContains(reason, "429"), true, "MusicBrainz: 429 返回 unreached")
        } else {
            expectEqual(first, .unreached("期望不可达"), "MusicBrainz: 429 返回 unreached")
        }
        expectEqual(sfaBlocking { await pacer.cooldownRemaining() }, 17, "MusicBrainz: Retry-After 写入冷却")
        let blocked = sfaBlocking { await provider.resolve(fingerprint: fingerprint) }
        expectEqual(blocked, .unreached("MusicBrainz 正在冷却"), "MusicBrainz: 冷却期内不发请求")
        expectEqual(transport.requests.count, 1, "MusicBrainz: 冷却拒绝没有额外请求")
        clock.advance(18)
        expectEqual(sfaBlocking { await provider.resolve(fingerprint: fingerprint) }, .miss,
                    "MusicBrainz: 冷却结束后恢复请求")
        expectEqual(transport.requests.count, 2, "MusicBrainz: 冷却后重新查一次")
    }

    do {
        let clock = SFATestClock(t0)
        let sleeps = SFAProviderBox<[TimeInterval]>()
        sleeps.set([])
        let pacer = MusicBrainzRequestPacer(
            interval: 1.1,
            store: nil,
            clock: { clock.read() },
            sleeper: { seconds in
                let current = sleeps.get() ?? []
                sleeps.set(current + [seconds])
                clock.advance(seconds)
                await Task.yield()
            }
        )
        let outcomes = sfaBlocking { () async -> [Bool] in
            await withTaskGroup(of: Bool.self) { group in
                group.addTask { await pacer.acquireSlot() }
                group.addTask { await pacer.acquireSlot() }
                var values: [Bool] = []
                for await value in group { values.append(value) }
                return values
            }
        }
        expectEqual(outcomes, [true, true], "MusicBrainz 限速: 并发请求都能取得槽位")
        let recorded = sleeps.get() ?? []
        expectEqual(recorded.count, 1, "MusicBrainz 限速: 第二个并发请求只等待一次")
        expectEqual(recorded.first.map { abs($0 - 1.1) < 0.001 } ?? false, true,
                    "MusicBrainz 限速: 等待到下一个共享槽位而非同一时刻并发发出")
    }

    do {
        let clock = SFATestClock(t0)
        let pacer = MusicBrainzRequestPacer(interval: 1.1, store: nil, clock: { clock.read() })
        let capped = sfaBlocking { () async -> TimeInterval in
            await pacer.noteFailure(status: 429, retryAfter: "9999")
            return await pacer.cooldownRemaining()
        }
        expectEqual(capped, 300, "MusicBrainz 冷却: Retry-After 封顶 300 秒")
        let refused = sfaBlocking { await pacer.acquireSlot() }
        expectEqual(refused, false, "MusicBrainz 冷却: 冷却期内拒绝取槽")

        let other = SFATestClock(t0)
        let fallbackPacer = MusicBrainzRequestPacer(interval: 1.1, store: nil, clock: { other.read() })
        let fallback = sfaBlocking { () async -> TimeInterval in
            await fallbackPacer.noteFailure(status: 503, retryAfter: "not-a-number")
            return await fallbackPacer.cooldownRemaining()
        }
        expectEqual(fallback, 5, "MusicBrainz 冷却: 503 无效 Retry-After 回落 5 秒")
    }

    do {
        let clock = SFATestClock(t0)
        let store = OutboundCooldownStore(url: tempRoot.appendingPathComponent("musicbrainz-cooldown.json"))
        let slept = SFAProviderBox<[TimeInterval]>()
        slept.set([])
        let pacerA = MusicBrainzRequestPacer(interval: 1.1, store: store, clock: { clock.read() })
        let pacerB = MusicBrainzRequestPacer(
            interval: 1.1,
            store: store,
            clock: { clock.read() },
            sleeper: { seconds in
                let current = slept.get() ?? []
                slept.set(current + [seconds])
                clock.advance(seconds)
            }
        )
        let first = sfaBlocking { await pacerA.acquireSlot() }
        clock.advance(0.2)
        let second = sfaBlocking { await pacerB.acquireSlot() }
        expectEqual(first, true, "MusicBrainz 共享冷却: 首个实例可取槽")
        expectEqual(second, true, "MusicBrainz 共享冷却: 第二个实例等待共享槽位后可取槽")
        let recorded = slept.get() ?? []
        expectEqual(recorded.count, 1, "MusicBrainz 共享冷却: 跨实例复用同一共享窗口")
        expectEqual(recorded.first.map { abs($0 - 0.9) < 0.01 } ?? false, true,
                    "MusicBrainz 共享冷却: 只补足剩余等待时间")
    }

    // ---- 持久缓存 ----
    do {
        let url = tempRoot.appendingPathComponent("cache-positive.json")
        let cache = SingleFileAlbumCache(url: url, now: t0)
        let plan = sfaPlan(source: .appleCatalog)
        expectEqual(cache.lookup(for: fingerprint, now: t0), .none, "缓存: 初始没有条目")
        expectEqual(cache.store(plan: plan, for: fingerprint, now: t0), true, "缓存: 校验通过的 plan 可落盘")
        expectEqual(cache.count, 1, "缓存: 正缓存计数为 1")
        expectEqual(FileManager.default.fileExists(atPath: url.path), true, "缓存: 写入持久文件")
        let reopened = SingleFileAlbumCache(url: url, now: t0.addingTimeInterval(10))
        expectEqual(reopened.lookup(for: fingerprint, now: t0.addingTimeInterval(10)), .resolved(plan),
                    "缓存: 重开后正缓存命中完整 plan")
        expectEqual(reopened.lookup(for: fingerprint, now: t0.addingTimeInterval(SingleFileAlbumCache.foundTTL - 1)),
                    .resolved(plan), "缓存: 正缓存到期前仍命中")
        expectEqual(reopened.lookup(for: fingerprint, now: t0.addingTimeInterval(SingleFileAlbumCache.foundTTL)),
                    .none, "缓存: 正缓存到 TTL 即失效")
        expectEqual(reopened.count, 0, "缓存: 过期正缓存会从内存删除")
    }

    do {
        let url = tempRoot.appendingPathComponent("cache-negative.json")
        let cache = SingleFileAlbumCache(url: url, now: t0)
        expectEqual(cache.storeMiss(for: fingerprint, reason: "两端均无结果", now: t0), true,
                    "缓存: 负缓存可落盘")
        expectEqual(cache.lookup(for: fingerprint, now: t0.addingTimeInterval(SingleFileAlbumCache.negativeTTL - 1)),
                    .negative("两端均无结果"), "缓存: 负缓存在 TTL 内命中")
        expectEqual(cache.lookup(for: fingerprint, now: t0.addingTimeInterval(SingleFileAlbumCache.negativeTTL)),
                    .none, "缓存: 负缓存到 TTL 即失效")
        expectEqual(cache.count, 0, "缓存: 过期负缓存会删除")

        let rejectedURL = tempRoot.appendingPathComponent("cache-rejected.json")
        let rejectedCache = SingleFileAlbumCache(url: rejectedURL, now: t0)
        expectEqual(rejectedCache.storeRejected(for: fingerprint, reason: "歧义", now: t0), true,
                    "缓存: 明确拒绝也可作为短负缓存")
        expectEqual(rejectedCache.lookup(for: fingerprint, now: t0), .negative("歧义"),
                    "缓存: 保留拒绝原因")
    }

    do {
        let url = tempRoot.appendingPathComponent("cache-corrupt.json")
        try! Data("not-json".utf8).write(to: url)
        let corrupt = SingleFileAlbumCache(url: url, now: t0)
        expectEqual(corrupt.count, 0, "缓存: 损坏文件按空缓存处理")
        expectEqual(corrupt.lookup(for: fingerprint, now: t0), .none, "缓存: 损坏文件不会抛出异常")

        let wrongVersionURL = tempRoot.appendingPathComponent("cache-version.json")
        try! Data(#"{"version":999,"entries":{}}"#.utf8).write(to: wrongVersionURL)
        let wrongVersion = SingleFileAlbumCache(url: wrongVersionURL, now: t0)
        expectEqual(wrongVersion.count, 0, "缓存: 版本不匹配整体作废")
    }

    do {
        let url = tempRoot.appendingPathComponent("cache-tamper.json")
        let plan = sfaPlan(source: .appleCatalog)
        let cache = SingleFileAlbumCache(url: url, now: t0)
        _ = cache.store(plan: plan, for: fingerprint, now: t0)
        let data = try! Data(contentsOf: url)
        var root = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        var entries = root["entries"] as! [String: Any]
        var entry = entries[fingerprint.cacheKey] as! [String: Any]
        var storedPlan = entry["plan"] as! [String: Any]
        storedPlan["totalDurationMs"] = 999
        entry["plan"] = storedPlan
        entries[fingerprint.cacheKey] = entry
        root["entries"] = entries
        try! JSONSerialization.data(withJSONObject: root).write(to: url)

        let reopened = SingleFileAlbumCache(url: url, now: t0)
        expectEqual(reopened.lookup(for: fingerprint, now: t0), .none, "缓存: 篡改的 plan 命中时重新校验并拒绝")
        expectEqual(reopened.count, 0, "缓存: 校验失败的条目被删除")

        var invalid = plan
        invalid.tracks[0].endMs += 1
        let cleanURL = tempRoot.appendingPathComponent("cache-invalid-store.json")
        let clean = SingleFileAlbumCache(url: cleanURL, now: t0)
        expectEqual(clean.store(plan: invalid, for: fingerprint, now: t0), false,
                    "缓存: 写入前也会严格校验 plan")
        expectEqual(clean.count, 0, "缓存: 非法 plan 不进入缓存")
    }

    do {
        let url = tempRoot.appendingPathComponent("cache-limit.json")
        let templateCache = SingleFileAlbumCache(url: url, now: t0)
        let plan = sfaPlan(source: .appleCatalog)
        _ = templateCache.store(plan: plan, for: fingerprint, now: t0)
        let data = try! Data(contentsOf: url)
        var root = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        let templateEntries = root["entries"] as! [String: Any]
        let templateEntry = templateEntries[fingerprint.cacheKey] as! [String: Any]
        var entries: [String: Any] = [:]
        for index in 0..<(SingleFileAlbumCache.maxEntries + 1) {
            var entry = templateEntry
            entry["storedAt"] = t0.timeIntervalSince1970 + Double(index)
            let key = index == 0 ? fingerprint.cacheKey : "synthetic-\(index)"
            entries[key] = entry
        }
        root["entries"] = entries
        try! JSONSerialization.data(withJSONObject: root).write(to: url)

        let cache = SingleFileAlbumCache(url: url, now: t0.addingTimeInterval(1))
        expectEqual(cache.count, SingleFileAlbumCache.maxEntries + 1, "缓存上限: 预置条目全部读入")
        let newFingerprint = sfaFingerprint(localFile: "/tmp/another.flac")
        expectEqual(cache.store(plan: plan, for: newFingerprint, now: t0.addingTimeInterval(1)), true,
                    "缓存上限: 写入第 2001+ 条后落盘成功")
        expectEqual(cache.count, SingleFileAlbumCache.maxEntries, "缓存上限: 淘汰后保持最多 2000 条")
        expectEqual(cache.lookup(for: fingerprint, now: t0.addingTimeInterval(1)), .none,
                    "缓存上限: 按 storedAt 淘汰最旧条目")
    }

    // ---- Resolver：优先级、缓存、失败语义与异步竞态 ----
    do {
        let resolver = SingleFileAlbumResolver(
            apple: SFASequencedProvider([]),
            musicBrainz: SFASequencedProvider([]),
            cache: SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-generation.json"), now: t0)
        )
        let oldToken = SingleFileAlbumResolutionToken(appPID: 100, playSequence: 1, fingerprint: fingerprint)
        let newToken = SingleFileAlbumResolutionToken(appPID: 100, playSequence: 2, fingerprint: fingerprint)
        let afterSwitch = sfaBlocking { () async -> SingleFileAlbumResolutionToken? in
            await resolver.advanceCurrentToken(newToken, generation: 3)
            await resolver.advanceCurrentToken(nil, generation: 2)
            await resolver.advanceCurrentToken(oldToken, generation: 1)
            return await resolver.currentToken()
        }
        expectEqual(afterSwitch, newToken, "Resolver 代次: 迟到的清除和旧识别不能覆盖新曲目")
        let afterDisable = sfaBlocking { () async -> SingleFileAlbumResolutionToken? in
            await resolver.advanceCurrentToken(nil, generation: 4)
            await resolver.advanceCurrentToken(newToken, generation: 3)
            return await resolver.currentToken()
        }
        expectEqual(afterDisable, nil, "Resolver 代次: 关闭后迟到的识别不能重新启用旧令牌")
    }
    do {
        let applePlan = sfaPlan(source: .appleCatalog)
        let apple = SFASequencedProvider([.found(applePlan)])
        let musicBrainz = SFASequencedProvider([.unreached("不应调用")])
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-apple-first.json"), now: t0)
        let resolver = SingleFileAlbumResolver(apple: apple, musicBrainz: musicBrainz, cache: cache, clock: { t0 })
        let token = SingleFileAlbumResolutionToken(appPID: 101, playSequence: 1, fingerprint: fingerprint)
        let outcome = sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
            await resolver.setCurrentToken(token)
            return await resolver.resolve(token: token)
        }
        expectEqual(outcome, .resolved(applePlan), "Resolver: Apple 命中直接返回 Apple plan")
        expectEqual(apple.callCount, 1, "Resolver: Apple 被查询一次")
        expectEqual(musicBrainz.callCount, 0, "Resolver: Apple 成功时不查询 MusicBrainz")
        expectEqual(cache.count, 1, "Resolver: Apple 成功写入正缓存")
    }

    do {
        let mbPlan = sfaPlan(source: .musicBrainz)
        let apple = SFASequencedProvider([.miss])
        let musicBrainz = SFASequencedProvider([.found(mbPlan)])
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-mb-fallback.json"), now: t0)
        let resolver = SingleFileAlbumResolver(apple: apple, musicBrainz: musicBrainz, cache: cache, clock: { t0 })
        let token = SingleFileAlbumResolutionToken(appPID: 102, playSequence: 1, fingerprint: fingerprint)
        let outcome = sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
            await resolver.setCurrentToken(token)
            return await resolver.resolve(token: token)
        }
        expectEqual(outcome, .resolved(mbPlan), "Resolver: Apple miss 后回退 MusicBrainz")
        expectEqual(apple.callCount, 1, "Resolver: 回退前查询 Apple")
        expectEqual(musicBrainz.callCount, 1, "Resolver: 回退查询 MusicBrainz 一次")
    }

    do {
        let mbPlan = sfaPlan(source: .musicBrainz)
        let apple = SFASequencedProvider([.unreached("网络断开")])
        let musicBrainz = SFASequencedProvider([.found(mbPlan)])
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-mb-after-unreached.json"), now: t0)
        let resolver = SingleFileAlbumResolver(apple: apple, musicBrainz: musicBrainz, cache: cache, clock: { t0 })
        let token = SingleFileAlbumResolutionToken(appPID: 103, playSequence: 1, fingerprint: fingerprint)
        let outcome = sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
            await resolver.setCurrentToken(token)
            return await resolver.resolve(token: token)
        }
        expectEqual(outcome, .resolved(mbPlan), "Resolver: Apple 不可达时仍尝试 MusicBrainz")
    }

    do {
        let apple = SFASequencedProvider([.miss])
        let musicBrainz = SFASequencedProvider([.miss])
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-both-miss.json"), now: t0)
        let resolver = SingleFileAlbumResolver(apple: apple, musicBrainz: musicBrainz, cache: cache, clock: { t0 })
        let token = SingleFileAlbumResolutionToken(appPID: 104, playSequence: 1, fingerprint: fingerprint)
        let first = sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
            await resolver.setCurrentToken(token)
            return await resolver.resolve(token: token)
        }
        expectEqual(first, .miss, "Resolver: 两端明确 miss 返回 miss")
        expectEqual(cache.lookup(for: fingerprint, now: t0), .negative(nil), "Resolver: 双端 miss 写负缓存")
        let second = sfaBlocking { await resolver.resolve(token: token) }
        expectEqual(second, .miss, "Resolver: 负缓存直接返回 miss")
        expectEqual(apple.callCount, 1, "Resolver: 负缓存命中不再查 Apple")
        expectEqual(musicBrainz.callCount, 1, "Resolver: 负缓存命中不再查 MusicBrainz")
    }

    do {
        let apple = SFASequencedProvider([.rejected("Apple 残缺")])
        let musicBrainz = SFASequencedProvider([.rejected("MB 残缺")])
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-both-rejected.json"), now: t0)
        let resolver = SingleFileAlbumResolver(apple: apple, musicBrainz: musicBrainz, cache: cache, clock: { t0 })
        let token = SingleFileAlbumResolutionToken(appPID: 105, playSequence: 1, fingerprint: fingerprint)
        let outcome = sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
            await resolver.setCurrentToken(token)
            return await resolver.resolve(token: token)
        }
        expectEqual(outcome, .miss, "Resolver: 两端明确拒绝等价 miss")
        if case .negative(let reason) = cache.lookup(for: fingerprint, now: t0) {
            expectEqual(reason?.contains("Apple 残缺") == true && reason?.contains("MB 残缺") == true, true,
                        "Resolver: 负缓存保留两端拒绝原因")
        } else {
            expectEqual(false, true, "Resolver: 两端拒绝写负缓存")
        }
    }

    do {
        let clock = SFATestClock(t0)
        let apple = SFASequencedProvider([.miss, .miss])
        let musicBrainz = SFASequencedProvider([.miss, .miss])
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-negative-ttl.json"), now: t0)
        let resolver = SingleFileAlbumResolver(
            apple: apple,
            musicBrainz: musicBrainz,
            cache: cache,
            clock: { clock.read() }
        )
        let token = SingleFileAlbumResolutionToken(appPID: 106, playSequence: 1, fingerprint: fingerprint)
        _ = sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
            await resolver.setCurrentToken(token)
            return await resolver.resolve(token: token)
        }
        clock.set(t0.addingTimeInterval(SingleFileAlbumCache.negativeTTL - 1))
        expectEqual(sfaBlocking { await resolver.resolve(token: token) }, .miss,
                    "Resolver: 负缓存 TTL 内直接返回")
        expectEqual(apple.callCount, 1, "Resolver: TTL 内未重复请求 Apple")
        expectEqual(musicBrainz.callCount, 1, "Resolver: TTL 内未重复请求 MusicBrainz")
        clock.set(t0.addingTimeInterval(SingleFileAlbumCache.negativeTTL))
        expectEqual(sfaBlocking { await resolver.resolve(token: token) }, .miss,
                    "Resolver: 负缓存过期后重新解析")
        expectEqual(apple.callCount, 2, "Resolver: 负缓存过期重查 Apple")
        expectEqual(musicBrainz.callCount, 2, "Resolver: 负缓存过期重查 MusicBrainz")
    }

    do {
        let clock = SFATestClock(t0)
        let applePlan = sfaPlan(source: .appleCatalog)
        let apple = SFASequencedProvider([.found(applePlan), .found(applePlan)])
        let musicBrainz = SFASequencedProvider([])
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-positive-ttl.json"), now: t0)
        let resolver = SingleFileAlbumResolver(
            apple: apple,
            musicBrainz: musicBrainz,
            cache: cache,
            clock: { clock.read() }
        )
        let token = SingleFileAlbumResolutionToken(appPID: 107, playSequence: 1, fingerprint: fingerprint)
        expectEqual(
            sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
                await resolver.setCurrentToken(token)
                return await resolver.resolve(token: token)
            },
            .resolved(applePlan),
            "Resolver: 正缓存首次解析成功"
        )
        clock.set(t0.addingTimeInterval(SingleFileAlbumCache.foundTTL - 1))
        expectEqual(sfaBlocking { await resolver.resolve(token: token) }, .resolved(applePlan),
                    "Resolver: 正缓存 TTL 内不重查")
        expectEqual(apple.callCount, 1, "Resolver: 正缓存内只调用一次 Apple")
        clock.set(t0.addingTimeInterval(SingleFileAlbumCache.foundTTL))
        expectEqual(sfaBlocking { await resolver.resolve(token: token) }, .resolved(applePlan),
                    "Resolver: 正缓存过期后重新解析")
        expectEqual(apple.callCount, 2, "Resolver: 正缓存过期后重新调用 Apple")
    }

    do {
        let apple = SFASequencedProvider([.unreached("Apple 离线")])
        let musicBrainz = SFASequencedProvider([.miss])
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-unreached.json"), now: t0)
        let resolver = SingleFileAlbumResolver(apple: apple, musicBrainz: musicBrainz, cache: cache, clock: { t0 })
        let token = SingleFileAlbumResolutionToken(appPID: 108, playSequence: 1, fingerprint: fingerprint)
        let first = sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
            await resolver.setCurrentToken(token)
            return await resolver.resolve(token: token)
        }
        if case .failed(let reason) = first {
            expectEqual(sfaContains(reason, "Apple 离线"), true, "Resolver: Apple 不可达且 MB 明确 miss 时失败")
        } else {
            expectEqual(first, .failed("期望失败"), "Resolver: Apple 不可达且 MB 明确 miss 时失败")
        }
        expectEqual(cache.count, 0, "Resolver: 网络不可达不写负缓存")
    }

    do {
        let invalid = SingleFileAlbumPlan(
            artist: "Artist",
            album: "Album",
            selectedDisc: 1,
            tracks: [
                SingleFileAlbumTrack(disc: 1, track: 1, title: "One", durationMs: 99_000, startMs: 0, endMs: 99_000),
                SingleFileAlbumTrack(disc: 1, track: 2, title: "Two", durationMs: 99_000, startMs: 99_000, endMs: 198_000),
            ],
            totalDurationMs: 198_000,
            source: .appleCatalog
        )
        let mbPlan = sfaPlan(source: .musicBrainz)
        let apple = SFASequencedProvider([.found(invalid)])
        let musicBrainz = SFASequencedProvider([.found(mbPlan)])
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-revalidate.json"), now: t0)
        let resolver = SingleFileAlbumResolver(apple: apple, musicBrainz: musicBrainz, cache: cache, clock: { t0 })
        let token = SingleFileAlbumResolutionToken(appPID: 109, playSequence: 1, fingerprint: fingerprint)
        let outcome = sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
            await resolver.setCurrentToken(token)
            return await resolver.resolve(token: token)
        }
        expectEqual(outcome, .resolved(mbPlan), "Resolver: 不信任 provider 返回的非法 plan，回退 MB")
        expectEqual(musicBrainz.callCount, 1, "Resolver: 非法 Apple plan 被重新校验后继续回退")
    }

    do {
        let resolver = SingleFileAlbumResolver(
            apple: SFASequencedProvider([]),
            musicBrainz: SFASequencedProvider([]),
            cache: SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-token-mismatch.json"), now: t0),
            clock: { t0 }
        )
        let token = SingleFileAlbumResolutionToken(appPID: 110, playSequence: 1, fingerprint: fingerprint)
        let outcome = sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
            await resolver.setCurrentToken(nil)
            return await resolver.resolve(token: token)
        }
        expectEqual(outcome, .stale, "Resolver: 当前 token 不匹配时立即 stale")
    }

    do {
        let entered = SFAAsyncLatch()
        let release = SFAAsyncLatch()
        let plan = sfaPlan(source: .appleCatalog)
        let apple = SFASequencedProvider(
            [.found(plan)],
            fallback: .miss,
            started: entered,
            release: release
        )
        let musicBrainz = SFASequencedProvider([])
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-stale.json"), now: t0)
        let resolver = SingleFileAlbumResolver(apple: apple, musicBrainz: musicBrainz, cache: cache, clock: { t0 })
        let oldToken = SingleFileAlbumResolutionToken(appPID: 111, playSequence: 1, fingerprint: fingerprint)
        let newFingerprint = sfaFingerprint(album: "Another", title: "Another")
        let newToken = SingleFileAlbumResolutionToken(appPID: 111, playSequence: 2, fingerprint: newFingerprint)

        let oldOutcome: SingleFileAlbumResolver.Outcome = sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
            await resolver.setCurrentToken(oldToken)
            let task = Task { await resolver.resolve(token: oldToken) }
            await entered.wait()
            await resolver.setCurrentToken(newToken)
            await release.open()
            return await task.value
        }
        expectEqual(oldOutcome, .stale, "Resolver 竞态: 切歌后旧结果被丢弃为 stale")
        expectEqual(cache.count, 0, "Resolver 竞态: 旧结果不会写入新状态缓存")
        let newOutcome: SingleFileAlbumResolver.Outcome = sfaBlocking { await resolver.resolve(token: newToken) }
        expectEqual(newOutcome, .miss, "Resolver 竞态: 新 token 继续独立解析")
        expectEqual(apple.callCount, 2, "Resolver 竞态: 新 token 不消费旧请求结果")
    }

    do {
        let entered = SFAAsyncLatch()
        let release = SFAAsyncLatch()
        let plan = sfaPlan(source: .appleCatalog)
        let apple = SFASequencedProvider(
            [.found(plan)],
            started: entered,
            release: release
        )
        let musicBrainz = SFASequencedProvider([])
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-inflight.json"), now: t0)
        let resolver = SingleFileAlbumResolver(apple: apple, musicBrainz: musicBrainz, cache: cache, clock: { t0 })
        let token = SingleFileAlbumResolutionToken(appPID: 112, playSequence: 1, fingerprint: fingerprint)
        let outcomes = sfaBlocking { () async -> [SingleFileAlbumResolver.Outcome] in
            await resolver.setCurrentToken(token)
            let first = Task { await resolver.resolve(token: token) }
            await entered.wait()
            let second = Task { await resolver.resolve(token: token) }
            try? await Task.sleep(nanoseconds: 30_000_000)
            await release.open()
            return [await first.value, await second.value]
        }
        expectEqual(outcomes, [.resolved(plan), .resolved(plan)], "Resolver 去重: 同指纹并发调用都得到同一 plan")
        expectEqual(apple.callCount, 1, "Resolver 去重: 同指纹并发只触发一次 Apple 请求")
        expectEqual(musicBrainz.callCount, 0, "Resolver 去重: 成功结果不触发 MB")
        expectEqual(cache.count, 1, "Resolver 去重: 最终只写一条正缓存")
    }

    do {
        let entered = SFAAsyncLatch()
        let release = SFAAsyncLatch()
        let cancelled = SFAFlag()
        let plan = sfaPlan(source: .appleCatalog)
        let apple = SFASequencedProvider(
            [.found(plan)],
            started: entered,
            release: release,
            cancelled: cancelled
        )
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-timeout.json"), now: t0)
        let resolver = SingleFileAlbumResolver(
            apple: apple,
            musicBrainz: SFASequencedProvider([]),
            cache: cache,
            totalTimeout: 0.15,
            clock: { t0 }
        )
        let token = SingleFileAlbumResolutionToken(appPID: 113, playSequence: 1, fingerprint: fingerprint)
        let outcome = sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
            await resolver.setCurrentToken(token)
            let task = Task { await resolver.resolve(token: token) }
            await entered.wait()
            let result = await task.value
            await release.open()
            try? await Task.sleep(nanoseconds: 20_000_000)
            return result
        }
        expectEqual(outcome, .failed("解析超时"), "Resolver 超时: 总时限到点返回失败而不等待整个网络链")
        expectEqual(cancelled.get(), true, "Resolver 超时: 主动取消底层共享任务")
        expectEqual(cache.count, 0, "Resolver 超时: 不写入负缓存")
    }

    do {
        let entered = SFAAsyncLatch()
        let release = SFAAsyncLatch()
        let cancelled = SFAFlag()
        let plan = sfaPlan(source: .appleCatalog)
        let apple = SFASequencedProvider(
            [.found(plan)],
            started: entered,
            release: release,
            cancelled: cancelled
        )
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-clear-token.json"), now: t0)
        let resolver = SingleFileAlbumResolver(
            apple: apple,
            musicBrainz: SFASequencedProvider([]),
            cache: cache,
            totalTimeout: 30,
            clock: { t0 }
        )
        let token = SingleFileAlbumResolutionToken(appPID: 114, playSequence: 1, fingerprint: fingerprint)
        let oldOutcome = sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
            await resolver.setCurrentToken(token)
            let task = Task { await resolver.resolve(token: token) }
            await entered.wait()
            await resolver.setCurrentToken(nil)
            await release.open()
            return await task.value
        }
        expectEqual(cancelled.get(), true, "Resolver 关闭: 清除当前 token 时主动取消旧请求")
        expectEqual(oldOutcome, .stale, "Resolver 关闭: 旧调用返回 stale")
        expectEqual(cache.count, 0, "Resolver 关闭: 取消结果不写入缓存")
    }

    do {
        let entered = SFAAsyncLatch()
        let release = SFAAsyncLatch()
        let cancelled = SFAFlag()
        let plan = sfaPlan(source: .appleCatalog)
        let apple = SFASequencedProvider(
            [.found(plan)],
            started: entered,
            release: release,
            cancelled: cancelled
        )
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-same-token.json"), now: t0)
        let resolver = SingleFileAlbumResolver(
            apple: apple,
            musicBrainz: SFASequencedProvider([]),
            cache: cache,
            clock: { t0 }
        )
        let token = SingleFileAlbumResolutionToken(appPID: 115, playSequence: 1, fingerprint: fingerprint)
        let outcome = sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
            await resolver.setCurrentToken(token)
            let task = Task { await resolver.resolve(token: token) }
            await entered.wait()
            await resolver.setCurrentToken(token)
            await release.open()
            return await task.value
        }
        expectEqual(cancelled.get(), false, "Resolver 去重: 重复设置同一 token 不取消在途请求")
        expectEqual(outcome, .resolved(plan), "Resolver 去重: 重复设置同一 token 后仍正常完成")
        expectEqual(apple.callCount, 1, "Resolver 去重: 重复设置同一 token 不重复请求")
    }

    do {
        let entered = SFAAsyncLatch()
        let release = SFAAsyncLatch()
        let cancelled = SFAFlag()
        let apple = SFASequencedProvider(
            [.found(sfaPlan(source: .appleCatalog))],
            started: entered,
            release: release,
            cancelled: cancelled
        )
        let cache = SingleFileAlbumCache(url: tempRoot.appendingPathComponent("resolver-caller-cancel.json"), now: t0)
        let resolver = SingleFileAlbumResolver(
            apple: apple,
            musicBrainz: SFASequencedProvider([]),
            cache: cache,
            totalTimeout: 30,
            clock: { t0 }
        )
        let token = SingleFileAlbumResolutionToken(appPID: 116, playSequence: 1, fingerprint: fingerprint)
        let outcome = sfaBlocking { () async -> SingleFileAlbumResolver.Outcome in
            await resolver.setCurrentToken(token)
            let task = Task { await resolver.resolve(token: token) }
            await entered.wait()
            task.cancel()
            let result = await task.value
            await release.open()
            return result
        }
        expectEqual(outcome, .failed("解析已取消"), "Resolver 取消: 调用方取消自己的任务后立即返回")
        expectEqual(cancelled.get(), true, "Resolver 取消: 最后一个等待者离开后取消底层请求")
        expectEqual(cache.count, 0, "Resolver 取消: 不写入缓存")
    }
}
