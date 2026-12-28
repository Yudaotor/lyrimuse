import Foundation
import LyrimuseCoreBase
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct SingleFileAlbumHTTPRequest: Equatable, Sendable {
    public static let defaultTimeout: TimeInterval = 15
    public static let maximumTimeout: TimeInterval = 300

    public var url: URL
    public var method: String
    public var headers: [String: String]
    public private(set) var timeout: TimeInterval

    public init(url: URL, method: String = "GET", headers: [String: String] = [:], timeout: TimeInterval = 15) {
        self.url = url
        self.method = method
        self.headers = headers
        self.timeout = Self.boundedTimeout(timeout)
    }

    private static func boundedTimeout(_ raw: TimeInterval) -> TimeInterval {
        guard raw.isFinite, raw > 0 else { return defaultTimeout }
        return min(raw, maximumTimeout)
    }
}

public struct SingleFileAlbumHTTPResponse: Equatable, Sendable {
    public var statusCode: Int
    public var headers: [String: String]
    public var body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

public protocol SingleFileAlbumHTTPTransport: Sendable {
    func send(_ request: SingleFileAlbumHTTPRequest) async throws -> SingleFileAlbumHTTPResponse
}

public struct URLSessionSingleFileAlbumHTTPTransport: SingleFileAlbumHTTPTransport, Sendable {
    public init() {}

    public func send(_ request: SingleFileAlbumHTTPRequest) async throws -> SingleFileAlbumHTTPResponse {
        var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            headers[String(describing: key)] = String(describing: value)
        }
        return SingleFileAlbumHTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
    }
}

public enum SingleFileAlbumProviderResult: Equatable, Sendable {
    case found(SingleFileAlbumPlan)
    case miss
    case rejected(String)
    case unreached(String)
}

public protocol SingleFileAlbumProvider: Sendable {
    func resolve(fingerprint: SingleFileAlbumFingerprint) async -> SingleFileAlbumProviderResult
}

private struct SingleFileAlbumSearchError: Error {
    let message: String
}

private func singleFileAlbumNetworkError(_ error: Error, service: String) -> String {
    let reason: String
    if let urlError = error as? URLError {
        switch urlError.code {
        case .timedOut:
            reason = "请求超时"
        case .notConnectedToInternet, .networkConnectionLost:
            reason = "网络不可用"
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .secureConnectionFailed, .serverCertificateHasBadDate,
             .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired:
            reason = "无法连接服务器"
        default:
            reason = "请稍后重试"
        }
    } else {
        reason = "请稍后重试"
    }
    return "\(service) 网络请求失败（\(reason)）"
}

private struct ITunesSearchResponse: Decodable {
    struct Item: Decodable {
        var wrapperType: String?
        var kind: String?
        var artistName: String?
        var collectionArtistName: String?
        var collectionId: Int64?
        var collectionName: String?
        var trackId: Int64?
        var trackName: String?
        var trackNumber: Int?
        var trackCount: Int?
        var discNumber: Int?
        var discCount: Int?
        var trackTimeMillis: Int64?
    }

    var results: [Item]
}

/// Apple / iTunes Search 的纯 HTTP 客户端，不读用户媒体库，也不依赖播放器进程。
public struct AppleCatalogProvider: SingleFileAlbumProvider, Sendable {
    public static let defaultStorefronts = ["tw", "hk", "cn", "us"]
    public static let albumSearchLimit = 25
    public static let songSearchLimit = 50
    public static let maximumCollectionLookups = 5
    public static let lookupLimit = 200

    public var storefronts: [String]
    public var transport: any SingleFileAlbumHTTPTransport
    public var gate: ITunesSearchGate
    public var clock: @Sendable () -> Date

    public init(
        storefronts: [String] = AppleCatalogProvider.defaultStorefronts,
        transport: any SingleFileAlbumHTTPTransport = URLSessionSingleFileAlbumHTTPTransport(),
        gate: ITunesSearchGate = .shared,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.storefronts = storefronts
        self.transport = transport
        self.gate = gate
        self.clock = clock
    }

    public func resolve(fingerprint: SingleFileAlbumFingerprint) async -> SingleFileAlbumProviderResult {
        guard !Task.isCancelled else { return .unreached("解析已取消") }
        guard fingerprint.durationMs > 0,
              !fingerprint.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .rejected("缺少歌手或父文件时长")
        }
        let albumQuery = Self.queryAlbum(fingerprint)
        guard !albumQuery.isEmpty else { return .rejected("缺少专辑或标题") }
        var sawRejected = false
        var lastRejected = "Apple 目录没有匹配项"
        for storefront in storefronts {
            guard !Task.isCancelled else { return .unreached("解析已取消") }
            if gate.coolingDown(now: clock()) {
                return .unreached("iTunes Search 正在冷却")
            }
            let search: ITunesSearchResponse
            switch await requestJSON(
                path: "/search",
                query: [
                    URLQueryItem(name: "term", value: "\(fingerprint.artist) \(albumQuery)"),
                    URLQueryItem(name: "country", value: storefront),
                    URLQueryItem(name: "media", value: "music"),
                    URLQueryItem(name: "entity", value: "album"),
                    URLQueryItem(name: "limit", value: String(Self.albumSearchLimit)),
                ]
            ) {
            case .success(let value): search = value
            case .failure(let error): return .unreached(error.message)
            }
            guard !Task.isCancelled else { return .unreached("解析已取消") }
            guard search.results.count < Self.albumSearchLimit else {
                return .rejected("Apple 专辑搜索候选达到上限，结果不完整")
            }

            var ids: [Int64] = []
            var seen = Set<Int64>()
            for item in search.results {
                guard let id = item.collectionId, id > 0 else {
                    return .rejected("Apple 专辑搜索包含无效专辑 ID")
                }
                if seen.insert(id).inserted { ids.append(id) }
            }

            if ids.isEmpty {
                let songs: ITunesSearchResponse
                switch await requestJSON(
                    path: "/search",
                    query: [
                        URLQueryItem(name: "term", value: "\(fingerprint.artist) \(albumQuery)"),
                        URLQueryItem(name: "country", value: storefront),
                        URLQueryItem(name: "media", value: "music"),
                        URLQueryItem(name: "entity", value: "song"),
                        URLQueryItem(name: "limit", value: String(Self.songSearchLimit)),
                    ]
                ) {
                case .success(let value): songs = value
                case .failure(let error): return .unreached(error.message)
                }
                guard !Task.isCancelled else { return .unreached("解析已取消") }
                guard songs.results.count < Self.songSearchLimit else {
                    return .rejected("Apple 歌曲搜索候选达到上限，结果不完整")
                }
                for item in songs.results {
                    guard let id = item.collectionId, id > 0 else {
                        return .rejected("Apple 歌曲搜索包含无效专辑 ID")
                    }
                    if seen.insert(id).inserted { ids.append(id) }
                }
            }

            guard !ids.isEmpty else { continue }
            guard ids.count <= Self.maximumCollectionLookups else {
                return .rejected("Apple 专辑候选超过校验上限，结果不完整")
            }
            var candidates: [SingleFileAlbumCandidate] = []
            for id in ids {
                guard !Task.isCancelled else { return .unreached("解析已取消") }
                let lookup: ITunesSearchResponse
                switch await requestJSON(
                    path: "/lookup",
                    query: [
                        URLQueryItem(name: "id", value: String(id)),
                        URLQueryItem(name: "country", value: storefront),
                        URLQueryItem(name: "entity", value: "song"),
                        URLQueryItem(name: "limit", value: String(Self.lookupLimit)),
                    ]
                ) {
                case .success(let value): lookup = value
                case .failure(let error): return .unreached(error.message)
                }
                guard !Task.isCancelled else { return .unreached("解析已取消") }
                guard lookup.results.count < Self.lookupLimit else {
                    return .rejected("Apple lookup 曲目达到上限，结果不完整")
                }
                switch Self.candidate(from: lookup.results, storefront: storefront) {
                case .candidate(let candidate):
                    candidates.append(candidate)
                case .incomplete(let reason):
                    return .rejected(reason)
                case .empty:
                    return .rejected("Apple lookup 返回空曲目表")
                }
            }
            guard !candidates.isEmpty else { continue }
            switch SingleFileAlbumValidator.select(
                fingerprint: fingerprint,
                candidates: candidates,
                source: .appleCatalog
            ) {
            case .accepted(let plan): return .found(plan)
            case .rejected(let reason):
                sawRejected = true
                lastRejected = reason
            }
        }
        if sawRejected {
            return .rejected(lastRejected)
        }
        return .miss
    }

    private enum JSONResult {
        case success(ITunesSearchResponse)
        case failure(SingleFileAlbumSearchError)
    }

    private func requestJSON(path: String, query: [URLQueryItem]) async -> JSONResult {
        guard !Task.isCancelled else {
            return .failure(SingleFileAlbumSearchError(message: "解析已取消"))
        }
        let request: SingleFileAlbumHTTPRequest
        do {
            request = try Self.makeRequest(path: path, query: query)
        } catch let error as SingleFileAlbumSearchError {
            return .failure(error)
        } catch {
            return .failure(SingleFileAlbumSearchError(message: "Apple 请求编码失败"))
        }
        if gate.coolingDown(now: clock()) {
            return .failure(SingleFileAlbumSearchError(message: "iTunes Search 正在冷却"))
        }
        let response: SingleFileAlbumHTTPResponse
        do {
            response = try await transport.send(request)
        } catch {
            if Task.isCancelled || error is CancellationError {
                return .failure(SingleFileAlbumSearchError(message: "解析已取消"))
            }
            gate.note(status: 0, retryAfter: nil, now: clock())
            return .failure(SingleFileAlbumSearchError(
                message: singleFileAlbumNetworkError(error, service: "Apple")
            ))
        }
        guard !Task.isCancelled else {
            return .failure(SingleFileAlbumSearchError(message: "解析已取消"))
        }
        gate.note(status: response.statusCode, retryAfter: response.header("Retry-After"), now: clock())
        guard response.statusCode == 200 else {
            return .failure(SingleFileAlbumSearchError(message: "Apple 返回 HTTP \(response.statusCode)"))
        }
        do {
            return .success(try JSONDecoder().decode(ITunesSearchResponse.self, from: response.body))
        } catch {
            return .failure(SingleFileAlbumSearchError(message: "Apple 响应 JSON 解析失败"))
        }
    }

    private static func makeRequest(path: String, query: [URLQueryItem]) throws -> SingleFileAlbumHTTPRequest {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "itunes.apple.com"
        components.path = path
        components.queryItems = query
        guard let url = components.url else {
            throw SingleFileAlbumSearchError(message: "Apple 请求地址无效")
        }
        return SingleFileAlbumHTTPRequest(url: url, headers: ["Accept": "application/json"])
    }

    private static func queryAlbum(_ fingerprint: SingleFileAlbumFingerprint) -> String {
        let album = fingerprint.album.trimmingCharacters(in: .whitespacesAndNewlines)
        return album.isEmpty ? fingerprint.title.trimmingCharacters(in: .whitespacesAndNewlines) : album
    }

    private enum CandidateParseResult {
        case candidate(SingleFileAlbumCandidate)
        case incomplete(String)
        case empty
    }

    private static func candidate(from items: [ITunesSearchResponse.Item], storefront: String) -> CandidateParseResult {
        let possibleSongs = items.filter {
            $0.wrapperType == "track" || $0.kind == "song"
        }
        guard !possibleSongs.isEmpty else { return .empty }
        let songs = possibleSongs.filter { $0.trackName != nil && $0.trackTimeMillis != nil }
        guard songs.count == possibleSongs.count else {
            return .incomplete("Apple 曲目表缺少标题或时长")
        }
        guard let collectionID = songs.first?.collectionId, collectionID > 0 else {
            return .incomplete("Apple 曲目表缺少有效专辑 ID")
        }
        guard songs.allSatisfy({ $0.collectionId == collectionID }) else {
            return .incomplete("Apple 曲目表包含多个专辑 ID")
        }
        func trimmed(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                return nil
            }
            return value
        }
        guard let artist = trimmed(songs.first?.collectionArtistName)
            ?? trimmed(songs.first?.artistName) else {
            return .incomplete("Apple 曲目表缺少歌手")
        }
        for item in songs {
            guard let itemArtist = trimmed(item.collectionArtistName) ?? trimmed(item.artistName),
                  SingleFileAlbumValidator.artistsMatch(artist, itemArtist) else {
                return .incomplete("Apple 曲目表包含不一致的歌手")
            }
        }
        guard let album = trimmed(songs.first?.collectionName) else {
            return .incomplete("Apple 曲目表缺少专辑名")
        }
        let albumKey = SingleFileAlbumValidator.normalized(album)
        for item in songs {
            guard let itemAlbum = trimmed(item.collectionName),
                  SingleFileAlbumValidator.normalized(itemAlbum) == albumKey else {
                return .incomplete("Apple 曲目表包含不一致的专辑名")
            }
        }
        var tracks: [SingleFileAlbumCandidateTrack] = []
        for item in songs {
            guard let title = item.trackName,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let duration = item.trackTimeMillis,
                  duration > 0,
                  let track = item.trackNumber,
                  track > 0,
                  (item.discNumber ?? 1) > 0 else {
                return .incomplete("Apple 曲目表包含无效曲目")
            }
            tracks.append(SingleFileAlbumCandidateTrack(
                disc: item.discNumber ?? 1,
                track: track,
                title: title,
                durationMs: duration
            ))
        }
        tracks.sort { ($0.disc, $0.track) < ($1.disc, $1.track) }
        return .candidate(SingleFileAlbumCandidate(
            identifier: "itunes:\(storefront):\(collectionID)",
            artist: artist,
            album: album,
            tracks: tracks
        ))
    }
}

private struct MusicBrainzReleaseSearch: Decodable {
    struct Release: Decodable {
        var id: String?
        var title: String?
        var score: Int?
    }

    var releases: [Release]?
}

private struct MusicBrainzRelease: Decodable {
    struct ArtistCredit: Decodable {
        struct Artist: Decodable {
            var name: String?
        }

        var name: String?
        var joinphrase: String?
        var artist: Artist?
    }

    struct Medium: Decodable {
        struct Track: Decodable {
            var position: Int?
            var title: String?
            var length: Int64?
        }

        var position: Int?
        var tracks: [Track]?
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case artistCredit = "artist-credit"
        case media
    }

    var id: String?
    var title: String?
    var artistCredit: [ArtistCredit]?
    var media: [Medium]?
}

/// 进程内把 MusicBrainz 请求排成单列。`acquireSlot` 跨 `await sleeper` 时 actor 可重入，
/// 所以这里显式保持一把异步互斥锁，确保并发调用不会预约到同一个限速槽位。
public actor MusicBrainzRequestPacer {
    public static let maximumInterval: TimeInterval = 300
    public static let shared = MusicBrainzRequestPacer(store: .shared)

    public let interval: TimeInterval
    public let store: OutboundCooldownStore?
    public let clock: @Sendable () -> Date
    public let sleeper: @Sendable (TimeInterval) async -> Void
    private static let claimLock = NSLock()
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var nextAllowed = Date.distantPast
    private var cooldownUntil = Date.distantPast

    public init(
        interval: TimeInterval = OutboundCooldowns.musicBrainzInterval,
        store: OutboundCooldownStore? = nil,
        clock: @escaping @Sendable () -> Date = { Date() },
        sleeper: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
            guard seconds.isFinite, seconds > 0 else { return }
            try? await Task.sleep(nanoseconds: UInt64(min(seconds, maximumInterval) * 1_000_000_000))
        }
    ) {
        self.interval = Self.boundedInterval(interval)
        self.store = store
        self.clock = clock
        self.sleeper = sleeper
    }

    public func acquireSlot() async -> Bool {
        await acquireLock()
        defer { releaseLock() }
        guard !Task.isCancelled else { return false }
        guard let reservation = reserveSlot() else { return false }
        if reservation.slot > reservation.now {
            await sleeper(reservation.slot.timeIntervalSince(reservation.now))
        }
        guard !Task.isCancelled else { return false }
        let afterWait = clock()
        guard cooldownUntil <= afterWait else { return false }
        return true
    }

    public func noteFailure(status: Int, retryAfter: String?) {
        guard status == 429 || status == 503 else { return }
        let now = clock()
        guard now.timeIntervalSinceReferenceDate.isFinite else { return }
        let fallback: TimeInterval = status == 429 ? 60 : 5
        let seconds = Self.retryAfterSeconds(retryAfter, fallback: fallback)
        let requested = now.addingTimeInterval(seconds)
        Self.withClaimLock(store: store) {
            let shared = store?.freshUntil(OutboundCooldowns.musicBrainzKey, now: now) ?? .distantPast
            cooldownUntil = max(cooldownUntil, shared, requested)
            store?.publish(OutboundCooldowns.musicBrainzKey, until: cooldownUntil, now: now)
        }
    }

    public func cooldownRemaining() -> TimeInterval {
        let now = clock()
        let shared = store?.freshUntil(OutboundCooldowns.musicBrainzKey, now: now) ?? .distantPast
        let remaining = max(cooldownUntil, shared).timeIntervalSince(now)
        guard remaining.isFinite, remaining > 0 else { return 0 }
        return min(remaining, Self.maximumInterval)
    }

    private func reserveSlot() -> (slot: Date, now: Date)? {
        let now = clock()
        guard now.timeIntervalSinceReferenceDate.isFinite, cooldownUntil <= now else { return nil }
        return Self.withClaimLock(store: store) {
            var slot = max(nextAllowed, now)
            if let shared = store?.freshUntil(OutboundCooldowns.musicBrainzKey, now: now) {
                guard shared <= now.addingTimeInterval(Self.maximumInterval) else { return nil }
                slot = max(slot, shared)
            }
            guard slot <= now.addingTimeInterval(Self.maximumInterval) else { return nil }
            let until = slot.addingTimeInterval(interval)
            guard until.timeIntervalSinceReferenceDate.isFinite else { return nil }
            nextAllowed = until
            store?.publish(OutboundCooldowns.musicBrainzKey, until: until, now: now)
            return (slot, now)
        }
    }

    private func acquireLock() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseLock() {
        guard !waiters.isEmpty else {
            locked = false
            return
        }
        waiters.removeFirst().resume()
    }

    private static func retryAfterSeconds(_ raw: String?, fallback: TimeInterval) -> TimeInterval {
        guard let raw,
              let seconds = TimeInterval(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              seconds.isFinite,
              seconds > 0 else { return fallback }
        return min(seconds, maximumInterval)
    }

    private static func boundedInterval(_ raw: TimeInterval) -> TimeInterval {
        guard raw.isFinite else { return OutboundCooldowns.musicBrainzInterval }
        return min(max(raw, 0), maximumInterval)
    }

    private static func withClaimLock<T>(
        store: OutboundCooldownStore?,
        _ body: () -> T
    ) -> T {
        claimLock.lock()
        defer { claimLock.unlock() }
        guard let store, store === OutboundCooldownStore.shared else { return body() }
        _ = FileIO.createDirectory(LyrimusePaths.configDir)
        let lockURL = LyrimusePaths.configFile(OutboundCooldowns.fileName + ".lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, mode_t(S_IRUSR | S_IWUSR))
        guard descriptor >= 0 else { return body() }
        defer {
            _ = flock(descriptor, LOCK_UN)
            _ = close(descriptor)
        }
        guard flock(descriptor, LOCK_EX) == 0 else { return body() }
        return body()
    }
}

/// MusicBrainz 的 release / recordings 客户端。所有请求都经过同一个 actor 串行限速。
public struct MusicBrainzProvider: SingleFileAlbumProvider, Sendable {
    public static let releaseSearchLimit = 10
    public static let maximumReleaseLookups = 8
    public static let userAgent = "Lyrimuse/1.0 (single-file-album-resolver)"

    public var transport: any SingleFileAlbumHTTPTransport
    public var pacer: MusicBrainzRequestPacer

    public init(
        transport: any SingleFileAlbumHTTPTransport = URLSessionSingleFileAlbumHTTPTransport(),
        pacer: MusicBrainzRequestPacer = .shared
    ) {
        self.transport = transport
        self.pacer = pacer
    }

    public func resolve(fingerprint: SingleFileAlbumFingerprint) async -> SingleFileAlbumProviderResult {
        guard !Task.isCancelled else { return .unreached("解析已取消") }
        guard fingerprint.durationMs > 0,
              !fingerprint.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .rejected("缺少歌手或父文件时长")
        }
        let releaseQuery = Self.releaseQuery(fingerprint)
        guard !releaseQuery.isEmpty else { return .rejected("缺少专辑或标题") }
        let searchResponse: MusicBrainzReleaseSearch
        switch await requestJSON(
            path: "/ws/2/release",
            queryItems: [
                URLQueryItem(
                    name: "query",
                    value: "release:\"\(Self.luceneQuoted(releaseQuery))\" AND artist:\"\(Self.luceneQuoted(fingerprint.artist))\""
                ),
                URLQueryItem(name: "fmt", value: "json"),
                URLQueryItem(name: "limit", value: String(Self.releaseSearchLimit)),
            ],
            as: MusicBrainzReleaseSearch.self
        ) {
        case .success(let response): searchResponse = response
        case .failure(let error): return error
        }
        let rawReleases = searchResponse.releases ?? []
        guard !Task.isCancelled else { return .unreached("解析已取消") }
        guard !rawReleases.isEmpty else { return .miss }
        guard rawReleases.count < Self.releaseSearchLimit else {
            return .rejected("MusicBrainz release 搜索候选达到上限，结果不完整")
        }
        guard rawReleases.count <= Self.maximumReleaseLookups else {
            return .rejected("MusicBrainz release 候选超过校验上限，结果不完整")
        }
        var releases: [(id: String, title: String?)] = []
        for release in rawReleases {
            guard let rawID = release.id?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawID.isEmpty,
                  rawID.unicodeScalars.allSatisfy({
                      CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
                  }) else {
                return .rejected("MusicBrainz release 搜索包含无效 ID")
            }
            releases.append((rawID, release.title))
        }

        var candidates: [SingleFileAlbumCandidate] = []
        for release in releases {
            guard !Task.isCancelled else { return .unreached("解析已取消") }
            let detailResponse: MusicBrainzRelease
            switch await requestJSON(
                path: "/ws/2/release/\(release.id)",
                queryItems: [
                    URLQueryItem(name: "inc", value: "recordings+artist-credits"),
                    URLQueryItem(name: "fmt", value: "json"),
                ],
                as: MusicBrainzRelease.self
            ) {
            case .success(let detail): detailResponse = detail
            case .failure(let error): return error
            }
            guard !Task.isCancelled else { return .unreached("解析已取消") }
            switch Self.candidate(from: detailResponse, fallbackTitle: release.title) {
            case .success(let candidate): candidates.append(candidate)
            case .failure(let reason):
                return .rejected(reason)
            }
        }
        switch SingleFileAlbumValidator.select(
            fingerprint: fingerprint,
            candidates: candidates,
            source: .musicBrainz
        ) {
        case .accepted(let plan): return .found(plan)
        case .rejected(let reason): return .rejected(reason)
        }
    }

    private enum FetchResult<Value> {
        case success(Value)
        case failure(SingleFileAlbumProviderResult)
    }

    private func requestJSON<Value: Decodable>(
        path: String,
        queryItems: [URLQueryItem],
        as type: Value.Type
    ) async -> FetchResult<Value> {
        guard !Task.isCancelled else { return .failure(.unreached("解析已取消")) }
        guard await pacer.acquireSlot() else {
            if Task.isCancelled {
                return .failure(.unreached("解析已取消"))
            }
            return .failure(.unreached("MusicBrainz 正在冷却"))
        }
        guard !Task.isCancelled else { return .failure(.unreached("解析已取消")) }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "musicbrainz.org"
        components.path = path
        components.queryItems = queryItems
        guard let url = components.url else {
            return .failure(.unreached("MusicBrainz 请求地址无效"))
        }
        let request = SingleFileAlbumHTTPRequest(
            url: url,
            headers: ["Accept": "application/json", "User-Agent": Self.userAgent]
        )
        let response: SingleFileAlbumHTTPResponse
        do {
            response = try await transport.send(request)
        } catch {
            if Task.isCancelled || error is CancellationError {
                return .failure(.unreached("解析已取消"))
            }
            return .failure(.unreached(
                singleFileAlbumNetworkError(error, service: "MusicBrainz")
            ))
        }
        guard !Task.isCancelled else { return .failure(.unreached("解析已取消")) }
        await pacer.noteFailure(status: response.statusCode, retryAfter: response.header("Retry-After"))
        guard response.statusCode == 200 else {
            return .failure(.unreached("MusicBrainz 返回 HTTP \(response.statusCode)"))
        }
        do {
            return .success(try JSONDecoder().decode(type, from: response.body))
        } catch {
            return .failure(.unreached("MusicBrainz 响应 JSON 解析失败"))
        }
    }

    private static func releaseQuery(_ fingerprint: SingleFileAlbumFingerprint) -> String {
        let album = fingerprint.album.trimmingCharacters(in: .whitespacesAndNewlines)
        return album.isEmpty ? fingerprint.title.trimmingCharacters(in: .whitespacesAndNewlines) : album
    }

    private static func luceneQuoted(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private enum CandidateResult {
        case success(SingleFileAlbumCandidate)
        case failure(String)
    }

    private static func candidate(from release: MusicBrainzRelease, fallbackTitle: String?) -> CandidateResult {
        let credits = release.artistCredit ?? []
        let artist = credits.map { ($0.name ?? $0.artist?.name ?? "") + ($0.joinphrase ?? "") }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !artist.isEmpty else { return .failure("MusicBrainz release 缺少歌手") }
        let album = (release.title ?? fallbackTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !album.isEmpty else { return .failure("MusicBrainz release 缺少专辑名") }
        let media = release.media ?? []
        guard !media.isEmpty else { return .failure("MusicBrainz release 缺少媒体") }
        var tracks: [SingleFileAlbumCandidateTrack] = []
        for (mediaIndex, medium) in media.enumerated() {
            let disc = medium.position ?? (mediaIndex + 1)
            let mediumTracks = medium.tracks ?? []
            guard !mediumTracks.isEmpty else { return .failure("MusicBrainz 媒体缺少曲目") }
            for (trackIndex, track) in mediumTracks.enumerated() {
                guard let title = track.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                      let length = track.length, length > 0 else {
                    return .failure("MusicBrainz 曲目时长或标题无效")
                }
                tracks.append(SingleFileAlbumCandidateTrack(
                    disc: disc,
                    track: track.position ?? (trackIndex + 1),
                    title: title,
                    durationMs: length
                ))
            }
        }
        tracks.sort { ($0.disc, $0.track) < ($1.disc, $1.track) }
        return .success(SingleFileAlbumCandidate(
            identifier: release.id.map { "musicbrainz:\($0)" },
            artist: artist,
            album: album,
            tracks: tracks
        ))
    }
}
