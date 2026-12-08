import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 引擎落盘的 ListenBrainz 令牌被拒状态(`lyrimuse-lb-status.json`,引擎 lbstatus.go 写):只在令牌被拒时存在,
/// 提交成功一次、引擎启动都会删。形状两边一起改,样例在 shared/testdata/lb-status/,两边测试各读一遍。
public enum ListenBrainzSubmitStatus {
    public static let fileName = "lyrimuse-lb-status.json"
    /// 只认这个版本(引擎 lbStatusSchema),别的版本当作没有状态。
    public static let currentSchema = 1

    public struct Info: Decodable, Equatable, Sendable {
        public let schema: Int
        /// 目前只有 auth:令牌被拒(401 / 403)。
        public let kind: String
        public let status: Int
        /// 第一次被拒的时刻(unix 秒)。
        public let since: Int64

        public init(schema: Int, kind: String, status: Int, since: Int64) {
            self.schema = schema
            self.kind = kind
            self.status = status
            self.since = since
        }
    }

    /// 版本不认识、或者不是令牌被拒,都当作没有状态。
    public static func parse(_ data: Data) -> Info? {
        guard let info = try? JSONDecoder().decode(Info.self, from: data),
              info.schema == currentSchema, info.kind == "auth" else { return nil }
        return info
    }

    /// 界面和通知该不该报这一次被拒:换了 Token 时 App 记下当时那一次的 `since`(`dismissedSince`),引擎删文件之前读到的
    /// 还是同一次,不再报;引擎之后再被拒会写新的 `since`,照报。
    public static func shown(_ info: Info?, dismissedSince: Int64?) -> Info? {
        guard let info, info.since != dismissedSince else { return nil }
        return info
    }
}

/// 引擎的 ListenBrainz 待重发队列(`lyrimuse-lb-retry.json`,引擎 lbretry.go 写):会话已经结束、又不是 LB 明确拒收的那些提交,
/// 后台每 5 分钟按入队顺序重发一轮,交上去就移出。App 只读入队时刻,判收听是不是一直交不上去(侧栏 ListenBrainz 那一行的橙色提示)。
public enum ListenBrainzRetryQueue {
    public static let fileName = "lyrimuse-lb-retry.json"

    /// 队列里的一条,字段名跟引擎 `lbRetryItem` 的 JSON 一致;载荷本身不解。
    public struct Entry: Decodable, Equatable, Sendable {
        /// 入队时刻,Unix 秒。
        public let queuedAt: Int64
        /// 收听的开始时刻,Unix 秒。
        public let listenedAt: Int64

        public init(queuedAt: Int64, listenedAt: Int64 = 0) {
            self.queuedAt = queuedAt
            self.listenedAt = listenedAt
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            queuedAt = try c.decode(Int64.self, forKey: .queuedAt)
            listenedAt = try c.decodeIfPresent(Int64.self, forKey: .listenedAt) ?? 0
        }

        enum CodingKeys: String, CodingKey {
            case queuedAt = "queued_at"
            case listenedAt = "listened_at"
        }
    }

    /// 解队列文件;文件不在、读不出、格式不对都当空队列。
    public static func decode(_ data: Data?) -> [Entry] {
        guard let data, let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries
    }

    /// 积压的条数:最早那条排了 `LastfmRetryQueue.stuckAfter`(30 分钟,引擎重发过五六轮)以上还在时是全部条数,否则 0。
    public static func backlog(_ entries: [Entry], now: Date) -> Int {
        guard let oldest = entries.map(\.queuedAt).min(),
              now.timeIntervalSince1970 - Double(oldest) >= LastfmRetryQueue.stuckAfter else { return 0 }
        return entries.count
    }
}
