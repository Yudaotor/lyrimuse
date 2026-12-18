import Foundation
import LyrimuseCore

/// App 侧用哪把 Last.fm key。
///
/// - 内置 key:发版构建包里的 `lastfm-app.dat`(Core `LastfmBuiltinCredentials`);源码自编、fork 的构建没有,只走用户自己的 key。
///   内置 key 和 secret 只在内存里,不写进 config.json、不进钥匙串。
/// - 只读请求(统计、喜欢列表):`readKey`(Core `LastfmKeyPolicy.readKey`),按引擎写的 lyrimuse-lastfm-keys.json 判谁在被拒,
///   再叠上这边自己的统计请求刚撞上的个人 key 被拒(`noteOwnReadRejected`,只在进程里、`LastfmKeyPolicy.recheck` 内有效)。
///   那份文件只记只读请求的结论:统计类接口要 key 的所有者订 Pro,scrobble 那组方法免 Pro,两条线分开看。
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
    /// 这边的只读请求撞上个人 key 被拒的那一次(key 的指纹、时刻)。结论文件只有引擎写,引擎没发只读请求时它不知道。
    nonisolated(unsafe) private static var ownRejectedHere: (fp: String, at: Date)?

    /// 引擎写的结论;按 mtime 缓存。由 `LastfmMirrorStatusWatcher` 在后台读,别处读 `health`。
    static func reload() -> [String: LastfmKeyHealth] {
        let mtime = FileIO.modificationDate(fileURL)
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
        LastfmKeyPolicy.readKey(own: own, builtin: builtin?.key, health: readHealth(own: own, now: Date()))
    }

    /// 结论文件叠上这边撞上的那一次(`LastfmKeyPolicy.overlayOwnRejection`)。
    static func readHealth(own: String, now: Date) -> [String: LastfmKeyHealth] {
        lock.lock()
        let h = cached
        let here = ownRejectedHere
        lock.unlock()
        return LastfmKeyPolicy.overlayOwnRejection(h, own: own, rejectedAt: here, now: now)
    }

    /// 这边的只读请求用个人 key 被拒了:`LastfmKeyPolicy.recheck` 内 `readKey` 改用内置的(内置的没被拒时)。不写结论文件。
    static func noteOwnReadRejected(_ key: String, now: Date = Date()) {
        guard !key.isEmpty, key != builtin?.key else { return }
        lock.lock()
        ownRejectedHere = (LastfmKeyPolicy.fingerprint(key), now)
        lock.unlock()
    }

    /// 能换的内置 key:构建里有、结论里它的只读请求没被拒。nil = 没有可换的。
    static var builtinReadFallback: String? {
        guard let b = builtin?.key else { return nil }
        return LastfmKeyPolicy.readRejected(b, role: LastfmKeyPolicy.builtinRole, health: health) ? nil : b
    }

    /// 写入签名用的 key 和 secret。session 是内置 key 换的而这次构建没有内置 key,返回 nil。
    static func writer(source: String, ownKey: String, ownSecret: String) -> LastfmBuiltinCredentials.Pair? {
        if source == builtinSource { return builtin }
        guard !ownKey.isEmpty, !ownSecret.isEmpty else { return nil }
        return .init(key: ownKey, secret: ownSecret)
    }

    /// 用户自己的 key 的只读请求被拒时,有没有内置的可换:同 `builtinReadFallback`,只看结论、不到点复探,见 12 章决策 117。
    static var builtinUsable: Bool { builtinReadFallback != nil }

    enum BuiltinProAnswer: Equatable {
        case rejected
        case accepted(pro: Bool)
    }

    /// 不签名问一次内置 key 所属账号的 `user.getInfo`:被拒(统计类接口要 key 的所有者订 Pro,被拒即未开通),或收下并带回
    /// 账号有没有订阅 Pro(`subscriber`)。nil = 没问成(网络错误、构建里没有内置 key、应答里没有 `subscriber`)。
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

    enum BuiltinProTermAnswer {
        case published(LastfmBuiltinProTerm.Term)
        /// 文件不在(404)或格式不对。
        case absent
    }

    /// 读一次镜像上的内置 key Pro 到期日文件(`LastfmBuiltinProTerm.url`):普通 GET,不带 cookie、账号或安装 ID,不用本地 URL 缓存。
    /// nil = 没读成(网络错误、404 以外的错误状态,含镜像边缘拦截的 403)。
    static func fetchBuiltinProTerm() async -> BuiltinProTermAnswer? {
        let url = LastfmBuiltinProTerm.url
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        let start = Date()
        do {
            let (data, resp) = try await URLSession.shared.data(for: request)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            NetworkAuditLog.record(service: "lastfm", operation: "builtin-pro-term", host: url.host ?? "",
                                   statusCode: status, durationMs: Date().timeIntervalSince(start) * 1000, error: nil)
            if status == 404 { return .absent }
            guard (200..<300).contains(status) else { return nil }
            return LastfmBuiltinProTerm.parse(data, fetchedAt: Date()).map { .published($0) } ?? .absent
        } catch {
            NetworkAuditLog.record(service: "lastfm", operation: "builtin-pro-term", host: url.host ?? "",
                                   statusCode: nil, durationMs: Date().timeIntervalSince(start) * 1000, error: error)
            return nil
        }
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
