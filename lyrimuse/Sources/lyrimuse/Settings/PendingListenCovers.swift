import Foundation
import LyrimuseCore

/// 待补交清单(Last.fm「待补提交」、ListenBrainz「补交本机记录 › 查看…」、播放记录面板的待补几行)的封面:本机 enrich 缓存那张,
/// 没有再用 Last.fm 统计那几张表里查到过的(只查表),都没有时按需去 Apple Music 目录查一张(同 Last.fm 最近记录第⑤级,
/// `MusicCatalogSearch.resolveArtwork`,走 iTunes Search 的出站闸)。
///
/// 只给出现在屏幕上、停留过 `settle` 的行查(行的 `.task` 调 `request`,划走就取消),同时最多 `maxConcurrent` 个;
/// 挑不出对得上的记进 `CoverUnavailableLedger` 按档退避,超时 / 限流下次出现再问。结果只在内存,App 重启后看得见的几行重查。
/// 见 12 章决策 149。
@MainActor
final class PendingListenCovers: ObservableObject {
    static let shared = PendingListenCovers()

    static let maxConcurrent = 2
    static let settle: Duration = .milliseconds(400)

    @Published private(set) var catalogCovers: [String: URL] = [:]
    private var unavailable = CoverUnavailableLedger()
    private var inFlight = Set<String>()
    private let gate = CoverLookupGate()

    static func key(artist: String, title: String) -> String { LastfmStatsService.playCountKey(artist: artist, title: title) }

    /// 这一行现在能画的封面;没有为 nil(画占位)。不发请求。
    func url(artist: String, title: String, album: String?) -> URL? {
        if !gate.defers({ [weak self] in self?.objectWillChange.send() }),
           let local = EnrichCacheReader.coverURL(artist: artist, title: title, album: album ?? "") { return local }
        if let known = LastfmStatsService.shared.coverURL(
            for: ListeningRecentTrack(dup: nil, title: title, artist: artist, album: album, imageURL: nil, date: Date())) {
            return known
        }
        return catalogCovers[Self.key(artist: artist, title: title)]
    }

    /// 行出现在屏幕上时调:停留 `settle` 后还没有封面就去目录查一张。行划走(任务取消)时不查、排着的也不再查。
    func request(artist: String, title: String, album: String?) async {
        let key = Self.key(artist: artist, title: title)
        guard !artist.isEmpty, !title.isEmpty, url(artist: artist, title: title, album: album) == nil,
              unavailable.shouldAsk(key, now: Date()), !inFlight.contains(key) else { return }
        do {
            try await Task.sleep(for: Self.settle)
            // 本机封面还没备好时先等它,别为本机就有的那张去查目录
            if gate.isWaiting {
                while gate.isWaiting { try await Task.sleep(for: .milliseconds(100)) }
                guard url(artist: artist, title: title, album: album) == nil else { return }
            }
            while inFlight.count >= Self.maxConcurrent { try await Task.sleep(for: .milliseconds(100)) }
        } catch {
            return
        }
        guard catalogCovers[key] == nil, !inFlight.contains(key) else { return }
        inFlight.insert(key)
        defer { inFlight.remove(key) }
        let storefront = Locale.current.region?.identifier.lowercased() ?? "us"
        switch await MusicCatalogSearch.resolveArtwork(title: title, artist: artist, album: album, storefront: storefront) {
        case .found(let hit):
            catalogCovers[key] = hit.url
            unavailable.clear(key)
        case .noMatch:
            unavailable.mark(key, at: Date())
        case .unreached:
            break
        }
    }

    /// `debug/state` 用。
    var debugState: [String: Any] {
        ["catalogCovers": catalogCovers.count, "noMatch": unavailable.markedAt.count, "inFlight": inFlight.count]
    }
}
