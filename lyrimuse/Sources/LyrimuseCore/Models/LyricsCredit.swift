import Foundation
import LyrimuseCoreBase

/// 一份歌词要跟着显示的出处(引擎的 lyricsCreditRecord,条目的 `lyrics_credit` / `plain_lyrics_credit`、候选和按播放器那份的
/// `credit`):出自社区歌词库 Unison,它的数据许可要求显示歌词的地方注明「Lyrics from Unison」并链到这首的歌词页,再注明提交者并链到
/// 其主页。没有它的歌词一律不加署名。显示处的全表见 14 章决策 366。
///
/// 字段原样留着:采纳候选时整份交回引擎,引擎复查要用。
public struct LyricsCredit: Codable, Equatable, Sendable {
    /// 出自哪个社区库,目前只有 `unison`。
    public var by = ""
    /// 这份歌词在那边的页面。
    public var page = ""
    /// 提交者的名字和编号。ytm-rs 存在本机的那份没有,两样都是空的。
    public var submitter = ""
    public var submitterID = ""
    public var id: Int64 = 0
    public var query = ""
    public var etag = ""
    public var checkedAt: Int64 = 0

    enum CodingKeys: String, CodingKey {
        case by, page, submitter, id, query, etag
        case submitterID = "submitter_id"
        case checkedAt = "checked_at"
    }

    public init(by: String = "", page: String = "", submitter: String = "", submitterID: String = "") {
        self.by = by
        self.page = page
        self.submitter = submitter
        self.submitterID = submitterID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        by = (try? c.decodeIfPresent(String.self, forKey: .by)) ?? ""
        page = (try? c.decodeIfPresent(String.self, forKey: .page)) ?? ""
        submitter = (try? c.decodeIfPresent(String.self, forKey: .submitter)) ?? ""
        submitterID = (try? c.decodeIfPresent(String.self, forKey: .submitterID)) ?? ""
        id = (try? c.decodeIfPresent(Int64.self, forKey: .id)) ?? 0
        query = (try? c.decodeIfPresent(String.self, forKey: .query)) ?? ""
        etag = (try? c.decodeIfPresent(String.self, forKey: .etag)) ?? ""
        checkedAt = (try? c.decodeIfPresent(Int64.self, forKey: .checkedAt)) ?? 0
    }

    /// 从缓存条目的 JSON 字典里取(歌词管理读原始字典)。没有这一栏、认不出时为 nil。
    public init?(json: Any?) {
        guard let object = json as? [String: Any], let data = SafeSerialization.jsonData(object),
              let credit = try? JSONDecoder().decode(LyricsCredit.self, from: data), credit.isShown else { return nil }
        self = credit
    }

    /// 交回引擎的样子(编辑请求的 `credit`)。
    public var jsonObject: [String: Any] {
        guard let data = try? JSONEncoder().encode(self),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    // MARK: - 显示

    /// 要不要显示:认得的库,而且有能链过去的歌词页。
    public var isShown: Bool { songURL != nil }

    /// 「Unison」链到的歌词页。
    public var songURL: URL? { by == Self.unison ? Self.unisonSongURL(page) : nil }

    /// 提交者名字链到的主页;没有编号、编号不像编号、没有名字时为 nil。
    public var submitterURL: URL? {
        guard isShown, !submitter.isEmpty, Self.isToken(submitterID, max: 128) else { return nil }
        return URL(string: "https://\(Self.unisonHost)/curator/\(submitterID)")
    }

    /// 许可写明的那句,各语言界面都用原文。
    static let lead = "Lyrics from "
    public static let siteName = "Unison"

    /// 只显示一两行的地方唱完最后一句后显示的那一行:「Lyrics from Unison · 提交者」。没有提交者的只有前半。
    public var line: String {
        submitter.isEmpty ? Self.lead + Self.siteName : "\(Self.lead)\(Self.siteName) · \(submitter)"
    }

    /// 能点的地方的署名,按段给:带 `url` 的段做成链接,拼起来就是「Lyrics from Unison · submitted by 提交者」。
    public struct Part: Equatable, Sendable {
        public let text: String
        public let url: URL?
    }

    public var parts: [Part] {
        guard let songURL else { return [] }
        var out = [Part(text: Self.lead, url: nil), Part(text: Self.siteName, url: songURL)]
        if !submitter.isEmpty {
            out += [Part(text: " · submitted by ", url: nil), Part(text: submitter, url: submitterURL)]
        }
        return out
    }

    /// 分两行写时的样子(歌词列表末尾),每行整行是一个链接。
    public var rows: [Part] {
        guard let songURL else { return [] }
        return [Part(text: Self.lead + Self.siteName, url: songURL)]
            + (submitter.isEmpty ? [] : [Part(text: "Submitted by \(submitter)", url: submitterURL)])
    }

    /// 导出成文件、复制成文字时附在末尾的那几行,两个地址写成明文。
    public var exportLines: [String] {
        guard let songURL else { return [] }
        var out = ["\(Self.lead)\(Self.siteName): \(songURL.absoluteString)"]
        if !submitter.isEmpty {
            out.append("Submitted by \(submitter)" + (submitterURL.map { ": \($0.absoluteString)" } ?? ""))
        }
        return out
    }

    // MARK: - 地址

    public static let unison = "unison"
    static let unisonHost = "unison.betterlyrics.org"

    /// 核过的歌词页地址:只认 https、本站、`/song/<视频编号>`,不带查询和片段。引擎 unisonPageURL 同一口径,两边一起改。
    static func unisonSongURL(_ raw: String) -> URL? {
        let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: raw), parts.scheme == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443, parts.query == nil, parts.fragment == nil,
              parts.host?.lowercased() == unisonHost, parts.percentEncodedPath.hasPrefix("/song/") else { return nil }
        let id = String(parts.percentEncodedPath.dropFirst("/song/".count))
        guard isToken(id, max: 32) else { return nil }
        return URL(string: "https://\(unisonHost)/song/\(id)")
    }

    private static func isToken(_ s: String, max: Int) -> Bool {
        !s.isEmpty && s.utf8.count <= max && s.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x5F || $0 == 0x2D
        }
    }
}
