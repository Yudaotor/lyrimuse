import Foundation
import os

/// 引擎按 ISRC 问 MusicBrainz 的结论(缓存目录 `lyrimuse-mb-recordings.json`,写法见 lyrimuse-engine/songentitymb.go):
/// 号 → 唯一命中的那条录音。App 只读,收听行点开去哪(`ListenBrainzStats.recordingPageURL`)用。文件改了才重读。
public enum MusicBrainzISRCRecordings {
    public static let fileName = "lyrimuse-mb-recordings.json"
    static let fileVersion = 1

    /// 一个号的结论。`recording` 只在 MusicBrainz 上这个号正好一条录音时有。
    public struct Record: Equatable, Sendable {
        public let recording: String?
        public let recordings: Int
    }

    /// 解补扫文件;不是这个形状、版本对不上时空表。号统一成大写。纯函数,selftest 覆盖。
    public static func parse(_ data: Data) -> [String: Record] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["version"] as? NSNumber)?.intValue == fileVersion,
              let isrcs = object["isrcs"] as? [String: Any] else { return [:] }
        var out: [String: Record] = [:]
        out.reserveCapacity(isrcs.count)
        for (code, raw) in isrcs {
            guard let r = raw as? [String: Any] else { continue }
            let rec = (r["recording"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            out[code.uppercased()] = Record(recording: rec, recordings: (r["recordings"] as? NSNumber)?.intValue ?? 0)
        }
        return out
    }

    private struct Memo {
        var path = ""
        var mtime: Date?
        var size = -1
        var table: [String: Record] = [:]
    }
    private static let memo = OSAllocatedUnfairLock(initialState: Memo())

    /// 这个号唯一命中的录音 MBID;没问过、一号多录音、文件不在时 nil。
    public static func recording(forISRC code: String?, file: URL = LyrimusePaths.cacheFile(fileName)) -> String? {
        guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !code.isEmpty,
              let attrs = try? FileManager.default.attributesOfItem(atPath: file.path) else { return nil }
        let mtime = attrs[.modificationDate] as? Date
        let size = (attrs[.size] as? NSNumber)?.intValue ?? -1
        return memo.withLock { (m: inout Memo) -> String? in
            if m.path != file.path || m.mtime != mtime || m.size != size {
                m = Memo(path: file.path, mtime: mtime, size: size,
                         table: FileIO.read(file).map(parse) ?? [:])
            }
            return m.table[code]?.recording
        }
    }
}
