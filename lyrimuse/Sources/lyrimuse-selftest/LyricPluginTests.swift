import Foundation
import LyrimuseCore

// 自定义歌词来源(14 章「自定义歌词来源」、09 章插件来源):features 里 `lyric_plugins` 的读写、App 装插件写的 meta.json
// 过引擎把关、来源名怎么显示、失败原因跟引擎对拍、遥测和诊断包里不带插件信息。

private typealias B = LyricPluginBanner
private typealias Entry = LyricPluginStatusFile.Entry
private typealias P = LyricPluginPriority
private typealias S = LyricPluginsSummary

@MainActor
func runLyricPluginTests() {
    lyricPluginFeaturesRoundTrip()
    lyricPluginIndependentSetting()
    lyricPluginPriorityOrder()
    lyricPluginDisplayNames()
    lyricPluginFailureReasons()
    lyricPluginPrivacy()
    lyricPluginEngineGate()
    lyricPluginLimitNames()
    lyricPluginReportFieldTypes()
    lyricPluginTestReportEngineShape()
    lyricPluginPageDropsPendingSheet()
    lyricPluginScratchFiles()
    lyricPluginScratchWiring()
    lyricPluginEnableLimit()
    lyricPluginConsentLines()
    lyricPluginGuideLink()
    lyricPluginRemovalCleanup()
    lyricPluginAutoDisable()
    lyricPluginSourcesEntry()
    lyricPluginListPage()
    lyricPluginSourceGrid()
    lyricPluginSettingsModel()
    lyricPluginSettingsWiring()
    lyricPluginFolderModel()
    lyricPluginFolderWiring()
    lyricPluginPanelsMatchListPage()
    lyricPluginIcons()
}

/// 凭据读写真起 `/usr/bin/security`、读写临时钥匙串,几十次子进程基本都在等:单独一组,跟上面那组的计算并行。
@MainActor
func runLyricPluginSecretTests() {
    lyricPluginSecretStore()
}

private let lyricPluginRepoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

/// 同一个文件读一次就记住(目录文件十几 MB,好几段都要读)。只在主线程上用。
private func lyricPluginRepoText(_ path: String) -> String {
    if let hit = lyricPluginRepoTexts[path] { return hit }
    let text = (try? String(contentsOfFile: lyricPluginRepoRoot.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
    lyricPluginRepoTexts[path] = text
    return text
}

nonisolated(unsafe) private var lyricPluginRepoTexts: [String: String] = [:]

/// 跟 App 的 FeatureFlagsFile 同一个键、同一种类型,写盘走同一条路(编码 → 字典 → `JSONConfigDocument.merging`)。
private struct LyricPluginFeaturesProbe: Codable {
    var lyricPlugins: LyricPluginsSetting?
    enum CodingKeys: String, CodingKey { case lyricPlugins = "lyric_plugins" }
}

private func lyricPluginMerged(_ original: Data, mutate: (inout LyricPluginFeaturesProbe) -> Void) -> (raw: [String: Any], bytes: Data)? {
    guard case .success(let raw) = JSONConfigDocument.parseObject(original),
          let rawData = try? JSONConfigDocument.serialize(raw),
          var probe = try? JSONDecoder().decode(LyricPluginFeaturesProbe.self, from: rawData) else { return nil }
    mutate(&probe)
    guard let encoded = try? JSONEncoder().encode(probe),
          let fields = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any] else { return nil }
    let doc = JSONConfigDocument(url: URL(fileURLWithPath: "/dev/null"), raw: raw, state: .loaded)
    let merged = doc.merging(fields: fields, knownKeys: ["lyric_plugins"])
    guard let bytes = try? JSONConfigDocument.serialize(merged) else { return nil }
    return (merged, bytes)
}

private func lyricPluginFeaturesRoundTrip() {
    // 名单改完写回:别的顶层键、`lyric_plugins` 里不认识的子键原样留着;两侧都不读的旧键 enabled 顺手去掉。
    let withPlugins = Data(#"""
    {"album_prefetch": false, "future_key": {"a": [1, 2.5, "x"]},
     "lyric_plugins": {"enabled": false, "future_sub": {"n": 3, "f": 0.25, "s": "y"}, "plugins": ["com.example.one", 7, "com.example.one"]}}
    """#.utf8)
    if let (merged, _) = lyricPluginMerged(withPlugins, mutate: { probe in
        probe.lyricPlugins?.setOn("com.example.two", true)
    }) {
        let section = merged["lyric_plugins"] as? [String: Any]
        expectEqual(section?["enabled"] == nil, true, "自定义来源: 改名单时去掉旧的 enabled 键")
        expectEqual(section?["plugins"] as? [String], ["com.example.one", "com.example.two"],
                    "自定义来源: 名单写回(非字符串项丢掉、重复去掉、新开的排在后面)")
        let futureSub = section?["future_sub"] as? [String: Any]
        expectEqual(futureSub?["n"] as? Int, 3, "自定义来源: 不认识的子键原样保留(整数)")
        expectEqual(futureSub?["f"] as? Double, 0.25, "自定义来源: 不认识的子键原样保留(小数)")
        expectEqual(futureSub?["s"] as? String, "y", "自定义来源: 不认识的子键原样保留(字符串)")
        expectEqual((merged["future_key"] as? [String: Any]).flatMap { try? JSONConfigDocument.serialize($0) }
                        .flatMap { String(data: $0, encoding: .utf8) }?.filter { !$0.isWhitespace },
                    #"{"a":[1,2.5,"x"]}"#, "自定义来源: 别的顶层键原样保留")
        expectEqual(merged["album_prefetch"] as? Bool, false, "自定义来源: 已有设置不受影响")
    } else {
        expectEqual(true, false, "自定义来源: features 往返样本解不开")
    }

    // 没开过的旧文件(没有 lyric_plugins 键)读了再写,逐字节不变。
    let legacyObject: [String: Any] = ["album_prefetch": true, "lyrics_sources": ["lrclib", "netease"], "future_key": ["k": 1]]
    if let legacy = try? JSONConfigDocument.serialize(legacyObject),
       let (merged, bytes) = lyricPluginMerged(legacy, mutate: { _ in }) {
        expectEqual(merged["lyric_plugins"] == nil, true, "自定义来源: 旧文件写回不凭空加 lyric_plugins")
        expectEqual(bytes, legacy, "自定义来源: 旧文件读了再写逐字节不变")
    } else {
        expectEqual(true, false, "自定义来源: 旧文件样本解不开")
    }

    // 没有总开关:有没有来源开着只看名单,enabled 写什么都不读(引擎 features.go resolveLyricPlugins 同一条);不是对象的
    // 写法改写时换成对象。
    func setting(_ json: String) -> LyricPluginsSetting? {
        try? JSONDecoder().decode(LyricPluginsSetting.self, from: Data(json.utf8))
    }
    let legacyOff = setting(#"{"enabled": false, "plugins": ["com.example.one"]}"#)
    expectEqual(legacyOff?.anyOn, true, "自定义来源: 旧数据 enabled 为 false 而名单里有来源,按来源自己的开关算开着")
    expectEqual(legacyOff?.isOn("com.example.one"), true, "自定义来源: 旧数据里名单上的那个来源开着")
    expectEqual(legacyOff?.raw.objectValue?["enabled"], .bool(false), "自定义来源: 只读不写时旧键原样留着")
    expectEqual(setting(#"{"enabled": true}"#)?.anyOn, false, "自定义来源: 旧数据 enabled 为 true 而名单是空的,不算有来源开着")
    expectEqual(setting(#"{"enabled": true, "plugins": []}"#)?.anyOn, false, "自定义来源: 名单是空数组不算有来源开着")
    expectEqual(setting(#"{"plugins": "com.example.one"}"#)?.pluginIDs, [], "自定义来源: plugins 不是数组当空")
    expectEqual(LyricPluginsSetting().anyOn, false, "自定义来源: 什么都没有时没有来源开着")
    var notObject = setting(#"true"#) ?? LyricPluginsSetting()
    expectEqual(notObject.anyOn, false, "自定义来源: 整段不是对象算一个都没开")
    notObject.setOn("com.example.one", true)
    expectEqual(notObject.raw, .object(["plugins": .array([.string("com.example.one")])]), "自定义来源: 不是对象时改写成对象")
    var retired = setting(#"{"enabled": false, "plugins": ["com.example.one"], "independent": ["com.example.one"]}"#) ?? LyricPluginsSetting()
    retired.setIndependent("com.example.one", false)
    expectEqual(retired.raw, .object(["plugins": .array([.string("com.example.one")])]), "自定义来源: 去掉一个子键时旧的 enabled 键一并去掉")
    expectEqual(LyricPluginsSetting.retiredMasterKey, "enabled", "自定义来源: 旧键的名字")
    var toggled = LyricPluginsSetting()
    toggled.setOn("com.example.one", true)
    toggled.setOn("com.example.two", true)
    toggled.setOn("com.example.one", false)
    expectEqual(toggled.pluginIDs, ["com.example.two"], "自定义来源: 关掉一个只从名单里拿掉它")

    // App 那份 FeatureFlagsFile:可选、键名一致,读进来原样存,没有时不补默认值。
    let store = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/FeatureSettingsStore.swift")
    expectEqual(sourceHas(store, "var lyricPlugins: LyricPluginsSetting?"), true, "自定义来源: FeatureFlagsFile 的这一项是可选的")
    expectEqual(sourceHas(store, #"case lyricPlugins = "lyric_plugins""#), true, "自定义来源: features 键名是 lyric_plugins")
    expectEqual(sourceHas(store, "lyricPlugins = f.lyricPlugins"), true, "自定义来源: 读盘原样存、不补默认值")
    expectEqual(sourceHas(store, "lyricPlugins: lyricPlugins,"), true, "自定义来源: 写盘原样写、没有就不写")
    let engineFeatures = lyricPluginRepoText("lyrimuse-engine/features.go")
    expectEqual(engineFeatures.contains(#"json:"lyric_plugins"#), true, "自定义来源: 引擎读的也是 lyric_plugins")
    // 两侧都没有总开关:App 不留读它的属性,引擎解设置时不读 enabled,干不干活看名单。
    expectEqual(sourceHas(store, "public var anyLyricPluginOn: Bool { lyricPlugins?.anyOn ?? false }"), true, "自定义来源: App 只问有没有来源开着")
    expectEqual(store.contains("lyricPluginsEnabled"), false, "自定义来源: App 没有总开关这个属性")
    let resolve = sourceBody("func resolveLyricPlugins(raw json.RawMessage) lyricPluginSettings {", in: engineFeatures)
    expectEqual(resolve.contains(#"json:"enabled""#) || resolve.contains("Enabled"), false, "自定义来源: 引擎解 lyric_plugins 时不读 enabled")
    expectEqual(sourceHas(engineFeatures, "func (s lyricPluginSettings) anyOn() bool { return len(s.On) > 0 }"), true,
                "自定义来源: 引擎问的也是有没有开着的插件")
    expectEqual(sourceHas(lyricPluginRepoText("lyrimuse-engine/pluginloader.go"), "if !settings.anyOn() {"), true,
                "自定义来源: 引擎的总管干不干活只看有没有开着的插件")
}

private func lyricPluginIndependentSetting() {
    // 「独立来源」的声明存在 lyric_plugins.independent:只动这一个子键,开关名单和别的子键原样;一个都没有时不留空数组。
    let original = Data(#"""
    {"lyric_plugins": {"future_sub": 1, "plugins": ["com.example.one"], "independent": ["com.example.gone", 3, "com.example.gone"]}}
    """#.utf8)
    if let (merged, _) = lyricPluginMerged(original, mutate: { probe in
        probe.lyricPlugins?.setIndependent("com.example.one", true)
    }) {
        let section = merged["lyric_plugins"] as? [String: Any]
        expectEqual(section?["independent"] as? [String], ["com.example.gone", "com.example.one"], "独立来源: 名单写回(非字符串项丢掉、重复去掉)")
        expectEqual(section?["plugins"] as? [String], ["com.example.one"], "独立来源: 不动开关名单")
        expectEqual(section?["future_sub"] as? Int, 1, "独立来源: 不认识的子键原样保留")
    } else {
        expectEqual(true, false, "独立来源: features 往返样本解不开")
    }
    var setting = LyricPluginsSetting()
    expectEqual(setting.isIndependent("com.example.one"), false, "独立来源: 默认关")
    setting.setOn("com.example.one", true)
    setting.setIndependent("com.example.one", true)
    setting.setOn("com.example.one", false)
    expectEqual(setting.isIndependent("com.example.one"), true, "独立来源: 停用来源不动它的声明")
    setting.setIndependent("com.example.one", false)
    expectEqual(setting.raw, .object(["plugins": .array([])]), "独立来源: 最后一个关掉后不留空数组")
    // 没碰过这个开关的文件,关一个本来就不在名单里的不凭空加键。
    var untouched = LyricPluginsSetting(raw: .object(["enabled": .bool(true)]))
    untouched.setIndependent("com.example.one", false)
    expectEqual(untouched.raw, .object(["enabled": .bool(true)]), "独立来源: 没碰过的文件不凭空加 independent")

    // 引擎读同一个子键;移除来源时一并清掉,更新脚本(install)不碰它。
    expectEqual(sourceHas(lyricPluginRepoText("lyrimuse-engine/features.go"), "Independent []json.RawMessage `json:\"independent\"`"), true,
                "独立来源: 引擎读的也是 independent")
    let store = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    let remove = sourceBody("func remove(_ id: String, purge: Bool) async", in: store)
    expectEqual(sourceHas(remove, "setting.setIndependent(id, false)"), true, "独立来源: 移除来源时清掉声明")
    expectEqual(sourceHas(remove, "setting.isOn(id) || setting.isIndependent(id)"), true, "独立来源: 停用着、只带声明的来源移除时也清")
    let install = sourceBody("func install(script: Data, validation: LyricPluginValidation, sourceURL: String? = nil, fromUpdateCheck: Bool = false) throws", in: store)
    expectEqual(install.contains("ndependent"), false, "独立来源: 添加、更新脚本不动声明")
    let page = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    expectEqual(sourceHas(page, "Binding(get: { store.isIndependent(plugin.id) }, set: { store.setIndependent(plugin.id, $0) })"), true,
                "独立来源: 详情面板的开关读写设置里的声明")
}

private func lyricPluginPriorityOrder() {
    // 没排进顺序表的来源接在表的末尾、按来源名排(引擎对没排进表里的来源是登记的先后 = 目录名的先后);表里已有的不动。
    let order = ["kugou", "plugin:com.example.ranked", "player_local", "qq"]
    expectEqual(P.appendingMissing(order, sources: ["plugin:org.example.z", "plugin:com.example.ranked", "plugin:com.example.a", "plugin:org.example.z"]),
                order + ["plugin:com.example.a", "plugin:org.example.z"], "顺序表: 没排的接在末尾、按来源名排、不重复")
    expectEqual(P.appendingMissing(order, sources: []), order, "顺序表: 没有要补的原样返回")
    expectEqual(P.appendingMissing([], sources: ["plugin:b.b", "plugin:a.a"]), ["plugin:a.a", "plugin:b.b"], "顺序表: 空表也照来源名排")
    expectEqual(P.removing(order, source: "plugin:com.example.ranked"), ["kugou", "player_local", "qq"], "顺序表: 移除来源时去掉它那一项")
    expectEqual(P.removing(order, source: "plugin:com.example.gone"), order, "顺序表: 表里没有的来源不动别的")

    // App 接线:顺序表的一项认 plugin:<id>、落盘成同一个名字;列表只列设置里开着的来源;挪动前先把显示着的来源写进表;
    // 移除来源时清掉;遥测比较不带自定义来源那几项。
    let store = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/FeatureSettingsStore.swift")
    expectEqual(sourceHas(store, "} else if let id = LyricPluginSource.pluginID(rawValue), LyricPluginSource.isValidID(id) {\nself = .plugin(id)"), true,
                "顺序表: 一项认 plugin:<合规的 id>")
    expectEqual(sourceHas(store, "case .plugin(let id): return LyricPluginSource.sourceName(id: id)"), true, "顺序表: 落盘成来源名")
    expectEqual(sourceHas(store, "case .plugin(let id): return pluginIDs.contains(id)"), true, "顺序表: 自定义来源只在该出现时可见")
    let move = sourceBody("func moveLyricsPriorityEntry(_ entry: LyricsPriorityEntry, toVisibleIndex to: Int, pluginIDs: [String]) -> Bool", in: store)
    expectEqual(sourceHas(move, "let completed = Self.completedLyricsPriorityOrder(lyricsPriorityOrder, pluginIDs: pluginIDs)")
                && sourceHas(move, "lyricsPriorityOrder = ReorderDrag.moved(completed,"), true, "顺序表: 挪动前先把显示着的自定义来源写进表")
    let plugins = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    let ids = sourceBody("var priorityListIDs: [String]", in: plugins)
    expectEqual(sourceHas(ids, "installed.map(\\.id).filter { isOn($0) }") && !ids.contains("guard"), true, "顺序表: 列装着、自己开着的来源,没有别的闸")
    expectEqual(ids.contains("isAutoDisabled") || ids.contains("rowState") || ids.contains("status"), false,
                "顺序表: 该不该有一行只看设置,不等引擎的状态文件(第一个来源刚开那几秒不闪)")
    expectEqual(sourceHas(sourceBody("func remove(_ id: String, purge: Bool) async", in: plugins), "features.lyricsPriorityOrder.removeAll { $0 == .plugin(id) }"), true,
                "顺序表: 移除来源时去掉它那一项")
    let telemetry = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/FeatureSettingsStore+Telemetry.swift")
    expectEqual(sourceHas(telemetry, #"("lyricsPriorityOrder", effectiveBuiltinLyricsPriorityOrder),"#)
                && sourceHas(telemetry, "TelemetryLyricsOrder.comparable(lyricsPriorityOrder.filter { $0.pluginID == nil }.map(\\.rawValue), defaultOrder: LyricsPriorityEntry.defaultOrder.map(\\.rawValue))"), true,
                "顺序表: 遥测比较不带自定义来源那几项")
    let page = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/SettingsView.swift")
    let tile = sourceBody("private func lyricPluginPriorityTile(_ id: String) -> some View", in: page)
    expectEqual(sourceHas(tile, "LyricPluginSourceCheckbox(plugin: plugin) LyricPluginCustomBadge()") && !tile.contains("Toggle"), true,
                "顺序表: 自定义来源那一行是跟格子同一颗勾(勾掉落到「未启用的来源」里)和「自定义」小标")
    expectEqual(sourceHas(tile, "let note = lyricPluginStore.priorityListNote(id)") && sourceHas(tile, "Text(verbatim: note)"), true,
                "顺序表: 开着却没参加匹配的来源在行里写明原因")
    expectEqual(sourceHas(tile, ".layoutPriority("), false, "顺序表: 名字和原因同一个布局优先级,行窄时各自截断")
    // 引擎那头:表里留着合规的插件来源名,登记着的才占名次。
    let engine = lyricPluginRepoText("lyrimuse-engine/features.go")
    expectEqual(sourceHas(engine, "if (slices.Contains(defaults, s) || purgeablePluginSource(s)) && !slices.Contains(out, s) {"), true,
                "顺序表: 引擎的顺序表留下合规的插件来源名")
}

private func lyricPluginDisplayNames() {
    let names = ["com.example.named": "  Example Lyrics  ", "com.example.blank": " "]
    func shown(_ source: String) -> String? {
        LyricPluginSource.displayName(source, names: names, deletedLabel: "DELETED")
    }
    expectEqual(shown("plugin:com.example.named"), "Example Lyrics", "来源名: 插件来源显示插件名字(去掉首尾空白)")
    expectEqual(shown("plugin:com.example.blank"), "com.example.blank", "来源名: 名字是空的回落显示 id")
    expectEqual(shown("plugin:com.example.gone"), "DELETED", "来源名: 已删掉的插件显示「已删除」")
    expectEqual(shown("plugin:"), "DELETED", "来源名: 没有 id 的插件来源名也不原样露出")
    expectEqual(shown("lrclib"), nil, "来源名: 内置来源不归这里管")
    expectEqual(LyricPluginSource.pluginID("plugin:com.example.named"), "com.example.named", "来源名: 取 id")
    expectEqual(LyricPluginSource.sourceName(id: "com.example.named"), "plugin:com.example.named", "来源名: 拼来源名")
    expectEqual(LyricPluginSource.isValidID("com.example.named"), true, "插件 id: 反向域名合规")
    expectEqual(LyricPluginSource.isValidID("Com.Example"), false, "插件 id: 不许大写")
    expectEqual(LyricPluginSource.isValidID("example"), false, "插件 id: 至少一个点")
    expectEqual(LyricPluginSource.isValidID("com.example.-x"), false, "插件 id: 段首不许短横线")

    // 插件目录里读名字:meta.json 有名字用名字,没有名字或 meta 坏了回落 id。
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-plugins-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let dir = LyricPluginDirectory(root: root)
    func put(_ id: String, meta: String?) {
        let d = dir.directory(id)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try? Data("module.exports = {}".utf8).write(to: d.appendingPathComponent(LyricPluginDirectory.scriptName))
        if let meta { try? Data(meta.utf8).write(to: d.appendingPathComponent(LyricPluginDirectory.metaName)) }
    }
    put("com.example.named", meta: #"{"sha256": "00", "hosts": [], "name": "Example Lyrics"}"#)
    put("com.example.nameless", meta: #"{"sha256": "00", "hosts": []}"#)
    put("com.example.broken", meta: "{")
    let read = dir.names()
    expectEqual(read["com.example.named"], "Example Lyrics", "来源名: 从 meta.json 读名字")
    expectEqual(read["com.example.nameless"], "com.example.nameless", "来源名: meta.json 没写名字回落 id")
    expectEqual(read["com.example.broken"], "com.example.broken", "来源名: meta.json 坏了回落 id")

    // 歌词管理「来源」筛选按原始来源名区分选项:显示名会重名(几个已删除的自定义来源)。
    let manager = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/LyricsManager/LyricsManagerView.swift")
    expectEqual(sourceHas(manager, #"case .named(let s): return "named:" + s"#), true, "来源筛选: 选项 id 用原始来源名")
    expectEqual(sourceHas(manager, "var id: String { label }"), false, "来源筛选: 选项 id 不用显示名")
}

private func lyricPluginFailureReasons() {
    // 引擎 lyrictwostage.go 里会显示出来的三个失败原因(plugin_rate_limited 只给补查轮看、不显示),App 每个都有说法。
    let engine = lyricPluginRepoText("lyrimuse-engine/lyrictwostage.go")
    let engineCodes = engine.split(separator: "\n").compactMap { line -> String? in
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("twoStageFailure"), let start = t.range(of: "= \"") else { return nil }
        let rest = t[start.upperBound...]
        return rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
    }
    let shown = engineCodes.filter { $0 != "plugin_rate_limited" }
    expectEqual(Set(shown), ["plugin_needs_setup", "plugin_auth_failed", "plugin_error"], "失败原因: 引擎报给 App 的插件失败码")
    let app = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/LyricSourceFailureReason.swift")
    for code in shown {
        expectEqual(sourceHas(app, "case \"\(code)\":"), true, "失败原因: App 认得 \(code)")
    }
    let catalog = lyricPluginRepoText("lyrimuse/Localization/Localizable.xcstrings")
    for key in ["脚本尚未完成配置（地址或令牌），请按脚本说明填写", "服务拒绝了脚本的凭据，请检查令牌或账号",
                "脚本运行出错，本次未能查询，可在「实验室 › 自定义歌词来源」中测试"] {
        expectEqual(sourceHas(app, "L10n.t(\"\(key)\")"), true, "失败原因: 文案「\(key.prefix(8))…」在用")
        expectEqual(sourceBytes(catalog, contain: "\"\(key)\" : {"), true, "失败原因: 文案「\(key.prefix(8))…」在目录里")
    }
}

@MainActor
private func lyricPluginScratchFiles() {
    // 临时脚本:换一份时旧的删掉、退出时收掉还开着的;启动兜底只收名字对得上、只有 plugin.js、目录和脚本都超过一小时没动的。
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-plugin-scratch-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func exists(_ file: URL?) -> Bool { file.map { fm.fileExists(atPath: $0.deletingLastPathComponent().path) } ?? false }

    let scratch = LyricPluginScratch(root: root)
    let first = scratch.make(Data("first".utf8))
    let second = scratch.make(Data("second".utf8))
    expectEqual([exists(first), exists(second), first.flatMap { FileIO.read($0) } == Data("first".utf8)], [true, true, true],
                "临时脚本: 每份一个目录、内容原样")
    if let first { scratch.discard(first) }
    expectEqual([exists(first), exists(second), scratch.live.count == 1], [false, true, true], "临时脚本: 换一份时只删旧的那份")
    let third = scratch.make(Data("third".utf8))
    scratch.discardAll()
    expectEqual([exists(second), exists(third), scratch.live.isEmpty], [false, false, true], "临时脚本: 退出时收掉还开着的")
    let blocked = LyricPluginScratch(root: root.appendingPathComponent("not-a-dir"))
    FileManager.default.createFile(atPath: blocked.root.path, contents: Data())
    expectEqual([blocked.make(Data("x".utf8)) == nil, blocked.live.isEmpty], [true, true], "临时脚本: 写不成时返回 nil、不记账")

    let prefix = LyricPluginScratch.prefix
    let id = UUID().uuidString
    expectEqual([prefix + id, prefix + "secrets-" + id, prefix + id.lowercased(), prefix, "x" + prefix + id, prefix + id + "-x"]
                    .map(LyricPluginScratch.isScratchName), [true, false, false, false, false, false],
                "临时脚本: 只认 lyrimuse-plugin- 加大写 UUID")

    let now = Date()
    let old = now.addingTimeInterval(-LyricPluginScratch.staleAfter - 60)
    let recent = now.addingTimeInterval(-60)
    @discardableResult
    func plant(_ name: String, files: [String], dirDate: Date, fileDate: Date? = nil) -> URL {
        let dir = root.appendingPathComponent(name)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for file in files {
            let url = dir.appendingPathComponent(file)
            fm.createFile(atPath: url.path, contents: Data("x".utf8))
            try? fm.setAttributes([.modificationDate: fileDate ?? dirDate], ofItemAtPath: url.path)
        }
        try? fm.setAttributes([.modificationDate: dirDate], ofItemAtPath: dir.path)
        return dir
    }
    let leftover = plant(prefix + UUID().uuidString, files: ["plugin.js"], dirDate: old)
    let kept = [
        plant(prefix + UUID().uuidString, files: ["plugin.js"], dirDate: recent),
        plant(prefix + UUID().uuidString, files: ["plugin.js"], dirDate: old, fileDate: recent),
        plant(prefix + "secrets-" + UUID().uuidString, files: ["plugin.js"], dirDate: old),
        plant(prefix + UUID().uuidString.lowercased(), files: ["plugin.js"], dirDate: old),
        plant(prefix + UUID().uuidString, files: ["plugin.js", "other.txt"], dirDate: old),
        plant(prefix + UUID().uuidString, files: [], dirDate: old),
        plant("lyrimuse-selftest-target", files: ["plugin.js"], dirDate: old),
    ]
    let plainFile = root.appendingPathComponent(prefix + UUID().uuidString)
    fm.createFile(atPath: plainFile.path, contents: Data())
    try? fm.setAttributes([.modificationDate: old], ofItemAtPath: plainFile.path)
    let link = root.appendingPathComponent(prefix + UUID().uuidString)
    try? fm.createSymbolicLink(at: link, withDestinationURL: kept[kept.count - 1])
    let removed = LyricPluginScratch.sweep(in: root, now: now)
    expectEqual(removed.map(\.lastPathComponent), [leftover.lastPathComponent], "临时脚本兜底: 只收过期、只有 plugin.js 的那个")
    expectEqual((kept + [plainFile]).filter { !fm.fileExists(atPath: $0.path) }.map(\.lastPathComponent), [],
                "临时脚本兜底: 新的、脚本刚动过的、别的前缀、小写、多了文件、空目录、同名普通文件都不碰")
    expectEqual((try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil, true, "临时脚本兜底: 同名链接不碰")
}

private func lyricPluginScratchWiring() {
    let store = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    let page = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    let delegate = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/AppDelegate.swift")
    expectEqual(sourceHas(sourceBody("func scratch(_ data: Data, sourceURL: String?) -> LyricPluginPayload? {", in: store), "scratchFiles.make(data)")
                    && sourceHas(sourceBody("func discard(_ payload: LyricPluginPayload?) {", in: store), "scratchFiles.discard(payload.file)"), true,
                "临时脚本(契约): 面板和自动检查都经同一本账建、删")
    expectEqual(sourceHas(store, "forName: NSApplication.willTerminateNotification")
                    && sourceHas(store, "MainActor.assumeIsolated { self?.scratchFiles.discardAll() }"), true,
                "临时脚本(契约): App 退出时收掉开着的面板没删的")
    expectEqual(sourceHas(sourceBody("private func setPayload(_ next: LyricPluginPayload?) {", in: page), "store.discard(payload)\npayload = next"), true,
                "临时脚本(契约): 面板换一份脚本时先删旧的")
    expectEqual(sourceHas(sourceBody("private func validateFetched(", in: page), "if payload == next { setPayload(nil) } else { store.discard(next) }"), true,
                "临时脚本(契约): 核对期间面板关掉时只删自己那份")
    expectEqual(sourceHas(sourceBody("func applicationDidFinishLaunching(_ notification: Notification)", in: delegate),
                          "Task.detached(priority: .utility) { LyricPluginScratch.sweep() }"), true,
                "临时脚本(契约): 启动时在后台收上次漏下的")
}

private func lyricPluginPageDropsPendingSheet() {
    // 离开列表页(含关掉设置窗口)时没处理完的添加 / 更新面板丢掉,重开不会按当时的安装状态再弹一次。
    let page = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    expectEqual(sourceHas(page, ".onDisappear { store.pendingSheet = nil }"), true, "列表页: 离开时丢掉没处理完的面板")
}

private func lyricPluginEnableLimit() {
    // 装着的个数不限;同时开着的上限跟引擎 pluginMaxLoaded 同一个数,满了停用的开关打不开、新装的默认停用。
    let engine = lyricPluginRepoText("lyrimuse-engine/pluginstore.go")
    expectEqual(sourceHas(engine, "pluginMaxLoaded = \(LyricPluginSource.maxEnabled)"), true, "启用上限: App 和引擎是同一个数")
    let store = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    let page = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    expectEqual(sourceHas(store, "var canAdd: Bool { status?.hostAvailable != false }"), true, "启用上限: 添加不看装着几个")
    expectEqual(sourceHas(store, "var enabledCount: Int { installed.filter { isShownOn($0.id) }.count }"), true, "启用上限: 只数开着的,被自动停用的不占名额")
    expectEqual(sourceHas(store, "guard !installed.contains(where: { $0.id == plugin.id }) else { return }")
                    && sourceHas(store, "setting.setOn(plugin.id, !isAtEnableLimit)"), true, "启用上限: 满了新装的默认停用")
    let checkbox = sourceBody("struct LyricPluginSourceCheckbox: View {", in: page)
    expectEqual(sourceHas(checkbox, "guard store.canToggle(plugin.id) else { NSSound.beep() return } store.toggle(plugin.id, !store.isShownOn(plugin.id))")
                    && sourceHas(checkbox, "let note = store.canToggle(plugin.id) ? String(format: L10n.t(\"由你添加的脚本「%@」提供\"), plugin.displayName) : LyricPluginsPage.enableLimitText"), true,
                "启用上限: 满了格子里的勾勾不上(响一声),悬停说明换成上限那一句")
    expectEqual(sourceHas(page, "case .enableBlocked:\nText(LyricPluginsPage.enableLimitText)"), true, "启用上限: 打不开的那一行写明原因")
    expectEqual(page.contains("installed.count) /"), false, "启用上限: 卡片头不再显示装着几个 / 上限")
    expectEqual(sourceHas(page, #"LyricPluginFacts(rows: [LyricPluginFacts.Row(label: L10n.t("状态")"#), true,
                "详情面板: 状态行并在信息表里,标签跟其余各行同一列对齐")
    // 「曲目 ID」一行:添加面板列清单声明的键,详情列添加时确认过的键(引擎按它把关);两处同一种写法。
    expectEqual(sourceHas(page, "if let row = LyricPluginFacts.trackIDRow(manifest.externalIds) { rows.append(row) }"), true,
                "添加面板: 清单声明了曲目 ID 就单列一行")
    expectEqual(sourceHas(page, "if let row = LyricPluginFacts.trackIDRow(plugin.meta?.externalIds) { rows.append(row) }"), true,
                "详情面板: 确认过的曲目 ID 单列一行")
    let trackIDRow = sourceBody("static func trackIDRow(_ keys: [String]?) -> Row? {", in: page)
    expectEqual(sourceHas(trackIDRow, "guard let keys, !keys.isEmpty else { return nil }"), true, "曲目 ID 一行: 一个键都没有时不出")
    expectEqual(sourceHas(trackIDRow, #"Row(label: L10n.t("曲目 ID"), value: L10n.t("将接收播放器提供的曲目 ID"), detail: keys.joined(separator: ", "))"#), true,
                "曲目 ID 一行: 写明会接收播放器提供的曲目 ID,键原样列在下面")
    expectEqual(sourceCount(page, #"L10n.t("将接收播放器提供的曲目 ID")"#), 1, "曲目 ID 一行: 添加面板和详情共用一处")
    // 「其他来源的 ID」一行:别的歌词来源找到的曲目 ID 跟播放器提供的分开列,同样是添加面板列清单声明的、详情列确认过的。
    expectEqual(sourceHas(page, "if let row = LyricPluginFacts.peerIDRow(manifest.peerIds) { rows.append(row) }"), true,
                "添加面板: 清单声明了其他来源的 ID 就单列一行")
    expectEqual(sourceHas(page, "if let row = LyricPluginFacts.peerIDRow(plugin.meta?.peerIds) { rows.append(row) }"), true,
                "详情面板: 确认过的其他来源的 ID 单列一行")
    expectEqual(sourceHas(page, "Text(verbatim: detail) .font(.system(size: 11)) .foregroundStyle(.secondary) .fixedSize(horizontal: false, vertical: true)"), true,
                "信息表: 键的那一行放不下时折行,不截断(用户要确认的内容)")
    expectEqual(sourceHas(page, ".fixedSize(horizontal: false, vertical: true) } } .frame(maxWidth: .infinity, alignment: .leading)"), true,
                "信息表: 第二列占满剩下的宽度,有折行的行不把整列挤窄")
    expectEqual(sourceHas(page, ".toggleStyle(.checkbox) .font(.system(size: 12, weight: .medium)) .fixedSize(horizontal: false, vertical: true)"), true,
                "添加面板: 勾选那一行放不下时折行,不截断")
    // 长度由脚本或清单决定的文字:要确认的(主机、警告、名字、版本)折行不截断;有意只留一行的(地址、署名那一行、请求地址、
    // 顺序表里的名字)悬停能看到全文。
    expectEqual(sourceHas(page, "Text(verbatim: LyricPluginText.host(host)) .font(.system(size: 14, weight: .semibold)) .fixedSize(horizontal: false, vertical: true)"), true,
                "添加面板: 主机放不下时折行,不截断(用户要确认的内容)")
    expectEqual(sourceHas(page, #"ForEach(warnings, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }"#), true,
                "添加面板: 清单警告放不下时折行,不截断")
    expectEqual(sourceHas(page, "Text(verbatim: trailing) .foregroundStyle(.secondary) .fixedSize(horizontal: false, vertical: true)"), true,
                "信息表: 名称后面的版本号放不下时折行,不截断")
    expectEqual(sourceHas(page, #"L10n.t("添加自定义歌词来源")) .font(.system(size: 15, weight: .semibold)) .fixedSize(horizontal: false, vertical: true)"#)
                && sourceHas(page, "Text(plugin.displayName) .font(.system(size: 15, weight: .semibold)) .fixedSize(horizontal: false, vertical: true)"), true,
                "添加 / 更新面板和详情面板: 抬头的名字放不下时折行,不截断")
    expectEqual(sourceHas(page, ".truncationMode(.middle) .help(sourceLine)") && sourceHas(page, ".textSelection(.enabled) .help(byline)")
                && sourceHas(page, #".truncationMode(.middle).help(request.url ?? "")"#) && sourceHas(page, ".help(picked)"), true,
                "面板里有意只留一行的脚本内容: 悬停能看到全文")
    expectEqual(sourceHas(sourceBody("struct LyricPluginSourceCheckbox: View {", in: page), #"String(format: L10n.t("由你添加的脚本「%@」提供"), plugin.displayName)"#), true,
                "顺序表和格子: 截断的来源名悬停能看到全文")
    // 文字后面跟小标的三处(主机、添加面板「设置」行、详情面板设置项):一行放不下时小标另起一行,文字不被小标挤窄。
    let tagged = sourceBody("private struct LyricPluginTaggedText<Label: View>: View {", in: page)
    let sideBySide = tagged.range(of: "HStack(alignment: alignment, spacing: 6) {")?.lowerBound
    let stacked = tagged.range(of: "VStack(alignment: .leading, spacing: 3) {")?.lowerBound
    expectEqual(sourceHas(tagged, "ViewThatFits(in: .horizontal) {") && sideBySide != nil && stacked != nil && sideBySide! < stacked!, true,
                "小标: 一行放得下就跟文字并排,放不下时文字占满整行、小标在它下面另起一行")
    let ready = sourceBody("private func readyBody(_ validation: LyricPluginValidation, manifest: LyricPluginManifest, diff: LyricPluginUpdateDiff?) -> some View {", in: page)
    expectEqual(sourceHas(ready, #"LyricPluginTaggedText(alignment: .center, tags: LyricPluginTag.shown( (rule?.scheme == "http", L10n.t("未加密连接"), .orange), (rule?.private == true, L10n.t("本机或局域网"), .secondary), (old != nil && !oldHosts.contains(host), L10n.t("新"), .accentColor))) { Text(verbatim: LyricPluginText.host(host))"#), true,
                "添加 / 更新面板: 主机后面的小标放不下时另起一行,主机不被挤成几行(用户要确认的内容)")
    let settingsFacts = sourceBody("static func settingsRow(_ decls: [LyricPluginSettingDecl]?, confirmed: [LyricPluginSettingDecl]?) -> Row? {", in: page)
    expectEqual(sourceHas(settingsFacts, "LyricPluginTaggedText(tags: LyricPluginTag.shown(") && sourceHas(settingsFacts, "Text(verbatim: decl.label).fixedSize(horizontal: false, vertical: true)"), true,
                "添加 / 更新面板「设置」行: 设置项标题后面的小标放不下时另起一行,标题不被挤窄")
    let settingField = sourceBody("private struct LyricPluginSettingRow: View {", in: page)
    expectEqual(sourceHas(settingField, "LyricPluginTaggedText(tags: LyricPluginTag.shown(") && sourceHas(settingField, "Text(verbatim: decl.label) .font(.system(size: 12)) .fixedSize(horizontal: false, vertical: true)"), true,
                "详情面板设置项: 标题后面的小标放不下时另起一行,标题不被挤窄")
    expectEqual(sourceCount(page, "LyricPluginTag(text: L10n.t("), 4,
                "小标: 直接摆的只有来源列表行的「有新版本」、「文件夹」行那两枚和文件夹卡标题的「必填」(旁边是定长文案或本来就独占一行);跟在脚本给的文字后面的经 LyricPluginTaggedText")
    let peerIDRow = sourceBody("static func peerIDRow(_ keys: [String]?) -> Row? {", in: page)
    expectEqual(sourceHas(peerIDRow, "guard let keys, !keys.isEmpty else { return nil }"), true, "其他来源的 ID 一行: 一个键都没有时不出")
    expectEqual(sourceHas(peerIDRow, #"Row(label: L10n.t("其他来源的 ID"), value: L10n.t("将接收其他歌词来源为这首歌曲找到的曲目 ID"), detail: keys.joined(separator: ", "))"#), true,
                "其他来源的 ID 一行: 写明是其他歌词来源为这首歌曲找到的,键原样列在下面")
    expectEqual(sourceCount(page, #"L10n.t("将接收其他歌词来源为这首歌曲找到的曲目 ID")"#), 1, "其他来源的 ID 一行: 添加面板和详情共用一处")
    expectEqual(sourceHas(store, #"case "wider_hosts", "wider_limits", "wider_rounds", "wider_external_ids", "wider_peer_ids", "wider_secrets", "wider_folder": return"#), true,
                "把关表: 多要其他来源的 ID 跟别的超范围同一句")
}

private func lyricPluginConsentLines() {
    // 添加面板勾选框上面三句;第二句写明交给脚本的内容,引擎 pluginWireQuery 往线上写的每个键都要落在这句话
    // (歌曲信息含 ISRC、语言信息)或信息表「曲目 ID」「其他来源的 ID」两行说到的范围里。
    let store = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    let lines = ["此脚本并非由 Lyrimuse 提供，也未经 Lyrimuse 审核",
                 "查询歌词时，歌曲的名称、歌手、专辑、时长、ISRC 及语言信息将发送至以上主机",
                 "请确认你有权使用此脚本及其访问的服务"]
    let body = sourceBody("static var consentLines: [String] {", in: store)
    expectEqual(sourceCount(body, "L10n.t(\""), lines.count, "添加面板: 确认文案是三句")
    let catalog = lyricPluginRepoText("lyrimuse/Localization/Localizable.xcstrings")
    for line in lines {
        expectEqual(sourceHas(body, "L10n.t(\"\(line)\")"), true, "添加面板: 确认文案「\(line.prefix(8))…」在用")
        expectEqual(sourceBytes(catalog, contain: "\"\(line)\" : {"), true, "添加面板: 确认文案「\(line.prefix(8))…」在目录里")
    }
    expectEqual(sourceBytes(catalog, contain: "仅保存在这台 Mac 上\" : {"), false, "添加面板: 「歌词仅保存在这台 Mac 上」那句连键一起删了")

    let wire = sourceBody("func pluginWireQuery(", in: lyricPluginRepoText("lyrimuse-engine/pluginsource.go"))
    var keys: Set<String> = []
    for pattern in [#""([A-Za-z]+)":"#, #"wire\["([A-Za-z]+)"\]"#] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
        for match in regex.matches(in: wire, range: NSRange(wire.startIndex..., in: wire)) {
            if let range = Range(match.range(at: 1), in: wire) { keys.insert(String(wire[range])) }
        }
    }
    let song: Set<String> = ["title", "artist", "album", "durationSecs", "cleanTitle", "primaryArtist", "artists", "search", "isrc"]
    let language: Set<String> = ["uiLanguage", "language", "translationTarget"]
    let trackIDs: Set<String> = ["externalIds", "peerIds"]
    let bookkeeping: Set<String> = ["attempt", "index", "count", "variant", "round"]
    expectEqual(song.union(language).isSubset(of: keys), true, "添加面板: 读到了引擎交给脚本的歌曲信息和语言信息")
    expectEqual(keys.subtracting(song).subtracting(language).subtracting(trackIDs).subtracting(bookkeeping).sorted(), [],
                "添加面板: 引擎交给脚本的查询内容多了新的一类,先改确认文案第二句")
}

private func lyricPluginGuideLink() {
    // 列表页「编写说明」:中文界面(简体、繁体)开中文那份,其余语言开英文那份;两份文件都在仓库里。
    expectEqual(LyricPluginGuideLink.url(language: "zh-hans").absoluteString,
                "https://github.com/Yudaotor/lyrimuse/blob/main/docs/plugins/README.zh-CN.md", "编写说明: 简体界面开中文那份")
    expectEqual(LyricPluginGuideLink.url(language: "zh-hant").absoluteString,
                "https://github.com/Yudaotor/lyrimuse/blob/main/docs/plugins/README.zh-CN.md", "编写说明: 繁体界面开中文那份")
    for language in ["en", "ja", "ko", "es", "fr", "de", "it", "pt-br", "vi", "ru", "uk", "th", "tr", "hi", "system"] {
        expectEqual(LyricPluginGuideLink.url(language: language).absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/docs/plugins/README.md", "编写说明: \(language) 界面开英文那份")
    }
    for path in [LyricPluginGuideLink.englishPath, LyricPluginGuideLink.chinesePath] {
        expectEqual(FileManager.default.fileExists(atPath: lyricPluginRepoRoot.appendingPathComponent(path).path), true,
                    "编写说明: 仓库里有 \(path)")
    }
    let page = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    expectEqual(sourceHas(page, #"Button(L10n.t("编写说明")) { ExternalOpener.open(LyricPluginGuideLink.url(language: L10n.current)) }"#), true,
                "编写说明: 列表页的链接按界面语言开")
}

private func lyricPluginRemovalCleanup() {
    // 移除来源:勾了清歌词发 purge_plugin_source,没勾也要发 forget_plugin_source(歌词留着、去掉从它自报的署名学到的东西);
    // 两个 op 引擎都认。发完歌手榜标成过期(引擎合并歌手榜用的别名是从这些署名推的)。
    let store = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    let remove = sourceBody("func remove(_ id: String, purge: Bool) async {", in: store)
    expectEqual(sourceHas(remove, #"let op = purge ? "purge_plugin_source" : "forget_plugin_source""#), true, "移除来源: 没勾清歌词也让引擎收尾")
    expectEqual(sourceHas(remove, #"_ = await EnrichEditChannel.send(op, ["source": LyricPluginSource.sourceName(id: id)])"#), true,
                "移除来源: 两条路都发请求")
    let sent = remove.range(of: "EnrichEditChannel.send(op")?.lowerBound
    let gone = remove.range(of: "try? directory.remove(id)")?.lowerBound
    let stale = remove.range(of: "LastfmStatsService.shared.mergedArtistChartsWentStale()")?.lowerBound
    expectEqual(sent != nil && gone != nil && stale != nil && gone! < sent! && sent! < stale!, true,
                "移除来源: 先删目录再发请求(引擎要它撤了登记才肯做),引擎做完再让歌手榜过期")
    let engine = lyricPluginRepoText("lyrimuse-engine/enrichedit.go")
    expectEqual(sourceHas(engine, #"case "count_plugin_source", "purge_plugin_source", "forget_plugin_source":"#), true,
                "移除来源: 三个 op 引擎都认")
    let stats = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LastfmStatsService.swift")
    let body = sourceBody("func mergedArtistChartsWentStale() {", in: stats)
    expectEqual(sourceHas(body, #"for period in Period.allCases { fetchedAt["\(ChartKind.artists.rawValue)|\(period.rawValue)"] = nil }"#), true,
                "歌手榜过期: 各档歌手榜的新鲜戳去掉")
    expectEqual(sourceHas(body, "artistTracksFetched = [:]") && sourceHas(body, "if persistedStateLoaded { scheduleSnapshotSave() }"), true,
                "歌手榜过期: 展开行一并过期,快照里的新鲜戳跟着去掉(启动时的快照还没并进来时不存)")
    expectEqual(body.contains("charts["), false, "歌手榜过期: 榜上现有的行留着显示")
    // ListenBrainz 歌手榜同一个引擎合并函数,跟着重算(12 章决策 157)。
    let lbStale = remove.range(of: "ListenBrainzStatsService.shared.chartsModel.artistMergeWentStale()")?.lowerBound
    expectEqual(sent != nil && lbStale != nil && sent! < lbStale!, true, "移除来源: 引擎做完后 ListenBrainz 歌手榜也重算")
    let lbModel = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/ListenBrainzChartsModel.swift")
    let lbBody = sourceBody("func artistMergeWentStale() {", in: lbModel)
    expectEqual(sourceHas(lbBody, "for key in localStamps.keys where Self.parse(key)?.kind == .artists { refreshLocal(key: key, force: true) }")
                && sourceHas(lbBody, "for (key, pool) in artistPools { remergeServerArtists(key: key, pool: pool) }"), true,
                "ListenBrainz 歌手榜重算: 本机算榜的歌手档强制重算,服务端口径的歌手档按原始行重新交给引擎合并")
}

private func lyricPluginPrivacy() {
    // 标记串:id、名字、作者、主机、脚本地址各带一段不会自然出现的字母串,脱敏后全文一处都不该剩。
    let marks = ["zqxjidmark", "zqxjnamemark", "zqxjauthmark", "zqxjhostmark", "zqxjfilemark"]
    let id = "com.example.zqxjidmark"
    let manifest = LyricPluginManifest(id: id, name: "Zqxjnamemark Lyrics", version: "1.0.0",
                                       hosts: ["https://api.zqxjhostmark.example.com:8443", "http://*.zqxjhostmark.example.net"],
                                       provides: ["line"])
    var withAuthor = manifest
    withAuthor.author = "zqxjauthmark"
    let validation = LyricPluginValidation(ok: true, sha256: "00", bytes: 1, manifest: withAuthor)
    var meta = LyricPluginMeta(validation: validation, installedAt: Date(timeIntervalSince1970: 0))
    meta.sourceURL = "https://files.example.org/zqxjfilemark.js"
    let tokens = LyricPluginRedaction.tokens(id: id, meta: meta)
    let sample = """
    lyrics: source=plugin:\(id) result=found
    plugin directory "/Users/a/Library/Application Support/Lyrimuse/plugins/\(id)"
    plugins/\(id)/plugin.js changed
    name=Zqxjnamemark Lyrics author=zqxjauthmark host=api.zqxjhostmark.example.com url=https://api.zqxjhostmark.example.com:8443/q
    wildcard=edge.zqxjhostmark.example.net script=zqxjfilemark.js from https://files.example.org/zqxjfilemark.js
    old=plugin:com.example.zqxjidmark-removed
    """
    let redacted = LyricPluginRedaction.redact(sample, tokens: tokens).lowercased()
    for mark in marks {
        expectEqual(redacted.components(separatedBy: mark).count - 1, 0, "诊断包: 脱敏后搜不到标记串 \(mark)")
    }
    expectEqual(redacted.contains("source=plugin result"), true, "诊断包: 来源名换成 plugin")
    // 已删除的插件留在引擎日志里的两种 logfmt 行:引号写成 \",手上没有它的 id / 主机可做字面替换。
    let engineLog = #"""
    time=t level=INFO msg="lyrics: plugin directory \"com.example.zqxjidmark-gone\" not loaded: disabled "
    time=t level=INFO msg="lyrics: plugin com.example.zqxjidmark-gone [warn] GET https://zqxjhostmark-gone.example.org/q?t=\"zqxjnamemark\" failed" src=lrclib
    time=t level=INFO msg="lyrics: plugin:com.example.zqxjidmark-gone host stderr: uncaught exception outside the plugin's entry points: Error: GET https://zqxjhostmark-gone.example.org/q?t=\\\"zqxjnamemark\\\" failed" src=lrclib
    """#
    let redactedLog = LyricPluginRedaction.redact(engineLog, tokens: [])
    for mark in marks {
        expectEqual(redactedLog.contains(mark), false, "诊断包: 已删插件留在引擎日志里的 \(mark) 也抹掉")
    }
    expectEqual(redactedLog.contains(#"msg="lyrics: plugin host stderr: uncaught exception outside the plugin's entry points" src=lrclib"#), true,
                "诊断包: 宿主 stderr 里的脚本异常只留类别,之后的字段照留")
    expectEqual(redactedLog.contains(#"msg="lyrics: plugin directory \"plugin\" not loaded: disabled ""#), true,
                "诊断包: logfmt 转义引号里的目录名换成 plugin,原因照留")
    expectEqual(redactedLog.contains(#"msg="lyrics: plugin plugin [warn]" src=lrclib"#), true,
                "诊断包: 脚本自己打的日志只留级别,之后的字段照留")
    expectEqual(LyricPluginRedaction.redact("lyrics source lrclib ok", tokens: ["ab", " "]), "lyrics source lrclib ok",
                "诊断包: 太短的名字不做字面替换")
    expectEqual(LyricPluginRedaction.hostName("https://*.lyrics.example.com:8443/path"), "lyrics.example.com", "诊断包: 主机名去掉协议、通配、端口、路径")
    expectEqual(LyricPluginRedaction.hostName("http://[::1]:9000"), "[::1]", "诊断包: IPv6 主机名去掉端口")
    let localMeta = LyricPluginMeta(validation: LyricPluginValidation(ok: true, sha256: "00", bytes: 1,
        manifest: LyricPluginManifest(id: "com.example.local", name: "Local Lyrics", version: "1.0.0",
                                      hosts: ["http://127.0.0.1:18941", "http://localhost:8080", "http://[::1]:9000"], provides: ["line"])),
        installedAt: Date(timeIntervalSince1970: 0))
    let localTokens = LyricPluginRedaction.tokens(id: "com.example.local", meta: localMeta)
    expectEqual(LyricPluginRedaction.redact("serato remote on 127.0.0.1:54001, web screen localhost:3939, [::1]:9000", tokens: localTokens),
                "serato remote on 127.0.0.1:54001, web screen localhost:3939, [::1]:9000", "诊断包: 回环主机不做字面替换,别处日志里的本机地址原样留着")

    // 遥测:自定义来源只记成 plugin,键里不带 id。
    expectEqual(TelemetryLyricSource.tag("plugin:\(id)"), "plugin", "遥测: 自定义来源记成 plugin")
    let key = TelemetryLyricSource.key(source: "plugin:\(id)", result: .word) ?? ""
    expectEqual(key.contains("zqxj"), false, "遥测: 来源键不带插件 id")
    expectEqual(TelemetryLyricSource.tags.contains("plugin"), true, "遥测: plugin 在来源名单里(Worker 同步收)")

    // 诊断包两条出口都过脱敏:报告正文、打包的每个文件。
    let exporter = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/DiagnosticsExporter.swift")
    expectEqual(sourceHas(exporter, "return LyricPluginRedaction.redact(text, tokens: pluginRedactionTokens())"), true,
                "诊断包: 报告正文过插件脱敏")
    expectEqual(sourceHas(exporter, "let redacted = LyricPluginRedaction.redact(text, tokens: pluginTokens)"), true,
                "诊断包: 打包的每个文件过插件脱敏")
    // plugin-validate / plugin-test 的输出只在界面上显示:管插件的两个文件不写日志。
    for file in ["LyricPluginStore.swift", "LyricPluginsPage.swift"] {
        let text = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/" + file)
        let logs = ["Logger(", "logger.", "NSLog(", "print(", "os_log("].filter { text.contains($0) }
        expectEqual(logs, [], "诊断包: \(file) 不写日志(插件信息和测试结果不进日志)")
    }

    // 歌词反馈打开的是公开 issue 表单:现在用的来源、返回了候选的来源都不带脚本名字。
    let search = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/LyricsManager/LyricsSearchSheet.swift")
    expectEqual(sourceHas(search, "return Self.feedbackSourceName(source)"), true, "反馈链接: 现在用的来源不带脚本名字")
    expectEqual(sourceHas(search, "answered: Self.feedbackSourceNames("), true, "反馈链接: 返回候选的来源不带脚本名字")
    expectEqual(sourceHas(search, #"LyricPluginSource.isPlugin(source) ? L10n.t("自定义歌词来源") : sourceDisplayName(source)"#), true,
                "反馈链接: 自定义来源写成通用名")
}

/// 用装好的引擎(默认 /Applications/Lyrimuse.app,可用 LYRIMUSE_SELFTEST_ENGINE 指定)在临时数据目录里:plugin-validate 一个
/// 不联网的示例脚本 → App 按结果装进 plugins/ → 起常驻引擎读状态文件,这个插件是 loaded。没有装好的引擎或旁边没有
/// plugin-host 时跳过。
private func lyricPluginEngineGate() {
    let env = ProcessInfo.processInfo.environment
    let engine = env["LYRIMUSE_SELFTEST_ENGINE"] ?? "/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine"
    let host = URL(fileURLWithPath: engine).deletingLastPathComponent().appendingPathComponent("lyrimuse-plugin-host").path
    let fm = FileManager.default
    guard fm.isExecutableFile(atPath: engine), fm.isExecutableFile(atPath: host) else {
        if !quietOutput { print("skip - 自定义来源过引擎把关: 没有装好的引擎和 plugin-host(\(engine))") }
        return
    }
    let work = fm.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-gate-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: work) }
    let data = work.appendingPathComponent("data"), cache = work.appendingPathComponent("cache")
    try? fm.createDirectory(at: data, withIntermediateDirectories: true)
    try? fm.createDirectory(at: cache, withIntermediateDirectories: true)
    let id = "com.example.selftest-gate"
    let script = Data("""
    /* @lyrimuse-plugin
    {"id":"\(id)","name":"Selftest Gate","version":"1.2.0","apiVersion":"0.1","hosts":["https://lyrics.example.com"],"provides":["line"]}
    */
    module.exports = { lyrics: { async search(query, ctx) { return []; } } };
    """.utf8)
    let scriptURL = work.appendingPathComponent("gate.js")
    try? script.write(to: scriptURL)
    var childEnv = env
    childEnv["LYRIMUSE_CONFIG_DIR"] = data.path
    childEnv["LYRIMUSE_CACHE_DIR"] = cache.path
    childEnv["LYRIMUSE_LOG_FILE"] = work.appendingPathComponent("engine.log").path

    let validate = Process()
    validate.executableURL = URL(fileURLWithPath: engine)
    validate.arguments = ["plugin-validate", scriptURL.path]
    validate.environment = childEnv
    let out = Pipe()
    validate.standardOutput = out
    validate.standardError = FileHandle.nullDevice
    guard (try? validate.run()) != nil else {
        expectEqual(true, false, "自定义来源过引擎把关: plugin-validate 起不来")
        return
    }
    let validateOutput = out.fileHandleForReading.readDataToEndOfFile()
    validate.waitUntilExit()
    guard let validation = LyricPluginValidation.decode(validateOutput), validation.ok else {
        expectEqual(String(data: validateOutput, encoding: .utf8) ?? "", "ok", "自定义来源过引擎把关: plugin-validate 通过")
        return
    }
    let plugins = LyricPluginDirectory(root: data.appendingPathComponent("plugins"))
    guard (try? plugins.install(script: script, validation: validation)) != nil else {
        expectEqual(true, false, "自定义来源过引擎把关: App 装不上")
        return
    }
    // 跑的是装在 /Applications 里的引擎,不一定是这棵树编的:名单之外带上 enabled 键,读它的和不读它的引擎都加载这个来源。
    let section = Data(#"{"lyric_plugins":{"enabled":true,"plugins":["\#(id)"]}}"#.utf8)
    try? section.write(to: data.appendingPathComponent("lyrimuse-features.json"))

    let resident = Process()
    resident.executableURL = URL(fileURLWithPath: engine)
    resident.environment = childEnv
    resident.standardOutput = FileHandle.nullDevice
    resident.standardError = FileHandle.nullDevice
    guard (try? resident.run()) != nil else {
        expectEqual(true, false, "自定义来源过引擎把关: 常驻引擎起不来")
        return
    }
    defer {
        resident.terminate()
        resident.waitUntilExit()
    }
    let statusURL = data.appendingPathComponent("lyrimuse-lyric-plugins-status.json")
    var entry: LyricPluginStatusFile.Entry?
    let deadline = Date().addingTimeInterval(20)
    while Date() < deadline {
        entry = (try? Data(contentsOf: statusURL)).flatMap(LyricPluginStatusFile.decode)?.entry(id)
        if entry?.isLoaded == true || entry?.reason != nil { break }
        Thread.sleep(forTimeInterval: 0.1)
    }
    expectEqual(entry?.state, "loaded", "自定义来源过引擎把关: App 写的 meta.json 过了引擎的把关(原因 \(entry?.reason ?? "-"))")
    expectEqual(entry?.version, "1.2.0", "自定义来源过引擎把关: 状态文件里带版本")
}

private func lyricPluginLimitNames() {
    // 引擎在测试报告 limitsHit 里写的每个限额名(`"limit", "<名>"`、`"limit": "<名>"`、pluginThrottle 常量),
    // App 的 LyricPluginText.limitHit 都要有 case,不然界面上露出原始键名。
    let fm = FileManager.default
    var names = Set<String>()
    let patterns = [#""limit",\s*"([A-Za-z]+)""#, #""limit":\s*"([A-Za-z]+)""#, #"pluginThrottle[A-Za-z]+\s*=\s*"([A-Za-z]+)""#]
    for dir in ["lyrimuse-engine", "lyrimuse-engine/internal/pluginhost"] {
        let files = (try? fm.contentsOfDirectory(atPath: lyricPluginRepoRoot.appendingPathComponent(dir).path)) ?? []
        for file in files where file.hasSuffix(".go") && !file.hasSuffix("_test.go") {
            let text = lyricPluginRepoText(dir + "/" + file)
            guard sourceBytes(text, contain: "limit") || sourceBytes(text, contain: "pluginThrottle") else { continue }
            for pattern in patterns {
                guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
                for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    if let range = Range(match.range(at: 1), in: text) { names.insert(String(text[range])) }
                }
            }
        }
    }
    expectEqual(names.count >= 6, true, "自定义来源: 从引擎源码扫到的限额名不该这么少(\(names.sorted()))")
    let body = sourceBody("static func limitHit(", in: lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift"))
    for name in names.sorted() {
        expectEqual(body.contains("\"\(name)\""), true, "自定义来源: 限额名 \(name) 在 limitHit 里有译名")
    }
}

/// 字段在 JSON 里是哪一类:number / string / bool / array / object;嵌套结构体和 JSONValue 返回 nil(不比)。
private func lyricPluginGoKind(_ type: String) -> String? {
    var t = type
    while t.hasPrefix("*") { t.removeFirst() }
    if t.hasPrefix("[]") { return "array" }
    if t.hasPrefix("map[") { return "object" }
    if ["int", "int32", "int64", "uint", "uint32", "uint64", "float64", "float32"].contains(t) { return "number" }
    if t == "string" { return "string" }
    if t == "bool" { return "bool" }
    return nil
}

private func lyricPluginSwiftKind(_ type: String) -> String? {
    var t = type.trimmingCharacters(in: .whitespaces)
    if t.hasSuffix("?") { t.removeLast() }
    if t.hasPrefix("[") { return t.contains(":") ? "object" : "array" }
    if ["Int", "Int32", "Int64", "Double"].contains(t) { return "number" }
    if t == "String" { return "string" }
    if t == "Bool" { return "bool" }
    return nil
}

/// 引擎 Go 结构体的 json 字段名 → 类型(内嵌的结构体展开)。
private func lyricPluginGoFields(_ name: String, in sources: [String]) -> [String: String] {
    for text in sources {
        guard sourceBytes(text, contain: "\ntype \(name) struct {\n"), let start = text.range(of: "\ntype \(name) struct {\n") else { continue }
        guard let end = text.range(of: "\n}\n", range: start.upperBound..<text.endIndex) else { return [:] }
        var fields: [String: String] = [:]
        for raw in text[start.upperBound..<end.lowerBound].split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("//") || line.isEmpty { continue }
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count == 1 {
                fields.merge(lyricPluginGoFields(String(parts[0]), in: sources)) { a, _ in a }
                continue
            }
            guard parts.count >= 3, let tag = line.range(of: "json:\""),
                  let close = line[tag.upperBound...].firstIndex(where: { $0 == "\"" || $0 == "," }) else { continue }
            let jsonName = String(line[tag.upperBound..<close])
            if jsonName == "-" || jsonName.isEmpty { continue }
            fields[jsonName] = String(parts[1])
        }
        return fields
    }
    return [:]
}

/// Swift 结构体自己这一层的存储属性名 → 类型(不进嵌套结构体,不算计算属性)。
private func lyricPluginSwiftFields(_ path: String, in text: String) -> [String: String] {
    var scope = Substring(text)
    for name in path.split(separator: ".") {
        guard let head = scope.range(of: "struct \(name): "), let open = scope[head.upperBound...].firstIndex(of: "{") else { return [:] }
        var depth = 0
        var close = open
        for index in scope[open...].indices {
            if scope[index] == "{" { depth += 1 }
            if scope[index] == "}" { depth -= 1; if depth == 0 { close = index; break } }
        }
        scope = scope[scope.index(after: open)..<close]
    }
    var fields: [String: String] = [:]
    var depth = 0
    for raw in scope.split(separator: "\n", omittingEmptySubsequences: false) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if depth == 0, line.hasPrefix("public var "), !line.contains("{"), let colon = line.firstIndex(of: ":") {
            let name = line[line.index(line.startIndex, offsetBy: 11)..<colon].replacingOccurrences(of: "`", with: "")
            fields[name] = String(line[line.index(after: colon)...])
        }
        depth += line.filter { $0 == "{" }.count - line.filter { $0 == "}" }.count
    }
    return fields
}

private func lyricPluginReportFieldTypes() {
    // App 解码引擎写的 JSON(状态文件、校验 / 测试报告):同名字段两边类型要一致,Swift 这边的字段名引擎里要有。
    // 一处类型不符,整份 JSON 解码失败,界面上那块整个不出来。App 写、引擎读的 meta.json 由 lyricPluginEngineGate 拿真引擎验。
    let fm = FileManager.default
    let dir = "lyrimuse-engine"
    let goSources = ((try? fm.contentsOfDirectory(atPath: lyricPluginRepoRoot.appendingPathComponent(dir).path)) ?? [])
        .filter { $0.hasPrefix("plugin") && $0.hasSuffix(".go") && !$0.hasSuffix("_test.go") }
        .sorted()
        .map { lyricPluginRepoText(dir + "/" + $0) }
    let swift = lyricPluginRepoText("lyrimuse/Sources/LyrimuseCore/Lyrics/LyricPlugins.swift")
    let pairs: [(String, String)] = [
        ("LyricPluginStatusFile", "pluginStatusFile"),
        ("LyricPluginStatusFile.Entry", "pluginStatusEntry"),
        ("LyricPluginStatusFile.Host", "pluginStatusHost"),
        ("LyricPluginStatusFile.End", "pluginStatusEnd"),
        ("LyricPluginIssue", "pluginToolIssue"),
        ("LyricPluginManifest", "pluginManifestReport"),
        ("LyricPluginManifest.HostRule", "pluginHostRuleReport"),
        ("LyricPluginValidation", "pluginValidateReport"),
        ("LyricPluginTestReport", "pluginTestReport"),
        ("LyricPluginTestReport.Cooldown", "pluginTestCooldown"),
        ("LyricPluginTestReport.Plugin", "pluginTestPlugin"),
        ("LyricPluginTestReport.Outcome", "pluginTestOutcome"),
        ("LyricPluginTestReport.Item", "pluginTestItem"),
        ("LyricPluginTestReport.Picked", "pluginTestItemRef"),
        ("LyricPluginTestReport.Lyrics", "pluginTestLyrics"),
        ("LyricPluginTestReport.Search", "pluginTestSearch"),
        ("LyricPluginTestReport.StageError", "pluginTestStageError"),
        ("LyricPluginTestReport.Request", "pluginTestRequest"),
        ("LyricPluginTestReport.RequestError", "pluginTestRequestError"),
    ]
    for (swiftPath, goName) in pairs {
        let mine = lyricPluginSwiftFields(swiftPath, in: swift)
        let theirs = lyricPluginGoFields(goName, in: goSources)
        expectEqual(mine.isEmpty || theirs.isEmpty, false, "自定义来源: \(swiftPath) / \(goName) 两边都读得到字段")
        for (name, type) in mine.sorted(by: { $0.key < $1.key }) {
            guard let goType = theirs[name] else {
                expectEqual(false, true, "自定义来源: \(swiftPath).\(name) 在引擎 \(goName) 里有同名 json 字段")
                continue
            }
            guard let a = lyricPluginSwiftKind(type), let b = lyricPluginGoKind(goType) else { continue }
            expectEqual(a, b, "自定义来源: \(swiftPath).\(name) 跟引擎 \(goName) 同类型")
        }
    }
}

private func lyricPluginTestReportEngineShape() {
    // 引擎 plugin-test 真实输出的形状:请求没拿到应答时 status 是 0、error.code 是数字协议错误码。
    let json = """
    {"ok":true,"plugin":{"id":"com.example.local-demo","name":"Local Demo","version":"1.0.0","source":"plugin:com.example.local-demo",
    "installed":false,"sha256":"00"},"track":{"title":"Paper Lanterns","artist":"Lyrimuse测试乐队","durationSecs":214},
    "outcome":{"status":"PLUGIN_ERROR","corrected":false},
    "searches":[{"index":1,"count":2,"variant":"primary","title":"Paper Lanterns","artist":"Lyrimuse测试乐队","elapsedMs":11,
    "error":{"status":"PLUGIN_ERROR","detail":"error -32000 SCRIPT_ERROR"},"itemCount":0,"accepted":0,"items":[]}],
    "matches":[],"requests":[{"method":"GET","url":"http://127.0.0.1:18941/search","status":0,"redirected":false,"bytes":0,
    "elapsedMs":7,"error":{"code":-32804,"message":"request failed","reason":"network"}},
    {"method":"GET","url":"http://127.0.0.1:18941/lyrics","status":200,"redirected":false,"bytes":10,"elapsedMs":3,
    "error":{"code":-32802,"message":"too large","reason":"limit","limit":"responseBytes","retryAfterMs":1500}}],
    "requestCount":2,"limitsHit":["responseBytes"],"cooldown":{"active":true,"remainingMs":1500},"elapsedMs":11,
    "logs":["searching"],"hostLog":[],"errors":[],"warnings":[]}
    """
    let report = LyricPluginTestReport.decode(Data(json.utf8))
    expectNotEqual(report, nil, "自定义来源: 引擎真实形状的测试报告(error.code 是数字)能解码")
    expectEqual(report?.requests?.first?.error?.code, -32804, "自定义来源: 请求错误码按数字读")
    expectEqual(report?.requests?.first?.statusLabel, "network", "自定义来源: 没拿到应答的请求显示错误原因,不显示状态码 0")
    expectEqual(report?.requests?.last?.statusLabel, "responseBytes", "自定义来源: 被限额挡下的请求显示限额名")
    expectEqual(report?.requests?.last?.error?.retryAfterMs, 1500, "自定义来源: retryAfterMs 读得到")
}

private func lyricPluginAutoDisable() {
    // 引擎把连着出错的来源自动停用(状态文件里 not_loaded / auto_disabled,detail 是原因);App 把它的开关显示成关着、
    // 写明原因,用户再打开就是恢复:往 meta.json 里记一笔,引擎看到内容变了就丢掉停用的记录(09 章决策 482)。
    expectEqual(Entry(id: "a", state: "not_loaded", reason: "auto_disabled", detail: "errors").autoDisabledReason, "errors", "自动停用: 连续出错")
    expectEqual(Entry(id: "a", state: "not_loaded", reason: "auto_disabled", detail: "memory").autoDisabledReason, "memory", "自动停用: 内存超限")
    expectEqual(Entry(id: "a", state: "not_loaded", reason: "auto_disabled").autoDisabledReason, "", "自动停用: 没带原因也认")
    expectEqual(Entry(id: "a", state: "not_loaded", reason: "disabled").autoDisabledReason, nil, "自动停用: 用户自己关的不算")
    expectEqual(Entry(id: "a", state: "not_loaded", reason: "api_version", detail: "errors").autoDisabledReason, nil, "自动停用: 别的没加载原因不算")
    expectEqual(Entry(id: "a", state: "loaded", reason: "auto_disabled", detail: "errors").autoDisabledReason, nil, "自动停用: 加载着的不算")
    let decoded = LyricPluginStatusFile.decode(Data(#"{"updatedAt":1,"pid":2,"hostAvailable":true,"plugins":[{"id":"com.example.flaky","state":"not_loaded","reason":"auto_disabled","detail":"memory","version":"1.0.0"}]}"#.utf8))
    expectEqual(decoded?.entry("com.example.flaky")?.autoDisabledReason, "memory", "自动停用: 引擎写的状态文件解得出原因")

    let engineStore = lyricPluginRepoText("lyrimuse-engine/pluginstore.go")
    let engineHealth = lyricPluginRepoText("lyrimuse-engine/pluginhealth.go")
    expectEqual(sourceHas(engineStore, "pluginNotLoadedAutoDisabled = \"\(Entry.autoDisabledCode)\""), true, "自动停用: 原因代码跟引擎同一个")
    expectEqual(sourceHas(engineHealth, #"pluginAutoDisabledErrors = "errors""#) && sourceHas(engineHealth, #"pluginAutoDisabledMemory = "memory""#), true,
                "自动停用: 两种原因的代码跟引擎同一套")

    // 恢复:meta.json 多一项 resumedAt,别的键原样;内容变了引擎才认。
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-plugins-resume-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let plugins = LyricPluginDirectory(root: root)
    let id = "com.example.flaky"
    let metaFile = plugins.directory(id).appendingPathComponent(LyricPluginDirectory.metaName)
    try? fm.createDirectory(at: plugins.directory(id), withIntermediateDirectories: true)
    let before = Data(#"{"sha256":"00","hosts":["lyrics.example.com"],"sourceURL":"","name":"Flaky","version":"1.0.0","installedAt":"2026-11-27T00:00:00Z"}"#.utf8)
    try? before.write(to: metaFile)
    expectEqual(LyricPluginMeta.decode(before)?.resumedAt, nil, "恢复: 没恢复过的没有这一项")
    expectEqual((try? LyricPluginMeta.decode(before)?.encoded()).flatMap { String(data: $0, encoding: .utf8) }?.contains("resumedAt"), false,
                "恢复: 没恢复过的 meta.json 写出来不带这一项")
    let first = Date(timeIntervalSince1970: 1_795_780_800.25)
    expectEqual(plugins.markResumed(id, now: first), true, "恢复: 记得上")
    let afterFirst = (try? Data(contentsOf: metaFile)) ?? Data()
    let meta = LyricPluginMeta.decode(afterFirst)
    expectEqual(meta?.resumedAt, "2026-11-27T12:00:00.250Z", "恢复: 记下这一刻(带毫秒)")
    expectEqual([meta?.sha256, meta?.name, meta?.version, meta?.installedAt, meta?.sourceURL], ["00", "Flaky", "1.0.0", "2026-11-27T00:00:00Z", ""], "恢复: 别的键原样")
    expectEqual(meta?.hosts, ["lyrics.example.com"], "恢复: 确认过的主机名单原样")
    expectEqual(afterFirst == before, false, "恢复: meta.json 的内容变了(引擎按内容的指纹认)")
    expectEqual(plugins.markResumed(id, now: first.addingTimeInterval(0.5)), true, "恢复: 再恢复一次也记得上")
    expectEqual((try? Data(contentsOf: metaFile)) == afterFirst, false, "恢复: 隔半秒再恢复,内容又变一次")
    expectEqual(plugins.markResumed("com.example.missing"), false, "恢复: 没装的记不上")
    // 不合规的 id 指到插件目录外面、那里又正好有一份 meta.json 时也不写。
    let outsideName = "lyrimuse-selftest-escape-\(UUID().uuidString.lowercased())"
    let outside = root.deletingLastPathComponent().appendingPathComponent(outsideName, isDirectory: true)
    defer { try? fm.removeItem(at: outside) }
    try? fm.createDirectory(at: outside, withIntermediateDirectories: true)
    try? before.write(to: outside.appendingPathComponent(LyricPluginDirectory.metaName))
    expectEqual(plugins.markResumed("../" + outsideName), false, "恢复: 不合规的 id 不碰文件")
    expectEqual((try? Data(contentsOf: outside.appendingPathComponent(LyricPluginDirectory.metaName))) == before, true, "恢复: 插件目录外面的文件原样")
    let engineMeta = lyricPluginRepoText("lyrimuse-engine/pluginstore.go")
    expectEqual(engineMeta.contains("resumedAt"), false, "恢复: 引擎不读这一项的值,只看内容变没变")

    // 界面接线。
    let store = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    let page = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    let links = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/DebugDeepLinks.swift")
    let checkbox = sourceBody("struct LyricPluginSourceCheckbox: View {", in: page)
    expectEqual(sourceHas(checkbox, "let on = store.isShownOn(plugin.id)") && sourceHas(checkbox, "store.toggle(plugin.id, !store.isShownOn(plugin.id))"), true,
                "自动停用: 格子里的勾按「显示成开着」读、按 toggle 写")
    expectEqual(page.contains("store.setOn(plugin.id"), false, "自动停用: 界面不直接改名单")
    expectEqual(sourceHas(page, "case .autoDisabled(let text):\nText(text).foregroundStyle(.orange)"), true, "自动停用: 那一行写明原因")
    expectEqual(sourceHas(store, "func isShownOn(_ id: String) -> Bool { isOn(id) && !isAutoDisabled(id) }"), true, "自动停用: 开关显示成关着")
    expectEqual(sourceHas(store, "if on, isAutoDisabled(id) { resume(id) } else { setOn(id, on) }"), true, "自动停用: 再打开是恢复,不改名单")
    expectEqual(sourceHas(store, "guard isAutoDisabled(id), canToggle(id), directory.markResumed(id) else { return }"), true, "自动停用: 恢复要还有名额、写得上才算")
    expectEqual(sourceHas(store, "func canToggle(_ id: String) -> Bool { isShownOn(id) || !isAtEnableLimit }"), true, "自动停用: 开着的满了时恢复不了")
    expectEqual(sourceHas(store, "if let why = entry.autoDisabledReason { return LyricPluginRowState(kind: .autoDisabled(autoDisabledText(why)), code: reason, detail: entry.detail) }"), true,
                "自动停用: 行状态单列一种")
    expectEqual(sourceHas(store, #"reason == "memory" ? L10n.t("已自动停用：内存占用过高") : L10n.t("已自动停用：连续出错")"#), true, "自动停用: 两种原因各一句")
    expectEqual(sourceHas(store, "var isOff: Bool { kind == .disabled || kind == .enableBlocked || isAutoDisabled }"), true, "自动停用: 行按停用的样子画")
    expectEqual(sourceHas(store, "let autoDisabled = LyricPluginAutoDisabledTable.shared.ids") && sourceHas(store, "names[$0] != nil && !autoDisabled.contains($0)"), true,
                "自动停用: 搜索候选的来源可用情况不列被自动停用的")
    let active = sourceBody("func activeLyricPluginSourceNames(", in: store)
    expectEqual(active.isEmpty || active.contains("FileIO.read"), false, "自动停用: 每次重画都问的那个函数不直接读文件")
    // 那张表:几秒内只读一次状态文件,invalidate 之后当场重读。
    var loads = 0
    let table = LyricPluginAutoDisabledTable { loads += 1; return loads == 1 ? ["com.example.flaky"] : [] }
    expectEqual([table.ids, table.ids, table.ids], Array(repeating: ["com.example.flaky"], count: 3), "自动停用表: 读到的是状态文件里停用着的")
    expectEqual(loads, 1, "自动停用表: 几秒内只读一次")
    table.invalidate()
    expectEqual(table.ids, [], "自动停用表: 作废之后当场重读")
    expectEqual(loads, 2, "自动停用表: 重读只读一次")
    expectEqual(decoded?.autoDisabledIDs, ["com.example.flaky"], "自动停用表: 状态文件里挑出停用着的 id")
    expectEqual(LyricPluginStatusFile(updatedAt: 1, pid: 1, hostAvailable: true, plugins: [
        Entry(id: "a", state: "loaded"), Entry(id: "b", state: "not_loaded", reason: "disabled"),
        Entry(id: "c", state: "not_loaded", reason: "auto_disabled", detail: "errors")]).autoDisabledIDs, ["c"], "自动停用表: 加载着的、用户自己关的不算")
    expectEqual(sourceHas(links, "if allowed { store.toggle(id, on) }"), true, "自动停用: 调试深链拨开关走同一条路")
}

private struct Location: Hashable { let panel: String; let section: String? }

/// 实验室那一行入口(14 章决策 274):没有开关,整行点了进列表页,行尾是摘要;「歌词 › 来源」来源网格最后一格的加号
/// (14 章决策 261、14 章决策 268):两种匹配算法下都在、点了进列表页并留得下后退;列表页卡顶的提示。
private func lyricPluginSourcesEntry() {
    // 两种:一个都没装;装着就报开着且已加载的个数,全都停用着是 0 个。
    expectEqual(S.of(installed: 0, inUse: 0, problems: 0), .noneAdded, "入口摘要: 没有来源")
    expectEqual(S.of(installed: 0, inUse: 3, problems: 2), .noneAdded, "入口摘要: 没有来源时不看别的数")
    expectEqual(S.of(installed: 2, inUse: 0, problems: 0), .inUse(0, problems: 0), "入口摘要: 装着而全都停用着,照报 0 个")
    expectEqual(S.of(installed: 3, inUse: 2, problems: 0), .inUse(2, problems: 0), "入口摘要: 已启用的个数")
    expectEqual(S.of(installed: 3, inUse: 2, problems: 1), .inUse(2, problems: 1), "入口摘要: 带上异常的个数")
    expectEqual(S.of(installed: 1, inUse: 0, problems: 1), .inUse(0, problems: 1), "入口摘要: 全是异常时照报 0 个")

    expectEqual(B.of(hostAvailable: nil, anyOn: false, engineRunning: true), nil, "列表页提示: 没有开着的来源时不说")
    expectEqual(B.of(hostAvailable: nil, anyOn: false, engineRunning: false), nil, "列表页提示: 没有开着的来源时不说引擎没在跑")
    expectEqual(B.of(hostAvailable: false, anyOn: false, engineRunning: true), .hostUnavailable, "列表页提示: 缺运行组件优先")
    expectEqual(B.of(hostAvailable: false, anyOn: true, engineRunning: false), .hostUnavailable, "列表页提示: 缺运行组件排在引擎没在跑前面")
    expectEqual(B.of(hostAvailable: true, anyOn: true, engineRunning: false), .engineNotRunning, "列表页提示: 有来源开着而引擎没在跑")
    expectEqual(B.of(hostAvailable: nil, anyOn: true, engineRunning: false), .engineNotRunning, "列表页提示: 还没有状态文件、引擎没在跑")
    expectEqual(B.of(hostAvailable: true, anyOn: true, engineRunning: true), nil, "列表页提示: 一切正常时不说")

    let store = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    let page = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    let settings = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/SettingsView.swift")
    let labs = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LabsPage.swift")

    // 整套功能没有总开关:App 里没有翻它、读它的地方,添加来源时只写这个来源自己的开关。
    for (name, text) in [("LyricPluginStore", store), ("LyricPluginsPage", page), ("LabsPage", labs), ("SettingsView", settings),
                         ("LyricPluginUpdateChecker", lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginUpdateChecker.swift"))] {
        expectEqual(text.contains("lyricPluginsEnabled") || text.contains("setEnabled(") || text.contains("masterEnabled") || text.contains(".switchedOff"),
                    false, "没有总开关: \(name) 里不读、不翻、不提")
    }
    let install = sourceBody("func install(script: Data, validation: LyricPluginValidation, sourceURL: String? = nil, fromUpdateCheck: Bool = false) throws {", in: store)
    expectEqual(sourceHas(install, "guard !installed.contains(where: { $0.id == plugin.id }) else { return }")
                    && sourceHas(install, "setting.setOn(plugin.id, !isAtEnableLimit) features.lyricPlugins = setting Task { await features.save() }"), true,
                "没有总开关: 新装的来源写进名单就生效,已装的不动开关")
    expectEqual(install.contains(".enabled"), false, "没有总开关: 添加来源不写别的开关")

    // 实验室那一行:跟同页外部服务那组同一种入口行(LabsEntryRow),行尾是摘要,没有开关。
    let labsCard = sourceBody("struct LyricPluginsLabsCard: View {", in: page)
    expectEqual(sourceHas(labsCard, #"SettingsCard { LabsEntryRow(title: L10n.t("自定义歌词来源"), intro: L10n.t("通过自行添加的脚本获取歌词"), statusWrapsBelow: true, action: openList) { lyricPluginFeatureIcon(size: 28) } status: { LyricPluginsSummaryLabel() } }"#),
                true, "实验室入口: 卡里只有一行入口行,用的是同页入口行那一个件,图标是功能的紫色花括号块,点了调 openList,行尾是摘要,放不下时挪到说明下面")
    expectEqual(labsCard.contains("Toggle(") || labsCard.contains("Binding(") || labsCard.contains("CardDivider()") || labsCard.contains("SettingsLinkRow"), false,
                "实验室入口: 没有开关,也没有第二行,不另用别的行组件")
    expectEqual(sourceHas(labsCard, ".settingsPolling(every: 3, runsOnAppear: true) { store.refresh() }"), true, "实验室入口: 摘要定时重读")
    expectEqual(sourceHas(labs, "LyricPluginsLabsCard(openList: openLyricPlugins) SettingsCard { let destinations = AccountDestination.allCases.filter(\\.livesInLabs)")
                    && sourceCount(labs, "LyricPluginsLabsCard(") == 1, true, "实验室入口: 一直在实验室页上,跟下面那张卡之间不隔着条件")
    expectEqual(sourceHas(labs, "LabsEntryRow(title: destination.title, intro: destination.intro, action: { open(destination) }) { accountIconBadge(destination, size: 28, cornerRadius: 7) } status: {")
                    && sourceCount(labs, "LabsEntryRow(") == 1 && !labs.contains("LabsFeatureRow"), true,
                "实验室入口: 外部服务那组也画 LabsEntryRow,两种入口行不再各写一份")
    expectEqual(sourceHas(labs, "if index > 0 { LabsEntryDivider() } LabsEntryRow(")
                    && sourceHas(sourceBody("struct LabsEntryDivider: View {", in: labs),
                                 "static let iconSize: CGFloat = 28 var body: some View { Divider() .padding(.leading, SettingsRowMetrics.horizontalPadding + Self.iconSize + SettingsRowMetrics.iconTextSpacing) }")
                    && !labs.contains("if index > 0 { CardDivider() }"), true,
                "实验室入口: 入口行之间的分隔线从文字左边起(28pt 图标块),不用设置行那种按 20pt 图标列算的 CardDivider")
    expectEqual(sourceHas(settings, "case .labs: LabsPage(openLyricPlugins: { selection = .lyricPlugins })"), true,
                "实验室入口: 去的是自定义歌词来源列表页")
    let entryRow = sourceBody("struct LabsEntryRow<Icon: View, Status: View>: View {", in: labs)
    expectEqual(sourceHas(entryRow, ".contentShape(Rectangle())") && sourceHas(entryRow, ".onTapGesture(perform: action)")
                    && sourceHas(entryRow, ".accessibilityAddTraits(.isButton)") && sourceHas(entryRow, ".fill(Color.primary.opacity(hovering ? 0.05 : 0))"),
                true, "实验室入口: 入口行整行可点、悬停淡灰,旁白读成按钮")
    expectEqual(sourceHas(entryRow, "Text(title) .font(.system(size: 13)) Text(intro) .font(.system(size: 11.5)) .foregroundStyle(.secondary)")
                    && sourceHas(entryRow, ".padding(.horizontal, SettingsRowMetrics.horizontalPadding) .padding(.vertical, 10)")
                    && sourceHas(entryRow, "status() .font(.system(size: 12)) .lineLimit(1)")
                    && sourceHas(entryRow, "static var statusMaxWidth: CGFloat { 200 }"),
                true, "实验室入口: 名字 13pt、说明 11.5pt、状态 12pt 单行、最宽 200,左右 14、上下 10")
    expectEqual(sourceHas(entryRow, "if statusWrapsBelow { ViewThatFits(in: .horizontal) { row { LabsStatusWidthGate(maxWidth: Self.statusMaxWidth) { styledStatus.fixedSize() } } below: { EmptyView() } row { EmptyView() } below: { styledStatus.padding(.top, 2) } } } else { row { styledStatus.frame(maxWidth: Self.statusMaxWidth, alignment: .trailing) } below: { EmptyView() } }"),
                true, "实验室入口: 摘要放得下就在行尾、不截断,超宽或整行放不下挪到说明下面,箭头留在行尾;不挪的行照旧截断")
    expectEqual(sourceHas(sourceBody("private struct LabsStatusWidthGate: Layout {", in: labs), "width: ideal.width > maxWidth ? 100_000 : ideal.width"),
                true, "实验室入口: 摘要比最宽还宽时,行尾那一档量出来放不下")
    expectEqual(lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/SettingsDesignSystem.swift").contains("accessoryWrapsBelow"), false,
                "实验室入口: 设计系统的入口行不再留只给这一行用的挪行开关")

    // 摘要:读 Store 的那一份,只有两种说法。
    expectEqual(sourceHas(sourceBody("var summary: LyricPluginsSummary {", in: store),
                          ".of(installed: installed.count, inUse: inUseCount, problems: problemCount)"),
                true, "入口摘要: 取装着的个数、已加载的个数、异常的个数")
    let label = sourceBody("struct LyricPluginsSummaryLabel: View {", in: page)
    expectEqual(sourceHas(label, "switch store.summary {"), true, "入口摘要: 视图按 Store 的那一份画")
    expectEqual(sourceHas(label, "@ObservedObject private var features = FeatureSettingsStore.shared")
                    && sourceHas(label, "@ObservedObject private var store = LyricPluginStore.shared"), true,
                "入口摘要: 来源的开关或来源变了跟着重画")
    expectEqual(sourceHas(label, #"case .noneAdded: Text(L10n.t("尚未添加")).foregroundStyle(.secondary)"#)
                    && !label.contains("未开启") && sourceCount(label, "case .") == 2, true,
                "入口摘要: 没有来源一句,此外只有已启用那一种,没有「未开启」")
    expectEqual(sourceHas(label, #"Text(String(format: L10n.plural("已启用 %@ 个", count: inUse), inUse.formatted()))"#)
                    && sourceHas(label, #"if problems > 0 { Text(verbatim: " · ").foregroundStyle(.secondary) Text(String(format: L10n.plural("%@ 个异常", count: problems), problems.formatted())) .foregroundStyle(.orange) }"#),
                true, "入口摘要: 已启用的个数,有异常时跟橙色的个数")
    expectEqual(sourceCount(labsCard, "LyricPluginsSummaryLabel()"), 1, "入口摘要: 实验室那一行画这一个")
    expectEqual(sourceCount(page, "LyricPluginsSummaryLabel()"), 1, "入口摘要: 只有实验室卡画摘要")
    expectEqual(sourceCount(page, #"L10n.plural("已启用 %@ 个""#), 1, "入口摘要: 那一句只写一处")
    expectEqual(sourceCount(page, #"L10n.plural("%@ 个异常""#), 1, "入口摘要: 异常那一句只写一处")

    // 加号:来源网格的最后一格,点了进列表页;悬停说明和旁白同一句;不套任何条件、不是玻璃底。
    let tile = sourceBody("struct LyricPluginsAddTile: View {", in: page)
    expectEqual(sourceHas(tile, #"Button { AppActions.shared.requestSettings(.lyricPlugins) } label: { Image(systemName: "plus")"#), true,
                "加号: 图案是加号,点了进自定义歌词来源列表页")
    expectEqual(sourceHas(tile, #".hoverNote(L10n.t("添加自定义歌词来源")) .accessibilityLabel(L10n.t("添加自定义歌词来源"))"#), true,
                "加号: 悬停说明和旁白都是「添加自定义歌词来源」")
    expectEqual(tile.contains(".help(") || tile.contains("FeatureSettingsStore") || tile.contains("settingsCardBackground"), false,
                "加号: 不挂系统 tooltip、不读设置、不画成开着的来源那种玻璃底")
    expectEqual(sourceHas(tile, "StrokeStyle(lineWidth: 1, dash: [4, 3])"), true, "加号: 虚线框")
    expectEqual(sourceHas(tile, ".settingsPolling(every: 3, runsOnAppear: true) { LyricPluginStore.shared.refresh() }"), true,
                "加号: 开着「歌词 › 来源」页时照样刷新插件仓库")

    let card = sourceBody("private var sourcesCard: some View {", in: settings)
    let grid = sourceBody("private func sourceGrid(_ sources: [LyricsSource], plugins: [InstalledLyricPlugin]) -> some View {", in: settings)
    expectEqual(sourceHas(grid, "ForEach(sources) { source in sourceTile(source) } ForEach(plugins) { plugin in LyricPluginSourceTile(plugin: plugin) } LyricPluginsAddTile() }"), true,
                "歌词来源卡: 内置来源、自定义歌词来源、加号依次排,加号是最后一格")
    expectEqual(sourceCount(settings, "LyricPluginsAddTile()"), 1, "歌词来源卡: 加号只在网格里那一处")
    expectEqual(sourceHas(card, "CardDivider() if disabled.isEmpty && disabledPlugins.isEmpty { SettingsRawRow { sourceGrid([], plugins: []) .padding(.bottom, 4) } } else {"), true,
                "歌词来源卡: 顺序优先而来源全开时网格里只剩加号,照样画出来")
    expectEqual(sourceHas(card, "} else { SettingsRawRow { sourceGrid(LyricsSource.settingsDisplayOrder, plugins: lyricPluginStore.installed) .padding(.bottom, 4) } } }"), true,
                "歌词来源卡: 智能算法那一支是来源网格,卡里最后一行就是它")
    expectEqual(card.contains("LyricPluginsEntryRow") || card.contains("SettingsLinkRow") || card.contains("LyricPluginsSummaryLabel")
                    || page.contains("LyricPluginsEntryRow"), false, "歌词来源卡: 卡底不再有「自定义歌词来源」那一行")
    expectEqual(sourceHas(grid, "} LyricPluginsAddTile() }") && !grid.contains("if "), true, "歌词来源卡: 加号不套条件,一直在")

    // 跳转走设置窗口那条公共入口,位置变化由根视图记进前进 / 后退。
    expectEqual(sourceHas(settings, ".onReceive(AppActions.shared.selectionRequests) { item in selection = item"), true,
                "加号跳转: 设置窗口接到请求就换页")
    expectEqual(sourceHas(settings, ".onChange(of: currentLocation) { _, location in"), true, "加号跳转: 位置变化记进前进 / 后退")
    var history = NavigationHistory<Location>()
    history.seed(Location(panel: "lyrics", section: "fetch"))
    history.record(Location(panel: SettingsDeepLink.lyricPluginsPath, section: nil))
    expectEqual(history.canGoBack, true, "加号跳转: 进了列表页能后退")
    expectEqual(history.goBack(), Location(panel: "lyrics", section: "fetch"), "加号跳转: 后退回到「歌词 › 来源」")
    expectEqual(history.goForward(), Location(panel: SettingsDeepLink.lyricPluginsPath, section: nil), "加号跳转: 前进再回列表页")

    // 列表页卡顶的提示:只有缺运行组件、引擎没在跑两种,没有「未开启」和「启用」。
    expectEqual(sourceHas(sourceBody("var banner: LyricPluginBanner? {", in: store),
                          ".of(hostAvailable: status?.hostAvailable, anyOn: FeatureSettingsStore.shared.anyLyricPluginOn, engineRunning: engineRunning)"),
                true, "列表页提示: 按状态文件、有没有来源开着、引擎在不在判")
    expectEqual(store.contains("自定义歌词来源未开启") || page.contains("自定义歌词来源未开启") || page.contains("switchedOffRow")
                    || page.contains(#"L10n.t("启用")"#), false, "列表页提示: 没有「未开启」那一条,也没有「启用」按钮")
    let l10n = lyricPluginRepoText("lyrimuse/Localization/Localizable.xcstrings")
    expectEqual(l10n.isEmpty || sourceBytes(l10n, contain: "自定义歌词来源未开启"), false, "列表页提示: 用不到的那条文案从目录里删掉")
    expectEqual(sourceHas(page, "if store.installed.isEmpty { emptyState } else {"), true, "列表页: 没有来源时照旧是带「添加…」的空状态")
}

/// 「歌词 › 来源」格子里的自定义歌词来源(14 章第 11 节):装着的来源各占一格,勾选就是它的开关(写 features `lyric_plugins.plugins`
/// 名单,引擎口径不变);「已开启 N / M」把它们算进去;列表页只管添加、更新、配置、删除,没有开关。
private func lyricPluginSourceGrid() {
    let settings = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/SettingsView.swift")
    let page = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    let store = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    let card = sourceBody("private var sourcesCard: some View {", in: settings)

    // 计数:内置来源加装着的自定义来源,开着的按勾数(被自动停用的勾是空的,不算)。
    expectEqual(sourceHas(card, "LyricsSource.settingsDisplayOrder.filter { features.lyricsSources.contains($0) }.count + lyricPluginStore.enabledCount")
                    && sourceHas(card, "LyricsSource.settingsDisplayOrder.count + lyricPluginStore.installed.count"), true,
                "格子计数: 已开启 N / M 把自定义来源算进去")
    expectEqual(sourceHas(store, "var enabledCount: Int { installed.filter { isShownOn($0.id) }.count }"), true,
                "格子计数: 开着的按勾的样子数,被自动停用的不算")

    // 两种算法下格子里的自定义来源:智能是全部装着的;顺序优先时名单里开着的在顺序表里,没开的落在「未启用的来源」。
    expectEqual(sourceHas(card, "let disabledPlugins = lyricPluginStore.offPlugins") && sourceHas(card, "sourceGrid(disabled, plugins: disabledPlugins)"), true,
                "格子: 顺序优先时没开的自定义来源在「未启用的来源」里")
    expectEqual(sourceHas(store, "var offPlugins: [InstalledLyricPlugin] { installed.filter { !isOn($0.id) } }"), true,
                "格子: 「未启用」只看名单,跟顺序表(名单里开着的)不重不漏")
    expectEqual(sourceHas(sourceBody("var priorityListIDs: [String]", in: store), "installed.map(\\.id).filter { isOn($0) }"), true,
                "格子: 顺序表那一份是名单里开着的,跟「未启用」互补")

    // 一格的样子和行为。
    let tile = sourceBody("struct LyricPluginSourceTile: View {", in: page)
    expectEqual(sourceHas(tile, "LyricPluginSourceCheckbox(plugin: plugin) Spacer(minLength: 0)"), true, "格子: 一格是一颗勾")
    expectEqual(sourceHas(tile, "if let note = store.priorityListNote(plugin.id) {")
                    && sourceHas(tile, "AppActions.shared.requestSettings(.lyricPlugins) store.open(.detail(id: plugin.id))")
                    && sourceHas(tile, ".hoverNote(note) .accessibilityLabel(note)")
                    && sourceHas(tile, #"Image(systemName: "exclamationmark.circle.fill")"#), true,
                "格子: 开着却没在用(需要完成设置、被自动停用、没加载)时尾部一颗橙色感叹号,悬停是原因,点了开详情")
    expectEqual(tile.contains("testSource") || tile.contains("sourceTestStates"), false, "格子: 自定义来源不带测试小图标")
    expectEqual(sourceHas(tile, "if store.isShownOn(plugin.id) { Color.clear.settingsCardBackground(cornerRadius: 10) } else { shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }"), true,
                "格子: 底跟内置来源格同一套")
    expectEqual(sourceHas(tile, "@State private var hovering = false"), true, "格子: 悬停状态在格子自己身上")
    // 开没开读的是 features 里的名单:格子和勾都要观察 FeatureSettingsStore,不然勾了之后不重画、下一次按下去还按旧值翻。
    expectEqual(sourceHas(tile, "@ObservedObject private var features = FeatureSettingsStore.shared"), true, "格子: 名单变了底跟着换")
    expectEqual(sourceHas(sourceBody("struct LyricPluginSourceCheckbox: View {", in: page), "@ObservedObject private var features = FeatureSettingsStore.shared"), true,
                "格子: 名单变了勾跟着重画")
    expectEqual(sourceBody("struct LyricPluginSourceCheckbox: View {", in: page).contains("store.toggle(plugin.id, !on)"), false,
                "格子: 按下时现读开没开,不用上一次画的时候记下的值")
    for owner in ["private struct LyricPluginRow: View {", "struct LyricPluginDetailSheet: View {"] {
        expectEqual(sourceHas(sourceBody(owner, in: page), "@ObservedObject private var features = FeatureSettingsStore.shared"), true,
                    "状态句: \(owner) 按名单算状态,要观察名单")
    }
    let checkbox = sourceBody("struct LyricPluginSourceCheckbox: View {", in: page)
    expectEqual(sourceHas(checkbox, "LyricSourceCheckLabel(name: plugin.displayName, color: LyricPluginSourceIcon.tint(plugin.id), on: on)"), true,
                "格子: 勾的样子跟内置来源同一个件,圆点填首字母块的颜色")
    expectEqual(sourceHas(sourceBody("id: String, name: String, note: String, color: Color, on: Bool, toggle: @escaping (Bool) -> Void", in: settings),
                          "LyricSourceCheckLabel(name: name, color: color, on: on)"), true,
                "格子: 内置来源的勾也画这一个件")
    expectEqual(sourceHas(checkbox, ".accessibilityAddTraits(on ? [.isSelected] : [])"), true, "格子: 旁白读得出勾没勾")
    expectEqual(checkbox.contains("setOn(") || checkbox.contains("features.lyricPlugins"), false, "格子: 不绕开 toggle 直接改名单")
    // 写的是 features 的名单:toggle → setOn → LyricPluginsSetting.setOn,跟以前列表页开关同一条路。
    expectEqual(sourceHas(store, "if on, isAutoDisabled(id) { resume(id) } else { setOn(id, on) }")
                    && sourceHas(sourceBody("func setOn(_ id: String, _ on: Bool) {", in: store), "setting.setOn(id, on) features.lyricPlugins = setting Task { await features.save() }"), true,
                "格子: 勾写的是 lyric_plugins.plugins 名单")
    var setting = LyricPluginsSetting()
    setting.setOn("com.example.grid-a", true)
    setting.setOn("com.example.grid-b", true)
    setting.setOn("com.example.grid-a", false)
    expectEqual(setting.isOn("com.example.grid-a"), false, "格子: 勾掉后名单里没有它")
    expectEqual(setting.isOn("com.example.grid-b"), true, "格子: 别的来源不受影响")
    expectEqual(setting.anyOn, true, "格子: 名单里还有开着的,引擎照常干活")

    // 列表页:除「自动检查更新」外没有开关;卡底一行指到「歌词 › 来源」。
    expectEqual(sourceCount(page, "Toggle(L10n.t("), 3, "列表页: 只剩「自动检查更新」「独立来源」和添加面板的确认勾选三个开关")
    expectEqual(page.contains("Toggle(plugin.displayName"), false, "列表页: 来源行和详情面板都没有来源的开关")
    let body = sourceBody("struct LyricPluginsPage: View {", in: page)
    expectEqual(sourceHas(body, "LyricPluginRow(plugin: plugin) } switchesHint }"), true, "列表页: 有来源时卡底一行指引")
    let hint = sourceBody("private var switchesHint: some View {", in: page)
    expectEqual(sourceHas(hint, "UserDefaults.standard.set(SettingsSearchCatalog.lyricsSectionDefault, forKey: SettingsSearchCatalog.lyricsSectionKey) AppActions.shared.requestSettings(.tab(.lyrics))")
                    && sourceHas(hint, #"Text(L10n.t("在「歌词 › 来源」中启用或停用"))"#), true,
                "列表页: 指引点了翻到「歌词 › 来源」")
    expectEqual(SettingsSearchCatalog.lyricsSectionDefault, "fetch", "列表页: 指引落在「来源」段")
    let l10n = lyricPluginRepoText("lyrimuse/Localization/Localizable.xcstrings")
    expectEqual(l10n.isEmpty || sourceBytes(l10n, contain: "在「歌词 › 来源」中启用或停用"), true, "列表页: 指引的文案在目录里")
}

/// 列表页(14 章第 11 节):重新排过之后每个入口都还在,两张卡、行的尺寸跟实验室页的入口行一致。
private func lyricPluginListPage() {
    let page = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    let body = sourceBody("struct LyricPluginsPage: View {", in: page)
    expectEqual(sourceHas(body, #"SettingsPage(title: L10n.t("自定义歌词来源"), subtitle: L10n.t("实验性功能，脚本接口可能在后续版本中变更"))"#), true,
                "列表页: 页头的实验性说明")
    expectEqual(sourceHas(body, #"SettingsCardHeader(title: L10n.t("来源"), subtitle: L10n.t("脚本由你自行选择和添加，Lyrimuse 不对其进行审核")) { if !store.installed.isEmpty { addButton } }"#), true,
                "列表页: 划界那一句是来源卡的卡头说明,有没有来源都在;有来源时卡头是「添加…」")
    expectEqual(sourceCount(page, #"L10n.t("脚本由你自行选择和添加，Lyrimuse 不对其进行审核")"#), 1, "列表页: 划界那一句只写一处")
    expectEqual(page.contains("LyricPluginsFooter") || page.contains("SettingsCard(cornerRadius: 18)"), false,
                "列表页: 卡下那一行去掉了,两张卡同一个圆角")
    let add = sourceBody("private var addButton: some View {", in: page)
    expectEqual(sourceHas(add, #"SettingsGlassActionMenu(title: L10n.t("添加…"), systemImage: "plus", entries: ["#)
                    && sourceHas(add, ".disabled(!store.canAdd)"), true, "列表页: 卡头「添加…」是玻璃动作菜单,缺运行组件时不能点")
    let empty = sourceBody("private var emptyState: some View {", in: page)
    expectEqual(sourceHas(empty, #"Text(L10n.t("尚无自定义来源"))"#) && sourceHas(empty, #"Text(L10n.t("通过自行添加的脚本获取歌词"))"#), true,
                "空状态: 说清这一页做什么")
    expectEqual(sourceHas(empty, #"addPathButton(L10n.t("选择文件…"), systemImage: "doc") { store.chooseFile() }"#)
                    && sourceHas(empty, #"addPathButton(L10n.t("粘贴地址…"), systemImage: "link") { store.pasteAddress() }"#)
                    && sourceHas(empty, ".disabled(!store.canAdd)") && !empty.contains("addButton"), true,
                "空状态: 两条添加的路各是一颗按钮,不收进菜单")
    let row = sourceBody("private struct LyricPluginRow: View {", in: page)
    expectEqual(sourceHas(row, "LyricPluginSourceIcon(id: plugin.id, name: plugin.displayName, size: LyricPluginsPageMetrics.iconSize) .opacity(state.isOff ? 0.45 : 1)"), true,
                "来源行: 28pt 首字母图标块,停用时变淡")
    expectEqual(row.contains("Toggle(") || row.contains("store.toggle(") || row.contains("store.setOn("), false,
                "来源行: 没有开关,状态只读(开关在「歌词 › 来源」的格子里)")
    expectEqual(sourceHas(row, ".onTapGesture(perform: showDetail)")
                    && sourceHas(row, "private func showDetail() { store.pendingSheet = .detail(plugin.id) }"), true, "来源行: 点一行开详情面板")
    expectEqual(sourceHas(row, "LyricPluginsPageRow(labelAction: showDetail) {")
                    && sourceHas(sourceBody("private var labelColumn: some View {", in: page),
                                 "column .accessibilityElement(children: .combine) .accessibilityAddTraits(.isButton) .accessibilityAction { labelAction() }")
                    && !row.contains(".accessibilityElement(children: .contain)"), true,
                "来源行: 名字和说明是一个可按的辅助功能元素,按了同样开详情;开关和「⋯」各自还在")
    expectEqual(sourceHas(row, #"Button(L10n.t("重新确认…")) { store.reconfirm(plugin) }"#), true, "来源行: 再确认一次就能用的有「重新确认…」")
    expectEqual(sourceHas(row, #"SettingsGlassActionMenu(systemImage: "ellipsis", height: 22, help: L10n.t("更多"), entries: LyricPluginActionMenu(plugin, store: store, showDetail: showDetail).glassEntries) .accessibilityLabel(L10n.t("更多"))"#), true,
                "来源行: 行尾「⋯」的项取自共用的菜单定义,带「详情…」")
    expectEqual(sourceHas(row, ".actionContextMenu { LyricPluginActionMenu(plugin, store: store, showDetail: showDetail).contextMenuItems }"), true,
                "来源行: 右键菜单取自同一份菜单定义,带「详情…」")
    let menu = sourceBody("struct LyricPluginActionMenu {", in: page)
    for (title, call) in [("详情…", "showDetail"), ("在访达中显示", "store.revealInFinder(plugin)"), ("删除…", "store.requestDelete(plugin.id)")] {
        expectEqual(sourceHas(menu, #".action(L10n.t("\#(title)")"#) && sourceHas(menu, call), true, "动作菜单: 有「\(title)」")
        expectEqual(sourceCount(page, #"L10n.t("\#(title)")"#), 1, "动作菜单: 「\(title)」只在共用的菜单定义里写一处")
    }
    expectEqual(sourceHas(menu, #"if let showDetail { items.append(.action(L10n.t("详情…"), symbol: "info.circle", destructive: false, showDetail)) }"#)
                    && menu.range(of: "L10n.t(\"详情…\")")?.lowerBound ?? menu.endIndex < menu.range(of: "store.canCheckForUpdate(plugin)")?.lowerBound ?? menu.startIndex, true,
                "动作菜单: 「详情…」只在调用方给了 showDetail 时有,排第一项")
    expectEqual(sourceHas(menu, "if store.canCheckForUpdate(plugin) { let title = store.pendingUpdate(plugin) != nil ? L10n.t(\"更新…\") : L10n.t(\"检查更新\") let symbol = store.pendingUpdate(plugin) != nil ? \"arrow.down.circle\" : \"arrow.triangle.2.circlepath\" items.append(.action(title, symbol: symbol, destructive: false) { store.checkForUpdate(plugin.id) }) }"), true,
                "动作菜单: 检查更新只在有更新地址时有,已经查到新版时写「更新…」、点了开更新面板")
    expectEqual(sourceCount(page, #"L10n.t("检查更新")"#), 2, "动作菜单: 「检查更新」只在菜单定义和详情信息表地址后面那颗按钮里写")
    expectEqual(sourceHas(menu, #"items.append(.action(L10n.t("删除…"), symbol: "trash", destructive: true) {"#)
                    && sourceHas(menu, "case let .action(title, symbol, destructive, perform): destructive ? .destructiveAction(title, symbol: symbol, perform) : .action(title, symbol: symbol, perform)")
                    && sourceHas(menu, "Button(title, systemImage: symbol, role: destructive ? .destructive : nil, action: perform)"), true,
                "动作菜单: 「⋯」和右键菜单都按同一张表逐项画,「删除…」在两种菜单里都是破坏性的红字")
    let design = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/SettingsDesignSystem.swift")
    expectEqual(sourceHas(sourceBody("struct SettingsGlassMenuEntries: View {", in: design),
                          "case let .destructiveAction(title, symbol, action): GlassPopoverMenuRow(title: title, symbol: symbol, checked: false, showsCheck: false, destructive: true) {")
                    && sourceHas(sourceBody("private struct GlassPopoverMenuRow: View {", in: design),
                                 ".foregroundStyle(hovered ? Color.white : destructive ? Color.red : Color.primary)"), true,
                "动作菜单: 玻璃浮层里的破坏性动作画红字,悬停红底白字")
    let metrics = sourceBody("private enum LyricPluginsPageMetrics {", in: page)
    let labsRow = sourceBody("struct LabsEntryRow<Icon: View, Status: View>: View {",
                             in: lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LabsPage.swift"))
    expectEqual(sourceHas(metrics, "static let iconSize: CGFloat = 28") && sourceHas(metrics, "static let verticalPadding: CGFloat = 10")
                    && sourceHas(labsRow, ".padding(.vertical, 10)") && sourceHas(labsRow, ".font(.system(size: 11.5))")
                    && sourceHas(sourceBody("struct LyricPluginsLabsCard: View {", in: page), "lyricPluginFeatureIcon(size: 28)"), true,
                "行的尺寸: 跟实验室页的入口行同一套")
    let options = sourceBody("private var optionsCard: some View {", in: page)
    expectEqual(sourceHas(options, #"Button(L10n.t("编写说明")) { ExternalOpener.open(LyricPluginGuideLink.url(language: L10n.current)) } .buttonStyle(LyricPluginsLinkRowStyle(systemImage: "book.fill", tint: 0xFF8A00, top: 0xFFA126))"#), true,
                "编写说明: 跟自动检查更新同一张卡里的一行")
}

/// 设置项:清单声明、`settings.json` 的读写、必填没填、更新后只留还声明着的;引擎那头读的是同一份文件、同样的键。
private func lyricPluginSettingsModel() {
    let server = LyricPluginSettingDecl(name: "server", type: "text", label: "Server address", placeholder: "http://127.0.0.1:8765", required: true)
    let library = LyricPluginSettingDecl(name: "library", type: "text", label: "Library")
    let token = LyricPluginSettingDecl(name: "token", type: "secret", label: "Access token", description: "From the admin page")
    let decls = [server, library, token]

    // plugin-validate 报告里的样子(引擎 pluginSettingReport)解得出来,装的时候原样记进 meta.json。
    let report = Data(#"""
    {"ok":true,"sha256":"aa","manifest":{"id":"com.example.settings","name":"S","version":"1.0.0","hosts":["lyrics.example.com"],"provides":["line"],
     "settings":[{"name":"server","type":"text","label":"Server address","placeholder":"http://127.0.0.1:8765","required":true},
                 {"name":"library","type":"text","label":"Library","required":false},
                 {"name":"token","type":"secret","label":"Access token","description":"From the admin page","required":false}]}}
    """#.utf8)
    let validation = LyricPluginValidation.decode(report)
    expectEqual(validation?.manifest?.settings?.map(\.name), ["server", "library", "token"], "设置项: 核对报告里的声明解得出来")
    expectEqual(validation?.manifest?.settings?.map(\.isSecret), [false, false, true], "设置项: 认得出凭据项")
    expectEqual(validation?.manifest?.settings?.map(\.isRequired), [true, false, false], "设置项: 认得出必填项")
    let meta = validation.map { LyricPluginMeta(validation: $0, installedAt: Date(timeIntervalSince1970: 0)) }
    let metaText = (try? meta?.encoded()).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    expectEqual(sourceHas(metaText, #""name" : "token""#) && sourceHas(metaText, #""type" : "secret""#), true, "设置项: 确认过的声明记进 meta.json")
    expectEqual(LyricPluginMeta.decode(Data(metaText.utf8))?.settings, validation?.manifest?.settings, "设置项: meta.json 读回来是同一份声明")
    let engineMeta = lyricPluginRepoText("lyrimuse-engine/pluginstore.go")
    expectEqual(sourceHas(engineMeta, #"Settings []json.RawMessage `json:"settings"`"#) && sourceHas(engineMeta, "if *decl.Type == pluginSettingSecret {"), true,
                "设置项: 引擎从 meta.json 的 settings 读确认过的凭据项")

    // settings.json:键和版本跟引擎读的一样。
    var user = LyricPluginUserSettings(values: ["server": " http://127.0.0.1:8765 ", "library": "  "], secrets: ["token": "rev-1"])
    let encoded = (try? user.encoded()).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    expectEqual(sourceHas(encoded, #""version" : 1"#) && sourceHas(encoded, #""values" : {"#) && sourceHas(encoded, #""secrets" : {"#), true,
                "设置项: settings.json 的三个键")
    let engineSettings = lyricPluginRepoText("lyrimuse-engine/pluginsettings.go")
    for key in ["version", "values", "secrets"] {
        expectEqual(sourceHas(engineSettings, "`json:\"\(key)\"`"), true, "设置项: 引擎读 settings.json 的 \(key)")
    }
    expectEqual(sourceHas(engineSettings, #"pluginSettingsFileName = "settings.json""#) && LyricPluginUserSettings.fileName == "settings.json", true,
                "设置项: 文件名两边一样")
    expectEqual(sourceHas(engineSettings, "pluginSettingsFileVersion = \(LyricPluginUserSettings.currentVersion)"), true, "设置项: 版本号两边一样")
    expectEqual(sourceHas(engineSettings, "pluginSettingTextMaxBytes = \(LyricPluginSettingDecl.maxTextBytes)"), true, "设置项: 文本上限两边一样")
    expectEqual(sourceHas(lyricPluginRepoText("lyrimuse-engine/pluginsecrets.go"), "pluginSecretMaxBytes = \(LyricPluginSettingDecl.maxSecretBytes)"), true,
                "设置项: 凭据上限两边一样")
    expectEqual(LyricPluginUserSettings.decode(Data(encoded.utf8)), user, "设置项: settings.json 往返")
    expectEqual(LyricPluginUserSettings.decode(Data(#"{"version":2,"values":{"server":"x"}}"#.utf8)), nil, "设置项: 不是这一版的 settings.json 不读")
    expectEqual(LyricPluginUserSettings.decode(Data(#"{"version":1}"#.utf8)), LyricPluginUserSettings(), "设置项: 只有版本号的 settings.json 是一项都没填")

    expectEqual(decls.map(user.isFilled), [true, false, true], "设置项: 只有空白的 text 项算没填")
    expectEqual(user.missing(decls), [], "设置项: 必填的填了")
    expectEqual(LyricPluginUserSettings().missing(decls), ["server"], "设置项: 必填的没填列出来,可不填的不列")
    expectEqual(LyricPluginUserSettings(secrets: ["token": ""]).isFilled(token), false, "设置项: 记号是空串的凭据算没填")
    let dropped = user.prune(keeping: [server, LyricPluginSettingDecl(name: "token", type: "text", label: "T")])
    expectEqual(dropped, ["token"], "设置项: 更新后不再是凭据项的,从凭据记录里去掉并报出来")
    expectEqual(user.values.keys.sorted(), ["server"], "设置项: 更新后不再声明的 text 项去掉")
    expectEqual(user.secrets, [:], "设置项: 更新后不再是凭据项的,凭据记录里不留")

    expectEqual(LyricPluginSettingDecl.cleaned("  abc \n", maxBytes: 8), "abc", "设置项: 存之前去掉首尾空白")
    expectEqual(LyricPluginSettingDecl.cleaned("   ", maxBytes: 8), nil, "设置项: 只有空白不存")
    expectEqual(LyricPluginSettingDecl.cleaned("a\nb", maxBytes: 8), nil, "设置项: 中间带换行不存")
    expectEqual(LyricPluginSettingDecl.cleaned(String(repeating: "x", count: 9), maxBytes: 8), nil, "设置项: 超过上限不存")
    expectEqual(LyricPluginSettingDecl.cleaned("字字字", maxBytes: 8), nil, "设置项: 上限按字节算")
    expectEqual(LyricPluginSettingDecl.cleaned(String(repeating: "x", count: 8), maxBytes: 8) != nil, true, "设置项: 恰好到上限能存")

    // 读改写:来源没装着不写;改完是空的删文件;内容没变不动文件。
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-settings-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let directory = LyricPluginDirectory(root: root.appendingPathComponent("plugins"))
    let id = "com.example.settings"
    let file = directory.directory(id).appendingPathComponent(LyricPluginUserSettings.fileName)
    expectEqual(directory.updateUserSettings(id) { $0.values["server"] = "x" }, false, "设置项: 来源没装着时不写 settings.json")
    try? fm.createDirectory(at: directory.directory(id), withIntermediateDirectories: true)
    try? Data("x".utf8).write(to: directory.directory(id).appendingPathComponent(LyricPluginDirectory.scriptName))
    expectEqual(directory.userSettings(id), LyricPluginUserSettings(), "设置项: 没有 settings.json 是一项都没填")
    expectEqual(directory.updateUserSettings(id) { $0.values["server"] = "http://127.0.0.1:8765" }, true, "设置项: 写 settings.json")
    expectEqual(directory.userSettings(id).values, ["server": "http://127.0.0.1:8765"], "设置项: 写进去的读得回来")
    let stamp = FileIO.modificationDate(file)
    expectEqual(directory.updateUserSettings(id) { $0.values["server"] = "http://127.0.0.1:8765" }, true, "设置项: 存同样的值算成功")
    expectEqual(FileIO.modificationDate(file), stamp, "设置项: 内容没变不重写 settings.json")
    expectEqual(directory.updateUserSettings(id) { $0.values["server"] = nil }, true, "设置项: 清掉最后一项")
    expectEqual(fm.fileExists(atPath: file.path), false, "设置项: 改完是空的就删掉 settings.json")

    // 更新时多了凭据项要重新确认,多了 text 项不用。
    var installed = meta
    installed?.settings = [server, token]
    var next = validation?.manifest
    next?.settings = [server, library, token, LyricPluginSettingDecl(name: "apiKey", type: "secret", label: "API key")]
    let diff = next.map { LyricPluginUpdateDiff.between(installed: installed, manifest: $0) }
    expectEqual(diff?.addedSecrets.map(\.name), ["apiKey"], "更新差异: 多出来的凭据项")
    expectEqual(diff?.needsConsent, true, "更新差异: 多了凭据项要重新确认")
    next?.settings = [server, library, token]
    expectEqual(next.map { LyricPluginUpdateDiff.between(installed: installed, manifest: $0).needsConsent }, false, "更新差异: 只多了 text 项不用重新确认")
    installed?.settings = [server, LyricPluginSettingDecl(name: "token", type: "text", label: "T")]
    expectEqual(next.map { LyricPluginUpdateDiff.between(installed: installed, manifest: $0).addedSecrets.map(\.name) }, ["token"],
                "更新差异: 原来是 text、现在是凭据的那一项也算多出来的凭据")

    // 状态文件里引擎报的 needsSetup 解得出来。
    let status = LyricPluginStatusFile.decode(Data(#"""
    {"updatedAt":1,"pid":2,"hostAvailable":true,"plugins":[{"id":"com.example.settings","state":"loaded","needsSetup":["server"]}]}
    """#.utf8))
    expectEqual(status?.entry(id)?.needsSetup, ["server"], "设置项: 状态文件里的 needsSetup")
    expectEqual(sourceHas(lyricPluginRepoText("lyrimuse-engine/pluginloader.go"), #"NeedsSetup []string `json:"needsSetup,omitempty"`"#), true,
                "设置项: 引擎状态文件里的键")
}

/// 凭据在钥匙串里的条目:服务名带插件 id、账号是给的那个;存、读、清一个、只留几个、整条删。用临时钥匙串,不碰登录钥匙串。
private func lyricPluginSecretStore() {
    let id = "com.example.settings"
    expectEqual(LyricPluginSecretStore.service(id: id), LyrimuseIdentity.bundleIdentifier + ".lyric-plugin." + id, "凭据: 钥匙串条目的服务名")
    let engine = lyricPluginRepoText("lyrimuse-engine/pluginsecrets.go")
    expectEqual(sourceHas(engine, #"return appBundleID() + ".lyric-plugin." + pluginID"#) && sourceHas(engine, "credentialVaultAccount(dir)"), true,
                "凭据: 引擎读的是同一个服务名、同一条账号规则")
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-plugin-secrets-\(UUID().uuidString)")
    _ = FileIO.createDirectory(dir)
    defer { FileIO.remove(dir) }
    let keychainPath = dir.appendingPathComponent("secrets.keychain-db").path
    guard ProcessRunner.run("/usr/bin/security", ["create-keychain", "-p", "test", keychainPath], timeout: 10)?.succeeded == true else {
        expectEqual(false, true, "凭据: 建不了临时钥匙串")
        return
    }
    defer { _ = ProcessRunner.run("/usr/bin/security", ["delete-keychain", keychainPath], timeout: 10) }
    let store = LyricPluginSecretStore(account: "/tmp/with space/lyrimuse", keychain: keychainPath)
    let other = LyricPluginSecretStore(account: "/tmp/another/lyrimuse", keychain: keychainPath)
    expectEqual(try? store.values(id), [:], "凭据: 没有条目是空的")
    expectEqual((try? store.set(id, name: "token", value: "s3cr3t value/with+signs=")) != nil, true, "凭据: 存一个")
    expectEqual((try? store.set(id, name: "apiKey", value: "键值")) != nil, true, "凭据: 再存一个")
    expectEqual(try? store.values(id), ["token": "s3cr3t value/with+signs=", "apiKey": "键值"], "凭据: 存进去的读得回来")
    expectEqual(try? other.values(id), [:], "凭据: 另一个数据目录的账号读不到")
    expectEqual(try? store.values("com.example.another"), [:], "凭据: 另一个来源读不到")
    let raw = KeychainCLI(service: LyricPluginSecretStore.service(id: id), account: "/tmp/with space/lyrimuse", keychain: keychainPath)
    func itemExists() -> Bool? {
        do { return try raw.read() != nil } catch { return nil }
    }
    let decoded = (try? raw.read()).flatMap { $0 }.flatMap { Data(base64Encoded: $0) }.flatMap { String(data: $0, encoding: .utf8) }
    expectEqual(decoded, #"{"apiKey":"键值","token":"s3cr3t value\/with+signs="}"#, "凭据: 条目里是一份 JSON 的 base64")
    expectEqual((try? store.set(id, name: "token", value: "replaced")) != nil, true, "凭据: 覆盖")
    expectEqual((try? store.clear(id, name: "apiKey")) != nil, true, "凭据: 清一个")
    expectEqual(try? store.values(id), ["token": "replaced"], "凭据: 清一个之后别的还在")
    expectEqual((try? store.prune(id, keeping: ["apiKey"])) != nil, true, "凭据: 只留还声明着的")
    expectEqual(itemExists(), false, "凭据: 一个都不剩时条目删掉")
    expectEqual((try? store.set(id, name: "token", value: "again")) != nil, true, "凭据: 删掉之后再存")
    expectEqual((try? store.removeAll(id)) != nil, true, "凭据: 整条删")
    expectEqual(itemExists(), false, "凭据: 整条删之后没有条目")
    expectEqual((try? store.removeAll(id)) != nil, true, "凭据: 本来就没有也算删成了")
    let names = (0..<6).map { "name\($0)" }
    DispatchQueue.concurrentPerform(iterations: names.count) { i in _ = try? store.set(id, name: names[i], value: "v\(i)") }
    expectEqual((try? store.values(id)).map { Set($0.keys) }, Set(names), "凭据: 同时存几个不互相盖掉")
    expectEqual((try? store.removeAll(id)) != nil, true, "凭据: 同时存过之后整条删")
    let long = String(repeating: "x", count: 4000)
    expectEqual((try? store.set(id, name: "token", value: long)) != nil, false, "凭据: 放不进一条写入命令的不存")
    expectEqual(try? store.values(id), [:], "凭据: 没存成时不留半截")
}

private func lyricPluginFolderModel() {
    // plugin-validate 报告里的 folder 解得出来,装的时候记进 meta.json;清单没声明时 meta.json 里没有这个键。
    let report = { (folder: String) in Data(#"{"ok":true,"sha256":"aa","manifest":{"id":"com.example.files","name":"F","version":"1.0.0","hosts":["lyrics.example.com"],"provides":["line"],"settings":[]\#(folder)}}"#.utf8) }
    let declared = LyricPluginValidation.decode(report(#","folder":{"description":"Where your .lrc files are","required":true}"#))
    expectEqual(declared?.manifest?.folder, LyricPluginFolderDecl(description: "Where your .lrc files are", required: true), "文件夹: 核对报告里的声明解得出来")
    expectEqual(declared?.manifest?.folder?.isRequired, true, "文件夹: 认得出必须有")
    let bare = LyricPluginValidation.decode(report(""))
    expectEqual(bare?.manifest?.folder, nil, "文件夹: 清单没声明就没有")
    let meta = declared.map { LyricPluginMeta(validation: $0, installedAt: Date(timeIntervalSince1970: 0)) }
    let metaText = (try? meta?.encoded()).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    expectEqual(sourceHas(metaText, #""folder" : {"#), true, "文件夹: 确认过的声明记进 meta.json,是一个对象")
    expectEqual(LyricPluginMeta.decode(Data(metaText.utf8))?.folder, declared?.manifest?.folder, "文件夹: meta.json 读回来是同一份声明")
    let bareMeta = bare.map { LyricPluginMeta(validation: $0, installedAt: Date(timeIntervalSince1970: 0)) }
    let bareText = (try? bareMeta?.encoded()).flatMap { String(data: $0, encoding: .utf8) } ?? "x"
    expectEqual(sourceHas(bareText, #""folder""#), false, "文件夹: 清单没声明时 meta.json 里没有 folder(引擎按没确认过算)")
    let engineMeta = lyricPluginRepoText("lyrimuse-engine/pluginstore.go")
    expectEqual(sourceHas(engineMeta, #"Folder json.RawMessage `json:"folder"`"#) && sourceHas(engineMeta, "if m.Folder != nil && !meta.Folder {"), true,
                "文件夹: 引擎从 meta.json 的 folder 读确认过没有,清单要而没确认就不加载")

    // 更新差异:原来不要、现在要了才要重新确认。
    let old = bareMeta, kept = meta
    expectEqual(declared.flatMap(\.manifest).map { LyricPluginUpdateDiff.between(installed: old, manifest: $0).addedFolder }, true, "文件夹: 原来不要、新版要了")
    expectEqual(declared.flatMap(\.manifest).map { LyricPluginUpdateDiff.between(installed: old, manifest: $0).needsConsent }, true, "文件夹: 新要文件夹要重新确认")
    expectEqual(declared.flatMap(\.manifest).map { LyricPluginUpdateDiff.between(installed: kept, manifest: $0).needsConsent }, false, "文件夹: 确认过的不用再确认")
    expectEqual(bare.flatMap(\.manifest).map { LyricPluginUpdateDiff.between(installed: kept, manifest: $0).needsConsent }, false, "文件夹: 新版不要了不用确认")

    // settings.json 的 folder:键跟引擎读的一样;没选时文件里没有这个键。
    var user = LyricPluginUserSettings(values: ["server": "x"], folder: "/Users/someone/Lyrics")
    let encoded = (try? user.encoded()).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    expectEqual(sourceHas(encoded, #""folder" : "/Users/someone/Lyrics""#), true, "文件夹: 选的路径写进 settings.json 的 folder")
    expectEqual(sourceHas(lyricPluginRepoText("lyrimuse-engine/pluginsettings.go"), "`json:\"folder\"`"), true, "文件夹: 引擎读 settings.json 的 folder")
    expectEqual(LyricPluginUserSettings.decode(Data(encoded.utf8)), user, "文件夹: settings.json 往返")
    let none = (try? LyricPluginUserSettings(values: ["server": "x"]).encoded()).flatMap { String(data: $0, encoding: .utf8) } ?? "folder"
    expectEqual(sourceHas(none, "folder"), false, "文件夹: 没选时 settings.json 里没有 folder")
    expectEqual(LyricPluginUserSettings.decode(Data(#"{"version":1,"folder":""}"#.utf8))?.folder, nil, "文件夹: 空串当没选")
    expectEqual(LyricPluginUserSettings.decode(Data(#"{"version":1,"folder":7}"#.utf8))?.folder, nil, "文件夹: 不是字符串当没选,别的项照读")
    expectEqual(LyricPluginUserSettings(folder: "/a").isEmpty, false, "文件夹: 只选了文件夹的 settings.json 不算空(不删文件)")
    _ = user.prune(keeping: [LyricPluginSettingDecl(name: "server", type: "text", label: "S")], keepFolder: true)
    expectEqual(user.folder, "/Users/someone/Lyrics", "文件夹: 更新后清单还要文件夹,选的那个留着")
    _ = user.prune(keeping: [LyricPluginSettingDecl(name: "server", type: "text", label: "S")], keepFolder: false)
    expectEqual(user.folder, nil, "文件夹: 更新后清单不要文件夹了,选的那个去掉")

    // 位置规则:跟引擎同一条。
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-folder-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let home = root.appendingPathComponent("users/home"), data = root.appendingPathComponent("elsewhere/data")
    let lyrics = home.appendingPathComponent("Music/Lyrics"), file = home.appendingPathComponent("Music/a.lrc")
    for dir in [data.appendingPathComponent("plugins"), lyrics] { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    try? Data("x".utf8).write(to: file)
    let link = root.appendingPathComponent("link-to-home")
    try? fm.createSymbolicLink(at: link, withDestinationURL: home)
    let problem = { (path: String) in LyricPluginFolderRule.problem(path: path, home: home.path, dataDir: data.path) }
    expectEqual(problem(lyrics.path), nil, "文件夹: 家目录下面的文件夹能用")
    expectEqual(problem(lyrics.path + "/"), nil, "文件夹: 末尾带斜杠照样能用")
    expectEqual(problem(home.path), .refused, "文件夹: 家目录本身不能选")
    expectEqual(problem(home.deletingLastPathComponent().path), .refused, "文件夹: 家目录的上级不能选")
    expectEqual(problem("/"), .refused, "文件夹: 文件系统的根不能选")
    expectEqual(problem(data.path), .refused, "文件夹: 数据目录不能选")
    expectEqual(problem(data.appendingPathComponent("plugins").path), .refused, "文件夹: 数据目录里面不能选")
    expectEqual(problem(data.deletingLastPathComponent().path), .refused, "文件夹: 数据目录的上级不能选")
    expectEqual(problem(link.path), .refused, "文件夹: 指到家目录的符号链接按它指的位置判")
    expectEqual(problem(file.path), .notAFolder, "文件夹: 文件不是文件夹")
    expectEqual(problem(lyrics.appendingPathComponent("gone").path), .notAFolder, "文件夹: 不在了")
    expectEqual(problem("Music/Lyrics"), .notAFolder, "文件夹: 相对路径不认")
    expectEqual(problem("."), .notAFolder, "文件夹: 当前目录下真有的相对路径也不认")
    let engineFolder = lyricPluginRepoText("lyrimuse-engine/pluginfolder.go")
    // 数据卷前缀(firmlink):同一个家目录换成 /System/Volumes/Data 下面那个路径照样不许,卷本身跟根一样不许。
    let realHome = realpath(home.path, nil).map { pointer in
        defer { free(pointer) }
        return String(cString: pointer)
    } ?? home.path
    let viaDataVolume = LyricPluginFolderRule.dataVolume + realHome
    expectEqual([problem(viaDataVolume), problem(viaDataVolume + "/Music/Lyrics"), problem(LyricPluginFolderRule.dataVolume)],
                [.refused, nil, .refused], "文件夹: 数据卷前缀下的家目录不能选、它下面的能用;数据卷本身不能选")
    expectEqual(sourceHas(engineFolder, "resolved = pluginFolderFirmlinked(resolved)")
                    && sourceHas(engineFolder, "if resolved == string(filepath.Separator) || resolved == pluginFolderDataVolume {"), true,
                "文件夹: 引擎比位置前同样换掉数据卷前缀、拒数据卷本身")
    expectEqual(sourceHas(engineFolder, "func pluginFolderPlaceRefused(resolved string) bool {")
                    && sourceHas(engineFolder, "return within(data, resolved) || within(resolved, data)"), true, "文件夹: 引擎打开时照同一条规则再判一遍")

    // 状态文件的 folder 栏。
    let status = LyricPluginStatusFile.decode(Data(#"{"updatedAt":1,"pid":1,"hostAvailable":true,"plugins":[{"id":"com.example.files","state":"loaded","folder":"unavailable"}]}"#.utf8))
    expectEqual(status?.plugins.first?.folder, LyricPluginStatusFile.Entry.folderUnavailable, "文件夹: 状态文件里引擎报的文件夹状态读得出来")
    expectEqual(sourceHas(lyricPluginRepoText("lyrimuse-engine/pluginfolder.go"), #"pluginFolderStateUnavailable = "unavailable""#), true, "文件夹: 状态的写法两边一样")
}

private func lyricPluginFolderWiring() {
    let store = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    let page = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    let set = sourceBody("func setFolder(_ id: String, path: String?) -> LyricPluginFolderRule.Problem? {", in: store)
    let judged = set.range(of: "if let problem = LyricPluginFolderRule.problem(")?.lowerBound
    let saved = set.range(of: "directory.updateUserSettings(id) { $0.folder = chosen }")?.lowerBound
    expectEqual(judged != nil && saved != nil && judged! < saved!, true, "文件夹: 先判位置能不能用,能用才存")
    expectEqual(sourceHas(set, "directory.updateUserSettings(id) { $0.folder = nil }"), true, "文件夹: 清掉就是把 settings.json 里的 folder 去掉")
    let needs = sourceBody("func needsSetup(_ plugin: InstalledLyricPlugin) -> Bool {", in: store)
    expectEqual(sourceHas(needs, "plugin.meta?.folder?.isRequired == true && settings(plugin.id).folder == nil"), true, "文件夹: 必须有的文件夹没选算还差配置")
    let state = sourceBody("folderUnavailable: Bool = false) -> LyricPluginRowState {", in: store)
    expectEqual(sourceHas(state, #"state = LyricPluginRowState(kind: .problem(L10n.t("文件夹无法访问")))"#)
                    && sourceHas(state, "} else if folderUnavailable || entry?.folder == LyricPluginStatusFile.Entry.folderUnavailable {"), true,
                "文件夹: 选的文件夹用不了时来源行写「文件夹无法访问」,引擎在状态文件里报的也算")
    let folderState = sourceBody("func folderState(_ plugin: InstalledLyricPlugin) -> FolderState {", in: store)
    expectEqual(sourceHas(folderState, "if foldersGone.contains(plugin.id) { return .unavailable }"), true, "文件夹: 位置不在了不用等引擎报")
    let refresh = sourceBody("func refresh() {", in: store), check = sourceBody("private func checkFolders(_ folders: [String: String]) {", in: store)
    expectEqual(!refresh.contains("LyricPluginFolderRule.problem(") && sourceHas(refresh, "checkFolders(folders)")
                    && sourceHas(check, "Task.detached(priority: .utility) { [weak self] in")
                    && sourceHas(check, "LyricPluginFolderRule.problem(path: $0.value, home: home, dataDir: dataDir)")
                    && sourceHas(check, "guard !checkingFolders else { pendingFolderCheck = folders return }"), true,
                "文件夹: 轮询时判文件夹在不在放到后台、同一时刻只判一轮(没挂上的网络盘能卡住主线程好几秒)")
    let finish = sourceBody("private func finishFolderCheck(_ checked: [String: String], gone: Set<String>) {", in: store)
    expectEqual(sourceHas(check, "await self?.finishFolderCheck(folders, gone: gone)")
                    && sourceHas(finish, "if let next, next != checked { checkFolders(next) return }")
                    && sourceHas(finish, "if gone != foldersGone { foldersGone = gone }"), true,
                "文件夹: 排着的跟刚判完的是同一份时照发结论(判得比轮询慢时不会一直不出「文件夹无法访问」),不同的才接着判")
    expectEqual(sourceHas(page, "if let folder = manifest.folder {") && sourceHas(page, "isNew: old != nil && old?.meta?.folder == nil"), true,
                "文件夹: 添加 / 更新面板列出它要文件夹,原来不要的标「新」")
    let install = sourceBody("private func install(_ validation: LyricPluginValidation) {", in: page)
    expectEqual(sourceHas(install, "store.setFolder(id, path: chosen)") && sourceHas(install, "store.needsSetup(plugin)"), true,
                "文件夹: 添加时选好的按了主按钮才存;还差配置就接着开详情面板")
    let card = sourceBody("private func folderCard(_ plugin: InstalledLyricPlugin) -> some View {", in: page)
    expectEqual(sourceHas(card, "folderProblem = store.setFolder(plugin.id, path: path)") && sourceHas(card, "store.setFolder(plugin.id, path: nil)"), true,
                "文件夹: 详情面板里能选、能清")
    expectEqual(sourceHas(card, #"Text(L10n.t("文件夹无法访问"))"#), true, "文件夹: 详情面板看得出文件夹用不了")
    let folderRow = sourceBody("static func folderRow(_ decl: LyricPluginFolderDecl, isNew: Bool, chosen: String?, problem: LyricPluginFolderRule.Problem?,", in: page)
    let sentence = folderRow.range(of: #"Text(L10n.t("脚本可读取所选文件夹中的 .lrc、.ttml、.txt 文件，并可将内容发送至它访问的主机"))"#)?.lowerBound
    let tags = folderRow.range(of: "if decl.isRequired || isNew {")?.lowerBound
    expectEqual(sentence != nil && tags != nil && sentence! < tags!, true, "文件夹: 添加面板里那句说明独占一行,小标在它下面另起一行")
    let detail = sourceBody("private func content(_ plugin: InstalledLyricPlugin) -> some View {", in: page)
    let scroll = detail.range(of: "LyricPluginFittedScroll(maxHeight: LyricPluginDetailSheet.cardsMaxHeight(visibleHeight: NSScreen.main?.visibleFrame.height)) {")?.lowerBound
    let cards = detail.range(of: "settingsCard(plugin)")?.lowerBound
    let buttons = detail.range(of: "LyricPluginActionMenu(plugin, store: store, beforeDelete: { dismiss() })")?.lowerBound
    expectEqual(scroll != nil && cards != nil && buttons != nil && scroll! < cards! && cards! < buttons!, true,
                "详情面板: 中间几张卡在限高的滚动区里,抬头和底下的「⋯」「完成」在外面")
    expectEqual(sourceHas(page, "max(cardsMinHeight, (visibleHeight ?? 800) - cardsChrome)"), true, "详情面板: 卡片区最高到屏幕可用高度减去面板其余部分")
    let fitted = sourceBody("private struct LyricPluginFittedScroll<Content: View>: View {", in: page)
    expectEqual(sourceHas(fitted, ".frame(height: min(max(contentHeight, 1), limit))") && sourceHas(fitted, "let limit = maxHeight + inset.top + inset.bottom"), true,
                "详情面板: 内容不到上限时面板跟着内容高,不留空")
    let padded = fitted.range(of: ".padding(EdgeInsets(top: inset.top, leading: inset.leading, bottom: inset.bottom, trailing: max(0, inset.trailing - scroller)))")?.lowerBound
    let measured = fitted.range(of: "LyricPluginContentHeightKey.self, value: proxy.size.height")?.lowerBound
    expectEqual(padded != nil && measured != nil && padded! < measured!, true, "详情面板: 卡片四周在滚动区里留出投影的余量,量高度时算上这圈留白")
    expectEqual(sourceHas(fitted, ".padding(EdgeInsets(top: -inset.top, leading: -inset.leading, bottom: -inset.bottom, trailing: -inset.trailing))"), true,
                "详情面板: 滚动区用负边距扩回去,卡片位置跟没有滚动区时一样")
    let sheetBody = sourceBody("var body: some View {", in: sourceBody("struct LyricPluginDetailSheet: View {", in: page))
    expectEqual(sourceHas(fitted, "EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20)")
                    && sourceHas(sheetBody, "VStack(alignment: .leading, spacing: 14) {") && sourceHas(sheetBody, ".padding(20)"), true,
                "详情面板: 滚动区横向扩到面板边上、竖向扩到抬头和按钮跟前,不多不少(跟面板留白 20、间距 14 同步改)")
    expectEqual(sourceHas(fitted, "let overflows = contentHeight > limit") && sourceHas(fitted, ".scrollClipDisabled(!overflows)")
                    && sourceHas(fitted, "Rectangle().padding(-40).opacity(overflows ? 0 : 1)"), true,
                "详情面板: 放得下时滚动区不裁、遮罩比滚动区大一圈,卡片投影完整")
    expectEqual(sourceHas(fitted, "ScrollerSafeMask {") && sourceHas(fitted, "LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: inset.top)")
                    && sourceHas(fitted, "LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: inset.bottom)"), true,
                "详情面板: 要滚时上下留白渐隐,内容不顶着抬头和按钮,滚动条两端不淡")
    expectEqual(sourceHas(fitted, "let scroller = overflows && scrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0")
                    && sourceHas(fitted, "NSScroller.preferredScrollerStyleDidChangeNotification"), true,
                "详情面板: 常显滚动条从右边留白里让宽度,要不要滚卡片都一样宽(宽度不变,折行和高度就不会来回跳)")
    expectEqual(sourceCount(fitted, ".background("), 1, "详情面板: 滚动区自己不铺底色,只有量高度那一层透明背景")
    let path = sourceBody("private struct LyricPluginFolderPath: View {", in: page)
    expectEqual(sourceHas(path, ".lineLimit(1)") && sourceHas(path, ".truncationMode(.middle)") && sourceHas(path, ".help(path)"), true,
                "文件夹: 路径长度由用户决定,一行、从中间省略、悬停看全")
    expectEqual(sourceHas(store, #"if diff.addedFolder { lines.append(L10n.t("读取所选文件夹中的歌词文件")) }"#), true, "文件夹: 更新多要文件夹时列在要重新确认的内容里")
}

/// App 接线:凭据只在存和删的地方碰钥匙串,界面不读回来;移除来源时条目一起删;更新脚本只去掉不再声明的。
private func lyricPluginSettingsWiring() {
    let store = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    let page = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    expectEqual(sourceCount(store + page, "secrets.values("), 0, "设置项: App 的界面和 store 不把凭据从钥匙串读回来")
    let save = sourceBody("func saveSetting(_ id: String, decl: LyricPluginSettingDecl, value: String?) async -> SettingSaveFailure? {", in: store)
    let stored = save.range(of: "secrets.set(id, name: name, value: cleaned)")?.lowerBound
    let noted = save.range(of: "$0.secrets[name] = UUID().uuidString")?.lowerBound
    expectEqual(stored != nil && noted != nil && stored! < noted!, true, "设置项: 凭据先进钥匙串,再在 settings.json 里记一笔")
    expectEqual(sourceHas(save, "guard stored else { return .keychain }"), true, "设置项: 钥匙串没存成就不记")
    expectEqual(sourceHas(save, "$0.values[name] = cleaned") && !sourceHas(save, "$0.secrets[name] = cleaned"), true,
                "设置项: settings.json 里只有 text 项的值,凭据的值不进去")
    let remove = sourceBody("func remove(_ id: String, purge: Bool) async {", in: store)
    expectEqual(sourceHas(remove, "try? secrets.removeAll(id)"), true, "设置项: 移除来源时钥匙串里的条目一起删")
    let install = sourceBody("func install(script: Data, validation: LyricPluginValidation, sourceURL: String? = nil, fromUpdateCheck: Bool = false) throws {", in: store)
    expectEqual(sourceHas(install, "pruneSettings(plugin.id, keeping: validation.manifest?.settings ?? [], folder: validation.manifest?.folder != nil)"), true,
                "设置项: 更新脚本后只去掉不再声明的设置项,还声明着的不动")
    let row = sourceBody("private struct LyricPluginSettingRow: View {", in: page)
    expectEqual(sourceHas(row, "SecureField(decl.placeholder ?? \"\", text: $draft)"), true, "设置项: 凭据用密码输入框")
    expectEqual(sourceHas(row, "private var saved: String { decl.isSecret ? \"\" : store.settings(pluginID).values[decl.name] ?? \"\" }"), true,
                "设置项: 凭据填过之后输入框里不回显")
    expectEqual(sourceHas(row, ".onSubmit { if canSave { save(draft) } } // 改了输入,上一次保存的报错(太长等)当场清掉。 .onChange(of: draft) { failure = nil }"), true,
                "设置项: 改了输入,上一次保存的红字当场清掉")
    let state = sourceBody("folderUnavailable: Bool = false) -> LyricPluginRowState {", in: store)
    expectEqual(sourceHas(state, #"state = LyricPluginRowState(kind: .problem(L10n.t("需要完成设置")))"#), true, "设置项: 必填的没填时来源行写「需要完成设置」")
    expectEqual(sourceHas(state, "guard on, state.kind == .normal || state.kind == .unknown else { return state }")
                    && sourceHas(state, "if needsSetup || entry?.needsSetup?.isEmpty == false {"), true,
                "设置项: 停用着的、没加载的、进程出了问题的来源先说那个,不提设置;引擎在状态文件里报了 needsSetup 也算")
    expectEqual(sourceHas(store, #"case "wider_hosts", "wider_limits", "wider_rounds", "wider_external_ids", "wider_peer_ids", "wider_secrets", "wider_folder": return"#), true,
                "设置项: 凭据项、文件夹比确认过的多,说的是权限超出那一句")
}

/// 详情、添加、更新面板跟列表页同一套写法:卡是 `SettingsCard` 默认圆角、卡头是 `SettingsCardHeader`、输入框是设计系统的玻璃输入框,
/// 详情底部的「⋯」跟列表行共用一份菜单。见 14 章决策 289。
private func lyricPluginPanelsMatchListPage() {
    let page = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    let design = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/SettingsDesignSystem.swift")
    let card = sourceBody("private struct LyricPluginPanelCard<Trailing: View, Content: View>: View {", in: page)
    expectEqual(sourceHas(card, "SettingsCard(inSheet: true) {") && sourceHas(card, "SettingsCardHeader(title: title) { trailing() }")
                    && sourceHas(card, "SettingsRawRow { content() }"), true,
                "面板卡: 设计系统的卡(默认圆角、sheet 原生玻璃)、列表页同一种卡头、行的内边距")
    expectEqual(sourceHas(sourceBody("struct SettingsCard<Content: View>: View {", in: design), "var cornerRadius: CGFloat = 10")
                    && sourceHas(design, ".settingsCardBackground(cornerRadius: cornerRadius, inSheet: inSheet)"), true,
                "面板卡: SettingsCard 默认圆角 10,sheet 里画替身")
    let panels = ["struct LyricPluginAddSheet: View {", "private struct LyricPluginProblemBox: View {", "struct LyricPluginDetailSheet: View {",
                  "private struct LyricPluginSettingRow: View {", "private struct LyricPluginTestSection: View {"]
        .map { sourceBody($0, in: page) }
    expectEqual(panels.allSatisfy { !$0.isEmpty }, true, "面板卡: 几个面板的源码都找得到")
    expectEqual(panels.contains { $0.contains(".settingsCardBackground(") || $0.contains("cornerRadius: 12") }, false,
                "面板卡: 面板里不再自己画卡片底和圆角,一律经 LyricPluginPanelCard")
    expectEqual(sourceCount(page, ".settingsCardBackground("), 2, "面板卡: 这个文件里自己画玻璃底的只剩空状态的添加按钮和「歌词 › 来源」格子里开着的那一格")
    for title in ["设置", "文件夹", "独立来源", "测试", "此脚本将访问以下主机", "脚本地址"] {
        expectEqual(sourceHas(page, #"LyricPluginPanelCard(title: L10n.t("\#(title)"))"#), true, "卡头: 「\(title)」卡头跟列表页同一种写法")
    }
    expectEqual(panels.contains { $0.contains("size: 12.5, weight: .medium") || $0.contains("Text(L10n.t(\"测试\")) .font(") }, false,
                "卡头: 不再有自己写字号的卡头")
    expectEqual(sourceHas(page, #"LyricPluginPanelCard(title: L10n.t("文件夹")) { if decl.isRequired, state == .notSet { LyricPluginTag(text: L10n.t("必填"), tint: .orange) } } content: {"#), true,
                "卡头: 文件夹必须有而没选时「必填」在卡头右边")

    // 输入框:设计系统的玻璃输入框,每个都换了,不留原生描边。
    let field = sourceBody("private struct SettingsGlassTextField: ViewModifier {", in: design)
    expectEqual(sourceHas(field, "if #available(macOS 26.0, *), !glassDisabled {") && sourceHas(field, "field.glassEffect(inSheet ? .clear : .regular, in: shape)")
                    && sourceHas(field, ".textFieldStyle(.plain)") && sourceHas(field, "let shape = Capsule()"), true,
                "输入框: 设计系统里的玻璃输入框,门控、sheet 原生玻璃、旧系统回退")
    expectEqual(page.contains(".roundedBorder"), false, "输入框: 面板里没有原生描边输入框")
    let fields = sourceCount(page, "TextField(") - sourceCount(page, "GlassTextField(") + sourceCount(page, "SecureField(")
    expectEqual(fields, 5, "输入框: 地址、设置项的文本和凭据、测试的歌名和歌手")
    expectEqual(sourceCount(page, ".settingsGlassTextField(inSheet: true, focused:"), 5 - 1, "输入框: 每处都套玻璃输入框(设置项的两种共用一处)")
    let settingRow = sourceBody("private struct LyricPluginSettingRow: View {", in: page)
    expectEqual(sourceHas(settingRow, "SecureField(decl.placeholder ?? \"\", text: $draft)") && sourceHas(settingRow, #"Button(L10n.t("保存")) { save(draft) }"#)
                    && sourceHas(settingRow, #"Button(L10n.t("清除")) { save(nil) }"#) && sourceHas(settingRow, ".onChange(of: draft) { failure = nil }"), true,
                "设置项: 凭据不回显、保存、清除、改了输入就清红字都还在")

    // 详情面板底部:「⋯」跟列表行同一份菜单,「完成」在右边;功能入口都在。
    let detail = sourceBody("private func content(_ plugin: InstalledLyricPlugin) -> some View {", in: page)
    expectEqual(sourceHas(detail, #"SettingsGlassActionMenu(systemImage: "ellipsis", height: 24, help: L10n.t("更多"), inSheet: true, entries: LyricPluginActionMenu(plugin, store: store, beforeDelete: { dismiss() }).glassEntries)"#), true,
                "详情面板: 底部「⋯」取自跟列表行同一份菜单,删除前先收起面板")
    expectEqual(sourceHas(detail, #"Spacer() Button(L10n.t("完成")) { dismiss() }"#), true, "详情面板: 「完成」在底部右边")
    expectEqual(!detail.contains("store.toggle(") && !detail.contains("store.isShownOn(")
                    && sourceHas(detail, #"Button(L10n.t("重新确认…")) { store.reconfirm(plugin) }"#)
                    && sourceHas(detail, "LyricPluginTestSection(id: plugin.id)") && sourceHas(detail, "independentRow(plugin)")
                    && sourceHas(detail, "settingsCard(plugin)") && sourceHas(detail, "folderCard(plugin)"), true,
                "详情面板: 没有来源的开关;重新确认、测试、独立来源、设置、文件夹都还在")
    let sheet = sourceBody("struct LyricPluginDetailSheet: View {", in: page)
    expectEqual(sourceHas(sheet, #"Button(store.pendingUpdate(plugin) != nil ? L10n.t("更新…") : L10n.t("检查更新")) { store.checkForUpdate(plugin.id) }"#)
                    && sourceHas(sheet, "store.setIndependent(plugin.id, $0)"), true,
                "详情面板: 来源地址后面的检查更新 / 更新…、独立来源开关还在")
    let test = sourceBody("private struct LyricPluginTestSection: View {", in: page)
    expectEqual(sourceHas(test, #"Button(L10n.t("测试")) { run() }"#), true, "详情面板: 测试按钮还在")

    // 测试卡的两个输入框各有看得见的标签(预填了正在播放的那首时占位文字看不见),占位文字留着;按钮跟输入框底边对齐。
    for key in ["歌名", "歌手（可选）"] {
        expectEqual(sourceHas(test, #"labeled(L10n.t("\#(key)")) { TextField(L10n.t("\#(key)"), text:"#), true,
                    "测试卡: 「\(key)」输入框上面有同名标签,占位文字照旧")
    }
    expectEqual(sourceHas(test, "HStack(alignment: .bottom, spacing: 8) {"), true, "测试卡: 「测试」按钮跟输入框底边对齐")
    let labeled = sourceBody("private func labeled(_ label: String, @ViewBuilder field: () -> some View) -> some View {", in: test)
    expectEqual(sourceHas(labeled, "VStack(alignment: .leading, spacing: 5) { Text(label) .font(.system(size: 12)) .lineLimit(1)")
                    && sourceHas(labeled, ".minimumScaleFactor(") && sourceHas(labeled, ".frame(maxWidth: .infinity, alignment: .leading)"), true,
                "测试卡: 标签在输入框正上方,字号和间距同设置项标题,只排一行,两个框平分宽度")
    expectEqual(sourceHas(settingRow, "VStack(alignment: .leading, spacing: 5) {") && sourceHas(settingRow, "Text(verbatim: decl.label) .font(.system(size: 12))"), true,
                "测试卡: 设置项标题仍是 12pt、跟输入框间距 5,两处要一起改")
}

/// 图标:指某个已装来源的地方(列表行、详情面板抬头、更新面板抬头)是首字母淡彩块,功能位置(实验室入口、空状态、添加面板抬头)
/// 是紫色实色花括号;取字、取色是 Core 的纯函数。见 14 章决策 290。
private func lyricPluginIcons() {
    for (name, expected) in [("LRCLIB (example)", "L"), ("lrclib", "L"), ("élan", "É"), ("我的歌词服务器", "我"), ("歌詞サーバー", "歌"),
                             ("🎵 Music Box", "M"), ("🎵🎶 网易歌词", "网"), ("★ Star", "S"), ("[beta] Lyrics", "B"), ("  ~~ 2nd source", "2"),
                             ("ßeta", "ß")] {
        expectEqual(LyricPluginMonogram.letter(name), expected, "来源图标取字: \(name)")
    }
    for name in ["", "   ", "🎵🎶", "★☆!?", "{ }", "🇯🇵"] {
        expectEqual(LyricPluginMonogram.letter(name), nil, "来源图标取字: 「\(name)」取不到字,退回花括号")
    }

    expectEqual(LyricPluginMonogram.palette.map { [$0.tint, $0.top] },
                [[0x0A7CF5, 0x1A8CFF], [0x5856E0, 0x6D6BEE], [0xF52A52, 0xFF4268], [0xFF9100, 0xFFA21F],
                 [0x2DB84D, 0x40C860], [0x2AAEC2, 0x3FBFD0], [0xA2845E, 0xB09470]], "来源图标取色: 七种颜色")
    expectEqual(LyricPluginMonogram.colorIndex("com.example.lrclib"), 0, "来源图标取色: FNV-1a 对 7 取余,换版本不变")
    expectEqual(LyricPluginMonogram.colorIndex("com.example.b-server"), 2, "来源图标取色: FNV-1a 对 7 取余,换版本不变")
    expectEqual((0..<5).map { _ in LyricPluginMonogram.colorIndex("com.example.a-lrclib") }, Array(repeating: 1, count: 5),
                "来源图标取色: 同一个 id 每次一样")
    let indices = Set((0..<200).map { LyricPluginMonogram.colorIndex("com.example.source-\($0)") })
    expectEqual(indices, Set(0..<7), "来源图标取色: 七种颜色都取得到,不越界")

    let page = lyricPluginRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    let feature = sourceBody("func lyricPluginFeatureIcon(size: CGFloat) -> some View {", in: page)
    expectEqual(sourceHas(feature, #"iconBadge("curlybraces", tint: settingsHex(0xAF52DE), top: settingsHex(0xBD68E8), size: size, cornerRadius: size * 0.25)"#), true,
                "功能图标: 紫色实色花括号块")
    let icon = sourceBody("struct LyricPluginSourceIcon: View {", in: page)
    expectEqual(sourceHas(icon, "LyricPluginMonogram.palette[LyricPluginMonogram.colorIndex(id)]")
                    && sourceHas(icon, "if let letter = LyricPluginMonogram.letter(name) {")
                    && sourceHas(icon, #"Image(systemName: "curlybraces")"#), true,
                "来源图标: 按 id 取色、按名字取字,取不到字时同色底的花括号")
    expectEqual(sourceHas(icon, ".font(.system(size: size * 0.52, weight: .semibold, design: .rounded))")
                    && sourceHas(icon, ".foregroundStyle(dark ? Color.white.opacity(0.92) : tint)")
                    && sourceHas(icon, "shape.fill(tint.opacity(dark ? 0.34 : 0.15))")
                    && sourceHas(icon, "shape.strokeBorder(top.opacity(dark ? 0.55 : 0.28), lineWidth: max(0.5, size / 40))"), true,
                "来源图标: 淡彩画法(浅色 15% 底、28% 描边、同色字;深色 34% 底、上端色 55% 描边、白字)")
    expectEqual(icon.contains("LinearGradient") || icon.contains(".shadow(") || icon.contains("iconBadge("), false,
                "来源图标: 不加渐变和阴影,不画成实色块")
    expectEqual(sourceHas(sourceBody("private struct LyricPluginRow: View {", in: page),
                          "LyricPluginSourceIcon(id: plugin.id, name: plugin.displayName, size: LyricPluginsPageMetrics.iconSize)"), true,
                "来源位置: 列表行")
    expectEqual(sourceHas(sourceBody("struct LyricPluginDetailSheet: View {", in: page),
                          "LyricPluginSourceIcon(id: plugin.id, name: plugin.displayName, size: 30)"), true,
                "来源位置: 详情面板抬头")
    expectEqual(sourceHas(sourceBody("private var header: some View {", in: page),
                          "if let existing { LyricPluginSourceIcon(id: existing.id, name: existing.displayName, size: 30) } else { lyricPluginFeatureIcon(size: 30) }"), true,
                "来源位置: 更新面板抬头是那个来源的图标,添加新来源是功能图标")
    expectEqual(sourceHas(sourceBody("private var emptyState: some View {", in: page), "lyricPluginFeatureIcon(size: 40)")
                    && sourceHas(sourceBody("struct LyricPluginsLabsCard: View {", in: page), "lyricPluginFeatureIcon(size: 28)"), true,
                "功能位置: 空状态、实验室入口")
    expectEqual(sourceCount(page, "LyricPluginSourceIcon(id:"), 3, "来源图标: 只在列表行、详情抬头、更新抬头三处")
    expectEqual(sourceCount(page, "lyricPluginFeatureIcon(size:") - sourceCount(page, "func lyricPluginFeatureIcon(size:"), 3,
                "功能图标: 只在实验室入口、空状态、添加抬头三处")
    expectEqual(page.contains("lyricPluginIcon(") || page.contains("Color(white: 0.52)"), false, "图标: 不再有灰底花括号")
    let options = sourceBody("private var optionsCard: some View {", in: page)
    expectEqual(sourceHas(options, #"lyricPluginsPageIcon("arrow.triangle.2.circlepath", tint: 0x2DB84D, top: 0x40C860)"#), true,
                "自动检查更新: 绿色循环箭头")
    expectEqual(sourceHas(options, #"LyricPluginsLinkRowStyle(systemImage: "book.fill", tint: 0xFF8A00, top: 0xFFA126)"#), true,
                "编写说明: 橙色书本")
    expectEqual(sourceHas(sourceBody("private func lyricPluginsPageIcon(", in: page), "iconBadge(systemName, tint: settingsHex(tint), top: settingsHex(top),")
                    && sourceHas(sourceBody("private struct LyricPluginsLinkRowStyle: ButtonStyle {", in: page), "lyricPluginsPageIcon(systemImage, tint: tint, top: top)"), true,
                "功能行: 颜色传进图标块")
}
