import Foundation
import LyrimuseCore

// Firefox 系浏览器扩展通道(`BrowserExtensionBridge` / `BrowserExtensionStore`):消息解析、源判定、挑标签页、
// 报告当成两个探针的读数,以及扩展源码跟 App 判据的契约。见 02 章决策 365。
private typealias B = BrowserExtensionBridge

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
    expectEqual(B.bundleID(forBrowserName: "Firefox", zen: false), B.firefoxBundleID, "扩展通道: Firefox 认成 Firefox")
    expectEqual(B.bundleID(forBrowserName: "Firefox", zen: true), B.zenBundleID, "扩展通道: 带 zen 字段认成 Zen")
    expectEqual(B.bundleID(forBrowserName: "Thunderbird", zen: false), nil, "扩展通道: 认不出的浏览器不收")
    expectEqual(B.isExtensionBrowser("org.mozilla.firefox"), true, "扩展通道: Firefox 走扩展")
    expectEqual(B.isExtensionBrowser("com.google.Chrome"), false, "扩展通道: Chrome 不走扩展")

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
                .hello(B.Hello(version: 1, browserName: "Firefox", zen: true)), "扩展通道: 解 hello")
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
    expectEqual(B.supports(platformID: "spotifyWeb"), false, "扩展通道: 不支持 Spotify 网页版")
    expectEqual(decode(#"{"type":"gone","tab":3}"#), .gone(tab: 3), "扩展通道: 解 gone")
    expectEqual(decode(#"{"type":"future"}"#), nil, "扩展通道: 不认识的类型不认、不报错")
    expectEqual(decode("not json"), nil, "扩展通道: 不是 JSON 不认")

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
    let scripts = (manifest?["content_scripts"] as? [[String: Any]])?.first
    expectEqual(scripts?["matches"] as? [String], ["https://music.youtube.com/*"], "扩展契约: 内容脚本只注入 YouTube Music")
    let gecko = ((manifest?["browser_specific_settings"] as? [String: Any])?["gecko"] as? [String: Any])
    expectEqual(gecko?["id"] as? String, "lyrimuse-bridge@yudaotor.me", "扩展契约: 扩展 ID 固定(扩展商店按它认同一个扩展)")
    expectEqual(manifest?["default_locale"] as? String, "en", "扩展契约: 默认语言英文")
    expectEqual(sourceHas(content, "elapsed: ti.elapsed,") && sourceHas(content, "const cur = toSecs(parts[0]);"), true,
                "扩展契约: 内容脚本报进度文字的已播秒数(App 拿它校验 currentTime)")
    expectEqual(sourceHas(background, "} else if (!retryTimer) {"), true, "扩展契约: 没连上时等退避计时器,不是每份读数都重连")
    expectEqual(sourceHas(background, "if (connected && Date.now() - openedAt >= STABLE_CONNECTION_MS) retryIndex = 0;"), true,
                "扩展契约: 连上不满 10 秒就断的不重置退避")
    expectEqual(sourceHas(background, "if (socket !== ws || ws.readyState !== WebSocket.OPEN) return;"), true,
                "扩展契约: 等 hello 期间连接断了不再标成已连接")
    expectEqual(sourceHas(background, "browser.runtime.onStartup.addListener(() => connect());"), true,
                "扩展契约: 浏览器启动时连一次")
    expectEqual(sourceHas(sourceBody("function scheduleRetry()", in: background), "pruneStale();"), true,
                "扩展契约: 重试前丢掉过期读数(Zen 里关了的标签页收不到 onRemoved)")
    let probeSource = file("lyrimuse/Sources/LyrimuseCore/Local/BrowserPositionProbe.swift")
    let fromExtension = sourceBody("private func readFromExtension(", in: probeSource)
    expectEqual(sourceHas(fromExtension, "if let changed = trackChangedAt, reading.readAt < changed { return }")
                && sourceHas(fromExtension, "isPrecise: reading.isPrecise)"), true,
                "扩展接线: 换歌之前的报告不用,精度按读数自己的")
    expectEqual(sourceHas(fromExtension, "if let art = KasetPlayerInfo.coverArtworkURL(report.artwork) {")
                && sourceHas(fromExtension, "pageVideoFrameSink?(key, frame)"), true,
                "扩展接线: 封面同 parseReading,只交曲库专辑图,MV 截图只给 Discord 兜底")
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
}
