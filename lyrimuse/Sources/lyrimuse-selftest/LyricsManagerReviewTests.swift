import Foundation
import LyrimuseCore

private typealias Plan = LyricsBatchImportPlan
private typealias Notice = LyricsDeletionNotice

/// 引擎 plan-lyrics-import 交回来的样子,从 JSON 解:字段名对不上这里就红。
private func importItems(_ json: String) -> [LyricsBatchImportPlan.Item] {
    ((try? JSONDecoder().decode(LyricsBatchImportPlan.Plan.self, from: Data(#"{"items":[\#(json)]}"#.utf8)))?.items) ?? []
}

private func option(_ key: String, lyrics: Bool = false, plain: Bool = false, manual: Bool = false) -> String {
    #"{"key":"\#(key)","artist":"甲","title":"\#(key)","album":"","has_lyrics":\#(lyrics),"has_plain":\#(plain),"manual":\#(manual)}"#
}

private func song(_ id: Int, _ key: String?, lines: Int = 10, words: Bool = false, plainText: Bool = false, status: String = "matched",
                  options: [String]) -> String {
    #"{"id":\#(id),"files":["\#(id).lrc"],"lines":\#(lines),"has_word_timing":\#(words),"plain_text":\#(plainText),"status":"\#(status)","key":\#(key.map { "\"\($0)\"" } ?? "null"),"options":[\#(options.joined(separator: ","))]}"#
}

private func stray(_ id: Int, artist: String?, title: String, lines: Int = 10, words: Bool = false, plainText: Bool = false, store: Bool) -> String {
    #"{"id":\#(id),"files":["\#(id).lrc"],"lines":\#(lines),"has_word_timing":\#(words),"plain_text":\#(plainText),"artist":\#(artist.map { "\"\($0)\"" } ?? "null"),"title":"\#(title)","status":"unmatched","can_store":\#(store)}"#
}

/// App 里在 `Menu` 外面挂了 `.help` 的地方(文件名)。
private func menusWithOuterHelp() -> [String] {
    var hits: [String] = []
    for file in appCodeFiles where sourceBytes(file.text, contain: "Menu") {
        let text = Array(strippingCommentLines(file.text).utf8)
        let word = Array("Menu".utf8), help = Array(".help(".utf8), label = Array("label:".utf8)
        func skipSpace(_ i: Int) -> Int { var i = i; while i < text.count, text[i] == 32 || text[i] == 10 || text[i] == 9 { i += 1 }; return i }
        func isName(_ c: UInt8) -> Bool { c == 95 || c == 46 || (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) }
        func skipBalanced(_ start: Int) -> Int {
            var depth = 0, quoted = false, i = start
            while i < text.count {
                let c = text[i]
                if c == 34, text[i - 1] != 92 { quoted.toggle() }
                if !quoted {
                    if c == 40 || c == 123 { depth += 1 }
                    if c == 41 || c == 125 { depth -= 1; if depth == 0 { return i + 1 } }
                }
                i += 1
            }
            return i
        }
        func has(_ needle: [UInt8], at i: Int) -> Bool { i + needle.count <= text.count && text[i..<(i + needle.count)].elementsEqual(needle) }
        var i = 1
        while i < text.count {
            guard text[i] == 77, has(word, at: i), !isName(text[i - 1]) else { i += 1; continue }
            var j = skipSpace(i + word.count)
            guard j < text.count, text[j] == 123 || text[j] == 40 else { i += 1; continue }
            while j < text.count {
                let k = skipSpace(j)
                if k < text.count, text[k] == 123 || text[k] == 40 { j = skipBalanced(k) } else if has(label, at: k) { j = k + label.count } else { break }
            }
            // 接着的一串修饰符。
            while true {
                let k = skipSpace(j)
                guard k < text.count, text[k] == 46 else { break }
                if has(help, at: k) { hits.append(file.label) }
                var m = k + 1
                while m < text.count, isName(text[m]), text[m] != 46 { m += 1 }
                while true {
                    var n = m
                    while n < text.count, text[n] == 32 { n += 1 }
                    guard n < text.count, text[n] == 123 || text[n] == 40 else { break }
                    m = skipBalanced(n)
                }
                j = m
            }
            i += word.count
        }
    }
    return hits.sorted()
}

@MainActor
func runLyricsManagerReviewTests() {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) -> String { (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let manager = source("lyrimuse/LyricsManager/LyricsManagerView.swift")
    let store = source("lyrimuse/LyricsManager/EnrichCacheStore.swift")
    let sheet = source("lyrimuse/LyricsManager/LyricsBatchImport.swift")

    // MARK: 读不出来和真的没有记录(11 章决策 218)
    do {
        expectEqual([LyricsLibraryReadOutcome.resolve(exists: false, read: false, parses: false), .resolve(exists: true, read: false, parses: false),
                     .resolve(exists: true, read: true, parses: false), .resolve(exists: true, read: true, parses: true)],
                    [.absent, .unreadable, .damaged, .loaded], "记录文件: 不在、没权限读、内容坏了、读好了分得开")
        expectEqual([LyricsLibraryReadOutcome.absent, .unreadable, .damaged, .loaded].map(\.isFailure), [false, true, true, false],
                    "记录文件: 不在是空库,不算读失败")
        expectEqual([LyricsManagerEmptyState.resolve(unreadable: true, foundElsewhere: true, filtering: true),
                     .resolve(unreadable: false, foundElsewhere: true, filtering: true), .resolve(unreadable: false, foundElsewhere: false, filtering: true),
                     .resolve(unreadable: false, foundElsewhere: false, filtering: false)],
                    [.unreadable, .foundElsewhere, .filtered, .noRecords], "空列表: 读不出来排最前,真没有记录才说暂无")
        expectEqual(sourceHas(strippingCommentLines(sourceBody("private var storageMenuSections: some View", in: manager)),
                              "Label(L10n.t(\"清空全部缓存…\"), systemImage: \"trash\") } .disabled(store.unreadable != nil)"), true,
                    "读不出来(契约): 「清空全部缓存…」置灰")
        let state = sourceBody("private var unreadableActions: some View", in: manager)
        expectEqual(sourceHas(state, "Button(L10n.t(\"重新读取\"), action: refreshWithFeedback)") && state.contains("L10n.t(\"从自动备份恢复…\")")
                    && state.contains("requestRestore(snapshot)"), true, "读不出来(契约): 给「重新读取」和「从自动备份恢复…」")
        expectEqual(sourceHas(sourceBody("func restoreFromAutoSnapshot(", in: store), "if !isReleased || unreadable != nil { await reloadAfterEdit() }"), true,
                    "读不出来(契约): 恢复完重读一遍")
        expectEqual(sourceHas(store, "if summaries.isEmpty, !isLoading, !(onlyIfChanged && unreadable != nil) { isLoading = true }"), true,
                    "读不出来(契约): 轮询补读不把按钮换成「正在加载」")
        expectEqual(sourceHas(sourceBody("private func refreshPlaceholder()", in: manager), "guard !playback.title.isEmpty, store.unreadable == nil else {"), true,
                    "读不出来(契约): 不摆「正在搜索」的占位行")
        expectEqual(sourceHas(source("lyrimuse/Settings/LyricsLibraryStats.swift"), "} else if store.unreadable != nil {"), true,
                    "读不出来(契约): 设置页「歌词库」不说「尚未缓存任何歌词」")
    }

    // MARK: 导入文件夹:归段、计数、去重(11 章决策 219)
    do {
        let items = importItems([
            song(1, "a", options: [option("a", lyrics: true)]),
            song(2, "b", lines: 8, options: [option("b")]),
            song(3, nil, lines: 12, status: "ambiguous", options: [option("b"), option("c")]),
            song(4, "m", options: [option("m", lyrics: true, manual: true)]),
            stray(5, artist: "乙", title: "Song", lines: 10, store: true),
            stray(6, artist: "乙", title: "song", lines: 9, words: true, store: true),
            stray(7, artist: "丙", title: "另一首", store: true),
            stray(8, artist: "丙", title: "纯文本", plainText: true, store: false),
            stray(9, artist: nil, title: "无名", store: false),
        ].joined(separator: ","))
        expectEqual(items.count, 9, "导入预览: 引擎交回的清单解得开")
        func ids(_ s: Plan.Selection) -> [[Int]] {
            let r = s.importing(items)
            return [r.songs.map(\.id), r.stored.map(\.id), r.superseded.sorted()]
        }
        expectEqual(ids(.init(mode: .prefer)), [[1, 2], [6, 7], [5]], "导入计数: 同一首的两个文件只算带逐字的那份,写进歌曲的和存进导入库的分开")
        expectEqual(ids(.init(mode: .fill)), [[2], [6, 7], [5]], "导入计数: 「只补」不算已有歌词的")
        expectEqual(ids(.init(mode: .prefer, choices: [3: "b"])), [[1, 3], [6, 7], [2, 5]], "导入计数: 挑歌之后对到同一首的只留行数多的")
        expectEqual(ids(.init(mode: .prefer, excluded: [1], notStored: [6])), [[2], [5, 7], []], "导入计数: 取消勾选的不算,没被顶掉的那份补上")
        expectEqual(ids(.init(mode: .prefer, forced: [4])), [[1, 2, 4], [6, 7], [5]], "导入计数: 勾上手改过的才算")
        expectEqual(ids(.init(mode: .fill, forced: [4])), [[2], [6, 7], [5]], "导入计数: 「只补」时手改过、已有歌词的勾了引擎也不写,不算")
        let fill = Plan.Selection(mode: .fill), prefer = Plan.Selection(mode: .prefer)
        expectEqual([prefer.bucket(items[0]), fill.bucket(items[0]), prefer.bucket(items[2]), prefer.bucket(items[3]), fill.bucket(items[3])],
                    [.ready, .hasLyrics, .choose, .manual, .hasLyrics], "导入归段: 按导入方式分")
        expectEqual(items.map(Plan.storeRefusal), [nil, nil, nil, nil, nil, nil, nil, .plainText, .unknownArtist],
                    "不存入的原因: 纯文本认出了歌手说纯文本,认不出歌手才说歌手")
        let single = importItems(song(1, nil, status: "ambiguous", options: [option("a")])), several = [items[2]]
        expectEqual([Plan.asksToConfirm(single), Plan.asksToConfirm(several), Plan.asksToConfirm(single + several)], [true, false, true],
                    "请选择: 有只对得上一首的就不说「对应多首歌曲」")

        expectEqual(sourceHas(sheet, "Button(importButtonTitle(songs: importing.songs.count, stored: importing.stored.count))")
                    && sourceHas(sourceBody("private func runImport() async", in: sheet), "(importing.songs + importing.stored).compactMap")
                    && sourceBody("private func runImport() async", in: sheet).contains("storedCount = importing.stored.count"), true,
                    "导入计数(契约): 按钮、交给引擎的、结果页用同一份")
        expectEqual(sourceHas(sourceBody("private func planList(", in: sheet), "} header: { bucketHeader(b, items: items) }")
                    && !sourceBody("private func planList(", in: sheet).contains("footer:")
                    && sourceBody("private func bucketHeader(", in: sheet).contains("L10n.t(\"勾选的文件存入导入库，播放到对应歌曲时使用\")"), true,
                    "导入说明(契约): 勾着的会去哪写在段标题旁边")
        expectEqual(sourceHas(sourceBody("private func bucketTitle(", in: sheet),
                              "LyricsBatchImportPlan.asksToConfirm(items) ? L10n.t(\"请确认对应的歌曲 %@\") : L10n.t(\"对应多首歌曲，请选择 %@\")"), true,
                    "请选择(契约): 标题按能选几首换")
        expectEqual(sourceHas(sheet, "case .plainText: rowNote(L10n.t(\"纯文本歌词不存入导入库\"))"), true, "不存入的原因(契约): 纯文本照实写")
    }

    // MARK: 删除和清理的确认框(11 章决策 220)
    do {
        expectEqual([Notice.resolve(count: 1, manual: 0, backup: true), .resolve(count: 1, manual: 1, backup: false), .resolve(count: 1, manual: 1, backup: true),
                     .resolve(count: 3, manual: 2, backup: false), .resolve(count: 7, manual: 0, backup: true)],
                    [.init(manual: .none, promisesBackup: false), .init(manual: .thisOne(recoverable: false), promisesBackup: false),
                     .init(manual: .thisOne(recoverable: true), promisesBackup: true), .init(manual: .some(2), promisesBackup: false),
                     .init(manual: .none, promisesBackup: true)], "删除确认框: 单条手改过的要说,说了会备份的照着备份")
        let message = sourceBody("private var batchDeleteMessage: String", in: manager)
        expectEqual(sourceHas(message, "lines.append(recoverable ? L10n.t(\"此歌词经过人工修正，删除前会自动备份，可在「⋯」菜单中恢复\") : L10n.t(\"此歌词经过人工修正，删除后无法恢复\"))"), true,
                    "删除确认框(契约): 单条写明手改过")
        expectEqual(sourceHas(sourceBody("private var cleanupMessage: String", in: manager), "if cleanupTakesBackup { lines += [\"\", L10n.t(\"删除前会自动备份，可在「⋯」菜单中恢复\")] }")
                    && sourceHas(sourceBody("private var cleanupTakesBackup: Bool", in: manager), "store.deletionTakesSnapshot(count: pendingCleanupKeys.count)")
                    && sourceHas(sourceBody("private func performCleanup()", in: manager), "let promised = cleanupTakesBackup Task { await store.delete(keys: victims, snapshot: promised)"), true,
                    "清理确认框(契约): 会自动备份时写出来,清理时照着备份")
    }

    // MARK: 菜单项的说明(11 章决策 217)
    // `Menu` 外面挂 `.help`,里面每一项自己的说明都会丢。例外两处,各项都没有说明:排序菜单,和卡片上的来源小图标(`settingsIconMenu`)。
    expectEqual(menusWithOuterHelp().map { ($0 as NSString).lastPathComponent }, ["LyricsManagerView.swift", "SettingsDesignSystem.swift"],
                "菜单说明(契约): 「⋯」的说明传给 settingsGlassMenu(help:),不挂在 Menu 外面")
    expectEqual(sourceBody("private var sortMenu: some View", in: manager).contains(".settingsGlassMenuCapsule()\n        .help("), true,
                "菜单说明(契约): 例外的那一处是排序菜单")
    expectEqual(sourceBody("struct ListeningSourceMenu: View {", in: source("lyrimuse/UI/ListeningSourceBadge.swift")).contains(".help("), false,
                "菜单说明(契约): 来源小图标的菜单各项没有说明")
    expectEqual(appCodeOccurrences(of: ".settingsGlassMenu(help: L10n.t(\"更多\"))").count, 3, "菜单说明(契约): 歌词管理两处、搜索歌词一处「⋯」都有说明")
}
