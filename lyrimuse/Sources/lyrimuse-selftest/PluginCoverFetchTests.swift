import Foundation
import LyrimuseCore

private final class PluginCoverBox<T>: @unchecked Sendable { var value: T? }

/// 在这条线程上等一段异步代码跑完。
private func waitFor<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
    let box = PluginCoverBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        box.value = await work()
        done.signal()
    }
    done.wait()
    return box.value!
}

/// 自定义歌词来源交的封面:App 不连这个地址,请引擎经那个来源的出口代取(09 章决策 501)。
func runPluginCoverFetchTests() {
    print("\n== 自定义歌词来源的封面:来路 ==")
    let origins = PluginCoverOrigins()
    let cover = "https://lyrics.example/a.png"
    origins.note(cover, source: "netease")
    expectEqual(origins.source(for: URL(string: cover)!), nil, "内置来源交的地址不记")
    origins.note(cover, source: "plugin:org.example.lyrics")
    origins.note(cover, source: "plugin:org.example.late")
    origins.note("", source: "plugin:org.example.lyrics")
    origins.note(nil, source: "plugin:org.example.lyrics")
    expectEqual(origins.source(for: URL(string: cover)!), "plugin:org.example.lyrics", "自定义来源交的记下,先记的算数")
    expectEqual(origins.source(for: URL(string: "https://lyrics.example/b.png")!), nil, "没记过的地址不归这里")

    print("\n== 自定义歌词来源的封面:跟引擎的约定 ==")
    // 跟引擎 plugincoverapp_test.go 的 TestPluginCoverKeyMatchesTheApp 同一组值。
    expectEqual(PluginCoverFetch.key(for: URL(string: cover)!), "2765d72873e826b7958238d0e2a92732", "键:地址的 SHA-256 前 32 位十六进制")
    expectEqual(PluginCoverFetch.requestDirectoryName, "lyrimuse-plugin-cover-requests", "请求目录名")
    expectEqual(PluginCoverFetch.coverDirectoryName, "lyrimuse-plugin-covers", "封面目录名")
    let body = (try? JSONSerialization.jsonObject(with: PluginCoverFetch.requestBody(url: URL(string: cover)!, source: "plugin:org.example.lyrics"))) as? [String: String]
    expectEqual(body ?? [:], ["url": cover, "source": "plugin:org.example.lyrics"], "请求体:url 和 source")

    print("\n== 自定义歌词来源的封面:只读引擎写下的文件 ==")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("plugin-cover-\(getpid())-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let requests = root.appendingPathComponent("requests"), coverRoot = root.appendingPathComponent("covers")
    let covers = coverRoot.appendingPathComponent("org.example.lyrics")
    try? FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)
    expectEqual(PluginCoverFetch.sourceDirectory("plugin:org.example.lyrics", in: coverRoot)?.path, covers.path, "图在来源名去掉前缀的子目录里")
    expectEqual(PluginCoverFetch.sourceDirectory("plugin:../escape", in: coverRoot), nil, "来源名不合规:没有子目录")
    expectEqual(PluginCoverFetch.sourceDirectory("netease", in: coverRoot), nil, "不是自定义来源:没有子目录")
    let picture = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
    func url(_ name: String) -> URL { URL(string: "https://lyrics.example/\(name).png")! }
    func file(_ dir: URL, _ u: URL, _ ext: String) -> URL { dir.appendingPathComponent(PluginCoverFetch.key(for: u) + ext) }
    func fetch(_ u: URL, timeout: TimeInterval) -> Data? {
        waitFor { await PluginCoverFetch.data(for: u, source: "plugin:org.example.lyrics", requests: requests, covers: coverRoot, timeout: timeout, poll: 0.01) }
    }

    let cached = url("cached")
    try? picture.write(to: file(covers, cached, ".img"))
    expectEqual(fetch(cached, timeout: 0.2), picture, "封面目录里已有:直接读")
    expectEqual(FileManager.default.fileExists(atPath: file(requests, cached, ".json").path), false, "已有的不投请求")

    let served = url("served")
    try? Data().write(to: file(covers, served, ".miss"))
    let servedRequest = file(requests, served, ".json"), servedImage = file(covers, served, ".img")
    let engine = Thread {
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: servedRequest.path) { usleep(5_000) }
        try? picture.write(to: servedImage, options: .atomic)
    }
    engine.start()
    expectEqual(fetch(served, timeout: 3), picture, "投请求、等到引擎写出的图(上一次没取到的记号先删掉、不当这一次的结论)")
    let sent = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file(requests, served, ".json")))) as? [String: String]
    expectEqual(sent?["url"], served.absoluteString, "请求文件按键命名、写着这个地址")

    let missed = url("missed")
    let missedRequest = file(requests, missed, ".json"), missedMark = file(covers, missed, ".miss")
    let refusal = Thread {
        let until = Date().addingTimeInterval(30)
        while !FileManager.default.fileExists(atPath: missedRequest.path), Date() < until { usleep(5_000) }
        try? Data().write(to: missedMark)
    }
    refusal.start()
    // 上限 30 秒只在不认记号时等得满,那时交回的是 unanswered。
    let missedAnswer = waitFor {
        await PluginCoverFetch.answer(for: missed, source: "plugin:org.example.lyrics", requests: requests, covers: coverRoot, timeout: 30, poll: 0.01)
    }
    expectEqual(missedAnswer, .missing, "引擎写了没取到的记号:没有图,看到记号就返回、不等满")
    expectEqual(fetch(url("nobody"), timeout: 0.1), nil, "引擎没在跑:等满就当没有")
    let escaping = url("escaping")
    let refused = waitFor { await PluginCoverFetch.data(for: escaping, source: "plugin:../escape", requests: requests, covers: coverRoot, timeout: 3, poll: 0.01) }
    expectEqual(refused == nil && !FileManager.default.fileExists(atPath: file(requests, escaping, ".json").path), true,
                "来源名不合规:不投请求,当没有")
    let leftover = (try? FileManager.default.contentsOfDirectory(atPath: requests.path)) ?? []
    expectEqual(leftover.filter { $0.contains(".tmp-") }, [], "请求先写临时名再改名,不留临时文件")

    print("\n== 自定义歌词来源的封面:换尺寸档不碰它 ==")
    let neteaseShaped = "https://p1.music.126.net/plugin-cover-selftest.jpg?param=300y300"
    let plain = URL(string: "https://p1.music.126.net/plain-selftest.jpg?param=300y300")!
    expectNotEqual(EnrichCacheReader.nativeSizedCoverURL(plain), plain, "对照:没记过的网易云图床地址换成原图档")
    PluginCoverOrigins.shared.note(neteaseShaped, source: "plugin:org.example.lyrics")
    expectEqual(EnrichCacheReader.nativeSizedCoverURL(URL(string: neteaseShaped)!).absoluteString, neteaseShaped, "自定义来源交的地址原样交回")

    print("\n== 自定义歌词来源的封面:Discord 状态不用它 ==")
    let presenceOrigins = PluginCoverOrigins()
    let pluginShown = URL(string: "https://lyrics.example/presence.png")!
    let builtinShown = URL(string: "https://p1.music.126.net/presence.jpg")!
    presenceOrigins.note(pluginShown.absoluteString, source: "plugin:org.example.lyrics")
    expectEqual(PresenceCover.cachedCover(pluginShown, origins: presenceOrigins), nil, "缓存里认专辑的封面是自定义来源交的:不给 Discord")
    expectEqual(PresenceCover.cachedCover(builtinShown, origins: presenceOrigins), builtinShown, "内置来源交的照旧")
    expectEqual(PresenceCover.cachedCover(URL(fileURLWithPath: "/tmp/artwork/0ee35579d4f15def.jpg"), origins: presenceOrigins), nil,
                "本机文件不给(只拿来换中继上的地址)")
    expectEqual(PresenceCover.pick(own: nil, hit: nil, local: PresenceCover.cachedCover(pluginShown, origins: presenceOrigins)), nil,
                "播放器没给、别处也没有时 Discord 不显示这张,不退回它")

    print("\n== 自定义歌词来源的封面:接线(源码) ==")
    let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ rel: String) -> String { (try? String(contentsOf: src.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
    let cachedImage = source("lyrimuse/UI/CachedImage.swift")
    let load = sourceBody("private nonisolated static func load(_ url: URL, maxPixel: CGFloat?)", in: cachedImage)
    let routed = load.range(of: "PluginCoverOrigins.shared.source(for: url)")
    let thumb = load.range(of: "CoverThumbnailFetch.url")
    expectEqual(routed != nil && thumb != nil && routed!.lowerBound < thumb!.lowerBound, true,
                "CachedImage 取图先问来路,自定义来源的不换尺寸档、不走下面的网络请求")
    expectEqual(sourceHas(load, "guard let data = await PluginCoverFetch.data(for: url, source: source) else { return nil }"), true,
                "自定义来源的封面只从 PluginCoverFetch 拿,拿不到就没有")
    let direct = sourceBody("static func loadOriginal(_ url: URL) async -> NSImage?", in: source("lyrimuse/UI/DirectFirstImageLoad.swift"))
    let directRouted = direct.range(of: "PluginCoverOrigins.shared.source(for: url) != nil")
    let directFetch = direct.range(of: "fetchDirect(url)")
    expectEqual(directRouted != nil && directFetch != nil && directRouted!.lowerBound < directFetch!.lowerBound, true,
                "先直连那条路:自定义来源的封面不直连")
    expectEqual(sourceHas(source("lyrimuse/LyricsManager/LyricsDecisionSheet.swift"), "candidateCover(c.displayCoverURL, size: 22)"), true,
                "判决面板的候选封面经 displayCoverURL 记来路")
    let extras = sourceBody("private func trackExtras(reportedBundleID: String?) -> TrackExtras", in: source("lyrimuse/Settings/DiscordPresenceController.swift"))
    expectEqual(sourceHas(extras, "let local = publicCopy ?? otherPlayer ?? PresenceCover.cachedCover(cached)"), true,
                "Discord 第 4 档里缓存那张经 PresenceCover.cachedCover,自定义来源交的不用")

    // 读到封面地址的地方都要按来源名记来路,不然那张图会被当成普通地址直接下载。
    let exempt: Set<String> = ["LyrimuseCore/Local/NotificationPreview.swift", // 周报里 Last.fm / ListenBrainz 的专辑图
                               "LyrimuseCore/Local/YtmRsRemote.swift"] // ytm-rs 遥控帧里的封面地址只用来取 videoId,不下载
    var unrouted: [String] = []
    if let walker = FileManager.default.enumerator(at: src, includingPropertiesForKeys: nil) {
        for case let file as URL in walker where file.pathExtension == "swift" {
            let rel = file.path.replacingOccurrences(of: src.path + "/", with: "")
            guard !rel.hasPrefix("lyrimuse-selftest/"), !exempt.contains(rel) else { continue }
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            let readsCover = ["\"cover_url\"", "\"borrowed_cover_url\"", "let coverUrl:"].contains { sourceBytes(text, contain: $0) }
            if readsCover, !sourceBytes(text, contain: "PluginCoverOrigins.shared.note(") { unrouted.append(rel) }
        }
    }
    expectEqual(unrouted.sorted(), [], "读到 cover_url / borrowed_cover_url 的文件都记来路")
}
