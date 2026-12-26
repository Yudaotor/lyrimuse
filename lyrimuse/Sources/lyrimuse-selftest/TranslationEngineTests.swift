import Foundation
import LyrimuseCore

/// 旧设置迁移的一条样例(shared/testdata/translate-engines/migration.json,引擎单测读同一份)。
private struct TranslationMigrationCase: Decodable {
    struct Legacy: Decodable {
        let lyrics_bergamot_translation: Bool?
        let lyrics_translation_on_device_only: Bool?
        let lyrics_translation_service: String?
    }
    let name: String
    let legacy: Legacy
    let engines: [TranslationEngineEntry]
}

// 「翻译来源」列表:存取、旧设置迁移(跟引擎共用样例)、排序、开关、副标题,以及两侧来源名单和设置读写的对账。
func runTranslationEngineTests() {
    let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func text(_ path: String) -> String { (try? String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    func ids(_ entries: [TranslationEngineEntry]) -> [String] { entries.map { $0.id + ($0.on ? "+" : "-") } }
    let defaults = TranslationEngineList.migrated(bergamot: nil, onDeviceOnly: nil, service: nil)

    do {
        print("\n== 翻译来源: 旧设置迁移 ==")
        let cases = (try? Data(contentsOf: repo.appendingPathComponent("shared/testdata/translate-engines/migration.json")))
            .flatMap { try? JSONDecoder().decode([TranslationMigrationCase].self, from: $0) } ?? []
        expectEqual(cases.count >= 8, true, "迁移: 读得到跟引擎共用的样例(守卫没跑空)")
        for c in cases {
            expectEqual(TranslationEngineList.migrated(bergamot: c.legacy.lyrics_bergamot_translation,
                                                       onDeviceOnly: c.legacy.lyrics_translation_on_device_only,
                                                       service: c.legacy.lyrics_translation_service), c.engines, "迁移: \(c.name)")
        }
        expectEqual(ids(defaults), ["apple+", "microsoft-", "deepl-", "niutrans-", "llm-", "google+", "bergamot-", "mymemory+"],
                    "迁移: 没设置过 = 现在的链,大模型默认关")
    }

    do {
        print("\n== 翻译来源: 存取 ==")
        let raw = #"[{"id":"google","on":true},{"id":"future","on":true},{"id":"Apple","on":false},{"id":"google","on":false}]"#
        let read = (try? JSONDecoder().decode([TranslationEngineEntry].self, from: Data(raw.utf8))) ?? []
        let full = TranslationEngineList.completed(read)
        expectEqual(ids(full), ["google+", "future+", "apple-", "microsoft-", "deepl-", "niutrans-", "llm-", "bergamot-", "mymemory-"],
                    "存取: 顺序和开关照读,重复的去掉,没写到的按关补末尾,不认识的原位留着")
        expectEqual(TranslationEngineList.completed(full), full, "存取: 补全过的再读一遍不变")
        expectEqual((try? JSONEncoder().encode(full)).flatMap { try? JSONDecoder().decode([TranslationEngineEntry].self, from: $0) }, full,
                    "存取: 写出去再读回来一样")
        expectEqual(TranslationEngineList.completed([]).contains(where: \.on), false, "存取: 空列表 = 全关,不回默认")
    }

    do {
        print("\n== 翻译来源: 排序、开关 ==")
        let all = Set(TranslationEngine.allCases)
        expectEqual(ids(TranslationEngineList.moved(defaults, visible: all, from: 5, to: 0)),
                    ["google+", "apple+", "microsoft-", "deepl-", "niutrans-", "llm-", "bergamot-", "mymemory+"], "排序: Google 挪到 Apple 前面")
        var withUnknown = defaults
        withUnknown.insert(.init(id: "future", on: true), at: 1)
        expectEqual(ids(TranslationEngineList.moved(withUnknown, visible: all.subtracting([.bergamot]), from: 6, to: 0)),
                    ["mymemory+", "future+", "apple+", "microsoft-", "deepl-", "niutrans-", "llm-", "bergamot-", "google+"],
                    "排序: 列不出来的和不认识的原位不动")
        expectEqual(TranslationEngineList.moved(defaults, visible: all, from: 0, to: 8), defaults, "排序: 越界不动")
        expectEqual(ids(TranslationEngineList.setting(defaults, .google, on: false)),
                    ["apple+", "microsoft-", "deepl-", "niutrans-", "llm-", "google-", "bergamot-", "mymemory+"], "开关: 只动这一项,位置不变")
    }

    do {
        print("\n== 翻译来源: 非中文界面收起小牛 ==")
        func listed(_ e: TranslationEngine, chineseUI: Bool, on: Bool = false, hasKey: Bool = false) -> Bool {
            TranslationEngineList.listed(e, chineseUI: chineseUI, on: on, hasKey: hasKey)
        }
        expectEqual([listed(.niutrans, chineseUI: true), listed(.niutrans, chineseUI: false)], [true, false],
                    "收起: 小牛没开、没填密钥时,中文界面列出、非中文界面收起")
        expectEqual([listed(.niutrans, chineseUI: false, on: true), listed(.niutrans, chineseUI: false, hasKey: true)], [true, true],
                    "收起: 非中文界面里开着或填过密钥的小牛照常列出")
        expectEqual(TranslationEngine.allCases.filter { !listed($0, chineseUI: false) }, [.niutrans],
                    "收起: 非中文界面只收起小牛,别家不受影响")
        let hidden = Set(TranslationEngine.allCases).subtracting([.niutrans])
        expectEqual(ids(TranslationEngineList.moved(defaults, visible: hidden, from: 3, to: 0)),
                    ["llm-", "apple+", "microsoft-", "niutrans-", "deepl-", "google+", "bergamot-", "mymemory+"],
                    "收起: 收起的小牛在拖动排序时原位不动")
    }

    do {
        print("\n== 翻译来源: 歌词去哪儿 ==")
        expectEqual(([[], [.apple], [.bergamot, .apple], [.apple, .google], [.google, .apple], [.deepl], [.google, .deepl]] as [[TranslationEngine]]).map { TranslationEngineList.reach($0) },
                    [.none, .localOnly, .localOnly, .mixed, .mixed, .online, .online], "去向: 全关 / 只有本机 / 本机在前 / 联网在前都算混合 / 只有联网")
        expectEqual(TranslationEngine.allCases.filter(\.isLocal), [.apple, .bergamot], "去向: 一定在本机的只有两家")
        let local = "http://localhost:11434/v1", cloud = "https://api.openai.com/v1"
        expectEqual([TranslationEngine.llm.isLocal(llmEndpoint: local), TranslationEngine.llm.isLocal(llmEndpoint: cloud),
                     TranslationEngine.llm.isLocal(llmEndpoint: ""), TranslationEngine.google.isLocal(llmEndpoint: local),
                     TranslationEngine.apple.isLocal(llmEndpoint: cloud)], [true, false, false, false, true], "去向: 大模型看地址,别家不受影响")
        expectEqual([[.apple, .llm], [.llm, .google]].map { TranslationEngineList.reach($0, isLocal: { $0.isLocal(llmEndpoint: local) }) },
                    [.localOnly, .mixed], "去向: 发往本机的大模型算本机")
        expectEqual(TranslationEngineList.reach([.apple, .llm], isLocal: { $0.isLocal(llmEndpoint: cloud) }), .mixed, "去向: 发往云端的大模型算联网")
        expectEqual(TranslationEngine.allCases.compactMap(\.keyService), TranslationService.allCases, "密钥: 要密钥的几家都在列表里,没有漏")
    }

    do {
        print("\n== 翻译来源: 跟引擎、设置读写对账 ==")
        let engine = text("lyrimuse-engine/translate_engines.go"), keys = text("lyrimuse-engine/translate_userkey.go")
        expectEqual(TranslationEngine.allCases.filter { !(engine + keys).contains("= \"\($0.rawValue)\"") }, [], "对账: 引擎认得每个来源")
        let order = sourceBody("var translationEngineDefaultOrder = []string{", in: engine)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .compactMap { token -> String? in
                for prefix in ["translationEngine", "userKeyService"] where token.hasPrefix(prefix) && token.count > prefix.count {
                    return token.dropFirst(prefix.count).lowercased()
                }
                return nil
            }.filter { $0 != "defaultorder" }
        expectEqual(order, TranslationEngine.allCases.map(\.rawValue), "对账: 默认顺序两侧一致")
        let store = text("lyrimuse/Sources/lyrimuse/Settings/FeatureSettingsStore.swift")
        expectEqual(text("lyrimuse-engine/features.go").contains("json:\"lyrics_translation_engines,")
                    && store.contains("case lyricsTranslationEngines = \"lyrics_translation_engines\""), true, "对账: 键名两侧一致")
        let snapshot = sourceBody("private var currentSnapshot: FeatureFlagsFile {", in: store)
        expectEqual([snapshot.contains("lyricsTranslationEngines: translationEngines"), snapshot.contains("lyricsBergamotTranslation:"),
                     snapshot.contains("lyricsTranslationOnDeviceOnly:"), snapshot.contains("lyricsTranslationService:")],
                    [true, true, true, false], "迁移(契约): 写盘写列表,另照列表写「只用本机翻译」「Bergamot」两个旧键的推导值(装回旧版时隐私开关不丢),选中的服务那个旧键不写")
        expectEqual([snapshot.contains("lyricsBergamotTranslation: effectiveBergamotTranslation"),
                     snapshot.contains("lyricsTranslationOnDeviceOnly: effectiveTranslationOnDeviceOnly")], [true, true],
                    "迁移(契约): 旧键写的是按列表算出来的值,不是读进来的旧值")
        expectEqual(sourceHas(store, "translationEngines = f.lyricsTranslationEngines.map(TranslationEngineList.completed)\n?? TranslationEngineList.migrated("), true,
                    "迁移(契约): 有列表就不看旧键")
        let rows = text("lyrimuse/Sources/lyrimuse/Settings/TranslationEngineRows.swift")
        expectEqual(sourceHas(rows, "if on, let service = engine.keyService,\nengine == .llm ? !config.translationLLMReady : engine.needsKey && config.translationKey(service).isEmpty {"), true,
                    "密钥(契约): 必须填密钥的没填、大模型没填好时开不了,改成展开填写区")
        expectEqual([sourceHas(rows, ".id(engine.needsSetup ? model.keyRequests : 0)"),
                     sourceHas(rows, "SettingsTagBadge(text: engine.isLocal(llmEndpoint: config.translateLLMEndpoint)")], [true, true],
                    "大模型(契约): 开关点不开时换新的回到关;「本机 / 联网」看地址")
        let featureStore = sourceBody("func isTranslationEngineOn(_ engine: TranslationEngine) -> Bool {", in: store)
        expectEqual(sourceHas(featureStore, "if engine == .llm { return ConfigStore.shared.translationLLMReady }"), true,
                    "大模型(契约): 没填好时算关,跟引擎跳过它一致")
        let unit = sourceBody("private func unit(_ engine: TranslationEngine, index: Int, engines: [TranslationEngine]) -> some View {", in: rows)
        expectEqual([unit.contains("TranslationServiceKeyPanel(service: service)"), unit.contains("attachment(engine)"),
                     unit.contains("sourceSpan: drag.sourceSpan")], [true, true, true],
                    "行内展开(契约): 密钥区、下载入口挂在本行下面,跟着本行挪,让位按被拖那段的高度")
        let card = sourceBody("private var translationCard: some View {", in: text("lyrimuse/Sources/lyrimuse/SettingsView.swift"))
        expectEqual([sourceHas(rows, "if let service = keyPanel {"), card.contains("LanguagePackSection()"), card.contains("BergamotModelSection()")],
                    [false, false, false], "行内展开(契约): 列表底下不再统一放密钥区和两个下载入口")
        let pack = text("lyrimuse/Sources/lyrimuse/Settings/LanguagePackRow.swift")
        let bergamot = text("lyrimuse/Sources/lyrimuse/Settings/BergamotModelSection.swift")
        let packBody = sourceBody("var body: some View {", in: sourceBody("struct LanguagePackSection: View {", in: pack))
        let bergamotBody = sourceBody("var body: some View {", in: bergamot)
        expectEqual([sourceHas(rows, "attachmentToggle(engine, on: true)") && sourceHas(rows, "attachmentToggle(engine, on: false)"),
                     sourceHas(packBody, "Color.clear.frame(height: 0)\nif store.expanded {\nCardDivider()"),
                     sourceHas(bergamotBody, "Color.clear.frame(height: 0)\nif store.expanded {\nCardDivider()"),
                     sourceHas(sourceBody("private func attachment(_ engine: TranslationEngine) -> some View {", in: rows), "CardDivider()"),
                     sourceHas(pack, "@State private var expanded"), sourceHas(bergamot, "chevron.right")],
                    [true, true, true, false, false, false],
                    "下载段收起(契约): 语言包和模型段平时收着,只由那一行的下载按钮开合;收着时视图仍在(刷新和下载照常),不再有自带的折叠箭头")
        let toggle = sourceBody("private struct DownloadPanelToggle: View {", in: rows)
        expectEqual([sourceHas(toggle, ".buttonStyle(.glassIcon(isOpen: isOpen))"),
                     sourceHas(toggle, "needsDownload ? AnyShapeStyle(Color.orange)"),
                     sourceHas(rows, "needsDownload: isEngineOn && readiness.ready == 0"), sourceHas(pack, "var needsDownload: Bool { hasLoaded && installedCount == 0 }")],
                    [true, true, true, true], "下载段收起(契约): 按钮同钥匙的样式,开着却一个都没下载时标橙")
        let search = sourceBody("private func openForSearch() {", in: rows)
        expectEqual([sourceHas(search, "highlightedTitles.contains(L10n.t(\"Bergamot 翻译模型\"))"),
                     sourceHas(search, "highlightedTitles.contains(L10n.t(\"翻译语言包\"))"),
                     sourceHas(rows, ".onChange(of: highlightedTitles) { _, _ in openForSearch() }")],
                    [true, true, true], "下载段收起(契约): 设置搜索点名哪一段就展开哪一段")
        expectEqual(sourceHas(rows, "if drag != nil, frames.mapValues(\\.height) != rowFrames.mapValues(\\.height) { drag = nil }"), true,
                    "下载段收起(契约): 拖动中某一段变了高度就放掉开拖时的快照")
        expectEqual([TranslationEngine.google.keyService, TranslationEngine.apple.keyService], [.google, nil], "密钥: Google 行有钥匙")
        expectEqual(TranslationEngine.allCases.filter(\.needsKey), [.microsoft, .deepl, .niutrans], "密钥: Google 不填密钥也能开")
        expectEqual(TranslationEngine.allCases.filter(\.needsSetup), [.microsoft, .deepl, .niutrans, .llm], "密钥: 大模型要填好才能开")
        let settingsView = text("lyrimuse/Sources/lyrimuse/SettingsView.swift")
        let panel = text("lyrimuse/Sources/lyrimuse/MenuBar/MenuBarPanelQuickSettings.swift")
        expectEqual([sourceHas(rows, "self == .mixed ? nil : summary"),
                     sourceHas(settingsView, "subtitle: features.translationReach.settingsPageSubtitle"),
                     sourceHas(panel, "help: features.translationReach.summary")], [true, true, true],
                    "总开关副标题(契约): 设置页混合时不写副标题,菜单栏面板仍用 summary")
        let telemetry = text("lyrimuse/Sources/lyrimuse/Settings/FeatureSettingsStore+Telemetry.swift")
        expectEqual([sourceHas(telemetry, "translationEngines.first { $0.on && $0.engine?.needsSetup == true }?.id ?? \"off\""),
                     sourceHas(telemetry, "$0.on && $0.engine?.isLocal(llmEndpoint: endpoint) == false")], [true, true],
                    "遥测(契约): 翻译服务只报要自己填的几家,Google 默认开着不报成 google;本机的大模型不算联网")
    }

    do {
        print("\n== 翻译来源: 台语歌只交大模型 ==")
        let waits = { (language: PreviewSongLanguage, target: String, llmOn: Bool) in
            TranslationEngineList.dialectWaitsForLLM(songLanguage: language, target: target, llmOn: llmOn)
        }
        expectEqual([waits(.hokkien, "zh", false), waits(.hokkien, "zh-hant", false), waits(.hokkien, "zh", true),
                     waits(.hokkien, "en", false), waits(.cantonese, "zh", false), waits(.other, "zh", false)],
                    [true, true, false, false, false, false], "方言: 台语歌译成中文、大模型没开好时才算等大模型")
        let engine = text("lyrimuse-engine/translate_dialect.go")
        let manager = text("lyrimuse/Sources/lyrimuse/LyricsManager/LyricsManagerView.swift")
        expectEqual([sourceHas(engine, "songLanguageHokkien:   {userKeyServiceLLM},"),
                     sourceHas(manager, "llmOn: features.isTranslationEngineOn(.llm)) {"),
                     sourceHas(manager, "return L10n.t(\"闽南语歌词需用大模型翻译\")")], [true, true, true],
                    "方言(契约): 引擎台语只交大模型,歌词管理按同一条件换「原文 + 译文」灰掉时的说明")
    }
}
