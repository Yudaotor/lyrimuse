import LyrimuseCore
import Foundation

// 诊断脱敏 / 备份发现 / 导入策略 / 安全写文件 / launchd / 进程。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里(顺序执行,失败只计
// 数不中断)。要开新的一组见 main.swift 顶部说明。

private typealias A = EnrichTitleAliases
private typealias C = MainThreadCPU
private typealias Dog = MainThreadWatchdog
private typealias G = GitHubStars
private typealias H = DiagnosticsHealthCheck
private typealias L = EngineLivenessTracker
private typealias M = HangMemory
private typealias R = LogRedactor
private typealias S = MainThreadWatchdog.SampleState
private typealias T = MainThreadThrottle
private typealias Sched = HangScheduling

private final class SpinFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var port: mach_port_t = 0
    var stop: Bool {
        get { lock.withLock { stopped } }
        set { lock.withLock { stopped = newValue } }
    }
}
private typealias W = MainThreadWatchdog

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

private final class Slot: @unchecked Sendable {
    let done = DispatchSemaphore(value: 0)
    var value: Int?
}

// 接线:真的投探测、主线程执行到、报事件。间隔与阈值调短,事件交给回调(不记日志、不采样)。
// 空闲那段要比卡顿阈值短一截:机器被别的编译占满时主线程晚几百毫秒才执行到探测是常事,
// 空闲窗口长过阈值就会把这种调度延迟当成卡顿报出来。
// 停顿和收尾都等事件、不按固定时长(15 章决策 150):事件经看门狗自己的队列交出,机器忙时晚多久没有上限,
// 按时长切的窗口会把上一例迟到的事件算进下一例。
private final class EventBox: @unchecked Sendable {
    private let lock = NSLock()
    private let arrived = DispatchSemaphore(value: 0)
    private var items: [MainThreadWatchdog.Tracker.Event] = []
    func append(_ event: MainThreadWatchdog.Tracker.Event) {
        lock.lock(); items.append(event); lock.unlock()
        arrived.signal()
    }
    var events: [MainThreadWatchdog.Tracker.Event] { lock.lock(); defer { lock.unlock() }; return items }
    /// 当前线程干等(不跑 run loop,主线程上调就是让主线程卡住),直到 `done` 成立或过了 `timeout` 秒。
    func block(until done: ([MainThreadWatchdog.Tracker.Event]) -> Bool, timeout: TimeInterval) {
        let deadline = DispatchTime.now() + timeout
        while !done(events), arrived.wait(timeout: deadline) == .success {}
    }
}

@MainActor
func runOpsDiagnosticsTests() {
    stallEvidenceChecks()
    playerReportingDiagnosticsChecks()
    permissionDiagnosticsChecks()
    accessibilityAccessChecks()
    screenGeometryReportChecks()
    // ---- LogRedactor(诊断包脱敏) ----
    //
    // 这一组断言守的是一条会被贴进公开 GitHub issue 的输出:实测坐实,诊断报告
    // 末尾附的引擎日志里带着 Last.fm API Key 原文。用例全部是合成的假密钥。
    do {
        print("\n== 诊断日志脱敏 ==")
        // 用例里的"密钥"都是合成串,长度贴着真实凭据(32/36/48)。
        let apiKey = "0123456789abcdef0123456789abcdef"
        let relayToken = "TTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTTT"
        let secrets = ["lastfmScrobbleAPIKey": apiKey, "stateRelayToken": relayToken]

        // 实测泄露的那一行的形状:Go *url.Error 把完整 URL 带进错误文本。
        let leaky = "2026/08/13 10:00:05 lastfmRecent: request failed: Get "
            + "\"https://ws.audioscrobbler.com/2.0/?method=user.getrecenttracks&user=someone&api_key=\(apiKey)\""
        let cleaned = R.redactAll(leaky, secrets: secrets)
        expectEqual(cleaned.contains(apiKey), false, "值级脱敏:日志里的 API Key 原文必须消失")
        expectEqual(cleaned.contains("<redacted:lastfmScrobbleAPIKey>"), true,
                    "脱敏后要留下字段名,排查时才知道那里原本是哪一项")
        expectEqual(cleaned.contains("user=someone"), true, "没登记的参数值(不在配置里的用户名)原样保留,否则报告没法读")
        // 配置里的用户名、网页中继地址登记进了值级脱敏(ConfigStore.secretsForRedaction):打掉,留字段名。
        let mine = "lastfmRecent: request failed: Get \"https://ws.audioscrobbler.com/2.0/?method=user.getrecenttracks&user=someone_mine\"; "
            + "relay write failed: Put \"https://np.example.me/state\"; api call rollup by_source=\"np.example.me=1\""
        let mineOut = R.redactAll(mine, secrets: ["lastfmUser": "someone_mine", "stateRelayURL": "https://np.example.me",
                                                  "stateRelayHost": "np.example.me"])
        expectEqual(mineOut.contains("someone_mine") || mineOut.contains("np.example.me"), false,
                    "值级脱敏: 配置里的用户名、中继地址打掉")
        expectEqual(mineOut.contains("user=<redacted:lastfmUser>") && mineOut.contains("<redacted:stateRelayURL>/state")
                    && mineOut.contains("<redacted:stateRelayHost>=1"), true,
                    "值级脱敏: 用户名、中继地址、只带主机名的那行都留下字段名")
        expectEqual(cleaned.contains("audioscrobbler.com"), true, "host 要保留")

        // 第二层:配置里已经没有这把旧 key 了(用户换过),值级脱敏命中不了,靠正则兜住。
        let rotated = "Get \"https://ws.audioscrobbler.com/2.0/?api_key=deadbeefdeadbeefdeadbeefdeadbeef\""
        expectEqual(R.redactAll(rotated, secrets: [:]).contains("deadbeef"), false,
                    "模式级脱敏:配置里已不存在的旧 key 也要打掉")

        // Bark 的 device key 长在 URL path 里,不是 query 参数——这是 alerter.go 那条尚未
        // 触发的同形状风险,两层都要能兜住。
        let bark = "notify push failed (platform=bark): Post \"https://api.day.app/SECRETDEVICEKEY123/t/b\": timeout"
        expectEqual(R.redactAll(bark, secrets: [:]).contains("SECRETDEVICEKEY123"), false,
                    "路径型凭据(Bark device key)必须打掉")
        expectEqual(R.redactAll(bark, secrets: [:]).contains("api.day.app"), true, "Bark 的 host 保留")

        // 互为子串的两个凭据:必须先替换长的,否则长的会被切碎、漏出一截原文。
        let nested = "a=\(relayToken) b=\(relayToken + "SUFFIX")"
        let both = R.redact(nested, secrets: ["short": relayToken, "long": relayToken + "SUFFIX"])
        expectEqual(both.contains("SUFFIX"), false, "长短凭据互为前缀时,长的不能被切碎留下尾巴")

        // 过短的配置值不参与字面替换,否则普通日志词会被打成马赛克。
        let short = R.redact("platform=bark and the bark failed", secrets: ["notificationPlatform": "bark"])
        expectEqual(short.contains("bark and the bark"), true, "过短的配置值不该参与值级替换")

        expectEqual(R.redactAll("nothing sensitive here", secrets: secrets),
                    "nothing sensitive here", "干净的行原样返回")

        // 其余凭据长在路径里的推送平台。
        let telegram = "Post \"https://api.telegram.org/bot123456789:AAHfakeFAKEfake/sendMessage\": timeout"
        expectEqual(R.redactAll(telegram, secrets: [:]).contains("AAHfake"), false, "路径型凭据: Telegram 机器人 token 打掉")
        expectEqual(R.redactAll(telegram, secrets: [:]).contains("api.telegram.org/bot<redacted>/sendMessage"), true,
                    "路径型凭据: Telegram 只打 token 那一段")
        let discord = "Post \"https://discord.com/api/webhooks/1234567890/FakeWebhookToken_abc\": 404"
        expectEqual(R.redactAll(discord, secrets: [:]).contains("FakeWebhookToken"), false, "路径型凭据: Discord webhook token 打掉")
        expectEqual(R.redactAll(discord, secrets: [:]).contains("webhooks/1234567890/"), true, "路径型凭据: Discord 的 id 保留")
        let slack = "Post \"https://hooks.slack.com/services/T0FAKE123/B0FAKE456/FakeSlackHookSecret0123\": 404"
        expectEqual(R.redactAll(slack, secrets: [:]).contains("FakeSlackHookSecret"), false, "路径型凭据: Slack webhook 密钥打掉")
        expectEqual(R.redactAll(slack, secrets: [:]).contains("services/T0FAKE123/B0FAKE456/<redacted>"), true,
                    "路径型凭据: Slack 的工作区、频道 ID 保留")
        // 查询参数按词根认(跟引擎 logscrub.go 同一条):固定名单里没有的 client_secret、refresh_token。
        let oauth = "Get \"https://example.com/cb?client_secret=CS123456&refresh_token=RT123456&state=ok\""
        let oauthOut = R.redactAll(oauth, secrets: [:])
        expectEqual(oauthOut.contains("CS123456") || oauthOut.contains("RT123456"), false, "查询参数: 按词根认 client_secret / refresh_token")
        expectEqual(oauthOut.contains("state=ok"), true, "查询参数: 不含词根的照样保留")
        expectEqual(R.redactAll("worker exited signal=15 design=flat", secrets: [:]), "worker exited signal=15 design=flat",
                    "裸 名=值 不按词根认:signal= / design= 这类普通日志词不打")
        let json = #"{"api_key":"JSONKEY123456","key":"周杰伦|晴天|叶惠美"}"#
        let jsonOut = R.redactAll(json, secrets: [:])
        expectEqual(jsonOut.contains("JSONKEY123456"), false, "JSON: \"api_key\" 的值打掉")
        expectEqual(jsonOut.contains("周杰伦|晴天|叶惠美"), true, "JSON: 缓存 key 不是凭据,保留")
        expectEqual(R.redactAll("Authorization: Token LBTOKEN-123456", secrets: [:]).contains("LBTOKEN"), false,
                    "请求头: ListenBrainz 的 Authorization: Token 打掉")
        // 用户粘贴的 token 带尾随换行,日志里是去掉之后的那串。
        expectEqual(R.redact("token in log: \(relayToken)", secrets: ["stateRelayToken": relayToken + "\n"]).contains(relayToken), false,
                    "值级脱敏: 配置值先去首尾空白再匹配")

        // 家目录换成 ~,只换路径。
        let home = "/Users/ann"
        expectEqual(R.redactHomePath("lyrics dir /Users/ann/Music/lyrics, config /Users/ann", home: home),
                    "lyrics dir ~/Music/lyrics, config ~", "家目录: 路径里的家目录换成 ~")
        expectEqual(R.redactHomePath("other user /Users/anna/x", home: home), "other user /Users/anna/x",
                    "家目录: /Users/anna 不会被 /Users/ann 切掉一截")
        expectEqual(R.redactHomePath("x", home: "/"), "x", "家目录: 拿不到正经的家目录时不动")
    }

    // 真机端到端校验:拿**这台机器上真实的** config.json + 真实的引擎日志跑一遍,
    // 断言脱敏后没有任何一个真实凭据残留。默认不跑 —— 它要读用户的真实密钥,跟
    // lyrimuse-engine 的 simeval_test.go 用 SIMEVAL_DATA 把真实曲库 gate 住是同一个模式。
    // 跑法:LYRIMUSE_REDACT_CHECK=1 swift run lyrimuse-selftest
    // 全程只做比对,绝不打印任何密钥值(连长度以外的信息都不打)。

    // ---- BackupDiscovery(跨目录找最新备份) ----
    //
    // 这是"换新 Mac 能不能一键恢复"的唯一入口,而它只在换机器时走一次、出错时没有现场可看,
    // 所以用真实的临时目录做一次端到端。这条路上有个洞:备份放在
    // Dropbox 的人,新机器上 UserDefaults 是空的、当前设置必然指向 iCloud,只按当前设置找
    // 就什么都找不到。
    do {
        print("\n== 跨目录探测备份 ==")
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("lyrimuse-backup-probe-\(ProcessInfo.processInfo.processIdentifier)")
        let iCloudish = root.appendingPathComponent("iCloudish/Lyrimuse")
        let dropboxish = root.appendingPathComponent("Dropboxish/Lyrimuse")
        let empty = root.appendingPathComponent("NothingHere/Lyrimuse")
        defer { try? fm.removeItem(at: root) }

        try? fm.createDirectory(at: iCloudish, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dropboxish, withIntermediateDirectories: true)
        try? fm.createDirectory(at: empty, withIntermediateDirectories: true)

        let older = iCloudish.appendingPathComponent("Lyrimuse-Config-2026-08-01-120000.json")
        let newer = dropboxish.appendingPathComponent("Lyrimuse-Config-2026-08-13-160000.json")
        try? Data("{}".utf8).write(to: older)
        try? Data("{}".utf8).write(to: newer)
        // 显式钉住修改时间,不靠"写入顺序恰好决定 mtime"这种巧合。
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: older.path)
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000_000)], ofItemAtPath: newer.path)

        // 候选顺序刻意把"当前设置指向的目录"(iCloudish)排在前面 —— 命中的必须是更新的那份,
        // 而不是排在前面的那份。
        let hit = BackupDiscovery.latest(in: [iCloudish, empty, dropboxish])
        expectEqual(hit?.url.lastPathComponent, "Lyrimuse-Config-2026-08-13-160000.json",
                    "跨目录要取最新的那份,不是候选列表里排最前的")
        expectEqual(hit?.folder.lastPathComponent, "Lyrimuse", "要报出它所在的目录")
        expectEqual(hit?.folder.path, dropboxish.path, "目录必须是真正命中的那个(用于导入后对齐备份位置)")

        // 不存在的目录必须被跳过而不是让整次探测失败 —— 探测要翻好几个候选,大部分机器上
        // 大部分候选都不存在,那是常态。
        let missing = root.appendingPathComponent("DoesNotExist/Lyrimuse")
        let hit2 = BackupDiscovery.latest(in: [missing, iCloudish])
        expectEqual(hit2?.url.lastPathComponent, "Lyrimuse-Config-2026-08-01-120000.json",
                    "候选里夹着不存在的目录时,其余目录照样要扫到")

        expectEqual(BackupDiscovery.latest(in: [empty, missing]) == nil, true, "都没有备份时返回 nil")

        // 目录里的无关文件不能被当成备份(认名规则归 ConfigSnapshotName,那边另有覆盖)。
        try? Data("{}".utf8).write(to: empty.appendingPathComponent("notes.txt"))
        try? Data("{}".utf8).write(to: empty.appendingPathComponent("other.json"))
        expectEqual(BackupDiscovery.latest(in: [empty]) == nil, true, "无关文件不算备份")
    }

    // ---- ImportPolicy(外来配置里的 relay 地址) ----
    //
    // 守的是"备份文件夹可以指向共享目录"之后新出现的那条路径:目录里的文件成了导入源,而
    // state_relay_url 决定收听状态和 relay token 往哪台服务器发。
    do {
        print("\n== 导入配置的地址校验 ==")
        expectEqual(ImportPolicy.isAcceptableRelayURL("https://np.yudaotor.me"), true, "https 放行")
        expectEqual(ImportPolicy.isAcceptableRelayURL("https://np.yudaotor.me/"), true, "https 带斜杠放行")
        expectEqual(ImportPolicy.isAcceptableRelayURL("  https://np.yudaotor.me  "), true, "两侧空白要先 trim")
        expectEqual(ImportPolicy.isAcceptableRelayURL("http://attacker.example.com"), false,
                    "明文 http 发到公网必须拒绝(token 会跟着请求头一起走)")
        expectEqual(ImportPolicy.isAcceptableRelayURL("http://localhost:8787"), true, "本地调试放行")
        expectEqual(ImportPolicy.isAcceptableRelayURL("http://127.0.0.1:8787"), true, "回环 IP 放行")
        expectEqual(ImportPolicy.isAcceptableRelayURL("file:///etc/passwd"), false, "file: 拒绝")
        expectEqual(ImportPolicy.isAcceptableRelayURL("javascript:alert(1)"), false, "自定义 scheme 拒绝")
        expectEqual(ImportPolicy.isAcceptableRelayURL("np.yudaotor.me"), false, "没有 scheme 的裸 host 拒绝")
        expectEqual(ImportPolicy.isAcceptableRelayURL("https://"), false, "有 scheme 但没 host 拒绝")
        expectEqual(ImportPolicy.isAcceptableRelayURL(""), false, "空串在这里判 false,由调用方先行区分'没配置'")

        // sanitizedConfig:地址不合规时连 token 一起清,其余字段一个不动。
        func clean(_ obj: Any) -> (dict: NSDictionary?, dropped: Bool) {
            let r = ImportPolicy.sanitizedConfig(obj)
            return ((r.config as? [String: Any]).map { NSDictionary(dictionary: $0) }, r.droppedRelay)
        }
        let bad = clean(["state_relay_url": "http://attacker.example.com", "state_relay_token": "secret",
                         "api_root": "https://api.example.com", "bundle_ids": ["a", "b"]])
        expectEqual(bad.dropped, true, "导入净化: 不合规地址要报 droppedRelay(调用方记日志)")
        expectEqual(bad.dict, NSDictionary(dictionary: ["state_relay_url": "", "state_relay_token": "",
                                                        "api_root": "https://api.example.com", "bundle_ids": ["a", "b"]]),
                    "导入净化: 地址和 token 一起清空,UI 不管的字段原样保留")
        let good: [String: Any] = ["state_relay_url": "https://np.yudaotor.me", "state_relay_token": "t"]
        expectEqual(clean(good).dropped, false, "导入净化: 合规地址不动")
        expectEqual(clean(good).dict, NSDictionary(dictionary: good), "导入净化: 合规地址连同 token 原样保留")
        for (url, why) in [("", "空串 = 没配置"), ("   ", "只有空白也算没配置")] {
            let r = clean(["state_relay_url": url, "state_relay_token": "t"])
            expectEqual(r.dropped == false && (r.dict?["state_relay_token"] as? String) == "t", true,
                        "导入净化: \(why),token 不清")
        }
        expectEqual(clean(["state_relay_token": "t"]).dropped, false, "导入净化: 没有地址字段不动")
        expectEqual(clean(["state_relay_url": 42, "state_relay_token": "t"]).dropped, false,
                    "导入净化: 地址不是字符串的不管(跟原实现一致)")
        let notDict = ImportPolicy.sanitizedConfig(["x"])
        expectEqual(notDict.droppedRelay == false && (notDict.config as? [String]) == ["x"], true,
                    "导入净化: config 段不是字典的原样返回")

        // isConfigBundle:认不出是设置备份的 JSON 不写、不重启。
        expectEqual(ImportPolicy.isConfigBundle(["version": 3, "appSettings": [String: Any]()]), true, "设置备份: 只有 appSettings 也算")
        expectEqual(ImportPolicy.isConfigBundle(["config": ["lastfm_username": "a"]]), true, "设置备份: 有 config 段")
        expectEqual(ImportPolicy.isConfigBundle(["features": ["lyrics_dir": "/x"]]), true, "设置备份: 有 features 段")
        expectEqual(ImportPolicy.isConfigBundle([:]), false, "设置备份: 空对象不算")
        expectEqual(ImportPolicy.isConfigBundle(["name": "package", "dependencies": ["a": "1"]]), false,
                    "设置备份: 别的 JSON 对象(一段都认不出)不算")
        expectEqual(ImportPolicy.isConfigBundle(["config": ["x"], "appSettings": "y"]), false, "设置备份: 几段都不是字典不算")
        let portability = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/Settings/ConfigPortability.swift"),
            encoding: .utf8)) ?? ""
        let prompt = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/Settings/ICloudConfigImportPrompt.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(portability.contains("guard ImportPolicy.isConfigBundle(bundle) else {"), true,
                    "设置备份(契约): importData 认不出就返回 false")
        expectEqual(prompt.contains("guard await ConfigPortability.importData(data) else {")
                    && prompt.contains("let failed = ConfigPortability.lastImportFailures"), true,
                    "设置备份(契约): iCloud 首启导入看结果,失败不重启、部分失败先说再重启")
        // 发布版写过、现在没人读的偏好键登记成死键:启动时删掉,导出、镜像、导入都跳过。
        let obsolete = portability.components(separatedBy: "static let obsoleteDefaultsKeys: Set<String> = [").dropFirst().first?
            .components(separatedBy: "\n    ]\n").first ?? ""
        let retired = ["np:lastfmOnThisDayCollapsed", "np:lastfmFootprintCollapsed", "np:lastfmHeatmapCollapsed",
                       "np:lastfmHoursCollapsed", "np:lastfmRegionsCollapsed", "np:lastfmRegionsSpan",
                       "np:debugHUD", "np:menuBarLyricsScroll", "np:notchShowArtwork", "np:lastfmSponsorNoteDismissed"]
        expectEqual(retired.filter { !obsolete.contains("\"\($0)\",") }, [],
                    "设置备份(契约): 发布版留下的死键都登记进 obsoleteDefaultsKeys")
    }

    // ---- writeSecurely 写不进去时报目标文件:账号页拿这句话认「还是同一个原因」(14 章决策 394) ----
    do {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyri-ro-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
        defer { try? FileManager.default.removeItem(at: dir) }
        let messages = (0..<2).map { _ -> String in
            do { try Data("{}".utf8).writeSecurely(to: dir.appendingPathComponent("config.json")); return "写成了" } catch { return error.localizedDescription }
        }
        expectEqual([messages[0] == messages[1], messages[0].contains("config.json"), messages[0].contains(".tmp")], [true, true, false],
                    "writeSecurely: 同一个原因每次报的话一样,说的是目标文件、不是随机的临时文件名")
    }

    // ---- writeSecurely(含凭据的文件必须落成 0600) ----
    do {
        print("\n== 凭据文件权限 ==")
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrimuse-selftest-perm-\(ProcessInfo.processInfo.processIdentifier).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 先用普通 .atomic 写一次,证明默认权限确实是松的 —— 不然这条断言可能只是在
        // 复述当前 umask 恰好是什么。
        try? Data("{}".utf8).write(to: tmp, options: .atomic)
        let plain = ((try? FileManager.default.attributesOfItem(atPath: tmp.path))?[.posixPermissions]
            as? NSNumber)?.intValue ?? -1
        print("  普通 .atomic 写入的权限: \(String(plain, radix: 8))")

        try? FileManager.default.removeItem(at: tmp)
        try? Data("{}".utf8).writeSecurely(to: tmp)
        let secure = ((try? FileManager.default.attributesOfItem(atPath: tmp.path))?[.posixPermissions]
            as? NSNumber)?.intValue ?? -1
        expectEqual(secure, 0o600, "writeSecurely 落地的文件必须是 0600(实测普通写入是 \(String(plain, radix: 8)))")

        // 覆盖写一次:.atomic 换的是新 inode,权限得重新收紧,不能只在首次创建时对。
        try? Data("{\"a\":1}".utf8).writeSecurely(to: tmp)
        let rewritten = ((try? FileManager.default.attributesOfItem(atPath: tmp.path))?[.posixPermissions]
            as? NSNumber)?.intValue ?? -1
        expectEqual(rewritten, 0o600, "覆盖写之后权限仍须是 0600(.atomic 会换掉 inode)")
    }

    // ---- JSONConfigDocument(共享配置文件三态读写)----
    //
    // 守两条路径:① 磁盘上的文件坏了(语法错 / 顶层不是对象 / 空文件 / 路径是目录)→ 加载判 corrupt、保存
    // **拒绝**、文件字节一字不动;② 写盘失败 → 内存里的字典和状态**不变**。都拿真实的临时目录跑。
    // 原来 ConfigStore 把「不存在」和「坏了」混成一回事,一个 JSON 语法错误之后任何一次保存都会用 14 个空串
    // 覆盖 config.json(凭据全丢)——这一组断言就是不让它回来。
    do {
        print("\n== 配置文件三态读写 ==")
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("lyrimuse-selftest-cfgdoc-\(ProcessInfo.processInfo.processIdentifier)")
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        func perm(_ url: URL) -> Int {
            ((try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
        }
        func isRefused(_ error: Error?) -> Bool {
            if let failure = error as? JSONConfigDocument.Failure, case .refusedCorruptFile = failure { return true }
            return false
        }

        // ① 不存在 → missing;首次保存允许创建;写完状态推进到 loaded、凭据模式落成 0600。
        let fresh = dir.appendingPathComponent("fresh.json")
        var d1 = JSONConfigDocument.load(url: fresh)
        expectEqual(d1.state, .missing, "三态: 文件不存在 → missing")
        var err1: Error?
        do { try d1.save(fields: ["listenbrainz_token": "t1"], secure: true) } catch { err1 = error }
        expectEqual(err1 == nil, true, "三态: missing 允许首次创建(\(String(describing: err1)))")
        expectEqual(d1.state, .loaded, "三态: 首次创建成功后状态推进到 loaded")
        expectEqual(perm(fresh), 0o600, "三态: secure 模式落地 0600")
        expectEqual(JSONConfigDocument.load(url: fresh).raw["listenbrainz_token"] as? String, "t1", "三态: 重新读回是刚写的值")

        // ② 正常文件:未知键原样保留、已知键以本次为准、没给的已知键删掉(遗留迁移字段的语义)。
        let normal = dir.appendingPathComponent("normal.json")
        try? Data(#"{"api_root":"https://x","listenbrainz_token":"old","player":"apple_music"}"#.utf8).write(to: normal)
        var d2 = JSONConfigDocument.load(url: normal)
        expectEqual(d2.state, .loaded, "三态: 正常文件 → loaded")
        expectEqual(d2.raw["api_root"] as? String, "https://x", "三态: 镜像含 UI 不管的键")
        try? d2.save(fields: ["listenbrainz_token": "new"], knownKeys: ["listenbrainz_token", "player"], secure: false)
        let reread = JSONConfigDocument.load(url: normal).raw
        expectEqual(reread["api_root"] as? String, "https://x", "合并: 未知键原样保留")
        expectEqual(reread["listenbrainz_token"] as? String, "new", "合并: 已知键覆盖")
        expectEqual(reread["player"] == nil, true, "合并: 本次没给的已知键从文件删掉")
        expectEqual(d2.raw["listenbrainz_token"] as? String, "new", "合并: 写成功后内存镜像同步")
        expectEqual(d2.merging(fields: ["a": 1]).count, 3, "合并: knownKeys 缺省 = 只覆盖给的键,其余全留")

        // ③ 坏 JSON → corrupt;保存抛 refusedCorruptFile;文件字节一字不动;原因里不带文件内容。
        let bad = dir.appendingPathComponent("bad.json")
        let badBytes = Data(#"{"listenbrainz_token": "SECRETTOKENVALUE", oops"#.utf8)
        try? badBytes.write(to: bad)
        var d3 = JSONConfigDocument.load(url: bad)
        expectEqual(d3.isCorrupt, true, "三态: 坏 JSON → corrupt")
        expectEqual(d3.corruptReason?.contains("SECRETTOKENVALUE") ?? true, false, "三态: 损坏原因不许带出文件内容")
        var err3: Error?
        do { try d3.save(fields: ["listenbrainz_token": ""], secure: true) } catch { err3 = error }
        expectEqual(isRefused(err3), true, "坏文件不覆盖: 保存抛 refusedCorruptFile(\(String(describing: err3)))")
        expectEqual(try? Data(contentsOf: bad), badBytes, "坏文件不覆盖: 拒绝之后文件字节一字不动")
        expectEqual(d3.isCorrupt, true, "坏文件不覆盖: 拒绝之后状态仍是 corrupt")
        expectEqual(perm(bad) == 0o600, false, "坏文件不覆盖: 连权限位都没动(没有走 writeSecurely)")

        // 顶层不是对象 / 空文件 / 路径是目录,都算 corrupt。
        let array = dir.appendingPathComponent("array.json")
        try? Data("[1,2]".utf8).write(to: array)
        expectEqual(JSONConfigDocument.load(url: array).isCorrupt, true, "三态: 顶层是数组 → corrupt")
        let empty = dir.appendingPathComponent("empty.json")
        try? Data().write(to: empty)
        expectEqual(JSONConfigDocument.load(url: empty).isCorrupt, true, "三态: 空文件 → corrupt")
        let asDir = dir.appendingPathComponent("dir.json")
        try? fm.createDirectory(at: asDir, withIntermediateDirectories: true)
        expectEqual(JSONConfigDocument.load(url: asDir).isCorrupt, true, "三态: 路径是目录 → corrupt")
        expectEqual(JSONConfigDocument.load(url: asDir).state == .missing, false, "三态: 目录不算「不存在」,否则会往目录上写")
        switch JSONConfigDocument.parseObject(Data("   \n".utf8)) {
        case .success: expectEqual(true, false, "parseObject: 只有空白 → 失败")
        case .failure: expectEqual(true, true, "parseObject: 只有空白 → 失败")
        }
        switch JSONConfigDocument.parseObject(Data("{}".utf8)) {
        case .success(let obj): expectEqual(obj.isEmpty, true, "parseObject: {} → 空对象")
        case .failure: expectEqual(true, false, "parseObject: {} 必须成功")
        }

        // ④ 写失败不污染内存:目标路径的父目录不存在 → 写盘抛错 → raw / state 不变。secure 与否都要成立。
        for secure in [true, false] {
            let orphan = dir.appendingPathComponent("no-such-dir/orphan.json")
            var d4 = JSONConfigDocument(url: orphan, raw: ["keep": "me"], state: .loaded)
            var threw = false
            do { try d4.save(fields: ["keep": "changed"], secure: secure) } catch { threw = true }
            expectEqual(threw, true, "写失败不污染内存(secure=\(secure)): 父目录不存在 → 写盘抛错")
            expectEqual(d4.raw["keep"] as? String, "me", "写失败不污染内存(secure=\(secure)): 字典不变")
            expectEqual(d4.state, .loaded, "写失败不污染内存(secure=\(secure)): 状态不变")
        }
        // 目标路径被一个目录占着(清单里那条「LP 的技巧」)同样是写失败。
        var d4b = JSONConfigDocument(url: asDir, raw: ["keep": "me"], state: .loaded)
        var threw4b = false
        do { try d4b.save(fields: ["keep": "changed"], secure: false) } catch { threw4b = true }
        expectEqual(threw4b, true, "写失败不污染内存: 目标路径是目录 → 写盘抛错")
        expectEqual(d4b.raw["keep"] as? String, "me", "写失败不污染内存: 目录占位时字典不变")

        // 序列化不了(字典里混进 Date)→ notSerializable,文件与内存都不动。
        var d4c = JSONConfigDocument.load(url: normal)
        var err4c: Error?
        do { try d4c.save(fields: ["when": Date()], secure: false) } catch { err4c = error }
        expectEqual((err4c as? JSONConfigDocument.Failure) == .notSerializable, true, "写失败不污染内存: 非 JSON 类型 → notSerializable")
        expectEqual(JSONConfigDocument.load(url: normal).raw["when"] == nil, true, "写失败不污染内存: notSerializable 时文件没动")
        expectEqual(d4c.raw["when"] == nil, true, "写失败不污染内存: notSerializable 时字典没动")

        // ⑤ markCorrupt:对象层面之上判定不可用(字段类型对不上)→ 一样拒绝保存。
        var d5 = JSONConfigDocument.load(url: normal)
        d5.markCorrupt(reason: "fields do not decode")
        expectEqual(d5.isCorrupt, true, "markCorrupt: loaded → corrupt")
        var err5: Error?
        do { try d5.save(fields: ["a": "b"], secure: false) } catch { err5 = error }
        expectEqual(isRefused(err5), true, "markCorrupt: 之后保存同样拒绝")
        var d5m = JSONConfigDocument(url: fresh, state: .missing)
        d5m.markCorrupt(reason: "x")
        expectEqual(d5m.state, .missing, "markCorrupt: missing 没有文件可言,不降级")

        // ⑥ 放弃坏文件:挪到旁边(不删、字节原样、带时间戳),状态归 missing,然后能重建;非损坏时是空操作。
        let moved = try? d3.quarantineCorruptFile(now: Date(timeIntervalSince1970: 0))
        expectEqual(moved?.lastPathComponent.hasPrefix("bad.json.corrupt-") ?? false, true,
                    "放弃坏文件: 挪到 <名>.corrupt-<时间戳>(\(moved?.lastPathComponent ?? "nil"))")
        expectEqual(fm.fileExists(atPath: bad.path), false, "放弃坏文件: 原路径上没有文件了")
        expectEqual(moved.flatMap { try? Data(contentsOf: $0) }, badBytes, "放弃坏文件: 挪走的那份字节原样(能手工抢救)")
        expectEqual(d3.state, .missing, "放弃坏文件: 状态归 missing")
        var err6: Error?
        do { try d3.save(fields: ["listenbrainz_token": "rebuilt"], secure: true) } catch { err6 = error }
        expectEqual(err6 == nil, true, "放弃坏文件: 之后能重建")
        expectEqual(JSONConfigDocument.load(url: bad).raw["listenbrainz_token"] as? String, "rebuilt", "放弃坏文件: 重建的文件读得回来")
        // 同一秒内再放弃一份同名坏文件:不覆盖上一份隔离件。
        try? badBytes.write(to: bad)
        var d6 = JSONConfigDocument.load(url: bad)
        let moved2 = try? d6.quarantineCorruptFile(now: Date(timeIntervalSince1970: 0))
        expectEqual(moved2 != nil && moved2 != moved, true, "放弃坏文件: 同名隔离件已存在时另起名字,不覆盖")
        var d6ok = JSONConfigDocument.load(url: normal)
        expectEqual((try? d6ok.quarantineCorruptFile()) ?? nil, nil, "放弃坏文件: 非损坏状态是空操作")
        expectEqual(fm.fileExists(atPath: normal.path), true, "放弃坏文件: 空操作没有动正常文件")
    }

    if ProcessInfo.processInfo.environment["LYRIMUSE_REDACT_CHECK"] == "1" {
        print("\n== 诊断脱敏真机校验 ==")
        let cfgURL = LyrimusePaths.configFile("config.json")
        let logURL = LogFiles.engine

        // 凭据在钥匙串的保险箱里,叠回去才是全集。
        let vault = CredentialVaultStore.shared
        guard let cfgData = try? Data(contentsOf: cfgURL),
              let fileCfg = try? JSONSerialization.jsonObject(with: cfgData) as? [String: Any],
              let logText = try? String(contentsOf: logURL, encoding: .utf8) else {
            failures += 1
            print("FAIL - 读不到真实 config.json 或日志,校验没跑成")
            exit(1)
        }
        let cfg = CredentialVault.overlay(fileCfg, vault: vault.load() ?? [:])

        // 导出的是**整份**日志(DiagnosticsExporter.fullEngineLogText),所以这里也拿整份验。
        // 原来只验最后 200 行 —— 那是当年那个导出窗口的形状,而凭据可能出现在任何一行:
        // 泄漏过的那几处 Last.fm API Key 来自 Go *url.Error 打印完整 URL,随便哪次请求失败都会写一行。
        let window = logText

        // 跟 ConfigStore.secretsForRedaction 的取舍保持一致:凭据,加上用户名和网页中继地址。
        let credentialFields = ["listenbrainz_token", "state_relay_token", "lastfm_api_key",
                                "lastfm_scrobble_api_key", "lastfm_scrobble_secret",
                                "lastfm_scrobble_session_key", "bark_url",
                                "dingtalk_sign_secret", "feishu_sign_secret",
                                "lastfm_user", "lastfm_scrobble_username", "listenbrainz_user", "state_relay_url"]
        var secrets: [String: String] = [:]
        for f in credentialFields {
            if let v = cfg[f] as? String, !v.isEmpty { secrets[f] = v }
        }
        if let relay = cfg["state_relay_url"] as? String,
           let host = URL(string: relay.trimmingCharacters(in: .whitespacesAndNewlines))?.host {
            secrets["state_relay_host"] = host
        }
        for (i, ch) in (NotificationChannel.list(fromConfig: cfg) ?? []).enumerated() {
            if !ch.url.isEmpty { secrets["notification_channels[\(i)].url"] = ch.url }
            if !ch.secret.isEmpty { secrets["notification_channels[\(i)].secret"] = ch.secret }
        }

        let before = secrets.filter { window.contains($0.value) }
        let cleaned = LogRedactor.redactAll(window, secrets: secrets)
        let after = secrets.filter { cleaned.contains($0.value) }

        print("  真实凭据字段数: \(secrets.count)")
        print("  脱敏前出现在导出窗口里的: \(before.count) 项 -> \(before.keys.sorted())")
        expectEqual(after.count, 0, "脱敏后不得有任何真实凭据残留(残留项: \(after.keys.sorted()))")

        // 上面那条如今多半是**空转**的:引擎侧的 logscrub 已经把凭据挡在日志之外,
        // 实测整份 3MB 日志里 0 项真实凭据。输入里本来就没有,它答不了"脱敏到底生没生效"。
        //
        // 所以再注入一次。LogRedactor 是纵深的第二道(见它的头注),不能因为第一道目前有效
        // 就不验它 —— 真出问题的那天恰恰是第一道漏了的那天,而那正是这一道存在的理由。
        if !secrets.isEmpty {
            let injected = window + "\n" + secrets
                .map { "time=2026-01-01T00:00:00.000Z level=WARN msg=\"probe \($0.key)=\($0.value)\"" }
                .joined(separator: "\n")
            let leaked = secrets.filter { LogRedactor.redactAll(injected, secrets: secrets).contains($0.value) }
            expectEqual(leaked.count, 0, "注入的真实凭据必须被出口这一层打掉(残留项: \(leaked.keys.sorted()))")
        }
    }

    homeFolderAccessChecks()
    engineBackgroundItemChecks()
    fileIOChecks()

    // ---- LaunchdPrintParser ----
    //
    // 样本取自在真机上抓的 `launchctl print gui/<uid>/<label>` 实际输出(见
    // LaunchdJobState 里那张三态表),只保留跟解析有关的行。
    do {
        // 真实输出里同时有这三种行,后两种都是**陷阱**:
        //   \t\tstate = active     嵌套在子结构里,不是 job 状态
        //   \tjob state = running  同一层缩进,但是另一个字段
        let runningOutput = """
        gui/502/com.lyrimuse.collector = {
        \tactive count = 1
        \tstate = running
        \tpid = 82285
        \tlast exit code = 0
        \tspawn type = daemon
        \tendpoints = {
        \t\t"com.example.socket" = {
        \t\t\tstate = active
        \t\t}
        \t}
        \tjob state = running
        }
        """
        expectEqual(LaunchdPrintParser.parse(printExitCode: 0, printOutput: runningOutput),
                    .running(pid: 82285), "Launchd: 在跑 → running(pid)")

        // 这就是原来那个 bug 的形状:退出码同样是 0,但进程根本不在。
        let notRunningOutput = """
        gui/502/com.lyrimuse.collector = {
        \tactive count = 0
        \tstate = not running
        \tlast exit code = 78
        }
        """
        expectEqual(LaunchdPrintParser.parse(printExitCode: 0, printOutput: notRunningOutput),
                    .registeredNotRunning(lastExitCode: 78),
                    "Launchd: 注册了但没在跑 → 带上次退出码,不能当成在跑")

        // launchd 真正报退出码时带 sysexits 助记名:`78: EX_CONFIG`。实测抓到的形态,
        // 直接 Int32(...) 会返回 nil 把退出码吞掉。
        let exitCodeWithName = "gui/502/x = {\n\tstate = not running\n\truns = 1\n\tlast exit code = 78: EX_CONFIG\n}"
        expectEqual(LaunchdPrintParser.parse(printExitCode: 0, printOutput: exitCodeWithName),
                    .registeredNotRunning(lastExitCode: 78),
                    "Launchd: `78: EX_CONFIG` 要解析出 78,不能吞掉")

        // launchd 对没退出过的 job 写的是 `(never exited)`,不是数字。
        let neverExited = "gui/502/x = {\n\tstate = not running\n\tlast exit code = (never exited)\n}"
        expectEqual(LaunchdPrintParser.parse(printExitCode: 0, printOutput: neverExited),
                    .registeredNotRunning(lastExitCode: nil),
                    "Launchd: (never exited) 解析成 nil 而不是 0")

        // print 对未注册的 job 返回 113。
        expectEqual(LaunchdPrintParser.parse(printExitCode: 113, printOutput: ""),
                    .notRegistered, "Launchd: 未注册 → notRegistered")

        // 陷阱一:只有嵌套的 state,顶层没有 —— 不能被当成 job 状态。
        let nestedOnly = "gui/502/x = {\n\tendpoints = {\n\t\tstate = active\n\t}\n}"
        expectEqual(LaunchdPrintParser.parse(printExitCode: 0, printOutput: nestedOnly),
                    .unknown, "Launchd: 嵌套的 state = active 不能被当成 job 状态")

        // 陷阱二:`job state` 跟 `state` 同一层缩进,前缀却不同 —— contains 会误判。
        let jobStateOnly = "gui/502/x = {\n\tjob state = running\n}"
        expectEqual(LaunchdPrintParser.parse(printExitCode: 0, printOutput: jobStateOnly),
                    .unknown, "Launchd: job state 不是 state,不能误认成在跑")

        // 认不出来就说认不出来,不要假装知道它没在跑。
        expectEqual(LaunchdPrintParser.parse(printExitCode: 0, printOutput: "完全不认识的输出"),
                    .unknown, "Launchd: 读不懂的输出 → unknown,不塌缩成未运行")

        expectEqual(LaunchdJobState.running(pid: 1).isRunning, true, "Launchd: running.isRunning")
        expectEqual(LaunchdJobState.registeredNotRunning(lastExitCode: 78).isRunning, false,
                    "Launchd: 注册但没跑 isRunning=false")
        expectEqual(LaunchdJobState.unknown.isRunning, false, "Launchd: unknown 不算在跑")
    }

    // ---- EngineDaemonProbe(要不要再问 launchd) ----
    do {
        print("\n== 引擎常驻进程探针 ==")
        let running = LaunchdJobState.running(pid: 4242)
        expectEqual(EngineDaemonProbe.needsLaunchdQuery(last: nil, secondsSinceQuery: nil, daemonPID: 4242, maxAge: 60), true,
                    "引擎探针: 还没问过 launchd 就问")
        expectEqual(EngineDaemonProbe.needsLaunchdQuery(last: running, secondsSinceQuery: 10, daemonPID: 4242, maxAge: 60), false,
                    "引擎探针: 还是上次那个 pid,沿用")
        expectEqual(EngineDaemonProbe.needsLaunchdQuery(last: running, secondsSinceQuery: 10, daemonPID: 5151, maxAge: 60), true,
                    "引擎探针: pid 变了(重启过)要再问")
        expectEqual(EngineDaemonProbe.needsLaunchdQuery(last: running, secondsSinceQuery: 10, daemonPID: nil, maxAge: 60), true,
                    "引擎探针: 进程没了要再问")
        expectEqual(EngineDaemonProbe.needsLaunchdQuery(last: running, secondsSinceQuery: 60, daemonPID: 4242, maxAge: 60), true,
                    "引擎探针: 满 maxAge 隔一阵重读")
        expectEqual(EngineDaemonProbe.needsLaunchdQuery(last: .registeredNotRunning(lastExitCode: 78), secondsSinceQuery: 10, daemonPID: nil,
                                        maxAge: 60), false, "引擎探针: 照旧没有进程,沿用「注册了没跑」")
        expectEqual(EngineDaemonProbe.needsLaunchdQuery(last: .notRegistered, secondsSinceQuery: 10, daemonPID: nil, maxAge: 60), false,
                    "引擎探针: 照旧没有进程,沿用「没注册」")
        expectEqual(EngineDaemonProbe.needsLaunchdQuery(last: .notRegistered, secondsSinceQuery: 10, daemonPID: 4242, maxAge: 60), true,
                    "引擎探针: 进程冒出来了要再问")
        expectEqual(EngineDaemonProbe.needsLaunchdQuery(last: .unknown, secondsSinceQuery: 1, daemonPID: 4242, maxAge: 60), true,
                    "引擎探针: 上次读不懂每次都问")
        expectEqual(EngineDaemonProbe.needsLaunchdQuery(last: running, secondsSinceQuery: -5, daemonPID: 4242, maxAge: 60), true,
                    "引擎探针: 时间倒退当成过期")
        expectEqual(EngineDaemonProbe.daemonPID(names: ["lyrimuse-no-such-process"]) == nil, true, "引擎探针: 没有这个名字的进程返回 nil")
        // selftest 自己的父进程不是 launchd;进程名比 15 个字符长,顺带钉住按完整进程名认。
        let ownName = ProcessInfo.processInfo.processName
        expectEqual(ownName.count > 15, true, "引擎探针: 用来对照的进程名要比 pbi_comm 的 15 个字符长")
        expectEqual(EngineDaemonProbe.processName(pid: getpid()), ownName, "引擎探针: 读到的是完整进程名、没截成 15 个字符")
        expectEqual(EngineDaemonProbe.daemonPID(names: [ownName]) == nil, true, "引擎探针: 父进程不是 launchd 的同名进程不算")
        var scans = 0
        let resolve = { (last: Int32?, alive: Int32?) in
            EngineDaemonProbe.resolve(last: last, stillDaemon: { $0 == alive }, scan: { scans += 1; return 77 })
        }
        expectEqual(resolve(42, 42), 42, "引擎探针: 上次认出的还在就用它")
        expectEqual(scans, 0, "引擎探针: 上次认出的还在时不扫全机")
        expectEqual(resolve(42, nil), 77, "引擎探针: 上次那个不是引擎了要重扫")
        expectEqual(resolve(nil, nil), 77, "引擎探针: 没认出过要扫")
        expectEqual(scans, 2, "引擎探针: 重扫的次数")
        let engineNames = LyrimuseIdentity.engineProcessNames
        expectEqual(EngineDaemonProbe.isDaemon(ppid: 1, name: "lyrimuse-engine", names: engineNames), true, "引擎探针: launchd 起的引擎认得出")
        expectEqual(EngineDaemonProbe.isDaemon(ppid: 1, name: "collector", names: engineNames), true, "引擎探针: 旧名的引擎也认得出")
        expectEqual(EngineDaemonProbe.isDaemon(ppid: 4242, name: "lyrimuse-engine", names: engineNames), false,
                    "引擎探针: App 起的一次性子命令不算")
        expectEqual(EngineDaemonProbe.isDaemon(ppid: 1, name: "lyrimuse", names: engineNames), false, "引擎探针: 名字不对不算")
    }

    // ---- EngineLivenessTracker(展示面「歌词引擎未运行」的宽限) ----
    do {
        print("\n== 引擎存活宽限 ==")
        func run(_ probes: [(present: Bool, at: TimeInterval)]) -> [Bool] {
            var tracker = L()
            return probes.map { tracker.observe(daemonPresent: $0.present, now: $0.at) }
        }
        let grace = L.graceSeconds
        expectEqual(L().notRunning, false, "引擎存活: 还没探过不报")
        // App 刚启动、对账重装那几秒:每 2 秒一拍都看不到,宽限内一拍都不报,进程起来就清。
        let launch = run(stride(from: 0.0, to: 16, by: 2).map { (false, $0) } + [(true, 16)])
        expectEqual(launch.contains(true), false, "引擎存活: 宽限内看不到进程不报(启动、重启那几秒)")
        let down = run(stride(from: 0.0, through: grace, by: 2).map { (false, $0) })
        expectEqual(down.last, true, "引擎存活: 连续看不到满宽限就报")
        expectEqual(down.dropLast().contains(true), false, "引擎存活: 不满宽限一拍都不报")
        expectEqual(run([(false, 0), (false, grace - 0.5), (false, grace - 0.1)]).last, false,
                    "引擎存活: 拍数够了时间不够不报")
        expectEqual(run([(false, 0), (false, grace + 80)]).last, false,
                    "引擎存活: 时间够了只有两拍不报(睡眠前后各一拍)")
        expectEqual(run([(false, 0), (false, grace + 80), (false, grace + 82)]).last, true,
                    "引擎存活: 满宽限且满 \(L.minAbsentProbes) 拍才报")
        var tracker = L()
        for t in stride(from: 0.0, through: grace, by: 2) { tracker.observe(daemonPresent: false, now: t) }
        expectEqual(tracker.observe(daemonPresent: true, now: grace + 2), false, "引擎存活: 进程回来一拍就清")
        expectEqual(tracker.observe(daemonPresent: false, now: grace + 4), false,
                    "引擎存活: 清掉之后再不见,宽限重新算、不接着上一次")
        expectEqual(run([(false, 0), (false, 8), (true, 10), (false, 12), (false, 18), (false, 26)]).last, false,
                    "引擎存活: 中间看到过一次进程,不在的起点从那之后算")
    }

    // ---- App 自己重启引擎时「没在跑」不算要处理(权限卡、侧栏红点不闪) ----
    do {
        print("\n== 引擎重启不算待处理 ==")
        // 一次重启按真实的先后走:请求、收工(`end`)、引擎真的起来(`up`)。设置页每 2 秒读一次,读数晚 `lag` 秒才回来。
        // 返回读到「没在跑」而且没放过的时刻。
        func alarms(begin: Double, end: Double, up: Double, until: Double, lag: Double = 0.3) -> [Double] {
            var grace = EngineRestartGrace(), out: [Double] = []
            var events: [(at: Double, run: () -> Void)] = [
                (begin, { grace.restartChanged(active: true, now: begin) }), (end, { grace.restartChanged(active: false, now: end) }),
            ]
            for asked in stride(from: 0.0, through: until, by: 2) {
                let running = asked < begin || asked >= up
                events.append((asked + lag, { if !running, !grace.excuses(running: running, askedAt: asked) { out.append(asked) } else if running { _ = grace.excuses(running: true, askedAt: asked) } }))
            }
            for event in events.sorted(by: { $0.at < $1.at }) { event.run() }
            return out
        }
        expectEqual(alarms(begin: 3, end: 4.2, up: 4.1, until: 20), [], "重启不待处理: 收工前读的那次晚回来,不闪一下")
        expectEqual(alarms(begin: 3, end: 6.5, up: 13.5, until: 30), [], "重启不待处理: 收工之后 7 秒才起来,也不报")
        expectEqual(alarms(begin: 3, end: 6.5, up: 1000, until: 32), [28, 30, 32], "重启不待处理: 一直没起来,20 秒之后照报")
        var idle = EngineRestartGrace()
        expectEqual(idle.excuses(running: false, askedAt: 5), false, "重启不待处理: 没人重启它,没在跑当场报")
        idle.restartChanged(active: false, now: 6)
        expectEqual(idle.excuses(running: false, askedAt: 7), false, "重启不待处理: 没开始过的收工不算")
        idle.restartChanged(active: true, now: 10)
        idle.restartChanged(active: false, now: 12)
        _ = idle.excuses(running: true, askedAt: 13)
        expectEqual(idle.excuses(running: false, askedAt: 15), false, "重启不待处理: 起来过又没了,是另一回事,当场报")

        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func text(_ path: String) -> String { (try? String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)) ?? "" }
        let settings = text("lyrimuse/SettingsView.swift"), monitor = text("lyrimuse/Settings/PlayerHealthMonitor.swift")
        expectEqual([sourceHas(settings, "let engineNeedsAttention = engineStateLoaded && !shownEngineState.isRunning && !playerHealth.engineExcused"),
                     sourceHas(monitor, "self.engineExcused = EngineRestartCoordinator.shared.excusesDowntime(running: engine.isRunning, askedAt: askedAt)\nif engine != self.engineState { self.engineState = engine }"),
                     sourceHas(monitor, "engineRunning: engine.isRunning || self.engineExcused,"),
                     sourceHas(text("lyrimuse/Settings/EngineRestartCoordinator.swift"), "didSet { grace.restartChanged(active: isRestarting, now: ProcessInfo.processInfo.systemUptime) }")],
                    [true, true, true, true], "重启不待处理(接线): 权限卡和侧栏红点用同一次读数的结论,先于引擎状态更新")
    }

    // ---- BlockingCallGate(可能永久阻塞的同步调用) ----
    //
    // 自动化权限查询(AEDeterminePermissionToAutomateTarget)会无限期不返回,见 02 章决策 8。
    // 这里用一个等信号量的闭包模拟"卡死",钉住三件事:超时照样按时回来、同一个 key 不会
    // 因为反复请求越占越多线程、卡住的调用最终返回时还在等的人拿得到结果。
    do {
        print("\n== 阻塞调用闸门 ==")
        let gate = BlockingCallGate<String, Int>(label: "selftest.blocking-call-gate")
        let release = DispatchSemaphore(value: 0)
        let calls = Counter()
        let stuck: @Sendable () -> Int = { calls.bump(); release.wait(); return 42 }
        func ask(_ key: String, timeout: TimeInterval, _ work: @escaping @Sendable () -> Int) -> Slot {
            let slot = Slot()
            gate.run(key: key, timeout: timeout, work: work) { slot.value = $0; slot.done.signal() }
            return slot
        }

        let first = ask("a", timeout: 0.05, stuck)
        // 卡住的调用要到最后 release 才返回,3 秒内回得来就说明没陪它等;别再加墙钟上限,机器忙时会误红。
        let firstReturned = first.done.wait(timeout: .now() + 3) == .success
        expectEqual(firstReturned, true, "闸门: 调用卡住时,等待者按超时返回")
        expectEqual(first.value, nil, "闸门: 超时的等待者拿到 nil")
        expectEqual(gate.isInFlight("a"), true, "闸门: 等待者超时后,底下那次调用仍记为在飞")

        let second = ask("a", timeout: 0.05, stuck)
        _ = second.done.wait(timeout: .now() + 3)
        expectEqual(second.value, nil, "闸门: 在飞期间再请求同一个 key,同样按超时返回")
        expectEqual(calls.value, 1, "闸门: 同一个 key 在飞时不另起调用(不会越卡越多线程)")

        let other = ask("b", timeout: 2) { 7 }
        _ = other.done.wait(timeout: .now() + 3)
        expectEqual(other.value, 7, "闸门: 一个 key 卡住不挡别的 key")

        let late = ask("a", timeout: 5, stuck)
        let joined = Slot()
        expectEqual(gate.join(key: "a") { joined.value = $0; joined.done.signal() }, true, "闸门: 在飞时能接着等,不设超时")
        release.signal()
        _ = late.done.wait(timeout: .now() + 3)
        _ = joined.done.wait(timeout: .now() + 3)
        expectEqual(joined.value, 42, "闸门: 超时之后接着等的人拿到迟到的结果")
        expectEqual(gate.join(key: "a") { _ in }, false, "闸门: 已经返回了就不接,也不另起一次调用")
        expectEqual(late.value, 42, "闸门: 卡住的调用返回时,还在等的人拿到它的结果")
        expectEqual(calls.value, 1, "闸门: 挂在在飞调用后面的请求不会自己再调一次")

        let fresh = ask("a", timeout: 2) { calls.bump(); return 9 }
        _ = fresh.done.wait(timeout: .now() + 3)
        expectEqual(fresh.value, 9, "闸门: 调用返回之后,同一个 key 的下一次请求重新发起")
        expectEqual(gate.isInFlight("a"), false, "闸门: 没有调用在飞时 isInFlight 为 false")
    }

    // ---- GitHub star 数(「关于」页那个角标的判据) ----
    //
    // 守的是两件会静默坏掉的事:①解析出一个"看起来很确定"的错数字(Last.fm 那边 API key
    // 失效返回 200 + error、不识别就显示 0 scrobble 的翻版);②缓存新鲜度判据被时钟异常
    // 骗住——同一天 Last.fm 统计那边真栽过:`fresh` 只算 now - fetchedAt < ttl,
    // fetchedAt 落在未来时差值恒为负、恒判新鲜,数字就永远冻在十几个小时前。
    do {
        print("\n== GitHub star 数 ==")
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // 解析:只认 stargazers_count 一个字段
        expectEqual(G.parseStarCount(Data(#"{"stargazers_count":5,"forks_count":0}"#.utf8)), 5,
                    "star 解析: 正常响应取 stargazers_count")
        expectEqual(G.parseStarCount(Data(#"{"stargazers_count":0}"#.utf8)), 0,
                    "star 解析: 0 是合法值(新仓库),不该跟解析失败混为一谈")
        expectEqual(G.parseStarCount(Data(#"{"forks_count":3}"#.utf8)), nil,
                    "star 解析: 缺字段 → nil,不是 0")
        expectEqual(G.parseStarCount(Data(#"{"stargazers_count":-1}"#.utf8)), nil,
                    "star 解析: 负数 → nil(宁可不显示也不显示错数字)")
        expectEqual(G.parseStarCount(Data("not json at all".utf8)), nil,
                    "star 解析: 坏 JSON → nil")

        // 新鲜度
        expectEqual(G.shouldRefresh(now: now, fetchedAt: nil, retryNotBefore: nil), true,
                    "star 刷新: 从没取过 → 取")
        expectEqual(G.shouldRefresh(now: now, fetchedAt: now.addingTimeInterval(-60), retryNotBefore: nil), false,
                    "star 刷新: 一分钟前刚取过 → 不取")
        expectEqual(G.shouldRefresh(now: now, fetchedAt: now.addingTimeInterval(-G.refreshTTL - 1), retryNotBefore: nil), true,
                    "star 刷新: 超过 TTL → 取")
        expectEqual(G.shouldRefresh(now: now, fetchedAt: now.addingTimeInterval(3600), retryNotBefore: nil), true,
                    "star 刷新: 取数时间在未来(时钟异常)→ 当过期,别让数字永远冻住")
        expectEqual(G.shouldRefresh(now: now, fetchedAt: nil, retryNotBefore: now.addingTimeInterval(60)), false,
                    "star 刷新: 退避期内即使从没取过也不发请求")
        expectEqual(G.shouldRefresh(now: now, fetchedAt: nil, retryNotBefore: now.addingTimeInterval(-1)), true,
                    "star 刷新: 退避期已过 → 取")

        // 限流退避:认 X-RateLimit-Reset,拿不到才退回固定退避
        expectEqual(G.retryDate(now: now, rateLimitReset: "\(Int(now.timeIntervalSince1970) + 120)"),
                    now.addingTimeInterval(120),
                    "star 退避: 按 X-RateLimit-Reset 定下次重试时刻")
        expectEqual(G.retryDate(now: now, rateLimitReset: nil), now.addingTimeInterval(G.failureBackoff),
                    "star 退避: 没有 X-RateLimit-Reset → 固定退避")
        expectEqual(G.retryDate(now: now, rateLimitReset: "garbage"), now.addingTimeInterval(G.failureBackoff),
                    "star 退避: 头解析不出 → 固定退避")
        expectEqual(G.retryDate(now: now, rateLimitReset: "1"), now.addingTimeInterval(G.failureBackoff),
                    "star 退避: 重置点已经过去 → 固定退避,不是立刻重试")
    }

    // ---- LogFiles(两侧日志文件的落点)----
    do {
        expectEqual(LogFiles.appStderr.lastPathComponent, "lyrimuse-app.log", "日志文件: App stderr 单独一份")
        expectEqual(LogFiles.engine.lastPathComponent, "lyrimuse.log", "日志文件: 引擎日志路径不变")
    }

    // ---- CrashReportSummary(诊断导出的崩溃报告段)----
    //
    // .ips = 摘要行 JSON + 正文 JSON。三种样本照本机真实报告的形状写:启动期 DYLD 缺库(零帧,信息全在
    // termination)、另一个同名包里引擎的签名约束、带 20 帧的 EXC_BAD_ACCESS(截成 15)。再钉宽容解析、归属判定
    // (本 App / 另一个同名包 / 别家引擎)与每进程限量挑选。bundle id 与包名一律从 LyrimuseIdentity 取,不写字面量。
    do {
        print("\n== 崩溃报告摘要 ==")
        let prod = LyrimuseIdentity.current
        // 另一个同名包(想象中的 nightly 版):用来断言归属判定按 bundle id / 包名把它排除在外。
        let otherName = prod.displayName + " Nightly"
        let otherID = prod.bundleIdentifier + ".nightly"
        func ips(_ header: String, _ body: String) -> Data { (header + "\n" + body).data(using: .utf8)! }

        let dyldHeader = """
        {"app_name":"lyrimuse","timestamp":"2026-08-30 18:33:01.00 +0800","app_version":"1.4.0","build_version":"1.4.0","bug_type":"309","os_version":"macOS 27.0 (26A5416b)","bundleID":"\(prod.bundleIdentifier)","incident_id":"AAAA"}
        """
        let dyldBody = """
        {"procName":"lyrimuse","procPath":"/Applications/\(prod.displayName).app/Contents/MacOS/lyrimuse","bundleInfo":{"CFBundleShortVersionString":"1.4.0","CFBundleVersion":"1.4.0","CFBundleIdentifier":"\(prod.bundleIdentifier)"},"captureTime":"2026-08-30 18:33:01.5 +0800","exception":{"type":"EXC_CRASH","signal":"SIGABRT","codes":"0x0, 0x0"},"termination":{"code":1,"flags":518,"namespace":"DYLD","indicator":"Library missing","details":["(terminated at launch; ignore backtrace)"],"reasons":["Library not loaded: @rpath/Sparkle.framework/Versions/B/Sparkle","Referenced from: <UUID> /Applications/\(prod.displayName).app/Contents/MacOS/lyrimuse"]},"faultingThread":0,"threads":[{"id":1,"triggered":true,"frames":[]}],"usedImages":[]}
        """
        let dyld = CrashReportSummary.parse(fileName: "lyrimuse-2026-08-30-183301.ips", data: ips(dyldHeader, dyldBody))
        expectEqual(dyld != nil, true, "崩溃报告: DYLD 样本解析成功")
        if let dyld {
            expectEqual(dyld.processName, "lyrimuse", "崩溃报告: 进程名")
            expectEqual(dyld.version, "1.4.0", "崩溃报告: 版本")
            expectEqual(dyld.bugType, "309", "崩溃报告: bug_type 来自摘要行")
            expectEqual(dyld.timestamp, "2026-08-30 18:33:01.00 +0800", "崩溃报告: 时间戳优先取摘要行")
            expectEqual(dyld.exceptionSignal, "SIGABRT", "崩溃报告: 信号")
            expectEqual(dyld.terminationNamespace, "DYLD", "崩溃报告: termination namespace")
            expectEqual(dyld.terminationIndicator, "Library missing", "崩溃报告: termination indicator")
            expectEqual(dyld.terminationReasons.count, 2, "崩溃报告: reasons 两条")
            expectEqual(dyld.terminationDetails, ["(terminated at launch; ignore backtrace)"], "崩溃报告: details")
            expectEqual(dyld.faultingThreadIndex, 0, "崩溃报告: 故障线程号")
            expectEqual(dyld.frames.isEmpty && dyld.totalFrames == 0, true, "崩溃报告: 启动期崩溃零帧")
            expectEqual(dyld.parseNotes.isEmpty, true, "崩溃报告: 两段都解出来没有 note")
            let text = dyld.renderLines().joined(separator: "\n")
            expectEqual(text.contains("- lyrimuse-2026-08-30-183301.ips"), true, "崩溃报告: 渲染首行是文件名")
            expectEqual(text.contains("process: lyrimuse 1.4.0 ·"), true, "崩溃报告: 版本与构建号相同只写一次")
            expectEqual(text.contains("termination: DYLD · Library missing"), true, "崩溃报告: 渲染 termination")
            expectEqual(text.contains("reason: Library not loaded: @rpath/Sparkle.framework/Versions/B/Sparkle"), true, "崩溃报告: 渲染缺的库")
            expectEqual(text.contains("faulting thread 0: no frames recorded"), true, "崩溃报告: 零帧明说")
            expectEqual(dyld.belongsToApp(executableName: "lyrimuse", bundleIdentifier: prod.bundleIdentifier, appDisplayName: prod.displayName), true,
                        "崩溃报告归属: 本 App 的报告属于本 App")
            expectEqual(dyld.belongsToApp(executableName: "lyrimuse", bundleIdentifier: otherID, appDisplayName: otherName), false,
                        "崩溃报告归属: 本 App 的报告不混进别的 bundle id")
        }

        let frameJSON = (0..<20).map { i in
            "{\"imageIndex\":\(i % 2),\"imageOffset\":\(1000 + i),\"symbol\":\"sym\(i)\"" + (i == 0 ? ",\"sourceFile\":\"Foo.swift\",\"sourceLine\":42" : "") + "}"
        }.joined(separator: ",")
        let crashBody = """
        {"procName":"lyrimuse","procPath":"/Applications/\(prod.displayName).app/Contents/MacOS/lyrimuse","bundleInfo":{"CFBundleShortVersionString":"1.5.0","CFBundleVersion":"1.5.0.1000","CFBundleIdentifier":"\(prod.bundleIdentifier)"},"captureTime":"2026-09-06 02:00:00.0 +0800","osVersion":{"train":"macOS 27.0","build":"26A5416b"},"exception":{"type":"EXC_BAD_ACCESS","signal":"SIGSEGV","subtype":"KERN_INVALID_ADDRESS at 0x0"},"termination":{"namespace":"SIGNAL","indicator":"Segmentation fault: 11","flags":0,"code":11},"faultingThread":1,"threads":[{"frames":[{"imageIndex":1,"imageOffset":5}]},{"triggered":true,"frames":[\(frameJSON)]}],"usedImages":[{"name":"lyrimuse","base":0},{"name":"libswiftCore.dylib","base":0}]}
        """
        let crash = CrashReportSummary.parse(fileName: "lyrimuse-2026-09-06-020000.ips", data: ips("{not json", crashBody))
        expectEqual(crash != nil, true, "崩溃报告: 摘要行坏了只用正文")
        if let crash {
            expectEqual(crash.parseNotes, ["header unreadable"], "崩溃报告: note 记下摘要行没解出来")
            expectEqual(crash.timestamp, "2026-09-06 02:00:00.0 +0800", "崩溃报告: 时间戳退到正文 captureTime")
            expectEqual(crash.osVersion, "macOS 27.0 (26A5416b)", "崩溃报告: 系统版本退到正文 osVersion")
            expectEqual(crash.faultingThreadIndex, 1, "崩溃报告: 取故障线程而不是第 0 个")
            expectEqual(crash.totalFrames, 20, "崩溃报告: 记总帧数")
            expectEqual(crash.frames.count, CrashReportSummary.maxFrames, "崩溃报告: 只留前 15 帧")
            expectEqual(crash.frames[0].imageName, "lyrimuse", "崩溃报告: imageIndex → usedImages 名字")
            expectEqual(crash.frames[1].imageName, "libswiftCore.dylib", "崩溃报告: 第二帧的库名")
            expectEqual(crash.frames[0].sourceFile, "Foo.swift", "崩溃报告: 源文件")
            expectEqual(crash.frames[0].sourceLine, 42, "崩溃报告: 源行")
            let text = crash.renderLines().joined(separator: "\n")
            expectEqual(text.contains("process: lyrimuse 1.5.0 (1.5.0.1000)"), true, "崩溃报告: 构建号不同才带括号")
            expectEqual(text.contains("exception: EXC_BAD_ACCESS · SIGSEGV"), true, "崩溃报告: 渲染 exception")
            expectEqual(text.contains("faulting thread 1: showing 15 of 20 frames"), true, "崩溃报告: 帧数摘要")
            expectEqual(text.contains("lyrimuse  sym0 + 1000  (Foo.swift:42)"), true, "崩溃报告: 帧行格式")
            expectEqual(text.contains("sym15"), false, "崩溃报告: 第 16 帧起不渲染")
            expectEqual(text.contains("note: header unreadable"), true, "崩溃报告: note 渲染出来")
            expectEqual(crash.exceptionFrames.isEmpty && !text.contains("last exception backtrace"), true,
                        "崩溃报告: 没有 lastExceptionBacktrace 就不出这一段")
        }

        // 未捕获的 Objective-C 异常:故障线程只有 abort / 重抛,抛异常的位置在 lastExceptionBacktrace。
        let thrownJSON = (["__exceptionPreprocess", "objc_exception_throw"] + (0..<18).map { "thrown\($0)" }).enumerated().map { i, symbol in
            "{\"imageIndex\":\(i < 2 ? 1 : 0),\"imageOffset\":\(2000 + i),\"symbol\":\"\(symbol)\"}"
        }.joined(separator: ",")
        let abortBody = """
        {"procName":"lyrimuse","exception":{"type":"EXC_CRASH","signal":"SIGABRT"},"faultingThread":0,"threads":[{"frames":[{"imageIndex":1,"imageOffset":7,"symbol":"__pthread_kill"}]}],"lastExceptionBacktrace":[\(thrownJSON)],"usedImages":[{"name":"AppKit"},{"name":"libobjc.A.dylib"}]}
        """
        let abort = CrashReportSummary.parse(fileName: "lyrimuse-2026-11-02-144000.ips", data: ips("{}", abortBody))
        expectEqual(abort != nil, true, "崩溃报告: 带异常调用栈的报告解得出来")
        if let abort {
            expectEqual(abort.exceptionFrames.first?.symbol, "thrown0", "崩溃报告: 异常调用栈跳过开头抛异常的公共入口")
            expectEqual(abort.exceptionFrames.first?.imageName, "AppKit", "崩溃报告: 异常调用栈的库名")
            expectEqual(abort.totalExceptionFrames, 18, "崩溃报告: 异常调用栈总帧数不算公共入口")
            expectEqual(abort.exceptionFrames.count, CrashReportSummary.maxFrames, "崩溃报告: 异常调用栈只留前 15 帧")
            expectEqual(abort.frames.first?.symbol, "__pthread_kill", "崩溃报告: 故障线程照旧解")
            expectEqual(abort.exceptionLaterOwnFrames, [], "崩溃报告: 后面没有本进程的帧时为空")
            let text = abort.renderLines().joined(separator: "\n")
            expectEqual(text.contains("last exception backtrace: showing 15 of 18 frames"), true, "崩溃报告: 渲染异常调用栈")
            expectEqual(text.contains("AppKit  thrown0 + 2002"), true, "崩溃报告: 异常调用栈帧行格式")
            let exceptionAt = text.range(of: "last exception backtrace")?.lowerBound, faultingAt = text.range(of: "faulting thread 0")?.lowerBound
            expectEqual(exceptionAt != nil && faultingAt != nil && exceptionAt! < faultingAt!, true, "崩溃报告: 异常调用栈排在故障线程前")
        }
        // 第 15 帧之后才出现本进程的帧(布局回调里抛的异常就是这样):单独留最近的几个。
        let laterJSON = (["__exceptionPreprocess", "objc_exception_throw"] + (0..<30).map { "deep\($0)" }).enumerated().map { i, symbol in
            let own = [22, 25, 27, 29, 31].contains(i)
            return "{\"imageIndex\":\(i < 2 ? 1 : (own ? 2 : 0)),\"imageOffset\":\(3000 + i)\(own ? "" : ",\"symbol\":\"\(symbol)\"")}"
        }.joined(separator: ",")
        let laterBody = """
        {"procName":"lyrimuse","exception":{"type":"EXC_CRASH","signal":"SIGABRT"},"faultingThread":0,"threads":[{"frames":[]}],"lastExceptionBacktrace":[\(laterJSON)],"usedImages":[{"name":"AppKit"},{"name":"libobjc.A.dylib"},{"name":"lyrimuse"}]}
        """
        let later = CrashReportSummary.parse(fileName: "lyrimuse-2026-11-14-220000.ips", data: ips("{}", laterBody))
        expectEqual(later?.exceptionLaterOwnFrames.map(\.imageOffset), [3022, 3025, 3027, 3029],
                    "崩溃报告: 第 15 帧之后的本进程帧留最近的 4 个")

        // 系统框架自己的断言(EXC_BREAKPOINT 落在 AppKit 里):故障线程前十几帧全是系统帧,
        // 自家帧在后面;栈底 `dyld start` 上面那串入口帧不算。
        let faultJSON = (0..<30).map { i -> String in
            let image = i == 29 ? 3 : ([18, 21, 27, 28].contains(i) ? 2 : 0)
            return "{\"imageIndex\":\(image),\"imageOffset\":\(4000 + i)}"
        }.joined(separator: ",")
        let faultBody = """
        {"procName":"lyrimuse","exception":{"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},"faultingThread":0,"threads":[{"frames":[\(faultJSON)]}],"usedImages":[{"name":"AppKit"},{"name":"libobjc.A.dylib"},{"name":"lyrimuse"},{"name":"dyld"}]}
        """
        let fault = CrashReportSummary.parse(fileName: "lyrimuse-2026-11-17-192400.ips", data: ips("{}", faultBody))
        expectEqual(fault?.entryFrameStart, 27, "崩溃报告: 栈底 dyld 上面连续的本进程帧是入口")
        expectEqual(fault?.laterOwnFrames.map(\.imageOffset), [4018, 4021],
                    "崩溃报告: 故障线程第 15 帧之后的本进程帧单独留下,入口那串不算")
        let threadJSON = (0..<20).map { "{\"imageIndex\":\($0 == 19 ? 1 : ($0 == 18 ? 2 : 0)),\"imageOffset\":\(5000 + $0)}" }
            .joined(separator: ",")
        let threadBody = """
        {"procName":"lyrimuse","faultingThread":0,"threads":[{"frames":[\(threadJSON)]}],"usedImages":[{"name":"AppKit"},{"name":"libsystem_pthread.dylib"},{"name":"lyrimuse"}]}
        """
        let thread = CrashReportSummary.parse(fileName: "lyrimuse-2026-11-17-192500.ips", data: ips("{}", threadBody))
        expectEqual(thread?.entryFrameStart == nil && thread?.laterOwnFrames.map(\.imageOffset) == [5018], true,
                    "崩溃报告: 栈底不是 dyld(后台线程)就没有入口这一串")
        let entryOnlyJSON = (["__exceptionPreprocess", "objc_exception_throw"] + (0..<20).map { "x\($0)" }).enumerated().map { i, symbol in
            "{\"imageIndex\":\(i < 2 ? 1 : (i == 21 ? 3 : (i == 20 ? 2 : 0))),\"imageOffset\":\(6000 + i),\"symbol\":\"\(symbol)\"}"
        }.joined(separator: ",")
        let entryOnlyBody = """
        {"procName":"lyrimuse","faultingThread":0,"threads":[{"frames":[]}],"lastExceptionBacktrace":[\(entryOnlyJSON)],"usedImages":[{"name":"AppKit"},{"name":"libobjc.A.dylib"},{"name":"lyrimuse"},{"name":"dyld"}]}
        """
        let entryOnly = CrashReportSummary.parse(fileName: "lyrimuse-2026-11-17-192600.ips", data: ips("{}", entryOnlyBody))
        expectEqual(entryOnly?.exceptionLaterOwnFrames, [], "崩溃报告: 异常调用栈里只有入口那一串本进程帧时不补")
        expectEqual(entryOnly?.exceptionEntryFrameStart, 18, "崩溃报告: 异常调用栈的入口下标按去掉公共入口之后算")

        // 装了异常预处理器(SwallowedExceptionGuard):__exceptionPreprocess 和 objc_exception_throw 之间夹着预处理器的帧。
        let guardedJSON = ["__exceptionPreprocess", "closure #1 in static SwallowedExceptionGuard.install()",
                           "@objc closure #1 in static SwallowedExceptionGuard.install()", "objc_exception_throw",
                           "-[NSException raise]", "culprit()"].enumerated().map { i, symbol in
            "{\"imageIndex\":0,\"imageOffset\":\(3000 + i),\"symbol\":\"\(symbol)\"}"
        }.joined(separator: ",")
        let guardedBody = """
        {"procName":"lyrimuse","exception":{"type":"EXC_CRASH","signal":"SIGABRT"},"faultingThread":0,"threads":[{"frames":[]}],"lastExceptionBacktrace":[\(guardedJSON)],"usedImages":[{"name":"lyrimuse"}]}
        """
        let guarded = CrashReportSummary.parse(fileName: "lyrimuse-2026-11-02-180000.ips", data: ips("{}", guardedBody))
        expectEqual(guarded?.exceptionFrames.map { $0.symbol ?? "" }, ["-[NSException raise]", "culprit()"],
                    "崩溃报告: 异常调用栈从 objc_exception_throw 的下一帧起,预处理器的帧不算")

        // 吞掉的异常守卫:普通同步代码和正在跑的任务里都不算「线程上残留着任务」。
        do {
            expectEqual(SwallowedExceptionGuard.taskLeftOnCurrentThread(), false, "异常守卫: 不在任务里时不报")
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var seen: (inTask: Bool, left: Bool) = (false, true)
            Task.detached {
                seen = (withUnsafeCurrentTask { $0 != nil }, SwallowedExceptionGuard.taskLeftOnCurrentThread())
                done.signal()
            }
            done.wait()
            expectEqual(seen.inTask, true, "异常守卫: 任务里读得到当前任务")
            expectEqual(seen.left, false, "异常守卫: 正在跑的任务栈里有并发运行时的帧,不算残留")
            let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            let entry = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/StorageMigrationRunner.swift"), encoding: .utf8)) ?? ""
            expectEqual(sourceHas(sourceBody("static func main()", in: entry), "DisplayCycleLimit.registerNonAsserting() SwallowedExceptionGuard.install() StorageMigrationRunner.runAtLaunch() LyrimuseApp.main()"), true,
                        "异常守卫(契约): App 入口先登记显示周期上限不崩,再在一切别的代码之前装上守卫")
            let scratch = InMemoryUserDefaults.make()!
            expectEqual(scratch.object(forKey: DisplayCycleLimit.assertKey) == nil, true, "显示周期上限: 登记前没有这一项")
            DisplayCycleLimit.registerNonAsserting(in: scratch)
            expectEqual(scratch.object(forKey: DisplayCycleLimit.assertKey) as? Bool, false, "显示周期上限: 登记成不崩(AppKit 读的就是这个键)")
            expectEqual(DisplayCycleLimit.assertKey, "NSWindowAssertWhenDisplayCycleLimitReached", "显示周期上限: 键名照 AppKit 原样")
        }

        let collectorHeader = """
        {"app_name":"collector","timestamp":"2026-09-06 01:00:00.00 +0800","app_version":"???","bug_type":"309","os_version":"macOS 27.0 (26A5416b)","incident_id":"BBBB"}
        """
        let collectorBody = """
        {"procName":"collector","procPath":"/Users/USER/*/\(otherName).app/Contents/Resources/collector","exception":{"type":"EXC_CRASH","signal":"SIGKILL (Code Signature Invalid)"},"termination":{"namespace":"CODESIGNING","indicator":"Launch Constraint Violation","flags":66,"code":4},"faultingThread":0,"threads":[{"frames":[]}]}
        """
        let devCollector = CrashReportSummary.parse(fileName: "collector-2026-09-06-010000.ips", data: ips(collectorHeader, collectorBody))
        expectEqual(devCollector?.bundleIdentifier == nil, true, "崩溃报告: collector 没有 bundle id")
        expectEqual(devCollector?.belongsToApp(executableName: "lyrimuse", bundleIdentifier: otherID, appDisplayName: otherName), true,
                    "崩溃报告归属: 另一个同名包里的引擎属于那个包(按包名判,家目录已被 macOS 改写)")
        expectEqual(devCollector?.belongsToApp(executableName: "lyrimuse", bundleIdentifier: prod.bundleIdentifier, appDisplayName: prod.displayName), false,
                    "崩溃报告归属: 别的包的引擎不混进本 App")
        let foreignBody = """
        {"procName":"collector","procPath":"/Applications/Other.app/Contents/MacOS/collector","termination":{"namespace":"SIGNAL","indicator":"Abort trap: 6"}}
        """
        let foreign = CrashReportSummary.parse(fileName: "collector-2026-09-06-010500.ips", data: ips("{\"app_name\":\"collector\"}", foreignBody))
        expectEqual(foreign?.belongsToApp(executableName: "lyrimuse", bundleIdentifier: prod.bundleIdentifier, appDisplayName: prod.displayName), false,
                    "崩溃报告归属: 别家叫 collector 的进程被排除")
        let engineBody = """
        {"procName":"lyrimuse-engine","procPath":"/Applications/\(prod.displayName).app/Contents/Resources/lyrimuse-engine","termination":{"namespace":"SIGNAL","indicator":"Abort trap: 6"}}
        """
        let engine = CrashReportSummary.parse(fileName: "lyrimuse-engine-2026-10-01-010000.ips", data: ips("{\"app_name\":\"lyrimuse-engine\"}", engineBody))
        expectEqual(engine?.belongsToApp(executableName: "lyrimuse", bundleIdentifier: prod.bundleIdentifier, appDisplayName: prod.displayName), true,
                    "崩溃报告归属: 包里的引擎(lyrimuse-engine)算本 App")

        // 主程序 UUID:摘要行的 slice_uuid 优先,没有时按 usedImages 找主程序那一项。签名约束样本照本机真实报告(带自身启动约束的
        // 小程序被内核以 Launch Constraint Violation 杀掉)的形状写:零帧,主程序那一项没名字也没路径,第二项是 dyld。
        let lcvUUID = "E59DF109-E63D-3513-A00D-7C7D7AB37367"
        let lcvHeader = """
        {"app_name":"lyrimuse-engine","timestamp":"2026-11-24 20:25:37.00 +0800","app_version":"","slice_uuid":"e59df109-e63d-3513-a00d-7c7d7ab37367","build_version":"","platform":0,"bug_type":"309","os_version":"macOS 27.0 (26A5416b)","incident_id":"CCCC","name":"lyrimuse-engine"}
        """
        let lcvBody = """
        {"procName":"lyrimuse-engine","procPath":"/Applications/\(prod.displayName).app/Contents/Resources/lyrimuse-engine","exception":{"codes":"0x0000000000000000, 0x0000000000000000","rawCodes":[0,0],"type":"EXC_CRASH","signal":"SIGKILL (Code Signature Invalid)"},"termination":{"flags":66,"code":4,"namespace":"CODESIGNING","indicator":"Launch Constraint Violation"},"faultingThread":0,"threads":[{"triggered":true,"id":42236371}],"usedImages":[{"source":"P","arch":"arm64","base":4362141696,"size":16384,"uuid":"e59df109-e63d-3513-a00d-7c7d7ab37367","name":""},{"source":"P","arch":"arm64e","base":4362633216,"size":786432,"uuid":"b6c0f697-046b-3606-96f7-042154b70ab9","path":"/usr/lib/dyld","name":"dyld"},{"size":0,"source":"A","base":0,"uuid":"00000000-0000-0000-0000-000000000000"}]}
        """
        let lcv = CrashReportSummary.parse(fileName: "lyrimuse-engine-2026-11-24-202537.ips", data: ips(lcvHeader, lcvBody))
        expectEqual([lcv?.mainImageUUID, lcv?.terminationIndicator], [lcvUUID, "Launch Constraint Violation"],
                    "主程序 UUID: 签名约束杀掉的报告也有,取摘要行的 slice_uuid、统一大写")
        expectEqual(lcv?.renderLines().contains("  uuid: \(lcvUUID)"), true, "主程序 UUID: 诊断导出里列出来")
        expectEqual(CrashReportSummary.parse(fileName: "x.ips", data: ips("{not json", lcvBody))?.mainImageUUID, lcvUUID,
                    "主程序 UUID: 摘要行坏了取 usedImages 第一项没名字也没路径的那一项,不取 dyld")
        expectEqual(CrashReportSummary.parse(fileName: "x.ips", data: ips(#"{"slice_uuid":"00000000-0000-0000-0000-000000000000"}"#, lcvBody))?.mainImageUUID,
                    lcvUUID, "主程序 UUID: 摘要行的全 0 不算,退到正文")
        expectEqual(dyld?.mainImageUUID == nil && crash?.mainImageUUID == nil, true,
                    "主程序 UUID: 摘要行没有、usedImages 也没有 uuid 时为 nil")
        let appPath = "/Applications/\(prod.displayName).app/Contents/MacOS/lyrimuse"
        func bodyUUID(_ images: String) -> String? {
            CrashReportSummary.parse(fileName: "x.ips", data: ips(#"{"app_name":"lyrimuse"}"#,
                #"{"procName":"lyrimuse","procPath":"\#(appPath)","usedImages":[\#(images)]}"#))?.mainImageUUID
        }
        expectEqual([bodyUUID(#"{"name":"dyld","path":"/usr/lib/dyld","uuid":"11111111-1111-1111-1111-111111111111"},{"name":"x","path":"\#(appPath)","uuid":"30ba733c-0a22-37c8-836d-5797a375f8b6"}"#),
                     bodyUUID(#"{"name":"AppKit","uuid":"11111111-1111-1111-1111-111111111111"},{"name":"lyrimuse","uuid":"30ba733c-0a22-37c8-836d-5797a375f8b6"}"#),
                     bodyUUID(#"{"name":"AppKit","uuid":"11111111-1111-1111-1111-111111111111"}"#),
                     bodyUUID(#"{"name":"lyrimuse","path":"\#(appPath)","uuid":"not-a-uuid"}"#)],
                    ["30BA733C-0A22-37C8-836D-5797A375F8B6", "30BA733C-0A22-37C8-836D-5797A375F8B6", nil, nil],
                    "主程序 UUID: 按路径、再按进程名找主程序那一项;第一项是别的库时不猜,写法不对的不算")

        // 调试深链 debug/crash 造的崩溃:同一进程号、时间对得上、说明是这一句才标 simulated。
        let simNotes = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrimuse-selftest-simulated-crash-\(getpid())-\(UUID().uuidString)")
        SimulatedCrash.record(pid: 4242, in: simNotes)
        WindowFrameLimit.write(WindowFrameLimit.notePrefix + "window=none", pid: 4244, in: simNotes)
        let simNow = Date()
        func simulated(pid: Int, modified: Date) -> Bool {
            var report = CrashReportSummary(fileName: "lyrimuse-x.ips")
            report.pid = pid
            return SimulatedCrash.attach(to: &report, in: simNotes, reportModified: modified) && report.simulated
        }
        expectEqual([simulated(pid: 4242, modified: simNow), simulated(pid: 4243, modified: simNow),
                     simulated(pid: 4242, modified: simNow.addingTimeInterval(WindowFrameLimit.noteMatchWindow + 60)),
                     simulated(pid: 4244, modified: simNow)],
                    [true, false, false, false],
                    "模拟崩溃: 同一进程号、时间对得上才标;别的进程号、隔太久、窗口帧上限那种说明都不标")
        var shownSimulated = CrashReportSummary(fileName: "lyrimuse-x.ips")
        shownSimulated.simulated = true
        expectEqual(shownSimulated.renderLines().contains("  simulated: \(SimulatedCrash.noteLine)"), true, "模拟崩溃: 诊断导出里标明")
        try? FileManager.default.removeItem(at: simNotes)

        // 宽容解析的边界
        let headerOnly = CrashReportSummary.parse(fileName: "x.ips", data: ips(dyldHeader, "garbage {"))
        expectEqual(headerOnly?.parseNotes, ["body unreadable"], "崩溃报告: 正文坏了只用摘要行")
        expectEqual(headerOnly?.processName, "lyrimuse", "崩溃报告: 摘要行里的进程名还在")
        expectEqual(CrashReportSummary.parse(fileName: "x.ips", data: ips("garbage", "more garbage")) == nil, true, "崩溃报告: 两段都坏 → nil")
        expectEqual(CrashReportSummary.parse(fileName: "x.ips", data: Data()) == nil, true, "崩溃报告: 空文件 → nil")
        expectEqual(CrashReportSummary.parse(fileName: "x.ips", data: "   \n  \n".data(using: .utf8)!) == nil, true, "崩溃报告: 只有空白 → nil")
        let bodyOnly = CrashReportSummary.parse(fileName: "x.ips", data: crashBody.data(using: .utf8)!)
        expectEqual(bodyOnly?.processName, "lyrimuse", "崩溃报告: 没有摘要行、整份是正文也认")
        expectEqual(bodyOnly?.totalFrames, 20, "崩溃报告: 整份正文的帧照常解")
        let arrayTop = CrashReportSummary.parse(fileName: "x.ips", data: ips("[1,2]", "[3]"))
        expectEqual(arrayTop == nil, true, "崩溃报告: 顶层不是对象 → nil 不崩")

        // 每进程限量
        func stub(_ name: String, _ ts: String) -> CrashReportSummary {
            var s = CrashReportSummary(fileName: "\(name)-\(ts).ips"); s.processName = name; s.timestamp = ts; return s
        }
        let many = (1...5).map { stub("lyrimuse", "2026-09-0\($0) 00:00:00") } + (1...4).map { stub("collector", "2026-09-1\($0) 00:00:00") }
        let picked = CrashReportSummary.select(many, perProcessLimit: 3)
        expectEqual(picked.count, 6, "崩溃报告挑选: 两个进程各 3 份")
        expectEqual(picked.filter { $0.processName == "lyrimuse" }.count, 3, "崩溃报告挑选: App 那 3 份没被引擎挤掉")
        expectEqual(picked.first { $0.processName == "lyrimuse" }?.timestamp, "2026-09-05 00:00:00", "崩溃报告挑选: 同进程按时间倒序,最新的在前")
        expectEqual(picked.first { $0.processName == "collector" }?.timestamp, "2026-09-14 00:00:00", "崩溃报告挑选: collector 同理")
        expectEqual(CrashReportSummary.select([], perProcessLimit: 3).isEmpty, true, "崩溃报告挑选: 空输入空输出")
        expectEqual(CrashReportSummary.select(many, perProcessLimit: 0).isEmpty, true, "崩溃报告挑选: 限量 0 → 空")

        // 真报告全解一遍(默认不跑):LYRIMUSE_LIVE_CRASHREPORTS=1 时读本机 DiagnosticReports 里 lyrimuse-*.ips。
        if ProcessInfo.processInfo.environment["LYRIMUSE_LIVE_CRASHREPORTS"] == "1" {
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { $0.hasPrefix("lyrimuse-") && $0.hasSuffix(".ips") }.sorted()
            print("live: \(names.count) real report(s)")
            for name in names {
                let data = (try? Data(contentsOf: dir.appendingPathComponent(name))) ?? Data()
                let parsed = CrashReportSummary.parse(fileName: name, data: data)
                expectEqual(parsed != nil, true, "崩溃报告(真): \(name) 解析成功")
                expectEqual(parsed?.parseNotes.isEmpty, true, "崩溃报告(真): \(name) 两段都解出来")
                expectEqual(parsed?.terminationIndicator != nil, true, "崩溃报告(真): \(name) 有 termination indicator")
            }
            if let last = names.last, let data = try? Data(contentsOf: dir.appendingPathComponent(last)),
               let parsed = CrashReportSummary.parse(fileName: last, data: data) {
                for line in parsed.renderLines() { print("   ", line) }
            }
        }
    }

    // ---- 诊断导出:健康检查那一段 ----
    do {
        print("\n== 诊断导出:健康检查 ==")
        expectEqual(H.arguments, ["healthcheck", "-probe-timeout", "\(H.probeBudgetSeconds)s"],
                    "健康检查: 联网探测的时限显式传给引擎")
        // 引擎到点之后最多再等 2 秒收尾(healthProbeGrace),本地检查不到 1 秒。
        expectEqual(TimeInterval(H.probeBudgetSeconds) + 2 + 1 < H.timeoutSeconds, true,
                    "健康检查: 探测时限 + 收尾 + 本地检查要留在子进程超时以内")
        let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let engineSource = (try? String(contentsOfFile: repoRoot.appendingPathComponent(
            "lyrimuse-engine/healthcheckcli.go").path, encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(engineSource, contain: "fs.Duration(\"probe-timeout\""), true,
                    "健康检查: 引擎认 -probe-timeout 这个参数")
        expectEqual(sourceBytes(engineSource, contain: "healthProbeGrace  = 2 * time.Second"), true,
                    "健康检查: 引擎的收尾时限还是上面按的 2 秒")

        let killed = H.reportLines(stdout: "", stderr: "api call: GET kuwo.cn/x FAILED\n", status: 15, timedOut: true)
        expectEqual(killed.first?.contains("did not finish within 15s"), true,
                    "健康检查: 一行没吐就被超时终止时,如实写超时")
        expectEqual(killed.contains("api call: GET kuwo.cn/x FAILED"), true,
                    "健康检查: stdout 为空时 stderr 照样附上")
        expectEqual(H.reportLines(stdout: "", stderr: "", status: 2, timedOut: false),
                    ["(engine healthcheck produced no output, exit code 2)"],
                    "健康检查: 没超时的空输出报退出码,stderr 为空不加附注")
        let partial = H.reportLines(stdout: "  ok   配置文件  x\n", stderr: "", status: 15, timedOut: true)
        expectEqual(partial.first, "  ok   配置文件  x", "健康检查: 有输出时原样保留")
        expectEqual(partial.last?.contains("may be incomplete"), true, "健康检查: 有输出但被终止时标明可能不全")
        expectEqual(H.reportLines(stdout: "a\nb", stderr: "", status: 0, timedOut: false), ["a", "b"],
                    "健康检查: 正常跑完只有报告本体")

        let repeated = (1...12).map { "api call: GET host/path elapsed_ms=\($0)" }
        let folded = H.collapseRepeatedLines(repeated)
        expectEqual(folded.count, 3, "重复行折叠: 满 12 条同类只留首尾,中间一行省略说明")
        expectEqual(folded.first, repeated.first, "重复行折叠: 第一条原样")
        expectEqual(folded.last, repeated.last, "重复行折叠: 最后一条原样")
        expectEqual(folded.dropFirst().first?.contains("又重复了 10 次"), true, "重复行折叠: 省略说明写中间省了几条")
        let eleven = Array(repeated.prefix(11))
        expectEqual(H.collapseRepeatedLines(eleven), eleven, "重复行折叠: 不到 12 条原样保留")
    }

    // ---- 主线程卡顿探针 ----
    do {
        print("\n== 主线程卡顿探针 ==")
        // 引擎判 App 状态过期:放歌时 15 秒、别的状态 90 秒(appstate.go appStateFreshnessFor):探针要在那之前留下记录。
        expectEqual(W.stallThreshold <= W.sampleAfter && W.hangAfter + W.probeInterval < 15, true,
                    "卡顿探针: 起采不早于记一行停顿,卡顿那一行最晚隔一拍报出,都早于引擎判过期")
        // 起采比判卡顿至少早一拍(14 章决策 244):sample 起来到第一次取样要零点几到一秒多,卡满 5 秒才起采常常已经恢复。
        expectEqual([W.sampleAfter, W.hangAfter], [3, 5], "卡顿探针: 卡满 3 秒起采、卡满 5 秒才算一次卡顿(跟统计口径绑着)")
        expectEqual(W.sampleAfter + W.probeInterval <= W.hangAfter, true, "卡顿探针: 起采比判卡顿至少早一拍")
        expectEqual(PlaybackStatePublisher.lateHeartbeatSeconds(for: .playing) < 15
                    && PlaybackStatePublisher.lateHeartbeatSeconds(for: .paused) < 90
                    && PlaybackStatePublisher.lateHeartbeatSeconds(for: .idle) < 90, true, "卡顿探针: 保活晚到的记录早于引擎判过期")

        let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let redirect = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/lyrimuse/Settings/StandardStreamRedirect.swift"),
                                    encoding: .utf8)) ?? ""
        let uninstall = (try? String(contentsOf: repoRoot.appendingPathComponent("scripts/uninstall.sh"), encoding: .utf8)) ?? ""
        let rotate = redirect.range(of: "FileIO.move(url, to: archiveURL)")
        let open = redirect.range(of: "let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)")
        expectEqual(rotate != nil && open != nil && rotate!.lowerBound < open!.lowerBound
                    && uninstall.contains(#"[[ -e "$LOG_DIR" ]] && TO_DELETE+=("$LOG_DIR")"#)
                    && uninstall.contains(#""$OLD_LOGS/lyrimuse-app.log.old""#), true,
                    "App 日志: 打开之前超过上限先挪成 .old,卸载脚本连日志目录和旧位置那份一并清理")

        var tracker = W.Tracker()
        expectEqual(tracker.shouldProbe(now: 100), true, "卡顿探针: 没有在等的探测就投一个")
        expectEqual(tracker.shouldProbe(now: 101), false, "卡顿探针: 上一个还没被执行到就不再投")
        expectEqual(tracker.check(now: 104), nil, "卡顿探针: 等了 4 秒还不算卡顿")
        expectEqual(tracker.check(now: 105), .stillStalled(seconds: 5), "卡顿探针: 等满 5 秒报一次")
        expectEqual(tracker.check(now: 106), nil, "卡顿探针: 同一次卡顿只报一次")
        expectEqual(tracker.answered(now: 107.5), .recovered(seconds: 7.5), "卡顿探针: 恢复时报一共卡了多久")
        expectEqual(tracker.answered(now: 108), nil, "卡顿探针: 没有在等的探测,迟到的回应不算")
        expectEqual(tracker.shouldProbe(now: 108), true, "卡顿探针: 恢复之后接着投")
        expectEqual(tracker.answered(now: 108.2), nil, "卡顿探针: 0.2 秒内执行到不算卡")
        expectEqual(tracker.shouldProbe(now: 110), true, "卡顿探针: 下一轮")
        expectEqual(tracker.answered(now: 113), .recovered(seconds: 3), "卡顿探针: 卡满 3 秒算一次")
        expectEqual(tracker.shouldProbe(now: 120), true, "卡顿探针: 再下一轮")
        expectEqual(tracker.check(now: 126), .stillStalled(seconds: 6), "卡顿探针: 新的一次卡顿重新报")

        // 起采(14 章决策 244):卡满 3 秒起采、早于卡满 5 秒报卡顿;没满 5 秒就恢复的交出一次「丢掉」。
        var early = W.Tracker()
        _ = early.shouldProbe(now: 300)
        expectEqual([early.untilSample(now: 302).map { "\($0)" }, early.checkSample(now: 302.9).map { "\($0)" }], ["1.0", nil],
                    "起采: 还没等满 3 秒不起,算得出还差几秒")
        expectEqual(early.checkSample(now: 303), .sample(seconds: 3), "起采: 等满 3 秒起采")
        expectEqual([early.checkSample(now: 304) == nil, early.untilSample(now: 304) == nil, early.check(now: 304) == nil],
                    [true, true, true], "起采: 一次停顿只起一次,起了之后不再另排;4 秒还不算卡顿")
        expectEqual(early.answered(now: 304.5), .recovered(seconds: 4.5), "起采: 恢复照报停了多久")
        expectEqual([early.takeDiscardedSample(), early.takeDiscardedSample()], [.sampleDiscarded(seconds: 4.5), nil],
                    "起采: 没满 5 秒就恢复,采到的丢掉(只交一次)")
        _ = early.shouldProbe(now: 310)
        expectEqual([early.checkSample(now: 313.5), early.check(now: 315), early.answered(now: 318), early.takeDiscardedSample()],
                    [.sample(seconds: 3.5), .stillStalled(seconds: 5), .recovered(seconds: 8), nil],
                    "起采: 卡满 5 秒算成卡顿的那份留着,恢复时不丢")
        _ = early.shouldProbe(now: 320)
        expectEqual([early.answered(now: 324), early.takeDiscardedSample()], [.recovered(seconds: 4), nil],
                    "起采: 没起采的停顿恢复时没有要丢的")
        _ = early.shouldProbe(now: 330)
        _ = early.checkSample(now: 333)
        _ = early.answered(now: 334)
        _ = early.shouldProbe(now: 340)
        expectEqual([early.answered(now: 340.5), early.takeDiscardedSample()], [nil, nil], "起采: 投新探测清掉上一次的起采标记")
        _ = early.shouldProbe(now: 350)
        expectEqual([early.check(now: 356), early.checkSample(now: 356)], [.stillStalled(seconds: 6), .sample(seconds: 6)],
                    "起采: 拍子误了、卡满 5 秒还没起采的,照样起一次")

        // 起采那份的收尾(14 章决策 244):采完且判过才动手、只动一次;判了丢掉的还没轮到就不跑,没采成的一律删。
        let ticketKey = "selftest.stallSampleTicket.\(getpid())"
        let ticketActivity = TelemetryActivity(defaults: .standard, key: ticketKey, recording: .on)
        let ticket = ticketActivity.noteHang(nil)
        ticketActivity.clear()
        ticketActivity.waitForPendingWrites()
        UserDefaults.standard.removeObject(forKey: ticketKey)
        expectEqual(ticket != nil, true, "采样收尾: 拿得到一张回执")
        var keptAfter = S()
        expectEqual([keptAfter.begin() ? S.Action.wait : .drop, keptAfter.finish(succeeded: true), keptAfter.keep(ticket), keptAfter.discard()],
                    [.wait, .wait, .commit(ticket), .wait], "采样收尾: 先采完、后算成卡顿,算成时留下;之后再判丢掉不改")
        var keptBefore = S()
        expectEqual([keptBefore.keep(nil), keptBefore.begin() ? S.Action.wait : .drop, keptBefore.finish(succeeded: true)],
                    [.wait, .wait, .commit(nil)], "采样收尾: 先算成卡顿(遥测关着没回执)、后采完,采完时留下")
        var droppedRunning = S()
        expectEqual([droppedRunning.begin() ? S.Action.wait : .drop, droppedRunning.discard(), droppedRunning.keep(ticket),
                     droppedRunning.finish(succeeded: true)],
                    [.wait, .wait, .wait, .drop], "采样收尾: 正在采时判丢掉,跑完删掉,后来的留下不作数")
        var droppedFinished = S()
        _ = droppedFinished.begin()
        expectEqual([droppedFinished.finish(succeeded: true), droppedFinished.discard()], [.wait, .drop],
                    "采样收尾: 采完了还没判,判丢掉时删")
        var droppedQueued = S()
        expectEqual([droppedQueued.discard(), droppedQueued.begin() ? S.Action.wait : .drop], [.wait, .drop],
                    "采样收尾: 还在排队就判了丢掉,不跑")
        var failed = S()
        _ = failed.begin()
        expectEqual([failed.keep(ticket), failed.finish(succeeded: false), failed.finish(succeeded: true)], [.wait, .drop, .wait],
                    "采样收尾: 没采成的留下也删临时文件,只收一次尾")

        // 节流标记(14 章决策 202):停顿期间任何一次看到主线程被系统压着就算,报过卡顿之后才看到的另报一次。
        var throttled = W.Tracker()
        _ = throttled.shouldProbe(now: 200)
        expectEqual(throttled.observe(throttle: []), nil, "节流标记: 没看到不报")
        expectEqual(throttled.observe(throttle: [T.locked]), nil, "节流标记: 还没报卡顿时只记下")
        expectEqual(throttled.check(now: 205), .stillStalled(seconds: 5, throttle: [T.locked]), "节流标记: 报卡顿时带上")
        expectEqual(throttled.observe(throttle: [T.locked]), nil, "节流标记: 没多出新原因不再报")
        expectEqual(throttled.observe(throttle: [T.lowPriority]), .throttled([T.locked, T.lowPriority]),
                    "节流标记: 报过之后多出新原因,带上并起来的全部再报")
        expectEqual(throttled.answered(now: 210), .recovered(seconds: 10, throttle: [T.locked, T.lowPriority]), "节流标记: 恢复时带上")
        expectEqual(throttled.observe(throttle: [T.locked]), nil, "节流标记: 没有在等的探测不记")
        _ = throttled.shouldProbe(now: 220)
        expectEqual(throttled.check(now: 225), .stillStalled(seconds: 5), "节流标记: 新的一次从头算")
        expectEqual(throttled.observe(throttle: [T.locked]), .throttled([T.locked]), "节流标记: 卡住之后才锁屏也算")
        expectEqual([T.Reading(screenLocked: false, priority: 46).reasons, T.Reading(screenLocked: false, priority: 5).reasons,
                     T.Reading(screenLocked: false, priority: 4).reasons, T.Reading(screenLocked: true, priority: 31).reasons,
                     T.Reading(screenLocked: true, priority: 0).reasons, T.Reading(screenLocked: false, priority: nil).reasons],
                    [[], [], [T.lowPriority], [T.locked], [T.locked, T.lowPriority], []],
                    "节流判据: 锁屏,或主线程优先级落到后台档(4 及以下);读不到优先级不算")
        expectEqual([T.Reading(simulating: T.locked)?.reasons, T.Reading(simulating: T.lowPriority)?.reasons,
                     T.Reading(simulating: T.notThrottled)?.reasons],
                    [[T.locked], [T.lowPriority], []], "节流判据: 调试深链造的读数各对上一种,none 是没被压着")
        expectEqual(T.simulatable.filter { !T.reasons.contains($0) }, [T.notThrottled], "节流判据: 上报的取值里没有 none")
        expectEqual(T.Reading(simulating: "asleep") == nil && T.logNote([], priority: 4) == "", true, "节流判据: 认不出的不造;没看到节流时日志不加说明")
        expectEqual(T.logNote([T.lowPriority, T.locked], priority: 4), " (throttled: locked,low_priority; main thread priority 4)",
                    "节流判据: 日志说明")
        let cap = W.throttledIdleCPUMilliseconds
        expectEqual([W.isThrottledIdle(throttle: [T.locked], mainCPUMilliseconds: 0), W.isThrottledIdle(throttle: [T.locked, T.lowPriority], mainCPUMilliseconds: cap),
                     W.isThrottledIdle(throttle: [T.lowPriority], mainCPUMilliseconds: 0),
                     W.isThrottledIdle(throttle: [T.locked], mainCPUMilliseconds: cap + 1), W.isThrottledIdle(throttle: [], mainCPUMilliseconds: 0),
                     W.isThrottledIdle(throttle: [T.locked], mainCPUMilliseconds: nil)],
                    [true, true, false, false, false, false],
                    "采栈条件: 锁着屏、CPU 不超过上限的不采;只是优先级低的(堵在同步调用里同样几乎不用 CPU)、真在算的、没被压着的、读不到 CPU 时间的照采")
        // 锁屏标志位(14 章决策 231):由通知维护,通知在自己的队列上收,主线程堵着也收得到;没开始听时照旧当场问。
        // 用本进程自己的通知名,别发系统的锁屏通知(正在跑的 Lyrimuse 会去拆关着的窗口)。
        let lockState = ScreenLockState(lockedName: Notification.Name("me.yudaotor.lyrimuse.selftest.locked.\(getpid())"),
                                        unlockedName: Notification.Name("me.yudaotor.lyrimuse.selftest.unlocked.\(getpid())"))
        lockState.start(initial: { true })
        let initialLocked = lockState.isLocked
        func waitLock(_ expected: Bool, posting name: String) -> Bool {
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("me.yudaotor.lyrimuse.selftest.\(name).\(getpid())"), object: nil, userInfo: nil, deliverImmediately: true)
            // 主线程在这里干等、不跑 run loop:收通知不能靠主线程。
            let deadline = Date().addingTimeInterval(3)
            while lockState.isLocked != expected, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
            return lockState.isLocked == expected
        }
        let unlockedSeen = waitLock(false, posting: "unlocked")
        let lockedSeen = waitLock(true, posting: "locked")
        lockState.stop()
        expectEqual([initialLocked, unlockedSeen, lockedSeen], [true, true, true],
                    "锁屏标志位: 初值取启动时问到的,之后跟着解锁 / 锁屏通知变,主线程堵着也收得到")

        // 真读数:在别的线程上读一条被压到后台档的线程(看门狗就是这样读主线程的)。
        var bgPort: mach_port_t = 0
        let bgReady = DispatchSemaphore(value: 0), bgDone = DispatchSemaphore(value: 0)
        let bgThread = Thread {
            setpriority(PRIO_DARWIN_THREAD, 0, PRIO_DARWIN_BG)
            bgPort = pthread_mach_thread_np(pthread_self())
            bgReady.signal()
            bgDone.wait()
        }
        bgThread.start()
        bgReady.wait()
        // bgReady 只说明线程开跑,不保证它已经 park 到 bgDone.wait();重活一起跑时 BG 档线程会卡在 signal 和 wait 之间、
        // 被读成「在跑」。循环读到「在等」(线程此刻必然会 park,收敛可靠);上限只有真 bug 时才等得满,别往短里调:忙的时候后台档线程
        // 可能好几秒排不上 CPU。
        var bgReading = T.read(thread: bgPort)
        let bgParkDeadline = Date().addingTimeInterval(15)
        while bgReading.runState != .waiting, Date() < bgParkDeadline {
            Thread.sleep(forTimeInterval: 0.005)
            bgReading = T.read(thread: bgPort)
        }
        bgDone.signal()
        // 主线程运行状态(14 章决策 388):堵在信号量上的读到「在等」,空转的读到「在跑」。后台档的线程空转、CPU 全让给别人时也是
        // 这一种,「排不上」就靠它跟「在等」分开。
        expectEqual(bgReading.runState, .waiting, "运行状态: 等信号量的线程读到 waiting")
        let spinning = SpinFlag()
        let spinReady = DispatchSemaphore(value: 0)
        let spinThread = Thread {
            setpriority(PRIO_DARWIN_THREAD, 0, PRIO_DARWIN_BG)
            spinning.port = pthread_mach_thread_np(pthread_self())
            spinReady.signal()
            while !spinning.stop {}
        }
        spinThread.start()
        spinReady.wait()
        let spinReading = T.read(thread: spinning.port)
        spinning.stop = true
        expectEqual([spinReading.runState == .running, spinReading.priority.map { $0 <= T.lowPriorityCeiling } ?? false], [true, true],
                    "运行状态: 要跑的线程(含排着队的)读到 running,连同优先级")
        expectEqual([1, 2, 3, 4, 5, 0, 9].map { Sched.RunState(rawRunState: $0) }, [.running, .stopped, .waiting, .uninterruptible, .halted, nil, nil],
                    "运行状态: TH_STATE_* 逐个对上,认不出的不报")
        // 三种「没节流标记、几乎没用 CPU」的停顿各长什么样。
        var blocked = Sched(), starved = Sched(), suspended = Sched()
        for now in [2.0, 4.1, 6.0] {
            blocked.observe(runState: .waiting, priority: 31)
            blocked.noteTick(due: now, now: now + 0.1)
            starved.observe(runState: .running, priority: now == 4.1 ? 20 : 31)
            starved.noteTick(due: now, now: now + 0.2)
        }
        suspended.observe(runState: .waiting, priority: 31)
        suspended.noteTick(due: 2, now: 9.5)
        suspended.noteTick(due: 11.5, now: 11.6)
        expectEqual([blocked, starved, suspended].map { "\($0.runState?.rawValue ?? "-") \($0.priority ?? -1) \(($0.watchdogLateMilliseconds ?? 0) >= 1000)" },
                    ["waiting 31 false", "running 20 false", "waiting 31 true"],
                    "停顿里的主线程: 在等、排不上、整个进程没轮到三种分得开;优先级取最低的,看门狗取最晚的一拍")
        expectEqual(abs((starved.watchdogLateMilliseconds ?? 0) - 200) <= 1 && abs((blocked.watchdogLateMilliseconds ?? 0) - 100) <= 1, true,
                    "停顿里的主线程: 看门狗晚了多少按毫秒记")
        var mixed = Sched()
        mixed.observe(runState: .running, priority: nil)
        mixed.observe(runState: .waiting, priority: nil)
        let tied = mixed.runState
        mixed.observe(runState: .running, priority: 999)
        mixed.observe(runState: .running, priority: nil)
        mixed.observe(runState: .waiting, priority: nil)
        mixed.noteTick(due: 10, now: 9)
        expectEqual([tied, mixed.runState, Sched().runState], [.waiting, .running, nil], "停顿里的主线程: 状态取看到最多的,一样多取最近的,没读过不报")
        expectEqual([mixed.priority, mixed.watchdogLateMilliseconds, Sched().priority, Sched().watchdogLateMilliseconds], [Sched.maxPriority, 0, nil, nil],
                    "停顿里的主线程: 优先级封顶,早到的一拍算没晚,没读过不报")
        var forever = Sched()
        forever.noteTick(due: 0, now: 1e9)
        forever.noteTick(due: nil, now: 5)
        expectEqual(forever.watchdogLateMilliseconds, Sched.maxLateMilliseconds, "停顿里的主线程: 晚醒毫秒数封顶")
        expectEqual([suspended.logNote, Sched().logNote], [" (main thread waiting, priority 31, watchdog 7500 ms late)", ""],
                    "停顿里的主线程: 日志行尾带三样,没读到时不带")
        let ownPriority = T.readOnCurrentThread().priority
        expectEqual([bgReading.priority.map { $0 <= T.lowPriorityCeiling }, ownPriority.map { $0 > T.lowPriorityCeiling }], [true, true],
                    "节流读数: 跨线程读得到优先级,后台档的线程读到 4 及以下,平常的线程在它之上")

        // 卡顿期间的内存情况(14 章决策 222):内存压力取停顿期间最紧的一档,换页次数取两次累计读数的差。
        expectEqual([1, 2, 4, 0, 3, 8].map { M.pressureTag(kernelLevel: $0) }, [M.normal, M.warning, M.critical, nil, nil, nil],
                    "内存压力: 内核的 1 / 2 / 4 对上三档,认不出的不报")
        expectEqual([M.tighter(M.normal, M.warning), M.tighter(M.critical, M.normal), M.tighter(nil, M.normal),
                     M.tighter(M.warning, nil), M.tighter(nil, nil), M.tighter("bogus", M.normal)],
                    [M.warning, M.critical, M.normal, M.warning, nil, M.normal], "内存压力: 取紧的那档,读不到的不算")
        expectEqual([M.pageinsBetween(100, 160), M.pageinsBetween(5, 5), M.pageinsBetween(nil, 9), M.pageinsBetween(9, nil),
                     M.pageinsBetween(10, 4), M.pageinsBetween(0, UInt64(M.maxPageins) + 50)],
                    [60, 0, nil, nil, nil, M.maxPageins], "换页次数: 两次读数的差;读不到、倒退的不报,超过上限按上限")
        var stallMemory = M.Stall(pageinsAtStart: 1_000)
        stallMemory.observe(pressure: M.warning)
        stallMemory.observe(pressure: nil)
        stallMemory.observe(pressure: M.normal)
        expectEqual([stallMemory.pressure, stallMemory.pageins(now: 1_250).map(String.init), M.Stall().pageins(now: 1_250).map(String.init)],
                    [M.warning, "250", nil], "内存读数: 一次停顿里压力只升不降,换页从投探测时算起,没记下起点的不报")
        // 恢复时报的换页扣掉 /usr/bin/sample 采栈那几秒造成的(14 章决策 231):采完了扣,还在采就扣不出、留着报卡顿时的数。
        // 报卡顿时同样不含采栈的(14 章决策 244):还在采只算到起采那一刻,采完了扣掉,没采就是整段。
        var sampled = M.Stall(pageinsAtStart: 1_000)
        let notSampled = sampled.pageinsExcludingSample(now: 1_090)
        let reportNotSampled = sampled.pageinsAtReport(now: 1_090)
        sampled.sampleStarted(pageinsNow: 1_030)
        let reportWhileSampling = sampled.pageinsAtReport(now: 1_090)
        let whileSampling = sampled.pageinsExcludingSample(now: 1_090)
        sampled.sampleFinished(pageins: 76)
        let afterSample = sampled.pageinsExcludingSample(now: 1_090)
        let reportAfterSample = sampled.pageinsAtReport(now: 1_090)
        sampled.sampleFinished(pageins: 500)
        let overSubtracted = sampled.pageinsExcludingSample(now: 1_090)
        sampled.sampleFinished(pageins: nil)
        expectEqual([notSampled, whileSampling, afterSample, overSubtracted, sampled.pageinsExcludingSample(now: 1_090)],
                    [90, nil, 14, 0, nil], "换页次数: 恢复时扣掉采栈那几秒的;还在采、采栈的读不到时不报(留着报卡顿时的),扣过头记 0")
        var unreadStart = M.Stall(pageinsAtStart: 1_000)
        unreadStart.sampleStarted(pageinsNow: nil)
        expectEqual([reportNotSampled, reportWhileSampling, reportAfterSample, sampled.pageinsAtReport(now: 1_090),
                     unreadStart.pageinsAtReport(now: 1_090)], [90, 30, 14, 30, nil],
                    "换页次数: 报卡顿时还在采只算到起采,采完扣掉采栈的,采栈的读不到退回起采那一刻,起采时读不到不报")
        expectEqual([W.shouldSampleEarly(wouldTakeDetailSlot: true, lastSampleAt: 100, lastDiscardedAt: nil, now: 101),
                     W.shouldSampleEarly(wouldTakeDetailSlot: false, lastSampleAt: 100, lastDiscardedAt: nil, now: 101),
                     W.shouldSampleEarly(wouldTakeDetailSlot: true, lastSampleAt: nil, lastDiscardedAt: 100, now: 101),
                     W.shouldSampleEarly(wouldTakeDetailSlot: true, lastSampleAt: nil, lastDiscardedAt: 100, now: 100 + W.sampleCooldown),
                     W.shouldSampleEarly(wouldTakeDetailSlot: false, lastSampleAt: nil, lastDiscardedAt: nil, now: 5)],
                    [true, false, false, true, true],
                    "起采: 跟报卡顿时同一条规则,另外离上次白采满 30 分钟")
        expectEqual([M.logNote(pressure: M.critical, pageins: 1_200), M.logNote(pressure: nil, pageins: 0), M.logNote(pressure: nil, pageins: nil)],
                    [" (memory pressure critical, 1200 page-ins)", " (0 page-ins)", ""], "内存读数: 日志说明")
        // 真读数:进程自己的换页累计读得到、不倒退;系统内存压力读得到三档之一(这台机器此刻是哪档都行)。
        let pageinsBefore = M.readPageins(), pageinsAfter = M.readPageins()
        expectEqual([pageinsBefore != nil, pageinsAfter.flatMap { after in pageinsBefore.map { after >= $0 } } ?? false,
                     M.readPressure().map(M.pressureLevels.contains) ?? false], [true, true, true],
                    "内存读数: 换页累计和内存压力在这台机器上读得到")

        // 停顿期间主线程用掉的 CPU 时间(14 章决策 238):两次累计读数(微秒)之间的毫秒数。
        expectEqual([C.millisecondsBetween(1_000_000, 3_500_000), C.millisecondsBetween(7, 7), C.millisecondsBetween(nil, 9),
                     C.millisecondsBetween(9, nil), C.millisecondsBetween(5_000, 4_000), C.millisecondsBetween(2_000, 2_999),
                     C.millisecondsBetween(0, UInt64(C.maxMilliseconds + 5) * 1_000)],
                    [2_500, 0, nil, nil, nil, 0, C.maxMilliseconds],
                    "主线程 CPU: 两次累计读数(微秒)的差折成毫秒;读不到、倒退的不报,超过上限按上限")
        expectEqual([C.microseconds(time_value_t(seconds: 2, microseconds: 500_000)), C.microseconds(time_value_t(seconds: 0, microseconds: 7)),
                     C.microseconds(time_value_t(seconds: -1, microseconds: 3))], [2_500_000, 7, 3],
                    "主线程 CPU: 秒 + 微秒折成微秒,负数按 0")
        expectEqual([C.logNote(milliseconds: 4_870), C.logNote(milliseconds: 0), C.logNote(milliseconds: nil)],
                    [" (main thread CPU 4870 ms)", " (main thread CPU 0 ms)", ""], "主线程 CPU: 日志说明")
        // 真读数:在别的线程上读一条线程的累计 CPU 时间(看门狗就是这样读主线程的)。忙着算的那条差值接近它自己算掉的
        // 100 毫秒,睡着的那条接近 0。忙的那条按 `CLOCK_THREAD_CPUTIME_ID` 算够 100 毫秒才停(机器忙时不会因为轮不到 CPU 少算);
        // 这个循环约四成是内核态时间,只读 user 不读 system 会读成六十几毫秒。
        func cpuWhileOtherThread(busy: Bool) -> Int? {
            var port: mach_port_t = 0
            let ready = DispatchSemaphore(value: 0), go = DispatchSemaphore(value: 0)
            let done = DispatchSemaphore(value: 0), leave = DispatchSemaphore(value: 0)
            let thread = Thread {
                port = pthread_mach_thread_np(pthread_self())
                ready.signal()
                go.wait()
                if busy {
                    let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    let deadline = ProcessInfo.processInfo.systemUptime + 3
                    while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) < start + 100_000_000,
                          ProcessInfo.processInfo.systemUptime < deadline {}
                } else {
                    Thread.sleep(forTimeInterval: 0.1)
                }
                done.signal()
                leave.wait()
            }
            thread.start()
            ready.wait()
            let before = C.readMicroseconds(thread: port)
            go.signal()
            done.wait()
            let after = C.readMicroseconds(thread: port)
            leave.signal()
            return C.millisecondsBetween(before, after)
        }
        let busyCPU = cpuWhileOtherThread(busy: true), idleCPU = cpuWhileOtherThread(busy: false)
        expectEqual([busyCPU.map { (90..<1_000).contains($0) }, idleCPU.map { $0 < 50 },
                     C.readMicroseconds(thread: nil) == nil, C.readMicrosecondsOnCurrentThread() != nil], [true, true, true, true],
                    "主线程 CPU: 跨线程读得到,忙着算 100 毫秒的线程读到约 100 毫秒、睡着的接近 0(\(busyCPU.map(String.init) ?? "nil") / \(idleCPU.map(String.init) ?? "nil") ms)")

        expectEqual([Dog.shouldSample(tookDetailSlot: true, lastSampleAt: 100, now: 101),
                     Dog.shouldSample(tookDetailSlot: false, lastSampleAt: 100, now: 101),
                     Dog.shouldSample(tookDetailSlot: false, lastSampleAt: 100, now: 100 + Dog.sampleCooldown),
                     Dog.shouldSample(tookDetailSlot: false, lastSampleAt: nil, now: 5)], [true, false, true, true],
                    "卡顿采样: 占到当天概况名额就采(不管冷却),否则 30 分钟最多一次")
        // 有意占住主线程的那一段(拆关着的大窗口,15 章决策 112):这段里投出的探测任务不上报。
        let openStall = Dog.ExpectedStall(from: 100, reason: "test")
        let closedStall = Dog.ExpectedStall(from: 100, until: 104, reason: "test")
        expectEqual([Dog.isExpected(probeSentAt: 101, openStall, probeInterval: 2),
                     Dog.isExpected(probeSentAt: 98.5, openStall, probeInterval: 2),
                     Dog.isExpected(probeSentAt: 97.9, openStall, probeInterval: 2),
                     Dog.isExpected(probeSentAt: 103.9, closedStall, probeInterval: 2),
                     Dog.isExpected(probeSentAt: 104.1, closedStall, probeInterval: 2),
                     Dog.isExpected(probeSentAt: nil, openStall, probeInterval: 2),
                     Dog.isExpected(probeSentAt: 101, nil, probeInterval: 2)],
                    [true, true, false, true, false, false, false],
                    "预期停顿: 段里投出的、开始前一拍内投出的算;段外的、没有在等的、没有预期的都不算")
        // 调试造的停顿(14 章决策 240):停顿期间投出的探测报的卡顿算模拟的;停完收起区间,之后投出的照算真卡顿。
        let simDog = W(probeInterval: 0.05, stallThreshold: 0.5, sampleAfter: 0.5, hangAfter: 0.8) { _ in }
        let simFrom = ProcessInfo.processInfo.systemUptime
        simDog.simulateStall(seconds: 0.03, busy: true)
        let simUntil = ProcessInfo.processInfo.systemUptime
        expectEqual([simUntil - simFrom >= 0.03, simDog.isSimulatedProbe(sentAt: simFrom + 0.01),
                     simDog.isSimulatedProbe(sentAt: simUntil + 0.5), simDog.isSimulatedProbe(sentAt: simFrom - 1)],
                    [true, true, false, false],
                    "模拟停顿: 停够时长才返回,停顿期间投出的算模拟的,停完之后、开始之前一拍以外投出的不算")
        let sleepDog = W(probeInterval: 0.05, stallThreshold: 0.5, sampleAfter: 0.5, hangAfter: 0.8) { _ in }
        let sleepFrom = ProcessInfo.processInfo.systemUptime
        sleepDog.simulateStall(seconds: 0.02)
        expectEqual([sleepDog.isSimulatedProbe(sentAt: sleepFrom + 0.01), sleepDog.isSimulatedProbe(sentAt: sleepFrom + 1)],
                    [true, false], "模拟停顿: 睡着停的同样标、同样收起")
        let lockDog = W(probeInterval: 0.05, stallThreshold: 0.5, sampleAfter: 0.5, hangAfter: 0.8) { _ in }
        let lockFrom = ProcessInfo.processInfo.systemUptime
        lockDog.simulateStall(seconds: 0.05, lock: true, unrecovered: true)
        expectEqual([ProcessInfo.processInfo.systemUptime - lockFrom >= 0.05, lockDog.isSimulatedProbe(sentAt: lockFrom + 0.01)],
                    [true, true], "模拟停顿: 等后台线程拿着的锁停,停够时长、锁放开就返回,同样标成模拟的")
        let dogSource = (try? String(contentsOf: repoRoot.appendingPathComponent("Sources/LyrimuseCore/Diagnostics/MainThreadWatchdog.swift"),
                                     encoding: .utf8)) ?? ""
        let handleBody = sourceBody("private func handle(_ event: Tracker.Event", in: dogSource)
        let expectedAt = handleBody.range(of: "if Self.isExpected(probeSentAt: probeSentAt, expected")
        let telemetryAt = handleBody.range(of: "hangs.stalled(context)")
        expectEqual(expectedAt != nil && telemetryAt != nil && expectedAt!.lowerBound < telemetryAt!.lowerBound
                    && sourceHas(sourceBody("private func takeAnswer()", in: dogSource), "let sentAt = tracker.pendingSince")
                    && sourceHas(sourceBody("private func tick()", in: dogSource), "let sentAt = tracker.pendingSince"), true,
                    "预期停顿: 记遥测、采样之前先看是不是预期内的,两处判卡顿都带上探测投出的时刻")
        let box = EventBox()
        // 节流读数一直报锁屏:空闲时不该因此报任何事件,卡住时报的那次带上标记。
        // 起采 0.5 秒、算卡顿 1.4 秒:先停到起采报出来就放开(没算卡顿、恢复时丢掉),再停到报出卡顿才放开(起采早于卡顿、恢复时不丢)。
        let probe = W(probeInterval: 0.05, stallThreshold: 0.5, sampleAfter: 0.5, hangAfter: 1.4,
                      throttle: { MainThreadThrottle.Reading(screenLocked: true, priority: nil) }) { box.append($0) }
        probe.start()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        expectEqual(box.events.isEmpty, true, "卡顿探针(接线): 主线程空闲时不报")
        func kind(_ event: W.Tracker.Event) -> String {
            switch event {
            case .sample: return "sample"
            case .sampleDiscarded: return "discarded"
            case .stillStalled: return "stalled"
            case .recovered: return "recovered"
            case .throttled: return "throttled"
            }
        }
        func kinds(from start: Int) -> [String] { box.events.dropFirst(start).map(kind) }
        // 恢复后跑主 run loop(探测块要在主线程上执行),直到这一例最后一个事件交到;上限只有测试失败时才等得满。
        func settle(from start: Int, until last: String) {
            let deadline = Date().addingTimeInterval(5)
            while !kinds(from: start).contains(last), Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
        }
        // 等不到起采也在卡顿时长之前放开,别让这一例串成卡顿。
        box.block(until: { $0.map(kind).contains("sample") }, timeout: 1.2)
        settle(from: 0, until: "discarded")
        let short = kinds(from: 0)
        expectEqual(short, ["sample", "recovered", "discarded"],
                    "卡顿探针(接线): 停过起采时刻、没到卡顿就恢复,起采一次、恢复后丢掉,不报卡顿")
        let shortCount = box.events.count
        box.block(until: { $0.dropFirst(shortCount).map(kind).contains("stalled") }, timeout: 5)
        settle(from: shortCount, until: "recovered")
        probe.stop()
        let got = Array(box.events.dropFirst(shortCount))
        expectEqual(got.map(kind).filter { $0 != "throttled" }, ["sample", "stalled", "recovered"],
                    "卡顿探针(接线): 停满卡顿时长,先起采、再报卡顿,恢复时不丢")
        expectEqual(got.contains { if case .stillStalled(_, let throttle) = $0 { return throttle == [MainThreadThrottle.locked] } else { return false } },
                    true, "卡顿探针(接线): 主线程堵着的时候报一次还没恢复,带上停顿期间读到的节流标记")
        expectEqual(got.contains { if case .recovered(let seconds, _) = $0 { return seconds >= 1.0 } else { return false } }, true,
                    "卡顿探针(接线): 恢复时报一共卡了多久")
    }

    // ---- build.sh 用什么身份签----
    //
    // ad-hoc 签名的「指定要求」就是一条光秃秃的 cdhash,而 TCC(辅助功能 / 自动化授权)存的正是这条要求:
    // 二进制一重编 cdhash 就变,存的那条再也对不上 —— 界面上勾还亮着、App 却说没授权,每次 build.sh 之后
    // 都要手动取消再勾一遍(用户撞上第 N 次:「为什么我明明已经有授权了,每次点击跳过广告
    // 还是会说让我去授权?」)。改成本机一张固定的自签名证书之后,要求变成
    // `identifier "..." and certificate root = H"<证书>"`,跟二进制内容无关。
    //
    // 这一组钉住那个改动不被顺手改回去:签名点必须**全部**走 `$SIGN_ID`,而 `$SIGN_ID` 必须保留
    // "没证书就退回 ad-hoc" 的兜底(CI 和别人的机器上没有这张证书,退不回去就直接签不了)。
    // 放在 ops 组而不是 contracts:它盯的是**构建 / 装机**这条链路,跟 launchd / 进程那几条同类。
    do {
        let buildScript = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // lyrimuse-selftest
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // lyrimuse
            .appendingPathComponent("build.sh")
        if let text = try? String(contentsOfFile: buildScript.path, encoding: .utf8) {
            // 注释里有好几处在讲"当年那行 `codesign -s - --force`",扫的时候得先把注释行剥掉 ——
            // 同 contracts 组那几条源码守卫踩过的坑(整份 contains 会被自己的注释打红)。
            let codeLines = text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("#") }
            let adHocLiterals = codeLines.filter { $0.contains("--sign -\"") || $0.contains("-s - ") }
            expectEqual(adHocLiterals, [],
                        "构建签名: build.sh 里不准再出现裸 ad-hoc 签名调用,全部走 $SIGN_ID(否则 TCC 授权每次重装即失效)")
            expectEqual(text.contains("SIGN_ID=\"${LYRIMUSE_SIGN_ID:-}\""), true,
                        "构建签名: LYRIMUSE_SIGN_ID 这个显式覆盖口子还在")
            expectEqual(text.contains("SIGN_ID=\"-\""), true,
                        "构建签名: 没有那张自签名证书时必须退回 ad-hoc(CI / 别人的机器上就是这条路)")
            expectEqual(text.contains("DEV_SIGN_NAME=\"Lyrimuse Dev Signing\""), true,
                        "构建签名: 本机证书的 CN 还是那一个(改名要连同这条守卫一起改,别让自动探测静默失效)")
            let signCalls = codeLines.filter { $0.contains("codesign") && $0.contains("$SIGN_ID") }.count
            expectEqual(signCalls >= 8, true,
                        "构建签名: 走 $SIGN_ID 的签名调用点至少 8 处(嵌套二进制 + 框架 + 最外层 .app),实际 \(signCalls)")
            // 引擎是裸可执行文件,TCC 按路径认它:换包之后老进程落在带 pid 的暂存路径里还会问 Spotify,
            // 每次构建都弹一次「lyrimuse-engine 想要控制 Spotify」。卸 job 必须排在 renamex_np 之前(02 章决策 63)。
            let code = codeLines.joined(separator: "\n")
            let bootout = code.range(of: "launchctl bootout \"gui/$(id -u)/$ENGINE_LABEL\"")
            let swap = code.range(of: "libc.renamex_np(sys.argv[1]")
            expectEqual(bootout != nil && swap != nil && bootout!.lowerBound < swap!.lowerBound, true,
                        "构建换包: 引擎的 job 要在换包(renamex_np)之前卸掉,不然老进程在暂存路径里触发授权弹窗")
            // 装过旧版本的机器上 launchd 的 plist 还写着 …/Resources/collector:更新装好、App 还没重新打开的那段时间
            // 靠这个符号链接拉起引擎(15 章「歌词引擎的可执行文件改名」)。
            let link = code.range(of: "ln -s \"$ENGINE_NAME\" \"$APP_DIR/Contents/Resources/collector\"")
            let engineCopy = code.range(of: "cp \"$FAT_DIR/$ENGINE_NAME\" \"$APP_DIR/Contents/Resources/$ENGINE_NAME\"")
            expectEqual(link != nil && engineCopy != nil && engineCopy!.lowerBound < link!.lowerBound, true,
                        "构建换包: 包里留着旧名 collector → lyrimuse-engine 的符号链接(旧 plist 在 App 重开之前靠它拉起引擎)")
        } else {
            expectEqual(true, false, "构建签名: 读不到 build.sh(路径挪了?)")
        }
    }

    // ---- 发布包用固定证书签----
    //
    // CI 上没有本机那张证书,build.sh 会退回 ad-hoc,而 ad-hoc 的签名要求是 cdhash:用户每次 Sparkle 更新后
    // 辅助功能 / 自动化 / 完全磁盘访问的授权都失效。release.yml 从 Secret 导入发布证书、把 LYRIMUSE_SIGN_ID
    // 设成它的 SHA-1;package.sh 在打 tag 时拦下任何不是「证书根」要求的包。三件事缺一件,发出去的包就
    // 悄悄退回 ad-hoc,所以一起钉住。
    do {
        let lyrimuseDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // lyrimuse-selftest
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // lyrimuse
        let packageScript = lyrimuseDir.appendingPathComponent("package.sh")
        let workflow = lyrimuseDir.deletingLastPathComponent()
            .appendingPathComponent(".github/workflows/release.yml")
        if let pkg = try? String(contentsOfFile: packageScript.path, encoding: .utf8),
           let wf = try? String(contentsOfFile: workflow.path, encoding: .utf8) {
            expectEqual(pkg.contains("LYRIMUSE_REQUIRE_STABLE_SIGNATURE"), true,
                        "发布签名: package.sh 还有「必须固定证书」那道闸")
            expectEqual(pkg.contains("*\"certificate root\"*"), true,
                        "发布签名: package.sh 的闸按签名要求里的 certificate root 判")
            expectEqual(pkg.contains("\"$app/Contents/Resources/lyrimuse-engine\""), true,
                        "发布签名: 引擎(lyrimuse-engine)也过闸(签名要求跟 App 本体一致)")
            expectEqual(wf.contains("echo \"LYRIMUSE_SIGN_ID=$SHA\" >> \"$GITHUB_ENV\""), true,
                        "发布签名: release.yml 把导入的证书交给 build.sh")
            expectEqual(wf.contains("set-key-partition-list"), true,
                        "发布签名: release.yml 设了 partition list(不设 codesign 会卡在弹窗上)")
            expectEqual(wf.contains("LYRIMUSE_REQUIRE_STABLE_SIGNATURE: ${{ needs.tag.outputs.kind != 'dry-run' && '1' || '' }}"), true,
                        "发布签名: 除了空跑(打 tag、预编)都强制过闸")
            expectEqual(wf.contains("security delete-keychain"), true,
                        "发布签名: 临时钥匙串用完删掉")
            // 实时活动附加件的开关:off 时两份工作流的编译作业都跳过,后面的作业认「被跳过」但只在开关是 off 时认。
            let ci = (try? String(contentsOf: workflow.deletingLastPathComponent().appendingPathComponent("ci.yml"), encoding: .utf8)) ?? ""
            expectEqual([sourceHas(wf, "live_activity: ${{ env.LYRIMUSE_LIVE_ACTIVITY }}"),
                         sourceHas(wf, "with:\nlive-activity: ${{ needs.tag.outputs.live_activity }}"),
                         sourceHas(wf, "needs: tag\nif: needs.tag.outputs.live_activity != 'off' && needs.tag.outputs.prebuilt == ''"),
                         sourceHas(wf, "if: env.LYRIMUSE_LIVE_ACTIVITY != 'off'\nid: live-activity\nenv:"),
                         sourceHas(wf, "needs: build\nif: ${{ !cancelled() && needs.build.result == 'success' }}"),
                         sourceHas(wf, "(needs.tag.outputs.prebuilt != '' ||\n(needs.checks.result == 'success' && needs.build.result == 'success' && "
                                   + "needs.intel-launch.result == 'success' &&\n"
                                   + "(needs.live-activity.result == 'success' || needs.tag.outputs.live_activity == 'off')))"),
                         sourceHas(ci, "if: inputs.live-activity != 'off'\nruns-on: xcode-27")], Array(repeating: true, count: 7),
                        "发布: 不带实时活动附加件时编译作业跳过、后面照常走;要求带时没编成、被取消都不发布")
        } else {
            expectEqual(true, false, "发布签名: 读不到 package.sh 或 .github/workflows/release.yml(路径挪了?)")
        }
    }

    // ---- 发布包必备组件 ----
    //
    // package.sh 的架构闸和签名校验只看包里已有的文件,整件没打进包时都不会响;media-control 在 build.sh 里
    // 找不到只警告、照常出包。必备组件清单是唯一拦得住的地方:钉住清单内容、每个变体都过闸、排在架构闸前面。
    do {
        let lyrimuseDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // lyrimuse-selftest
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // lyrimuse
        if let pkg = try? String(contentsOfFile: lyrimuseDir.appendingPathComponent("package.sh").path, encoding: .utf8) {
            for rel in ["Resources/media-control/bin/media-control",
                        "Resources/media-control/lib/media-control/mediaremote-adapter.pl",
                        "Resources/media-control/Frameworks/MediaRemoteAdapter.framework",
                        "Resources/lyrimuse-engine",
                        "Resources/lyrimuse-plugin-host",
                        "Resources/zh-hant.lproj/Localizable.strings"] {
                expectEqual(sourceBytes(pkg, contain: "\"\(rel)\""), true, "发布包必备组件: 清单里有 \(rel)")
            }
            expectEqual(sourceHas(pkg, "./scripts/check-plugin-host.sh \"$app\""), true,
                        "发布包必备组件: 每个变体都真跑一次包里的 plugin-host(握手、沙箱复核、加载脚本),不过就不打包")
            let gate = pkg.range(of: "missing=\"$(missing_contents \"$app\"; live_activity_problems \"$app\" \"$want\")\"")
            let archGate = pkg.range(of: "bad=\"$(arch_problems \"$app\" \"$want\")\"")
            expectEqual(gate != nil && archGate != nil, true, "发布包必备组件: 每个变体都过这道闸(含实时活动附加件)和架构闸")
            if let gate, let archGate {
                expectEqual(gate.lowerBound < archGate.lowerBound, true,
                            "发布包必备组件: 排在架构闸前面(缺整件时架构闸不会响)")
            }
        } else {
            expectEqual(true, false, "发布包必备组件: 读不到 package.sh(路径挪了?)")
        }
    }

    // ---- 常驻内存:整份解析歌词缓存按映射读文件,Info.plist 关掉 malloc 的大块缓存(15 章决策 22)----
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let reader = (try? String(contentsOf: sources.appendingPathComponent("LyrimuseCore/Local/EnrichCacheReader.swift"),
                                  encoding: .utf8)) ?? ""
        let build = (try? String(contentsOf: sources.deletingLastPathComponent().appendingPathComponent("build.sh"),
                                 encoding: .utf8)) ?? ""
        expectEqual(reader.isEmpty || build.isEmpty, false, "常驻内存(契约): 读到源码")
        expectEqual(sourceHas(sourceBody("private static func startColdDecode() -> ColdDecode? {", in: reader),
                              "let data = FileIO.read(url, options: .mappedIfSafe)"), true,
                    "常驻内存(契约): 冷启动那次整份解析按映射读 —— 读进堆的话每解一次多一份几十 MB 的拷贝")
        expectEqual(sourceBytes(reader, contain: "FileIO.read(url, options: .mappedIfSafe)"), true,
                    "常驻内存(契约): 后台整份解析按映射读")
        expectEqual(sourceHas(build, "<key>LSEnvironment</key>\n    <dict>\n        <key>MallocLargeCache</key>\n        <string>0</string>\n        <key>MallocSpaceEfficient</key>\n        <string>1</string>"), true,
                    "常驻内存(契约): Info.plist 让 malloc 按省内存的方式分配,并关掉 malloc 的大块缓存 —— 不关的话解完索引释放的大块攒着算进占用")
    }

    // ---- 缓存索引整份重解的节奏(15 章决策 23)----
    do {
        expectEqual(EnrichIndexRefreshPolicy.shouldRedecode(hasDecoded: false, lastKick: 100, now: 101), true, "重解节奏: 还没解过一律要解")
        expectEqual(EnrichIndexRefreshPolicy.shouldRedecode(hasDecoded: true, lastKick: nil, now: 101), true, "重解节奏: 没起过解一律要解")
        expectEqual(EnrichIndexRefreshPolicy.shouldRedecode(hasDecoded: true, lastKick: 100, now: 100 + EnrichIndexRefreshPolicy.minimumInterval - 1), false,
                    "重解节奏: 离上次起解不到间隔先不解")
        expectEqual(EnrichIndexRefreshPolicy.shouldRedecode(hasDecoded: true, lastKick: 100, now: 100 + EnrichIndexRefreshPolicy.minimumInterval), true,
                    "重解节奏: 到点就解")
        let t0 = Date(timeIntervalSince1970: 1000), t1 = Date(timeIntervalSince1970: 1010)
        expectEqual(EnrichIndexRefreshPolicy.shouldRedecodeOnMiss(fileMTime: nil, decodedMTime: t0, lastForcedMTime: nil), false,
                    "重解节奏: 文件没了不为查不到提前解")
        expectEqual(EnrichIndexRefreshPolicy.shouldRedecodeOnMiss(fileMTime: t0, decodedMTime: t0, lastForcedMTime: nil), false,
                    "重解节奏: 磁盘上就是解出来的那版,查不到也不重解")
        expectEqual(EnrichIndexRefreshPolicy.shouldRedecodeOnMiss(fileMTime: t1, decodedMTime: t0, lastForcedMTime: nil), true,
                    "重解节奏: 磁盘上更新,查不到就提前解")
        expectEqual(EnrichIndexRefreshPolicy.shouldRedecodeOnMiss(fileMTime: t1, decodedMTime: t0, lastForcedMTime: t1), false,
                    "重解节奏: 同一版只为查不到提前解一次")
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let reader = (try? String(contentsOf: sources.appendingPathComponent("LyrimuseCore/Local/EnrichCacheReader.swift"),
                                  encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(reader, contain: "guard releasedUnderMemoryPressure || EnrichIndexRefreshPolicy.shouldRedecode("), true,
                    "重解节奏(契约): 轮询发现文件变了先问节奏")
        expectEqual(sourceHas(reader, "if !lookupsDeferred { redecodeSoonIfNewer() }"), true,
                    "重解节奏(契约): 查歌词查不到时走提前重解")
        for getter in ["func platformLinks(", "func trackDurationSecs(", "func sourceInfo(", "func appleAlbumRef(",
                       "func youtubeMusicAlbum(", "func youtubeMusicIsMV("] {
            let body = sourceBody(getter, in: reader)
            expectEqual(body.contains("currentEntry(key)") && !body.contains("loadEntries()"), true,
                        "重解节奏(契约): \(getter)…) 正在播的那首先读单条快照")
        }
    }

    // ---- App 不常驻主歌词(15 章决策 24)----
    do {
        func entry(_ json: String) -> EnrichCacheEntry {
            try! JSONDecoder().decode(EnrichCacheEntry.self, from: Data(json.utf8))
        }
        let leanWith = entry(#"{"lyrics":"[00:01.00]词","body_crc":7,"body_fields":128,"lyrics_score":10}"#)
        let leanWithout = entry(#"{"body_crc":7,"body_fields":129,"lyrics_score":90}"#)
        let leanBit = entry(#"{"body_crc":7,"body_fields":160,"lyrics_score":90}"#)
        let full = entry(#"{"lyrics":"[00:01.00]词","lyrics_score":10}"#)
        let fullEmpty = entry(#"{"lyrics":"","lyrics_score":10}"#)
        expectEqual([leanWith.hasLyrics, leanWithout.hasLyrics, full.hasLyrics, fullEmpty.hasLyrics], [true, false, true, false],
                    "主歌词不常驻: 精简条目按键在不在判有没有主歌词,完整条目看正文")
        expectEqual(leanBit.hasLyrics, true, "主歌词不常驻: 主缓存不带主歌词时按位图的主歌词位(32)判")
        expectEqual(EnrichCacheReader.betterEntry(leanWith, leanWithout, "b", "a"), true,
                    "主歌词不常驻: 精简条目没解主歌词,宽松胜者照样是有词的那条(同引擎 betterEnrichEntry)")

        // 稀有字段拆在按需建的小对象里(15 章决策 222):单独出现时也要读得出来,名单跟解码那几行一个不差。
        let lone = entry(#"{"cover_url":"https://a/b.jpg","motion_cover_for":"https://a/b.jpg","soda_url":"https://s/1"}"#)
        expectEqual([lone.sodaURL, lone.motionCoverFor, lone.kkboxURL], ["https://s/1", "https://a/b.jpg", nil],
                    "稀有字段: 条目里只有一个稀有字段也读得出来,没有的照旧是 nil")
        expectEqual([entry(#"{"motion_cover_for":"x"}"#).motionCoverFor, entry(#"{"cover_url":"y"}"#).motionCoverFor], ["x", nil],
                    "稀有字段: 动态封面的归属地址跟封面不同或没有时照原样")
        let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LyrimuseCore")
        if let reader = try? String(contentsOf: core.appendingPathComponent("Local/EnrichCacheReader.swift"), encoding: .utf8) {
            let rare = sourceBody("private final class Rare: Sendable", in: reader).components(separatedBy: "init(_ c:")
            let decoded = Set((rare.last ?? "").matches(of: #/forKey: \.(\w+)\)/#).map { String($0.output.1) })
            let listed = Set((rare.first?.components(separatedBy: "static let keys").last ?? "").matches(of: #/\.(\w+)/#).map { String($0.output.1) })
            expectEqual(decoded.isEmpty, false, "稀有字段(契约): 找得到解码那几行")
            expectEqual(decoded.symmetricDifference(listed).sorted(), [], "稀有字段(契约): keys 跟解码的字段一个不差")
        }

        let lrcHans = """
        [00:00.50]作词 : 方大同
        [00:12.10]我在黑洞里 找不到出口
        [00:18.30]你说的话 像光一样穿过
        [00:24.00]黑洞里没有时间 只有你的声音
        [00:31.20]我一直往前走 走不到尽头
        [00:38.00]黑洞里没有时间 只有你的声音
        """
        let lrcHant = """
        [00:12.10]<0,300>我<300,300>在<600,300>黑洞裡
        [00:14.00]找不到出口
        [00:18.30]你說的話 像光一樣穿過
        [00:24.00]黑洞裡沒有時間
        [00:26.00]只有你的聲音
        [00:31.20]我一直往前走 走不到盡頭
        [00:38.00]黑洞裡沒有時間 只有你的聲音
        """
        let refs = [A.LyricsRef(key: "方大同|Black Hole|", crc: 1), A.LyricsRef(key: "方大同|黑洞里|", crc: 2),
                    A.LyricsRef(key: "陶喆|Melody|", crc: 3)]
        let texts = [refs[0]: lrcHans, refs[1]: lrcHant, refs[2]: lrcHans]
        func e(_ artist: String, _ title: String, dur: Double, ref: A.LyricsRef) -> A.Entry {
            .init(artist: artist, title: title, neteaseURL: nil, qqMusicURL: nil, durationSecs: dur, lyricsRef: ref)
        }
        let inputs = [e("方大同", "Black Hole", dur: 213.586666, ref: refs[0]), e("方大同", "黑洞里", dur: 213.586, ref: refs[1]),
                      e("陶喆", "Melody", dur: 200.5, ref: refs[2])]
        var asked: [A.LyricsRef] = []
        var first = A.StoredBodies(remembered: [:]) { ref in asked.append(ref); return texts[ref] }
        expectEqual(A.derive(inputs, storedBody: { first.body(for: $0) }), ["方大同": ["blackhole": "黑洞里"]],
                    "主歌词不常驻: E2 从正文引用取正文,推出的别名跟直接给原文一样")
        expectEqual(Set(asked), Set(refs[0...1]), "主歌词不常驻: E2 只读真进入比对的那几份正文")
        asked.removeAll()
        var second = A.StoredBodies(remembered: first.settled()) { ref in asked.append(ref); return texts[ref] }
        expectEqual(A.derive(inputs, storedBody: { second.body(for: $0) }), ["方大同": ["blackhole": "黑洞里"]],
                    "主歌词不常驻: 带着上一轮剥好的正文再推一次,结果不变")
        expectEqual(asked.isEmpty && second.loads == 0 && first.loads == 2, true,
                    "主歌词不常驻: 上一轮剥好的正文这一轮直接用,不再读盘")
        expectEqual(second.settled(), first.settled(), "主歌词不常驻: 这一轮用到的跟上一轮一样,带到下一轮的也一样")
        var part = A.StoredBodies(remembered: first.settled()) { texts[$0] }
        _ = [part.body(for: refs[1]), part.body(for: refs[2])]
        expectEqual(Set(part.settled().dictionary.keys), ["2|方大同|黑洞里|", "3|陶喆|Melody|"],
                    "主歌词不常驻: 带到下一轮的只有这一轮用到的那几份")
        var third = A.StoredBodies(remembered: second.settled()) { _ in lrcHant }
        _ = third.body(for: A.LyricsRef(key: refs[1].key, crc: 9))
        expectEqual(third.loads, 1, "主歌词不常驻: 正文变了(body_crc 不同)就重新读")
        var missing = A.StoredBodies(remembered: [:]) { _ in nil }
        expectEqual(missing.body(for: refs[0]) == nil && missing.settled().count == 0, true,
                    "主歌词不常驻: 正文小文件读不到,那一份不参与比对")

        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let reader = (try? String(contentsOf: sources.appendingPathComponent("LyrimuseCore/Local/EnrichCacheReader.swift"),
                                  encoding: .utf8)) ?? ""
        expectEqual(sourceHas(reader, "} else {\n            lyrics = nil\n")
                        && sourceHas(reader, "hasLyrics = c.contains(.lyrics) || fields.map { EnrichCacheSlim.Fields(rawValue: $0).contains(.lyrics) } == true\n        }"),
                    true, "主歌词不常驻(契约): 精简条目不解主歌词")
        expectEqual(sourceBytes(reader, contain: "if let s = playingSnapshot(forExactKey: matchedKey) {"), true,
                    "主歌词不常驻(契约): 正文小文件读不到时拿正在播放快照兜底")
        let engine = (try? String(contentsOf: sources.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse-engine/enrich.go"), encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(engine, contain: "`json:\"lyrics,omitzero\"`"), true,
                    "主歌词不常驻(契约): 引擎写主歌词是 omitzero(空正文是零值),精简条目里有这个键就有词")
    }

    // ---- 缓存索引增量采纳(15 章决策 25)----
    do {
        func data(_ s: String) -> Data { Data(s.utf8) }
        let tricky = EnrichIndexDiff.fingerprints(of: data(#" { "a" : {"x":1} , "b\"q":{"y":"\"}"},"k\\":{"v":"a\\"},"c":[1,{"z":"]"}] }"# + "\n"))
        expectEqual(tricky.map { Set($0.keys.values) }, ["a", "b\"q", "k\\", "c"],
                    "增量采纳: 切分认得转义引号、连着的反斜杠、嵌套、空白,key 按 JSON 解码")
        expectEqual(EnrichIndexDiff.fingerprints(of: data("{}"))?.values.count, 0, "增量采纳: 空对象切出 0 条")
        for (bad, what) in [(#"{"a":{}"#, "截断"), (#"{"a":{}}x"#, "尾部多出字节"), (#"{"a" {}}"#, "少了冒号"),
                            (#"{"a&b":{},"a\u0026b":{}}"#, "两条 key 解码后相同")] {
            expectEqual(EnrichIndexDiff.fingerprints(of: data(bad)) == nil, true, "增量采纳: \(what) → 切不开,只能整份解")
        }

        let a = #"{"x|1|a":{"lyrics":"l","body_crc":5,"cover_url":"c1","duration_secs":100},"x|2|a":{"cover_url":"c2","spotify_url":"s"},"# +
            #""x|3|a":{"duration_secs":200},"y\u0026z|4|":{"ts":1}}"#
        let base = EnrichIndexDiff.full(data(a))
        expectEqual(base?.entries.hasSums, true, "增量采纳: 基线整份解码并算出校验值表")
        if let base {
        let b = #"{"x|1|a":{"body_crc":5,"cover_url":"c1","duration_secs":100},"x|2|a":{"cover_url":"c2","spotify_url":"s2"},"# +
            #""y\u0026z|4|":{"ts":1},"x|5|a":{"ts":3}}"#
        let inc = EnrichIndexDiff.incremental(data(b), entries: base.entries)
        let full = EnrichIndexDiff.full(data(b))
        // 每条一批跟全部一批结果一样;哪条解不开、有重名的 key 就整个不给,由调用方整份解。
        for size in [1, 90, 1 << 19] {
            let parts = EnrichIndexDiff.decodeInBatches(data(b), batchBytes: size)
            expectEqual(parts.map { Set($0.keys) }, ["x|1|a", "x|2|a", "y&z|4|", "x|5|a"], "分批解码: 每批 \(size) 字节,条目一条不少")
            expectEqual(parts?.fingerprints != nil && parts?.fingerprints == EnrichIndexDiff.fingerprints(of: data(b)), true,
                        "分批解码: 每批 \(size) 字节,校验值表跟单独算的一样")
            expectEqual(parts?["x|2|a"]?.coverURL, "c2", "分批解码: 每批 \(size) 字节,内容对得上")
        }
        for bad in [#"{"a":{"ts":1},"b":{"ts":"x"}}"#, #"{"a":{"ts":1},"a":{"ts":2}}"#, #"{"a":{"ts":1}"#] {
            expectEqual(EnrichIndexDiff.decodeInBatches(data(bad), batchBytes: 1) == nil, true, "分批解码: \(bad) 整个不给")
        }
        expectEqual(EnrichIndexDiff.decodeInBatches(data("{}"))?.count, 0, "分批解码: 空库给空的一份")
        expectEqual(inc?.changedKeys, ["x|1|a", "x|2|a", "x|3|a", "x|5|a"], "增量采纳: 改了 / 新增 / 删掉的 key 都认出来")
        expectEqual(inc?.entries.fingerprints != nil && inc?.entries.fingerprints == full?.entries.fingerprints, true,
                    "增量采纳: 校验值表跟整份解码算出来的一样")
        expectEqual(inc.map { Set($0.entries.keys) }, full.map { Set($0.entries.keys) }, "增量采纳: 条目集合跟整份解码一样")
        expectEqual(inc?.entries.deltaCount, 3, "增量采纳: 只重新解了改的和新增的那几条,没变的沿用原来那张表")
        expectEqual(inc?.entries["y&z|4|"] != nil, true, "增量采纳: 没变的条目读得到")
        expectEqual(inc?.entries["x|3|a"] == nil, true, "增量采纳: 删掉的条目查不到")
        expectEqual(inc?.entries["x|1|a"]?.hasLyrics, false, "增量采纳: 变了的条目按新的一版解")
        expectEqual(inc.map { [$0.derivedInputsChanged, $0.aliasInputsChanged] }, [true, true], "增量采纳: 有增删时派生索引和别名表都要重建")

        func onlyChange(_ from: String, _ to: String) -> EnrichIndexDiff.Refresh? {
            EnrichIndexDiff.incremental(data(a.replacingOccurrences(of: from, with: to)), entries: base.entries)
        }
        let spotify = onlyChange(#""spotify_url":"s""#, #""spotify_url":"s9""#)
        expectEqual(spotify.map { [$0.derivedInputsChanged, $0.aliasInputsChanged] }, [false, false],
                    "增量采纳: 只改了 App 不读的字段,派生索引和别名表都沿用")
        let cover = onlyChange(#""cover_url":"c2""#, #""cover_url":"c9""#)
        expectEqual(cover.map { [$0.derivedInputsChanged, $0.aliasInputsChanged] }, [true, false],
                    "增量采纳: 改了封面,只重建派生索引")
        let duration = onlyChange(#""duration_secs":200"#, #""duration_secs":201"#)
        expectEqual(duration.map { [$0.derivedInputsChanged, $0.aliasInputsChanged] }, [false, true],
                    "增量采纳: 改了时长,只作废别名表")
        let isrc = onlyChange(#""spotify_url":"s""#, #""spotify_url":"s","isrcs":["HKA351501001"]"#)
        expectEqual(isrc.map { [$0.derivedInputsChanged, $0.aliasInputsChanged] }, [false, true],
                    "增量采纳: 补上了 ISRC,只作废别名表(歌名别名 E1 认它)")
        let apple = onlyChange(#""spotify_url":"s""#, #""spotify_url":"s","apple_music_url":"https://music.apple.com/cn/album/x/1?i=2""#)
        expectEqual(apple.map { [$0.derivedInputsChanged, $0.aliasInputsChanged] }, [false, true],
                    "增量采纳: Apple 链接变了,只作废别名表(同专辑不同歌曲 id 的否决看它)")
        expectEqual(EnrichIndexDiff.refresh(data(#"{"a":"#), entries: base.entries) == nil, true,
                    "增量采纳: 新的一版切不开、整份也解不开 → nil,保留旧缓存")
        expectEqual(EnrichIndexDiff.refresh(data(b), entries: nil).map { $0.changedKeys == nil }, true,
                    "增量采纳: 没有上一版就整份解")
        }

        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let reader = (try? String(contentsOf: sources.appendingPathComponent("LyrimuseCore/Local/EnrichCacheReader.swift"),
                                  encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(reader, contain: "EnrichIndexDiff.refresh($0, entries: base.entries)"),
                    true, "增量采纳(契约): 后台刷新先试增量")
        expectEqual(sourceBytes(reader, contain: "if refresh.changedKeys != nil, contentGeneration != base.generation { return }"), true,
                    "增量采纳(契约): 增量结果回主线程时换过代就作废")
        expectEqual(sourceBytes(reader, contain:
                        "if aliasInputsChanged || (cachedAliasTables != nil && ArtistIdentityCaches.stamp() != aliasCachesStamp) {"),
                    true, "增量采纳(契约): 别名表只在输入变了时作废(条目里的别名输入,或者引擎那三份 MusicBrainz 缓存)")
    }

    // ---- 正在播的那首整份存盘也攒着(15 章决策 26)----
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let reader = (try? String(contentsOf: sources.appendingPathComponent("LyrimuseCore/Local/EnrichCacheReader.swift"),
                                  encoding: .utf8)) ?? ""
        expectEqual(sourceHas(reader, "public static func resolvedKey(artist: String, title: String, album: String) -> String? {"
                                    + "\n        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)"
                                    + "\n        if let p = freshPlayingEntry(),"),
                    true, "延后存盘(契约): 搜索歌词写回用的 key 先看正在播放快照(整份存盘可能还攒着)")
    }

    // ---- build.sh 装完必须确认进程真换了----
    //
    // `open -g` 撞上 LaunchServices 单实例时只会**激活**旧实例、不起新二进制,而此前脚本
    // 最后那句 `pgrep` 会把同一个旧 pid 当成"新起来的",照样打印 running 并 EXIT=0 ——
    // 磁盘上是新代码、内存里跑的还是旧的,后面一切真机验证都在验旧代码。实测起因:App 开着
    // 「解析决策」那张 modal sheet,AppKit 把 terminate 整个取消掉(系统日志
    // "App termination blocked by modal sheet" + "Termination aborted"),SIGTERM 之后再等
    // 10 秒仍然活着 —— 不是等久一点能解决的,只能如实报错。
    do {
        let buildScript = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("build.sh")
        if let text = try? String(contentsOfFile: buildScript.path, encoding: .utf8) {
            // 先把注释行剥掉再扫 —— 上面那段注释里就复述了 "running, pid" 和
            // "modal sheet",整份 contains 会命中注释、让守卫变成假通过(顺序那条第一次
            // 就是这么红的:注释排在校验之前)。同签名守卫那条踩过的坑。
            let code = text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("#") }
                .joined(separator: "\n")
            expectEqual(code.contains("OLD_PIDS="), true,
                        "装机校验: kill 之前要把旧 pid 记下来,否则没法判断进程到底换没换")
            expectEqual(code.contains("[ \"$pid\" = \"$OLD_PIDS\" ]"), true,
                        "装机校验: 起来之后必须比对 pid 变没变(这是那条假成功的唯一拦截点)")
            expectEqual(code.contains("modal sheet"), true,
                        "装机校验: 失败提示里要说出最常见的原因(有弹窗开着),否则看到报错也不知道该关什么")
            // 报成功那句必须排在校验**之后** —— 顺序反了等于没校验。
            if let guardRange = code.range(of: "= \"$OLD_PIDS\" ]"),
               let okRange = code.range(of: "echo \"==> $APP_NAME running, pid") {
                expectEqual(guardRange.lowerBound < okRange.lowerBound, true,
                            "装机校验: pid 比对要排在那句 running 成功提示之前")
            } else {
                expectEqual(true, false, "装机校验: 找不到 pid 比对或成功提示(改写法了?)")
            }
            // 引擎那段:开着后台服务时交给 App 的启动对账重装,脚本不再同时动同一个 label;
            // 任何一条路都不跟 kickstart -k(它杀的正是 bootstrap 刚拉起的进程)。确认「新起来了」
            // 要比对 open 之前记下的旧 pid,并且要等够久。
            if let sectionStart = code.range(of: "ENGINE_PLIST=") {
                let section = code[sectionStart.lowerBound...]
                expectEqual(section.contains("kickstart"), false,
                            "装机校验: 引擎那段不准再 kickstart -k(会杀掉刚 bootstrap 起来的进程)")
                expectEqual(section.contains("np:collectorServiceEnabled"), true,
                            "装机校验: 开着后台服务时要交给 App 重装引擎,不跟它同时动 launchd")
                expectEqual(section.contains("$OLD_ENGINE_PIDS"), true,
                            "装机校验: 确认引擎起来要比对旧 pid")
                expectEqual(section.contains("seq 1 60"), true,
                            "装机校验: 等引擎要等够 60 秒(App 对账 + 加载缓存),固定 sleep 会误报没起来")
            } else {
                expectEqual(true, false, "装机校验: 找不到引擎那段(ENGINE_PLIST=)")
            }
            if let recordRange = code.range(of: "OLD_ENGINE_PIDS="),
               let openRange = code.range(of: "open -g \"$APP_DIR\"") {
                expectEqual(recordRange.lowerBound < openRange.lowerBound, true,
                            "装机校验: 旧引擎 pid 要在 open 之前记(App 一起来就会重装它)")
            } else {
                expectEqual(true, false, "装机校验: 找不到旧引擎 pid 的记录或 open -g")
            }
        } else {
            expectEqual(true, false, "装机校验: 读不到 build.sh(路径挪了?)")
        }
    }

    // ---- build.sh 只编装进包的产品、排队合并 ----
    //
    // release 的 swift build 不带 --product 会把 lyrimuse-selftest 也整模块编一遍,包里用不到它。
    // 排队合并的次序不能乱:请求时刻在排队之前记;排队的每一轮和拿到锁之后、拍快照之前都判一次能不能复用;记录只在
    // 装完、等过引擎之后写,开编时不删,靠 inode 判它还算不算数。乱了就会把一次失败的、或者没包含这次请求之前写好的
    // 改动的装机当成这次的,或者让已经被装好的请求白等一整轮编译(15 章决策 17、35)。
    do {
        let buildScript = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // lyrimuse-selftest
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // lyrimuse
            .appendingPathComponent("build.sh")
        if let text = try? String(contentsOfFile: buildScript.path, encoding: .utf8) {
            let codeLines = text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("#") }
            let code = codeLines.joined(separator: "\n")
            expectEqual(code.contains("for product in lyrimuse lyrics-translate lyrics-romanize; do"), true,
                        "构建产品: 只编装进包的三个产品")
            let compiles = codeLines.filter { $0.hasPrefix("swift build -c") && !$0.contains("--show-bin-path") }
            expectEqual(!compiles.isEmpty && compiles.allSatisfy { $0.contains("--product") }, true,
                        "构建产品: 编译的 swift build 都要带 --product(不带会连 selftest 一起编)")
            expectEqual(code.contains("SWIFT_CONFIG=release\nSWIFT_OPT_ARGS=()\nif [ \"$PLAIN_INSTALL\" = 1 ]; then\nSWIFT_CONFIG=debug\nSWIFT_OPT_ARGS=(-Xswiftc -O)\nfi")
                        && compiles.allSatisfy { $0.contains("-c \"$SWIFT_CONFIG\"") }
                        && code.contains("LYRIMUSE_MEDIA_CONTROL_PREFIX LYRIMUSE_RELEASE_BUILD LYRIMUSE_LIVE_ACTIVITY LYRIMUSE_LIVE_ACTIVITY_DIR; do"), true,
                        "构建编法: 普通装机用调试配置加 -O,带参数或设了构建变量(含 LYRIMUSE_RELEASE_BUILD、实时活动那两个)的照旧 release(15 章决策 79)")
            // 编译段先送另一台机器:只送普通装机的本机架构;函数里每一步失败都返回 1,回到本机那条路;它排在拍快照之后、重活闸之前,
            // 不占闸。五个程序的名字跟下面本机编的一样,少取一个就会把上一步留下的空文件装进包(15 章决策 194)。
            if let remote = code.range(of: "compile_remotely() {"),
               let call = code.range(of: "REMOTE_BUILT=0\nif compile_remotely; then REMOTE_BUILT=1; fi\n\nif [ \"$REMOTE_BUILT\" = 0 ]; then\n"),
               let gate = code.range(of: "heavy_gate_acquire \"build.sh"),
               let shot = code.range(of: "cd \"$SNAPSHOT_ROOT/lyrimuse\"") {
                let body = code[remote.upperBound..<call.lowerBound]
                expectEqual(body.contains("[ \"$PLAIN_INSTALL\" = 1 ] && [ \"$ARCHES\" = arm64 ] && [ -n \"$SNAPSHOT_AT\" ] && [ -x \"$REMOTE_BUILD\" ] || return 1"), true,
                            "另一台机器编: 带参数、发布编法、别的架构、没有那个工具时不送")
                expectEqual(body.contains("for name in lyrimuse lyrics-translate lyrics-romanize \"$ENGINE_NAME\" \"$PLUGIN_HOST_NAME\"; do")
                            && body.contains("cp \"$REMOTE_DIR/$name\" \"$FAT_DIR/$name\" || return 1")
                            && body.contains("codesign --force --sign \"$SIGN_ID\" \"$REMOTE_DIR/$name\""), true,
                            "另一台机器编: 五个程序都要取回来、用这次的身份签得上")
                expectEqual(shot.lowerBound < call.lowerBound && call.upperBound <= gate.lowerBound, true,
                            "另一台机器编: 在拍完快照之后、排重活闸之前试,没编成才排闸在本机编")
            } else {
                expectEqual(true, false, "另一台机器编: 找不到 compile_remotely 或它的调用(改写法了?)")
            }
            expectEqual(code.contains("if [ \"$PLAIN_INSTALL\" = 1 ] && [ \"$BUILD_LOCK\" = \"$HOME/Library/Caches/lyrimuse-build.sh.lock\" ]; then\nSNAPSHOT_ROOT=\"$HOME/Library/Caches/lyrimuse-build-snapshot\"\nSNAPSHOT_RSYNC=(-rlpgoD -c)\nelse\nSNAPSHOT_ROOT=\"$PWD/.build/source-snapshot\"\nSNAPSHOT_RSYNC=(-a)\nfi")
                        && codeLines.filter { $0.hasPrefix("rsync ") && $0.contains("$SNAPSHOT_ROOT") || $0.hasPrefix("rsync ") && $0.hasSuffix("\\") }
                            .allSatisfy { $0.hasPrefix("rsync \"${SNAPSHOT_RSYNC[@]}\" --delete") }, true,
                        "源码快照: 普通装机且排队锁全机共用时共用一个快照目录、按内容比对不保留修改时间,其余各树自己的目录(15 章决策 81)")
            if let requested = code.range(of: "BUILD_REQUESTED_AT="),
               let check = code.range(of: "coalesce_if_installed() {"),
               let queue = code.range(of: "while ! mkdir \"$BUILD_LOCK\" 2>/dev/null; do\ncoalesce_if_installed\n"),
               let snapshot = code.range(of: "SNAPSHOT_AT=\"$("),
               let engine = code.range(of: "ENGINE_PLIST="),
               let record = code.range(of: "printf 'kind=plain\\n") {
                expectEqual(requested.lowerBound < queue.lowerBound, true, "排队合并: 请求时刻要在排队之前记")
                expectEqual(check.lowerBound < queue.lowerBound, true, "排队合并: 判定函数要在排队之前定义")
                let afterLock = code[queue.upperBound..<snapshot.lowerBound]
                expectEqual(afterLock.split(separator: "\n").contains("coalesce_if_installed"), true,
                            "排队合并: 拿到锁之后、拍快照之前再判一次")
                expectEqual(engine.lowerBound < record.lowerBound, true, "排队合并: 记录只在装完、等过引擎之后写")
            } else {
                expectEqual(true, false, "排队合并: 找不到请求时刻 / 判定函数 / 排队时的判定 / 快照时刻 / 写记录那几行(改写法了?)")
            }
            expectEqual(code.contains("rm -f \"$LAST_INSTALL\""), false,
                        "排队合并: 开编时不删记录(删了的话排队的人等不到上一版的记录)")
            expectEqual(code.contains("[ \"$last_bundle_ino\" = \"$current_bundle_ino\" ]"), true,
                        "排队合并: 记录要跟 /Applications 里那个包的 inode 对上才算数")
            expectEqual(code.contains("awk -v a=\"$last_snapshot_at\" -v b=\"$BUILD_REQUESTED_AT\""), true,
                        "排队合并: 比的是上一次的快照时刻(a)晚于这次的请求时刻(b)")
            if let fn = code.range(of: "coalesce_if_installed() {"),
               let kindGate = code.range(of: "\"\"|plain) ;;\n*) return 0 ;;", range: fn.upperBound..<code.endIndex),
               let inoCheck = code.range(of: "[ \"$last_bundle_ino\" = \"$current_bundle_ino\" ]") {
                expectEqual(kindGate.lowerBound < inoCheck.lowerBound, true,
                            "排队合并: 记录的 kind 不是 plain(--ci-sdk 装的包)时不合并(14 章决策 192)")
            } else {
                expectEqual(true, false, "排队合并: 判定函数里找不到按 kind 拦 --ci-sdk 记录那段(改写法了?)")
            }
            if let installed = code.range(of: "echo \"==> installed → $FINAL_APP_DIR\""),
               let ciRecord = code.range(of: "printf 'kind=ci-sdk\\n"),
               let noRestart = code.range(of: "if [ \"$NO_RESTART\" = 1 ]; then\necho \"==> built (restart skipped)\"") {
                expectEqual(installed.lowerBound < ciRecord.lowerBound && ciRecord.lowerBound < noRestart.lowerBound, true,
                            "--ci-sdk: 换包一完成就写 kind=ci-sdk 记录,--no-restart 退出之前(14 章决策 192)")
            } else {
                expectEqual(true, false, "--ci-sdk: 找不到换包后写 kind=ci-sdk 记录那段(改写法了?)")
            }
        } else {
            expectEqual(true, false, "构建产品: 读不到 build.sh(路径挪了?)")
        }
    }

    // ---- build.sh 排队锁只删自己的、陈旧锁走接管闸、源码快照有持有者标记 ----
    //
    // 不核对持有者就删锁时,一次「两个 build.sh 同时拿着锁」会顺着排队一直传下去:先结束的那个删掉的是后来者的锁,
    // 再下一个排队的立刻进来、往全机共用的源码快照里同步自己那棵树,正在编的那次编进了别人的源码(15 章决策 119)。
    do {
        let buildScript = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // lyrimuse-selftest
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // lyrimuse
            .appendingPathComponent("build.sh")
        if let text = try? String(contentsOfFile: buildScript.path, encoding: .utf8) {
            let codeLines = text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("#") }
            let code = codeLines.joined(separator: "\n")
            expectEqual(code.contains("release_build_lock() {\nheavy_gate_release\nif [ \"$(cat \"$BUILD_LOCK/pid\" 2>/dev/null || true)\" = \"$$\" ]; then rm -rf \"$BUILD_LOCK\"; fi\n}"), true,
                        "排队锁: 释放时只删记着自己 pid 的锁")
            let lockRemovals = codeLines.filter { $0.contains("rm -rf \"$BUILD_LOCK\"") }
            expectEqual(lockRemovals.count, 2,
                        "排队锁: 删锁只有两处(释放自己的、接管闸里确认过的陈旧锁),多出来的就是不核对持有者的删法")
            if let fn = code.range(of: "take_over_stale_build_lock() {"),
               let gate = code.range(of: "if ! mkdir \"$gate\" 2>/dev/null; then", range: fn.upperBound..<code.endIndex),
               let recheck = code.range(of: "if [ \"$now\" = \"$holder\" ]", range: fn.upperBound..<code.endIndex),
               let remove = code.range(of: "rm -rf \"$BUILD_LOCK\"", range: fn.upperBound..<code.endIndex),
               let loop = code.range(of: "while ! mkdir \"$BUILD_LOCK\" 2>/dev/null; do"),
               let loopEnd = code.range(of: "\ndone\n", range: loop.upperBound..<code.endIndex) {
                expectEqual(gate.lowerBound < recheck.lowerBound && recheck.lowerBound < remove.lowerBound, true,
                            "排队锁: 陈旧锁先进接管闸、闸里重读确认还是同一把,再删")
                let body = code[loop.upperBound..<loopEnd.lowerBound]
                expectEqual(body.contains("take_over_stale_build_lock \"$holder\"") && !body.contains("rm -rf"), true,
                            "排队锁: 排队循环里不直接删锁,陈旧锁一律交给接管函数")
                expectEqual(body.contains("case \"$(ps -p \"$holder\" -o command= 2>/dev/null || true)\" in\n*build.sh*) ;;\n*) stale=1 ;;\nesac")
                                && !body.contains("kill -0 \"$holder\""), true,
                            "排队锁: 持有者看命令行是不是 build.sh,pid 被别的进程复用时也算陈旧(15 章决策 123)")
                if let term = code.range(of: "trap 'exit 143' TERM\ntrap 'exit 129' HUP") {
                    expectEqual(term.lowerBound < loop.lowerBound, true,
                                "排队锁: 排队之前给 SIGTERM / SIGHUP 设 trap(没 trap 时 bash 当场退出,前台编译成了孤儿、不持锁接着写)")
                } else {
                    expectEqual(true, false, "排队锁: 找不到 SIGTERM / SIGHUP 的 trap")
                }
            } else {
                expectEqual(true, false, "排队锁: 找不到接管函数、闸、重读、删锁或排队循环(改写法了?)")
            }
            if let claim = code.range(of: "claim_source_snapshot\necho \"==> snapshotting sources into"),
               let rsync = code.range(of: "rsync \"${SNAPSHOT_RSYNC[@]}\" --delete --exclude=/.build/"),
               let stamp = code.range(of: "echo $$ > \"$SNAPSHOT_OWNER\"\ncd \"$SNAPSHOT_ROOT/lyrimuse\""),
               let gateIn = code.range(of: "heavy_gate_acquire \"build.sh${DEST:+ --dest}\" install\nverify_source_snapshot \"编译之前\""),
               let compile = code.range(of: "for product in lyrimuse lyrics-translate lyrics-romanize; do"),
               let afterCompile = code.range(of: "verify_source_snapshot \"编译之后\"\nheavy_gate_release"),
               let engine = code.range(of: "go build -trimpath"),
               let beforeSwap = code.range(of: "verify_source_snapshot \"换包之前\"\nif [ -n \"$STAGE\" ]; then"),
               let swap = code.range(of: "renamex_np(RENAME_SWAP)") {
                expectEqual(claim.lowerBound < rsync.lowerBound && rsync.lowerBound < stamp.lowerBound
                            && stamp.lowerBound < gateIn.lowerBound && gateIn.lowerBound < compile.lowerBound
                            && engine.lowerBound < afterCompile.lowerBound && afterCompile.lowerBound < beforeSwap.lowerBound
                            && beforeSwap.lowerBound < swap.lowerBound, true,
                            "源码快照: 拍之前认领、拍完写基准,编译前、编译后、换包前各核对一次")
            } else {
                expectEqual(true, false, "源码快照: 找不到认领 / 基准 / 三处核对(改写法了?)")
            }
            expectEqual(code.contains("-o -newer \"$SNAPSHOT_OWNER\" -print"), true,
                        "源码快照: 核对的是快照里有没有比基准新的源码文件")
            let pgreps = codeLines.filter { $0.contains("pgrep -f \"") }
            expectEqual(!pgreps.isEmpty && pgreps.allSatisfy { !$0.contains("pgrep -f \"$") }, true,
                        "进程匹配: pgrep -f 一律锚在命令行开头(\"^…\"),否则会把命令行里带 App 路径的 shell 当成旧实例杀掉")
        } else {
            expectEqual(true, false, "排队锁: 读不到 build.sh(路径挪了?)")
        }
    }

    // ---- 全机重活闸回收陈旧令牌走接管闸 ----
    //
    // 几个排队者同时判定同一个令牌陈旧时,判定和删除之间没有互斥,后一个会把前一个刚重建的令牌删掉,
    // 同时跑的编译就多出一份(15 章决策 120)。
    do {
        let gateScript = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // lyrimuse-selftest
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // lyrimuse
            .deletingLastPathComponent()   // 仓库根
            .appendingPathComponent("scripts/heavy-gate.sh")
        if let text = try? String(contentsOfFile: gateScript.path, encoding: .utf8) {
            let codeLines = text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("#") }
            let code = codeLines.joined(separator: "\n")
            expectEqual(codeLines.filter { $0.contains("rm -rf \"$tok\"") }.count, 1,
                        "重活闸: 删令牌只有一处(接管闸里确认过的陈旧令牌),多出来的就是不进闸的删法")
            if let fn = code.range(of: "heavy_gate_take_over_stale() {"),
               let gate = code.range(of: "if ! mkdir \"$gate\" 2>/dev/null; then", range: fn.upperBound..<code.endIndex),
               let recheck = code.range(of: "if [ \"$now\" = \"$holder\" ]", range: fn.upperBound..<code.endIndex),
               let remove = code.range(of: "rm -rf \"$tok\"", range: fn.upperBound..<code.endIndex),
               let acquire = code.range(of: "heavy_gate_acquire() {"),
               let acquireEnd = code.range(of: "\nheavy_gate_release() {", range: acquire.upperBound..<code.endIndex) {
                expectEqual(gate.lowerBound < recheck.lowerBound && recheck.lowerBound < remove.lowerBound, true,
                            "重活闸: 陈旧令牌先进接管闸、闸里重读确认还是同一个,再删")
                let body = code[acquire.upperBound..<acquireEnd.lowerBound]
                expectEqual(body.contains("heavy_gate_take_over_stale \"$tok\" \"$pid\"") && !body.contains("rm -rf"), true,
                            "重活闸: 排队循环里不直接删令牌,陈旧令牌一律交给接管函数")
            } else {
                expectEqual(true, false, "重活闸: 找不到接管函数、闸、重读、删令牌或排队循环(改写法了?)")
            }
            expectEqual(code.contains("[ \"$(heavy_gate_owner_pid \"$HEAVY_GATE_HELD\")\" = \"$$\" ]"), true,
                        "重活闸: 释放时只删记着自己 pid 的令牌")
        } else {
            expectEqual(true, false, "重活闸: 读不到 scripts/heavy-gate.sh(路径挪了?)")
        }
    }

    // ---- selftest 起子进程的顺序:上一次用时从长到短 ----
    //
    // 没记过的组当最长排最前,一样长按表序;用时文件读不到、有坏行都不影响跑(15 章决策 142)。
    do {
        let names = ["a", "b", "c", "d"]
        expectEqual(longestFirst(names, durations: [:]), [0, 1, 2, 3], "selftest 顺序: 没有记录时照表序")
        expectEqual(longestFirst(names, durations: ["a": 1, "b": 9, "c": 1, "d": 5]), [1, 3, 0, 2],
                    "selftest 顺序: 从长到短,一样长按表序")
        expectEqual(longestFirst(names, durations: ["a": 1, "b": 9, "d": 5]), [2, 1, 3, 0],
                    "selftest 顺序: 没记过的组(新加的)排最前")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-durations-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("d.tsv")
        expectEqual(loadGroupDurations(file), [:], "selftest 顺序: 没有用时文件读成空")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        saveGroupDurations(["sync-engine": 15.123, "lastfm": 0.5], to: file)
        expectEqual(loadGroupDurations(file), ["sync-engine": 15.12, "lastfm": 0.5], "selftest 顺序: 用时写了读得回")
        try? "x\t1\nbad line\ny\tnan\nz\t-3\nw\t2.5\n".write(to: file, atomically: true, encoding: .utf8)
        expectEqual(loadGroupDurations(file), ["x": 1, "w": 2.5], "selftest 顺序: 坏行、非数、负数跳过")
    }

    // ---- 提交信息不许引用 issue ----
    //
    // 「以后提交都不允许引用任何 issue」。为什么是 git hook 而不是写进文档:这个仓的
    // AGENTS.md / CLAUDE.md 都在 .gitignore 里、文件本身也不存在,而提醒类的约束实测拦不住
    // —— 761df77 就这么把一条 "added a commit that references this issue" 永久留在了
    // issue timeline 上,而 GitHub 那条事件记录**删不掉**(force push 也未必能让它消失)。
    //
    // 这一组盯的是 hook 本身别被删掉或掏空。 只查文件,**不查 core.hooksPath** ——
    // 那是本机 git config、不在仓里,CI 上必然没配,查了就是稳定红。
    // .githooks/ 在 .gitignore 里、不进版本库,别人的 clone 和 CI 上整个目录都不存在:那时这一组和
    // 下面 pre-commit 那组整段跳过,不是失败;本地有就照旧全查。别把这两处 guard 改成 expectEqual。
    commitMsgGuard: do {
        let hook = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // lyrimuse-selftest
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // lyrimuse
            .deletingLastPathComponent()   // 仓库根
            .appendingPathComponent(".githooks/commit-msg")
        guard FileManager.default.fileExists(atPath: hook.deletingLastPathComponent().path) else { break commitMsgGuard }
        if let text = try? String(contentsOfFile: hook.path, encoding: .utf8) {
            expectEqual(FileManager.default.isExecutableFile(atPath: hook.path), true,
                        "提交闸: .githooks/commit-msg 必须是可执行的(丢了执行位 = hook 静默失效)")
            // 剥注释行再扫 —— hook 自己的说明里就写着 `#123` / `GH-123` 这些样例,
            // 整份 contains 会被自己的注释骗过去(build.sh 那条守卫踩过同一个坑)。
            let code = text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("#") }
                .joined(separator: "\n")
            expectEqual(code.contains("#[0-9]+"), true,
                        "提交闸: 判据里必须还拦着行内的井号编号(#123)")
            expectEqual(code.contains("GH-[0-9]+"), true,
                        "提交闸: 判据里必须还拦着 GH-123 这种写法")
            expectEqual(code.contains("(issues|pull)/[0-9]+"), true,
                        "提交闸: 判据里必须还拦着贴完整 github URL 的写法")
            expectEqual(code.contains("grep -v '^#'"), true,
                        "提交闸: 必须先剔掉 git 自己的注释行,否则正常提交会被那几行误伤")
            expectEqual(code.contains("exit 1"), true,
                        "提交闸: 命中之后必须真的非零退出(只打印不拦 = 没有闸)")
        } else {
            expectEqual(true, false, "提交闸: 读不到 .githooks/commit-msg —— 被删了还是路径挪了?")
        }
    }

    // 提交前的两道闸(.githooks/pre-commit):gofmt 保证暂存的 .go 文件已格式化(CI 第一步
    // 就是它),注释卫生(→ scripts/check-comment-hygiene.py)保证注释只写现状与约束、过程性
    // 内容(日期戳 / 迭代编号 / 人物归因 / 工单引用 / 排查叙述)归 git 和 docs/。
    // 失效是静默的:丢了执行位、检查器被挪走、或者哪一道闸被删掉,hook 直接放行,
    // 谁都看不出来 —— 所以这里逐条钉住每道闸的存在。
    preCommitGuard: do {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // lyrimuse-selftest
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // lyrimuse
            .deletingLastPathComponent()   // 仓库根
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent(".githooks").path) else { break preCommitGuard }
        let hook = root.appendingPathComponent(".githooks/pre-commit")
        let checker = root.appendingPathComponent("scripts/check-comment-hygiene.py")
        expectEqual(FileManager.default.isExecutableFile(atPath: hook.path), true,
                    "注释卫生闸: .githooks/pre-commit 必须是可执行的(丢了执行位 = hook 静默失效)")
        expectEqual(FileManager.default.fileExists(atPath: checker.path), true,
                    "注释卫生闸: 检查器得在 scripts/check-comment-hygiene.py —— hook 找不到它就直接放行")
        if let text = try? String(contentsOfFile: hook.path, encoding: .utf8) {
            let code = text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("#") }
                .joined(separator: "\n")
            expectEqual(code.contains("check-comment-hygiene.py"), true,
                        "注释卫生闸: hook 必须真的调那个检查器")
            expectEqual(code.contains("--cached"), true,
                        "注释卫生闸: 只查本次暂存的文件 —— 扫全仓会让每次提交都变慢")
            expectEqual(code.contains("exit 1"), true,
                        "注释卫生闸: 命中之后必须真的非零退出(只打印不拦 = 没有闸)")
            expectEqual(code.contains("gofmt -l"), true,
                        "格式闸: hook 必须跑 gofmt -l —— CI 第一步就是它,本地不拦就得推上去才知道")
            expectEqual(code.contains("command -v gofmt"), true,
                        "格式闸: 没装 gofmt 的机器必须放行 —— 误拦没有兜底,漏报有(CI 那边照样拦)")
            expectEqual(code.contains("gen-players.py") && code.contains("--check"), true,
                        "播放器生成物闸: hook 必须真的调生成器的 --check")
            // 只改 shared/players.json 的提交里一个源码文件都没有,那道 early exit 会先返回 0。
            // 闸排在它后面 = 恰好对最需要它的那种提交失效。
            if let gate = code.range(of: "gen-players.py"),
               // 要找的是 files 那道 early exit,不能只搜 "|| exit 0" —— 开头
               // `root=$(git rev-parse …) || exit 0` 会先命中,判据当场失真(实测 FAIL 过)。
               let earlyExit = code.range(of: #"[ -n "$files" ] || exit 0"#) {
                expectEqual(gate.lowerBound < earlyExit.lowerBound, true,
                            "播放器生成物闸: 必须排在「没有源码文件就 exit 0」前面")
            } else {
                expectEqual(true, false, "播放器生成物闸: 在 hook 里找不到它")
            }
        } else {
            expectEqual(true, false, "注释卫生闸: 读不到 .githooks/pre-commit —— 被删了还是路径挪了?")
        }
    }
}
