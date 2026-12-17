import Foundation

/// ListenBrainz 收听历史的关键事件逐行追加进日志目录里的一份小文件(`~/Library/Logs/Lyrimuse/lyrimuse-listenbrainz-history.log`):
/// 为什么从头建、建不建导出、导出建成 / 做完 / 失败、最后怎么建成的。系统清缓存删不到日志目录,App 重启也不轮转,事后对得上
/// 每一封「ListenBrainz User Data Export」邮件是哪一次建的。一行一件事:`<本地时刻> <事件> 键=值 …`,不写用户名、令牌。
/// 超过 `maxBytes` 时只留后面 `keepBytes`(从整行开始)。见 12 章决策 203。
public enum ListenBrainzHistoryEventLog {
    public static let fileName = "lyrimuse-listenbrainz-history.log"
    public static let maxBytes = 256 * 1024
    public static let keepBytes = 128 * 1024

    public static var url: URL { LogFiles.directory.appendingPathComponent(fileName) }

    private static let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.listenbrainz-history-log", qos: .utility)

    /// 拼一行(不带换行)。值里的空白换成 `_`,一行只占一行。
    public static func line(at date: Date, event: String, fields: [(String, String)], timeZone: TimeZone = .current) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = timeZone
        f.formatOptions = [.withInternetDateTime]
        var out = f.string(from: date) + " " + event
        for (k, v) in fields {
            let value = v.isEmpty ? "-" : v.split(whereSeparator: \.isWhitespace).joined(separator: "_")
            out += " " + k + "=" + value
        }
        return out
    }

    /// 文件超过 `maxBytes` 时要留下的那一截:最后 `keepBytes` 字节里第一个换行之后的部分。没超过时 nil。
    public static func trimmed(_ data: Data, maxBytes: Int = maxBytes, keepBytes: Int = keepBytes) -> Data? {
        guard data.count > maxBytes else { return nil }
        let tail = data.suffix(keepBytes)
        guard let newline = tail.firstIndex(of: 0x0A) else { return Data() }
        return Data(tail[tail.index(after: newline)...])
    }

    /// 同步追加一行(先按 `trimmed` 截短);调用方负责不在主线程上调。
    public static func appendNow(_ line: String, to url: URL) {
        FileIO.createDirectory(url.deletingLastPathComponent())
        if let size = FileIO.fileStat(url)?.size, size > maxBytes, let data = FileIO.read(url), let kept = trimmed(data) {
            FileIO.write(kept, to: url)
        }
        let bytes = Data((line + "\n").utf8)
        guard let handle = FileHandle(forWritingAtPath: url.path) else {
            FileIO.write(bytes, to: url)
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: bytes)
    }

    /// 记一件事:在后台串行队列上追加,按调用顺序落盘。
    public static func append(_ event: String, _ fields: [(String, String)] = [], at date: Date = Date()) {
        let text = line(at: date, event: event, fields: fields)
        let target = url
        queue.async { appendNow(text, to: target) }
    }
}
