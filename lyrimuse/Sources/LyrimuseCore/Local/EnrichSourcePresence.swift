import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 没找到歌词的原因,以及其中"歌词源的曲库里有这首歌"的判据。歌词管理(EnrichCacheStore.Summary.missReason)和遥测共用。
///
/// 两个字段的形状来自引擎:
///   - `netease_url` 只在网易云真的匹配到曲目时才写(`https://music.163.com/song?id=<id>`),
///     没匹配到就是空——非空即命中。
///   - `qq_music_url` 有两档:smartbox 查到时是 `https://y.qq.com/n/ryqq/songDetail/<mid>`;
///     查不到时引擎拼一个**纯本地的搜索页**兜底(`…/search?w=…`,见 qq.go),
///     那一档不需要网络就能得到、不构成"有这首歌"的证据——enrich.go 里"全空不写入"那道
///     守卫排除它的理由一样(isQQSearchFallbackURL)。这里按路径段 `/songDetail/` 判。
public enum EnrichSourcePresence {
    public static func knownOnSources(neteaseURL: String?, qqMusicURL: String?) -> Bool {
        if let n = neteaseURL, !n.isEmpty { return true }
        if let q = qqMusicURL, q.contains("/songDetail/") { return true }
        return false
    }

    /// 没找到歌词的原因(三种,见 `TelemetryLyricsMiss`)。
    ///
    /// 「没有源应答」只认引擎判决里的 `sources_reached`(这一轮有没有哪个源正常应答过),别按 `sources_responded` 空不空判:
    /// 它只算给出过候选的源,各源都答了「没有这首」时一样是空的。
    ///
    /// 「没有源应答」排在「收录了但没词」前面:收录是更早某一轮留下的事实,这一轮没连上就不能拿它下「没有词」的结论。
    ///
    /// 老判决没有 `sources_reached`:给出过候选就是应答过,其余是不知道,返回 nil、不猜。
    public static func missReason(sourcesReached: Bool?, anyResponded: Bool, knownOnSources: Bool) -> TelemetryLyricsMiss? {
        guard let reached = anyResponded ? true : sourcesReached else { return nil }
        guard reached else { return .noReply }
        return knownOnSources ? .listed : .notFound
    }

    /// 同上,从 JSONSerialization 解出来的条目直接取。只看 `lyrics_decision`(最近一轮):没有判决的判不出,返回 nil。
    /// 只做字典查找,别改成把判决子字典重新序列化再解码:歌词管理建列表时每条都要过一遍。
    public static func missReason(entry: [String: Any]) -> TelemetryLyricsMiss? {
        guard let last = entry["lyrics_decision"] as? [String: Any] else { return nil }
        return missReason(
            sourcesReached: last["sources_reached"] as? Bool,
            anyResponded: (last["sources_responded"] as? [Any])?.isEmpty == false,
            knownOnSources: knownOnSources(neteaseURL: entry["netease_url"] as? String, qqMusicURL: entry["qq_music_url"] as? String))
    }
}
