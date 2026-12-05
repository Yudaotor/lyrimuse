import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// App 这一侧借歌词来源的接口做找歌词以外的事:QQ 音乐的歌曲简介、网易云的专辑介绍和歌手介绍、Apple Music 曲库里歌手的
/// 出生日期与类型。来源在「设置 → 歌词 → 歌词来源」里关着时这些也不向它发请求:记着的结论(内存里的、落盘的)照用,
/// 没记着就当这一家给不出。关着没问的不记成「明确没有」。发请求之前先问这里,别在各借用点自己读开关。
/// 源名跟引擎同一套(App 的 `LyricsSource`);引擎那一侧的同一个入口是 sourceborrow.go 的 `lyricSourceBorrowAllowed`。
/// 见 05 章决策 181。
public enum LyricSourceBorrow {
    /// 借用的名目,只进日志。
    public enum Use: String, CaseIterable, Sendable {
        /// QQ 音乐歌曲详情里的「简介」。
        case songIntro = "song-intro"
        /// 网易云的歌曲详情(署名、所在专辑)、专辑介绍、歌手介绍。
        case albumArtistIntro = "album-artist-intro"
        /// Apple Music 曲库里歌手的出生日期(乐队是成立时间)与类型。
        case artistFacts = "artist-facts"
    }

    /// 一步借用取数的去向。
    public enum Step<Conclusion> {
        /// 记着结论(结论本身可以是「明确没有」):照用,不问。
        case known(Conclusion)
        /// 没记着,来源开着:发请求。
        case ask
        /// 没记着,来源关着:不发请求,这一步当这一家给不出,什么也不记。
        case off
    }

    /// `source` 在设置里开着才许借它的接口。`enabledSources` 是此刻开着的歌词来源;空集当全开(同引擎 `sourceEnabled`)。
    public static func allowed<Source: Hashable>(_ source: Source, enabledSources: Set<Source>) -> Bool {
        enabledSources.isEmpty || enabledSources.contains(source)
    }

    /// 借 `source` 的接口取一样东西之前怎么走。`known` 是记着的结论,没记(或已过期)为 nil。先看记着的,再看开关:
    /// 关着也用记着的。
    public static func step<Source: Hashable, Conclusion>(_ source: Source, known: Conclusion?,
                                                          enabledSources: Set<Source>) -> Step<Conclusion> {
        if let known { return .known(known) }
        return allowed(source, enabledSources: enabledSources) ? .ask : .off
    }
}

extension LyricSourceBorrow.Step: Equatable where Conclusion: Equatable {}
