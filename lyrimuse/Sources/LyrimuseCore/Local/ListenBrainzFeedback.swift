import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// ListenBrainz 的喜欢(recording feedback)纯逻辑:打在哪个录音上、请求怎么拼、回包怎么读。发请求在 App
/// (`ListenBrainzLoveModel`)。不露「讨厌」(score -1):只写 1(喜欢)和 0(撤销)。见 12 章决策 127。
///
/// 接口(listenbrainz-server `feedback_api.py`):
/// - 写 `POST /1/feedback/recording-feedback`,带令牌,正文只许 `recording_msid` / `recording_mbid` / `score` 三个键;
///   `score` 0 是删掉这条喜欢。按 msid 打的和按 mbid 打的是两条记录,撤销要打在当初喜欢的那个号上。
/// - 读 `GET /1/feedback/user/<名字>/get-feedback-for-recordings?recording_msids=&recording_mbids=`(逗号分隔,公开、不带令牌),
///   回 `{"feedback":[{recording_msid, recording_mbid, score, …}]}`,没打过的 msid 回 score 0。
public enum ListenBrainzFeedback {
    /// 一次读最多问几个号(拼在地址里,别撑太长)。
    public static let maxBatch = 75
    /// 最近记录各行的喜欢状态读回来多久算过期、要重读(同 Last.fm 喜欢列表的 ttl)。
    public static let rowTTL: TimeInterval = 600
    /// 本机刚点过的行多久之内以本机为准,读回来的不盖它(同 Last.fm 的 overrideWindow)。
    public static let rowOverrideWindow: TimeInterval = 600

    /// 这几行里要读的号:没读过、读过超过 `rowTTL` 的,去重、保持先后,最多 `maxBatch` 个。
    public static func rowsToRead(_ refs: [RecordingRef], readAt: [RecordingRef: Date], now: Date) -> [RecordingRef] {
        var seen = Set<RecordingRef>(), out: [RecordingRef] = []
        for r in refs where seen.insert(r).inserted {
            if let at = readAt[r], now.timeIntervalSince(at) < rowTTL { continue }
            out.append(r)
            if out.count == maxBatch { break }
        }
        return out
    }

    /// 读回来的分数 → 要写进行状态的那些:问过的号按分数 1 算喜欢,本机 `rowOverrideWindow` 之内点过的不盖。
    public static func rowStates(asked: [RecordingRef], scores: [RecordingRef: Int], touchedAt: [RecordingRef: Date],
                                 now: Date) -> [RecordingRef: Bool] {
        var out: [RecordingRef: Bool] = [:]
        for r in asked {
            if let at = touchedAt[r], now.timeIntervalSince(at) < rowOverrideWindow { continue }
            out[r] = scores[r] == 1
        }
        return out
    }

    /// 喜欢打在哪个录音上:MusicBrainz 录音号,或 LB 按原样标签给的 msid。
    public enum RecordingRef: Hashable, Sendable, CustomStringConvertible {
        case mbid(String)
        case msid(String)

        public var description: String {
            switch self {
            case .mbid(let v): return "mbid:\(v)"
            case .msid(let v): return "msid:\(v)"
            }
        }
    }

    /// 这个号从哪来的(界面和 `debug/state` 报,测试钉降级顺序)。
    public enum RefSource: String, Sendable {
        /// 引擎上报时带的录音 MBID(18 章决策 15 那条窄路径),经回执文件。
        case receiptMBID = "receipt-mbid"
        /// 引擎 playing_now 回执里的 msid。
        case receiptMSID = "receipt-msid"
        /// App 自己发一条 playing_now(带 `return_msid`)拿到的 msid。
        case playingNow = "playing-now"
        /// 最近记录那一行自己带的号。
        case row
    }

    /// 当前这一首往哪打:有了号就用;都没有时要先发一条 playing_now 拿 msid。
    public enum Resolution: Equatable, Sendable {
        case ref(RecordingRef, RefSource)
        case needsPlayingNow
    }

    private static func normalized(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// 回执说的是不是本机正在放的这一首:歌手、歌名忽略大小写与首尾空白相等。
    public static func receiptMatches(_ receipt: ListenBrainzReceipts.NowPlaying?, artist: String, title: String) -> Bool {
        guard let receipt, !normalized(title).isEmpty else { return false }
        return normalized(receipt.artist) == normalized(artist) && normalized(receipt.title) == normalized(title)
    }

    /// 当前这一首的降级链:回执里的 MBID(窄路径)→ 回执里的 msid → 自己发 playing_now 拿 msid。歌名、歌手有一样空着时 nil
    /// (不喜欢)。回执对不上这一首时直接走最后一级,不拿别的歌的号。
    public static func resolveCurrent(receipt: ListenBrainzReceipts.NowPlaying?, artist: String, title: String) -> Resolution? {
        guard !normalized(title).isEmpty, !normalized(artist).isEmpty else { return nil }
        if receiptMatches(receipt, artist: artist, title: title), let receipt {
            if let mbid = nonEmpty(receipt.recordingMBID) { return .ref(.mbid(mbid), .receiptMBID) }
            if let msid = nonEmpty(receipt.recordingMSID) { return .ref(.msid(msid), .receiptMSID) }
        }
        return .needsPlayingNow
    }

    /// 最近记录的一行:服务端映射上的 MBID 优先(LB 网站点心也打在它上面),没有用 msid;都没有时 nil。
    public static func rowRef(mbid: String?, msid: String?) -> RecordingRef? {
        if let mbid = nonEmpty(mbid) { return .mbid(mbid) }
        if let msid = nonEmpty(msid) { return .msid(msid) }
        return nil
    }

    // MARK: - 写

    public static func submitURL(root: String) -> URL? {
        URL(string: ListenBrainzReadAPI.root(root) + "/1/feedback/recording-feedback")
    }

    /// 写一条:`loved` true = score 1,false = score 0(撤销)。
    public static func submitBody(_ ref: RecordingRef, loved: Bool) -> Data {
        var body: [String: Any] = ["score": loved ? 1 : 0]
        switch ref {
        case .mbid(let v): body["recording_mbid"] = v
        case .msid(let v): body["recording_msid"] = v
        }
        return SafeSerialization.jsonData(body, options: [.sortedKeys]) ?? Data()
    }

    /// 撤销打哪几个号:读到已喜欢的那几个(按 msid 和按 mbid 喜欢过的各一条);一个都不知道时打在这次写的号上。
    public static func unloveRefs(write: RecordingRef, lovedRefs: Set<RecordingRef>) -> [RecordingRef] {
        guard !lovedRefs.isEmpty else { return [write] }
        return lovedRefs.sorted { $0.description < $1.description }
    }

    // MARK: - 读

    public static func readURL(root: String, user: String, refs: [RecordingRef]) -> URL? {
        let name = user.trimmingCharacters(in: .whitespacesAndNewlines)
        var msids: [String] = []
        var mbids: [String] = []
        for ref in refs.prefix(maxBatch) {
            switch ref {
            case .mbid(let v): if !mbids.contains(v) { mbids.append(v) }
            case .msid(let v): if !msids.contains(v) { msids.append(v) }
            }
        }
        guard !name.isEmpty, !(msids.isEmpty && mbids.isEmpty),
              let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))),
              var components = URLComponents(string: ListenBrainzReadAPI.root(root) + "/1/feedback/user/" + encoded + "/get-feedback-for-recordings")
        else { return nil }
        var items: [URLQueryItem] = []
        if !msids.isEmpty { items.append(URLQueryItem(name: "recording_msids", value: msids.joined(separator: ","))) }
        if !mbids.isEmpty { items.append(URLQueryItem(name: "recording_mbids", value: mbids.joined(separator: ","))) }
        components.queryItems = items
        return components.url
    }

    /// 读回包 → 每个号的分数(1 喜欢、-1 讨厌、0 没打过)。不是这个形状时 nil。
    public static func parseScores(_ data: Data) -> [RecordingRef: Int]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["feedback"] as? [[String: Any]] else { return nil }
        var out: [RecordingRef: Int] = [:]
        for row in rows {
            let score = (row["score"] as? NSNumber)?.intValue ?? 0
            if let mbid = nonEmpty(row["recording_mbid"] as? String) {
                out[.mbid(mbid)] = max(out[.mbid(mbid)] ?? Int.min, score)
            }
            if let msid = nonEmpty(row["recording_msid"] as? String) {
                out[.msid(msid)] = max(out[.msid(msid)] ?? Int.min, score)
            }
        }
        return out
    }

    /// 这一首(问的是 `refs` 这几个号)喜欢了没有:任一个号 score 1 就算喜欢,返回喜欢着的那几个号。
    public static func lovedRefs(_ scores: [RecordingRef: Int], among refs: [RecordingRef]) -> Set<RecordingRef> {
        Set(refs.filter { scores[$0] == 1 })
    }

    // MARK: - 拿 msid 的 playing_now

    /// `POST /1/submit-listens?return_msid=true`。
    public static func playingNowURL(root: String) -> URL? {
        URL(string: ListenBrainzReadAPI.root(root) + "/1/submit-listens?return_msid=true")
    }

    /// 只带歌手、歌名、专辑的 playing_now(LB 对同一首的正在播放不重复更新,只为拿回执里的 msid)。
    public static func playingNowBody(artist: String, title: String, album: String?) -> Data {
        var meta: [String: Any] = ["artist_name": artist, "track_name": title]
        if let album = nonEmpty(album) { meta["release_name"] = album }
        let body: [String: Any] = ["listen_type": "playing_now", "payload": [["track_metadata": meta]]]
        return SafeSerialization.jsonData(body, options: [.sortedKeys]) ?? Data()
    }

    /// submit-listens 回包里的 `recording_msid`;没有时 nil。
    public static func parseSubmitReceipt(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return nonEmpty(object["recording_msid"] as? String)
    }
}

/// 喜欢打到哪个服务:只打统计来源那一边,就是共用展示面此刻读的那一边(`ListeningStatsHub.currentService`,
/// 自动档就是自动落到的那一边);那一边写不了(Last.fm 缺 session key、ListenBrainz 缺令牌)时不给喜欢,不改打另一边。
public enum ListeningLoveRouting {
    public static func service(statsSource: ListeningService?, lastfmCanWrite: Bool, listenBrainzCanWrite: Bool) -> ListeningService? {
        switch statsSource {
        case .lastfm: return lastfmCanWrite ? .lastfm : nil
        case .listenBrainz: return listenBrainzCanWrite ? .listenBrainz : nil
        case nil: return nil
        }
    }
}
