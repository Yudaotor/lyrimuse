import Foundation

/// 停播前最后那一集播客的封面地址,跟是哪一集存在一起(`np:lastEpisodeCover`)。歌的封面从歌词缓存里查,播客单集不进那份缓存。
/// 写在 `LocalPlaybackSource.noteSpotifyArtwork`,停播页、灵动岛空闲面板、菜单栏停播卡经 `IdleLastTrack.coverURL` 读。
public enum EpisodeCover {
    public static let defaultsKey = "np:lastEpisodeCover"

    public static func encode(title: String, artist: String, url: URL) -> [String: String] {
        ["title": title, "artist": artist, "url": url.absoluteString]
    }

    /// 存着的那份说的就是这一集才给;只认 https。
    public static func url(title: String, artist: String, in stored: [String: Any]?) -> URL? {
        guard let stored, !title.isEmpty, stored["title"] as? String == title, stored["artist"] as? String == artist,
              let url = (stored["url"] as? String).flatMap(URL.init(string:)), url.scheme == "https" else { return nil }
        return url
    }

    /// 停播页「前往专辑」给不给:它按歌名、歌手去 iTunes 搜专辑,上次放的是单集或书时搜不到、会跳到不相干的页。
    public static func offersAlbum(title: String, artist: String, player: PlaybackPlayer, in stored: [String: Any]?) -> Bool {
        player != .applePodcasts && player != .weread && url(title: title, artist: artist, in: stored) == nil
    }
}
