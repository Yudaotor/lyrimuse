import CryptoKit
import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 哪些封面地址是自定义歌词来源交的。读缓存条目(封面来源)、判决候选、搜索候选时按它们的来源名记下;取图的地方先问这里,
/// 是的话交给 `PluginCoverFetch` 请引擎代取,App 自己不连这个地址。同一个地址先记的算数。见 09 章决策 501。
public final class PluginCoverOrigins: @unchecked Sendable {
    public static let shared = PluginCoverOrigins()
    public static let sourcePrefix = "plugin:"
    /// 最多记多少个地址。满了不再记新的。
    static let capacity = 20_000

    private let lock = NSLock()
    private var origins: [String: String] = [:]

    public init() {}

    /// raw 是 source 交的封面地址时记下;source 不是自定义歌词来源、地址空着或解不开时什么都不做。
    public func note(_ raw: String?, source: String?) {
        guard let source, source.hasPrefix(Self.sourcePrefix), let raw, !raw.isEmpty,
              let url = URL(string: raw) else { return }
        let key = url.absoluteString
        lock.lock()
        defer { lock.unlock() }
        if origins[key] == nil, origins.count < Self.capacity { origins[key] = source }
    }

    /// url 是哪个自定义歌词来源交的;不是为 nil。
    public func source(for url: URL) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return origins[url.absoluteString]
    }
}

/// 请引擎经交这张封面的那个来源的出口取图(主机名单、重定向每一跳、冷却、额度跟引擎自己取它时一样),App 只读引擎写下的文件。
/// 封面目录下这个来源的子目录(`<插件 id>/`)里已有 `<键>.img` 就直接读;没有就在请求目录里投 `<键>.json`
/// (`{"url","source"}`),等引擎在那个子目录里写出 `<键>.img` 或没取到的记号 `<键>.miss`。键是地址的 SHA-256 前 32 位
/// 十六进制。目录名、文件名、键与引擎 plugincoverapp.go 逐字一致。
public enum PluginCoverFetch {
    public static let requestDirectoryName = "lyrimuse-plugin-cover-requests"
    public static let coverDirectoryName = "lyrimuse-plugin-covers"
    /// 最多等引擎多久。引擎取一张最多 4 秒,同时最多取 4 张,一屏候选一起来时后面的要排队。
    public static let defaultTimeout: TimeInterval = 15

    public static func key(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(32))
    }

    /// 请求文件的内容。纯函数,selftest 覆盖(引擎侧 processPluginCoverRequests 是它的读方)。
    public static func requestBody(url: URL, source: String) -> Data {
        SafeSerialization.jsonData(["url": url.absoluteString, "source": source], options: [.sortedKeys]) ?? Data()
    }

    /// 来源 source 的图放在 covers 下哪个子目录;不是合规的插件来源名时为 nil。
    public static func sourceDirectory(_ source: String, in covers: URL) -> URL? {
        guard source.hasPrefix(PluginCoverOrigins.sourcePrefix) else { return nil }
        let id = String(source.dropFirst(PluginCoverOrigins.sourcePrefix.count))
        guard LyricPluginSource.isValidID(id) else { return nil }
        return covers.appendingPathComponent(id, isDirectory: true)
    }

    /// 一次取图的结果:`image` 有图;`missing` 引擎写了没取到的记号;`unanswered` 来源名不合规、投不出请求、
    /// 等满 timeout 或被取消。
    public enum Answer: Equatable, Sendable {
        case image(Data)
        case missing
        case unanswered
    }

    /// 这张封面的字节;来源名不合规、引擎没取到、没在跑、等满 timeout 都是 nil。不发任何网络请求。
    public static func data(for url: URL, source: String,
                            requests: URL = LyrimusePaths.configFile(requestDirectoryName),
                            covers: URL = LyrimusePaths.configFile(coverDirectoryName),
                            timeout: TimeInterval = defaultTimeout, poll: TimeInterval = 0.1) async -> Data? {
        guard case .image(let data) = await answer(for: url, source: source, requests: requests, covers: covers,
                                                   timeout: timeout, poll: poll) else { return nil }
        return data
    }

    /// 同 `data(for:)`,另外交出没有图的原因。
    public static func answer(for url: URL, source: String,
                              requests: URL = LyrimusePaths.configFile(requestDirectoryName),
                              covers: URL = LyrimusePaths.configFile(coverDirectoryName),
                              timeout: TimeInterval = defaultTimeout, poll: TimeInterval = 0.1) async -> Answer {
        guard let folder = sourceDirectory(source, in: covers) else { return .unanswered }
        let key = key(for: url)
        let image = folder.appendingPathComponent(key + ".img")
        let miss = folder.appendingPathComponent(key + ".miss")
        if let data = FileIO.read(image) { return .image(data) }
        FileIO.remove(miss)
        guard post(requestBody(url: url, source: source), to: requests.appendingPathComponent(key + ".json")) else { return .unanswered }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !Task.isCancelled {
            if let data = FileIO.read(image) { return .image(data) }
            if FileManager.default.fileExists(atPath: miss.path) { return .missing }
            try? await Task.sleep(nanoseconds: UInt64(poll * 1_000_000_000))
        }
        return .unanswered
    }

    /// 先写到同目录的临时名、再改名到位:引擎只认 `.json` 结尾的,不会读到写了一半的请求。
    private static func post(_ body: Data, to path: URL) -> Bool {
        let dir = path.deletingLastPathComponent()
        guard FileIO.createDirectory(dir) else { return false }
        let temp = dir.appendingPathComponent(path.lastPathComponent + ".tmp-" + UUID().uuidString)
        guard FileIO.write(body, to: temp, options: []) else { return false }
        guard rename(temp.path, path.path) == 0 else {
            FileIO.remove(temp)
            return false
        }
        return true
    }
}
