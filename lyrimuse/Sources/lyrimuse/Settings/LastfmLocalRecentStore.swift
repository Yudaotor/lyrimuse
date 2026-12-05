import Combine
import Foundation
import LyrimuseCore

/// 只读请求用不了时列的本机记录(设置页「最近记录」、停播页和歌词窗口的「播放记录」)和统计卡的本机数:引擎写的已收下清单
/// (`LastfmLocalRecent.fileName`)加待重发队列(`LastfmMirrorStatusWatcher.retryQueue`),按当前账号挑。文件 mtime 变了才在后台读解。
/// 见 12 章决策 121、122。
@MainActor
final class LastfmLocalRecentStore: ObservableObject {
    static let shared = LastfmLocalRecentStore()

    /// 当前账号的行,从新到旧(`LastfmLocalRecent.rows`,已按 `debug/lastfm-local-recent` 盖过)。
    @Published private(set) var rows: [LastfmLocalRecent.Row] = []
    /// 文件至少读过一次(不在也算读过)。之前列表画空白,不说「没有记录」。
    @Published private(set) var loaded = false
    /// 统计卡「今天」「近 7 天」的本机数(`LastfmLocalRecent.counts`,只数已收下的);文件还没读过时 nil。每次 `refresh` 读完都按
    /// 此刻重算,跨零点不用等文件变。盖成空(`debug/lastfm-local-recent?state=empty`)时为 0。
    @Published private(set) var counts: LastfmLocalRecent.Counts?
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
        let user = lastfmDisplayName(config: ConfigStore.shared)
        let base = LastfmLocalRecent.rows(scrobbled: fileEntries, pending: LastfmMirrorStatusWatcher.shared.retryQueue,
                                          user: user)
        let next = LastfmLocalRecent.applying(preview, to: base)
        if next != rows { rows = next }
        let nextCounts: LastfmLocalRecent.Counts? = !loaded ? nil
            : preview == .empty ? .zero : LastfmLocalRecent.counts(scrobbled: fileEntries, user: user, now: Date())
        if nextCounts != counts { counts = nextCounts }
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

    /// 行里画的封面:本机缓存那张(`coverURL(for:)`),没有再用 Last.fm 那份之前查到过的(`LastfmStatsService.coverURL(for:)` 里的
    /// getinfo、同专辑、Apple 目录几张表,只查表、不发请求)。设置页最近记录卡和「播放记录」面板都用这一个。
    func displayCoverURL(for row: LastfmLocalRecent.Row) -> URL? {
        coverURL(for: row) ?? LastfmStatsService.shared.coverURL(
            for: LastfmStatsService.RecentTrack(dup: nil, title: row.title, artist: row.artist, album: row.album,
                                                imageURL: nil, date: row.date))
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
         "counts": counts.map { c -> [String: Any] in
             ["today": c.today.value, "todayAtLeast": c.today.atLeast, "week": c.week.value, "weekAtLeast": c.week.atLeast]
         } ?? NSNull(),
         "preview": preview.map { p -> String in
             switch p {
             case .empty: return "empty"
             case .pending(let n): return "pending:\(n)"
             }
         } ?? NSNull(),
         "first": rows.prefix(5).map { ["timestamp": $0.timestamp, "artist": $0.artist, "title": $0.title, "status": $0.status.rawValue] }]
    }
}
