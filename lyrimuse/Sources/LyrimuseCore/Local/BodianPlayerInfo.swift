import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 波点音乐往系统会话报的文字:歌手每个字后面夹着一个零宽空格(U+200B),当普通字符比就跟谁都对不上。
/// 认曲目、判换歌、交给引擎之前一律先过 `cleaned`。见 02 章决策 387。
public enum BodianPlayerInfo {
    public static let bundleID = PlaybackPlayer.bodian.bundleIdentifier

    /// 去掉零宽空格,别的不动。纯函数,selftest 覆盖。
    public static func cleaned(_ text: String?) -> String? {
        guard let text, text.unicodeScalars.contains("\u{200B}") else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 != "\u{200B}" }))
    }

    /// 只清波点的,别的播放器原样交回。纯函数,selftest 覆盖。
    public static func cleaned(_ text: String?, bundleID: String?) -> String? {
        bundleID == Self.bundleID ? cleaned(text) : text
    }

    /// 按 bundle id 单问到的那份(焦点被别的 App 占着时)清过文字的副本。纯函数,selftest 覆盖。
    public static func cleaned(_ snapshot: MediaControlSnapshot) -> MediaControlSnapshot {
        guard snapshot.bundleIdentifier == bundleID, let artist = cleaned(snapshot.artist), artist != snapshot.artist else { return snapshot }
        return snapshot.withArtist(artist)
    }

    /// 事件流合并状态里的歌手清过的副本(`MediaControlStreamWatcher.digest` 判换歌、算锚点身份用)。纯函数,selftest 覆盖。
    public static func normalizedFields(_ merged: [String: Any]) -> [String: Any] {
        guard merged["bundleIdentifier"] as? String == bundleID, let artist = merged["artist"] as? String,
              let clean = cleaned(artist), clean != artist else { return merged }
        var out = merged
        out["artist"] = clean
        return out
    }
}
