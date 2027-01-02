import Foundation
import LyrimuseCore

// 翻译来源里能填密钥的几家:两侧名单对账、状态文件、「测试」子进程的往返(假引擎脚本)、密钥只进钥匙串。
func runTranslationServiceTests() {
    let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func text(_ path: String) -> String { (try? String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let app = "lyrimuse/Sources/lyrimuse/Settings/"

    do {
        print("\n== 自己的翻译服务: 跟引擎对账 ==")
        let engine = text("lyrimuse-engine/translate_userkey.go"), vault = text("lyrimuse-engine/credentialvault.go")
        expectEqual(engine.isEmpty || vault.isEmpty, false, "翻译服务对账: 读得到引擎源码(守卫没跑空)")
        expectEqual(TranslationService.allCases.filter { !engine.contains("\"\($0.rawValue)\"") }, [], "翻译服务对账: 引擎认得每个取值")
        expectEqual(TranslationServiceFailure.allCases.filter { !engine.contains("= \"\($0.rawValue)\"") }, [], "翻译服务对账: 失败种类逐字一致")
        let engineKinds = engine.components(separatedBy: "\n").filter { $0.hasPrefix("\tuserKeyFail") && $0.contains("= \"") }
        expectEqual(engineKinds.count, TranslationServiceFailure.allCases.count, "翻译服务对账: 引擎没有 App 不认识的失败种类")
        expectEqual(CredentialVault.configKeys.filter { !vault.contains("\"\($0)\"") }, [], "翻译服务对账: 保险箱的键引擎全认得")
        expectEqual(CredentialVault.keychainOnlyKeys, Set(TranslationService.allCases.map(\.configKey) + [TranslationLLMKeyring.configKey]),
                    "翻译服务: 各家密钥和大模型按主机分存的那张表只许进钥匙串")
        expectEqual(CredentialVault.keychainOnlyKeys.isSubset(of: CredentialVault.configKeys), true, "翻译服务: 各家密钥都在保险箱名单里")
        expectEqual(TranslationService.keyRequiredCases, [.microsoft, .deepl, .niutrans], "翻译服务: 只有 Google 和大模型的密钥可选")
        let engineConfig = text("lyrimuse-engine/config.go")
        expectEqual(["translate_llm_key", TranslationLLM.endpointKey, TranslationLLM.modelKey, TranslationLLMKeyring.configKey, TranslationLLMKeyring.scopeKey]
                        .filter { !engineConfig.contains("json:\"\($0),omitempty\"") }, [],
                    "翻译服务对账: 大模型那几项(含按主机分存的表和标记)的键名跟引擎配置一致")
        expectEqual(TranslationLLMKeyring.legacyKey, TranslationService.llm.configKey, "大模型密钥: 迁移读的旧键就是那一家的密钥键")
        expectEqual(engineConfig.contains("const llmKeyScopeHost = \"\(TranslationLLMKeyring.scopeHost)\""), true, "翻译服务对账: 按主机分存的标记值跟引擎一致")
        let design = text(app + "SettingsDesignSystem.swift")
        expectEqual(sourceHas(design, "var showsAllItems = false") && sourceHas(design, "private static var scrollThreshold: Int { 14 }")
                    && sourceHas(design, "showsAllItems ? CGFloat(items.count) * Self.rowHeight + 10 > screenCap : items.count > Self.scrollThreshold"), true,
                    "翻译服务(契约): 玻璃下拉默认仍按 14 项封顶,showsAllItems 只在整列超屏幕可用高度才滚")
        expectEqual(sourceHas(text(app + "TranslationServiceRows.swift"), "compact: true, showsAllItems: true)")
                    && text(app + "TranslationServiceRows.swift").components(separatedBy: "showsAllItems").count == 2
                    && design.components(separatedBy: "showsAllItems: true").count == 1, true,
                    "翻译服务(契约): 只有「服务」预设下拉放开滚动门槛(19 项全展开)")
        let cli = text("lyrimuse-engine/testtranslationcli.go")
        expectEqual(cli.contains("json:\"llm_endpoint,omitempty\"") && cli.contains("json:\"llm_model,omitempty\""), true, "翻译服务对账: 「测试」带的地址、模型名引擎认得")
        expectEqual(engine.contains("case userKeyServiceGoogle:")
                    && text("lyrimuse-engine/config.go").contains("json:\"translate_google_key,omitempty\""), true,
                    "翻译服务对账: Google 密钥的键名跟引擎配置一致")
        expectEqual(text("lyrimuse-engine/main.go").contains("clientName+\"-translate-status.json\"")
                    && TranslationServiceStatus.fileName == "lyrimuse-translate-status.json"
                    && text("lyrimuse-engine/translate_userkey_status.go").contains("const userKeyStatusSchema = \(TranslationServiceStatus.currentSchema)\n"), true,
                    "翻译服务状态: 引擎写的文件名、版本跟 App 读的一样")
        expectEqual(text("lyrimuse-engine/main.go").contains("\"\(TranslationServiceTester.command)\""), true, "翻译服务测试: 引擎有这条子命令")
    }

    do {
        print("\n== 自己的翻译服务: 被拒状态 ==")
        let sample = (try? Data(contentsOf: repo.appendingPathComponent("shared/testdata/translate-status/quota.json"))).flatMap(TranslationServiceStatus.parse)
        expectEqual(sample, TranslationServiceStatus.Info(schema: 1, service: "deepl", kind: "quota", since: 1_790_000_000), "翻译服务状态: 读得懂共用样例")
        expectEqual(TranslationServiceStatus.parse(Data(#"{"schema":2,"service":"deepl","kind":"quota","since":1}"#.utf8)), nil, "翻译服务状态: 版本不认识当作没有")
        expectEqual(TranslationServiceStatus.parse(Data(#"{"schema":1,"service":"deepl","kind":"other","since":1}"#.utf8)), nil, "翻译服务状态: 种类不认识当作没有")
        expectEqual(TranslationServiceStatus.shown(sample, service: .deepl, dismissedSince: nil), .quota, "翻译服务状态: 当前这家照报")
        expectEqual(TranslationServiceStatus.shown(sample, service: .microsoft, dismissedSince: nil), nil, "翻译服务状态: 换了一家不报")
        expectEqual(TranslationServiceStatus.shown(sample, service: .deepl, dismissedSince: 1_790_000_000), nil, "翻译服务状态: 换过密钥,同一次不再报")
        expectEqual(TranslationServiceStatus.shown(sample, service: .deepl, dismissedSince: 1), .quota, "翻译服务状态: 之后新的一次照报")
        let rows = text(app + "TranslationServiceRows.swift")
        expectEqual(sourceHas(sourceBody("func reset(_ service: TranslationService) {", in: rows),
                              "if let status, status.service == service.rawValue {\n dismissedSince = status.since")
                        && sourceHas(sourceBody("private func dismissRejection(_ service: String) {", in: rows),
                                     "current.service == service else { return }\n dismissedSince = current.since\n FileIO.remove(url)")
                        && sourceHas(rows, "endpoint: model.liveEndpoint), dismissesRejection: model.liveEndpoint == nil)"), true,
                    "翻译服务状态(契约): 换密钥只撤这一家的被拒;测通存着的密钥时重读状态文件、是这一家才删")
    }

    do {
        print("\n== 自己的翻译服务: 测试子进程 ==")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-translation-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = dir.appendingPathComponent("engine")
        func run(reply: String, status: Int = 0) -> TranslationServiceFailure? {
            let script = "#!/bin/sh\nprintf '%s' \"$*\" > '\(dir.path)/args'\ncat > '\(dir.path)/input'\nprintf '%s' '\(reply)'\nexit \(status)\n"
            try? script.write(to: engine, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.path)
            return TranslationServiceTester.run(.init(service: .microsoft, key: "k-123", region: "eastasia"), engine: engine.path, environment: nil)
        }
        expectEqual(run(reply: #"{"ok":true,"lines":["早上好"]}"#), nil, "翻译服务测试: 通了")
        expectEqual((try? String(contentsOf: dir.appendingPathComponent("args"), encoding: .utf8)), "test-translation-service",
                    "翻译服务测试: 命令行参数里没有密钥")
        let input = (try? Data(contentsOf: dir.appendingPathComponent("input")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }
        expectEqual(input, ["service": "microsoft", "key": "k-123", "region": "eastasia"], "翻译服务测试: 密钥和区域走标准输入")
        for failure in TranslationServiceFailure.allCases {
            expectEqual(run(reply: "{\"ok\":false,\"kind\":\"\(failure.rawValue)\"}"), failure, "翻译服务测试: 认得 \(failure.rawValue)")
        }
        expectEqual(run(reply: "", status: 1), .service, "翻译服务测试: 没输出当服务出错")
        _ = TranslationServiceTester.run(.init(service: .llm, key: "", llmEndpoint: "http://localhost:11434/v1", llmModel: "qwen3"),
                                         engine: engine.path, environment: nil)
        let llmInput = (try? Data(contentsOf: dir.appendingPathComponent("input")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }
        expectEqual(llmInput, ["service": "llm", "key": "", "region": "", "llm_endpoint": "http://localhost:11434/v1", "llm_model": "qwen3"],
                    "翻译服务测试: 大模型的地址、模型名一起走标准输入")
        expectEqual([TranslationServiceTester.timeout(for: "llm"), TranslationServiceTester.timeout(for: "deepl")], [135, 20],
                    "翻译服务测试: 大模型等得比引擎的 120 秒(发出去 60 秒 + 排在本机服务后面 60 秒)久,别家照旧")
        expectEqual(TranslationServiceTester.run(.init(service: .deepl, key: "k"), engine: dir.appendingPathComponent("none").path, environment: nil),
                    .service, "翻译服务测试: 引擎起不来当服务出错")
        expectEqual(TranslationService.normalizedRegion(" East Asia\n"), "eastasia", "翻译服务: 区域的门户写法换成代号")
        expectEqual(["http://127.0.0.1:80/x", "http://localhost:1", "https://127.0.0.1", "http://127.0.0.1.evil.com", "http://example.com", ""]
                        .map(TranslationServicePreview.isLoopbackEndpoint), [true, true, false, false, false, false],
                    "翻译服务: 假服务器地址只认 http 回环")
    }

    do {
        print("\n== 自己的翻译服务: 大模型的地址和预设 ==")
        let cases = (try? Data(contentsOf: repo.appendingPathComponent("shared/testdata/translate-llm/endpoints.json")))
            .flatMap { try? JSONDecoder().decode([LLMEndpointCase].self, from: $0) } ?? []
        expectEqual(cases.count >= 10, true, "大模型地址: 读得到跟引擎共用的样例(守卫没跑空)")
        for c in cases {
            expectEqual(TranslationLLM.chatEndpoint(c.endpoint) ?? "", c.chat, "大模型地址: \(c.endpoint.debugDescription) 跟引擎一样")
            expectEqual(TranslationLLM.isLocalEndpoint(c.endpoint), c.local, "大模型地址: \(c.endpoint.debugDescription) 本机与否跟引擎一样")
            expectEqual(TranslationLLM.keyHost(c.endpoint) ?? "", c.keyHost, "大模型地址: \(c.endpoint.debugDescription) 密钥归哪个主机跟引擎一样")
        }
        expectEqual(TranslationLLM.presets.filter { TranslationLLM.chatEndpoint($0.endpoint) == nil }.map(\.id), [], "大模型预设: 地址都合规")
        expectEqual(TranslationLLM.presets.filter(\.isLocal).map(\.id), ["ollama", "lmstudio"], "大模型预设: 本机的是 Ollama、LM Studio")
        expectEqual(TranslationLLM.presets.filter { !$0.isLocal && $0.keyPageURL == nil }.map(\.id), [], "大模型预设: 云端的都有拿密钥的链接")
        // Key 按地域隔离的两家(通义千问、豆包):拿 Key 的页面钉在跟地址同一个地域,别的地域建的 Key 配这个地址用不了。
        expectEqual(["qwen", "qwen-intl", "doubao", "doubao-intl"].map { id in TranslationLLM.presets.first { $0.id == id }?.keyPageURL?.path ?? "" }
                        .map { path in ["/cn-beijing/", "/ap-southeast-1/", "region:cn-beijing/", "region:ap-southeast-1/"].first { path.contains($0) } ?? "" },
                    ["/cn-beijing/", "/ap-southeast-1/", "region:cn-beijing/", "region:ap-southeast-1/"],
                    "大模型预设: 通义千问、豆包两站拿 Key 的页面带着地址所在的地域")
        expectEqual(Set(TranslationLLM.presets.map(\.id)).count, TranslationLLM.presets.count, "大模型预设: id 不重复")
        expectEqual(Set(TranslationLLM.presets.compactMap { TranslationLLM.chatEndpoint($0.endpoint) }).count, TranslationLLM.presets.count,
                    "大模型预设: 地址不重复(按地址认回时不串家)")
        expectEqual(["https://open.bigmodel.cn/api/paas/v4/", "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions",
                     "https://ark.cn-beijing.volces.com/api/v3"].map { TranslationLLM.preset(for: $0)?.id }, ["zhipu", "qwen", "doubao"],
                    "大模型预设: 不以 /v1 结尾的地址同样认得回来")
        // 国际站:按地址认回是哪一家的哪一站,跟大陆站各认各的;每个国际站紧跟它的大陆站,主机不同(密钥各存各的)。
        expectEqual(["https://dashscope-intl.aliyuncs.com/compatible-mode/v1/", "https://api.moonshot.ai/v1/chat/completions",
                     "https://api.z.ai/api/paas/v4/", "https://api.siliconflow.com/v1", "https://ark.ap-southeast.bytepluses.com/api/v3/chat/completions",
                     "https://api.moonshot.cn/v1", "https://api.siliconflow.cn/v1"].map { TranslationLLM.preset(for: $0)?.id },
                    ["qwen-intl", "kimi-intl", "zhipu-intl", "siliconflow-intl", "doubao-intl", "kimi", "siliconflow"],
                    "大模型预设: 国际站按地址认回国际站,大陆站认回大陆站")
        let intl = TranslationLLM.presets.filter { $0.site == .international }
        expectEqual(intl.map(\.id), ["qwen-intl", "kimi-intl", "zhipu-intl", "siliconflow-intl", "doubao-intl"], "大模型预设: 五家有国际站")
        expectEqual(intl.filter { p in
            guard let twin = TranslationLLM.mainlandTwin(of: p), let i = TranslationLLM.presets.firstIndex(where: { $0.id == p.id }) else { return true }
            return i == 0 || TranslationLLM.presets[i - 1].id != twin.id || TranslationLLM.keyHost(twin.endpoint) == TranslationLLM.keyHost(p.endpoint)
        }.map(\.id), [], "大模型预设: 国际站紧跟它的大陆站,两站主机不同")
        expectEqual(TranslationLLM.presets.filter { m in m.site == .mainland && !intl.contains { TranslationLLM.mainlandTwin(of: $0)?.id == m.id } }.map(\.id), [],
                    "大模型预设: 标了大陆站的都有国际站")
        let cloudPresets = TranslationLLM.presets.filter { !$0.isLocal }
        expectEqual(Set(cloudPresets.compactMap { TranslationLLM.keyHost($0.endpoint) }).count, cloudPresets.count,
                    "大模型预设: 云端几家主机不重复(密钥按主机存,两家共用主机会串 Key)")
        let zhMenu = TranslationLLM.menu(chineseUI: true).map(\.id), otherMenu = TranslationLLM.menu(chineseUI: false).map(\.id)
        expectEqual(zhMenu, TranslationLLM.presets.map(\.id), "大模型菜单: 中文界面大陆站在前")
        expectEqual([Set(otherMenu) == Set(zhMenu), otherMenu.count == zhMenu.count], [true, true], "大模型菜单: 外文界面两站都列出来")
        expectEqual(intl.filter { p in (otherMenu.firstIndex(of: p.id) ?? 0) + 1 != otherMenu.firstIndex(of: TranslationLLM.mainlandTwin(of: p)?.id ?? "") }
                        .map(\.id), [], "大模型菜单: 外文界面国际站排在它的大陆站前面")
        for chineseUI in [true, false] {
            let labels = TranslationLLM.presets.map { p -> String in
                let brand = chineseUI ? (TranslationLLM.mainlandTwin(of: p)?.id ?? p.id) : p.name
                return "\(brand)|\(TranslationLLM.siteMark(p, chineseUI: chineseUI))"
            }
            expectEqual(Set(labels).count, labels.count, "大模型菜单: \(chineseUI ? "中文" : "外文")界面每一项的名字分得清")
        }
        expectEqual(TranslationLLM.presets.filter { $0.site != nil }.map { "\(TranslationLLM.siteMark($0, chineseUI: true))/\(TranslationLLM.siteMark($0, chineseUI: false))" },
                    ["none/mainland", "international/international", "none/mainland", "international/international", "none/mainland", "international/none",
                     "none/mainland", "international/international", "none/mainland", "international/none"],
                    "大模型菜单: 国际站总标,自有品牌名的(Z.ai、BytePlus)外文界面不标;大陆站只在外文界面标")
        expectEqual(["https://llm.example.org/v1", " https://LLM.example.org/v1/ ", "https://api.deepseek.com/v1", "http://localhost:11434/v1",
                     "http://llm.example.org/v1", ""].map { TranslationLLM.redactableHost($0) },
                    ["llm.example.org", "LLM.example.org", nil, nil, nil, nil],
                    "大模型地址: 诊断包只打码自填的、不在本机的主机名(预设、本机、不合规的不收)")
        expectEqual(["https://api.deepseek.com/v1/", "https://api.deepseek.com/v1/chat/completions", "https://api.deepseek.com", "http://127.0.0.1:11434/v1", ""]
                        .map { TranslationLLM.preset(for: $0)?.id }, ["deepseek", "deepseek", nil, nil, nil],
                    "大模型预设: 按地址认回来,末尾的 / 和 /chat/completions 不影响,别的地址是自定义")
        let aiapi = TranslationLLM.preset(for: "https://api.aiapi.network/v1/")
        expectEqual([aiapi?.id, aiapi?.keyPageURL?.absoluteString, TranslationLLM.keyHost("https://api.aiapi.network/v1")],
                    ["aiapi-network", "https://aiapi.network/keys", "api.aiapi.network"],
                    "大模型预设: AI API 按地址认回来,密钥归它自己的主机")
        let local = "http://localhost:11434/v1", cloud = "https://api.openai.com/v1"
        expectEqual([TranslationLLM.isReady(endpoint: local, model: "qwen3", key: ""), TranslationLLM.isReady(endpoint: cloud, model: "m", key: ""),
                     TranslationLLM.isReady(endpoint: cloud, model: "m", key: "sk"), TranslationLLM.isReady(endpoint: local, model: " ", key: ""),
                     TranslationLLM.isReady(endpoint: "http://example.com/v1", model: "m", key: "sk")], [true, false, true, false, false],
                    "大模型: 本机不用密钥,云端要密钥,模型名必填,地址要合规")
        expectEqual([TranslationLLM.focusField(endpoint: "", model: "", key: ""), TranslationLLM.focusField(endpoint: cloud, model: "", key: ""),
                     TranslationLLM.focusField(endpoint: cloud, model: "m", key: ""), TranslationLLM.focusField(endpoint: local, model: "m", key: ""),
                     TranslationLLM.focusField(endpoint: "http://example.com", model: "m", key: "sk")], [.endpoint, .model, .key, nil, .endpoint],
                    "大模型: 点开关时光标放进头一个没填好的框")
        // Claude 走 Anthropic 的 OpenAI 兼容层:只有一个地址,不分站、不标站;排在 Gemini 后面,两种界面一样。见 10 章决策 116。
        let claude = TranslationLLM.preset(for: "https://api.anthropic.com/v1/chat/completions")
        expectEqual([claude?.id, claude?.model, claude?.keyPageURL?.host, TranslationLLM.keyHost(claude?.endpoint ?? "")],
                    ["claude", "claude-haiku-5-5", "platform.claude.com", "api.anthropic.com"], "大模型预设: Claude 走兼容层地址、建议 Haiku、带拿 Key 的链接")
        expectEqual(claude.map { [TranslationLLM.siteMark($0, chineseUI: true), TranslationLLM.siteMark($0, chineseUI: false)] } ?? [],
                    [TranslationLLM.SiteMark.none, .none],
                    "大模型预设: Claude 两种界面都不标站点")
        expectEqual([true, false].map { ui in TranslationLLM.menu(chineseUI: ui).map(\.id).split(separator: "gemini").last?.first }, ["claude", "claude"],
                    "大模型菜单: Claude 紧跟 Gemini")
        let rows = text(app + "TranslationServiceRows.swift")
        expectEqual([sourceHas(rows, "if service == .llm { llmPanel } else { keyPanel }"),
                     sourceHas(sourceBody("func commitLLM(_ change: () -> Void) {", in: rows), "guard let on = TranslationLLM.autoToggle("),
                     sourceHas(rows, "if service != .llm {\nButton(L10n.t(\"测试\")) {"),
                     sourceHas(rows, "TranslationLLM.presets.first { $0.id == id }?.displayName")], [true, true, true, true],
                    "大模型(契约): 填写区单独一套;凑齐打开(手动关过的不开)、凑不齐就关;「测试」在服务那一行;预设菜单用本地化的名字")
    }

    do {
        print("\n== 自己的翻译服务: 大模型的模型候选 ==")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-llm-models-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = dir.appendingPathComponent("engine")
        let account = TranslationLLM.modelsAccount(endpoint: "https://api.deepseek.com/v1/", key: "sk-9")
        func list(reply: String, status: Int = 0, sleep: Int = 0,
                  timeout: TimeInterval = TranslationLLM.ModelLister.timeout) -> TranslationLLM.ModelsOutcome? {
            let script = "#!/bin/sh\nprintf '%s' \"$*\" > '\(dir.path)/args'\ncat > '\(dir.path)/input'\nsleep \(sleep)\nprintf '%s' '\(reply)'\nexit \(status)\n"
            try? script.write(to: engine, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.path)
            return account.map { TranslationLLM.ModelLister.run($0, engine: engine.path, environment: nil, timeout: timeout) }
        }
        expectEqual(list(reply: #"{"ok":true,"models":["deepseek-chat","deepseek-reasoner"]}"#), .listed(["deepseek-chat", "deepseek-reasoner"]),
                    "模型列表: 拉到了")
        expectEqual((try? String(contentsOf: dir.appendingPathComponent("args"), encoding: .utf8)), "list-llm-models",
                    "模型列表: 命令行参数里没有密钥")
        let input = (try? Data(contentsOf: dir.appendingPathComponent("input")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }
        expectEqual(input, ["endpoint": "https://api.deepseek.com/v1/chat/completions", "key": "sk-9"], "模型列表: 地址归一、密钥走标准输入")
        expectEqual(list(reply: #"{"ok":true}"#), .listed([]), "模型列表: 服务列了个空表")
        expectEqual(list(reply: #"{"ok":false,"kind":"auth","code":"401"}"#), .failed(.auth), "模型列表: 认得失败类别")
        expectEqual(list(reply: #"{"ok":false,"kind":"???"}"#), .failed(.service), "模型列表: 不认得的类别当服务出错")
        expectEqual(list(reply: "", status: 1), .failed(.service), "模型列表: 没输出当服务出错")
        expectEqual(list(reply: #"{"ok":true,"models":["late"]}"#, sleep: 5, timeout: 0.3), .failed(.unreachable),
                    "模型列表: 等不到引擎回话算连不上")
        expectEqual(account.map { TranslationLLM.ModelLister.run($0, engine: dir.appendingPathComponent("none").path, environment: nil) },
                    .failed(.service), "模型列表: 引擎起不来当服务出错")
        expectEqual(TranslationLLM.ModelLister.timeout > 15, true, "模型列表: App 等得比引擎的 15 秒久")

        let local = "http://localhost:11434/v1", cloud = "https://api.openai.com/v1"
        expectEqual([TranslationLLM.modelsAccount(endpoint: local, key: "") != nil, TranslationLLM.modelsAccount(endpoint: cloud, key: "") != nil,
                     TranslationLLM.modelsAccount(endpoint: cloud, key: "sk") != nil,
                     TranslationLLM.modelsAccount(endpoint: "http://example.com/v1", key: "sk") != nil],
                    [true, false, true, false], "模型列表: 本机不用密钥就能拉,云端要密钥,地址要合规")
        expectEqual(TranslationLLM.modelsAccount(endpoint: cloud + "/", key: "sk") == TranslationLLM.modelsAccount(endpoint: cloud, key: "sk"), true,
                    "模型列表: 地址末尾的 / 不算另一份(缓存认得回来)")
        expectEqual(TranslationLLM.candidateModels(listed: ["a", "b"], endpoint: cloud, current: "b"), ["a", "b"], "模型候选: 拉到的列表照用")
        expectEqual(TranslationLLM.candidateModels(listed: ["a", "b"], endpoint: cloud, current: " my-model "), ["my-model", "a", "b"],
                    "模型候选: 手填的不在列表里时排最前,不被换掉")
        expectEqual(TranslationLLM.candidateModels(listed: nil, endpoint: cloud, current: ""),
                    TranslationLLM.preset(for: cloud)?.suggestedModels ?? ["?"], "模型候选: 拉不到用这家预设的建议值")
        expectEqual(TranslationLLM.candidateModels(listed: [], endpoint: "https://api.deepseek.com/v1", current: "x"), ["x", "deepseek-chat"],
                    "模型候选: 列了空表同样用建议值,手填的照旧在")
        expectEqual(TranslationLLM.candidateModels(listed: nil, endpoint: "https://my.example.com/v1", current: ""), [],
                    "模型候选: 自定义地址拉不到就没有候选,只能手填")
        expectEqual(TranslationLLM.presets.filter { !$0.model.isEmpty && $0.suggestedModels.first != $0.model }.map(\.id), [],
                    "模型候选: 预设的建议值头一个就是换过去时填进去的那个")
        let rows = text(app + "TranslationServiceRows.swift")
        let fieldRow = sourceBody("private struct TranslationLLMFieldRow: View {", in: rows)
        expectEqual([sourceHas(fieldRow, "onOpen: { model.loadLLMModels() }"), sourceHas(fieldRow, "model.setLLMModel(picked)"),
                     sourceHas(sourceBody("func setLLMEndpoint(_ value: String) {", in: rows), "guard !llmPreviewing else { return }")],
                    [true, true, true], "模型候选(契约): 点开候选才拉;选中的走同一条存盘路径;预览时不改设置里的地址")
    }

    do {
        print("\n== 自己的翻译服务: 署名的空格 ==")
        expectEqual(TranslationService.attribution(template: "译文由 %@ 提供", name: "小牛翻译"), "译文由小牛翻译提供", "署名: 中文名两侧不空格")
        expectEqual(TranslationService.attribution(template: "譯文由 %@ 提供", name: "小牛翻譯"), "譯文由小牛翻譯提供", "署名: 繁体同样")
        expectEqual(TranslationService.attribution(template: "译文由 %@ 提供", name: "DeepL"), "译文由 DeepL 提供", "署名: 拉丁名照旧空开")
        expectEqual(TranslationService.attribution(template: "翻訳提供：%@", name: "Niutrans"), "翻訳提供：Niutrans", "署名: 没有空格的模板不动")
        expectEqual(TranslationService.attribution(template: "Translations by %@", name: "小牛翻译"), "Translations by 小牛翻译",
                    "署名: 拉丁模板里的中文名照旧空开")
        // 各语言的模板配各语言的服务名,汉字、假名之间不许夹空格。
        let catalog = (try? Data(contentsOf: repo.appendingPathComponent("lyrimuse/Localization/Localizable.xcstrings")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["strings"] as? [String: Any]
        func values(_ key: String) -> [String: String] {
            let locs = (catalog?[key] as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
            var out = ["zh-Hans": key]
            for (lang, v) in locs {
                if let value = ((v as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String { out[lang] = value }
            }
            return out
        }
        let templates = values("译文由 %@ 提供"), names = values("小牛翻译")
        expectEqual(templates.count >= 15 && Set(templates.keys) == Set(names.keys), true, "署名: 读得到各语言的模板和服务名(守卫没跑空)")
        let han = CharacterSet.hanLike
        let spaced = templates.keys.sorted().filter { lang in
            let names = [names[lang] ?? "", "DeepL", "Microsoft Translator"]
            return names.contains { name in
                let scalars = Array(TranslationService.attribution(template: templates[lang] ?? "", name: name).unicodeScalars)
                return scalars.indices.dropFirst().dropLast().contains { i in
                    scalars[i] == " " && han.contains(scalars[i - 1]) && han.contains(scalars[i + 1])
                }
            }
        }
        expectEqual(spaced, [], "署名: 各语言都没有夹在汉字、假名之间的空格")
    }

    do {
        print("\n== 自己的翻译服务: 密钥只进钥匙串 ==")
        let before: [String: Any] = ["translate_deepl_key": "a", "listenbrainz_token": "t"]
        expectEqual(CredentialVault.changesKeychainOnly(from: before, to: before), false, "只进钥匙串: 没改")
        expectEqual(CredentialVault.changesKeychainOnly(from: before, to: ["translate_deepl_key": "b", "listenbrainz_token": "t"]), true, "只进钥匙串: 换了")
        expectEqual(CredentialVault.changesKeychainOnly(from: before, to: ["listenbrainz_token": "t"]), true, "只进钥匙串: 清空")
        expectEqual(CredentialVault.changesKeychainOnly(from: ["listenbrainz_token": "t"], to: ["translate_deepl_key": "", "listenbrainz_token": "u"]), false,
                    "只进钥匙串: 别的凭据改了不算、空串等于没有")
        expectEqual(CredentialVault.strippingKeychainOnly(before).keys.sorted(), ["listenbrainz_token"], "只进钥匙串: 去掉之后别的凭据还在")
        let split = CredentialVault.split(["translate_deepl_key": "a", "translate_microsoft_region": "eastasia"])
        expectEqual(split.file.keys.sorted(), ["translate_microsoft_region"], "只进钥匙串: 文件里只留区域")
        let store = text(app + "ConfigStore.swift")
        let save = sourceBody("private func writeSplittingCredentials(fields: [String: Any], knownKeys: Set<String>) throws", in: store)
        expectEqual(sourceHas(save, "if CredentialVault.changesKeychainOnly(from: credentialedRaw, to: full) {\n throw ConfigFileSaveError.keychainWriteFailed\n }")
                    && sourceHas(save, "try document.save(fields: CredentialVault.strippingKeychainOnly(full),"), true,
                    "只进钥匙串(契约): 钥匙串写不进去时拒绝,退回明文的那一次也不带这三把")
        let redaction = sourceBody("public var secretsForRedaction: [String: String]", in: store)
        expectEqual(["translateMicrosoftKey", "translateDeepLKey", "translateNiutransKey", "translateGoogleKey", "translateLLMKey"].filter { !redaction.contains("\"\($0)\": \($0)") }, [],
                    "只进钥匙串(契约): 诊断包脱敏认得各家密钥")
        expectEqual(sourceHas(redaction, "\"translateLLMHost\": TranslationLLM.redactableHost(translateLLMEndpoint) ?? \"\","), true,
                    "诊断包脱敏(契约): 自填的大模型主机名另收一项")
        expectEqual(sourceHas(sourceBody("static func buildExportData() -> Data?", in: text(app + "ConfigPortability.swift")),
                              "bundle[\"config\"] = CredentialVault.strippingKeychainOnly("), true, "只进钥匙串(契约): 配置包不带这三把")
        expectEqual(text(app + "FeatureSettingsStore+Telemetry.swift").contains("ranslateDeepLKey"), false, "只进钥匙串(契约): 遥测不碰密钥")
    }

    do {
        print("\n== 自己的翻译服务: 大模型密钥按主机各存一把 ==")
        let deepseek = "https://api.deepseek.com/v1", openai = "https://api.openai.com/v1", custom = "https://llm.example.org/v1"
        let ollama = "http://localhost:11434/v1"
        // 迁移:没打标记时单独一把归到当时地址的主机下;打了标记不再读;那个主机已经有一把时不覆盖;地址不合规先放待归属那格。
        expectEqual(TranslationLLMKeyring(config: ["translate_llm_key": " sk-old "], endpoint: deepseek).keys, ["api.deepseek.com": "sk-old"],
                    "大模型密钥迁移: 旧的一把归到当时地址的主机下")
        expectEqual(TranslationLLMKeyring(config: ["translate_llm_key": "sk-old", "translate_llm_key_scope": "host"], endpoint: deepseek).keys, [:],
                    "大模型密钥迁移: 打了标记就不再读旧键(只迁一次)")
        expectEqual(TranslationLLMKeyring(config: ["translate_llm_key": "sk-old", "translate_llm_keys": ["api.deepseek.com": "sk-new"]], endpoint: deepseek).keys,
                    ["api.deepseek.com": "sk-new"], "大模型密钥迁移: 那个主机已有的不被旧键盖掉")
        expectEqual(TranslationLLMKeyring(config: ["translate_llm_key": "sk-old"], endpoint: "").keys, ["": "sk-old"],
                    "大模型密钥迁移: 地址还没填好时先放待归属那格")
        expectEqual([TranslationLLMKeyring.needsMigration([:]), TranslationLLMKeyring.needsMigration(["translate_llm_key_scope": "host"])], [true, false],
                    "大模型密钥迁移: 按标记判要不要迁")
        // 换地址:旧主机那把记好,新主机没存过就是空,换回去自动填上;别的主机的密钥绝不跟到新地址。
        var ring = TranslationLLMKeyring()
        var current = ring.switching(from: "", to: deepseek, currentKey: "")
        expectEqual(current, "", "大模型密钥: 头一次选一家,没有密钥")
        current = ring.switching(from: deepseek, to: openai, currentKey: "sk-ds")
        expectEqual(current, "", "大模型密钥: 换到没存过的主机是空,不带上一家的")
        current = ring.switching(from: openai, to: deepseek, currentKey: "sk-oa")
        expectEqual(current, "sk-ds", "大模型密钥: 换回去填上那一家自己的")
        expectEqual(ring.switching(from: deepseek, to: custom, currentKey: current), "", "大模型密钥: 改成自填地址也不带走别家的")
        expectEqual(ring.keys, ["api.deepseek.com": "sk-ds", "api.openai.com": "sk-oa"], "大模型密钥: 各主机各存一把")
        // 同一家的大陆站、国际站是两个主机,两把密钥来回切换不串。
        for p in TranslationLLM.presets where p.site == .international {
            guard let twin = TranslationLLM.mainlandTwin(of: p) else { continue }
            var sites = TranslationLLMKeyring()
            _ = sites.switching(from: "", to: twin.endpoint, currentKey: "")
            let toIntl = sites.switching(from: twin.endpoint, to: p.endpoint, currentKey: "sk-cn")
            let toCN = sites.switching(from: p.endpoint, to: twin.endpoint, currentKey: "sk-intl")
            expectEqual([toIntl, toCN, sites.switching(from: twin.endpoint, to: p.endpoint, currentKey: toCN)], ["", "sk-cn", "sk-intl"],
                        "大模型密钥: \(twin.id) 大陆站和国际站各存各的,切换不串")
        }
        expectEqual(TranslationLLMKeyring(keys: ["api.moonshot.cn": "a", "api.moonshot.ai": "b"]).summary.presets, ["kimi", "kimi-intl"],
                    "大模型密钥: debug/state 分得清存的是哪一站")
        expectEqual(ring.key(for: "https://API.OpenAI.com/v1/chat/completions"), "sk-oa", "大模型密钥: 同一主机不分大小写、路径")
        expectEqual(ring.switching(from: custom, to: ollama, currentKey: ""), "", "大模型密钥: 本机地址没有密钥")
        expectEqual(TranslationLLM.isReady(endpoint: ollama, model: "qwen3", key: ring.key(for: ollama)), true, "大模型密钥: 本机地址照旧不要密钥")
        // 地址还没填好时填的那一把跟到接着填的地址上;删掉一个主机的。
        var pending = TranslationLLMKeyring(keys: ["api.openai.com": "sk-oa"])
        expectEqual(pending.switching(from: "", to: custom, currentKey: "sk-typed"), "sk-typed", "大模型密钥: 先填密钥再填地址,密钥归到这个地址")
        expectEqual(pending.keys, ["api.openai.com": "sk-oa", "llm.example.org": "sk-typed"], "大模型密钥: 待归属那格归好后清掉")
        expectEqual(pending.merging(" ", for: openai).keys, ["llm.example.org": "sk-typed"], "大模型密钥: 清空 = 删掉这个主机的")
        expectEqual(pending.merging("sk-x", for: "http://api.openai.com/v1").keys[""], "sk-x", "大模型密钥: 不合规的地址不归到任何主机")
        // 选「自定义」粘了网关的密钥、又选回存过密钥的那一家:那家原来那把不被盖掉,网关那把留在待归属那格。
        var gateway = TranslationLLMKeyring(keys: ["api.openai.com": "sk-real"])
        expectEqual(gateway.switching(from: "", to: openai, currentKey: "sk-gateway"), "sk-real", "大模型密钥: 换回存过密钥的那家,填回那家自己的")
        expectEqual(gateway.keys, ["api.openai.com": "sk-real", "": "sk-gateway"], "大模型密钥: 待归属那把不盖掉新主机已有的")
        // 诊断包:表里预设以外、不在本机的主机名都要打码,待归属那格不算。
        expectEqual(TranslationLLMKeyring(keys: ["api.openai.com": "a", "llm.example.org": "b", "localhost": "c", "": "d", "127.0.0.1": "e",
                                                 "::1": "f", "xn--r8jz45g.jp": "g", "gw.internal": "h"]).redactableHosts,
                    ["gw.internal", "llm.example.org", "xn--r8jz45g.jp"], "大模型密钥: 诊断包收预设以外、不在本机的主机名")
        // 自动开关:凑不齐就关;凑齐了只在用户没手动关过时开;没变化不动。
        expectEqual([TranslationLLM.autoToggle(wasReady: false, ready: true, userOff: false), TranslationLLM.autoToggle(wasReady: false, ready: true, userOff: true),
                     TranslationLLM.autoToggle(wasReady: true, ready: false, userOff: false), TranslationLLM.autoToggle(wasReady: true, ready: false, userOff: true),
                     TranslationLLM.autoToggle(wasReady: true, ready: true, userOff: false), TranslationLLM.autoToggle(wasReady: false, ready: false, userOff: true)],
                    [true, nil, false, false, nil, nil], "大模型自动开关: 手动关过就不再自动开,凑不齐照旧关")
        let fieldsRing = TranslationLLMKeyring(keys: ["api.openai.com": "sk-oa"])
        let migratedFields = fieldsRing.configFields(migrated: true, legacy: "sk-oa")
        expectEqual([migratedFields.keys.sorted() == ["translate_llm_key", "translate_llm_key_scope", "translate_llm_keys"],
                     migratedFields["translate_llm_key_scope"] as? String == "host", migratedFields["translate_llm_key"] as? String == "",
                     migratedFields["translate_llm_keys"] as? [String: String] == ["api.openai.com": "sk-oa"]],
                    [true, true, true, true], "大模型密钥: 迁过的存整张表、打标记、旧键写空")
        let pendingFields = fieldsRing.configFields(migrated: false, legacy: " sk-old ")
        expectEqual([pendingFields.keys.sorted() == ["translate_llm_key"], pendingFields["translate_llm_key"] as? String == "sk-old"],
                    [true, true], "大模型密钥: 钥匙串读不出、没迁成时只写单独一把,不打标记(标记一落盘引擎就不读那一把、也不再迁)")
        let summary = TranslationLLMKeyring(keys: ["api.openai.com": "a", "api.deepseek.com": "b", "llm.example.org": "c"]).summary
        expectEqual(summary.presets, ["deepseek", "openai"], "大模型密钥: debug/state 只报存过的预设")
        expectEqual(summary.custom, 1, "大模型密钥: 预设以外的只报个数")
        // 保险箱:那张表是凭据,只进钥匙串;改了表能看出来。
        let table: [String: Any] = ["translate_llm_keys": ["api.openai.com": "sk-oa"], "translate_llm_key_scope": "host"]
        let parts = CredentialVault.split(table)
        expectEqual(parts.file.keys.sorted(), ["translate_llm_key_scope"], "大模型密钥: 表进保险箱,文件里只留标记")
        expectEqual(CredentialVault.changesKeychainOnly(from: table, to: ["translate_llm_keys": ["api.openai.com": "sk-other"]]), true,
                    "大模型密钥: 表里换了一把算改了只进钥匙串的键")
        expectEqual(CredentialVault.changesKeychainOnly(from: table, to: table), false, "大模型密钥: 表没改不算")
        // 契约:地址只经 setTranslateLLMEndpoint 改,存盘写整张表和标记,旧键写空。
        let store = text(app + "ConfigStore.swift")
        expectEqual(sourceHas(store, "@Published public private(set) var translateLLMEndpoint = \"\""), true,
                    "大模型密钥(契约): 地址只能经 setTranslateLLMEndpoint 改(换地址同时换密钥)")
        expectEqual(sourceHas(sourceBody("public func setTranslateLLMEndpoint(_ value: String)", in: store),
                              "translateLLMKey = translateLLMKeyring.switching(from: translateLLMEndpoint, to: value, currentKey: translateLLMKey)"), true,
                    "大模型密钥(契约): 换地址时密钥换成新主机的那一把")
        expectEqual(sourceHas(sourceBody("private var llmKeyFields: [String: Any] {", in: store),
                              "llmKeyringToSave.configFields(migrated: !llmKeysNeedMigration || vaultContents != nil, legacy: translateLLMKey)"), true,
                    "大模型密钥(契约): 存盘时钥匙串读不出、还没迁成就不打标记")
        expectEqual(sourceHas(sourceBody("public func persistFile() throws", in: store), "fields.merge(llmKeyFields) { _, new in new }")
                    && !store.contains("\"translate_llm_key\": t(translateLLMKey)"), true,
                    "大模型密钥(契约): 存盘写整张表,不再写单独一把")
        expectEqual(sourceHas(sourceBody("public func load()", in: store), "translateLLMKeyring = TranslationLLMKeyring(config: raw, endpoint: translateLLMEndpoint)")
                    && sourceHas(sourceBody("public func load()", in: store), "migrateLLMKeysToHostScope()"), true,
                    "大模型密钥(契约): 读入时归好主机、补存迁移标记")
        let redaction = sourceBody("public var secretsForRedaction: [String: String]", in: store)
        expectEqual(sourceHas(redaction, "for (i, key) in llmKeyringToSave.keys.values.sorted().enumerated() { out[\"translateLLMKeys.\\(i)\"] = key }"), true,
                    "大模型密钥(契约): 诊断包脱敏连别的主机的密钥一起收")
        expectEqual(sourceHas(redaction, "for (i, host) in llmKeyringToSave.redactableHosts.enumerated() { out[\"translateLLMHosts.\\(i)\"] = host }"), true,
                    "大模型密钥(契约): 诊断包脱敏连别的主机名一起收")
        let rows = text(app + "TranslationServiceRows.swift")
        expectEqual(rows.contains("translateLLMEndpoint ="), false, "大模型密钥(契约): 设置行不直接改地址")
        // 契约:改大模型几项存盘失败就换回去、不翻开关;两处自动开关都经 autoToggle;手动开关记进 config。
        let commit = sourceBody("func commitLLM(_ change: () -> Void)", in: rows)
        expectEqual(sourceHas(commit, "guard await config.save() else {\n if config.llmSettings == after { config.restoreLLMSettings(before) }\n return\n }"), true,
                    "大模型设置(契约): 存盘失败换回改之前的样子,不动开关")
        expectEqual(sourceHas(commit, "TranslationLLM.autoToggle(wasReady: wasReady, ready: ready, userOff: config.translateLLMUserOff)")
                    && sourceHas(sourceBody("private func save(_ value: String)", in: rows), "TranslationLLM.autoToggle(wasReady: wasReady, ready: config.translationLLMReady,"),
                    true, "大模型自动开关(契约): 改地址模型名、存密钥两处都看手动关过没有")
        expectEqual(rows.components(separatedBy: "setTranslationEngine(.llm, on:").count - 1, 2, "大模型自动开关(契约): 设置行只有这两处替用户开关大模型")
        expectEqual(sourceHas(sourceBody("private func setOn(_ engine: TranslationEngine, _ on: Bool)", in: text(app + "TranslationEngineRows.swift")),
                              "if engine == .llm { Task { await config.noteTranslateLLMUserToggle(on: on) } }"), true,
                    "大模型自动开关(契约): 手动开关大模型时记下")
        expectEqual(sourceHas(sourceBody("public func persistFile() throws", in: store), "if translateLLMUserOff { fields[TranslationLLM.userOffKey] = true }")
                    && sourceHas(sourceBody("public func load()", in: store), "translateLLMUserOff = raw[TranslationLLM.userOffKey] as? Bool ?? false"), true,
                    "大模型自动开关(契约): 手动关过的标记存进 config、读入时读回")
        expectEqual(sourceHas(rows, ".onChange(of: config.translateLLMEndpoint) {\n guard service == .llm else { return }\n draft = \"\""), true,
                    "大模型密钥(契约): 换了地址丢掉输入到一半的密钥,不存到新主机名下")
    }
}

/// shared/testdata/translate-llm/endpoints.json 的一条,引擎 TestLLMChatEndpoint 读同一份。
private struct LLMEndpointCase: Decodable {
    let endpoint: String
    let chat: String
    let local: Bool
    let keyHost: String
}
