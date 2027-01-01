import LyrimuseCore
import Foundation

// 设置搜索:Core 目录 与 源码调用点 与 本地化 catalog 三方对账,加匹配器纯函数。
//
// 目录是静态表,会漂;这一组守的就是"漂了要红":
//   1. 目录自身:id 不重复、面包屑非空、目的地 / 分段取值跟 SettingsView / AccountLinkingTab 里的枚举
//      对得上(那些枚举没有 rawValue 契约,只能扫源码文本);
//   2. 目录里每个 L10n 键都在 Localizable.xcstrings 里(表里的键是裸字符串,contracts 组那条
//      「源码里的 L10n.t 字面量都在 catalog 里」扫不到它们);
//   3. 覆盖:源码里每一处 `SettingsRow(` / `SettingsSubRow(` / `SettingsCardHeader(` / `PlayerBundleChipsRow(` 的字面量标题、
//      三个"标题在枚举里"的行族(OverlayBehaviorItem / AutoHideItem / NotchBehaviorItem),都得在目录里,
//      刻意不登记的写进下面的白名单——白名单里的项反过来也必须真的被扫到,免得成了死条目;
//   4. 匹配器:等级、多词、大小写、排序稳定。
// 跟 contracts 组一样是纯文本扫描,注释里若出现 `SettingsRow(title: L10n.t("…"))` 这种完整写法会被当成
// 调用点;真要在注释里提,别写全。

private typealias SearchRow = (title: String, path: [String], keywords: [String], page: String)

@MainActor
func runSettingsSearchTests() {
    let entries = SettingsSearchCatalog.entries
    let sourcesDir = URL(fileURLWithPath: #filePath)     // …/Sources/lyrimuse-selftest/SettingsSearchTests.swift
        .deletingLastPathComponent()                     // …/Sources/lyrimuse-selftest
        .deletingLastPathComponent()                     // …/Sources
    let appDir = sourcesDir.appendingPathComponent("lyrimuse")
    let catalogPath = sourcesDir.deletingLastPathComponent()
        .appendingPathComponent("Localization/Localizable.xcstrings").path

    func source(_ relative: String) -> String {
        let text = (try? String(contentsOfFile: appDir.appendingPathComponent(relative).path, encoding: .utf8)) ?? ""
        expectEqual(text.isEmpty, false, "设置搜索: 读到了 \(relative)")
        return text
    }

    /// `enum X` 之后那几行 `case a, b, c` 声明里的名字(到第一个 var / func / init / `}` 为止)。
    /// switch 里的 `case .a:` 带点和冒号,不会被算进来。
    func enumCaseNames(after marker: String, in text: String) -> [String] {
        guard let range = text.range(of: marker) else { return [] }
        var names: [String] = []
        for rawLine in text[range.upperBound...].split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("var ") || line.hasPrefix("func ") || line.hasPrefix("init") || line == "}" { break }
            guard line.hasPrefix("case "), !line.contains(":"), !line.contains(".") else { continue }
            names += line.dropFirst("case ".count).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return names
    }

    // ---- 1. 目录自身 ----
    expectEqual(entries.count >= 100, true, "设置搜索: 目录至少 100 条(实际 \(entries.count))")
    let ids = entries.map(\.id)
    expectEqual(Set(ids).count, ids.count, "设置搜索: 条目 id 不重复")
    expectEqual(entries.filter { $0.pathKeys.isEmpty }.map(\.titleKey), [], "设置搜索: 每条都有面包屑")
    expectEqual(entries.filter { $0.titleKey.isEmpty }.count, 0, "设置搜索: 标题键非空")

    let settingsView = source("SettingsView.swift")
    let accountTab = source("AccountLinkingTab.swift")
    let tabCases = enumCaseNames(after: "enum SettingsTab:", in: settingsView)
    expectEqual(tabCases, ["lyrics", "player", "appearance", "shortcuts", "general", "about"], "设置搜索: 扫到了 SettingsTab 的六个 case")
    let accountCases = enumCaseNames(after: "enum AccountDestination:", in: accountTab)
    expectEqual(accountCases, ["listenBrainz", "lastfm", "stateRelay", "bark", "discord"], "设置搜索: 扫到了 AccountDestination 的五个 case")
    let lyricsSectionCases: [String] = {
        guard let structRange = settingsView.range(of: "struct LyricsSettingsTab") else { return [] }
        return enumCaseNames(after: "private enum Section:", in: String(settingsView[structRange.upperBound...]))
    }()
    expectEqual(lyricsSectionCases, ["fetch", "translation", "display", "manage"], "设置搜索: 扫到了「歌词」页四个分段")
    let lastfmSectionCases = enumCaseNames(after: "private enum LastfmSection:", in: accountTab)
    expectEqual(lastfmSectionCases.contains("settings"), true, "设置搜索: Last.fm 页有「设置」分段")
    expectEqual(settingsView.contains("@AppStorage(\"\(SettingsSearchCatalog.lyricsSectionKey)\")"), true,
                "设置搜索: 「歌词」页分段键名与源码一致")
    expectEqual(accountTab.contains("@AppStorage(\"\(SettingsSearchCatalog.lastfmSectionKey)\")"), true,
                "设置搜索: Last.fm 页分段键名与源码一致")
    let discordSectionCases = enumCaseNames(after: "private enum DiscordSection:", in: accountTab)
    expectEqual(discordSectionCases, ["display", "buttons", "privacy"], "设置搜索: Discord 页三个分段")
    let listenBrainzSectionCases = enumCaseNames(after: "private enum ListenBrainzSection:", in: accountTab)
    expectEqual(listenBrainzSectionCases, ["stats", "chart", "footprint", "settings"], "设置搜索: ListenBrainz 页四个分段")
    expectEqual(accountTab.contains("@AppStorage(SettingsSearchCatalog.discordSectionKey)"), true,
                "设置搜索: Discord 页分段键取目录常量")
    let playerSectionCases: [String] = {
        guard let structRange = settingsView.range(of: "struct PlayerSettingsTab") else { return [] }
        return enumCaseNames(after: "private enum Section:", in: String(settingsView[structRange.upperBound...]))
    }()
    expectEqual(playerSectionCases, ["players", "linkage", "permissions"], "设置搜索: 「播放器」页三个分段")
    expectEqual(SettingsSearchCatalog.playerSectionDefault, playerSectionCases.first,
                "设置搜索: 「播放器」页默认分段 = 枚举第一个 case")

    // ---- 分段的默认值:设置窗前进 / 后退要拿它还原「这一页还没换过分段」那个位置 ----
    //
    // 顶层(SettingsView 的 `section(of:)`)读的是同一批键的**第二份** @AppStorage,默认值跟那一页
    // 自己的对不上就会把"一次都没换过"记成另一段,后退回去换错段 —— 而两边都编译得过。各页的默认
    // 段就是分段枚举的第一个 case,这里按源码钉死。
    let appearanceSectionCases: [String] = {
        guard let structRange = settingsView.range(of: "struct AppearanceSettingsTab") else { return [] }
        return enumCaseNames(after: "private enum Section:", in: String(settingsView[structRange.upperBound...]))
    }()
    // 「实时活动」「触控栏」「歌词窗口」都不是 LyricsSurface,取值只在目录那边各有一份常量;其余几段跟 LyricsSurface 一一对应。
    expectEqual(appearanceSectionCases,
                [LyricsSurface.overlay.appearanceSectionRawValue, LyricsSurface.notch.appearanceSectionRawValue,
                 SettingsSearchCatalog.liveActivitySectionValue, LyricsSurface.menuBar.appearanceSectionRawValue,
                 SettingsSearchCatalog.touchBarSectionValue, SettingsSearchCatalog.lyricsWindowSectionValue],
                "设置搜索: 「歌词显示」页各段的取值和顺序")
    expectEqual(SettingsSearchCatalog.lyricsSectionDefault, lyricsSectionCases.first,
                "设置搜索: 「歌词」页默认分段 = 枚举第一个 case")
    expectEqual(SettingsSearchCatalog.lastfmSectionDefault, lastfmSectionCases.first,
                "设置搜索: Last.fm 页默认分段 = 枚举第一个 case")
    expectEqual(SettingsSearchCatalog.discordSectionDefault, discordSectionCases.first,
                "设置搜索: Discord 页默认分段 = 枚举第一个 case")
    expectEqual(LyricsSurface.overlay.appearanceSectionRawValue, appearanceSectionCases.first,
                "设置搜索: 「歌词显示」页默认分段 = 枚举第一个 case")

    expectEqual(SettingsSearchCatalog.listenBrainzSectionDefault, listenBrainzSectionCases.first,
                "设置搜索: ListenBrainz 页默认分段 = 枚举第一个 case")

    // 有页内分段的面板一共六处。再加一处时这条会红 —— 提醒除了往目录里登记,还要接上设置窗的
    // 前进 / 后退(SettingsView 的 `section(of:)` / `applySection`),漏了不报错、只表现成后退键
    // 把那几步整个跳过。
    let catalogSectionKeys = Set(entries.compactMap(\.sectionKey))
    expectEqual(catalogSectionKeys, [SettingsSearchCatalog.lyricsSectionKey,
                                     LyricsSurface.appearanceSectionStorageKey,
                                     SettingsSearchCatalog.lastfmSectionKey,
                                     SettingsSearchCatalog.discordSectionKey,
                                     SettingsSearchCatalog.listenBrainzSectionKey,
                                     SettingsSearchCatalog.playerSectionKey],
                "设置搜索: 页内分段只有这六处(新加一处要一并接上前进/后退)")
    let sectionKeyTokens = [
        LyricsSurface.appearanceSectionStorageKey: "LyricsSurface.appearanceSectionStorageKey",
        SettingsSearchCatalog.lyricsSectionKey: "SettingsSearchCatalog.lyricsSectionKey",
        SettingsSearchCatalog.lastfmSectionKey: "SettingsSearchCatalog.lastfmSectionKey",
        SettingsSearchCatalog.discordSectionKey: "SettingsSearchCatalog.discordSectionKey",
        SettingsSearchCatalog.listenBrainzSectionKey: "SettingsSearchCatalog.listenBrainzSectionKey",
        SettingsSearchCatalog.playerSectionKey: "SettingsSearchCatalog.playerSectionKey",
    ]
    for key in catalogSectionKeys {
        let token = sectionKeyTokens[key] ?? key
        expectEqual(settingsView.contains("@AppStorage(\(token))"), true,
                    "设置搜索: 前进/后退读得到分段键 \(key)")
    }

    var badDestinations: [String] = []
    var badSections: [String] = []
    var badDrawers: [String] = []
    for entry in entries {
        switch entry.destination {
        case .tab(let raw): if !tabCases.contains(raw) { badDestinations.append("\(entry.titleKey)→tab:\(raw)") }
        case .account(let name): if !accountCases.contains(name) { badDestinations.append("\(entry.titleKey)→account:\(name)") }
        case .softwareUpdate, .labs, .lyricPlugins: break   // 单页,没有枚举值要对
        }
        switch (entry.sectionKey, entry.sectionValue) {
        case (nil, nil): break
        case (SettingsSearchCatalog.lyricsSectionKey?, let value?):
            if !lyricsSectionCases.contains(value) { badSections.append("\(entry.titleKey)→\(value)") }
        case (LyricsSurface.appearanceSectionStorageKey?, let value?):
            // 核源码里那个枚举而不是 LyricsSurface:「歌词窗口」段不属于任何形态。
            if !appearanceSectionCases.contains(value) { badSections.append("\(entry.titleKey)→\(value)") }
        case (SettingsSearchCatalog.lastfmSectionKey?, let value?):
            if !lastfmSectionCases.contains(value) { badSections.append("\(entry.titleKey)→\(value)") }
        case (SettingsSearchCatalog.discordSectionKey?, let value?):
            if !discordSectionCases.contains(value) { badSections.append("\(entry.titleKey)→\(value)") }
        case (SettingsSearchCatalog.listenBrainzSectionKey?, let value?):
            if !listenBrainzSectionCases.contains(value) { badSections.append("\(entry.titleKey)→\(value)") }
        case (SettingsSearchCatalog.playerSectionKey?, let value?):
            if !playerSectionCases.contains(value) { badSections.append("\(entry.titleKey)→\(value)") }
        default:
            badSections.append("\(entry.titleKey)→\(entry.sectionKey ?? "nil")/\(entry.sectionValue ?? "nil")")
        }
        if let drawer = entry.drawer {
            // 抽屉只存在于「歌词显示」页,且必须跟条目自己所在的分段是同一个形态。
            if entry.destination != .tab("appearance") || entry.sectionValue != drawer.appearanceSectionRawValue {
                badDrawers.append(entry.titleKey)
            }
        }
    }
    expectEqual(badDestinations, [], "设置搜索: 目的地都对得上源码枚举")
    expectEqual(badSections, [], "设置搜索: 分段键 / 取值都对得上源码枚举")
    expectEqual(badDrawers, [], "设置搜索: 抽屉归属与分段一致")

    // ---- 2. 本地化键都在 catalog 里 ----
    var catalogKeys: Set<String> = []
    if let data = FileManager.default.contents(atPath: catalogPath),
       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let strings = obj["strings"] as? [String: Any] {
        catalogKeys = Set(strings.keys)
    }
    expectEqual(catalogKeys.isEmpty, false, "设置搜索: 读到了 Localizable.xcstrings")
    let missingKeys = entries.flatMap(\.localizedKeys)
        .filter { !SettingsSearchCatalog.brandPathComponents.contains($0) && !catalogKeys.contains($0) }
    expectEqual(Array(Set(missingKeys)).sorted(), [], "设置搜索: 目录里的每个键都在 catalog 里(缺的补进 Localizable.xcstrings)")

    // ---- 3. 覆盖:源码调用点 ⊆ 目录 ∪ 白名单 ----
    let indexedTitles = Set(entries.map(\.titleKey) + entries.flatMap(\.alternateTitleKeys))
    /// 刻意不登记的标题:纯分组标题(其下每一行都登记了)与只读状态行。
    let intentionallyUnindexed: Set<String> = [
        // 「背景」不在这儿:歌词窗口那一段有一行真的叫这个名字、已登记在目录里,而这张白名单
        // 跟目录必须不相交(下面那条断言)。悬浮歌词抽屉里同名的那个组标题因此顺带被目录覆盖 ——
        // 搜「背景」会落到歌词窗口那一行,不再是查无此项。
        "颜色", "内容", "排版", "行为",                              // 悬浮歌词抽屉的组标题(「内容」也是歌词窗口抽屉的卡头,「颜色」也是菜单栏抽屉的卡头;「主题」组按标题登记了)
        // 「封面」同「背景」:迷你「顶部信息」里有一行真的叫这个名字、已登记在目录里,
        // 所以完整尺寸那张同名卡头顺带被目录覆盖,不能再留在白名单里(两者必须不相交)。
        "顶部信息", "布局", "景深",                               // 歌词显示 › 歌词窗口 的卡头
        "断句", "跟随声音", "未读到声音，请在系统设置中允许 Lyrimuse 录制系统音频",                                          // 歌词 › 时间与断句 的卡头
        "繁简",                                                   // 歌词 › 语言 的卡头(「读音」卡头跟悬浮歌词「内容」里那一行同名,已登记)
        "批量匹配", "存储",                                 // 歌词 › 歌词库 的卡头
        "选定之后", "高级",                                 // 歌词 › 来源 的卡头(歌词 › 语言 的「译文」卡头跟悬浮歌词「内容」里那一行同名,已登记)
        "其他文字",                                         // 歌词 › 语言:读音语言收起来的那一行,语言名在「标注读音的语言」的关键词里
        "全部播放器",                                       // 歌词 › 时间与断句「时间轴偏移」卡里的第一行,卡头已登记
        "权限与服务",                                       // 播放器 › 权限与服务 的卡头(跟分段同名,分段本身已可搜到这一页)
        "需要处理",                                         // 同一段最上面那张卡,有要处理的权限才出现
        "歌词行", "展开时",                                 // 歌词显示 › 灵动岛「全部设置」抽屉的卡头(跟工具栏入口同名)
        "图标样式",                                         // 菜单栏「歌词旁的图标」下面那行跳转链接,搜它落到通用页「菜单栏图标」(关键词)
        "Dock", "外观与语言", "启动与通知", "网络", "备份与迁移", // 通用页卡头
        "更新与帮助", "诊断与数据",                                   // 关于页卡头
        "更新设置",                                                   // 软件更新页的卡头
        "已改用自定义位置",                                           // 歌词文件夹的状态子行
        "此 Mac 未配备触控栏",                                         // 歌词显示 › 触控栏:没有触控栏时的说明卡
        // 全量扫库那条"下次启动接着跑"的状态子行。它是 subtitle 不是 title —— 上面那条
        // 正则里 `title:` 会顺带匹配到 `subtitle:` 的尾巴,所以状态子行一律走白名单
        // (同「已改用自定义位置」)。
        "上一轮扫描尚未完成，稍后将自动继续",
        "网络不可用，已暂停，稍后将自动继续",
        "需要 Discord 桌面版", "请打开 Discord", "Discord 尚未就绪",   // Discord 页的引导行(没装 / 没开 / 连不上时才有)
    ]
    let scannedFiles = [
        "SettingsView.swift", "AccountLinkingTab.swift",
        "UI/OverlayEditorStage.swift", "UI/NotchEditorStage.swift", "UI/MenuBarEditorStage.swift",
        "UI/OverlayStyleSettingsRows.swift", "UI/OverlayBehaviorSettingsRows.swift", "UI/AutoHideSettingsRows.swift",
        "UI/OverlayAllSettingsDrawer.swift", "UI/TouchBarSettingsRows.swift",
        "Settings/LanguagePackRow.swift", "Settings/PlayerLinkageRow.swift", "Settings/LyricsLibraryStats.swift",
        "Settings/SoftwareUpdatePage.swift", "Settings/TranscriptFollowCard.swift",
    ]
    let titlePattern = #/title:\s*L10n\.t\("((?:[^"\\]|\\.)*)"\)/#
    var scannedTitles: [String: [String]] = [:]   // 标题 → 出现的文件
    for relative in scannedFiles {
        let text = source(relative)
        // `SettingsGroupCard(` 是「全部设置」抽屉里各组卡的卡头,跟 SettingsCardHeader 同一回事。
        for marker in ["SettingsRow(", "SettingsSubRow(", "SettingsCardHeader(", "PlayerBundleChipsRow(", "SettingsGroupCard("] {
            var searchStart = text.startIndex
            while let found = text.range(of: marker, range: searchStart..<text.endIndex) {
                // 取到配对右括号或第一个 `{`(尾随闭包)为止的参数段。
                var depth = 1
                var index = found.upperBound
                while index < text.endIndex, depth > 0 {
                    let ch = text[index]
                    if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1 } else if ch == "{", depth == 1 { break }
                    index = text.index(after: index)
                }
                let segment = text[found.upperBound..<index]
                if let match = segment.firstMatch(of: titlePattern) {
                    scannedTitles[String(match.1), default: []].append(relative)
                }
                searchStart = found.upperBound
            }
        }
    }
    // 标题住在枚举里的三族行:标题块(`var title: String {`,按形态分文案的是 `func title(for:)`)里的 return L10n.t("…")。
    let enumTitleBlocks: [(file: String, marker: String, header: String)] = [
        ("UI/OverlayBehaviorSettingsRows.swift", "enum OverlayBehaviorItem", "var title: String {"),
        ("UI/AutoHideSettingsRows.swift", "enum AutoHideItem", "func title(for surface: AutoHideSurface) -> String {"),
        ("SettingsView.swift", "enum NotchBehaviorItem", "var title: String {"),
    ]
    let returnPattern = #/return L10n\.t\("((?:[^"\\]|\\.)*)"\)/#
    for block in enumTitleBlocks {
        let text = source(block.file)
        guard let enumRange = text.range(of: block.marker),
              let titleRange = text.range(of: block.header, range: enumRange.upperBound..<text.endIndex) else {
            expectEqual(false, true, "设置搜索: 找到了 \(block.marker) 的 title 块")
            continue
        }
        // 块到下一个同缩进的 `    }` 结束。
        let rest = text[titleRange.upperBound...]
        let blockEnd = rest.range(of: "\n    }")?.lowerBound ?? rest.endIndex
        var count = 0
        for match in rest[..<blockEnd].matches(of: returnPattern) {
            scannedTitles[String(match.1), default: []].append(block.file + "#" + block.marker)
            count += 1
        }
        expectEqual(count >= 2, true, "设置搜索: \(block.marker) 的标题块扫到了 \(count) 个字面量")
    }
    expectEqual(scannedTitles.count >= 100, true, "设置搜索: 源码里扫到了 \(scannedTitles.count) 个不同的字面量标题")
    let unindexed = scannedTitles.keys.filter { !indexedTitles.contains($0) && !intentionallyUnindexed.contains($0) }.sorted()
    expectEqual(unindexed.map { "\($0) @ \(scannedTitles[$0]!.joined(separator: ","))" }, [],
                "设置搜索: 源码里每个设置行标题都在目录里(新加了行就到 Core SettingsSearchCatalog 登记,或写进白名单)")
    let staleAllowlist = intentionallyUnindexed.filter { scannedTitles[$0] == nil }.sorted()
    expectEqual(staleAllowlist, [], "设置搜索: 白名单里的每一项都还真的存在于源码里")
    // 两处「内容」浮层不放标读音的语言:那是所有展示面共用的设置,只在「歌词 › 语言 › 标注读音的语言」设(04 章决策 47)。
    func memberBody(_ text: String, after marker: String) -> String {
        sourceBody(marker, in: text)
    }
    let contentRows = [
        memberBody(source("UI/OverlayStyleSettingsRows.swift"), after: "struct OverlayContentSettingsRows: View {"),
        memberBody(source("SettingsView.swift"), after: "private var lyricsWindowContentRows: some View {"),
    ]
    expectEqual(contentRows.map { $0.contains("L10n.t(\"读音\")") && !$0.localizedCaseInsensitiveContains("romanizationScripts") && !$0.contains("标注") },
                [true, true], "设置搜索: 两处「内容」浮层不放「标注读音的语言」")
    // 「内容」组按段各登记一遍:上面那条覆盖检查按标题判,两段都有「读音」「译文」,漏登记一段它看不出来。
    func contentGroupTitles(_ section: String) -> Set<String> {
        Set(entries.filter { $0.sectionValue == section && $0.pathKeys.last == "内容" }.map(\.titleKey))
    }
    expectEqual(contentGroupTitles(LyricsSurface.overlay.appearanceSectionRawValue), ["读音", "译文", "下一句", "下一句排法"],
                "设置搜索: 悬浮歌词「内容」几行都登记在悬浮歌词那一段")
    expectEqual(contentGroupTitles(SettingsSearchCatalog.lyricsWindowSectionValue), ["读音", "进度条", "译文", "统计来源"],
                "设置搜索: 歌词窗口「内容」几行都登记在歌词窗口那一段(进度条只在迷你,统计来源在两个账号都连着时才有)")
    let allowlistedButIndexed = intentionallyUnindexed.filter { indexedTitles.contains($0) }.sorted()
    expectEqual(allowlistedButIndexed, [], "设置搜索: 白名单与目录不重叠")

    // ---- 导出给功能清单 ----
    // `scripts/gen-feature-list.py` 读 `shared/settings-catalog.json` 生成功能清单的「全部设置」,这份文件必须跟目录逐字节一致。
    // 设 LYRIMUSE_WRITE_SETTINGS_CATALOG=1 时改为重写它。
    let exportURL = sourcesDir.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("shared/settings-catalog.json")
    let exportedRows: [[String: Any]] = entries.map { entry in
        let dest: String
        switch entry.destination {
        case .tab(let raw): dest = "tab:\(raw)"
        case .account(let name): dest = "account:\(name)"
        case .softwareUpdate: dest = "softwareUpdate"
        case .labs: dest = "labs"
        case .lyricPlugins: dest = "lyricPlugins"
        }
        var row: [String: Any] = ["dest": dest, "path": entry.pathKeys, "title": entry.titleKey]
        if let subtitle = entry.subtitleKey { row["subtitle"] = subtitle }
        if let mini = entry.lyricsWindowMini { row["lyricsWindowMini"] = mini }
        return row
    }
    var exported = (try? JSONSerialization.data(withJSONObject: ["entries": exportedRows],
                                                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    exported.append(0x0A)
    if ProcessInfo.processInfo.environment["LYRIMUSE_WRITE_SETTINGS_CATALOG"] == "1" {
        try? exported.write(to: exportURL, options: .atomic)
    }
    expectEqual(FileManager.default.contents(atPath: exportURL.path) == exported, true,
                "设置搜索: shared/settings-catalog.json 跟目录一致(不一致就跑 LYRIMUSE_WRITE_SETTINGS_CATALOG=1 swift run lyrimuse-selftest -f settings-search,再跑 python3 scripts/gen-feature-list.py)")

    // ---- 4. 匹配器 ----
    expectEqual(SettingsSearchMatcher.rank(query: "字号", title: "字号", secondary: []), 0, "匹配: 标题整体命中 = 0")
    expectEqual(SettingsSearchMatcher.rank(query: "字", title: "字号", secondary: []), 0, "匹配: 标题前缀 = 0")
    expectEqual(SettingsSearchMatcher.rank(query: "号", title: "字号", secondary: []), 1, "匹配: 标题包含 = 1")
    expectEqual(["เนื้อเพลง", "แถบเมนู", "แสด", "เนื", "Thai"].map { SettingsSearchMatcher.rank(query: $0, title: "แสดงเนื้อเพลงบนแถบเมนู", secondary: []) },
                [1, 1, 0, 1, nil], "匹配: 泰文词间不空格,子串照样命中;声调符号还没打的半截词也命中")
    expectEqual(SettingsSearchMatcher.rank(query: "Cửa", title: "Cu\u{031B}\u{0309}a so\u{0302}\u{0309} lời", secondary: []), 0,
                "匹配: 先转 NFC,预组合和组合写法的越南语算同一个字")
    expectEqual(["ileri", "İleri", "ILERI", "işik", "ışık", "IŞIK", "ayar"].map { SettingsSearchMatcher.rank(query: $0, title: "İleri Işık", secondary: []) },
                [0, 0, 0, 1, 1, 1, nil], "匹配: 土耳其语 İ / i、I / ı 都折成 i,大小写怎么打都命中")
    expectEqual(["फॉन्ट", "फ़ॉन्ट", "फ़ॉन्ट", "दिखाएं", "दिखाएँ", "गीत"].map { SettingsSearchMatcher.rank(query: $0, title: "फ़ॉन्ट दिखाएँ", secondary: []) },
                [0, 0, 0, 1, 1, nil], "匹配: 印地语省掉 nukta、写成预组合字、拿 anusvara 代 chandrabindu 都命中")
    expectEqual(SettingsSearchMatcher.rank(query: "font", title: "字号", secondary: ["font size"]), 2, "匹配: 只在次要字段 = 2")
    expectEqual(SettingsSearchMatcher.rank(query: "SPOTIFY", title: "播放器", secondary: ["Spotify"]), 2, "匹配: 不区分大小写")
    expectEqual(SettingsSearchMatcher.rank(query: "xyz", title: "字号", secondary: ["font size"]), nil, "匹配: 不命中 = nil")
    expectEqual(SettingsSearchMatcher.rank(query: "   ", title: "字号", secondary: []), nil, "匹配: 空查询不命中")
    expectEqual(SettingsSearchMatcher.rank(query: "菜单栏 字号", title: "字号", secondary: ["歌词显示 › 菜单栏"]), 0,
                "匹配: 多词——每个词都得命中,等级看标题")
    expectEqual(SettingsSearchMatcher.rank(query: "菜单栏 abc", title: "字号", secondary: ["歌词显示 › 菜单栏"]), nil,
                "匹配: 多词——有一个词落空就不命中")
    expectEqual(SettingsSearchMatcher.normalize("  Font   Size \n"), "fontsize", "匹配: 归一化去掉全部空白、小写")
    expectEqual(SettingsSearchMatcher.normalize("Last.fm · 歌词显示 › 菜单栏，「字号」"), "lastfm歌词显示菜单栏字号", "匹配: 归一化去掉中英文标点")
    expectEqual(["lastfm", "LastFM", "last fm", "last.fm", "Last.fm", "LAST-FM", "fm"].map { SettingsSearchMatcher.rank(query: $0, title: "Last.fm", secondary: []) },
                [0, 0, 0, 0, 0, 0, 1], "匹配: 搜 Last.fm 不管带不带点、空格、连字符都命中(14 章决策 226)")
    expectEqual(SettingsSearchMatcher.rank(query: "lastfm", title: "Scrobble 规则", secondary: ["Last.fm", "规则"]), 2,
                "匹配: 次要字段里的 Last.fm 也忽略标点")
    expectEqual(SettingsSearchMatcher.rank(query: "fontsize", title: "Font Size", secondary: []), 0, "匹配: 查询不带空格也能搜到带空格的标题")
    expectEqual(SettingsSearchMatcher.rank(query: "歌词，显示", title: "歌词显示", secondary: []), 0, "匹配: 中文全角标点同样忽略")
    expectEqual(["...", " · ", "》"].map { SettingsSearchMatcher.rank(query: $0, title: "Last.fm", secondary: ["歌词显示 › 菜单栏"]) },
                [nil, nil, nil], "匹配: 全是标点的查询不命中,不会把整份目录都列出来")
    // 字体选单的搜索跟设置搜索同一套比较规则(04 章决策 109)。
    expectEqual(["sfpro", "SF-Pro", "sf pro", "SF.PRO", "pro", "mono"].map { FontFamilySearch.matches(query: $0, family: "SF Pro", localizedName: nil) },
                [true, true, true, true, true, false], "字体搜索: 忽略大小写、标点和空白,「sfpro」「SF-Pro」都命中「SF Pro」")
    expectEqual(["苹方", "pingfangsc", "PingFang-SC", "宋体"].map { FontFamilySearch.matches(query: $0, family: "PingFang SC", localizedName: "苹方-简") },
                [true, true, true, false], "字体搜索: 族名、本地化名都拿来比")
    expectEqual(FontFamilySearch.matches(query: "-", family: "SF Pro", localizedName: nil), false, "字体搜索: 全是标点的查询不命中")
    let picker = source("UI/FontFamilyPicker.swift")
    expectEqual(sourceHas(picker, "system.filter { FontFamilySearch.matches(query: keyword, family: $0, localizedName: localizedName(of: $0)) }")
                && sourceHas(picker, "customFonts.fonts.filter { FontFamilySearch.matches(query: keyword, family: $0.familyName, localizedName: nil) }")
                && !picker.contains("localizedCaseInsensitiveContains(keyword)"), true,
                "字体搜索: 系统字体区和「已导入」区都走 FontFamilySearch")
    let ranked = SettingsSearchMatcher.ranked(
        [("字体", ["背景"]), ("毛玻璃背景", [String]()), ("背景颜色", [String]())],
        query: "背景", title: { $0.0 }, secondary: { $0.1 })
    expectEqual(ranked.map(\.0), ["背景颜色", "毛玻璃背景", "字体"], "匹配: 排序按等级,同级保持原顺序")
    // 侧栏结果按页归拢:页的先后看各自最靠前的那一条,组名对得上的排在只有关键词沾边的前面。
    func byPage(_ items: [SearchRow], _ query: String) -> [String] {
        SettingsSearchMatcher.rankedByPage(items, query: query, title: { $0.title }, path: { $0.path }, secondary: { $0.keywords + $0.path }, page: { $0.page })
            .map { $0.page + "/" + $0.title }
    }
    expectEqual(byPage([("位置", ["显示"], ["Dock"], "显示"), ("图标", ["通用", "菜单栏"], ["Dock"], "通用"),
                        ("在 Dock 中显示", ["通用", "Dock"], [], "通用"), ("播放进度", ["通用", "Dock"], [], "通用")], "dock"),
                ["通用/在 Dock 中显示", "通用/播放进度", "通用/图标", "显示/位置"], "按页排: 同一页在一起,标题 > 组名 > 关键词")
    expectEqual(byPage([("甲", ["一"], ["字"], "一"), ("大字", ["一"], [], "一"), ("字号", ["二"], [], "二"), ("乙", ["三"], ["字"], "三"), ("字体", ["一"], [], "一")], "字"),
                ["二/字号", "一/字体", "一/大字", "一/甲", "三/乙"], "按页排: 两页一样靠前时看目录顺序,页内按等级")
    expectEqual(byPage([("甲", ["一"], ["字"], "一"), ("字号", ["二"], [], "二")], "字"), ["二/字号", "一/甲"], "按页排: 最相关的那一页排前面,不按目录顺序")
    expectEqual(byPage([("从 A 同步", ["B"], [], "B"), ("记到 A", ["A"], [], "A")], "a"), ["A/记到 A", "B/从 A 同步"], "按页排: 一样靠前时页名对得上的先排")
    expectEqual(byPage([("A 同步", ["B"], [], "B"), ("记到 A", ["A"], [], "A")], "a"), ["B/A 同步", "A/记到 A"], "按页排: 标题命中更好的那一页仍在前,页名不越级")
    expectEqual([byPage([("甲", ["一"], [], "一")], ""), byPage([("甲", ["一"], [], "一")], "乙")], [[], []], "按页排: 空查询、不命中零结果")
    func catalogByPage(_ query: String) -> [SettingsSearchEntry] {
        SettingsSearchMatcher.rankedByPage(entries, query: query, title: { $0.titleKey }, path: { $0.pathKeys }, secondary: { $0.keywords + $0.pathKeys },
                                           page: { $0.destination })
    }
    expectEqual(catalogByPage("Last.fm").first?.destination, .account("lastfm"), "目录: 搜「Last.fm」先出 Last.fm 页")
    let dockHits = catalogByPage("Dock")
    expectEqual(dockHits.prefix(2).map(\.titleKey), ["在 Dock 中显示", "在图标上显示播放进度"], "目录: 搜「Dock」时 Dock 那一组的两条挨着排最前")
    for query in ["Dock", "对齐方式", "字号", "歌词", "Last.fm"] {
        let pages = catalogByPage(query).map(\.destination)
        let runs = zip(pages, pages.dropFirst()).filter { $0 != $1 }.count + (pages.isEmpty ? 0 : 1)
        expectEqual(runs, Set(pages).count, "目录: 搜「\(query)」每一页只占连着的一段")
        expectEqual(Set(catalogByPage(query).map(\.id)),
                    Set(SettingsSearchMatcher.ranked(entries, query: query, title: { $0.titleKey }, secondary: { $0.keywords + $0.pathKeys }).map(\.id)),
                    "目录: 搜「\(query)」按页排不多不少")
    }
    let resultsSource = source("Settings/SettingsSearch.swift")
    expectEqual(sourceHas(resultsSource, "SettingsSearchMatcher.rankedByPage(all, query: query, title: { $0.title }, path: { $0.path }")
                    && sourceHas(resultsSource, "page: { $0.entry.destination })"), true, "设置搜索(契约): 侧栏结果按页排")
    let resultRow = sourceBody("struct SettingsSearchResultRow: View {", in: resultsSource)
    expectEqual(sourceHas(resultRow, "SettingsSearchPageIcon(destination: hit.entry.destination) .accessibilityHidden(true)")
                    && sourceHas(resultRow, ".accessibilityLabel(hit.title) .accessibilityValue(hit.breadcrumb)") && sourceCount(resultRow, ".lineLimit(2)") == 2, true,
                "设置搜索(契约): 每行有那一页的图标、旁白不念图标,长标题折两行")
    expectEqual(SettingsSearchMatcher.ranked([("a", [String]())], query: "", title: { $0.0 }, secondary: { $0.1 }).count, 0,
                "匹配: 空查询零结果")

    // 目录层面的抽查:五个面的「字号」都能被同一个词搜到,且顺序跟目录一致;快捷键页那两格也搜得到。
    let fontSizeHits = SettingsSearchMatcher.ranked(entries, query: "字号", title: { $0.titleKey }, secondary: { $0.keywords + $0.pathKeys })
    expectEqual(fontSizeHits.filter { $0.pathKeys != ["快捷键"] }.map(\.sectionValue),
                ["overlay", "notch", "menuBar", "touchBar", "lyricsWindow", "lyricsWindow"],
                "目录: 「字号」命中悬浮歌词、灵动岛、菜单栏、触控栏、歌词窗口迷你尺寸五条,按目录顺序,再是完整尺寸的「字号缩放」")
    expectEqual(fontSizeHits.filter { $0.pathKeys == ["快捷键"] }.map(\.titleKey), ["放大悬浮歌词字号", "缩小悬浮歌词字号"],
                "目录: 「字号」也命中快捷键页的放大 / 缩小悬浮歌词字号")
    let lastfmHits = SettingsSearchMatcher.ranked(entries, query: "lastfm", title: { $0.titleKey }, secondary: { $0.keywords + $0.pathKeys })
    expectEqual(lastfmHits.count == SettingsSearchMatcher.ranked(entries, query: "Last.fm", title: { $0.titleKey }, secondary: { $0.keywords + $0.pathKeys }).count
                && lastfmHits.contains { $0.titleKey == "Scrobble 规则" }, true,
                "目录: 搜「lastfm」跟搜「Last.fm」命中同样多条,含 Last.fm 页的 Scrobble 规则")
    // 大模型「服务」菜单里的每一家(按预设表取英文名,外加中文名和公司名)都能把「翻译来源」搜出来,新加预设漏了关键词会红。
    func findsTranslationEngines(_ query: String) -> Bool {
        SettingsSearchMatcher.ranked(entries, query: query, title: { $0.titleKey }, secondary: { $0.keywords + $0.pathKeys })
            .contains { $0.titleKey == "翻译来源" }
    }
    let vendorQueries = TranslationLLM.presets.map(\.name)
        + ["通义千问", "智谱", "硅基流动", "豆包", "Anthropic", "Moonshot", "月之暗面", "GLM", "zai", "火山方舟", "byteplus", "claude"]
    expectEqual(vendorQueries.filter { !findsTranslationEngines($0) }, [],
                "目录: 大模型的各家服务名(Claude、通义千问、Kimi、智谱 / Z.ai、硅基流动、豆包 / BytePlus 等)都搜得到翻译来源")
    // 两个收听账号的「榜单」「足迹」都搜得到,落到各自那一段;热力图在「足迹」段,不在 ListenBrainz「统计」段的收听历史里。
    func accountHits(_ query: String) -> [String] {
        SettingsSearchMatcher.ranked(entries, query: query, title: { $0.titleKey }, secondary: { $0.keywords + $0.pathKeys })
            .compactMap { entry in
                guard case .account(let name) = entry.destination, name == "lastfm" || name == "listenBrainz" else { return nil }
                return "\(name)/\(entry.sectionValue ?? "-")/\(entry.titleKey)"
            }
    }
    expectEqual(accountHits("榜单"), ["listenBrainz/chart/收听最多", "lastfm/chart/收听最多"], "目录: 搜「榜单」落到两个账号页的「收听最多」")
    expectEqual(Set(accountHits("足迹")),
                Set(["收听足迹", "收听时段", "歌手地区分布", "那年今日"].flatMap { ["listenBrainz/footprint/\($0)", "lastfm/onThisDay/\($0)"] }),
                "目录: 搜「足迹」落到两个账号页「足迹」段的四张卡")
    expectEqual(accountHits("热力图"), ["listenBrainz/footprint/收听足迹", "lastfm/onThisDay/收听足迹"],
                "目录: 搜「热力图」落到两个账号页的「收听足迹」,不再落到 ListenBrainz 的收听历史")
    expectEqual([accountHits("最近记录"), accountHits("最近收听")],
                [["lastfm/stats/最近记录", "listenBrainz/stats/最近收听"], ["listenBrainz/stats/最近收听", "lastfm/stats/最近记录"]],
                "目录: 最近收听(ListenBrainz)和最近记录(Last.fm)两种叫法都落到两个账号页的统计段,标题对上的那页在前")
    expectEqual(accountHits("统计来源"), [], "目录: 「统计来源」不在账号页")
    expectEqual(entries.filter { $0.titleKey == "统计来源" }.map { $0.pathKeys + [$0.sectionValue ?? "-"] },
                [["歌词显示", "歌词窗口", "内容", SettingsSearchCatalog.lyricsWindowSectionValue]], "目录: 「统计来源」在歌词窗口那一段「全部设置」抽屉的「内容」组")
    expectEqual(accountHits("补交").contains("listenBrainz/-/待补交的收听") && accountHits("补交").contains("lastfm/-/待补交的收听"), true,
                "目录: 搜「补交」落到两个账号页页头的待补交")
    // 「补交」作别名标题(各语言的叫法都进搜索,英文 Backfill);常见英文同义词写进关键词。
    let backfillEntries = entries.filter { $0.titleKey == "待补交的收听" }
    expectEqual(backfillEntries.count == 2
                && backfillEntries.allSatisfy { $0.alternateTitleKeys == ["补交"] && ["pending", "unsent", "offline"].allSatisfy($0.keywords.contains) },
                true, "目录: 两个账号页的待补交都带别名「补交」和 pending / unsent / offline")
    expectEqual(entries.filter { ["从 Last.fm 同步", "从 ListenBrainz 同步"].contains($0.titleKey) }
                    .allSatisfy { ["import", "migrate"].allSatisfy($0.keywords.contains) }, true,
                "目录: 两个「从 X 同步」带 import / migrate")
    expectEqual(entries.first { $0.titleKey == "收听里程碑" }?.keywords.contains("ListenBrainz"), true, "目录: 收听里程碑搜 ListenBrainz 也找得到")
    let qqHits = SettingsSearchMatcher.ranked(entries, query: "QQ", title: { $0.titleKey }, secondary: { $0.keywords + $0.pathKeys })
    expectEqual(qqHits.map(\.titleKey).contains("歌词来源"), true, "目录: 搜「QQ」能落到「歌词来源」卡")
    expectEqual(qqHits.map(\.titleKey).contains("音乐 App"), true, "目录: 搜「QQ」也能落到「音乐 App」卡")
    let progressEntry = entries.first { $0.titleKey == "进度条" && $0.sectionValue == SettingsSearchCatalog.lyricsWindowSectionValue }
    expectEqual(progressEntry != nil && SettingsSearchCatalog.lyricsWindowMiniOnlyTitles.contains("进度条"), true,
                "目录: 迷你「进度条」登记在歌词窗口那一段,命中时预览切到迷你")
    for query in ["自定义", "自定义颜色", "取色"] {
        let hits = SettingsSearchMatcher.ranked(entries, query: query, title: { $0.titleKey }, secondary: { $0.keywords + $0.pathKeys })
        expectEqual(hits.contains { $0.sectionValue == "notch" && $0.titleKey == "歌词颜色" }, true,
                    "目录: 搜「\(query)」能落到灵动岛的歌词颜色(有自定义档和取色器)")
    }
    for query in ["重置玻璃", "玻璃重置", "reset glass"] {
        let hits = SettingsSearchMatcher.ranked(entries, query: query, title: { $0.titleKey }, secondary: { $0.keywords + $0.pathKeys })
        expectEqual(hits.filter { $0.titleKey == "玻璃样式" }.compactMap(\.sectionValue), ["overlay", "notch"],
                    "目录: 搜「\(query)」定位到两个歌词窗口各自的玻璃样式行")
    }
    for query in ["闽南语", "台语", "台語", "Taiwanese", "Hokkien"] {
        let hits = SettingsSearchMatcher.ranked(entries, query: query, title: { $0.titleKey }, secondary: { $0.keywords + $0.pathKeys })
        expectEqual(hits.contains { $0.titleKey == "标注读音的语言" }, true, "目录: 搜「\(query)」能落到「标注读音的语言」")
    }
    // 通用页最前两张卡各管一件事:菜单栏图标、Dock。播放进度那一行的名字里没有「Dock」,带着「Dock」搜也要搜得到。
    expectEqual(["菜单栏图标", "Dock"].map { group in entries.filter { $0.pathKeys == ["通用", group] }.map(\.titleKey) },
                [["菜单栏图标", "App 图标", "专辑封面", "图标大小", "图标动画"],
                 ["在 Dock 中显示", SettingsSearchCatalog.dockProgressTitleKey]], "目录: 菜单栏图标和 Dock 各成一组")
    expectEqual(["Dock 进度", "Dock 播放进度", "程序坞 进度条", "Dock 图标 进度"].map { query in
        SettingsSearchMatcher.ranked(entries, query: query, title: { $0.titleKey }, secondary: { $0.keywords + $0.pathKeys }).map(\.titleKey)
    }, Array(repeating: [SettingsSearchCatalog.dockProgressTitleKey], count: 4), "目录: 带着「Dock」「程序坞」搜播放进度,落到 Dock 卡那一行")
    // 用户嫌歌词不准时多半照抱怨的原话搜,不会搜「时间轴偏移」。
    for query in ["歌词太快", "太慢", "不同步", "out of sync"] {
        let hits = SettingsSearchMatcher.ranked(entries, query: query, title: { $0.titleKey }, secondary: { $0.keywords + $0.pathKeys })
        expectEqual(hits.first?.titleKey, "时间轴偏移", "目录: 搜「\(query)」第一条是时间轴偏移")
    }

    // 「歌词窗口」那一段只在一种尺寸的预览下才有的行(14 章决策 56):命中时预览先切过去。
    let lyricsWindowEntries = entries.filter { $0.sectionValue == SettingsSearchCatalog.lyricsWindowSectionValue }
    let miniOnly = SettingsSearchCatalog.lyricsWindowMiniOnlyTitles
    let fullOnly = SettingsSearchCatalog.lyricsWindowFullOnlyTitles
    expectEqual(Set(lyricsWindowEntries.filter { $0.lyricsWindowMini == true }.map(\.titleKey)), miniOnly,
                "歌词窗口尺寸: 只有迷你的那几行在目录里标了迷你")
    expectEqual(Set(lyricsWindowEntries.filter { $0.lyricsWindowMini == false }.map(\.titleKey)), fullOnly,
                "歌词窗口尺寸: 只有完整的那几行在目录里标了完整")
    expectEqual(entries.filter { $0.sectionValue != SettingsSearchCatalog.lyricsWindowSectionValue && $0.lyricsWindowMini != nil }.count,
                0, "歌词窗口尺寸: 别的段不带这个标记")
    let lyricsWindowTitles = Set(lyricsWindowEntries.map(\.titleKey))
    expectEqual(miniOnly.union(fullOnly).subtracting(lyricsWindowTitles).sorted(), [],
                "歌词窗口尺寸: 两份名单里的标题都在目录的歌词窗口那一段(改了名名单会落空)")
    expectEqual(miniOnly.intersection(fullOnly).sorted(), [], "歌词窗口尺寸: 两份名单不重叠")
    // 设置页里只在一种尺寸下才画的几组,行标题都得在对应名单里:新加一行忘了登记会红。
    let settingsSource = source("SettingsView.swift")
    func block(from start: String, to end: String) -> String {
        guard let s = settingsSource.range(of: start),
              let e = settingsSource.range(of: end, range: s.upperBound..<settingsSource.endIndex) else { return "" }
        return String(settingsSource[s.upperBound..<e.lowerBound])
    }
    func rowTitles(_ text: String) -> Set<String> { Set(text.matches(of: titlePattern).map { String($0.1) }) }
    let miniBlocks = [
        block(from: "    private var lyricsWindowMiniHeaderRows: some View {", to: "\n    }\n"),
        block(from: "    private var lyricsWindowMiniHeaderSizeRows: some View {", to: "\n    }\n"),
        block(from: "        case .layout:\n            if let miniLyricsLayout {", to: "            if let alignment {"),
        block(from: "    private var lyricsWindowBehaviorRows: some View {", to: "\n    }\n"),
    ]
    let fullBlocks = [
        block(from: "    private var lyricsWindowCoverRows: some View {", to: "\n    }\n"),
        block(from: "private struct MotionCoverCacheRow: View {", to: "\n}\n"),
        block(from: "    private func lyricsWindowAlignmentRows(", to: "\n    }\n"),
        block(from: "    private var lyricsWindowFontScaleTiles: some View {", to: "\n    }\n"),
        block(from: "    private var lyricsWindowDepthTiles: some View {", to: "\n    }\n"),
        block(from: "    private var lyricsWindowSubLineFontTiles: some View {", to: "\n    }\n"),
        block(from: "    private var lyricsWindowSubLineColorTiles: some View {", to: "\n    }\n"),
    ]
    expectEqual(miniBlocks.allSatisfy { !$0.isEmpty } && fullBlocks.allSatisfy { !$0.isEmpty }, true,
                "歌词窗口尺寸(契约): 认得出设置页里只在一种尺寸下才画的几组(认不出 = 改名了,先改这里)")
    let miniBlockTitles = miniBlocks.reduce(into: Set<String>()) { $0.formUnion(rowTitles($1)) }
    let fullBlockTitles = fullBlocks.reduce(into: Set<String>()) { $0.formUnion(rowTitles($1)) }
    expectEqual(miniBlockTitles.isEmpty || fullBlockTitles.isEmpty, false, "歌词窗口尺寸(契约): 那几组里扫得到行标题")
    expectEqual(miniBlockTitles.subtracting(miniOnly).sorted(), [], "歌词窗口尺寸: 顶部信息、迷你布局、行为三组的行都登记为只有迷你")
    expectEqual(fullBlockTitles.subtracting(fullOnly).sorted(), [], "歌词窗口尺寸: 封面那一组和对齐方式都登记为只有完整")
    // 迷你独有的字号、长句处理、歌词布局,靠完整尺寸那一支不传它们的绑定:真要让完整尺寸也有,名单得跟着改。
    let fullBranch = block(from: "        } else {\n            lyricsWindowAppearanceRowsImpl(", to: "\n        }\n")
    expectEqual(!fullBranch.isEmpty && ["fontSize:", "lineOverflow:", "miniLyricsLayout:"]
                    .allSatisfy { !fullBranch.contains($0) }, true,
                "歌词窗口尺寸: 完整尺寸那一支外观行不传迷你独有的那几样绑定")
    // 跳转那一段:写完分段键、翻面板之前,把预览切到这一行所在的尺寸。
    let jump = block(from: "    private func openSettingsSearchHit(_ hit: SettingsSearchHit, highlightFor", to: "        searchRouter.reveal(hit, for: duration)")
    expectEqual(sourceHas(jump, "if let mini = entry.lyricsWindowMini {\n            UserDefaults.standard.set(mini, forKey: LyricsWindowPreviewStage.showsMiniStorageKey)\n        }\n        switch entry.destination {"),
                true, "歌词窗口尺寸: 命中时先切预览尺寸,再翻面板")

    // 随设置显隐的行:搜到时它不在页面上,一起点亮决定它出不出现的那一行(不替用户改设置,14 章决策 133)。
    do {
        let menuBar = ["歌词显示", "菜单栏", "布局"]
        let notch = ["歌词显示", "灵动岛", "歌词行"]
        let lastfm = ["Last.fm", "规则"]
        func gate(_ path: [String], _ title: String, false falseConditions: Set<String>) -> String? {
            SettingsSearchCatalog.gateTitle(path: path, title: title) { !falseConditions.contains($0) }
        }
        expectEqual(gate(menuBar, "显示在", false: ["menuBar.centerSelected"]), "歌词位置", "搜索门: 没选菜单栏正中时「显示在」落到「歌词位置」")
        expectEqual(gate(menuBar, "显示在", false: []), nil, "搜索门: 行在页面上不加门")
        expectEqual(gate(menuBar, "对齐方式", false: ["menuBar.centerIdle"]), "歌词位置",
                    "搜索门: 放在菜单栏正中时对齐方式落到「歌词位置」")
        expectEqual(gate(menuBar, "对齐方式", false: []), nil, "搜索门: 两种宽度模式都有对齐方式,不加门")
        expectEqual(gate(notch, "对齐方式", false: ["menuBar.centerIdle"]), nil, "搜索门: 按段区分,菜单栏的条件管不到灵动岛同名行")
        expectEqual(gate(notch, "封面位置", false: ["notch.lyricRowArtwork"]), "显示封面", "搜索门: 灵动岛封面位置落到「显示封面」")
        expectEqual(gate(notch, "封面位置", false: ["notch.lyricRowShown", "notch.lyricRowArtwork"]), "歌词放在",
                    "搜索门: 歌词行整组藏着时落到「歌词放在」")
        expectEqual(gate(notch, "展开时预览下一句", false: ["notch.expandedNextLine", "notch.lyricRowShown"]), "歌词放在",
                    "搜索门: 落点自己也藏着时接着往上找")
        expectEqual([gate(notch, "对齐方式", false: ["notch.lyricRowShown", "notch.lyricsInEars"]), gate(notch, "副行", false: ["notch.lyricRowShown"]),
                     gate(notch, "对齐方式", false: ["notch.showLyrics", "notch.lyricRowShown", "notch.lyricLineShown"])],
                    [nil, "歌词放在", "歌词放在"],
                    "搜索门: 歌词放在顶行时对齐方式还在、副行落到「歌词放在」,不显示时都落过去")
        expectEqual([gate(notch, "对齐方式", false: ["notch.lyricRowShown", "notch.lyricLineShown"]),
                     gate(notch, "耳朵里对齐", false: []), gate(notch, "耳朵里对齐", false: ["notch.lyricsInEars"]),
                     gate(notch, "卡拉OK效果", false: ["notch.lyricRowShown", "notch.lyricLineShown"])],
                    ["歌词放在", nil, "歌词放在", nil],
                    "搜索门: 歌词放在耳朵时对齐方式落到「歌词放在」、「耳朵里对齐」和卡拉OK在;不在耳朵时「耳朵里对齐」落到「歌词放在」")
        expectEqual(gate(notch, "展开时预览下一句", false: ["notch.expandedNextLine"]), "副行", "搜索门: 只隔一层时停在「副行」")
        let notchEar = ["歌词显示", "灵动岛", "左耳"]
        expectEqual([gate(notch, "玻璃样式", false: ["notch.glass"]), gate(notch, "玻璃样式", false: [])],
                    ["风格", nil], "玻璃样式只在收起或展开时使用玻璃才显示，否则搜索定位到风格")
        expectEqual([gate(notchEar, "跟随音乐跳动", false: ["notch.equalizer"]), gate(notchEar, "跟随音乐跳动", false: [])],
                    ["音浪", nil], "搜索门: 音浪关着时「跟随音乐跳动」落到「音浪」(开着时由那一行自己点亮)")
        expectEqual(source("Settings/SettingsSearch.swift").contains("notch.earWidthsSplit"), false,
                    "搜索门(契约): 左右耳恒等宽,没有「分开时才有」的门")
        expectEqual(sourceHas(source("Settings/SettingsSearch.swift"), "case \"notch.equalizer\": return s.notchShowsEqualizer && RealAudioMeter.isSupported")
                        && sourceHas(source("UI/NotchSettingsRows.swift"), "private var showsFollowsAudioButton: Bool { showsEqualizerHere && RealAudioMeter.isSupported }"), true,
                    "搜索门(契约): 「跟随音乐跳动」的门跟按钮一样看系统支不支持")
        expectEqual(sourceHas(sourceBody("func search(_ query: String) -> [SettingsSearchHit] {", in: source("Settings/SettingsSearch.swift")),
                              "&& (showsFollowsAudio || $0.entry.titleKey != SettingsSearchCatalog.notchFollowsAudioTitleKey)")
                        && sourceHas(source("Settings/SettingsSearch.swift"), "let showsFollowsAudio = RealAudioMeter.isSupported")
                        && SettingsSearchCatalog.entries.contains { $0.titleKey == SettingsSearchCatalog.notchFollowsAudioTitleKey }, true,
                    "搜索(契约): macOS 14.2 以下没有「跟随音乐跳动」按钮,这一条不进搜索结果(05 章决策 152)")
        expectEqual(sourceHas(sourceBody("func search(_ query: String) -> [SettingsSearchHit] {", in: source("Settings/SettingsSearch.swift")),
                              "&& (showsFollowAudioCard || ($0.entry.titleKey != SettingsSearchCatalog.transcriptFollowTitleKey && $0.entry.titleKey != SettingsSearchCatalog.songAlignTitleKey))")
                        && sourceHas(source("SettingsView.swift"), "if PodcastTranscriptAligner.isSupported")
                        && [SettingsSearchCatalog.transcriptFollowTitleKey, SettingsSearchCatalog.songAlignTitleKey].allSatisfy { key in SettingsSearchCatalog.entries.contains { $0.titleKey == key } }, true,
                    "搜索(契约): 系统没有本机识别时没有「跟随声音」这张卡,两行都不进搜索结果")
        let searchSrc = source("Settings/SettingsSearch.swift")
        expectEqual([sourceHas(searchSrc, "case \"notch.showLyrics\": return s.notchLyricsLocation != .hidden"),
                     sourceHas(searchSrc, "case \"notch.lyricLineShown\": return s.notchLyricsLocation == .lyricRow || s.notchLyricsLocation == .topRow"),
                     sourceHas(searchSrc, "case \"notch.lyricsInEars\": return s.notchLyricsLocation == .ears"),
                     sourceHas(searchSrc, "case \"notch.lyricRowShown\": return s.notchLyricsLocation == .lyricRow"),
                     searchSrc.contains("notch.leftEarLyrics")],
                    [true, true, true, true, false],
                    "搜索门(契约): 灵动岛「歌词行」组各门按「歌词放在」四档判,跟那几行自己的显隐同一个判据(05 章决策 172)")
        expectEqual(gate(lastfm, "歌名", false: ["lastfm.matchCustom"]), "匹配模式", "搜索门: Last.fm 歌名落到「匹配模式」")
        expectEqual(gate(lastfm, "歌名", false: ["lastfm.mirror", "lastfm.matchCustom"]), "Scrobble 规则",
                    "搜索门: Scrobble 关着时落到「Scrobble 规则」")
        let listenBrainz = ["ListenBrainz", "规则"]
        expectEqual(["匹配模式", "歌名", "歌手", "提交时机", "提交短于 30 秒的曲目", "提交收听的播放器"].map { gate(listenBrainz, $0, false: ["listenBrainz.submit"]) },
                    Array(repeating: "提交规则", count: 6), "搜索门: ListenBrainz 提交关着时规则几行落到卡头「提交规则」")
        expectEqual([gate(listenBrainz, "歌名", false: ["listenBrainz.matchCustom"]), gate(listenBrainz, "歌手", false: ["listenBrainz.matchCustom"]),
                     gate(listenBrainz, "歌名", false: ["lastfm.matchCustom"])],
                    ["匹配模式", "匹配模式", nil], "搜索门: ListenBrainz 歌名、歌手没选自定义时落到「匹配模式」,只看自己那一页的档位")
        expectEqual([gate(listenBrainz, "匹配模式", false: ["lastfm.mirror"]), gate(lastfm, "匹配模式", false: ["listenBrainz.submit"])],
                    [nil, nil], "搜索门: 两页同名的「匹配模式」各看各的开关")
        expectEqual([gate(["ListenBrainz"], "提交收听到 ListenBrainz", false: ["listenBrainz.linked"]),
                     gate(["ListenBrainz"], "提交收听到 ListenBrainz", false: [])],
                    ["账号信息", nil], "搜索门: 没连账号时「提交收听到 ListenBrainz」落到「账号信息」")
        expectEqual([gate(["ListenBrainz"], "待补交的收听", false: ["listenBrainz.linked"]), gate(["Last.fm"], "待补交的收听", false: ["lastfm.linked"]),
                     gate(["Last.fm"], "Scrobble 到 Last.fm", false: ["lastfm.linked"]), gate(["Last.fm"], "待补交的收听", false: [])],
                    ["账号信息", "账号信息", "账号信息", nil], "搜索门: 没连账号时两页页头的开关、待补交落到「账号信息」卡")
        expectEqual([gate(["歌词显示", "歌词窗口"], "统计来源", false: ["listening.bothConnected"]), gate(["歌词显示", "歌词窗口"], "统计来源", false: [])],
                    ["读音", nil], "搜索门: 只连一个账号时「统计来源」落到抽屉「内容」组里的「读音」")
        let searchGates = source("Settings/SettingsSearch.swift")
        expectEqual(sourceHas(searchGates, "case \"listenBrainz.submit\": return features.listenBrainzSubmit")
                    && sourceHas(searchGates, "case \"listenBrainz.linked\": return !ConfigStore.shared.listenbrainzToken.isEmpty")
                    && sourceHas(searchGates, "case \"lastfm.linked\": return !ConfigStore.shared.lastfmScrobbleSessionKey.isEmpty")
                    && sourceHas(searchGates, "case \"listening.bothConnected\": return ListeningStatsHub.shared.bothConnected"),
                    true, "搜索门(契约): 账号页、歌词窗口页这几个门跟那几行自己的显隐同一个判据")
        let window = ["歌词显示", "歌词窗口"]
        let overlay = ["歌词显示", "悬浮歌词"]
        for (path, condition, glass, parent) in [(notch, "notch.liveGlass", "notch.glass", "风格"),
                                                  (overlay, "overlay.liveGlass", "overlay.liquidGlass", "背景")] {
            expectEqual([gate(path, "玻璃透明度", false: []), gate(path, "玻璃透明度", false: [glass])],
                        [nil, parent], "玻璃透明度可以直接搜索，未选玻璃时定位到背景入口")
            expectEqual([gate(path, "实时刷新", false: []), gate(path, "实时刷新", false: [condition]),
                         gate(path, "实时刷新", false: [condition, glass])],
                        [nil, "玻璃样式", parent], "清透、标准显示刷新开关，磨砂时定位到样式")
        }
        for title in ["模糊", "变暗"] {
            expectEqual([gate(notch, title, false: []), gate(notch, title, false: ["notch.standardGlass"]),
                         gate(notch, title, false: ["notch.standardGlass", "notch.glass"])],
                        [nil, "玻璃样式", "风格"], "灵动岛标准玻璃参数随材质逐层定位")
            expectEqual([gate(overlay, title, false: []), gate(overlay, title, false: ["overlay.standardGlass"]),
                         gate(overlay, title, false: ["overlay.standardGlass", "overlay.liquidGlass"])],
                        [nil, "玻璃样式", "背景"], "悬浮歌词标准玻璃参数随材质逐层定位")
        }
        for (title, condition) in [("玻璃样式", "overlay.liquidGlass"), ("玻璃浓淡", "overlay.glass"), ("背景颜色", "overlay.backgroundColor")] {
            expectEqual([gate(overlay, title, false: [condition]), gate(overlay, title, false: [])], ["背景", nil],
                        "悬浮歌词的材质选项未显示时，搜索定位到背景")
        }
        // 八种状态逐个过:行在页面上就不改落点;不在就落到此刻在页面上的那一行,服务没开、没起来时是服务自己那一行。
        for (path, name, service) in [(window, "web", "网页歌词"), (overlay, "obs", "OBS 输出")] {
            for state in 0..<8 {
                let enabled = state & 1 != 0, failed = state & 2 != 0, lan = state & 4 != 0
                let rows = WebLyricsSettingsRows(enabled: enabled, failed: failed, allowsLAN: lan)
                let off = Set((rows.offersCopy ? [] : [name + ".running"]) + (lan ? [] : [name + ".lan"]))
                let landing: String? = rows.showsRemoteAccess ? nil : enabled && !failed ? "允许局域网访问" : service
                expectEqual(["访问链接", "备用链接（IP 地址）", "重置访问密钥"].map { gate(path, $0, false: off) }, [landing, landing, landing],
                            "搜索门: \(service) 开 \(enabled) 没起来 \(failed) 局域网 \(lan) 时局域网链接几行的落点")
                expectEqual(gate(path, "备用链接（IP 地址）", false: off.union([name + ".ipLink"])), landing ?? "访问链接",
                            "搜索门: \(service) 只有一个地址时备用链接落到「访问链接」")
            }
            expectEqual(["端口", "允许局域网访问", service].map { gate(path, $0, false: [name + ".running", name + ".lan"]) }, [nil, nil, nil],
                        "搜索门: \(service) 一直在页面上的几行不改落点")
        }
        expectEqual([gate(window, "本机地址", false: ["web.running", "web.lan"]), gate(overlay, "浏览器源地址", false: ["obs.running", "obs.lan"]),
                     gate(overlay, "歌名卡", false: ["obs.running", "obs.lan"])], [nil, nil, nil], "搜索门: 地址、歌名卡没开服务也在页面上")
        // 「允许远程控制」只看允许局域网访问。
        expectEqual([gate(window, "允许远程控制", false: ["web.lan"]), gate(window, "允许远程控制", false: ["web.running"])], ["允许局域网访问", nil],
                    "搜索门: 「允许远程控制」只跟着「允许局域网访问」")
        expectEqual([sourceHas(searchGates, "case \"web.running\":\nreturn WebLyricsSettingsRows(enabled: s.webLyricsEnabled, failed: WebLyricsServer.screen.failedToStart,\nallowsLAN: s.webLyricsAllowLAN).offersCopy"),
                     sourceHas(searchGates, "case \"obs.running\":\nreturn WebLyricsSettingsRows(enabled: s.obsLyricsEnabled, failed: WebLyricsServer.obs.failedToStart,\nallowsLAN: s.obsLyricsAllowLAN).offersCopy"),
                     sourceHas(searchGates, "case \"web.ipLink\": return WebLyricsLANLinks(WebLyricsServer.screen).ip != nil"),
                     sourceHas(searchGates, "case \"obs.ipLink\": return WebLyricsLANLinks(WebLyricsServer.obs).ip != nil")],
                    [true, true, true, true], "搜索门(契约): 局域网链接那几行的门跟卡片里那几行同一判据")
        // 卡片里跟着条件走的行就这几处;多一处、少一处都要回来核上面的门。
        let webCard = source("Settings/WebLyricsSettingsCard.swift")
        expectEqual([sourceCount(sourceBody("struct LyricsWindowWebSettingsRows: View {", in: webCard), "if rows.showsRemoteAccess {"),
                     sourceCount(sourceBody("struct LyricsWindowWebSettingsRows: View {", in: webCard), "if settings.webLyricsAllowLAN {"),
                     sourceCount(sourceBody("struct OverlayObsSettingsRows: View {", in: webCard), "if rows.showsRemoteAccess {"),
                     sourceCount(sourceBody("private struct WebLyricsLANLinkRows: View {", in: webCard), "if let ip = links.ip {")],
                    [4, 1, 3, 1], "搜索门(守卫): 网页歌词、OBS 两组里跟着条件出现的行没有增减")
        expectEqual(gate(["歌词", "语言"], "翻译语言包", false: ["translation.machine"]), "无译文时自动翻译",
                    "搜索门: 语言包落到「无译文时自动翻译」")
        expectEqual([gate(["歌词", "语言"], "翻译来源", false: ["translation.machine"]),
                     gate(["歌词", "语言"], "Bergamot 翻译模型", false: ["translation.machine"])],
                    ["无译文时自动翻译", "无译文时自动翻译"], "搜索门: 翻译来源、Bergamot 模型落到「无译文时自动翻译」")
        expectEqual([gate(["歌词", "语言"], "翻译语言包", false: []), gate(["歌词", "语言"], "Bergamot 翻译模型", false: [])],
                    [nil, nil], "搜索门: 那一家关着也在「未启用的来源」里,照样能展开,不落到别的行")
        let menuBarColor = ["歌词显示", "菜单栏", "颜色"]
        expectEqual(gate(menuBarColor, "文字颜色", false: ["menuBar.colorRowsShown"]), "彩虹",
                    "搜索门: 彩虹且没开图标时菜单栏文字颜色落到「彩虹」")
        expectEqual(gate(overlay, "未唱颜色", false: ["overlay.notRainbow"]), "文字颜色",
                    "搜索门: 彩虹时悬浮歌词未唱颜色落到「文字颜色」")
        // 表里每一条:那一行和落点在目录里同一段都有登记(点亮得到),条件在 App 侧有对应分支(认不出的名字会被当真、门失效)。
        let search = source("Settings/SettingsSearch.swift")
        for rule in SettingsSearchCatalog.rowGates {
            let inSection = entries.filter { $0.pathKeys.starts(with: rule.path) }.map(\.titleKey)
            expectEqual(inSection.contains(rule.title) && inSection.contains(rule.gate), true,
                        "搜索门: \(rule.path.joined(separator: " › ")) 「\(rule.title)」→「\(rule.gate)」都在目录里")
            expectEqual(search.contains("case \"\(rule.condition)\":"), true, "搜索门: 条件 \(rule.condition) 在 App 侧有分支")
        }
        // 菜单栏几行的显隐写法跟条件同步(别的段各行的写法见 rowCondition 头注)。
        let stage = source("UI/MenuBarEditorStage.swift")
        expectEqual(sourceHas(stage, "if settings.menuBarLyricsPlacement == .screenCenter {\nMenuBarCenterScreenRow()")
                    && sourceHas(stage, "if !MenuBarPlacementRow.centerInUse(settings) {\nMenuBarWidthModeRow()")
                    && sourceHas(stage, "CardDivider()\nMenuBarAlignmentRow()")
                    && !stage.contains("if settings.menuBarLyricsWidthMode == .fixed")
                    && sourceHas(stage, "if settings.menuBarLyricsKaraoke || settings.menuBarLyricsIconPosition != .off {")
                    && sourceHas(stage, "if settings.menuBarLyricsContent == .lyrics {\nCardDivider()\nMenuBarSecondaryLineRow()")
                    && sourceHas(search, "case \"menuBar.showsLyrics\": return s.menuBarLyricsContent == .lyrics")
                    && sourceHas(search, "case \"menuBar.centerSelected\": return s.menuBarLyricsPlacement == .screenCenter")
                    && sourceHas(search, "case \"menuBar.centerIdle\": return !MenuBarPlacementRow.centerInUse(s)")
                    && sourceHas(search, "case \"menuBar.fillColorShown\": return s.menuBarLyricsKaraoke || s.menuBarLyricsIconPosition != .off")
                    && sourceHas(stage, "private var showsColorRows: Bool { !settings.menuBarLyricsRainbow || settings.menuBarLyricsIconPosition != .off }")
                    && sourceHas(search, "case \"menuBar.colorRowsShown\": return !s.menuBarLyricsRainbow || s.menuBarLyricsIconPosition != .off")
                    && sourceHas(search, "highlightedTitles = hit.highlightTitles.union(Self.gateTitles(for: hit.entry))"),
                    true, "搜索门: 菜单栏各行显隐条件与搜索喂的条件同步")
    }

    // 「歌词 › 语言」:译文、繁简、读音各一张卡,顶上不再挂跳去「歌词显示」的链接。
    let lyricsPage = source("SettingsView.swift")
    expectEqual(sourceHas(lyricsPage, "VStack(spacing: 14) {\ntranslationCard\nif showsChineseVariant { chineseVariantCard }\nreadingCard\n}")
                && !lyricsPage.contains("displayPlacementLink"),
                true, "歌词语言页: 译文 / 繁简 / 读音三张卡,没有顶上那颗链接")
    expectEqual(sourceHas(lyricsPage, "ChineseVariant.settingsCardShown(readsChinese: AppSettings.userReadsChinese, uiLanguage: L10n.current,"),
                true, "歌词语言页: 繁简卡按系统语言和界面语言判显隐")
    do {
        let catalogData = (try? Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Localization/Localizable.xcstrings"))) ?? Data()
        let catalog = ((try? JSONSerialization.jsonObject(with: catalogData)) as? [String: Any])?["strings"] as? [String: Any] ?? [:]
        func values(_ key: String) -> [String: String] {
            let units = (catalog[key] as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
            return units.compactMapValues { (($0 as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String }
        }
        let card = values("繁简"), row = values("繁简转换")
        expectEqual(card.count >= 15 && row.count >= 15, true, "歌词语言页: 读到了繁简卡标题和行名的各语言译文")
        expectEqual(row.keys.filter { row[$0]?.lowercased() == card[$0]?.lowercased() }.sorted(), [],
                    "歌词语言页: 繁简卡标题和「繁简转换」行名在各界面语言里不是同一个词")
    }
    let featureStore = source("Settings/FeatureSettingsStore.swift")
    expectEqual(sourceHas(featureStore, "let chineseUI = UILanguage.isChineseFamilyTag(L10n.current)")
                && sourceHas(featureStore, "return translationEngines.compactMap(\\.engine).filter(listed.contains)")
                && sourceHas(featureStore, "TranslationEngineList.disabled(listed: listedTranslationEngines, enabled: enabledTranslationEngines)"),
                true, "歌词语言页: 翻译来源的两截都按界面语言收起小牛")
    let searchSource = source("Settings/SettingsSearch.swift")
    expectEqual(sourceHas(searchSource, "let showsNiuTrans = FeatureSettingsStore.shared.listedTranslationEngines.contains(.niutrans)")
                && sourceHas(searchSource, "showsNiuTrans ? hit.secondary : hit.secondary.filter { $0 != SettingsSearchCatalog.niuTransKeyword }")
                && SettingsSearchCatalog.entries.contains { $0.titleKey == "翻译来源" && $0.keywords.contains(SettingsSearchCatalog.niuTransKeyword) }
                && SettingsSearchCatalog.entries.allSatisfy { $0.titleKey == "翻译来源" || !$0.keywords.contains { $0.contains("小牛") } },
                true, "设置搜索: 小牛翻译那一行收起时,「小牛翻译」这个关键词不把翻译来源卡搜出来")
    let appSettings = source("Settings/AppSettings.swift")
    expectEqual(sourceHas(appSettings, "UserLanguagePreference.readsChinese(appLanguageOverride: L10n.languageOverride,\npreferredLanguages: Locale.preferredLanguages)")
                && sourceHas(appSettings, "showTranslation = (defaults.object(forKey: Keys.showTranslation) as? Bool) ?? translationDefault")
                && sourceHas(appSettings, "overlayShowTranslation = (defaults.object(forKey: Keys.overlayShowTranslation) as? Bool) ?? translationDefault")
                && sourceHas(appSettings, "let translationDefault = Self.showTranslationDefault")
                && !appSettings.contains("?? Self.userReadsChinese"),
                true, "界面语言优先: 显示译文两份的默认值按界面语言优先算")
    expectEqual(sourceHas(appSettings, "Self.pinLegacyTranslationDefault(Keys.showTranslation, in: defaults, migrated: translationDefaultPinned,")
                && sourceHas(appSettings, "Self.pinLegacyTranslationDefault(Keys.overlayShowTranslation, in: defaults, migrated: translationDefaultPinned,")
                && sourceHas(appSettings, "migrated: migrated, legacy: userReadsChinese, current: current) else { return }")
                && (appSettings.range(of: "defaults.set(true, forKey: Keys.overlayContentTogglesMigrated)").map { a in
                    appSettings.range(of: "Self.pinLegacyTranslationDefault(Keys.overlayShowTranslation").map { a.lowerBound < $0.lowerBound } ?? false
                } ?? false),
                true, "界面语言优先: 老用户两份显示译文都补存旧默认值,悬浮歌词那份在照抄歌词窗口之后补")
    expectEqual(sourceHas(appSettings, "UserLanguagePreference.prefersSimplifiedChinese(appLanguageOverride: L10n.languageOverride,\npreferredLanguages: systemLanguages)")
                && sourceHas(appSettings, "private static let systemLanguages = Locale.preferredLanguages")
                && sourceHas(featureStore, "AppSettings.userReadsSimplifiedChinese ? displayOrderForSimplifiedChinese : displayOrderDefault")
                && [featureStore, source("Settings/ConfigStore.swift")].allSatisfy {
                    sourceHas($0, "LyricsSourceRegion.prefersChineseSources(\nappLanguageOverride: L10n.languageOverride, preferredLanguages: Locale.preferredLanguages)")
                },
                true, "界面语言优先: 播放器图标网格、歌词来源卡、推送平台下拉都把界面语言传进判断")
    expectEqual(sourceHas(featureStore, "case en, zh, zhHant = \"zh-hant\", ja, ko, es, fr, de, pt, it, ru, uk, ar, vi, th, hi, id, nl, pl, tr")
                && sourceHas(featureStore, "case .zhHant: return \"繁體中文\"") && sourceHas(featureStore, "case .uk: return \"Українська\"")
                && sourceHas(featureStore, "case .hi: return \"हिन्दी\""),
                true, "歌词语言页: 译文语言下拉有繁體中文、乌克兰语、印地语,各用本族语名")
    expectEqual(["zh-hant", "uk", "hi"].filter { code in
                    !(TelemetrySettingChoices.values.first { $0.setting == "lyricsTranslationLanguage" }?.values.contains(code) ?? false)
                }, [], "歌词语言页: 新加的三种译文语言在遥测取值名单里,不被当成陌生值丢掉")
}
