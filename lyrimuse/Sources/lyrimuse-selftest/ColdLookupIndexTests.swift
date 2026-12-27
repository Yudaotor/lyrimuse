import Foundation
import LyrimuseCore

private typealias R = EnrichCacheReader

private let scenarioKey = "LYRIMUSE_SELFTEST_COLD_INDEX"

/// 冷启动后查歌词用的宽松索引在后台建(12 章决策 227)。读取器的数据目录和状态每个进程只有一份,所以每种场景各起一个子进程:
/// `CFFIXED_USER_HOME` 指到临时目录,里面放一份造的歌词缓存。
func runColdLookupIndexTests() {
    if let scenario = ProcessInfo.processInfo.environment[scenarioKey] {
        MainActor.assumeIsolated { runColdScenario(scenario) }
        return
    }
    for scenario in ["waited", "deferred", "covers"] {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-cold-index-\(getpid())-\(UUID().uuidString)")
        let data = StorageLayout.roots(home: home).data
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        // 「等不到」那一种要在建好之前问到:条目多一些,别让抢不到 CPU 的机器先建完。
        try? fixture(filler: scenario == "deferred" ? 8_000 : 700).write(to: data.appendingPathComponent("lyrimuse-enrich-cache.json"))
        var env = ProcessInfo.processInfo.environment
        env["CFFIXED_USER_HOME"] = home.path
        env[scenarioKey] = scenario
        let result = ProcessRunner.run(Bundle.main.executablePath ?? CommandLine.arguments[0], [childFlag, "cold-lookup-indexes"],
                                       timeout: 60, environment: env, captureStderr: true)
        let output = result.map { String(decoding: $0.stdout, as: UTF8.self) } ?? ""
        let failed = output.split(separator: "\n", omittingEmptySubsequences: false).drop { !$0.hasPrefix("FAIL") }
        expectEqual([result?.succeeded == true, output.contains("场景 \(scenario) 跑完")], [true, true],
                    "冷启动索引: 场景 \(scenario)\(failed.isEmpty ? "" : "\n" + failed.joined(separator: "\n"))")
    }
}

/// `filler` 条填充(超过并行分段的下限),加上「Susan 说」这一条:播放器报「Susan说」时精确 key 不中,只有宽松索引找得到。
private func fixture(filler: Int, extra: [String: [String: Any]] = [:]) -> Data {
    var all: [String: Any] = [:]
    for i in 0..<filler { all["歌手\(i % 90)|第\(i)首|专辑\(i % 40)"] = ["lyrics": "[00:01.00]\(i)"] }
    all["陶喆|Susan 说|乐之路"] = ["lyrics": "[00:01.00]苏三", "cover_url": "https://example.com/susan.jpg", "cover_album": "乐之路"]
    all["陶喆|爱很简单|I'm OK"] = ["lyrics": "[00:01.00]忘了是怎么开始"]
    for (k, v) in extra { all[k] = v }
    return (try? JSONSerialization.data(withJSONObject: all)) ?? Data()
}

@MainActor
private func runColdScenario(_ scenario: String) {
    func spin(until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !done(), Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005)) }
    }
    func susan(_ album: String = "乐之路") -> String? { R.lookup(artist: "陶喆", title: "Susan说", album: album)?.lyrics }
    func exact() -> String? { R.lookup(artist: "陶喆", title: "爱很简单", album: "I'm OK")?.lyrics }
    func indexes(_ key: String) -> Int { (R.debugState["lookupIndexes"] as? [String: Any])?[key] as? Int ?? -1 }
    guard LyrimusePaths.home.path.contains("lyrimuse-cold-index-") else {
        expectEqual(LyrimusePaths.home.path, "临时目录", "数据目录没指到临时目录,不碰真实数据")
        return
    }
    var adopted = 0
    R.onContentAdopted = { adopted += 1 }
    switch scenario {
    case "waited":
        // 首帧就有词:索引在后台建,主线程等得到。给足时间,别让慢机器把它变成另一种场景。
        R.lookupIndexFirstWait = 20
        expectEqual(susan(), "[00:01.00]苏三", "没精确命中的第一首歌,头一次查就有词")
        expectEqual([indexes("waited"), indexes("later"), indexes("deferredRetries")], [1, 0, 0], "索引是主线程等到的,不用再来一次")
        // 转几圈让后台那次的收尾回到主线程
        let settled = Date().addingTimeInterval(0.1)
        spin { Date() > settled }
        expectEqual([R.isAwaitingLookupIndexes(artist: "陶喆", title: "Susan说", album: "乐之路"), adopted == 0], [false, true],
                    "等到了就不算在等,也不多捅一次 poll")
    case "deferred":
        R.lookupIndexFirstWait = 0
        expectEqual(exact(), "[00:01.00]忘了是怎么开始", "精确命中的不等索引")
        let before = R.decodedContentVersion
        let early = susan()
        let awaiting = [R.isAwaitingLookupIndexes(artist: "陶喆", title: "Susan说", album: "乐之路"),
                        R.isAwaitingLookupIndexes(artist: "陶喆", title: "爱很简单", album: "I'm OK")]
        expectEqual(early, nil, "索引没建好时查不到,不在主线程整表现建")
        expectEqual(awaiting, [true, false], "这会儿的查不到不作数(精确命中的不受影响)")
        spin { adopted > 0 }
        expectEqual(R.decodedContentVersion != before && adopted == 1, true, "建好后内容版本推进、捅一次 poll")
        expectEqual([susan(), exact()], ["[00:01.00]苏三", "[00:01.00]忘了是怎么开始"], "再查就有词")
        expectEqual(R.isAwaitingLookupIndexes(artist: "陶喆", title: "Susan说", album: "乐之路"), false, "建好后不再等")
        // 引擎又写了一版:后台重解连两份宽松索引一起换上,主线程不用再等、再建。
        let file = LyrimusePaths.configFile("lyrimuse-enrich-cache.json")
        try? fixture(filler: 700, extra: ["陈奕迅|K 歌之王|打得火热": ["lyrics": "[00:01.00]我唱得不够动人"]]).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        R.reloadSoon()
        spin { adopted > 1 }
        let ready = (R.debugState["lookupIndexes"] as? [String: Any])?["ready"] as? Bool
        expectEqual([ready == true, R.lookup(artist: "陈奕迅", title: "K歌之王", album: "打得火热")?.lyrics == "[00:01.00]我唱得不够动人"], [true, true],
                    "后台重解的那一版自带两份宽松索引,没精确命中的当场查得到")
    case "covers":
        // 封面这一路先来:跟着同一次冷启动解码,建好才叫回调;期间查歌词的照旧。
        var prepared = 0
        let started = R.prepareCoverLookupsInBackground { prepared += 1 }
        let joined = R.prepareCoverLookupsInBackground { prepared += 1 }
        expectEqual([started, joined, R.coverLookupsReady], [true, true, false], "冷启动时交给后台备,再来的跟着同一次")
        expectEqual(exact(), "[00:01.00]忘了是怎么开始", "备着的期间查歌词跟着同一次解码,头一次就有词")
        spin { prepared == 2 }
        expectEqual([prepared == 2, R.coverLookupsReady], [true, true], "索引都建好才叫回调")
        let cold = R.debugState["coldDecode"] as? [String: Int] ?? [:]
        expectEqual((cold["waited"] ?? 0) + (cold["later"] ?? 0), 1, "整份只解了一次")
        expectEqual(R.coverURL(artist: "陶喆", title: "Susan 说", album: "别的专辑")?.absoluteString, "https://example.com/susan.jpg", "封面按歌名查得到")
        expectEqual(R.albumCoverURL(artist: "陶喆", album: "乐之路")?.absoluteString, "https://example.com/susan.jpg", "封面按专辑查得到")
        expectEqual(R.prepareCoverLookupsInBackground {}, false, "备好了不再起")
    default:
        break
    }
    print("场景 \(scenario) 跑完")
}
