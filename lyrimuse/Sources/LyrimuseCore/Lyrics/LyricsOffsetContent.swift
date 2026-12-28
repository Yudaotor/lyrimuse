import Foundation

/// 歌词管理详情页正显示的那份正文,连同它的单曲偏移键(`LyricsOffsetStore.trackKey`)。键在换上这份正文时算一次:要把整份正文过
/// 一遍 SHA-256,而详情页每次重画都要用。正文改不了,换正文就换整个值,键和正文不会对不上。
public struct LyricsOffsetContent: Equatable, Sendable {
    public static let none = LyricsOffsetContent(artist: "", title: "", lyrics: "", lyricsYRC: "")

    public let artist: String
    public let title: String
    public let lyrics: String
    public let lyricsYRC: String
    public let key: String

    public init(artist: String, title: String, lyrics: String, lyricsYRC: String) {
        self.artist = artist
        self.title = title
        self.lyrics = lyrics
        self.lyricsYRC = lyricsYRC
        key = LyricsOffsetStore.trackKey(artist: artist, title: title, lyrics: lyrics, lyricsYRC: lyricsYRC)
    }

    /// 这份正文挂在 `artist`、`title` 名下时的键:就是换上它那一刻的那首时直接用算好的,对不上才现算。
    public func key(artist: String, title: String) -> String {
        guard artist == self.artist, title == self.title else {
            return LyricsOffsetStore.trackKey(artist: artist, title: title, lyrics: lyrics, lyricsYRC: lyricsYRC)
        }
        return key
    }
}
