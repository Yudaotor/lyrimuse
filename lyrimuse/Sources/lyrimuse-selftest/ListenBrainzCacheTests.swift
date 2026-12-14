import Darwin
import Foundation
import LyrimuseCore

// ListenBrainz 缓存与请求量:经重定向的图片按原地址再存一份(本机真 HTTP 服务器,离线)、限速队列前台优先、
// 三请求基线、交收听后没人看只刷尾段、Token 校验走限速队列并记 24 小时、最近收听页缓存、快照恢复卡头。见 12 章决策 185。

private typealias API = ListenBrainzReadAPI

/// 等一段异步代码跑完(selftest 主线程同步跑)。
private final class RedirectFetchOut: @unchecked Sendable { var value: (Data, HTTPURLResponse)? }

private final class BlockingBox<T>: @unchecked Sendable { var value: T? }

private func blocking<T: Sendable>(_ body: @escaping @Sendable () async -> T) -> T {
    let box = BlockingBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        box.value = await body()
        done.signal()
    }
    done.wait()
    return box.value!
}

/// 127.0.0.1 上的小 HTTP 服务器:`/a` 307 → `/b` 302 → `/c` 200(一张可缓存的「图」),按路径数命中次数。
private final class RedirectServer: @unchecked Sendable {
    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    static let body = Data((0..<2048).map { UInt8($0 % 251) })

    init?() {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(s, 16) == 0 else { close(s); return nil }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) }
        }
        fd = s
        port = UInt16(bigEndian: addr.sin_port)
        let thread = Thread { [self] in serve() }
        thread.start()
    }

    func hits(_ path: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return counts[path] ?? 0
    }

    func stop() { close(fd) }

    private func serve() {
        while true {
            let c = accept(fd, nil, nil)
            guard c >= 0 else { return }
            var buffer = [UInt8](repeating: 0, count: 8192)
            var request = Data()
            while !request.contains(Data("\r\n\r\n".utf8)) {
                let n = read(c, &buffer, buffer.count)
                guard n > 0 else { break }
                request.append(contentsOf: buffer[0..<n])
            }
            let line = String(decoding: request.prefix { $0 != 13 }, as: UTF8.self)
            let target = line.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let path = String(target.split(separator: "?").first ?? "/")
            lock.lock(); counts[path, default: 0] += 1; lock.unlock()
            let base = "http://127.0.0.1:\(port)"
            var head: String
            var payload = Data()
            switch path {
            case "/a": head = "HTTP/1.1 307 Temporary Redirect\r\nLocation: \(base)/b\r\n"
            case "/b": head = "HTTP/1.1 302 Found\r\nLocation: /c\r\n"
            case "/c":
                head = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nCache-Control: public, max-age=600\r\n"
                payload = Self.body
            default: head = "HTTP/1.1 404 Not Found\r\n"
            }
            head += "Content-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
            var out = Data(head.utf8)
            out.append(payload)
            _ = out.withUnsafeBytes { write(c, $0.baseAddress, out.count) }
            close(c)
        }
    }
}

@MainActor
func runListenBrainzCacheTests() {
    print("\n== ListenBrainz 缓存与请求量 ==")

    // ---- 经重定向的图片按原地址再存一份 ----
    do {
        let ok = URL(string: "https://coverartarchive.org/release/x/front-250")!
        let final = URL(string: "https://archive.org/download/x/x-250.jpg")!
        func response(_ url: URL, _ status: Int, _ headers: [String: String]) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        }
        expectEqual(RedirectCacheAlias.maxAge(requested: ok, response: response(final, 200, [:])), RedirectCacheAlias.maxAgeCap,
                    "重定向缓存: 回包没写有效期按上限存")
        expectEqual(RedirectCacheAlias.maxAge(requested: ok, response: response(final, 200, ["Cache-Control": "max-age=3600"])), 3600,
                    "重定向缓存: 有效期照回包")
        expectEqual(RedirectCacheAlias.maxAge(requested: ok, response: response(final, 200, ["Cache-Control": "max-age=99999999"])),
                    RedirectCacheAlias.maxAgeCap, "重定向缓存: 有效期封顶")
        expectEqual(RedirectCacheAlias.maxAge(requested: ok, response: response(final, 200, ["Cache-Control": "no-store"])), nil,
                    "重定向缓存: no-store 不存")
        expectEqual(RedirectCacheAlias.maxAge(requested: ok, response: response(ok, 200, [:])), nil,
                    "重定向缓存: 没经重定向的不另存(URLCache 自己存了)")
        expectEqual(RedirectCacheAlias.maxAge(requested: ok, response: response(final, 404, [:])), nil,
                    "重定向缓存: 不是 200 不存")
    }
    if let server = RedirectServer() {
        defer { server.stop() }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-redirect-\(getpid())-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = URLCache(memoryCapacity: 0, diskCapacity: 20 << 20, directory: dir)
        func get(_ url: URL) -> (Data, HTTPURLResponse)? {
            let config = URLSessionConfiguration.default
            config.urlCache = cache
            config.connectionProxyDictionary = [:]
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            let out = RedirectFetchOut()
            let done = DispatchSemaphore(value: 0)
            session.dataTask(with: URLRequest(url: url, timeoutInterval: 5)) { data, resp, _ in
                if let data, let http = resp as? HTTPURLResponse { out.value = (data, http) }
                done.signal()
            }.resume()
            _ = done.wait(timeout: .now() + 10)
            return out.value
        }
        let base = "http://127.0.0.1:\(server.port)"
        // 对照:不另存时,第二次照样请求原地址、再走一遍重定向。
        let control = URL(string: "\(base)/a?n=1")!
        _ = get(control)
        _ = get(control)
        expectEqual(server.hits("/a"), 2, "重定向缓存(离线): 对照组不另存,第二次还要请求原地址")
        let target = URL(string: "\(base)/a?n=2")!
        let first = get(target)
        expectEqual(first?.1.url?.path, "/c", "重定向缓存(离线): 三跳落到最终地址")
        let stored = first.map { RedirectCacheAlias.store(data: $0.0, response: $0.1, requested: target, in: cache) } ?? false
        expectEqual(stored, true, "重定向缓存(离线): 按原地址存进缓存")
        let hitsBefore = (server.hits("/a"), server.hits("/b"), server.hits("/c"))
        let second = get(target)
        expectEqual(second?.0, RedirectServer.body, "重定向缓存(离线): 第二次拿到同一张图")
        expectEqual(server.hits("/a") == hitsBefore.0 && server.hits("/b") == hitsBefore.1 && server.hits("/c") == hitsBefore.2, true,
                    "重定向缓存(离线): 第二次按原地址本机命中,一个请求都不发")
    } else {
        expectEqual(false, true, "重定向缓存(离线): 本机测试服务器起不来")
    }

    // ---- 限速队列:前台先放行 ----
    do {
        let limiter = ListenBrainzRateLimiter(interval: 0.3)
        let log = blocking { () async -> [ListenBrainzRateLimiter.Priority] in
            _ = await limiter.acquire(maxWait: 5, priority: .foreground)
            async let background = limiter.acquire(maxWait: 5, priority: .background)
            try? await Task.sleep(for: .milliseconds(60))
            async let foreground = limiter.acquire(maxWait: 5, priority: .foreground)
            _ = await (background, foreground)
            return await limiter.grantLog
        }
        expectEqual(log, [.foreground, .foreground, .background], "限速队列: 后台先排队,前台后到也先放行")
        let refused = blocking { () async -> Bool in
            let l = ListenBrainzRateLimiter(interval: 0.3)
            _ = await l.acquire(maxWait: 5)
            return await l.acquire(maxWait: 0.05, priority: .background)
        }
        expectEqual(refused, false, "限速队列: 要等的比 maxWait 长就不等")
    }

    // ---- 三请求基线 ----
    do {
        expectEqual(API.leanBaseline(historyReady: true, fullSyncing: false, rebuilding: false), true, "三请求基线: 历史建好时只发三个")
        expectEqual(API.leanBaseline(historyReady: false, fullSyncing: false, rebuilding: false), false, "三请求基线: 历史没建好照原样")
        expectEqual(API.leanBaseline(historyReady: true, fullSyncing: true, rebuilding: false), false, "三请求基线: 首次全量中照原样")
        expectEqual(API.leanBaseline(historyReady: true, fullSyncing: false, rebuilding: true), false, "三请求基线: 重建中照原样")
        func listen(_ t: Int64, _ title: String = "t") -> API.Listen {
            API.Listen(listenedAt: t, title: title, artist: "a", album: nil, recordingMSID: nil, recordingMBID: nil, caaReleaseMBID: nil)
        }
        let sorted = API.newestFirst([listen(5, "x"), listen(9), listen(5, "y"), listen(7)])
        expectEqual(sorted.map(\.listenedAt), [9, 7, 5, 5], "三请求基线: 尾段按时刻新到旧排")
        expectEqual(sorted.compactMap { $0.listenedAt == 5 ? $0.title : nil }, ["x", "y"], "三请求基线: 同一秒保持原序")
        let tail = (0..<30).map { listen(Int64(1000 - $0)) }
        expectEqual(API.firstPage(fromTail: tail, historyCount: 5000, pageSize: 20)?.map(\.listenedAt), (0..<20).map { Int64(1000 - $0) },
                    "三请求基线: 第 1 页取尾段最新 20 条")
        let short = Array(tail.prefix(8))
        expectEqual(API.firstPage(fromTail: short, historyCount: 5000, pageSize: 20) == nil, true,
                    "三请求基线: 尾段不满一页、更早还有收听时照常请求第 1 页")
        expectEqual(API.firstPage(fromTail: short, historyCount: 8, pageSize: 20)?.count, 8, "三请求基线: 全部收听就这几条时直接用")
    }

    // ---- 交上一条收听后 ----
    do {
        expectEqual(API.submitNudge(surfaceOnScreen: true, historyReady: true) == (true, true), true, "交收听后: 有人看刷基线和尾段")
        expectEqual(API.submitNudge(surfaceOnScreen: false, historyReady: true) == (false, true), true, "交收听后: 没人看只刷尾段")
        expectEqual(API.submitNudge(surfaceOnScreen: false, historyReady: false) == (false, false), true, "交收听后: 没人看、历史没建好都不刷")
    }

    // ---- Token 校验 ----
    do {
        let req = ListenBrainzTokenValidation.request(root: "https://lb.example.org/", token: "abc")
        expectEqual(req?.url?.absoluteString, "https://lb.example.org/1/validate-token", "Token 校验: 发往配置的服务器")
        expectEqual(req?.value(forHTTPHeaderField: "Authorization"), "Token abc", "Token 校验: 令牌放请求头")
        expectEqual(ListenBrainzTokenValidation.url(root: "")?.absoluteString, "https://api.listenbrainz.org/1/validate-token",
                    "Token 校验: 没配服务器用官方")
        func outcome(_ status: Int, _ json: String) -> ListenBrainzTokenState {
            ListenBrainzTokenValidation.outcome(status: status, data: Data(json.utf8))
        }
        expectEqual(outcome(200, #"{"valid":true,"user_name":"rob"}"#), .valid(user: "rob"), "Token 校验: 有效带用户名")
        expectEqual(outcome(200, #"{"valid":false}"#), .invalid, "Token 校验: valid=false 是无效")
        expectEqual(outcome(401, ""), .invalid, "Token 校验: 401 是无效")
        expectEqual(outcome(429, ""), .unreachable, "Token 校验: 限流算没问到")
        expectEqual(outcome(503, ""), .unreachable, "Token 校验: 服务端出错算没问到")
        expectEqual(outcome(200, "<html>"), .unreachable, "Token 校验: 读不懂算没问到")
        expectEqual(outcome(200, #"{"valid":true}"#), .unreachable, "Token 校验: 没给用户名算没问到")
        var memo = ListenBrainzTokenValidation.Memo()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        memo.remember(root: "", token: "abc", user: "rob", now: t0)
        expectEqual(memo.isFresh(root: "https://api.listenbrainz.org", token: "abc", user: "rob", now: t0.addingTimeInterval(3600)), true,
                    "Token 记忆: 24 小时内不再复核(根地址按规整后比)")
        expectEqual(memo.isFresh(root: "", token: "abc", user: "rob", now: t0.addingTimeInterval(25 * 3600)), false, "Token 记忆: 过 24 小时复核")
        expectEqual(memo.isFresh(root: "", token: "abc", user: "bob", now: t0), false, "Token 记忆: 用户名对不上复核")
        expectEqual(memo.isFresh(root: "", token: "abd", user: "rob", now: t0), false, "Token 记忆: 换了 Token 复核")
        expectEqual(memo.isFresh(root: "https://lb.example.org", token: "abc", user: "rob", now: t0), false, "Token 记忆: 换了服务器复核")
        memo.forget(root: "", token: "abc")
        expectEqual(memo.isFresh(root: "", token: "abc", user: "rob", now: t0), false, "Token 记忆: 判无效后忘掉")
    }

    // ---- 最近收听页缓存 ----
    do {
        func row(_ t: Double, _ title: String) -> ListeningRecentTrack {
            ListenBrainzReadAPI.track(API.Listen(listenedAt: Int64(t), title: title, artist: "a", album: nil, recordingMSID: nil,
                                                 recordingMBID: nil, caaReleaseMBID: nil), dup: 0)
        }
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var pages = API.RecentPages()
        pages.store(page: 1, rows: [row(10, "p1")], at: t0)
        pages.store(page: 2, rows: [row(5, "p2")], at: t0)
        pages.store(page: 3, rows: [row(1, "p3")], at: t0)
        expectEqual(pages.isFresh(page: 3, now: t0.addingTimeInterval(60)), true, "页缓存: 5 分钟内新鲜")
        expectEqual(pages.isFresh(page: 3, now: t0.addingTimeInterval(301)), false, "页缓存: 过 5 分钟背后重取")
        pages.store(page: 1, rows: [row(10, "p1")], at: t0.addingTimeInterval(30))
        expectEqual(pages.isFresh(page: 2, now: t0.addingTimeInterval(60)), true, "页缓存: 第 1 页内容没变,更深的页照旧新鲜")
        pages.store(page: 1, rows: [row(12, "new"), row(10, "p1")], at: t0.addingTimeInterval(40))
        expectEqual(pages.rows[3]?.first?.title, "p3", "页缓存: 第 1 页换了内容,更深的页照留")
        expectEqual(pages.isFresh(page: 3, now: t0.addingTimeInterval(60)), false, "页缓存: 第 1 页换了内容,更深的页标过期")
        expectEqual(pages.isFresh(page: 1, now: t0.addingTimeInterval(60)), true, "页缓存: 第 1 页自己新鲜")
        pages.remove(id: row(5, "p2").id)
        expectEqual(pages.rows[2]?.isEmpty, true, "页缓存: 删掉的行各页都去掉")
        pages.reset()
        expectEqual(pages.rows.isEmpty && pages.fetchedAt.isEmpty, true, "页缓存: 换账号清空")
    }

    // ---- 接线契约 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ rel: String) -> String {
            strippingCommentLines((try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? "")
        }
        let cached = code("lyrimuse/UI/CachedImage.swift")
        let direct = code("lyrimuse/UI/DirectFirstImageLoad.swift")
        expectEqual(sourceHas(cached, "RedirectCacheAlias.store(data: data, response: resp, requested: url, in: URLCache.shared)")
                    && sourceHas(direct, "RedirectCacheAlias.store(data: data, response: resp, requested: url, in: URLCache.shared)"), true,
                    "封面(契约): 两条取图路径都按原地址另存重定向后的图")
        let service = code("lyrimuse/Settings/ListenBrainzStatsService.swift")
        let restore = sourceBody("private func applySnapshot(", in: service)
        expectEqual(sourceHas(restore, "let updated = snap.updatedAt ?? snap.savedAt\n recentUpdatedAt = updated\n lastBaselineAt = updated")
                    && sourceHas(restore, "ImageMemoryCache.shared.prewarm(snap.recent.compactMap(\\.imageURL))"), true,
                    "快照恢复(契约): 卡头直接是「N 分钟前更新」、基线照 TTL 算,封面预热")
        expectEqual(sourceHas(code("lyrimuse/Settings/ListenBrainzChartsModel.swift"), "ImageMemoryCache.shared.prewarm("), true,
                    "榜单缓存(契约): 装回时封面预热")
        let baseline = sourceBody("private func runBaseline(", in: service)
        expectEqual(sourceHas(baseline, "let tail = await history.tailForBaseline(since: tailSince)")
                    && sourceHas(baseline, "ListenBrainzReadAPI.firstPage(fromTail: tail, historyCount: history.listenCount, pageSize: Self.recentPageSize)")
                    && sourceHas(baseline, "if r.page == nil {"), true,
                    "三请求基线(契约): 历史建好时从尾段出第 1 页,够不上才请求")
        let historySource = code("lyrimuse/Settings/ListenBrainzHistorySync.swift")
        let reuse = sourceBody("func tailForBaseline(since: Int64)", in: historySource)
        expectEqual(sourceHas(reuse, "if let running = tailTask { await running.value }\n if !hasTail(since: since) {\n refreshTail(force: true)"), true,
                    "三请求基线(契约): 开页那次刚取的尾段直接复用,不再强刷第二次")
        expectEqual(sourceHas(baseline, "let tailSince = Int64(Date().timeIntervalSince1970 - ListenBrainzHistorySync.baselineTailReuse)"), true,
                    "三请求基线(契约): 复用窗口从基线开始时刻往前算")
        func seconds(_ decl: String, in source: String) -> Double? {
            guard let r = source.range(of: decl) else { return nil }
            return Double(source[r.upperBound...].prefix { $0.isNumber || $0 == "." })
        }
        let reuseWindow = seconds("static let baselineTailReuse: TimeInterval = ", in: historySource)
        let nudgeDelay = seconds("static let submitNudgeDelay: TimeInterval = ", in: service)
        expectEqual(reuseWindow != nil && nudgeDelay != nil && reuseWindow! < nudgeDelay!, true,
                    "三请求基线: 复用窗口短于交收听后的延迟,交收听那一轮拿不到旧尾段")
        let nudge = sourceBody("private func receiptsChanged(", in: service)
        expectEqual(sourceHas(nudge, "ListenBrainzReadAPI.submitNudge(surfaceOnScreen: self.anySurfaceOnScreen, historyReady: self.history.ready)")
                    && sourceHas(nudge, "if nudge.baseline { self.refreshBaseline(force: true) }"), true,
                    "交收听后(契约): 没人看只刷尾段")
        let paging = sourceBody("func goToPage(_ page: Int) {", in: service)
        expectEqual(sourceHas(paging, "if let cached = pages.rows[page] {")
                    && sourceHas(paging, "if !pages.isFresh(page: page, now: Date()) { refreshCachedPage(page, user: user, prefetch: false) }")
                    && sourceHas(paging, "prefetchPage(after: page, user: user)"), true,
                    "翻页(契约): 缓存命中直接显示,过期背后重取,落页预读下一页")
        let finish = sourceBody("private func finishPage(", in: service)
        expectEqual([sourceHas(paging, "self.finishPage(result, page: page, epoch: epoch, generation: generation, cooldown: cooldown, assumed: assumedTs,\ncancelled: Task.isCancelled)"),
                     sourceHas(finish, "case .failure(let e):\nguard !cancelled else { return }\nif case .rateLimited = e {")],
                    [true, true], "翻页(契约): 翻到缓存页取消的那一个闸里没排上不算被限速,不挂限速提示")
        expectEqual([sourceHas(sourceBody("func refreshBaseline(force: Bool = false) {", in: service), "let generation = pageGeneration"),
                     sourceHas(baseline, "apply(r, page: fetchedPage, cooldown: cooldown, current: generation == pageGeneration)"),
                     sourceHas(sourceBody("private func apply(_ r: BaselineResult,", in: service),
                               "pages.store(page: page, rows: rows, at: Date())\nif current {\nrecent = rows\nrecentPage = page\n}")],
                    [true, true, true], "翻页(契约): 基线开跑后用户翻过页,取回的那页只进缓存,不把列表和页码拉回去")
        expectEqual([sourceHas(sourceBody("private func apply(_ r: BaselineResult,", in: service),
                               "} else if page == recentPage, pageTask == nil {\nrecent = rows\n}"),
                     sourceHas(sourceBody("private func refreshCachedPage(", in: service),
                               "if self.recentPage == page, self.pageTask == nil {\nself.recent = self.pageRows[page] ?? []\n}")],
                    [true, true], "翻页(契约): 取的时候翻走又翻回同一页,取回来的照样换上(不一直显示缓存旧行)")
        expectEqual(sourceCount(historySource, ".failure(.rateLimited):\nguard e == epoch, !Task.isCancelled else { return nil }"), 2,
                    "限速提示(契约): 历史同步导出轮询、全量分页被取消时闸里没排上不算被限速")
        let check = code("lyrimuse/ListenBrainzTokenCheck.swift")
        expectEqual(sourceHas(check, #"ListenBrainzStatsService.send(request, operation: "validate-token", limiter: ListenBrainzStatsService.shared.limiter)"#)
                    && !sourceBytes(check, contain: "api.listenbrainz.org")
                    && sourceHas(check, "if Self.memo.isFresh(root: ConfigStore.shared.listenBrainzAPIRoot, token: trimmed, user: knownUser) { return }"), true,
                    "Token 校验(契约): 走限速队列、发往配置的服务器、24 小时内快速路径不复核")
        let historySync = code("lyrimuse/Settings/ListenBrainzHistorySync.swift")
        expectEqual(sourceHas(historySync, #"operation: "listens-history", limiter: limiter, priority: .background,"#)
                    && sourceHas(historySync, #"operation: "listens-history-rescan", limiter: limiter, priority: .background,"#), true,
                    "限速队列(契约): 首次全量 / 重建逐页排在后台")
    }
}
