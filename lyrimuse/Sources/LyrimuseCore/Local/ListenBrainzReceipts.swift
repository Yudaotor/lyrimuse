import Foundation

/// 引擎落盘的 ListenBrainz 回执(`lyrimuse-lb-receipts.json`,引擎 lbreceipts.go 写,App 只读):
/// - `nowPlaying`:本机这一首最近一次 playing_now 的回执,`recordingMSID` 是 LB 按这串原样标签回的 msid,`recordingMBID` 是上报时带的
///   录音 MBID(18 章决策 15 那条窄路径)。在 ListenBrainz 上喜欢当前这一首时先用它们。
/// - `lastListen`:最近一次交成功的完成收听。`submittedAt` 变了,App 约 10 秒后提前拉一次统计。
/// 形状两边一起改(Go `TestLBReceiptsFileMatchesSwift` 守着)。见 12 章决策 127。
public enum ListenBrainzReceipts {
    public static let fileName = "lyrimuse-lb-receipts.json"
    public static let currentSchema = 1

    public struct NowPlaying: Codable, Equatable, Sendable {
        public var artist: String
        public var title: String
        public var album: String?
        public var recordingMSID: String?
        public var recordingMBID: String?
        public var at: Int64

        enum CodingKeys: String, CodingKey {
            case artist, title, album, at
            case recordingMSID = "recording_msid"
            case recordingMBID = "recording_mbid"
        }

        public init(artist: String, title: String, album: String? = nil, recordingMSID: String?, recordingMBID: String?, at: Int64) {
            self.artist = artist
            self.title = title
            self.album = album
            self.recordingMSID = recordingMSID
            self.recordingMBID = recordingMBID
            self.at = at
        }
    }

    public struct LastListen: Codable, Equatable, Sendable {
        public var artist: String
        public var title: String
        public var listenedAt: Int64
        public var submittedAt: Int64

        enum CodingKeys: String, CodingKey {
            case artist, title
            case listenedAt = "listened_at"
            case submittedAt = "submitted_at"
        }

        public init(artist: String, title: String, listenedAt: Int64, submittedAt: Int64) {
            self.artist = artist
            self.title = title
            self.listenedAt = listenedAt
            self.submittedAt = submittedAt
        }
    }

    public struct File: Codable, Equatable, Sendable {
        public var schema: Int
        public var nowPlaying: NowPlaying?
        public var lastListen: LastListen?

        enum CodingKeys: String, CodingKey {
            case schema
            case nowPlaying = "now_playing"
            case lastListen = "last_listen"
        }

        public init(schema: Int = ListenBrainzReceipts.currentSchema, nowPlaying: NowPlaying? = nil, lastListen: LastListen? = nil) {
            self.schema = schema
            self.nowPlaying = nowPlaying
            self.lastListen = lastListen
        }
    }

    /// 解析;读不出、版本不对当没有。
    public static func parse(_ data: Data) -> File? {
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.schema == currentSchema else { return nil }
        return file
    }
}
