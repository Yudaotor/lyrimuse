import Foundation
import LyrimuseCore

/// App 侧用哪把 Last.fm key。
///
/// - 内置 key:发版构建包里的 `lastfm-app.dat`(Core `LastfmBuiltinCredentials`);源码自编、fork 的构建没有,只走用户自己的 key。
///   内置 key 和 secret 只在内存里,不写进 config.json、不进钥匙串。
/// - 只读请求(统计、喜欢列表):`readKey`,规则同引擎(Core `LastfmKeyPolicy`),按引擎写的 lyrimuse-lastfm-keys.json 判谁在被拒。
/// - 写入(喜欢 / 取消喜欢):`writer`,用换 session 时那把(`lastfmScrobbleKeySource`)。
/// 见 12 章决策 104。
enum LastfmAppKeys {
    static let builtinSource = "builtin"

    static let builtin: LastfmBuiltinCredentials.Pair? = {
        guard let url = Bundle.main.url(forResource: LastfmBuiltinCredentials.resourceName,
                                        withExtension: LastfmBuiltinCredentials.resourceExtension),
              let data = FileIO.read(url) else { return nil }
        return LastfmBuiltinCredentials.decode(data)
    }()

    /// 内置 key 所属的 Last.fm 账号:文件里写了用它,没写用 Core 的常量。查 Pro 状态用。
    static var builtinAccount: String { builtin?.account ?? LastfmBuiltinCredentials.defaultAccount }

    static let fileURL = LyrimusePaths.configFile("lyrimuse-lastfm-keys.json")

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedMTime: Date?
    nonisolated(unsafe) private static var cached: [String: LastfmKeyHealth] = [:]

    /// 引擎写的结论;按 mtime 缓存。由 `LastfmMirrorStatusWatcher` 在后台读,别处读 `health`。
    static func reload() -> [String: LastfmKeyHealth] {
        let mtime = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
        lock.lock()
        let unchanged = mtime == cachedMTime
        let current = cached
        lock.unlock()
        if unchanged { return current }
        let decoded = mtime == nil ? [:] : (FileIO.decodeJSON([String: LastfmKeyHealth].self, from: fileURL) ?? [:])
        lock.lock()
        cachedMTime = mtime
        cached = decoded
        lock.unlock()
        return decoded
    }

    /// 上一次后台读到的结论,任何线程都能读。
    static var health: [String: LastfmKeyHealth] {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    static func readKey(own: String) -> String {
        LastfmKeyPolicy.readKey(own: own, builtin: builtin?.key, health: health, now: Date())
    }

    /// 写入签名用的 key 和 secret。session 是内置 key 换的而这次构建没有内置 key,返回 nil。
    static func writer(source: String, ownKey: String, ownSecret: String) -> LastfmBuiltinCredentials.Pair? {
        if source == builtinSource { return builtin }
        guard !ownKey.isEmpty, !ownSecret.isEmpty else { return nil }
        return .init(key: ownKey, secret: ownSecret)
    }

    /// 用户自己的 key 被拒时,只读请求有没有内置的可换:构建里有内置 key、它没在被拒。
    static var builtinUsable: Bool {
        guard let b = builtin else { return false }
        return !LastfmKeyPolicy.benched(b.key, role: LastfmKeyPolicy.builtinRole, health: health, now: Date())
    }

    /// 不签名、不带账号地问一次 Last.fm 收不收内置 key(`chart.getTopArtists`,只要一条)。true = 被拒,
    /// false = 收,nil = 没问成(网络错误、构建里没有内置 key、应答认不出)。
    static func probeBuiltin() async -> Bool? {
        guard let b = builtin else { return nil }
        var comps = URLComponents(string: "https://ws.audioscrobbler.com/2.0/")!
        comps.queryItems = [
            URLQueryItem(name: "method", value: "chart.gettopartists"),
            URLQueryItem(name: "limit", value: "1"),
            URLQueryItem(name: "api_key", value: b.key),
            URLQueryItem(name: "format", value: "json"),
        ]
        guard let url = comps.url, let (data, status) = try? await LastfmAuthFlow.auditedGet(url, operation: "chart.gettopartists") else {
            return nil
        }
        let (cls, code, _) = LastfmErrorClassifier.classify(httpStatus: status, body: data)
        if cls == .keyRejected { return true }
        if (200..<300).contains(status), code == 0 { return false }
        return nil
    }

    enum BuiltinProAnswer: Equatable {
        case rejected
        case accepted(pro: Bool)
    }

    /// 不签名问一次内置 key 所属账号的 `user.getInfo`:内置 key 被拒,或收下并带回账号有没有订阅 Pro(`subscriber`)。
    /// nil = 没问成(网络错误、构建里没有内置 key、应答里没有 `subscriber`)。
    static func checkBuiltinPro() async -> BuiltinProAnswer? {
        guard let b = builtin else { return nil }
        var comps = URLComponents(string: "https://ws.audioscrobbler.com/2.0/")!
        comps.queryItems = [
            URLQueryItem(name: "method", value: "user.getinfo"),
            URLQueryItem(name: "user", value: builtinAccount),
            URLQueryItem(name: "api_key", value: b.key),
            URLQueryItem(name: "format", value: "json"),
        ]
        guard let url = comps.url, let (data, status) = try? await LastfmAuthFlow.auditedGet(url, operation: "user.getinfo") else {
            return nil
        }
        if LastfmErrorClassifier.classify(httpStatus: status, body: data).0 == .keyRejected { return .rejected }
        guard (200..<300).contains(status), let pro = LastfmAccountPro.subscriber(fromUserInfo: data) else { return nil }
        return .accepted(pro: pro)
    }

    /// 不签名问一次已连接账号的 `user.getInfo`,带回它有没有订阅 Pro。先用只读请求那把(`readKey`,个人 key 没被拒就是它),
    /// 被拒再用能用的内置 key 问一次。nil = 没问成(网络错误、两把都被拒、应答里没有 `subscriber`)。
    static func checkAccountPro(account: String, ownKey: String) async -> Bool? {
        var keys = [readKey(own: ownKey)]
        if let b = builtin?.key, !keys.contains(b), builtinUsable { keys.append(b) }
        for key in keys where !key.isEmpty {
            var comps = URLComponents(string: "https://ws.audioscrobbler.com/2.0/")!
            comps.queryItems = [
                URLQueryItem(name: "method", value: "user.getinfo"),
                URLQueryItem(name: "user", value: account),
                URLQueryItem(name: "api_key", value: key),
                URLQueryItem(name: "format", value: "json"),
            ]
            guard let url = comps.url, let (data, status) = try? await LastfmAuthFlow.auditedGet(url, operation: "user.getinfo") else {
                return nil
            }
            if LastfmErrorClassifier.classify(httpStatus: status, body: data).0 == .keyRejected { continue }
            guard (200..<300).contains(status) else { return nil }
            return LastfmAccountPro.subscriber(fromUserInfo: data)
        }
        return nil
    }
}
