import Foundation
import LyrimuseCore

/// 榜单行、最近记录行、「正在播放」那一行能直接进 App 打开的目标(右键菜单用),从本机歌词缓存、MusicBrainz 身份缓存和引擎预取的
/// 平台主页现算,零网络。两个服务共用这一份查法:Last.fm 的 `refreshChartAppLinks`、ListenBrainz 的 `refreshAppLinks` 各自收行、
/// 各自判在不在屏上和要不要重算。
@MainActor
enum ChartAppLinksResolver {
    struct Row: Equatable {
        let kind: ListeningChartKind
        let artist: String
        let name: String
        /// 榜单上并进这一行的其它写法,显示的写法查不到时依次再查。
        var variants: [ChartRow] = []
        /// 歌手行服务给的 MusicBrainz ID(ListenBrainz 榜单有),身份缓存里没有这位歌手时用它。
        var mbid: String? = nil
    }

    /// 行的键:种类、歌手、名字(歌手行的歌手是空串)。最近记录按歌曲榜的键。
    nonisolated static func key(kind: ListeningChartKind, artist: String, name: String) -> String {
        "\(kind.rawValue)|\(artist)|\(name)"
    }

    /// 判要不要重算用的输入:行(含并进来的写法)、本机缓存已解码那一版、平台主页缓存的修改时刻、歌手别名表的版本。
    @MainActor
    struct Inputs: Equatable {
        let keys: [String]
        let cacheVersion: EnrichCacheReader.ContentVersion
        let pagesVersion: Date?
        let aliasRevision: Int

        init(rows: [String: Row], aliasRevision: Int) {
            keys = rows.keys.sorted().map { key in
                key + (rows[key]?.variants.map { "\u{1}" + $0.artist + "\u{2}" + $0.name }.joined() ?? "")
                    + (rows[key]?.mbid.map { "\u{3}" + $0 } ?? "")
            }
            cacheVersion = EnrichCacheReader.decodedContentVersion
            pagesVersion = FileIO.modificationDate(LyrimusePaths.cacheFile(PlatformPagesCache.fileName))
            self.aliasRevision = aliasRevision
        }
    }

    /// 逐行查;一样都查不到的行不在结果里。
    static func resolve(_ rows: [String: Row]) -> [String: ChartAppLinks] {
        let mbids = ArtistPlatformPages.loadMBIDs()
        let pages = PlatformPagesCache.load()
        var out: [String: ChartAppLinks] = [:]
        for key in rows.keys.sorted() {
            guard let row = rows[key] else { continue }
            let links: ChartAppLinks?
            switch row.kind {
            case .artists:
                var artist = EnrichCacheReader.chartAppLinks(kind: .artist, artist: row.name, name: "") ?? ChartAppLinks()
                artist.artistMBID = ArtistPlatformPages.mbid(for: row.name, in: mbids) ?? row.mbid
                artist.artistPages = artist.artistMBID.flatMap { pages.artistPages(mbid: $0) }
                links = artist.isEmpty ? nil : artist
            case .albums:
                links = ChartAppLinks.merged(artist: row.artist, name: row.name, variants: row.variants) { artist, name in
                    var album = EnrichCacheReader.chartAppLinks(kind: .album, artist: artist, name: name) ?? ChartAppLinks()
                    album.spotify = pages.albumSpotify(artist: artist, album: name)
                    return album
                }
            case .tracks:
                links = ChartAppLinks.merged(artist: row.artist, name: row.name, variants: row.variants) { artist, name in
                    var track = EnrichCacheReader.chartAppLinks(kind: .track, artist: artist, name: name) ?? ChartAppLinks()
                    if track.spotify == nil { track.spotify = pages.trackSpotify(artist: artist, title: name) }
                    return track
                }
            }
            if let links { out[key] = links }
        }
        return out
    }
}
