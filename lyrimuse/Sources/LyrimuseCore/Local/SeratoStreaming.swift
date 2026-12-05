import Foundation
import SQLite3
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// Serato DJ 里放的流媒体曲目(Apple Music、TIDAL、Beatport、Beatsource、SoundCloud)。这类曲目没有文件:遥控协议推来的
/// `Filepath` 和库里的 `portable_id` 都是 `streaming://<服务>/<曲目 id>`,不能拼成文件路径;时长、专辑、封面地址只在
/// `master.sqlite` 的 `asset` 表里(`length_ms`、`album`、`type_specific_data.cover_id`)。
/// Apple Music 的曲目 id 就是 Apple 目录曲目 id,交给引擎按目录 ID 认这一首。见 02 章决策 309。
public enum SeratoStreaming {
    /// 一首流媒体曲目的身份。
    public struct Track: Equatable, Sendable {
        public var service: String
        public var id: String
        public init(service: String, id: String) {
            self.service = service
            self.id = id
        }
    }

    /// 带 scheme 的 `portable_id` / 遥控路径(`xxx://…`)不是文件。纯函数,selftest 覆盖。
    public static func isStreaming(_ portableID: String) -> Bool {
        guard let range = portableID.range(of: "://") else { return false }
        let scheme = portableID[..<range.lowerBound]
        return !scheme.isEmpty && scheme.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") }
    }

    /// `streaming://<服务>/<id>` → 服务名和 id;别的写法为 nil。纯函数,selftest 覆盖。
    public static func track(_ portableID: String) -> Track? {
        let prefix = "streaming://"
        guard portableID.hasPrefix(prefix) else { return nil }
        let parts = portableID.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return Track(service: String(parts[0]), id: String(parts[1]))
    }

    /// Apple Music 流媒体曲目的 Apple 目录曲目 id;不是 Apple Music、id 不是正整数为 nil。纯函数,selftest 覆盖。
    public static func appleMusicCatalogID(_ portableID: String) -> Int64? {
        guard let track = track(portableID), track.service == "apple_music",
              track.id.allSatisfy(\.isASCII), let id = Int64(track.id), id > 0 else { return nil }
        return id
    }

    /// `asset` 表里这首的一条。
    public struct Asset: Equatable, Sendable {
        public var title: String
        public var artist: String
        public var album: String
        /// 秒;库里没写为 nil。
        public var length: Double?
        /// 官方封面地址(只认 Apple Music 的 https mzstatic 图);没有为 nil。
        public var coverURL: URL?
        public init(title: String, artist: String, album: String, length: Double?, coverURL: URL?) {
            self.title = title
            self.artist = artist
            self.album = album
            self.length = length
            self.coverURL = coverURL
        }
    }

    /// `type_specific_data` 里的封面地址:只认 Apple Music 曲目、https、mzstatic.com 的主机,别家的 `cover_id` 不一定是地址。
    /// 纯函数,selftest 覆盖。
    public static func coverURL(typeSpecificData: String, portableID: String) -> URL? {
        guard appleMusicCatalogID(portableID) != nil, let data = typeSpecificData.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object["cover_id"] as? String, let url = URL(string: raw), url.scheme == "https",
              let host = url.host?.lowercased(), host == "mzstatic.com" || host.hasSuffix(".mzstatic.com") else { return nil }
        return url
    }

    static let assetQuery = """
        SELECT name, artist, album, length_ms, length_sec, type_specific_data FROM asset
        WHERE portable_id = ?1 ORDER BY id DESC LIMIT 1
        """

    /// 只读打开 `master.sqlite`,按 `portable_id` 查这首的一条。库打不开、表结构不同、查不到为 nil。会读盘,别在主线程调。
    public static func readAsset(portableID: String, databasePath: String) -> Asset? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(databasePath, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db = handle else {
            sqlite3_close(handle)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, assetQuery, -1, &statement, nil) == SQLITE_OK, let stmt = statement else {
            sqlite3_finalize(statement)
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(stmt, 1, portableID, -1, transient) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        func text(_ column: Int32) -> String {
            guard let c = sqlite3_column_text(stmt, column) else { return "" }
            return String(cString: c)
        }
        func positive(_ column: Int32) -> Int64? {
            guard sqlite3_column_type(stmt, column) != SQLITE_NULL else { return nil }
            let value = sqlite3_column_int64(stmt, column)
            return value > 0 ? value : nil
        }
        let length = positive(3).map { Double($0) / 1000 } ?? positive(4).map(Double.init)
        return Asset(title: text(0), artist: text(1), album: text(2), length: length,
                     coverURL: coverURL(typeSpecificData: text(5), portableID: portableID))
    }

    private struct Cache {
        var hits: [String: Asset] = [:]
        var missedAt: [String: Date] = [:]
    }

    private static let cache = OSAllocatedUnfairLock(initialState: Cache())

    /// 查不到的隔这么久才再查(库正被写、这首刚加进库)。
    static let missRetrySecs: TimeInterval = 10

    /// 这首流媒体曲目在 `asset` 里的一条:查到的按 `portable_id` 记下不再读库,查不到的 `missRetrySecs` 后再试。
    /// 不是流媒体曲目为 nil。会读盘,别在主线程调。
    public static func cachedAsset(portableID: String, databasePath: String = SeratoPlayerInfo.databasePath,
                                   now: Date = Date()) -> Asset? {
        guard isStreaming(portableID) else { return nil }
        let known = cache.withLock { c -> (hit: Asset?, skip: Bool) in
            if let hit = c.hits[portableID] { return (hit, true) }
            if let at = c.missedAt[portableID], now.timeIntervalSince(at) >= 0, now.timeIntervalSince(at) < missRetrySecs {
                return (nil, true)
            }
            return (nil, false)
        }
        if known.skip { return known.hit }
        let asset = readAsset(portableID: portableID, databasePath: databasePath)
        cache.withLock { c in
            if c.hits.count > 64 { c.hits.removeAll() }
            if c.missedAt.count > 64 { c.missedAt.removeAll() }
            if let asset {
                c.hits[portableID] = asset
                c.missedAt[portableID] = nil
            } else {
                c.missedAt[portableID] = now
            }
        }
        return asset
    }
}
