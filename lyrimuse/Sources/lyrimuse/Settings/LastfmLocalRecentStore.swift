import Combine
import Foundation
import LyrimuseCore

/// 设置页「最近记录」在只读请求用不了时列的本机记录:引擎写的已收下清单(`LastfmLocalRecent.fileName`)加待重发队列
/// (`LastfmMirrorStatusWatcher.retryQueue`),按当前账号挑。文件 mtime 变了才在后台读解。见 12 章决策 121。
@MainActor
final class LastfmLocalRecentStore: ObservableObject {
    static let shared = LastfmLocalRecentStore()

    /// 当前账号的行,从新到旧(`LastfmLocalRecent.rows`,已按 `debug/lastfm-local-recent` 盖过)。
    @Published private(set) var rows: [LastfmLocalRecent.Row] = []
    /// 文件至少读过一次(不在也算读过)。之前列表画空白,不说「没有记录」。
    @Published private(set) var loaded = false
    /// `debug/lastfm-local-recent` 盖上去的样子;nil = 没盖。不落盘,App 重启即撤。
    private(set) var preview: LastfmLocalRecent.Preview?

    private static let url = LyrimusePaths.configFile(LastfmLocalRecent.fileName)
    private var fileMTime: Date?
    private var fileEntries: [LastfmLocalRecent.Entry] = []
    private let reads = SingleFlightBackgroundRead<(mtime: Date?, entries: [LastfmLocalRecent.Entry]?)>()
    private var retrySub: AnyCancellable?

    private init() {
        retrySub = LastfmMirrorStatusWatcher.shared.$retryQueue.map { _ in () }
            .merge(with: ConfigStore.shared.$lastfmScrobbleUsername.map { _ in () }, ConfigStore.shared.$lastfmUser.map { _ in () })
            .sink { [weak self] _ in Task { @MainActor in self?.publish() } }
    }

    /// 文件变了就重读。常态代价是一次后台 stat;最近记录卡列本机记录时跟着它的轮询调。
    func refresh() {
        let url = Self.url
        let known = fileMTime
        reads.start(read: {
            let mtime = FileIO.modificationDate(url)
            guard mtime != known else { return (mtime, nil) }
            return (mtime, mtime == nil ? [] : LastfmLocalRecent.decode(FileIO.read(url)))
        }) { [weak self] result in
            guard let self else { return }
            self.fileMTime = result.mtime
            if let entries = result.entries { self.fileEntries = entries }
            if !self.loaded { self.loaded = true }
            self.publish()
        }
    }

    /// 本机验证用(`debug/lastfm-local-recent`)。只改内存里这一份。
    func setPreview(_ preview: LastfmLocalRecent.Preview?) {
        self.preview = preview
        publish()
        refresh()
    }

    private func publish() {
        let base = LastfmLocalRecent.rows(scrobbled: fileEntries, pending: LastfmMirrorStatusWatcher.shared.retryQueue,
                                          user: lastfmDisplayName(config: ConfigStore.shared))
        let next = LastfmLocalRecent.applying(preview, to: base)
        if next != rows { rows = next }
    }

    /// 一行的封面:本机缓存里引擎播放时存下的那张(按改写前的写法查,`EnrichCacheReader.coverURL`),没有就 nil。按行和缓存的
    /// 已解码版本记住。查询要用的索引还没备好时交给后台备(`prepareCoverLookupsInBackground`),这一次先不查,备好后重画。
    func coverURL(for row: LastfmLocalRecent.Row) -> URL? {
        if !EnrichCacheReader.coverLookupsReady {
            if awaitingCoverLookups { return nil }
            if EnrichCacheReader.prepareCoverLookupsInBackground({ [weak self] in
                self?.awaitingCoverLookups = false
                self?.coverRevision += 1
            }) {
                awaitingCoverLookups = true
                return nil
            }
        }
        let version = EnrichCacheReader.decodedContentVersion
        if version != coverMemoVersion {
            coverMemo = [:]
            coverMemoVersion = version
        }
        if let known = coverMemo[row.id] { return known }
        let url = EnrichCacheReader.coverURL(artist: row.coverArtist, title: row.coverTitle, album: row.album ?? "")
            ?? (row.coverArtist == row.artist && row.coverTitle == row.title
                ? nil : EnrichCacheReader.coverURL(artist: row.artist, title: row.title, album: row.album ?? ""))
        coverMemo[row.id] = url
        return url
    }

    private var coverMemo: [String: URL?] = [:]
    private var coverMemoVersion: EnrichCacheReader.ContentVersion?
    private var awaitingCoverLookups = false
    /// 封面查询的索引后台备好时加一,让列表重画、重新取封面。
    @Published private(set) var coverRevision = 0

    /// `debug/state` 用。
    var debugState: [String: Any] {
        ["loaded": loaded, "rows": rows.count, "pending": rows.filter { $0.status == .pending }.count,
         "fileEntries": fileEntries.count,
         "preview": preview.map { p -> String in
             switch p {
             case .empty: return "empty"
             case .pending(let n): return "pending:\(n)"
             }
         } ?? NSNull(),
         "first": rows.prefix(5).map { ["timestamp": $0.timestamp, "artist": $0.artist, "title": $0.title, "status": $0.status.rawValue] }]
    }
}
