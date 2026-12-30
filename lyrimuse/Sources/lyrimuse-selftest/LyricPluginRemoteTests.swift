import Foundation
import LyrimuseCore

// 自定义歌词来源从网上取脚本的那一段(14 章「自定义歌词来源」):地址怎么认、下载的几条规矩(桩传输层,不连真实网络)、
// 取到的新内容跟装着的那份差在哪、换目录时旧的一份怎么保住,以及 App 里几处接线的源码契约。

private typealias Outcome = LyricPluginUpdate.Outcome
private typealias Problem = LyricPluginAddress.Problem

@MainActor
func runLyricPluginRemoteTests() {
    lyricPluginAddressParsing()
    lyricPluginFetchRules()
    lyricPluginUpdateSourceAndOutcome()
    lyricPluginUpdateDiff()
    lyricPluginInstallKeepsOldCopy()
    lyricPluginDownloadedScriptPassesEngine()
    lyricPluginRemoteWiring()
    lyricPluginAddressesRedacted()
}

private let remoteRepoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

private func remoteRepoText(_ path: String) -> String {
    (try? String(contentsOfFile: remoteRepoRoot.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
}

// MARK: - 地址

private func lyricPluginAddressParsing() {
    func parsed(_ text: String) -> String { (try? LyricPluginAddress.parse(text).get().absoluteString) ?? "" }
    func problem(_ text: String) -> Problem? {
        if case .failure(let p) = LyricPluginAddress.parse(text) { return p }
        return nil
    }
    expectEqual(parsed("https://example.com/source.js"), "https://example.com/source.js", "地址: https 地址原样收下")
    expectEqual(parsed("  HTTPS://Example.com:8443/a/b.js?v=2#top \n"), "https://Example.com:8443/a/b.js?v=2", "地址: 去掉两头空白和片段,协议写成小写")
    for text in ["http://example.com/source.js", "example.com/source.js", "ftp://example.com/source.js", "file:///tmp/source.js",
                 "localhost:8080/source.js", "http://localhost:8080/source.js", "http://192.168.1.20/source.js"] {
        expectEqual(problem(text), .notHTTPS, "地址: 不是 https 的不认(\(text))")
    }
    for text in ["", "   ", "https://", "https:///source.js", "https://user:pw@example.com/source.js", "https://user@example.com/source.js",
                 "https://example.com/a b.js"] {
        expectEqual(problem(text), .malformed, "地址: 没有主机、带账号密码、带空白的不认(\(text))")
    }

    func same(_ a: String, _ b: String) -> Bool { LyricPluginAddress.sameOrigin(URL(string: a)!, URL(string: b)!) }
    expectEqual(same("https://example.com/a.js", "https://EXAMPLE.com/v2/a.js"), true, "跳转: 同主机换路径算同一处")
    expectEqual(same("https://example.com/a.js", "https://example.com:443/a.js"), true, "跳转: 不写端口等于 443")
    expectEqual(same("https://example.com/a.js", "https://cdn.example.com/a.js"), false, "跳转: 子域是别的主机")
    expectEqual(same("https://example.com/a.js", "https://example.org/a.js"), false, "跳转: 别的主机")
    expectEqual(same("https://example.com/a.js", "http://example.com/a.js"), false, "跳转: 降成 http 不算")
    expectEqual(same("https://example.com/a.js", "https://example.com:8443/a.js"), false, "跳转: 换了端口不算")
}

// MARK: - 下载(桩传输层)

private enum RemoteReply {
    case body(Int, Data, [String: String])
    case redirect(String)
    case error(URLError.Code)
    /// 30 秒后才答 200。
    case hang
}

private final class RemoteStub: @unchecked Sendable {
    static let shared = RemoteStub()
    private let lock = NSLock()
    private var replies: [String: RemoteReply] = [:]
    private var seen: [URLRequest] = []

    func reset(_ replies: [String: RemoteReply]) {
        lock.lock(); defer { lock.unlock() }
        self.replies = replies
        seen = []
    }

    func handle(_ request: URLRequest) -> RemoteReply {
        lock.lock(); defer { lock.unlock() }
        seen.append(request)
        return replies[request.url?.absoluteString ?? ""] ?? .error(.cannotFindHost)
    }

    var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return seen
    }
}

private final class RemoteStubProtocol: URLProtocol, @unchecked Sendable {
    /// 只在 startLoading 那条线程上读写。
    private var stopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        switch RemoteStub.shared.handle(request) {
        case .body(let status, let data, let headers):
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let target):
            guard let to = URL(string: target),
                  let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target]) else { return }
            var next = request
            next.url = to
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        case .error(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .hang:
            answerLate(url)
        }
    }

    override func stopLoading() { stopped = true }

    /// 回调要回到 startLoading 那条线程上发;会话先超时的话 stopLoading 已经调过,不再答。
    private func answerLate(_ url: URL) {
        let loop = RemoteRunLoop(CFRunLoopGetCurrent())
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { [self] in
            CFRunLoopPerformBlock(loop.value, CFRunLoopMode.defaultMode.rawValue) { [self] in
                guard !stopped, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:]) else { return }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data("late".utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            CFRunLoopWakeUp(loop.value)
        }
    }
}

private struct RemoteRunLoop: @unchecked Sendable {
    let value: CFRunLoop
    init(_ value: CFRunLoop) { self.value = value }
}

private final class RemoteBox<T>: @unchecked Sendable { var value: T? }

/// 在这条线程上等一段异步代码跑完。
private func remoteBlocking<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
    let box = RemoteBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        box.value = await work()
        done.signal()
    }
    done.wait()
    return box.value!
}

private func lyricPluginFetchRules() {
    var configured = LyricPluginFetcher(userAgent: LyricPluginFetcher.userAgent(version: "9.8.7"))
    configured.protocolClasses = [RemoteStubProtocol.self]
    let fetcher = configured
    let stub = RemoteStub.shared
    let script = Data("/* @lyrimuse-plugin {} */".utf8)
    func fetch(_ address: String, with fetcher: LyricPluginFetcher) -> Result<Data, LyricPluginFetchFailure> {
        remoteBlocking { await fetcher.fetch(address) }
    }
    func failure(_ address: String) -> LyricPluginFetchFailure? {
        if case .failure(let f) = fetch(address, with: fetcher) { return f }
        return nil
    }
    func hosts() -> [String] { stub.requests.compactMap { $0.url?.host } }

    expectEqual(LyricPluginFetcher.maxBytes, 512 << 10, "下载: 上限 512 KB")
    expectEqual(sourceHas(remoteRepoText("lyrimuse-engine/pluginmanifest.go"), "pluginFileMaxBytes = 512 << 10"), true,
                "下载: 上限跟引擎认的脚本大小上限同一个数")

    // 能取到:只发一个 GET,带约定的 User-Agent,不带 Cookie 和这台机器的语言偏好。
    stub.reset(["https://example.com/source.js": .body(200, script, [:])])
    expectEqual(try? fetch("https://example.com/source.js", with: fetcher).get(), script, "下载: 200 的正文原样交回")
    let sent = stub.requests.first
    expectEqual(stub.requests.count, 1, "下载: 只发一个请求")
    expectEqual(sent?.httpMethod, "GET", "下载: 用 GET")
    expectEqual(sent?.value(forHTTPHeaderField: "User-Agent"), "Lyrimuse/9.8.7", "下载: User-Agent 是 Lyrimuse/<版本>")
    expectEqual(sent?.value(forHTTPHeaderField: "Cookie"), nil, "下载: 不带 Cookie")
    expectEqual(sent?.value(forHTTPHeaderField: "Authorization"), nil, "下载: 不带账号信息")
    expectEqual(sent?.value(forHTTPHeaderField: "Accept-Language"), "*", "下载: 不带这台机器的语言偏好")
    expectEqual(sent?.httpShouldHandleCookies, false, "下载: 请求不读写 Cookie")
    expectEqual(Set(sent?.allHTTPHeaderFields?.keys.map { $0.lowercased() } ?? []), ["user-agent", "accept", "accept-language"],
                "下载: 请求头只有这三项")
    let config = fetcher.configuration()
    expectEqual(config.httpCookieStorage == nil, true, "下载: 会话没有 Cookie 存储")
    expectEqual(config.httpShouldSetCookies, false, "下载: 会话不发 Cookie")
    expectEqual(config.httpCookieAcceptPolicy, .never, "下载: 会话不收 Cookie")
    expectEqual(config.urlCredentialStorage == nil, true, "下载: 会话不用系统存的账号密码")
    expectEqual(config.urlCache == nil, true, "下载: 不走缓存")

    // 不是 https:一个请求都不发。
    stub.reset(["http://example.com/source.js": .body(200, script, [:])])
    expectEqual(failure("http://example.com/source.js"), .notHTTPS, "下载: http 地址不取")
    expectEqual(failure("example.com/source.js"), .notHTTPS, "下载: 没写协议的不取")
    expectEqual(failure("https://user:pw@example.com/source.js"), .malformed, "下载: 带账号密码的地址不取")
    expectEqual(stub.requests.count, 0, "下载: 地址不合规时没有发请求")
    expectEqual(remoteBlocking { await fetcher.fetch(URL(string: "http://example.com/source.js")!) }, .failure(.notHTTPS),
                "下载: 直接给 http 的 URL 也不取")
    expectEqual(stub.requests.count, 0, "下载: 直接给 http 的 URL 没有发请求")

    // 大小上限:正好 512 KB 收下,多一个字节不收;对方先报了超限的长度时不等正文。
    let limit = LyricPluginFetcher.maxBytes
    stub.reset(["https://example.com/full.js": .body(200, Data(count: limit), [:]),
                "https://example.com/over.js": .body(200, Data(count: limit + 1), [:]),
                "https://example.com/declared.js": .body(200, Data(count: 16), ["Content-Length": String(limit + 1)])])
    expectEqual((try? fetch("https://example.com/full.js", with: fetcher).get())?.count, limit, "下载: 正好 512 KB 收下")
    expectEqual(failure("https://example.com/over.js"), .tooLarge, "下载: 超过 512 KB 不收")
    expectEqual(failure("https://example.com/declared.js"), .tooLarge, "下载: 应答头报的长度超限不收")

    // 跳转:同主机跟,别的主机、降成 http、换端口都不跟,也不向跳转目标发请求。
    stub.reset(["https://example.com/latest.js": .redirect("https://example.com/v2/source.js"),
                "https://example.com/v2/source.js": .body(200, script, [:]),
                "https://example.com/away.js": .redirect("https://other.example.org/source.js"),
                "https://other.example.org/source.js": .body(200, script, [:]),
                "https://example.com/plain.js": .redirect("http://example.com/source.js"),
                "http://example.com/source.js": .body(200, script, [:]),
                "https://example.com/port.js": .redirect("https://example.com:8443/source.js"),
                "https://example.com:8443/source.js": .body(200, script, [:])])
    expectEqual(try? fetch("https://example.com/latest.js", with: fetcher).get(), script, "下载: 同主机的跳转跟过去")
    expectEqual(stub.requests.compactMap { $0.url?.path }, ["/latest.js", "/v2/source.js"], "下载: 跳转后只多问了那一个地址")
    expectEqual(failure("https://example.com/away.js"), .redirectedElsewhere, "下载: 跳到别的主机不跟")
    expectEqual(hosts().contains("other.example.org"), false, "下载: 没有向别的主机发请求")
    expectEqual(failure("https://example.com/plain.js"), .redirectedElsewhere, "下载: 跳成 http 不跟")
    expectEqual(stub.requests.contains { $0.url?.scheme == "http" }, false, "下载: 没有发出 http 请求")
    expectEqual(failure("https://example.com/port.js"), .redirectedElsewhere, "下载: 跳到别的端口不跟")
    expectEqual(stub.requests.contains { $0.url?.port == 8443 }, false, "下载: 没有向别的端口发请求")

    // 下不到:状态码不是 200、连不上、一直不应答。
    stub.reset(["https://example.com/missing.js": .body(404, Data("not found".utf8), [:]),
                "https://example.com/empty.js": .body(204, Data(), [:]),
                "https://example.com/down.js": .error(.cannotConnectToHost),
                "https://example.com/slow.js": .hang])
    expectEqual(failure("https://example.com/missing.js"), .status(404), "下载: 404 不收")
    expectEqual(failure("https://example.com/empty.js"), .status(204), "下载: 只认 200")
    expectEqual(failure("https://example.com/down.js"), .unreachable, "下载: 连不上")
    expectEqual(failure("https://nowhere.example.com/source.js"), .unreachable, "下载: 找不到主机")
    var hurried = fetcher
    hurried.idleTimeout = 0.1
    hurried.totalTimeout = 0.2
    // slow.js 30 秒后才答 200:没按 0.1 / 0.2 秒的超时放弃就会收下它。
    let slow = fetch("https://example.com/slow.js", with: hurried)
    expectEqual(slow, .failure(.unreachable), "下载: 一直不应答按超时算下不到,到点就返回")

    // 自动检查更新发的请求跟手动检查的是同一个:方法、地址、请求头逐项相同,只有审计日志里的用途不同。
    stub.reset(["https://example.com/source.js": .body(200, script, [:])])
    _ = remoteBlocking { await fetcher.fetch("https://example.com/source.js", purpose: .update) }
    _ = remoteBlocking { await fetcher.fetch("https://example.com/source.js", purpose: .autoUpdate) }
    let pair = stub.requests
    expectEqual(pair.count, 2, "自动检查: 一次检查只发一个请求")
    expectEqual(pair.first?.allHTTPHeaderFields, pair.last?.allHTTPHeaderFields, "自动检查: 请求头跟手动检查逐项相同")
    expectEqual(pair.last?.httpMethod, "GET", "自动检查: 用 GET")
    expectEqual(pair.last?.httpShouldHandleCookies, false, "自动检查: 不读写 Cookie")
    expectEqual(Set(pair.last?.allHTTPHeaderFields?.keys.map { $0.lowercased() } ?? []), ["user-agent", "accept", "accept-language"],
                "自动检查: 请求头只有这三项")
    expectEqual(LyricPluginFetcher.Purpose.autoUpdate.rawValue, "update-check-auto", "自动检查: 审计日志里单记一种用途")

    // 调试用的本机地址:平时不认;打开之后只认 127.0.0.1 带端口的 http,别的照旧只认 https,跳转一律不跟。
    func loopback(_ text: String) -> String? { LyricPluginAddress.loopback(text)?.absoluteString }
    expectEqual(loopback("http://127.0.0.1:8765/source.js"), "http://127.0.0.1:8765/source.js", "本机地址: 127.0.0.1 带端口的 http")
    for text in ["http://127.0.0.1/source.js", "http://localhost:8765/source.js", "http://127.0.0.2:8765/source.js", "http://192.168.1.20:8765/source.js",
                 "http://example.com:8765/source.js", "https://127.0.0.1:8765/source.js", "http://user@127.0.0.1:8765/source.js",
                 "http://user:pw@127.0.0.1:8765/source.js", "http://127.0.0.1.example.com:8765/source.js", "http://[::1]:8765/source.js",
                 "http://127.0.0.1:8765/a b.js", "127.0.0.1:8765/source.js", ""] {
        expectEqual(loopback(text), nil, "本机地址: 别的写法不认(\(text))")
    }
    stub.reset(["http://127.0.0.1:8765/source.js": .body(200, script, [:]),
                "http://127.0.0.1:8765/moved.js": .redirect("http://127.0.0.1:8765/source.js"),
                "http://example.com/source.js": .body(200, script, [:])])
    expectEqual(fetcher.allowsLoopbackHTTP, false, "本机地址: 默认不许")
    expectEqual(failure("http://127.0.0.1:8765/source.js"), .notHTTPS, "本机地址: 没打开时不取")
    expectEqual(remoteBlocking { await fetcher.fetch(URL(string: "http://127.0.0.1:8765/source.js")!) }, .failure(.notHTTPS),
                "本机地址: 没打开时直接给 URL 也不取")
    expectEqual(stub.requests.count, 0, "本机地址: 没打开时没有发请求")
    var local = fetcher
    local.allowsLoopbackHTTP = true
    let opened = local
    expectEqual(try? fetch("http://127.0.0.1:8765/source.js", with: opened).get(), script, "本机地址: 打开后取得到")
    expectEqual(stub.requests.first?.allHTTPHeaderFields, pair.first?.allHTTPHeaderFields, "本机地址: 发的请求头跟平时一样")
    expectEqual(fetch("http://example.com/source.js", with: opened), .failure(.notHTTPS), "本机地址: 打开后别的 http 地址照旧不取")
    expectEqual(remoteBlocking { await opened.fetch(URL(string: "http://example.com/source.js")!) }, .failure(.notHTTPS),
                "本机地址: 打开后直接给别的 http URL 也不取")
    expectEqual(fetch("http://localhost:8765/source.js", with: opened), .failure(.notHTTPS), "本机地址: 打开后 localhost 也不取")
    expectEqual(stub.requests.compactMap { $0.url?.host }.allSatisfy { $0 == "127.0.0.1" }, true, "本机地址: 没有向别的主机发请求")
    expectEqual(fetch("http://127.0.0.1:8765/moved.js", with: opened), .failure(.redirectedElsewhere), "本机地址: 跳转不跟")
}

// MARK: - 检查更新:从哪取、取到之后怎么办

private func remoteManifest(_ id: String = "com.example.remote", version: String = "1.2.0", hosts: [String] = ["https://lyrics.example.com"],
                            provides: [String] = ["line"], rounds: String? = "all", externalIds: [String] = [],
                            limits: [String: JSONValue] = remoteDefaultLimits, raised: [String] = [],
                            updateURL: String? = nil) -> LyricPluginManifest {
    var m = LyricPluginManifest(id: id, name: "Remote Sample", version: version, hosts: hosts, provides: provides, rounds: rounds,
                                externalIds: externalIds, limits: limits, raisedLimits: raised)
    m.updateURL = updateURL
    return m
}

private let remoteDefaultLimits: [String: JSONValue] = [
    "maxResponseBytes": .int(2 << 20), "maxRequestsPerCall": .int(8), "fetchTop": .int(3), "ratePerSec": .double(0.5),
]

private func remoteValidation(_ manifest: LyricPluginManifest, script: Data) -> LyricPluginValidation {
    LyricPluginValidation(ok: true, sha256: LyricPluginUpdate.sha256(script), bytes: script.count, manifest: manifest)
}

private func remoteMeta(_ manifest: LyricPluginManifest, script: Data = Data("old".utf8)) -> LyricPluginMeta {
    LyricPluginMeta(validation: remoteValidation(manifest, script: script), installedAt: Date(timeIntervalSince1970: 0))
}

private func lyricPluginUpdateSourceAndOutcome() {
    var meta = remoteMeta(remoteManifest())
    expectEqual(LyricPluginUpdate.address(meta: meta), nil, "更新地址: 本机文件装的、清单没写 updateURL 时没有")
    expectEqual(LyricPluginUpdate.address(meta: nil), nil, "更新地址: meta.json 读不出来时没有")
    meta.sourceURL = "https://files.example.com/source.js"
    expectEqual(LyricPluginUpdate.address(meta: meta), "https://files.example.com/source.js", "更新地址: 清单没写 updateURL 时用安装来源地址")
    meta.updateURL = "https://lyrics.example.com/latest.js"
    expectEqual(LyricPluginUpdate.address(meta: meta), "https://lyrics.example.com/latest.js", "更新地址: 清单写了 updateURL 就用它")
    meta.updateURL = "  "
    expectEqual(LyricPluginUpdate.address(meta: meta), "https://files.example.com/source.js", "更新地址: 空白的 updateURL 当没写")
    expectEqual(remoteMeta(remoteManifest(updateURL: "https://lyrics.example.com/u.js")).updateURL, "https://lyrics.example.com/u.js",
                "更新地址: 装的时候把清单的 updateURL 记进 meta.json")
    expectEqual(remoteMeta(remoteManifest()).updateURL, "", "更新地址: 清单没写时记空串")

    let old = Data("old".utf8), new = Data("new".utf8)
    let installed = remoteMeta(remoteManifest(), script: old)
    expectEqual(LyricPluginUpdate.isCurrent(old, meta: installed), true, "检查更新: 内容没变就是最新")
    expectEqual(LyricPluginUpdate.isCurrent(new, meta: installed), false, "检查更新: 内容变了不是最新")
    expectEqual(LyricPluginUpdate.isCurrent(old, meta: nil), false, "检查更新: 没有记录时不当成最新")

    func outcome(_ validation: LyricPluginValidation) -> Outcome {
        LyricPluginUpdate.outcome(installedID: "com.example.remote", meta: installed, validation: validation, script: new)
    }
    expectEqual(outcome(remoteValidation(remoteManifest(version: "1.3.0"), script: new)), .ready(LyricPluginUpdateDiff()),
                "检查更新: 新内容没多要东西,可以直接更新")
    expectEqual(outcome(remoteValidation(remoteManifest(), script: old)), .upToDate, "检查更新: 校验值一样就是最新")
    expectEqual(outcome(remoteValidation(remoteManifest("com.example.other"), script: new)), .differentSource,
                "检查更新: 清单 id 不是这个来源的不换")
    var failed = remoteValidation(remoteManifest(), script: new)
    failed.ok = false
    expectEqual(outcome(failed), .invalid, "检查更新: 新内容没过校验不换")
    expectEqual(outcome(LyricPluginValidation(ok: true, sha256: "00", bytes: 1, manifest: nil)), .invalid, "检查更新: 读不出清单不换")
    var wider = LyricPluginUpdateDiff()
    wider.addedHosts = ["https://more.example.com"]
    expectEqual(outcome(remoteValidation(remoteManifest(hosts: ["https://lyrics.example.com", "https://more.example.com"]), script: new)),
                .ready(wider), "检查更新: 多要了主机,带着差异交回")
}

private func lyricPluginUpdateDiff() {
    let base = remoteManifest(provides: ["line", "plain"], rounds: "onDemand", externalIds: ["appleMusic"])
    let confirmed = remoteMeta(base)
    func diff(_ manifest: LyricPluginManifest) -> LyricPluginUpdateDiff { .between(installed: confirmed, manifest: manifest) }

    expectEqual(diff(base).needsConsent, false, "更新差异: 跟确认过的一样不用重新确认")
    var narrower = base
    narrower.hosts = ["https://lyrics.example.com"]
    narrower.provides = ["line"]
    narrower.externalIds = []
    narrower.limits = ["maxResponseBytes": .int(1 << 20), "maxRequestsPerCall": .int(4), "fetchTop": .int(1), "ratePerSec": .double(0.1)]
    expectEqual(diff(narrower).needsConsent, false, "更新差异: 要得更少不用重新确认")

    var hosts = base
    hosts.hosts = ["https://lyrics.example.com", "https://cdn.example.com"]
    expectEqual(diff(hosts).addedHosts, ["https://cdn.example.com"], "更新差异: 多了一个主机")
    expectEqual(diff(hosts).needsConsent, true, "更新差异: 多了主机要重新确认")
    var plain = base
    plain.hosts = ["http://lyrics.example.com"]
    expectEqual(diff(plain).addedHosts, ["http://lyrics.example.com"], "更新差异: 同一主机改成明文 http 算新增")
    var local = base
    local.hosts = ["https://lyrics.example.com", "http://localhost:8080", "http://192.168.1.20:8080"]
    expectEqual(diff(local).addedHosts, ["http://localhost:8080", "http://192.168.1.20:8080"], "更新差异: 新增本机和内网主机")

    var provides = base
    provides.provides = ["line", "plain", "word", "translation"]
    expectEqual(diff(provides).addedProvides, ["word", "translation"], "更新差异: 能力变多")
    expectEqual(diff(provides).needsConsent, true, "更新差异: 能力变多要重新确认")

    for (name, value) in [("maxResponseBytes", JSONValue.int(8 << 20)), ("maxRequestsPerCall", .int(12)), ("fetchTop", .int(5)),
                          ("ratePerSec", .double(1))] {
        var raised = base
        raised.limits?[name] = value
        expectEqual(diff(raised).raisedLimits, [name], "更新差异: \(name) 调高")
        expectEqual(diff(raised).needsConsent, true, "更新差异: \(name) 调高要重新确认")
    }
    // 确认过的那份没记限额时,确认的是默认值:比默认高的才算调高。
    var bare = confirmed
    bare.limits = nil
    var overDefault = base
    overDefault.limits?["maxRequestsPerCall"] = .int(12)
    overDefault.raisedLimits = ["maxRequestsPerCall"]
    expectEqual(LyricPluginUpdateDiff.between(installed: bare, manifest: overDefault).raisedLimits, ["maxRequestsPerCall"],
                "更新差异: 原来没记限额,新清单高过默认值算调高")
    expectEqual(LyricPluginUpdateDiff.between(installed: bare, manifest: base).raisedLimits, [], "更新差异: 原来没记限额,新清单是默认值不算")

    var rounds = base
    rounds.rounds = "all"
    expectEqual(diff(rounds).roundsWidened, true, "更新差异: onDemand 改成 all")
    expectEqual(diff(rounds).needsConsent, true, "更新差异: onDemand 改成 all 要重新确认")
    let confirmedAll = remoteMeta(rounds)
    expectEqual(LyricPluginUpdateDiff.between(installed: confirmedAll, manifest: base).roundsWidened, false, "更新差异: all 改成 onDemand 不算")
    expectEqual(LyricPluginUpdateDiff.between(installed: confirmedAll, manifest: rounds).roundsWidened, false, "更新差异: 一直是 all 不算")

    var ids = base
    ids.externalIds = ["appleMusic", "spotify"]
    expectEqual(diff(ids).addedExternalIds, ["spotify"], "更新差异: externalIds 多了键")
    expectEqual(diff(ids).needsConsent, true, "更新差异: externalIds 多了键要重新确认")

    var peers = base
    peers.peerIds = ["netease"]
    expectEqual(diff(peers).addedPeerIds, ["netease"], "更新差异: peerIds 多了键")
    expectEqual(diff(peers).addedExternalIds, [], "更新差异: peerIds 多的键不算进 externalIds")
    expectEqual(diff(peers).needsConsent, true, "更新差异: peerIds 多了键要重新确认")
    var confirmedPeers = confirmed
    confirmedPeers.peerIds = ["netease", "qqMusic"]
    expectEqual(LyricPluginUpdateDiff.between(installed: confirmedPeers, manifest: peers).needsConsent, false,
                "更新差异: 要的 peerIds 都确认过不用重新确认")
    var sameKeyOtherKind = confirmed
    sameKeyOtherKind.externalIds = ["appleMusic", "netease"]
    expectEqual(LyricPluginUpdateDiff.between(installed: sameKeyOtherKind, manifest: peers).addedPeerIds, ["netease"],
                "更新差异: 确认过播放器提供的同名键不顶其他来源的那一类")

    let fresh = LyricPluginUpdateDiff.between(installed: nil, manifest: base)
    expectEqual(fresh.addedHosts == base.hosts && fresh.addedProvides == base.provides && fresh.addedExternalIds == ["appleMusic"], true,
                "更新差异: 没有确认记录时全部算新增")
}

// MARK: - 换目录:旧的一份保得住

private func lyricPluginInstallKeepsOldCopy() {
    let fm = FileManager.default
    let work = fm.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-remote-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: work) }
    let plugins = LyricPluginDirectory(root: work.appendingPathComponent("plugins"))
    let id = "com.example.remote"
    let dir = plugins.directory(id)
    func bytes(_ name: String) -> Data? { try? Data(contentsOf: dir.appendingPathComponent(name)) }

    let first = Data("// version one".utf8)
    let added = Date(timeIntervalSince1970: 1_700_000_000)
    let source = "https://files.example.com/source.js"
    guard let installed = try? plugins.install(script: first, validation: remoteValidation(remoteManifest(updateURL: "https://lyrics.example.com/u.js"), script: first),
                                               sourceURL: source, now: added) else {
        expectEqual(true, false, "换目录: 第一次装得上")
        return
    }
    expectEqual(installed.meta?.sourceURL, source, "安装: 粘贴地址装的记下来源地址")
    expectEqual(plugins.plugin(id)?.meta?.sourceURL, source, "安装: 来源地址落在 meta.json 里")
    expectEqual(plugins.plugin(id)?.meta?.updateURL, "https://lyrics.example.com/u.js", "安装: 清单的 updateURL 落在 meta.json 里")

    // 引擎在目录里写的东西:存储、坏文件留底、锁。
    let storage = Data(#"{"version":1,"entries":{"token":{"value":"abc"}}}"#.utf8)
    try? storage.write(to: dir.appendingPathComponent("storage.json"))
    try? Data("broken".utf8).write(to: dir.appendingPathComponent("storage.json.corrupt"))
    try? Data().write(to: dir.appendingPathComponent("storage.json.lock"))

    let second = Data("// version two".utf8)
    let updated = try? plugins.install(script: second, validation: remoteValidation(remoteManifest(version: "2.0.0"), script: second),
                                       now: added.addingTimeInterval(86400))
    expectEqual(bytes(LyricPluginDirectory.scriptName), second, "更新: 脚本换成新内容")
    expectEqual(updated?.meta?.version, "2.0.0", "更新: meta.json 记新版本")
    expectEqual(updated?.meta?.sha256, LyricPluginUpdate.sha256(second), "更新: meta.json 记新校验值")
    expectEqual(bytes("storage.json"), storage, "更新: storage.json 原样带过来")
    expectEqual(bytes("storage.json.corrupt"), Data("broken".utf8), "更新: 存储的坏文件留底带过来")
    expectEqual(fm.fileExists(atPath: dir.appendingPathComponent("storage.json.lock").path), false, "更新: 锁文件不带")
    expectEqual(updated?.meta?.installedDate, added, "更新: 添加时间不变")
    expectEqual(updated?.meta?.sourceURL, source, "更新: 没给新来源地址时沿用原来记的")
    expectEqual(updated?.meta?.updateURL, "", "更新: 新清单没写 updateURL 就不再记")
    let moved = try? plugins.install(script: second, validation: remoteValidation(remoteManifest(version: "2.0.0"), script: second),
                                     sourceURL: "https://mirror.example.com/source.js")
    expectEqual(moved?.meta?.sourceURL, "https://mirror.example.com/source.js", "更新: 换了地址重新装的记新地址")

    // 换不成:校验值对不上、没过校验、暂存目录建不出来,装着的那份逐字节不动。
    let before = [LyricPluginDirectory.scriptName, LyricPluginDirectory.metaName, "storage.json"].map(bytes)
    func unchanged() -> Bool { [LyricPluginDirectory.scriptName, LyricPluginDirectory.metaName, "storage.json"].map(bytes) == before }
    let third = Data("// version three".utf8)
    func error(_ body: () throws -> Void) -> LyricPluginInstallError? {
        do { try body(); return nil } catch { return error as? LyricPluginInstallError }
    }
    expectEqual(error { try plugins.install(script: third, validation: remoteValidation(remoteManifest(version: "3.0.0"), script: second)) },
                .checksumMismatch, "更新失败: 内容跟校验时的不一样不装")
    expectEqual(unchanged(), true, "更新失败: 校验值对不上时旧版本原样")
    var rejected = remoteValidation(remoteManifest(version: "3.0.0"), script: third)
    rejected.ok = false
    expectEqual(error { try plugins.install(script: third, validation: rejected) }, .notValidated, "更新失败: 没过校验的不装")
    expectEqual(unchanged(), true, "更新失败: 没过校验时旧版本原样")

    let staging = work.appendingPathComponent("plugins-staging")
    try? fm.removeItem(at: staging)
    try? Data().write(to: staging)
    var threw = false
    do { try plugins.install(script: third, validation: remoteValidation(remoteManifest(version: "3.0.0"), script: third)) } catch { threw = true }
    expectEqual(threw, true, "更新失败: 写到一半失败会报出来")
    expectEqual(unchanged(), true, "更新失败: 写到一半失败时旧版本原样")
    expectEqual(plugins.plugin(id)?.meta?.version, "2.0.0", "更新失败: 之后读到的还是旧版本")
    try? fm.removeItem(at: staging)
    expectEqual((try? plugins.install(script: third, validation: remoteValidation(remoteManifest(version: "3.0.0"), script: third)))?.meta?.version,
                "3.0.0", "更新: 障碍去掉之后照常换上")
    expectEqual(bytes("storage.json"), storage, "更新: 再换一次 storage.json 还在")
}

// MARK: - 下载到的脚本过引擎核对、装上(桩传输层 + 装好的引擎)

/// 粘贴地址那条路从头走一遍,只有传输层是桩:按地址取到脚本 → 落成文件 → 引擎 `plugin-validate --source-url`(只做静态
/// 核对,不拉 plugin-host)→ 装进目录。脚本的 updateURL 指向下载它的那个主机(不在 hosts 里),带着来源地址才过得了核对。
private func lyricPluginDownloadedScriptPassesEngine() {
    let env = ProcessInfo.processInfo.environment
    let engine = env["LYRIMUSE_SELFTEST_ENGINE"] ?? "/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine"
    let fm = FileManager.default
    guard fm.isExecutableFile(atPath: engine) else {
        if !quietOutput { print("skip - 下载到的脚本过引擎核对: 没有装好的引擎(\(engine))") }
        return
    }
    let work = fm.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-remote-gate-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: work) }
    try? fm.createDirectory(at: work, withIntermediateDirectories: true)
    let address = "https://files.example.com/lyrics/source.js"
    let id = "com.example.selftest-remote"
    let script = Data("""
    /* @lyrimuse-plugin
    {"id":"\(id)","name":"Selftest Remote","version":"1.0.0","apiVersion":"0.1","hosts":["https://lyrics.example.com"],
     "provides":["line"],"updateURL":"https://files.example.com/lyrics/latest.js"}
    */
    module.exports = { lyrics: { async search(query, ctx) { return [{ lines: "" }]; } } };
    """.utf8)

    var configured = LyricPluginFetcher(userAgent: LyricPluginFetcher.userAgent(version: "9.8.7"))
    configured.protocolClasses = [RemoteStubProtocol.self]
    let fetcher = configured
    RemoteStub.shared.reset([address: .body(200, script, [:])])
    guard case .success(let downloaded) = remoteBlocking({ await fetcher.fetch(address) }) else {
        expectEqual(true, false, "粘贴地址: 桩传输层取得到脚本")
        return
    }
    expectEqual(downloaded, script, "粘贴地址: 取到的内容逐字节是对方给的")
    let file = work.appendingPathComponent(LyricPluginDirectory.scriptName)
    try? downloaded.write(to: file)

    func validate(_ arguments: [String]) -> LyricPluginValidation? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: engine)
        process.arguments = ["plugin-validate", "--no-load"] + arguments + [file.path]
        var childEnv = env
        childEnv["LYRIMUSE_CONFIG_DIR"] = work.appendingPathComponent("data").path
        childEnv["LYRIMUSE_CACHE_DIR"] = work.appendingPathComponent("cache").path
        childEnv["LYRIMUSE_LOG_FILE"] = work.appendingPathComponent("engine.log").path
        process.environment = childEnv
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return LyricPluginValidation.decode(data)
    }
    let bare = validate([])
    expectEqual(bare?.ok, false, "粘贴地址: 不带来源地址核对,指向下载主机的 updateURL 过不了")
    expectEqual(bare?.errors.first?.code, "update_url", "粘贴地址: 没过的那一条是 update_url")
    guard let validation = validate(["--source-url", address]), validation.ok else {
        expectEqual(true, false, "粘贴地址: 带着来源地址核对通过")
        return
    }
    expectEqual(validation.sha256, LyricPluginUpdate.sha256(downloaded), "粘贴地址: 引擎报的校验值就是下载内容的 sha256")
    expectEqual(validation.manifest?.updateURL, "https://files.example.com/lyrics/latest.js", "粘贴地址: 核对结果带着清单的 updateURL")

    let plugins = LyricPluginDirectory(root: work.appendingPathComponent("data/plugins"))
    let installed = try? plugins.install(script: downloaded, validation: validation, sourceURL: address)
    expectEqual(installed?.meta?.sourceURL, address, "粘贴地址: 装上后 meta.json 记着来源地址")
    expectEqual(LyricPluginUpdate.address(meta: plugins.plugin(id)?.meta), "https://files.example.com/lyrics/latest.js",
                "粘贴地址: 之后检查更新从清单的 updateURL 取")
    expectEqual((try? Data(contentsOf: plugins.directory(id).appendingPathComponent(LyricPluginDirectory.scriptName))), downloaded,
                "粘贴地址: 落盘的脚本就是下载到的那份")
    // 检查更新:对方给的还是这一份 → 已是最新;换了内容 → 带着原来的来源地址核对,差异为空可以直接更新。
    expectEqual(LyricPluginUpdate.isCurrent(downloaded, meta: plugins.plugin(id)?.meta), true, "检查更新: 对方内容没变报已是最新")
    let next = Data(String(decoding: script, as: UTF8.self).replacingOccurrences(of: "\"version\":\"1.0.0\"", with: "\"version\":\"1.1.0\"").utf8)
    try? next.write(to: file)
    if let updated = validate(["--source-url", address]) {
        expectEqual(LyricPluginUpdate.outcome(installedID: id, meta: plugins.plugin(id)?.meta, validation: updated, script: next), .ready(LyricPluginUpdateDiff()),
                    "检查更新: 只改了版本号的新内容不用重新确认")
    } else {
        expectEqual(true, false, "检查更新: 新内容核对得出结果")
    }
}

// MARK: - 诊断包里不带下载地址

private func lyricPluginAddressesRedacted() {
    // 安装来源地址和更新地址的主机不一定在 hosts 里(脚本放在别处):整条地址、文件名、主机都要抹掉。
    var meta = remoteMeta(remoteManifest())
    meta.sourceURL = "https://zqxjsrcmark.example.org/dl/zqxjsrcfile.js"
    meta.updateURL = "https://zqxjupdmark.example.net/latest/zqxjupdfile.js"
    let tokens = LyricPluginRedaction.tokens(id: "com.example.remote", meta: meta)
    let sample = """
    fetched https://zqxjsrcmark.example.org/dl/zqxjsrcfile.js then https://zqxjupdmark.example.net/latest/zqxjupdfile.js
    host=zqxjsrcmark.example.org host=zqxjupdmark.example.net file=zqxjsrcfile.js file=zqxjupdfile.js
    """
    let redacted = LyricPluginRedaction.redact(sample, tokens: tokens).lowercased()
    for mark in ["zqxjsrcmark", "zqxjupdmark", "zqxjsrcfile", "zqxjupdfile"] {
        expectEqual(redacted.contains(mark), false, "诊断包: 脱敏后搜不到下载地址的标记串 \(mark)")
    }
    meta.sourceURL = "https://localhost:8443/source.js"
    meta.updateURL = ""
    expectEqual(LyricPluginRedaction.tokens(id: "com.example.remote", meta: meta).contains("localhost"), false,
                "诊断包: 回环主机不当成要抹的字面串")
}

// MARK: - App 里的接线(App 目标链不进 selftest,按源码契约守)

private func lyricPluginRemoteWiring() {
    let page = remoteRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    let store = remoteRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    let debug = remoteRepoText("lyrimuse/Sources/lyrimuse/Settings/DebugDeepLinks.swift")
    let sheet = sourceBody("struct LyricPluginAddSheet: View {", in: page)

    // 「添加…」两条路;粘贴地址的面板不带任何现成地址,占位文字是中性写法。
    expectEqual(sourceHas(page, #".action(L10n.t("选择文件…")) { store.chooseFile() }, .action(L10n.t("粘贴地址…")) { store.pasteAddress() },"#), true,
                "添加: 入口给出选择文件和粘贴地址两条路")
    expectEqual(sourceHas(store, "func pasteAddress() { guard canAdd else { return } pendingSheet = .add(LyricPluginAddRequest(origin: .address)) }"), true,
                "添加: 开粘贴地址的面板不带地址")
    expectEqual(sourceHas(store, "case address") && !sourceHas(store, "case address("), true, "添加: 粘贴地址这条来路不带关联值")
    expectEqual(sourceHas(sheet, #"TextField(text: $address, prompt: Text(verbatim: "https://example.com/source.js"))"#), true,
                "添加: 地址输入框的占位文字是 example.com 的中性写法")
    expectEqual(sourceHas(sheet, #"@State private var address = """#), true, "添加: 地址输入框开出来是空的")
    expectEqual(sourceHas(sheet, ".disabled(busy) .focused($addressFocused)"), true, "添加: 地址输入框接着焦点状态")
    expectEqual(sourceHas(sheet, ".onChange(of: phase) { _, now in guard now == .addressInput else { return } DispatchQueue.main.async { addressFocused = true } }"), true,
                "添加: 回到地址输入这一步时光标放回输入框")
    let addressStep = sourceBody("private func addressBody(busy: Bool) -> some View {", in: sheet)
    expectEqual(sourceHas(addressStep, ".onChange(of: address) { addressProblem = nil } .onSubmit { startDownload() }"), true,
                "添加: 地址一改上一次的红字当场清掉,不等再按继续")
    for (name, text) in [("LyricPluginsPage.swift", page), ("LyricPluginStore.swift", store)] {
        let links = text.components(separatedBy: "https://").dropFirst().map { String($0.prefix(24)) }
        // 允许的三种:占位文字、「地址须以 https:// 开头」这句文案、只有协议头的字面量。
        expectEqual(links.allSatisfy { $0.hasPrefix("example.com/source.js") || $0.hasPrefix(" 开头") || $0.hasPrefix("\"") }, true,
                    "法律隔离: \(name) 里除了占位文字不写任何地址(\(links))")
    }

    // 下载到的内容走跟本机文件一样的核对和确认;三条来路都要用户按主按钮才写入。
    expectEqual(sourceHas(sheet, "await validateFetched(data, recorded: url.absoluteString, known: url.absoluteString)"), true,
                "添加: 粘贴地址下载到的内容去核对,来源地址跟着记")
    expectEqual(sourceCount(sheet, "try store.install("), 3, "面板: 写入只有三处,各对一条来路")
    expectEqual(sourceCount(page, "store.install("), 3, "面板: 页面上没有别的写入点")
    expectEqual(sourceHas(sourceBody("private func install(_ validation: LyricPluginValidation) {", in: sheet),
                          "try store.install(script: payload.data, validation: validation, sourceURL: payload.sourceURL)"), true,
                "添加: 粘贴地址装的把来源地址交给安装")
    expectEqual(sourceCount(sheet, "{ install(validation) }"), 1, "面板: 只有主按钮触发写入")
    expectEqual(sourceHas(sheet, "let needsConsent = diff?.needsConsent ?? true"), true, "面板: 添加、本机文件更新、重新确认一律要勾选")
    expectEqual(sourceHas(sheet, "enabled: !needsConsent || acknowledged) { install(validation) }"), true, "面板: 要勾选时没勾主按钮点不了")
    expectEqual(sourceHas(sheet, "acknowledged = false"), true, "面板: 每开一次勾选都清掉")
    expectEqual(sourceHas(sheet, "if LyricPluginUpdate.isCurrent(data, meta: plugin.meta) { phase = .upToDate store.noteUpdateCheck(id, .upToDate, checked: plugin) }"), true,
                "检查更新: 内容没变直接报已是最新,不调引擎")
    expectEqual(sourceHas(sheet, "await validateFetched(data, recorded: nil, known: plugin.meta?.sourceURL)"), true,
                "检查更新: 新内容带着原来的安装来源地址去核对,来源地址不改")
    expectEqual(sourceHas(sheet, "try store.install(script: payload.data, validation: validation, fromUpdateCheck: true)"), true,
                "检查更新: 确认后才替换")
    expectEqual(sourceHas(sourceBody("func install(script: Data, validation: LyricPluginValidation, sourceURL: String? = nil, fromUpdateCheck: Bool = false) throws {", in: store),
                          "guard !fromUpdateCheck else { noteInstalledFromUpdateCheck(plugin) return }"), true, "检查更新: 更新不动这个来源的开关")
    expectEqual(sourceHas(store, #"if let sourceURL, !sourceURL.isEmpty { args += ["--source-url", sourceURL] }"#), true,
                "核对: 来源地址交给 plugin-validate")
    expectEqual(sourceHas(store, "pendingSheet = .add(LyricPluginAddRequest(file: plugin.scriptURL, sourceURL: plugin.meta?.sourceURL))"), true,
                "重新确认: 带着原来的安装来源地址核对")

    // 来源行菜单和详情:有更新地址才出「检查更新」;详情里看得到来源地址。
    expectEqual(sourceHas(page, #"if store.canCheckForUpdate(plugin) { let title = store.pendingUpdate(plugin) != nil ? L10n.t("更新…") : L10n.t("检查更新") let symbol = store.pendingUpdate(plugin) != nil ? "arrow.down.circle" : "arrow.triangle.2.circlepath" items.append(.action(title, symbol: symbol, destructive: false) { store.checkForUpdate(plugin.id) }) }"#), true,
                "来源行菜单: 有更新地址才出检查更新")
    expectEqual(sourceHas(store, "func canCheckForUpdate(_ plugin: InstalledLyricPlugin) -> Bool { LyricPluginUpdate.address(meta: plugin.meta) != nil }"), true,
                "检查更新: 能不能查看有没有更新地址")
    expectEqual(sourceHas(page, #"rows.append(.init(label: L10n.t("来源地址"), value: L10n.t("本机文件")))"#), true, "详情: 本机文件装的写明")
    expectEqual(sourceHas(page, #"rows.append(.init(label: L10n.t("来源地址"), value: "", content:"#), true, "详情: 粘贴地址装的显示来源地址")

    // 审计日志只记来源大类和做的是哪件事,主机一栏写 plugin,不带地址。
    let remote = remoteRepoText("lyrimuse/Sources/LyrimuseCore/Lyrics/LyricPluginRemote.swift")
    expectEqual(sourceHas(remote, "NetworkAuditLog.record(service: LyricPluginSource.anonymousName, operation: purpose.rawValue, host: LyricPluginSource.anonymousName,"), true,
                "审计日志: 下载脚本那一行不带主机和地址")
    expectEqual(sourceCount(remote, "NetworkAuditLog.record("), 1, "审计日志: 下载只有这一处记账")
    expectEqual(remote.contains("localizedDescription"), false, "审计日志: 不把系统的错误文案(可能带地址)写进去")

    // 调试深链只能对装着的来源开面板,喂的是本机文件,不替用户确认。
    let check = debug.components(separatedBy: "case let .lyricPluginCheckUpdate(id, file):").dropFirst().first?
        .components(separatedBy: "case let .lyricPluginTest").first ?? ""
    expectEqual(sourceHas(check, "LyricPluginStore.shared.checkForUpdate(id, feed: file.map { URL(fileURLWithPath: $0) })"), true,
                "调试深链: 检查更新走面板,喂的是本机文件")
    expectEqual(check.contains("install("), false, "调试深链: 检查更新不直接写入")
    expectEqual(sourceHas(store, "guard let plugin = installed.first(where: { $0.id == id }), feed != nil || canCheckForUpdate(plugin) else { return false }"), true,
                "检查更新: 只对装着的来源开面板")
}
