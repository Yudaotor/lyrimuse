import CryptoKit
import Foundation
import LyrimuseCoreBase

// 自定义歌词来源的脚本从网上取的那一段:用户粘贴的地址、检查更新用的地址怎么认,怎么下载,取到的新内容跟装着的那份
// 差在哪。规则见 14 章「自定义歌词来源」和 14 章决策 259;下载到的内容之后跟本机文件走同一条路(plugin-validate、确认面板)。

// MARK: - 地址

/// 脚本的下载地址:只认 https,不带账号密码。
public enum LyricPluginAddress {
    public enum Problem: Error, Equatable, Sendable {
        /// 不是 `https://` 开头(含没写协议的)。
        case notHTTPS
        /// 不是一个能用的地址:空的、带空白、没有主机、带账号密码。
        case malformed
    }

    public static func parse(_ text: String) -> Result<URL, Problem> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace),
              var components = URLComponents(string: trimmed) else { return .failure(.malformed) }
        guard components.scheme?.lowercased() == "https" else { return .failure(.notHTTPS) }
        guard let host = components.host, !host.isEmpty, components.user == nil, components.password == nil else {
            return .failure(.malformed)
        }
        components.scheme = "https"
        components.fragment = nil
        guard let url = components.url else { return .failure(.malformed) }
        return .success(url)
    }

    /// `http://127.0.0.1:<端口>/…` 这一种不加密的本机地址(主机只认这个字面量,必须带端口,不带账号密码)。只有调试时
    /// 才许(`LyricPluginFetcher.allowsLoopbackHTTP`),真机验证拿它连本机起的假服务器;别的写法返回 nil。
    public static func loopback(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace), var components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "http", components.host == "127.0.0.1", components.port != nil,
              components.user == nil, components.password == nil else { return nil }
        components.fragment = nil
        return components.url
    }

    /// 跳转之后还算不算同一个地方:仍是 https,主机(不分大小写)和端口都没变。
    public static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        guard a.scheme?.lowercased() == "https", b.scheme?.lowercased() == "https",
              let hostA = a.host?.lowercased(), let hostB = b.host?.lowercased(), !hostA.isEmpty else { return false }
        return hostA == hostB && (a.port ?? 443) == (b.port ?? 443)
    }
}

// MARK: - 下载

public enum LyricPluginFetchFailure: Error, Equatable, Sendable {
    case notHTTPS
    case malformed
    /// 跳到了别的主机(或不再是 https)。
    case redirectedElsewhere
    /// 超过 `LyricPluginFetcher.maxBytes`。
    case tooLarge
    /// 连不上、超时、证书不对、要求登录。
    case unreachable
    /// 应答不是 200。
    case status(Int)

    /// 审计日志里的写法,不带地址。
    var auditLabel: String {
        switch self {
        case .notHTTPS: return "not-https"
        case .malformed: return "malformed"
        case .redirectedElsewhere: return "redirected-elsewhere"
        case .tooLarge: return "too-large"
        case .unreachable: return "unreachable"
        case .status: return "bad-status"
        }
    }
}

/// 按地址取一份脚本。只发一个 GET:不带 Cookie、不带账号密码、不读不写系统的 Cookie 和凭据存储、不走缓存;
/// 跳转只跟同一主机同一端口的 https;应答必须是 200,正文不超过 `maxBytes`。地址和主机不进日志。
public struct LyricPluginFetcher: @unchecked Sendable {
    /// 跟引擎 pluginFileMaxBytes 同一个数。
    public static let maxBytes = 512 << 10

    public enum Purpose: String, Sendable {
        case add = "script-download"
        case update = "update-check"
        /// 自动检查更新发的那一个;请求本身跟 `update` 一样。
        case autoUpdate = "update-check-auto"
    }

    public var userAgent: String
    /// 多久没有数据算超时。
    public var idleTimeout: TimeInterval = 15
    /// 整个下载最多多久。
    public var totalTimeout: TimeInterval = 30
    /// 传输层;nil 用系统的。单测换成桩。
    public var protocolClasses: [AnyClass]?
    /// 调试用:另外许 `LyricPluginAddress.loopback` 认的那一种本机地址,跳转一律不跟。平时为 false,只认 https。
    public var allowsLoopbackHTTP = false

    public init(userAgent: String) { self.userAgent = userAgent }

    public static func userAgent(version: String) -> String { "Lyrimuse/" + version }

    public func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = idleTimeout
        config.timeoutIntervalForResource = totalTimeout
        if let protocolClasses { config.protocolClasses = protocolClasses }
        return config
    }

    public func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: idleTimeout)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        // 不写的话系统会带上这台 Mac 的语言偏好。
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        return request
    }

    public func fetch(_ address: String, purpose: Purpose = .add) async -> Result<Data, LyricPluginFetchFailure> {
        switch LyricPluginAddress.parse(address) {
        case .failure(.notHTTPS):
            guard allowsLoopbackHTTP, let url = LyricPluginAddress.loopback(address) else { return .failure(.notHTTPS) }
            return await fetch(url, purpose: purpose)
        case .failure(.malformed): return .failure(.malformed)
        case .success(let url): return await fetch(url, purpose: purpose)
        }
    }

    public func fetch(_ url: URL, purpose: Purpose = .add) async -> Result<Data, LyricPluginFetchFailure> {
        let loopback = allowsLoopbackHTTP && LyricPluginAddress.loopback(url.absoluteString) != nil
        guard loopback || LyricPluginAddress.sameOrigin(url, url) else { return .failure(.notHTTPS) }
        let delegate = LyricPluginFetchDelegate(origin: url, limit: Self.maxBytes)
        let session = URLSession(configuration: configuration(), delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request(for: url))
        let start = Date()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<Data, LyricPluginFetchFailure>, Never>) in
                delegate.begin(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        session.finishTasksAndInvalidate()
        var failure: LyricPluginFetchFailure?
        if case .failure(let f) = result { failure = f }
        NetworkAuditLog.record(service: LyricPluginSource.anonymousName, operation: purpose.rawValue, host: LyricPluginSource.anonymousName,
                               statusCode: delegate.statusCode, durationMs: Date().timeIntervalSince(start) * 1000,
                               error: failure.map { LyricPluginFetchAuditError(label: $0.auditLabel) })
        return result
    }
}

private struct LyricPluginFetchAuditError: LocalizedError {
    let label: String
    var errorDescription: String? { label }
}

/// 一次下载的会话代理。回调都在会话自己的串行队列上;`lock` 只护着跟调用方交接的那几样。
private final class LyricPluginFetchDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let origin: URL
    private let limit: Int
    private let lock = NSLock()
    private var body = Data()
    private var failure: LyricPluginFetchFailure?
    private var status: Int?
    private var continuation: CheckedContinuation<Result<Data, LyricPluginFetchFailure>, Never>?

    init(origin: URL, limit: Int) {
        self.origin = origin
        self.limit = limit
    }

    var statusCode: Int? {
        lock.lock(); defer { lock.unlock() }
        return status
    }

    func begin(_ continuation: CheckedContinuation<Result<Data, LyricPluginFetchFailure>, Never>) {
        lock.lock(); defer { lock.unlock() }
        self.continuation = continuation
    }

    private func fail(_ reason: LyricPluginFetchFailure, _ task: URLSessionTask) {
        lock.lock()
        if failure == nil { failure = reason }
        lock.unlock()
        task.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let target = request.url, LyricPluginAddress.sameOrigin(origin, target) else {
            fail(.redirectedElsewhere, task)
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // 证书照系统的规矩验;要账号密码、要客户端证书的一律不给。
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let code = (response as? HTTPURLResponse)?.statusCode
        lock.lock()
        status = code
        lock.unlock()
        guard code == 200 else {
            fail(.status(code ?? 0), dataTask)
            completionHandler(.cancel)
            return
        }
        guard response.expectedContentLength <= Int64(limit) else {
            fail(.tooLarge, dataTask)
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        body.append(data)
        let over = body.count > limit
        lock.unlock()
        if over { fail(.tooLarge, dataTask) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        let result: Result<Data, LyricPluginFetchFailure>
        if let failure {
            result = .failure(failure)
        } else if error != nil || status != 200 {
            result = .failure(.unreachable)
        } else {
            result = .success(body)
        }
        lock.unlock()
        pending?.resume(returning: result)
    }
}

// MARK: - 检查更新

public enum LyricPluginUpdate {
    /// 检查更新从哪取:清单的 `updateURL` 优先,没有就用安装来源地址;两样都没有返回 nil。
    public static func address(meta: LyricPluginMeta?) -> String? {
        for candidate in [meta?.updateURL, meta?.sourceURL] {
            if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        }
        return nil
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 取到的内容跟装着的是不是同一份。
    public static func isCurrent(_ data: Data, meta: LyricPluginMeta?) -> Bool {
        guard let installed = meta?.sha256.lowercased(), !installed.isEmpty else { return false }
        return installed == sha256(data)
    }

    public enum Outcome: Equatable, Sendable {
        case upToDate
        /// 新内容没过 plugin-validate。
        case invalid
        /// 新内容的清单 id 不是这个来源的。
        case differentSource
        /// 新内容的签名过不去:签名不对、换了公钥、去掉了公钥(`LyricPluginSigning`)。不能更新。
        case rejected(LyricPluginSigning.Reason)
        /// 可以更新;`diff` 不空时要重新勾选确认。
        case ready(LyricPluginUpdateDiff)
    }

    /// 新内容(`script`)的校验结果对着装着的那份怎么办。装着的那份记着公钥时,新内容必须是同一把钥签的。
    public static func outcome(installedID: String, meta: LyricPluginMeta?, validation: LyricPluginValidation, script: Data) -> Outcome {
        guard let manifest = validation.manifest else { return .invalid }
        guard manifest.id == installedID else { return validation.ok ? .differentSource : .invalid }
        if let reason = LyricPluginSigning.rejection(of: validation) { return .rejected(reason) }
        guard validation.ok else { return .invalid }
        if let installed = meta?.sha256.lowercased(), !installed.isEmpty, installed == validation.sha256?.lowercased() { return .upToDate }
        if case .rejected(let reason) = LyricPluginSigning.check(script: script, manifestKey: manifest.publicKey, pinnedKey: meta?.publicKey) {
            return .rejected(reason)
        }
        return .ready(LyricPluginUpdateDiff.between(installed: meta, manifest: manifest))
    }
}

/// 新清单比用户确认过的那份(meta.json)多要了什么。有一项不空,更新前就要重新勾选确认。
public struct LyricPluginUpdateDiff: Equatable, Sendable {
    /// 确认过的名单里没有的主机(清单里的原样写法;明文、本机或内网的也在这里)。
    public var addedHosts: [String] = []
    public var addedProvides: [String] = []
    /// 调高了的限额名。
    public var raisedLimits: [String] = []
    /// 确认的是只在播放和搜索时用,新清单要所有轮次。
    public var roundsWidened = false
    public var addedExternalIds: [String] = []
    /// 确认过的名单里没有的、别的歌词来源找到的曲目 ID 的键。
    public var addedPeerIds: [String] = []
    /// 确认过的设置项里没有的凭据项(清单里的声明)。新增 text 项不算:它不是权限。
    public var addedSecrets: [LyricPluginSettingDecl] = []
    /// 清单要一个文件夹,确认过的那一份不要。
    public var addedFolder = false

    public init() {}

    public var needsConsent: Bool {
        !addedHosts.isEmpty || !addedProvides.isEmpty || !raisedLimits.isEmpty || roundsWidened || !addedExternalIds.isEmpty
            || !addedPeerIds.isEmpty || !addedSecrets.isEmpty || addedFolder
    }

    public static let limitNames = ["maxResponseBytes", "maxRequestsPerCall", "fetchTop", "ratePerSec"]

    public static func between(installed: LyricPluginMeta?, manifest: LyricPluginManifest) -> LyricPluginUpdateDiff {
        var diff = LyricPluginUpdateDiff()
        let hosts = Set(installed?.hosts ?? [])
        diff.addedHosts = manifest.hosts.filter { !hosts.contains($0) }
        let provides = Set(installed?.provides ?? [])
        diff.addedProvides = manifest.provides.filter { !provides.contains($0) }
        let raisedOverDefault = Set(manifest.raisedLimits ?? [])
        diff.raisedLimits = limitNames.filter { name in
            guard let wanted = manifest.limits?[name]?.numberValue else { return false }
            // 确认过的那份没记这一项时,确认的就是默认值。
            guard let confirmed = installed?.limits?[name]?.numberValue else { return raisedOverDefault.contains(name) }
            return wanted > confirmed
        }
        diff.roundsWidened = installed?.rounds == "onDemand" && manifest.rounds != "onDemand"
        let ids = Set(installed?.externalIds ?? [])
        diff.addedExternalIds = (manifest.externalIds ?? []).filter { !ids.contains($0) }
        let peers = Set(installed?.peerIds ?? [])
        diff.addedPeerIds = (manifest.peerIds ?? []).filter { !peers.contains($0) }
        let secrets = Set((installed?.settings ?? []).filter(\.isSecret).map(\.name))
        diff.addedSecrets = (manifest.settings ?? []).filter { $0.isSecret && !secrets.contains($0.name) }
        diff.addedFolder = manifest.folder != nil && installed?.folder == nil
        return diff
    }
}

extension JSONValue {
    public var numberValue: Double? {
        switch self {
        case .int(let v): return Double(v)
        case .double(let v): return v
        default: return nil
        }
    }
}
