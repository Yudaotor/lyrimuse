import Foundation
import LyrimuseCore

// App 侧借歌词来源的接口取数跟着「歌词来源」开关走(05 章决策 181):QQ 音乐的歌曲简介、网易云的专辑介绍和歌手介绍、
// Apple Music 曲库里歌手的出生日期与类型。统一入口 `LyricSourceBorrow` 的判法、三路真发请求时发往哪发什么(假传输层计数,
// 不连真实网络)、照 EditorialNotesStore 的走法过一遍的四件事(关着不发、开着照发、关着但记着的照用、关着不记成明确没有),
// 以及 EditorialNotesStore 每个借用点的接线契约。由 main.swift 的注册表按组调用。

/// 假传输层:记下每条请求(主机、路径、查询串、请求体、两个请求头),按「主机 + 路径」给预先定好的应答;没定的回 599。
private final class BorrowStub: @unchecked Sendable {
    struct Seen: Equatable {
        let host: String
        let path: String
        let query: String
        let body: String
        let authorization: String?
        let origin: String?
    }

    static let shared = BorrowStub()
    private let lock = NSLock()
    private var seen: [Seen] = []
    private var answers: [String: (status: Int, body: String)] = [:]

    func answer(_ hostAndPath: String, status: Int = 200, _ body: String) {
        lock.lock()
        answers[hostAndPath] = (status, body)
        lock.unlock()
    }

    func reset() {
        lock.lock()
        seen = []
        lock.unlock()
    }

    var requests: [Seen] {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }

    func handle(_ request: URLRequest) -> (status: Int, body: String) {
        let url = request.url
        let item = Seen(host: url?.host ?? "", path: url?.path ?? "", query: url?.query ?? "", body: Self.bodyText(request),
                        authorization: request.value(forHTTPHeaderField: "Authorization"),
                        origin: request.value(forHTTPHeaderField: "Origin"))
        lock.lock()
        defer { lock.unlock() }
        seen.append(item)
        return answers[item.host + item.path] ?? (599, "")
    }

    /// 经 URLProtocol 的 POST 请求体在 `httpBodyStream` 里。
    private static func bodyText(_ request: URLRequest) -> String {
        if let data = request.httpBody { return String(decoding: data, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            guard n > 0 else { break }
            data.append(buffer, count: n)
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BorrowStubProtocol.self]
        return URLSession(configuration: config)
    }
}

private final class BorrowStubProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let reply = BorrowStub.shared.handle(request)
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class BlockingBox<T>: @unchecked Sendable { var value: T? }

/// 在这条线程上等一段异步代码跑完。
private func blocking<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
    let box = BlockingBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        box.value = await work()
        done.signal()
    }
    done.wait()
    return box.value!
}

/// 照 EditorialNotesStore 各路的走法过一步:先问 `LyricSourceBorrow.step`;该问才跑 `ask`(真的走一遍取数函数),问成了记进
/// 落盘缓存。`gated` 为 false 时是不看开关的走法(记着就用、没记着就问),拿来跟全开时的对照。返回这一步给出的结论。
private func borrowedStep<V: Codable>(_ source: String, enabled: Set<String>, key: String, cache: EditorialNotesDiskCache,
                                      gated: Bool = true, ask: () -> V??) -> V? {
    let known = cache.lookup(key, as: V.self)
    let step: LyricSourceBorrow.Step<V?> = gated
        ? LyricSourceBorrow.step(source, known: known, enabledSources: enabled)
        : known.map { .known($0) } ?? .ask
    switch step {
    case .known(let value): return value
    case .off: return nil
    case .ask:
        guard let got = ask() else { return nil }
        cache.store(key, got)
        return got
    }
}

@MainActor
func runLyricSourceBorrowTests() {
    typealias B = LyricSourceBorrow
    let all: Set<String> = ["kugou", "netease", "qq", "lrclib", "amll", "lyricfind", "kuwo", "migu", "deezer", "applemusic",
                            "soda", "vibe", "genie", "petitlyrics", "zing", "megalobiz"]
    let borrowed = ["qq", "netease", "applemusic"]

    // ---- 统一入口:开着才许借;空集当全开;只看问的那一个来源 ----
    do {
        expectEqual(borrowed.map { B.allowed($0, enabledSources: all) }, [true, true, true], "借用闸: 全开时三家都许借")
        expectEqual(borrowed.map { B.allowed($0, enabledSources: ["lrclib"]) }, [false, false, false], "借用闸: 只开 LRCLIB 时三家都不许借")
        expectEqual(borrowed.map { B.allowed($0, enabledSources: all.subtracting(["qq"])) }, [false, true, true],
                    "借用闸: 只关 QQ 音乐,网易云和 Apple Music 照旧")
        expectEqual(borrowed.map { B.allowed($0, enabledSources: all.subtracting(["netease"])) }, [true, false, true],
                    "借用闸: 只关网易云,QQ 音乐和 Apple Music 照旧")
        expectEqual(borrowed.map { B.allowed($0, enabledSources: all.subtracting(["applemusic"])) }, [true, true, false],
                    "借用闸: 只关 Apple Music,QQ 音乐和网易云照旧")
        expectEqual(borrowed.map { B.allowed($0, enabledSources: []) }, [true, true, true], "借用闸: 空集当全开(同引擎)")
        expectEqual(B.Use.allCases.map(\.rawValue), ["song-intro", "album-artist-intro", "artist-facts"], "借用闸: 三个名目")
    }

    // ---- 一步怎么走:记着的照用(关着也用,含「明确没有」);没记着时开着才问、关着不问 ----
    do {
        let off: Set<String> = ["lrclib"]
        expectEqual(B.step("qq", known: String??.none, enabledSources: all), .ask, "借用一步: 没记着、开着 → 问")
        expectEqual(B.step("qq", known: String??.none, enabledSources: off), .off, "借用一步: 没记着、关着 → 不问")
        expectEqual(B.step("qq", known: String??.some("简介"), enabledSources: off), .known("简介"), "借用一步: 关着、记着正文 → 照用")
        expectEqual(B.step("qq", known: String??.some(nil), enabledSources: off), .known(nil), "借用一步: 关着、记着明确没有 → 照用,不问")
        expectEqual(B.step("qq", known: String??.some("简介"), enabledSources: all), .known("简介"), "借用一步: 开着、记着 → 照用,不问")
        expectEqual(B.step("netease", known: Int?.none, enabledSources: all.subtracting(["qq"])), .ask,
                    "借用一步: 关的是别的来源 → 照问")
        // 全开时跟不看开关的走法(记着就用、没记着就问)逐项相同。
        let transparent = borrowed.allSatisfy { source in
            B.step(source, known: String??.none, enabledSources: all) == .ask
                && B.step(source, known: String??.some(nil), enabledSources: all) == .known(nil)
                && B.step(source, known: String??.some("x"), enabledSources: all) == .known("x")
        }
        expectEqual(transparent, true, "借用一步: 全开时三家都退化成「记着就用、没记着就问」")
    }

    let stub = BorrowStub.shared
    let session = BorrowStub.session()
    let mid = "003OUlho2HcRHC"
    stub.answer("u.y.qq.com/cgi-bin/musicu.fcg",
                #"{"code":0,"songinfo":{"code":0,"data":{"info":{"intro":{"content":[{"value":"一段歌曲简介"}]}}}}}"#)
    stub.answer("music.163.com/api/song/detail",
                #"{"code":200,"songs":[{"artists":[{"id":6452,"name":"某歌手"}],"album":{"id":18905,"name":"某专辑"}}]}"#)
    stub.answer("music.163.com/api/artist/introduction", #"{"code":200,"briefDesc":"歌手总述"}"#)
    stub.answer("music.163.com/api/v1/album/18905", #"{"code":200,"album":{"description":"专辑介绍"}}"#)
    stub.answer("amp-api.music.apple.com/v1/catalog/cn/artists/300117743",
                #"{"data":[{"attributes":{"bornOrFormed":"1979年1月18日","genreNames":["国语流行","音乐"],"isGroup":false}}]}"#)

    // 五个取数函数,各走一遍假传输层。
    let askQQ: () -> String?? = {
        blocking { await QQSongInfo.fetchIntro(songMID: mid, session: session) }.map { parsed in
            if case .text(let text) = parsed { return text }
            return nil
        }
    }
    let askSong: () -> NeteaseEditorialInfo.Song?? = {
        blocking { await NeteaseEditorialInfo.fetchSong(songID: 186016, session: session) }.map { Optional($0) }
    }
    let askAlbum: () -> String?? = {
        blocking { await NeteaseEditorialInfo.fetchAlbumDescription(albumID: 18905, session: session) }.map { parsed in
            if case .text(let text) = parsed { return text }
            return nil
        }
    }
    let askArtist: () -> String?? = {
        blocking { await NeteaseEditorialInfo.fetchIntroduction(artistID: 6452, session: session) }.map { parsed in
            if case .text(let text) = parsed { return text }
            return nil
        }
    }
    let askFacts: () -> [String]?? = {
        blocking {
            await AlbumEditorialNotes.fetchArtistFacts(artistID: 300117743, storefront: "cn", token: "tok", session: session)
        }.map { facts in ([facts.bornOrFormed ?? ""] + facts.genres) }
    }

    // ---- 三路真发请求时发往哪、发什么 ----
    do {
        stub.reset()
        expectEqual(askQQ(), .some("一段歌曲简介"), "借用请求: QQ 歌曲详情给出简介")
        expectEqual(askSong(), .some(NeteaseEditorialInfo.Song(artists: [.init(name: "某歌手", id: 6452)],
                                                              album: .init(id: 18905, name: "某专辑"))),
                    "借用请求: 网易云歌曲详情给出署名和所在专辑")
        expectEqual(askAlbum(), .some("专辑介绍"), "借用请求: 网易云专辑页给出介绍")
        expectEqual(askArtist(), .some("歌手总述"), "借用请求: 网易云歌手介绍给出总述")
        expectEqual(askFacts(), .some(["1979年1月18日", "国语流行"]), "借用请求: Apple Music 曲库给出出生日期与类型")
        let seen = stub.requests
        expectEqual(seen.map { $0.host + $0.path },
                    ["u.y.qq.com/cgi-bin/musicu.fcg", "music.163.com/api/song/detail", "music.163.com/api/v1/album/18905",
                     "music.163.com/api/artist/introduction", "amp-api.music.apple.com/v1/catalog/cn/artists/300117743"],
                    "借用请求: 五个接口各一条,主机是 QQ、网易云、Apple Music 曲库")
        expectEqual(seen.count == 5 && seen[0].body.contains("\"song_mid\":\"\(mid)\""), true, "借用请求: 发给 QQ 的是歌曲 mid")
        expectEqual(seen.count == 5 && seen[1].query == "ids=%5B186016%5D" && seen[3].query == "id=6452", true,
                    "借用请求: 发给网易云的是歌曲 id、歌手 id(专辑 id 在路径里)")
        expectEqual(seen.count == 5 && seen[4].authorization == "Bearer tok" && seen[4].origin == "https://music.apple.com"
                    && seen[4].query == "extend=bornOrFormed,isGroup", true,
                    "借用请求: 发给 Apple Music 曲库的是歌手 id 和店面,带引擎缓存的匿名 token")
    }

    // ---- 每一路:关着不发、不记成明确没有;重新打开马上问;关着但记着的照用;全开时跟不看开关的走法发的请求一样 ----
    do {
        struct Route {
            let name: String
            let source: String
            let key: String
            let run: (_ enabled: Set<String>, _ cache: EditorialNotesDiskCache, _ gated: Bool) -> String
        }
        func route<V: Codable>(_ name: String, _ source: String, _ key: String, ask: @escaping () -> V??,
                               show: @escaping (V?) -> String) -> Route {
            Route(name: name, source: source, key: key) { enabled, cache, gated in
                show(borrowedStep(source, enabled: enabled, key: key, cache: cache, gated: gated, ask: ask))
            }
        }
        let routes = [
            route("QQ 歌曲简介", "qq", "zh-Hans|qq-song|\(mid)", ask: askQQ) { $0 ?? "-" },
            route("网易云歌曲详情", "netease", "zh-Hans|netease-song|186016", ask: askSong) { $0?.album?.name ?? "-" },
            route("网易云专辑介绍", "netease", "zh-Hans|netease-album|18905", ask: askAlbum) { $0 ?? "-" },
            route("网易云歌手介绍", "netease", "zh-Hans|netease-artist|6452", ask: askArtist) { $0 ?? "-" },
            route("Apple Music 歌手的出生日期与类型", "applemusic", "zh-Hans|apple-artist-facts|300117743", ask: askFacts) {
                $0?.joined(separator: "/") ?? "-"
            },
        ]
        let answers = ["一段歌曲简介", "某专辑", "专辑介绍", "歌手总述", "1979年1月18日/国语流行"]
        for (route, answer) in zip(routes, answers) {
            let off = all.subtracting([route.source])
            let cache = EditorialNotesDiskCache()
            stub.reset()
            expectEqual(route.run(off, cache, true), "-", "\(route.name): 来源关着、没记着 → 这一家给不出")
            expectEqual(stub.requests.count, 0, "\(route.name): 来源关着不发请求")
            expectEqual(cache.count, 0, "\(route.name): 关着没问的不记成「明确没有」")
            expectEqual(route.run(all, cache, true), answer, "\(route.name): 重新打开后马上问到")
            expectEqual(stub.requests.count, 1, "\(route.name): 来源开着发一条请求")
            expectEqual(route.run(off, cache, true), answer, "\(route.name): 来源关着,记着的照用")
            expectEqual(stub.requests.count, 1, "\(route.name): 用记着的不再发请求")
            // 别的来源关着不影响这一路。
            let others = Set(borrowed).subtracting([route.source])
            let fresh = EditorialNotesDiskCache()
            expectEqual(route.run(all.subtracting(others), fresh, true), answer, "\(route.name): 关的是另外两家,这一路照问")
            expectEqual(stub.requests.count, 2, "\(route.name): 另外两家关着,这一路照发")
        }
        // 关着时记着的「明确没有」同样照用,不发请求。
        do {
            let cache = EditorialNotesDiskCache()
            cache.store("zh-Hans|qq-song|\(mid)", String?.none)
            stub.reset()
            expectEqual(routes[0].run(all.subtracting(["qq"]), cache, true), "-", "QQ 歌曲简介: 关着、记着明确没有 → 没有")
            expectEqual(routes[0].run(all, cache, true), "-", "QQ 歌曲简介: 开着、记着明确没有 → 期限内不再问")
            expectEqual(stub.requests.count, 0, "QQ 歌曲简介: 记着明确没有时开着关着都不发")
        }
        // 全开:看开关的走法和不看开关的走法,各路连走两遍,发出去的请求逐条相同。
        func sequence(gated: Bool) -> [BorrowStub.Seen] {
            let cache = EditorialNotesDiskCache()
            stub.reset()
            for _ in 0..<2 { routes.forEach { _ = $0.run(all, cache, gated) } }
            return stub.requests
        }
        let gated = sequence(gated: true), plain = sequence(gated: false)
        expectEqual(gated.count, 5, "默认全开: 五个接口各发一条,第二遍都用记着的")
        expectEqual(gated, plain, "默认全开: 发出去的请求跟不看开关的走法逐条相同")
    }

    // ---- 接线契约:EditorialNotesStore 的每个借用点都先问统一入口,关着不记结论;入口读的是设置里此刻的开关 ----
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let store = FileIO.readString(sources.appendingPathComponent("lyrimuse/UI/EditorialNotes.swift")) ?? ""
        let gate = FileIO.readString(sources.appendingPathComponent("lyrimuse/Settings/LyricSourceBorrowGate.swift")) ?? ""
        expectEqual(store.isEmpty || gate.isEmpty, false, "借用接线: 读到 EditorialNotes.swift 和 LyricSourceBorrowGate.swift")

        // 入口:每次现读设置,不存副本;判法交给 Core。
        expectEqual(sourceHas(gate, "let on = LyricSourceBorrow.allowed(self, enabledSources: FeatureSettingsStore.shared.lyricsSources)\n if !on { noteBorrowOff(use) }\n return on")
                    && sourceHas(gate, "let step = LyricSourceBorrow.step(self, known: known, enabledSources: FeatureSettingsStore.shared.lyricsSources)\n if case .off = step { noteBorrowOff(use) }\n return step"),
                    true, "借用接线: 两个入口都把设置里此刻开着的歌词来源交给 Core 判")
        expectEqual(sourceCount(gate, "FeatureSettingsStore.shared.lyricsSources"), 2, "借用接线: 开关只在两个入口里现读")
        expectEqual(gate.contains("static var") || gate.contains("static let") || gate.contains("lazy var"), false,
                    "借用接线: 入口不存开关的副本(切换后下一次取数就按新值走)")

        // 四个记结论的借用点:先看记着的、再看开关;关着回调 nil、不发请求、不记结论。
        let sites: [(signature: String, source: String, use: String, known: String, value: String, off: String, flight: String,
                     memo: String, request: String)] = [
            ("private func withQQSongText(", "qq", "songIntro", "qqSongTexts[mid]", "text", "then(nil)",
             "guard !qqSongsInFlight.contains(mid) else { return }", "self.qqSongTexts[mid] = ", "QQSongInfo.fetchIntro("),
            ("private func withNeteaseSong(", "netease", "albumArtistIntro", "neteaseSongs.value(songID)", "song", "off()",
             "let waiter = (key: track.key, body: body)", "self.neteaseSongs[songID] = ", "NeteaseEditorialInfo.fetchSong("),
            ("private func withNeteaseAlbumText(", "netease", "albumArtistIntro", "neteaseAlbumTexts[album.id]", "text", "then(nil)",
             "guard !neteaseAlbumsInFlight.contains(album.id) else { return }", "self.neteaseAlbumTexts[albumID] = ",
             "NeteaseEditorialInfo.fetchAlbumDescription("),
            ("private func withNeteaseCard(", "netease", "albumArtistIntro", "neteaseCards[link.id]", "card", "then(nil)",
             "guard !neteaseArtistsInFlight.contains(link.id) else { return }", "self.neteaseCards[link.id] = ",
             "NeteaseEditorialInfo.fetchIntroduction("),
        ]
        for site in sites {
            let body = sourceBody(site.signature, in: store)
            let done = site.value == "song" ? "body(song)" : "then(\(site.value))"
            expectEqual(sourceHas(body, "switch LyricsSource.\(site.source).borrowStep(for: .\(site.use), known: \(site.known)) {\n"
                                  + "case .known(let \(site.value)): return \(done)\n case .off: return \(site.off)\n case .ask: break\n }\n"
                                  + site.flight),
                        true, "借用接线: \(site.signature) 先问 \(site.source) 的开关,关着回调 nil、不往下走")
            expectEqual(sourceCount(body, "borrowStep(") == 1 && sourceCount(body, site.memo) == 1 && sourceCount(body, site.request) == 1
                        && sourceCount(body, "LyricsSource.") == 1, true,
                        "借用接线: \(site.signature) 只问一个来源的开关,结论只在问成之后记一次")
            if let ask = body.range(of: site.request), let record = body.range(of: site.memo), let step = body.range(of: "borrowStep(") {
                expectEqual(step.lowerBound < ask.lowerBound && ask.lowerBound < record.lowerBound, true,
                            "借用接线: \(site.signature) 开关在请求之前,记结论在请求之后")
            } else {
                expectEqual(false, true, "借用接线: \(site.signature) 里找到开关、请求、记结论三处")
            }
            expectEqual(appCodeOccurrences(of: site.request), ["lyrimuse/UI/EditorialNotes.swift"],
                        "借用接线: \(site.request) 全 App 只在过了开关的那一处调用")
        }
        expectEqual(sourceCount(store, "withNeteaseSong(songID: songID, for: track, off: { then(nil) })"), 2,
                    "借用接线: 网易云歌曲详情没问(来源关着)时,专辑、歌手两路都回调 nil 交给下一个来源")

        // Apple Music 曲库的出生日期与类型:关着不带 token(不发请求),卡片记下那两行没问过;重新打开后补问一次。
        let load = sourceBody("private func loadArtist(", in: store)
        let backfill = sourceBody("private func backfillArtistFacts(", in: store)
        expectEqual(sourceHas(load, "let factsAllowed = LyricsSource.applemusic.borrowAllowed(for: .artistFacts)\n"
                              + "let token = factsAllowed ? AppleMusicDeveloperToken.cached() : nil"), true,
                    "借用接线: Apple Music 歌词来源关着时不拿 token,出生日期与类型那条请求不发")
        expectEqual(sourceHas(store, "guard let token else { return nil }\n return await AlbumEditorialNotes.fetchArtistFacts(")
                    && appCodeOccurrences(of: "AlbumEditorialNotes.fetchArtistFacts(") == ["lyrimuse/UI/EditorialNotes.swift"]
                    && appCodeOccurrences(of: "Self.fetchFacts(") == ["lyrimuse/UI/EditorialNotes.swift", "lyrimuse/UI/EditorialNotes.swift"],
                    true, "借用接线: 那条请求全 App 只有一处,没有 token 不发;调用方只有取卡片和补问两处")
        expectEqual(appCodeOccurrences(of: "AppleMusicDeveloperToken.cached()"),
                    ["lyrimuse/UI/EditorialNotes.swift", "lyrimuse/UI/EditorialNotes.swift"],
                    "借用接线: 全 App 读 token 的只有取卡片和补问两处,都在开关后面")
        expectEqual(sourceHas(load, "self.artistCards[link.id] = card\n if card != nil, !factsAllowed { self.artistFactsWithheld[link.id] = true }"), true,
                    "借用接线: 关着时取到的歌手卡片记下「出生日期与类型没问过」,不当成问过、没有")
        expectEqual(sourceHas(load, "let link = resolved.link\n if let cached = artistCards[link.id] {\n artist = cached\n"
                              + "if cached == nil { fallback(.artist, track) }\n if let cached { backfillArtistFacts(into: cached, resolved, for: track) }\n return"), true,
                    "借用接线: 记着的歌手卡片照用(关着也用),有卡片时看要不要补问")
        expectEqual(sourceHas(backfill, "guard artistFactsWithheld.value(id) == true, !artistFactsBackfilled.contains(id), !artistsInFlight.contains(id),\n"
                              + "LyricsSource.applemusic.borrowAllowed(for: .artistFacts),\n let token = AppleMusicDeveloperToken.cached() else { return }"), true,
                    "借用接线: 只补问关着时记下的卡片,来源此刻开着、手上有 token、这次启动没补问过才发")
        expectEqual(sourceHas(backfill, "guard let facts else { return }\n let card = Self.artistCard(name: cached.title, bio: cached.text, facts: facts)\n"
                              + "self.artistCards[id] = card\n self.artistFactsWithheld[id] = false"), true,
                    "借用接线: 补问到了换上带那两行的卡片、撤掉标记;没问成标记留着")
        expectEqual(store.contains("private let artistFactsWithheld = EditorialMemo<Int64, Bool>(\"apple-artist-facts-off\")"), true,
                    "借用接线: 「那两行没问过」的标记跟卡片一样落盘")

        // 全文件:借用点就这几处,问的来源就这三个。
        expectEqual([sourceCount(store, "borrowStep("), sourceCount(store, "borrowAllowed("),
                     sourceCount(store, "LyricsSource.qq."), sourceCount(store, "LyricsSource.netease."),
                     sourceCount(store, "LyricsSource.applemusic.")], [4, 2, 1, 3, 2],
                    "借用接线: EditorialNotesStore 一共六个借用点(QQ 一处、网易云三处、Apple Music 两处)")
    }
}
