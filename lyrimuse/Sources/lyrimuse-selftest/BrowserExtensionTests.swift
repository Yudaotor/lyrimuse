import Foundation
import LyrimuseCore

// Firefox 系浏览器扩展通道(`BrowserExtensionBridge` / `BrowserExtensionStore`):消息解析、源判定、挑标签页、
// 报告当成两个探针的读数,以及扩展源码跟 App 判据的契约。见 02 章决策 365。
private typealias B = BrowserExtensionBridge
private typealias G = GeckoBrowsers

/// 在后台线程上跑 `BrowserExtensionStore.run`(主线程上它直接回 nil;`DispatchQueue.sync` 会在调用线程上跑,不能用)。
private final class OffMainRun: @unchecked Sendable {
    var value: String?
    var seconds: TimeInterval = 0

    static func run(_ body: @escaping @Sendable () -> String?) -> OffMainRun {
        let box = OffMainRun()
        let done = DispatchSemaphore(value: 0)
        Thread {
            let start = Date()
            box.value = body()
            box.seconds = Date().timeIntervalSince(start)
            done.signal()
        }.start()
        done.wait()
        return box
    }
}

private final class SinkCounter: @unchecked Sendable {
    var n = 0
}

func runBrowserExtensionTests() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let nowMs = now.timeIntervalSince1970 * 1000

    func report(tab: Int = 1, title: String = "Song", probe: String = "0|0|0||Album", position: Double = 42.5,
                elapsed: Double = 42, duration: Double = 200, paused: Bool = false, ageMs: Double = 200) -> B.Report {
        B.Report(tab: tab, title: title, artist: "Artist", album: "", probe: probe, position: position, elapsed: elapsed,
                 duration: duration,
                 paused: paused, at: nowMs - ageMs, artwork: "https://lh3.googleusercontent.com/x", ident: "#abcdefghijk,MUSIC_VIDEO_TYPE_ATV")
    }

    // ---- 源判定与浏览器 ----
    expectEqual(B.acceptsOrigin("moz-extension://fc291443-1b9e-4ca8-8c79-13800f9f4ec0"), true, "扩展通道: 扩展页的源放行")
    expectEqual(B.acceptsOrigin("https://music.youtube.com"), false, "扩展通道: 网页的源挡掉")
    expectEqual(B.acceptsOrigin("null"), false, "扩展通道: null 源挡掉")
    expectEqual(B.acceptsOrigin(nil), false, "扩展通道: 没带源挡掉")

    // ---- Firefox 系浏览器:按 application.ini 认,hello 对回 bundle id ----
    let firefoxINI = "[App]\nVendor=Mozilla\nName=Firefox\nVersion=159.0.1\nID={ec8030f7-c20a-464f-9b0e-13a3a9e97384}\n[Gecko]\nMinVersion=159.0.1\n"
    expectEqual(G.parseApplicationINI(firefoxINI).map { [$0.name, $0.version] }, ["Firefox", "159.0.1"], "火狐系: 读 [App] 段的名字和版本")
    expectEqual(G.parseApplicationINI("[App]\nName=Thunderbird\nVersion=140\nID={3550f703-e582-4d05-9a08-453d09bdfdc6}\n") == nil, true,
                "火狐系: 应用 ID 不是 Firefox 的(Thunderbird)不算")
    expectEqual(G.parseApplicationINI("[Gecko]\nID={ec8030f7-c20a-464f-9b0e-13a3a9e97384}\nName=X\n") == nil, true, "火狐系: 只认 [App] 段")
    let fx = G.Browser(bundleID: "org.mozilla.firefox", name: "Firefox", version: "159.0.1", appPath: "/Applications/Firefox.app")
    let dev = G.Browser(bundleID: "org.mozilla.firefoxdeveloperedition", name: "Firefox", version: "163.0",
                        appPath: "/Applications/Firefox Developer Edition.app")
    let zenB = G.Browser(bundleID: "app.zen-browser.zen", name: "Zen", version: "1.26b", appPath: "/Applications/Zen.app")
    let wolf = G.Browser(bundleID: "net.librewolf.librewolf", name: "LibreWolf", version: "162.0.1", appPath: "/Applications/LibreWolf.app")
    let floorp = G.Browser(bundleID: "app.floorp.Floorp", name: "Floorp", version: "12.21.5@162.0", appPath: "/Applications/Floorp.app")
    let all = [wolf, dev, zenB, fx, floorp]
    expectEqual(G.resolve(helloName: "Firefox", zen: true, version: "162.0", among: all, running: []), zenB.bundleID,
                "火狐系: 带 zen 字段认成 Zen(它自报 Firefox)")
    expectEqual(G.resolve(helloName: "Firefox", zen: false, version: "162.0.1", among: all, running: []), wolf.bundleID,
                "火狐系: LibreWolf 把名字报成 Firefox,按它自己的版本认出来")
    expectEqual(G.resolve(helloName: "Floorp", zen: false, version: "162.0", among: all, running: []), floorp.bundleID,
                "火狐系: Floorp 的版本写成 12.21.5@162.0,按 @ 后面那段对")
    expectEqual(G.resolve(helloName: "Firefox", zen: false, version: "163.0", among: all, running: []), dev.bundleID,
                "火狐系: 同名的按版本分(开发者版)")
    expectEqual(G.resolve(helloName: "Firefox", zen: false, version: "999", among: all, running: [dev.bundleID]), dev.bundleID,
                "火狐系: 版本都对不上时按名字、取在跑的那个")
    expectEqual(G.resolve(helloName: "Firefox", zen: false, version: "", among: all, running: []), fx.bundleID,
                "火狐系: 还分不出取 Firefox 本体")
    let twin = G.Browser(bundleID: "net.librewolf.librewolf", name: "LibreWolf", version: "159.0.1", appPath: "/Applications/LibreWolf.app")
    expectEqual(G.resolve(helloName: "Firefox", zen: false, version: "159.0.1", among: [twin, fx], running: [twin.bundleID, fx.bundleID]),
                fx.bundleID, "火狐系: 版本撞了时名字也对得上的优先")
    expectEqual(G.resolve(helloName: "Thunderbird", zen: false, version: "", among: all, running: []), nil, "火狐系: 认不出的名字不收")
    expectEqual(G.appBundlePath(forProcessPath: "/Applications/LibreWolf.app/Contents/MacOS/librewolf"),
                "/Applications/LibreWolf.app", "火狐系: 按发起连接的进程路径找到 App 包")
    expectEqual(G.appBundlePath(forProcessPath: "/Applications/Setapp/Floorp.app/Contents/MacOS/plugin-container.app/Contents/MacOS/plugin-container"),
                "/Applications/Setapp/Floorp.app", "火狐系: 子进程、装在子目录里的都认到最外层那个包")
    expectEqual(G.appBundlePath(forProcessPath: "/usr/local/bin/fake-firefox"), nil, "火狐系: 不在 App 包里的进程认不出")
    expectEqual(G.running(among: [fx, dev, twin], appPaths: ["/Applications/LibreWolf.app", dev.appPath, "/System/Library/CoreServices/Finder.app"]),
                [twin.bundleID, dev.bundleID], "火狐系: 按在跑的 App 包路径认哪几个浏览器开着")
    let linkDir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-gecko-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: linkDir) }
    let realApp = linkDir.appendingPathComponent("real/Zen.app"), linkApp = linkDir.appendingPathComponent("Zen.app")
    try? FileManager.default.createDirectory(at: realApp, withIntermediateDirectories: true)
    try? FileManager.default.createSymbolicLink(at: linkApp, withDestinationURL: realApp)
    let linked = G.Browser(bundleID: G.zenBundleID, name: "Zen", version: "1", appPath: linkApp.path)
    expectEqual(G.running(among: [linked], appPaths: [realApp.path]), [G.zenBundleID], "火狐系: 装在软链接后面的也认得出在跑")
    expectEqual(G.runningAppPaths().contains("/System/Library/CoreServices/loginwindow.app"), true, "火狐系: 在跑的 App 按内核进程表取得到")
    expectEqual(G.excludedBundleIDs.isSuperset(of: ["org.torproject.torbrowser", "net.mullvad.mullvadbrowser"]), true,
                "火狐系: Tor Browser、Mullvad Browser 不列")
    expectEqual(fx.matches(version: ""), false, "火狐系: 空版本谁都不对")
    expectEqual(G.ordered(all).map(\.bundleID).prefix(2), [fx.bundleID, zenB.bundleID], "火狐系: Firefox、Zen 排前面")

    // ---- 设置页状态与最近连上的时刻 ----
    let day: TimeInterval = 24 * 3600
    expectEqual(B.status(connected: true, lastSeen: nil, now: now), .connected, "扩展状态: 连着就是已连接")
    expectEqual(B.status(connected: false, lastSeen: now.addingTimeInterval(-40), now: now), .installed,
                "扩展状态: 刚断开(后台被挂起)算已安装,不报未连接")
    expectEqual(B.status(connected: false, lastSeen: now.addingTimeInterval(-29 * day), now: now), .installed,
                "扩展状态: 30 天内连上过算已安装")
    expectEqual(B.status(connected: false, lastSeen: now.addingTimeInterval(-31 * day), now: now), .missing,
                "扩展状态: 超过 30 天没连上过算没装")
    expectEqual(B.status(connected: false, lastSeen: nil, now: now), .missing, "扩展状态: 从没连上过算没装")
    let seen = [B.firefoxBundleID: now, B.zenBundleID: now.addingTimeInterval(-day)]
    expectEqual(B.decodeLastSeen(B.encodeLastSeen(seen)), seen, "扩展状态: 最近连上的时刻存取往返一致")
    expectEqual(B.decodeLastSeen(nil), [:], "扩展状态: 没存过读出空表")
    expectEqual(B.decodeLastSeen("not json"), [:], "扩展状态: 存坏了读出空表")
    expectEqual(B.decodeLastSeen(#"{"org.mozilla.firefox":"x","app.zen-browser.zen":1800000000}"#),
                [B.zenBundleID: now], "扩展状态: 跳过不是数字的项")

    // ---- 消息解析 ----
    func decode(_ json: String) -> B.Message? { B.decode(Data(json.utf8)) }
    expectEqual(decode(#"{"type":"hello","v":1,"browser":"Firefox","zen":true,"version":"162.0"}"#),
                .hello(B.Hello(version: 1, browserName: "Firefox", zen: true, browserVersion: "162.0")), "扩展通道: 解 hello")
    expectEqual(B.decode(Data(#"{"type":"hello","v":1,"browser":"Firefox","zen":false,"version":"163.0","ext":"1.0.3"}"#.utf8)),
                .hello(B.Hello(version: 1, browserName: "Firefox", zen: false, browserVersion: "163.0", extensionVersion: "1.0.3")),
                "扩展通道: hello 带扩展版本")

    // 命令发给这个浏览器的每条连接(开着两个配置):答 NOTFOUND 的那条不算、别的浏览器回的不收,用答到了的那条。
    let multi = BrowserExtensionStore()
    multi.connectionOpened(bundleID: "two.profiles")
    multi.connectionOpened(bundleID: "two.profiles")
    multi.setCommandSender { _, payload in
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let id = (object["id"] as? NSNumber)?.intValue else { return }
        multi.resolve(id: id, value: "NOTFOUND", bundleID: "two.profiles")
        multi.resolve(id: id, value: "STATE:FAKE", bundleID: "someone.else")
        multi.resolve(id: id, value: "STATE:ONE|LIKE|80|0", bundleID: "two.profiles")
    }
    let multiRun = OffMainRun.run { multi.run(bundleID: "two.profiles", host: "music.youtube.com", action: "ytmRead", timeout: 0.2) }
    expectEqual(multiRun.value, "STATE:ONE|LIKE|80|0", "扩展命令: 几条连接里挑答到了的那条,别的浏览器回的不收")
    // 等结果时连接断了:立刻放手,不等满超时。
    let dropping = BrowserExtensionStore()
    dropping.connectionOpened(bundleID: "drops")
    dropping.setCommandSender { _, _ in DispatchQueue.global().async { dropping.connectionClosed(bundleID: "drops") } }
    let dropRun = OffMainRun.run { dropping.run(bundleID: "drops", host: "music.youtube.com", action: "ytmRead", timeout: 2) }
    expectEqual(dropRun.value == nil && dropRun.seconds < 1, true, "扩展命令: 连接断了就放手,不等满超时")
    expectEqual(decode(#"{"type":"hello","v":1}"#), nil, "扩展通道: hello 没有浏览器名不认")
    let parsed = decode(#"{"type":"report","tab":7,"title":"T","artist":"A","album":"","probe":"1|1|1|1/2|","position":3.25,"duration":30,"paused":false,"at":1800000000000,"artwork":"","ident":""}"#)
    if case .report(let r)? = parsed {
        expectEqual([r.tab, Int(r.position * 100), Int(r.duration)], [7, 325, 30], "扩展通道: 解 report 的数字")
        expectEqual(r.probe, "1|1|1|1/2|", "扩展通道: 解 report 的探针段原样")
    } else {
        expectEqual(true, false, "扩展通道: report 解不出来")
    }
    expectEqual(decode(#"{"type":"report","tab":7,"position":"x","at":1}"#), nil, "扩展通道: 进度不是数字不认")
    expectEqual(decode(#"{"type":"hello","v":1e300,"browser":"Firefox"}"#), nil, "扩展通道: hello 版本号超出整数范围不认、不崩")
    expectEqual(decode(#"{"type":"report","tab":1e19,"position":1,"at":1}"#), nil, "扩展通道: 标签页号超出整数范围不认、不崩")
    expectEqual(decode(#"{"type":"gone","tab":-1e300}"#), nil, "扩展通道: gone 的标签页号超出范围不认、不崩")
    if case .report(let r)? = decode(#"{"type":"report","tab":1,"position":3,"elapsed":2,"at":1}"#) {
        expectEqual(r.elapsed, 2, "扩展通道: 解进度文字的已播秒数")
    } else {
        expectEqual(true, false, "扩展通道: 带 elapsed 的 report 解不出来")
    }
    if case .report(let r)? = decode(#"{"type":"report","tab":1,"position":3,"at":1}"#) {
        expectEqual(r.elapsed, -1, "扩展通道: 老扩展没有 elapsed 记成 -1")
    }
    expectEqual(B.supports(platformID: "youtubeMusic"), true, "扩展通道: 支持 YouTube Music")
    expectEqual(B.supports(platformID: "spotifyWeb"), true, "扩展通道: 支持 Spotify 网页版")
    expectEqual(B.supports(platformID: "soundcloud"), false, "扩展通道: 别的网站不支持")
    expectEqual(decode(#"{"type":"result","id":12,"value":"STATE:NONE|LIKE|50|0"}"#), .result(id: 12, value: "STATE:NONE|LIKE|50|0"),
                "扩展通道: 解命令结果")
    expectEqual(decode(#"{"type":"result","id":1e300,"value":"x"}"#), nil, "扩展通道: 命令编号超出范围不认、不崩")
    if case .hello(let h)? = decode(#"{"type":"hello","v":1,"browser":"LibreWolf","zen":false,"version":"146.0"}"#) {
        expectEqual([h.browserName, h.browserVersion], ["LibreWolf", "146.0"], "扩展通道: hello 带浏览器版本")
    }
    if case .report(let r)? = decode(#"{"type":"report","tab":2,"platform":"spotifyWeb","title":"T","position":1,"at":1}"#) {
        expectEqual(r.platform, "spotifyWeb", "扩展通道: 报告带平台")
    }
    if case .report(let r)? = decode(#"{"type":"report","tab":2,"title":"T","position":1,"at":1}"#) {
        expectEqual(r.platform, "youtubeMusic", "扩展通道: 老扩展的报告不带平台,按 YouTube Music")
    }
    expectEqual(decode(#"{"type":"gone","tab":3}"#), .gone(tab: 3), "扩展通道: 解 gone")
    expectEqual(decode(#"{"type":"future"}"#), nil, "扩展通道: 不认识的类型不认、不报错")
    expectEqual(decode("not json"), nil, "扩展通道: 不是 JSON 不认")

    // ---- 认平台:哪个网站的页面放着这一首 ----
    func sp(_ title: String, paused: Bool = false, ageMs: Double = 200) -> B.Report {
        B.Report(tab: 9, platform: "spotifyWeb", title: title, artist: "A", album: "", probe: "", position: 1, elapsed: 1,
                 duration: 200, paused: paused, at: nowMs - ageMs, artwork: "", ident: "")
    }
    expectEqual(B.platformPlaying([report(), sp("Other")], title: "Song", now: now), "youtubeMusic", "认平台: 标题对上 YouTube Music 那页")
    expectEqual(B.platformPlaying([report(paused: true), sp("Song")], title: "song", now: now), "spotifyWeb",
                "认平台: 两边都对上时在放的那边优先")
    expectEqual(B.platformPlaying([sp("Song", ageMs: 9000)], title: "Song", now: now), nil, "认平台: 过期的不算")
    expectEqual(B.matchingReport([sp("Song")], title: "Song", playing: true, now: now), nil, "扩展通道: 广告探针不用 Spotify 的报告")
    expectEqual(B.playingReport([sp("Song")], expectedDuration: 200, now: now), nil, "扩展通道: 进度推送只认 YouTube Music 的报告")

    // ---- 广告探针挑标签页:按标题 ----
    let song = report()
    expectEqual(B.matchingReport([song], title: " song ", playing: true, now: now), song, "扩展通道: 标题去空白、不分大小写对上")
    expectEqual(B.matchingReport([song], title: "Other", playing: true, now: now), nil, "扩展通道: 标题对不上不用")
    expectEqual(B.matchingReport([song], title: "", playing: true, now: now), nil, "扩展通道: 快照没标题不用")
    expectEqual(B.matchingReport([report(ageMs: 6000)], title: "Song", playing: true, now: now), nil, "扩展通道: 报告过期不用")
    expectEqual(B.matchingReport([report(paused: true)], title: "Song", playing: true, now: now), nil,
                "扩展通道: 快照在放时暂停的标签页不用")
    expectEqual(B.matchingReport([report(paused: true)], title: "Song", playing: false, now: now)?.paused, true,
                "扩展通道: 快照暂停时暂停的标签页照用")
    let older = report(tab: 1, probe: "1|1|0||", ageMs: 900), newer = report(tab: 2, probe: "0|0|0||X", ageMs: 100)
    expectEqual(B.matchingReport([older, newer], title: "Song", playing: true, now: now)?.tab, 2, "扩展通道: 两个对上取最新的")
    let composed = report(title: "Cafe\u{301}")
    expectEqual(B.matchingReport([composed], title: "Café", playing: true, now: now)?.tab, 1, "扩展通道: 标题按 NFC 比")

    // ---- 报告当成广告判定:跟 AppleScript 那条路同一个 parse ----
    expectEqual(B.adReading(report(probe: "1|1|1|1/2|")), YouTubeMusicAdProbe.parse("1|1|1|1/2|"), "扩展通道: 广告读数同 parse")
    expectEqual(B.adReading(report(probe: "1|1|1|1/2|"))?.verdict, .ad, "扩展通道: 广告判成广告")
    expectEqual(B.adReading(report(probe: "0|0|0||Album"))?.album, "Album", "扩展通道: 歌带出页面专辑")
    expectEqual(B.adReading(report(probe: "")), nil, "扩展通道: 探针段空就没有判定")

    // ---- 进度探针挑标签页:按在放和时长 ----
    expectEqual(B.playingReport([song], expectedDuration: 201, now: now), song, "扩展通道: 时长差 1 秒内照用")
    expectEqual(B.playingReport([song], expectedDuration: 30, now: now), nil, "扩展通道: 时长对不上(广告)不用")
    expectEqual(B.playingReport([report(duration: 0)], expectedDuration: 30, now: now)?.tab, 1, "扩展通道: 页面读不到时长不比")
    expectEqual(B.playingReport([report(tab: 1), report(tab: 2)], expectedDuration: 200, now: now), nil,
                "扩展通道: 两个标签页都在放就不猜")
    expectEqual(B.playingReport([report(tab: 1), report(tab: 2, paused: true)], expectedDuration: 200, now: now)?.tab, 1,
                "扩展通道: 暂停的标签页不算")

    // ---- 报告当成精确读数 ----
    let reading = B.positionReading(song, expectedDuration: 200, now: now)
    expectEqual(reading?.seconds, 42.5, "扩展通道: 精确读数就是 currentTime")
    expectEqual(reading?.isPrecise, true, "扩展通道: currentTime 比进度文字多出不到 1.25 秒算精确")
    let radio = B.positionReading(report(position: 516.3, elapsed: 42), expectedDuration: 200, now: now)
    expectEqual(radio.map { [$0.seconds, $0.isPrecise ? 1 : 0] }, [42, 0],
                "扩展通道: 电台 / 续播的累计 currentTime 不用,退回进度文字的整秒")
    expectEqual(B.positionReading(report(position: 41.5, elapsed: 42), expectedDuration: 200, now: now)?.isPrecise, false,
                "扩展通道: currentTime 比进度文字还小不算精确")
    expectEqual(B.positionReading(report(elapsed: -1), expectedDuration: 200, now: now) == nil, true,
                "扩展通道: 读不到进度文字(老扩展)不给读数")
    expectEqual(reading.map { Int((now.timeIntervalSince($0.readAt) * 1000).rounded()) }, 200, "扩展通道: 读数时刻取扩展的时间戳")
    expectEqual(B.positionReading(report(paused: true), expectedDuration: 200, now: now) == nil, true, "扩展通道: 暂停不给读数")
    expectEqual(B.positionReading(report(ageMs: -5000), expectedDuration: 200, now: now) == nil, true, "扩展通道: 将来的读数不用")
    expectEqual(B.positionReading(report(duration: 30), expectedDuration: 200, now: now) == nil, true, "扩展通道: 时长对不上不给读数")

    // ---- 报告存取 ----
    do {
        let store = BrowserExtensionStore()
        let counter = SinkCounter()
        store.setReportSink { counter.n += 1 }
        store.connectionOpened(bundleID: B.firefoxBundleID)
        expectEqual(store.isConnected(bundleID: B.firefoxBundleID), true, "扩展存取: 连上算连着")
        store.ingest(song, bundleID: B.firefoxBundleID, now: now)
        store.ingest(report(position: 43.5, ageMs: 0), bundleID: B.firefoxBundleID, now: now)
        expectEqual(counter.n, 1, "扩展存取: 只有进度在走的报告不唤醒补查")
        store.ingest(report(probe: "1|1|1||", ageMs: 0), bundleID: B.firefoxBundleID, now: now)
        expectEqual(counter.n, 2, "扩展存取: 页面状态变了唤醒补查")
        expectEqual(store.report(forBundleID: B.firefoxBundleID, title: "Song", playing: true, now: now)?.probe, "1|1|1||",
                    "扩展存取: 同一标签页留最新一份")
        expectEqual(store.report(forBundleID: B.zenBundleID, title: "Song", playing: true, now: now), nil, "扩展存取: 按浏览器分开")
        store.remove(tab: 1, bundleID: B.firefoxBundleID)
        expectEqual(store.report(forBundleID: B.firefoxBundleID, title: "Song", playing: true, now: now), nil, "扩展存取: 标签页没了就删")
        store.ingest(song, bundleID: B.firefoxBundleID, now: now)
        store.connectionOpened(bundleID: B.firefoxBundleID)
        store.connectionClosed(bundleID: B.firefoxBundleID)
        expectEqual(store.report(forBundleID: B.firefoxBundleID, title: "Song", playing: true, now: now) != nil, true,
                    "扩展存取: 还有别的连接时留着报告")
        expectEqual(store.hasPlayingReport(bundleID: B.firefoxBundleID, platform: "youtubeMusic", now: now), true,
                    "扩展存取: 有 YouTube Music 页在放")
        expectEqual(store.hasPlayingReport(bundleID: B.firefoxBundleID, platform: "spotifyWeb", now: now), false,
                    "扩展存取: 没有 Spotify 页在放就不去读它的进度")
        store.connectionClosed(bundleID: B.firefoxBundleID)
        expectEqual(store.isConnected(bundleID: B.firefoxBundleID), false, "扩展存取: 连接都断了算没连")
        expectEqual(store.report(forBundleID: B.firefoxBundleID, title: "Song", playing: true, now: now), nil,
                    "扩展存取: 连接都断了清掉报告")
    }

    // ---- 扩展源码与 App 判据的契约 ----
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    func file(_ path: String) -> String { (try? String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let content = file("browser-extension/firefox/content.js")
    let spotifyContent = file("browser-extension/firefox/content-spotify.js")
    let background = file("browser-extension/firefox/background.js")
    let manifestText = file("browser-extension/firefox/manifest.json")
    let appScripts = YouTubeMusicAdProbe.probeJS
        + (BrowserPositionProbe.filledSiteScript(platformID: "youtubeMusic", expectedDuration: 0) ?? "")
    for marker in ["ad-showing", ".ytp-ad-badge, .ytp-ad-simple-ad-badge, .ytp-ad-text, .ytp-ad-preview-container",
                   ".ytp-ad-simple-ad-badge, .ytp-ad-badge", "browse/MPREb", "ytmusic-player-queue-item", "getPlayerResponse",
                   ".time-info", "ytmusic-miniplayer .ytMusicMiniPlayerTimeInfo"] {
        expectEqual(appScripts.contains(marker), true, "扩展契约: App 探针里有「\(marker)」")
        expectEqual(content.contains(marker), true, "扩展契约: 内容脚本读同一个「\(marker)」")
    }
    for suffix in [" | YouTube Music", " - YouTube Music"] {
        expectEqual(YouTubeMusicAdProbe.titleGuardJS.contains(suffix) && content.contains(suffix), true,
                    "扩展契约: 标题去后缀同一份「\(suffix)」")
    }
    expectEqual(background.contains("const PORT = \(B.port);"), true, "扩展契约: 后台连的端口跟 App 一致")
    expectEqual(background.contains("/bridge"), true, "扩展契约: 后台连的路径跟 App 一致")
    expectEqual(background.contains("const PROTOCOL_VERSION = \(B.protocolVersion);"), true, "扩展契约: 协议版本跟 App 一致")
    expectEqual(background.contains("sender.tab ? sender.tab.id : message.page") && content.contains("page: PAGE_ID"), true,
                "扩展契约: 拿不到 sender.tab 时(Zen)退回内容脚本自己的页面编号")
    let manifest = (try? JSONSerialization.jsonObject(with: Data(manifestText.utf8))) as? [String: Any]
    let csp = (manifest?["content_security_policy"] as? [String: Any])?["extension_pages"] as? String
    expectEqual(csp.map { !$0.contains("upgrade-insecure-requests") && $0.contains("script-src 'self'") }, true,
                "扩展契约: 扩展页 CSP 不带 upgrade-insecure-requests(否则 ws://127.0.0.1 被升级成 wss 连不上)")
    let scriptList = (manifest?["content_scripts"] as? [[String: Any]]) ?? []
    expectEqual(scriptList.map { ($0["matches"] as? [String]) ?? [] }, [["https://music.youtube.com/*"], ["https://open.spotify.com/*"]],
                "扩展契约: 内容脚本只注入 YouTube Music 和 Spotify 网页版")
    expectEqual(scriptList.map { ($0["js"] as? [String]) ?? [] }, [["content.js"], ["content-spotify.js"]], "扩展契约: 两个网站各一个内容脚本")
    expectEqual(Set((manifest?["host_permissions"] as? [String]) ?? []), ["https://music.youtube.com/*", "https://open.spotify.com/*"],
                "扩展契约: 网站权限只有这两个")
    expectEqual(B.supportedPlatformIDs, ["youtubeMusic", "spotifyWeb"], "扩展契约: App 认的平台跟内容脚本一致")
    let gecko = ((manifest?["browser_specific_settings"] as? [String: Any])?["gecko"] as? [String: Any])
    expectEqual(gecko?["id"] as? String, "lyrimuse-bridge@yudaotor.me", "扩展契约: 扩展 ID 固定(扩展商店按它认同一个扩展)")
    expectEqual(manifest?["default_locale"] as? String, "en", "扩展契约: 默认语言英文")
    expectEqual(sourceHas(content, "elapsed: ti.elapsed,") && sourceHas(content, "const cur = toSecs(parts[0]);"), true,
                "扩展契约: 内容脚本报进度文字的已播秒数(App 拿它校验 currentTime)")
    expectEqual(sourceHas(background, "} else if (!retryTimer) {"), true, "扩展契约: 没连上时等退避计时器,不是每份读数都重连")
    expectEqual(sourceHas(background, "const stable = connected && Date.now() - openedAt >= STABLE_CONNECTION_MS;")
                    && sourceHas(background, "if (stable) retryIndex = 0;"), true,
                "扩展契约: 连上不满 10 秒就断的不重置退避")
    expectEqual(sourceHas(background, "else if (openedAt && !connected) rejectedCount += 1;")
                    && sourceHas(background, "const delay = rejectedCount >= REJECTED_LIMIT"), true,
                "扩展契约: 握完手就被拒收连着几次,改成一分钟才重连")
    expectEqual(sourceHas(sourceBody("function onSocketMessage(event)", in: background), #"if (message.type === "welcome") {"#)
                    && !sourceHas(sourceBody("ws.onopen = async () => {", in: background), "connected = true;")
                    && sourceHas(sourceBody("ws.onopen = async () => {", in: background), "}, WELCOME_FALLBACK_MS);"), true,
                "扩展契约: App 回 welcome(或发完 hello 3 秒后连接还开着)才算连上,发完 hello 不算")
    expectEqual(sourceHas(file("lyrimuse/Sources/lyrimuse/Settings/BrowserExtensionServer.swift"),
                          #"if let welcome = SafeSerialization.jsonData(["type": "welcome"]) { connection.sendText(welcome) }"#), true,
                "扩展通道: 认出浏览器后回 welcome")
    expectEqual(sourceHas(sourceBody("async function restoreTab(", in: background),
                          "if (!sw || sw.windowId !== windowId || sw.previous !== previousTab || sw.ad !== adTab) return \"SKIP\";")
                    && sourceHas(sourceBody("async function restoreTab(", in: background), "lastSwitch = null;"), true,
                "扩展契约: 切回标签页只认最近一次切出来的那一组,用一次作废(不让连上来的一方切任意标签页)")
    expectEqual(sourceHas(background, #"const WRITE_COMMANDS = new Set(["ytmSetLike", "ytmSetMode", "ytmSetVolume"]);"#)
                    && sourceHas(sourceBody("async function answersInOrder(", in: background),
                                 "if (!loads && !WRITE_COMMANDS.has(action)) return Promise.all(")
                    && sourceHas(background, #"const LOAD_COMMANDS = new Set(["spotifyTranscriptLoad"]);"#), true,
                "扩展契约: 只读命令各标签页同时问,写命令、加载命令一页一页来")
    expectEqual(!background.contains("\nconnect();") && sourceHas(background, "browser.runtime.onInstalled.addListener(() => connect());")
                    && sourceHas(sourceBody("function listenForRemovedTabs()", in: background), "browser.tabs.onRemoved.addListener("), true,
                "扩展契约: 后台被叫醒不主动连,关标签页的监听不写在顶层(不然关任何标签页都叫醒后台)")
    expectEqual(sourceHas(content, "const fn = Object.hasOwn(COMMANDS, message.action) ? COMMANDS[message.action] : null;")
                    && sourceHas(file("browser-extension/firefox/content-spotify.js"),
                                 "const fn = Object.hasOwn(SP_COMMANDS, message.action) ? SP_COMMANDS[message.action] : null;"), true,
                "扩展契约: 命令表只认自己的名字,不顺着原型链")
    let consent = ((gecko?["data_collection_permissions"] as? [String: Any])?["required"] as? [String]) ?? []
    expectEqual(consent, ["websiteContent"], "扩展契约: 数据收集声明「网站内容」(交给本机 App 的同样算传输)")
    expectEqual(sourceHas(file("browser-extension/firefox/popup.js"), "browser.permissions.contains({ origins: ORIGINS })"), true,
                "扩展契约: 面板查网站访问权限,被撤了给授权按钮")
    expectEqual(sourceHas(background, "if (socket !== ws || ws.readyState !== WebSocket.OPEN) return;"), true,
                "扩展契约: 等 hello 期间连接断了不再标成已连接")
    expectEqual(sourceHas(background, "browser.runtime.onStartup.addListener(() => connect());"), true,
                "扩展契约: 浏览器启动时连一次")
    expectEqual(sourceHas(sourceBody("function scheduleRetry()", in: background), "pruneStale();"), true,
                "扩展契约: 重试前丢掉过期读数(Zen 里关了的标签页收不到 onRemoved)")
    let axPress = file("lyrimuse/Sources/LyrimuseCore/Local/AccessibilitySkipPress.swift")
    expectEqual(sourceHas(axPress, "for round in 0 ..< (justActivated ? geckoWarmupRounds : 1) where webArea == nil {")
                    && sourceHas(axPress, "if round > 0, hasAnyWebArea(appElement) { break }"), true,
                "AX 按键: 只在刚给 Firefox 系进程打开辅助功能时等建树,标签页不在前台不白等(切页后的重试会被放大)")
    expectEqual(sourceHas(file("lyrimuse/Sources/lyrimuse/UI/YouTubeMusicAdSkipCenter.swift"),
                          "PearDesktopAdSkip.releaseTree()\n                    AccessibilitySkipPress.releaseGeckoAccessibility()")
                    && sourceHas(sourceBody("public static func releaseGeckoAccessibility() {", in: axPress), "kCFBooleanFalse"), true,
                "AX 按键: 广告态结束把给 Firefox 打开的辅助功能关回去(开着拖慢 Firefox、窗口管理工具挪窗口出动画)")
    let probeSource = file("lyrimuse/Sources/LyrimuseCore/Local/BrowserPositionProbe.swift")
    let fromExtension = sourceBody("private func readFromExtension(", in: probeSource)
    expectEqual(sourceHas(fromExtension, "if let changed = trackChangedAt, reading.readAt < changed { return }")
                && sourceHas(fromExtension, "isPrecise: reading.isPrecise)"), true,
                "扩展接线: 换歌之前的报告不用,精度按读数自己的")
    expectEqual(sourceHas(fromExtension, "if let art = KasetPlayerInfo.coverArtworkURL(report.artwork) {")
                && sourceHas(fromExtension, "pageVideoFrameSink?(key, frame)"), true,
                "扩展接线: 封面同 parseReading,只交曲库专辑图,MV 截图只给 Discord 兜底")
    // 扩展里移植的读法跟 App 注入的 JS 认同一批页面标记(哪边改了选择器另一边就红)。
    let controlsJS = YouTubeMusicWebControls.readJS(title: "x") + YouTubeMusicWebControls.setModeJS(.repeatAll, title: "x", force: false)
        + YouTubeMusicWebControls.setLikeJS(liked: true, title: "x", force: false) + YouTubeMusicWebControls.setVolumeJS(50, title: "x", force: false)
    for marker in ["ytmusic-like-button-renderer", "#volume-slider", "repeat-mode", "shuffle-on", ".ytmusicPlayerControlsRepeatButton button",
                   ".ytmusicPlayerControlsShuffleButton button", "like-button-view-model button", "slider-shape input#slider",
                   "yt-icon-button.repeat", "yt-icon-button.shuffle", "#button-shape-like button", "like-status", "aria-pressed",
                   "getState", "repeatMode", "shuffleEnabled", "PAUSED:SKIP", "STEP:"] {
        expectEqual(controlsJS.contains(marker) && content.contains(marker), true, "扩展契约: 网页控制两边都认「\(marker)」")
    }
    let skipJS = YouTubeMusicAdSkipper.skipJS + YouTubeMusicAdSkipper.verifyJS + BrowserTabFocus.adTabJS
    for marker in [".ytp-skip-ad-button", ".ytp-ad-skip-button-modern", ".ytp-ad-skip-button", ".ytp-ad-skip-button-slot button",
                   ".ytp-ad-skip-button-container button", ".ytp-skip-ad button", "button[id^=skip-button]",
                   ".ytp-ad-preview-text-modern, .ytp-preview-ad__text, .ytp-ad-preview-text, .ytp-ad-preview-container",
                   ".ytp-ad-simple-ad-badge, .ytp-ad-badge", "SKIPPABLE|", "NOTYET|", "STILL|", "CLEAR"] {
        expectEqual(skipJS.contains(marker) && content.contains(marker), true, "扩展契约: 跳广告门槛两边都认「\(marker)」")
    }
    for marker in ["ytmusic-player-queue-item", "#counterpart-renderer", "watchEndpointMusicConfig", "longBylineText", "lengthText", "MPREb"] {
        expectEqual(PlayerQueryServer.youTubeMusicQueueCoreJS.contains(marker) && content.contains(marker), true,
                    "扩展契约: YouTube Music 队列两边都认「\(marker)」")
    }
    let spotifySite = BrowserPositionProbe.filledSiteScript(platformID: "spotifyWeb", expectedDuration: 0) ?? ""
    let coverSelector = "[data-testid=now-playing-widget] img[data-testid=cover-art-image], [data-testid=now-playing-widget-v2] img[data-testid=cover-art-image]"
    expectEqual(spotifySite.contains(coverSelector) && spotifyContent.contains(coverSelector), true, "扩展契约: Spotify 封面同一个选择器")
    expectEqual(spotifyContent.contains(SpotifyWebAdProbe.nowPlayingWidgetSelector), true, "扩展契约: Spotify 正在播放那块同一个选择器")
    for marker in ["ad-controls", "context-item-info-ad-subtitle", "ad-countdown-timer", "ad-link"] {
        expectEqual(SpotifyWebAdProbe.probeJS.contains(marker) && spotifyContent.contains(marker), true, "扩展契约: Spotify 广告两边都认「\(marker)」")
    }
    for marker in ["playback-position", "playback-duration", "positionAsOfTimestamp", "isBuffering", "spotify:track:", "__reactFiber"] {
        expectEqual(spotifySite.contains(marker) && spotifyContent.contains(marker), true, "扩展契约: Spotify 进度两边都认「\(marker)」")
    }
    for marker in ["getQueue", "nextUp", "queued", "nextItems", "t.duration && t.duration.milliseconds"] {
        expectEqual(PlayerQueryServer.spotifyWebQueueCoreJS.contains(marker) && spotifyContent.contains(marker), true,
                    "扩展契约: Spotify 队列两边都认「\(marker)」")
    }
    // 页面上的数组(经 wrappedJSObject 拿到)直接 for…of / map 会失败,整条命令回 NOTFOUND(实测队列读不出、新版播放条补不上专辑)。
    expectEqual(content.components(separatedBy: "const runs = Array.from((d.longBylineText && d.longBylineText.runs) || []);").count - 1, 2,
                "扩展契约: 队列和新版播放条专辑读 byline 时先把页面数组 Array.from 拷过来")
    expectEqual(content.contains("o.runs.map(") || content.contains("= (d.longBylineText && d.longBylineText.runs) || []"), false,
                "扩展契约: 不直接遍历页面数组")
    expectEqual(sourceHas(background, "if (socket !== ws || ws.readyState !== WebSocket.CONNECTING || watchdogTries >= CONNECT_WATCHDOG_TRIES) return;"),
                true, "扩展契约: 连接卡在正在连就关掉重连(LibreWolf 刚启动时第一条连接挂 20 多秒)")
    expectEqual(spotifyContent.contains("const SP_TRANSCRIPT_MAX_CHARS = \(SpotifyWebEpisodeProbe.maxTranscriptChars);"), true,
                "扩展契约: Spotify 文字稿两边同一个上限")
    let framePayload = file("lyrimuse/Sources/lyrimuse/Settings/BrowserExtensionServer.swift")
        .components(separatedBy: "static let maxFramePayload = ").dropFirst().first?.prefix { $0 != "\n" }
    expectEqual(framePayload.map(String.init), "4 * 1024 * 1024", "扩展通道: 一帧的上限")
    expectEqual(SpotifyWebEpisodeProbe.maxTranscriptChars * 3 < 4 * 1024 * 1024, true, "扩展通道: 全是汉字的最长文字稿也装得进一帧")
    // App 发的命令名扩展里都有实现。
    let commandTable = content.components(separatedBy: "const COMMANDS = {").dropFirst().first?.components(separatedBy: "}").first ?? ""
    for name in ["ytmRead", "ytmSetMode", "ytmSetLike", "ytmSetVolume", "ytmSkipGate", "ytmSkipVerify", "ytmAdTab", "ytmQueue"] {
        expectEqual(commandTable.contains(name), true, "扩展契约: YouTube Music 内容脚本有命令 \(name)")
    }
    let spotifyTable = spotifyContent.components(separatedBy: "const SP_COMMANDS = {").dropFirst().first?.components(separatedBy: "}").first ?? ""
    for name in ["spotifyAd", "spotifyProbe", "spotifyQueue", "spotifyEpisode", "spotifyTranscript", "spotifyTranscriptLoad",
                 "spotifyTranscriptUnload"] {
        expectEqual(spotifyTable.contains(name), true, "扩展契约: Spotify 内容脚本有命令 \(name)")
    }
    for name in ["reveal", "focusAdTab", "restoreTab"] {
        expectEqual(background.contains("case \"\(name)\":"), true, "扩展契约: 后台自己处理命令 \(name)")
    }
    let appSources = ["YouTubeMusicWebControls", "YouTubeMusicAdSkipper", "BrowserTabFocus", "SpotifyWebAdProbe", "BrowserPositionProbe",
                      "SpotifyWebEpisodeProbe", "SpotifyWebTranscriptLoader", "PlayerQueryServer"].map { file("lyrimuse/Sources/LyrimuseCore/Local/\($0).swift") }.joined()
    for name in ["ytmRead", "ytmSetMode", "ytmSetLike", "ytmSetVolume", "ytmSkipGate", "ytmSkipVerify", "ytmQueue", "spotifyAd", "spotifyProbe",
                 "spotifyQueue", "spotifyEpisode", "spotifyTranscript", "spotifyTranscriptLoad", "spotifyTranscriptUnload", "reveal", "focusAdTab", "restoreTab"] {
        expectEqual(appSources.contains("\"\(name)\""), true, "扩展契约: App 发命令 \(name)")
    }
    expectEqual(sourceHas(sourceBody("async function runInTabs(host, action, args)", in: background), #"if (r.indexOf("PAUSED:") === 0) {"#)
                && sourceHas(background, "return tabs.filter((t) => t.active).concat(tabs.filter((t) => !t.active));"), true,
                "扩展契约: 命令挑标签页、合并结果同 BrowserTabProbeScript.build(先当前标签页,暂停页记备选)")
    let pairing = file("lyrimuse/Sources/lyrimuse/Settings/BrowserPairing.swift")
    expectEqual(sourceHas(pairing, "let viaExtension = BrowserExtensionBridge.supports(platformID: platformID)"), true,
                "扩展接线: 扩展读不了的平台卡片里不列 Firefox 系浏览器")
    expectEqual(sourceHas(background, #"if (message.kind === "status") return settledStatus();"#)
                && sourceHas(sourceBody("function settledStatus()", in: background), "connect();"), true,
                "扩展契约: 面板问状态时没连着先重连、等一会儿再答(后台刚被叫醒时连接还在建)")
    let portability = file("lyrimuse/Sources/lyrimuse/Settings/ConfigPortability.swift")
    let machineLocal = portability.range(of: "private static let machineLocalDefaultsKeys").flatMap { a in
        portability.range(of: "\n    ]", range: a.upperBound..<portability.endIndex).map { portability[a.upperBound..<$0.lowerBound] }
    } ?? ""
    expectEqual(sourceHas(machineLocal, "BrowserExtensionBridge.lastSeenDefaultsKey,"), true,
                "扩展状态: 最近连上的时刻是这台机器的,不随配置搬家")
    expectEqual(sourceHas(machineLocal, "BrowserExtensionBridge.installHintedDefaultsKey,"), true,
                "装扩展提醒: 提醒过哪些浏览器是这台机器的,不随配置搬家")

    // 放歌时提醒装扩展:Firefox 系、有歌手、观察够新、没见过扩展、没提醒过,五样都要。
    let hintNow = Date(timeIntervalSince1970: 2_000_000)
    func hint(gecko: Bool = true, artist: String = "Taylor Swift", age: TimeInterval = 1,
              status: B.ExtensionStatus = .missing, hinted: Bool = false) -> Bool {
        B.shouldHintInstall(isExtensionBrowser: gecko, artist: artist, observedAt: hintNow.addingTimeInterval(-age),
                            now: hintNow, status: status, alreadyHinted: hinted)
    }
    expectEqual(hint(), true, "装扩展提醒: Firefox 系浏览器在放、没见过扩展就提醒")
    expectEqual(hint(gecko: false), false, "装扩展提醒: 不是 Firefox 系不提醒")
    expectEqual(hint(artist: "  "), false, "装扩展提醒: 没有歌手(多半不是歌)不提醒")
    expectEqual(hint(age: B.installHintFreshWindow + 1), false, "装扩展提醒: 观察旧了不提醒")
    expectEqual(hint(status: .installed), false, "装扩展提醒: 装过(只是挂起)不提醒")
    expectEqual(hint(status: .connected), false, "装扩展提醒: 连着不提醒")
    expectEqual(hint(hinted: true), false, "装扩展提醒: 每个浏览器只提一次")

    let unknownNotifier = file("lyrimuse/Sources/lyrimuse/Settings/UnknownPlayerNotifier.swift")
    expectEqual(sourceHas(unknownNotifier, "center.setNotificationCategories([category, BrowserExtensionNotifier.category])")
                    && sourceHas(unknownNotifier, "if category == BrowserExtensionNotifier.categoryID {"), true,
                "装扩展提醒: 按钮登记在同一张类别表里(整表替换),点通知按类别分流到它")
    let extNotifier = file("lyrimuse/Sources/lyrimuse/Settings/BrowserExtensionNotifier.swift")
    let getBody = sourceBody("static func getExtension(for bundleID: String) {", in: extNotifier)
    expectEqual(sourceHas(getBody, "BrowserExtensionServer.openAddonPage(in: bundleID)") && !sourceHas(getBody, "trustAndPair"), true,
                "装扩展提醒: 点了只在那个浏览器里打开商店,不配对不信任(没装的话浏览器会白白留在信任名单里)")
    let serverSource = file("lyrimuse/Sources/lyrimuse/Settings/BrowserExtensionServer.swift")
    expectEqual(sourceHas(sourceBody("fileprivate func identified(", in: serverSource), "guard firstTime else { return }")
                    && sourceHas(sourceBody("fileprivate func identified(", in: serverSource), "BrowserPairing.trustAndPair(bundleID, platformID: platformID)"), true,
                "扩展通道: 扩展第一次连上时把浏览器配给各网站(装了扩展却没配对时什么都不显示)")
    expectEqual([file("lyrimuse/Sources/lyrimuse/OnboardingView.swift"), file("lyrimuse/Sources/lyrimuse/SettingsView.swift")]
                    .allSatisfy { sourceHas($0, "BrowserExtensionServer.openAddonPage(in: bundleID)") && !sourceHas($0, "ExternalOpener.open(BrowserExtensionBridge.addonPageURL)") }, true,
                "获取扩展: 引导、设置都在目标浏览器里打开商店页(默认浏览器是 Safari 的人装不进 Firefox)")
    expectEqual(sourceHas(file("lyrimuse/Sources/lyrimuse/AppDelegate.swift"), "BrowserExtensionNotifier.shared.start()"), true,
                "装扩展提醒: 启动时开始盯")
    // `NSWorkspace.runningApplications` 只许在主线程上读(02 章决策 463):Core 里一处都不许有,App 里只许这几个主线程上读的文件。
    let sources = "lyrimuse/Sources/"
    let mainThreadReaders: Set<String> = [
        "lyrimuse/AppDelegate.swift", "lyrimuse/StorageMigrationRunner.swift", "lyrimuse/MenuBar/MenuBarCenterLyrics.swift",
        "lyrimuse/Settings/PlayerQuitWatcher.swift", "lyrimuse/TouchBar/TouchBarAvailability.swift",
    ]
    var tableReaders: Set<String> = []
    for target in ["LyrimuseCore", "LyrimuseOrnament", "lyrimuse", "lyrics-romanize", "lyrics-translate"] {
        for name in FileManager.default.enumerator(atPath: repo.appendingPathComponent(sources + target).path)?.allObjects as? [String] ?? []
        where name.hasSuffix(".swift") {
            let text = file(sources + target + "/" + name)
            guard sourceBytes(text, contain: ".runningApplications") else { continue }
            let reads = text.split(separator: "\n").contains { line in
                !line.drop { $0 == " " }.hasPrefix("//") && line.range(of: #"\.runningApplications\b(?!\()"#, options: .regularExpression) != nil
            }
            if reads { tableReaders.insert(target + "/" + name) }
        }
    }
    expectEqual(tableReaders, mainThreadReaders, "在跑的 App 表: 只在主线程上读,后台一律按内核进程表取(KVO 观察着它时后台读会崩)")
    let watchLaunches = sourceBody("func watchBrowserLaunches() {", in: serverSource)
    expectEqual(sourceHas(file("lyrimuse/Sources/lyrimuse/AppDelegate.swift"), "BrowserExtensionServer.shared.watchBrowserLaunches()")
                    && sourceHas(watchLaunches, "NSWorkspace.didLaunchApplicationNotification")
                    && sourceHas(watchLaunches, "guard GeckoBrowsers.isFirefoxCompatible(bundleID) else { return }")
                    && sourceHas(watchLaunches, "BrowserExtensionServer.shared.startIfNeeded(browserLaunched: true)")
                    && sourceHas(sourceBody("func startIfNeeded(browserLaunched: Bool = false) {", in: serverSource),
                                 "guard browserLaunched || !BrowserExtensionBridge.browserBundleIDs().isEmpty else { return }"), true,
                "扩展通道: 运行中才装上、启动时没在跑的 Firefox 系浏览器一启动就开始监听,不用重开 Lyrimuse")
    let onboarding = file("lyrimuse/Sources/lyrimuse/OnboardingView.swift")
    expectEqual(sourceHas(onboarding, "ForEach(viaExtension, id: \\.self) { extensionRow(bundleID: $0) }")
                    && sourceHas(onboarding, "if paired.contains(where: { !BrowserExtensionBridge.isExtensionBrowser($0) && !BrowserAutomationPermission.blocksPageReading(bundleID: $0) }) {"), true,
                "首启引导: 选了 Firefox 系的每个一行扩展状态,选了要授权的才提系统授权")
}
