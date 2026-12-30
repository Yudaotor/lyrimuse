import Foundation
@testable import LyrimuseCore

// 实时活动(系统灵动岛 / 菜单栏里的胶囊):长句分行与拆段(`LiveActivityText`)、交给系统的内容(`LiveActivityFrame`)、
// 发起 / 更新 / 结束的判断(`LiveActivityPlanner`)、给不给用(`LiveActivityGate`)、换句提前量(`LiveActivityLead`)。
// 由 main.swift 的注册表按组调用。

private typealias Text = LiveActivityText
private typealias Frame = LiveActivityFrame
private typealias Planner = LiveActivityPlanner
private typealias Store = LiveActivityCardOptionStore
private typealias Payload = LiveActivityPayload
private typealias Sides = LiveActivityPillSides
private final class StubImage {}
/// 某一刻卡片和胶囊各画什么字(去掉空白)。
private struct ShownCard { var card = "", sub = "", pill = ""; var state = LiveActivityState() }
/// 旧扩展读得到的那一项。
private struct EarlierState: Decodable { let line: String }

/// 照控制器一拍的次序走账本和规划器,记下发出去的歌和封面。
private struct ArtworkRig {
    var planner = LiveActivityPlanner(), ledger = LiveActivityArtworkLedger(), sent: [String] = [], wake: Date?
    mutating func refresh(_ track: String, _ image: StubImage?, at now: Date, playing: Bool = true, hidden: Bool = false) {
        var input = LiveActivityPlanner.Input(isPlaying: playing, isHidden: hidden, trackKey: track)
        if planner.needsContent(input) {
            if input.wantsArtwork || image == nil { _ = ledger.update(image: image, track: track) }
            let state = LiveActivityState(title: track, rows: [.init(text: track)], art: ledger.name(for: track))
            input.frame = LiveActivityFrame(state: state, staleAt: now.addingTimeInterval(600))
            input.artworkPending = ledger.isPending(for: track)
        }
        let step = planner.step(input, now: now)
        wake = step.wakeAt
        switch step.action {
        case .start(let frame), .replace(let frame):
            planner.noteStarted(frame, trackKey: track, now: now)
            sent.append(track + ":" + (frame.state.art ?? "音符"))
        case .update(let frame): sent.append(track + ":" + (frame.state.art ?? "音符"))
        case .none, .end: break
        }
    }
}

func runLiveActivityTests() {
    // 每个字符 10pt,一行 118 放得下 11 个字符,期望值可以手算。
    let measure: (String) -> CGFloat = { CGFloat($0.count) * 10 }
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    // ---- 分行:一行放得下不拆,两行取匀称,断在词界 ----
    do {
        expectEqual(Text.rows("short line", measure: measure), ["short line"], "实时活动分行: 一行放得下就一行")
        let two = Text.rows("hello darkness friend", measure: measure)
        expectEqual(two.count == 2 && two.joined(separator: " ") == "hello darkness friend", true,
                    "实时活动分行: 放不下分两行,断在空格上(\(two))")
        let chinese = Text.rows("故事的小黄花从出生那年就飘着", measure: measure)
        expectEqual(chinese.count == 2 && chinese.joined() == "故事的小黄花从出生那年就飘着"
                    && chinese.allSatisfy { measure($0) <= Text.rowWidth }, true, "实时活动分行: 中文两行都放得下(\(chinese))")
        let long = Text.rows("one two three four five six seven eight nine ten", measure: measure)
        expectEqual(long.count == 2 && measure(long[0]) <= Text.rowWidth, true,
                    "实时活动分行: 两行也放不下时第一行装满,剩下的给第二行截断(\(long))")
        expectEqual(Text.rows("supercalifragilisticexpialidocious", measure: measure),
                    ["supercalifragilisticexpialidocious"], "实时活动分行: 断不开的词不硬拆")
        expectEqual(Text.rows("   ", measure: measure), [], "实时活动分行: 只有空白没有行")
    }

    // ---- 固定拆长句:不跟「长句拆开」「短句合并」走;每段都分得进两行、至少 1.2 秒 ----
    do {
        let sung = "[1000,9000](1000,1000,0)one two (2000,1000,0)three four (3000,1000,0)five six (4000,1000,0)seven eight "
            + "(5000,1000,0)nine ten (6000,1000,0)eleven twelve (7000,3000,0)thirteen\n[10500,500](10500,500,0)yes\n[11000,2000](11000,2000,0)no\n"
        let engine = LyricsSyncEngine()
        engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: sung, lineBreaks: .off)
        engine.setLayoutBudget(Text.budget(key: "t", measure: measure), for: .liveActivity)
        var seen: [(String, Int)] = []
        for ms in stride(from: 1000, to: 10_000, by: 20) {
            let text = engine.surfaceTick(.liveActivity, atMs: ms).compactLine?.plainText ?? ""
            if seen.last?.0 != text { seen.append((text, ms)) }
        }
        expectEqual(seen.count >= 3, true, "实时活动断句: 「长句拆开」关着也拆(\(seen))")
        expectEqual(seen.map { $0.0.trimmingCharacters(in: .whitespaces) }.joined(separator: " "),
                    "one two three four five six seven eight nine ten eleven twelve thirteen", "实时活动断句: 不丢字")
        expectEqual(seen.allSatisfy { Text.rows($0.0, measure: measure).allSatisfy { measure($0) <= Text.rowWidth } }, true,
                    "实时活动断句: 每段都分得进两行")
        expectEqual(zip(seen, seen.dropFirst()).allSatisfy { $1.1 - $0.1 >= Text.minSegmentMs - 20 }, true,
                    "实时活动断句: 每段至少 1.2 秒(\(seen.map(\.1)))")
        expectEqual(engine.surfaceTick(.liveActivity, atMs: 10_600).compactLine?.plainText, "yes",
                    "实时活动断句: 短句不合并")
        expectEqual(engine.surfaceTick(.overlay, atMs: 5000).line?.plainText?.contains("one two three"), true,
                    "实时活动断句: 别的面不受影响")

        // 整句唱得太快,拆开每段显示不满 1.2 秒:不拆,交给截断。
        let fast = "[1000,1500](1000,500,0)one two three four (1500,500,0)five six seven eight (2000,500,0)nine ten eleven\n[2500,900](2500,900,0)next\n"
        let quick = LyricsSyncEngine()
        quick.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: fast, lineBreaks: .all)
        quick.setLayoutBudget(Text.budget(key: "t", measure: measure), for: .liveActivity)
        expectEqual(quick.surfaceTick(.liveActivity, atMs: 1200).compactLine?.plainText,
                    "one two three four five six seven eight nine ten eleven", "实时活动断句: 时间不够每段 1.2 秒就不拆")
        expectEqual(nextChangeViolations(engine, from: 0, through: 14_000, step: 20, trackEndMs: 14_000, limit: 3), [],
                    "实时活动断句: 报出来的下一次变化不会晚")
        let own = engine.nextChangeMs(afterRaw: 10_600, trackEndMs: 14_000, surfaces: [.liveActivity])
        expectEqual((own ?? .max) <= 11_000, true, "实时活动断句: 只问这一个面时下一次变化也报得出(\(String(describing: own)))")
    }

    // ---- 内容帧 ----
    let words = [SyncedLyricWord(text: "故事的", startMs: 10_000, durationMs: 600),
                 SyncedLyricWord(text: "小黄花", startMs: 10_600, durationMs: 900)]
    let wordLine = SyncedLyricLine(romanization: nil, translation: nil, mainText: nil, words: words, wordGroups: nil, side: nil)
    func source(_ content: TouchBarLyricsContent, running: Bool = true, lyricsMs: Int = 9_700, next: Int? = 1_800) -> Frame.Source {
        var s = Frame.Source()
        s.title = "晴天"; s.artist = "周杰伦"; s.content = content; s.adText = "广告"
        s.isRunning = running; s.lyricsMs = lyricsMs; s.positionMs = lyricsMs; s.durationMs = 200_000
        s.nextChangeInMs = next; s.art = "s.heic"
        return s
    }
    func near(_ a: Date?, _ b: Date) -> Bool { a.map { abs($0.timeIntervalSince(b)) < 0.002 } ?? false }
    do {
        let f = Frame.make(source(.lyric(wordLine)), now: t0, measure: measure)
        expectEqual(f?.state.rows.map(\.text), ["故事的小黄花"], "实时活动内容: 一句歌词")
        expectEqual(near(f?.state.rows.first?.start, at(0.3)) && near(f?.state.rows.first?.end, at(1.8)), true,
                    "实时活动内容: 提前发时变色仍按开唱、唱完的绝对时刻")
        expectEqual(near(f?.state.songStart, at(-9.7)), true, "实时活动内容: 进度条的开头时刻")
        expectEqual(near(f?.staleAt, at(1.8 + 30)), true, "实时活动内容: 过期 = 这一句结束后 30 秒")
        expectEqual(f?.state.line, "故事的小黄花", "实时活动内容: 卡片上是同一句")

        var doubled = source(.lyric(wordLine)); doubled.rate = 2
        expectEqual(near(Frame.make(doubled, now: t0, measure: measure)?.state.rows.first?.end, at(0.9)), true,
                    "实时活动内容: 倍速时变色按倍速折算")

        // 进度条按倍速折算:200 秒的歌放到 9.7 秒,两倍速时从 4.85 秒前走到 95.15 秒后;一倍速不带倍速这一项。
        let fast = Frame.make(doubled, now: t0, measure: measure)?.state
        expectEqual(near(fast?.progressInterval?.lowerBound, at(-4.85)) && near(fast?.progressInterval?.upperBound, at(95.15)) && fast?.rate == 2,
                    true, "实时活动内容: 倍速时进度条的起止按倍速折算,带上倍速(\(String(describing: fast?.progressInterval)))")
        expectEqual(near(f?.state.progressInterval?.upperBound, at(190.3)) && f?.state.rate == nil, true,
                    "实时活动内容: 一倍速时进度条走到曲终,不带倍速")
        var podcast = source(.track("某一期 — 某节目"), next: nil); podcast.rate = 1.5
        let episode = Frame.make(podcast, now: t0, measure: measure)
        expectEqual(near(episode?.state.progressInterval?.upperBound, at(190.3 / 1.5)) && episode?.state.rate == 1.5
                    && near(episode?.staleAt, at(190.3 / 1.5 + 30)), true, "实时活动内容: 没有歌词的播客倍速时进度条一样对")
        let stopped = Frame.make(doubled, now: t0, measure: measure)?.frozen(at: at(10)).state
        expectEqual([abs((stopped?.position ?? 0) - 29.7) < 0.01, stopped?.rate == nil, stopped?.progressInterval == nil], [true, true, true],
                    "实时活动内容: 倍速时停住,位置按倍速算,回到显示已放时间")
        expectEqual(f.flatMap { $0.change(to: Frame.make(doubled, now: t0, measure: measure)!) }, "rate", "实时活动去重: 换倍速要重发")

        // 从右往左的句子带方向,拆成两行也一样;别的不带。
        func rtl(_ text: String, words: [SyncedLyricWord]? = nil) -> [Bool?] {
            let line = SyncedLyricLine(romanization: nil, translation: nil, mainText: words == nil ? text : nil, words: words, wordGroups: nil, side: nil)
            return Frame.make(source(.lyric(line)), now: t0, measure: measure)?.state.rows.map(\.rtl) ?? []
        }
        expectEqual([rtl("حبيبي"), rtl("שלום"), rtl("Baby حبيبي يا نور"), rtl("故事"), rtl("Hello حب")],
                    [[true], [true], [true, true], [nil], [nil]], "实时活动内容: 阿拉伯文、希伯来文的行带从右往左,按整句里占多数的方向判")
        // 整句从左往右、拆出来的一行以阿拉伯文开头:那一行单独定住方向。
        let mixed = SyncedLyricLine(romanization: nil, translation: nil, mainText: "Habibi يا نور العين (oh yeah)", words: nil, wordGroups: nil, side: nil)
        let mixedRows = Frame.make(source(.lyric(mixed)), now: t0, measure: measure)?.state.rows ?? []
        expectEqual([mixedRows.count > 1, mixedRows.first?.rtl == nil, mixedRows.contains { $0.text.hasPrefix("ي") || $0.text.hasPrefix("ن") || $0.text.hasPrefix("ا") },
                     mixedRows.allSatisfy { LyricTextDirection.startsRightToLeft($0.text) == ($0.rtl == false) }], [true, true, true, true],
                    "实时活动内容: 从左往右的句子里以阿拉伯文开头的那一行标 false,别的行不带(\(mixedRows.map(\.text)))")
        expectEqual(rtl("العين oh yeah").first, .some(false), "实时活动内容: 以阿拉伯文开头、拉丁字母占多数的句子头一行标 false")
        let arabic = SyncedLyricLine(romanization: nil, translation: nil, mainText: nil,
                                     words: [SyncedLyricWord(text: "حبيبي", startMs: 10_000, durationMs: 1_000)], wordGroups: nil, side: nil)
        expectEqual(Frame.make(source(.lyric(arabic)), now: t0, measure: measure)?.frozen(at: at(1)).state.rows.first?.rtl, true,
                    "实时活动内容: 停住时方向还在")
        // 新旧两份程序互相读:旧内容没有这两项照样解,新内容里不用的不写出来。
        let old = #"{"title":"t","artist":"a","line":"","rows":[{"text":"x"}],"position":1,"duration":2}"#
        let decoded = try? JSONDecoder().decode(LiveActivityState.self, from: Data(old.utf8))
        let encoded = (try? JSONEncoder().encode(f!.state)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        expectEqual([decoded?.rate == nil, decoded?.rows.first?.rtl == nil, decoded?.title == "t", encoded.contains("rate"), encoded.contains("rtl")],
                    [true, true, true, false, false], "实时活动内容: 新加的两项可有可无")

        let paused = Frame.make(source(.lyric(wordLine), running: false, lyricsMs: 10_750), now: t0, measure: measure)
        expectEqual(paused?.state.rows.first?.start == nil && abs((paused?.state.rows.first?.progress ?? 0) - 0.5) < 0.01
                    && paused?.state.songStart == nil, true, "实时活动内容: 暂停时变色和进度停住")
        let frozen = f?.frozen(at: at(1.05))
        expectEqual(abs((frozen?.state.rows.first?.progress ?? 0) - 0.5) < 0.01 && frozen?.state.songStart == nil, true,
                    "实时活动内容: 停在发出时算好的那一刻")

        let plain = SyncedLyricLine(romanization: nil, translation: nil, mainText: "没有逐字时间", words: nil, wordGroups: nil, side: nil)
        let whole = Frame.make(source(.lyric(plain)), now: t0, measure: measure)?.state.rows.first
        expectEqual(whole?.start == nil && whole?.progress == nil && whole?.text == "没有逐字时间", true,
                    "实时活动内容: 没有逐字时间整句直接亮")

        let split = Frame.make(source(.lyric(SyncedLyricLine(
            romanization: nil, translation: nil, mainText: nil,
            words: [SyncedLyricWord(text: "故事的小黄花从出生那年就飘着", startMs: 10_000, durationMs: 1_400)],
            wordGroups: nil, side: nil))), now: t0, measure: measure)?.state.rows ?? []
        expectEqual(split.count == 2 && split[0].end == split[1].start && near(split[1].end, at(1.7)), true,
                    "实时活动内容: 一个词跨两行时按字数接着变亮")

        let track = Frame.make(source(.track("晴天 — 周杰伦"), next: nil), now: t0, measure: measure)
        expectEqual(track?.state.rows.map(\.text) == ["晴天", "周杰伦"] && track?.state.line == "", true,
                    "实时活动内容: 没歌词显示歌名和歌手两行")
        expectEqual(near(track?.staleAt, at(190.3 + 30)), true, "实时活动内容: 内容不会再变时到曲终后 30 秒才过期")
        expectEqual(Frame.make(source(.interlude), now: t0, measure: measure)?.state.rows, [.init(text: "•••")],
                    "实时活动内容: 前奏间奏是静止的点")
        let ad = Frame.make(source(.adBreak), now: t0, measure: measure)?.state
        expectEqual(ad?.title == "广告" && ad?.artist == "" && ad?.art == nil && ad?.duration == 0, true,
                    "实时活动内容: 广告不带上一首的封面和进度")
        expectEqual(Frame.make(source(.idle), now: t0, measure: measure), nil, "实时活动内容: 没曲目没有内容")

        // 系统对内容有 4 KB 上限,超了不报错地丢掉。
        var huge = source(.lyric(SyncedLyricLine(romanization: nil, translation: nil, mainText: String(repeating: "长", count: 3000),
                                                 words: nil, wordGroups: nil, side: nil)))
        huge.title = String(repeating: "名", count: 3000); huge.artist = String(repeating: "人", count: 3000)
        let bytes = Frame.make(huge, now: t0, measure: measure).flatMap { try? JSONEncoder().encode($0.state).count } ?? .max
        expectEqual(bytes < 3_500, true, "实时活动内容: 再长的歌名歌词也不超系统上限(\(bytes) 字节)")
    }

    // ---- 看不看得出差别 ----
    do {
        let a = Frame.make(source(.lyric(wordLine)), now: t0, measure: measure)!
        let later = Frame.make(source(.lyric(wordLine), lyricsMs: 10_750, next: 750), now: at(1), measure: measure)!
        expectEqual(a.change(to: later), nil, "实时活动去重: 锚点的小出入不重发")
        let seeked = Frame.make(source(.lyric(wordLine), lyricsMs: 10_700, next: 800), now: t0, measure: measure)!
        expectEqual(a.change(to: seeked), "songStart", "实时活动去重: 同一句里拖进度要重发")
        var retimed = source(.lyric(wordLine), lyricsMs: 10_700, next: 800)
        retimed.positionMs = source(.lyric(wordLine)).positionMs
        expectEqual(a.change(to: Frame.make(retimed, now: t0, measure: measure)!), "timing",
                    "实时活动去重: 只有逐字时刻变了也要重发")
        var offset = source(.lyric(wordLine)); offset.offsetMs = 100
        expectEqual(a.change(to: Frame.make(offset, now: t0, measure: measure)!), "offset", "实时活动去重: 换偏移要重发")
        var art = source(.lyric(wordLine)); art.art = "x.heic"
        expectEqual(a.change(to: Frame.make(art, now: t0, measure: measure)!), "artwork", "实时活动去重: 封面到了要重发")
    }

    // ---- 样式:出厂设置下交出去的内容一个字节不多 ----
    do {
        let plain = Frame.make(source(.lyric(wordLine)), now: t0, measure: measure)!.state
        expectEqual([plain.look == nil, plain.full == nil, plain.sub == nil, plain.pillSub == nil, plain.before == nil, plain.after == nil, plain.tint == nil],
                    Array(repeating: true, count: 7), "实时活动样式: 全照出厂设置时不带任何样式内容")
        expectEqual([plain.cardStyle == .classic, plain.pillStyle == .coverAndLyrics,
                     plain.drawnItems(isStale: false) == [.cover, .title, .lyric, .progress, .times]], [true, true, true], "实时活动样式: 不带样式就是默认那套")
        let old = #"{"title":"t","artist":"a","line":"l","rows":[{"text":"l"}],"position":1,"duration":200}"#
        expectEqual((try? JSONDecoder().decode(LiveActivityState.self, from: Data(old.utf8)))?.cardStyle, .classic, "实时活动样式: 读得懂没有样式的旧内容")
        let later = #"{"title":"t","artist":"a","line":"l","rows":[],"position":1,"duration":200,"look":{"card":"以后的样式","pill":"以后的胶囊"}}"#
        let unknown = try? JSONDecoder().decode(LiveActivityState.self, from: Data(later.utf8))
        expectEqual([unknown?.cardStyle == .classic, unknown?.pillStyle == .coverAndLyrics], [true, true], "实时活动样式: 不认识的样式按默认画")

        var tinted = source(.lyric(wordLine)); tinted.card = .focus; tinted.cardOptions = .factory(.focus); tinted.tint = [1, 2]
        expectEqual(Frame.make(tinted, now: t0, measure: measure)?.state.tint, [1, 2], "实时活动样式: 大字歌词带封面配色")
        tinted.cardOptions.items.remove(.tint)
        expectEqual(Frame.make(tinted, now: t0, measure: measure)?.state.tint, nil, "实时活动样式: 关掉封面配色就不带颜色")
    }

    // ---- 每套样式的内容开关:换样式再换回来还在,没改过不存 ----
    do {
        var store = Store()
        expectEqual(store.json, nil, "实时活动开关: 没改过不存")
        store[.list].items.remove(.cover); store[.focus].secondary = .off
        let read = Store(json: store.json)
        expectEqual([Telemetry.settingFingerprint(read) == Telemetry.settingFingerprint(store), Telemetry.settingFingerprint(Store()) == "",
                     Telemetry.settingFingerprint(store) == ""], [true, true, false], "实时活动选项: 遥测比得出改没改过,同样的内容写法相同")
        expectEqual([read == store, read[.list].items.contains(.cover), read[.focus].secondary == .off, read[.classic] == .factory(.classic)],
                    [true, false, true, true], "实时活动开关: 每套各记各的,存取一致(\(store.json ?? "nil"))")
        store.reset(.list)
        expectEqual([store[.list] == .factory(.list), store[.focus].secondary == .off], [true, true], "实时活动开关: 恢复默认只管那一套")
        store[.focus].secondary = LiveActivityCardOptions.factory(.focus).secondary
        expectEqual(store.json, nil, "实时活动开关: 改回出厂值就不存")
        expectEqual([Store(json: "不是 JSON") == Store(), Store(json: #"{"以后的样式":{"cover":false},"list":{"secondary":"nextLine"}}"#)[.list] == .factory(.list)],
                    [true, true], "实时活动开关: 读不懂的、这套没有的副行当作没改过")
        // 所有开关组合:卡片不会空,进度条关了就没有时间,歌词关了就没有副行。
        let wrong = (0..<128).filter { raw in
            [(true, true, false), (false, true, false), (true, false, false), (true, true, true)].contains { lyric, duration, stale in
                let d = LiveActivityCardItems(rawValue: raw).drawn(hasLyric: lyric, hasDuration: duration, isStale: stale)
                return d.isDisjoint(with: [.cover, .title, .lyric, .progress]) || d.contains(.times) && !d.contains(.progress)
                    || d.contains(.secondary) && !d.contains(.lyric) || stale && !d.isDisjoint(with: [.lyric, .progress])
            }
        }
        expectEqual(wrong, [], "实时活动开关: 任何组合都不画空卡片、不画没主的时间和副行")
        let last: LiveActivityCardItems = [.progress, .times, .secondary, .tint]
        expectEqual([last.isLastContent(.progress), last.isLastContent(.lyric), LiveActivityCardItems.factory(.list).isLastContent(.cover)],
                    [true, false, false], "实时活动开关: 只剩一项内容时那一项不让关")
        expectEqual(LiveActivityCardItems([.times, .tint]).nonEmpty, [.lyric, .times, .tint], "实时活动开关: 存的值里内容全关时留着歌词")
    }

    // ---- 歌词列表:选定行数后高度不变,行数对得上 ----
    do {
        for lines in LiveActivityCardMetrics.listLineChoices {
            for secondary in [false, true] {
                let layouts = [(1, 1), (1, 0), (2, 1), (2, 2)].filter { secondary || $0.1 <= 1 }.map {
                    LiveActivityCardMetrics.listLayout(lines: lines, lyricRows: $0.0, secondaryRows: secondary ? $0.1 : 0, showsSecondary: secondary,
                                                       before: 2, after: 8)
                }
                expectEqual(Set(layouts.map(\.height)).count == 1 || lines == 3, true, "实时活动列表: \(lines) 行换句时高度不变(\(layouts))")
                expectEqual(layouts[0].before + layouts[0].after + 1, lines, "实时活动列表: 当前句一行时正好 \(lines) 行")
                // 只有 3 行、歌词和副行又都折成两行时,整块正好放当前这一句。
                expectEqual(layouts.enumerated().allSatisfy { $1.after >= 1 || lines == 3 && $0 == 3 }, true,
                            "实时活动列表: 折行时至少还看得到下一句(\(layouts))")
            }
        }
        let last = LiveActivityCardMetrics.listLayout(lines: 5, lyricRows: 1, secondaryRows: 0, showsSecondary: false, before: 1, after: 0)
        expectEqual([last.before, last.after], [1, 0], "实时活动列表: 最后一句后面没有就空着")
    }

    // ---- 大小:任何输入编码后都不超过上限 ----
    do {
        let wide: (String) -> CGFloat = { CGFloat($0.count) * 12 }
        let cards: (String, LiveActivityCardFont) -> CGFloat = { CGFloat($0.count * $1.size) }
        let texts = ["short", String(repeating: "长歌词", count: 200), String(repeating: "👨\u{200D}👩\u{200D}👧\u{200D}👦🏳\u{FE0F}\u{200D}🌈", count: 120), String(repeating: "\"\\\u{1}/", count: 300),
                     String(repeating: "كلمات الأغنية ", count: 80), "e" + String(repeating: "\u{301}", count: 3000), String(repeating: "ไม่มีวันที่", count: 90)]
        var over: [String] = [], biggest = 0
        for (k, text) in texts.enumerated() {
            let sung = SyncedLyricLine(romanization: text, translation: text, mainText: nil, words: [.init(text: text, startMs: 9_000, durationMs: 4_000)], wordGroups: nil, side: nil)
            for card in LiveActivityCardStyle.allCases { for pill in LiveActivityPillStyle.allCases { for width in [0, LiveActivityPillMetrics.defaultTextWidth] {
                var s = source(.lyric(sung)); s.title = text; s.artist = text; s.card = card; s.pill = pill; s.cardLines = 7; s.pillWidth = width
                s.cardOptions = .init(items: [.cover, .title, .lyric, .progress, .times, .tint], secondary: .translation)
                s.pillSecondary = .translation; s.nextText = text; s.tint = [0xFFFFFF, 0xFFFFFF]; s.rate = 1.2345678
                s.cardText = .init(line: sung, before: [text, text], after: Array(repeating: text, count: 6))
                guard let f = Frame.make(s, now: t0, measure: wide, cardMeasure: cards) else { over.append("\(k) 没有内容"); continue }
                for state in [f.state, f.frozen(at: at(1)).state] {
                    let size = Payload.size(state)
                    biggest = max(biggest, size)
                    if size > 4_095 || state.line.isEmpty { over.append("\(k) \(card) \(pill) \(width) \(size)") }
                }
            } } }
        }
        expectEqual(over, [], "实时活动大小: 长句、译文、表情、转义字符、组合字符都不超 4095 字节,也不会把当前句截没(最大 \(biggest))")

        // 减的次序:后面的句子、前面的句子、副行、分好行的整句,最后才截字。
        func state(after: Int, before: Int, sub: Int, full: Int, line: Int) -> LiveActivityState {
            var s = LiveActivityState(title: "t", line: String(repeating: "l", count: line), rows: [.init(text: "r")])
            s.after = (0..<5).map { "\($0)" + String(repeating: "a", count: after) }
            s.before = (0..<2).map { "\($0)" + String(repeating: "b", count: before) }
            s.sub = String(repeating: "s", count: sub); s.pillSub = "p"; s.full = [.init(text: String(repeating: "f", count: full))]
            return s
        }
        let a = Payload.fitted(state(after: 1_000, before: 10, sub: 10, full: 10, line: 10))
        expectEqual([a.after?.map { String($0.prefix(1)) } ?? [], a.before?.map { String($0.prefix(1)) } ?? []], [["0", "1", "2"], ["0", "1"]],
                    "实时活动大小: 先减后面最远的几句")
        let b = Payload.fitted(state(after: 1_000, before: 1_000, sub: 1_500, full: 1_000, line: 10))
        expectEqual([b.after ?? [], b.before?.map { String($0.prefix(1)) } ?? [], [String(b.sub?.count ?? 0)]], [[], ["1"], ["1500"]],
                    "实时活动大小: 再减前面最远的几句,副行还在")
        let c = Payload.fitted(state(after: 10, before: 10, sub: 3_000, full: 1_500, line: 10))
        expectEqual([c.sub ?? "nil", c.pillSub ?? "nil", String(c.full?.first?.text.count ?? 0)], ["", "", "1500"], "实时活动大小: 然后去掉副行,留着空位")
        let d = Payload.fitted(state(after: 10, before: 10, sub: 10, full: 4_500, line: 300))
        expectEqual([d.full == nil, d.line.count == 300], [true, true], "实时活动大小: 再去掉分好行的整句,当前这句完整")
        let e = Payload.fitted(state(after: 10, before: 10, sub: 10, full: 10, line: 6_000))
        expectEqual(e.line.count, 256, "实时活动大小: 最后才截字")
        let small = state(after: 10, before: 10, sub: 10, full: 10, line: 10)
        expectEqual(Payload.fitted(small), small, "实时活动大小: 放得下时原样交出去")
    }

    // ---- 歌词列表跟着当前句走,更新次数不比默认多 ----
    do {
        let yrc = (0..<14).map { k -> String in
            let start = 1_000 + k * 3_000
            return "[\(start),2800](\(start),700,0)one two (\(start + 700),700,0)three four (\(start + 1400),700,0)five six (\(start + 2100),700,0)seven\(k)"
        }.joined(separator: "\n")
        func updates(_ card: LiveActivityCardStyle, _ pill: LiveActivityPillStyle) -> (count: Int, reasons: Set<String>, shown: [[String]]) {
            let engine = LyricsSyncEngine()
            engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc, lineBreaks: .off)
            engine.setLayoutBudget(Text.budget(key: "\(pill)", pill: pill, secondaryMeasure: measure, measure: measure), for: .liveActivity)
            var last: Frame?, count = 0, reasons = Set<String>(), shown: [[String]] = []
            for ms in stride(from: 0, through: 44_000, by: 100) {
                var s = source(.interlude, lyricsMs: ms, next: nil)
                s.card = card; s.cardOptions = .factory(card); s.pill = pill
                let tick = engine.surfaceTick(.liveActivity, atMs: ms, trackEndMs: 200_000)
                if let line = tick.compactLine { s.content = .lyric(line) }
                s.nextText = tick.compactNextText
                s.cardText = s.neededCardLines.map { engine.liveActivityCardLines(tick, before: $0.before, after: $0.after) }
                let f = Frame.make(s, now: at(Double(ms) / 1000), measure: measure, cardMeasure: { t, _ in measure(t) })!
                if let last, let why = last.change(to: f) { count += 1; reasons.insert(why) } else if last != nil { continue }
                last = f
                shown.append((f.state.before ?? []) + [f.state.full?.map(\.text).joined() ?? ""] + (f.state.after ?? []))
            }
            return (count, reasons, shown)
        }
        let base = updates(.classic, .coverAndLyrics), list = updates(.list, .coverAndLyrics), focus = updates(.focus, .coverAndLyrics)
        expectEqual([list.count, focus.count], [base.count, base.count], "实时活动更新: 换样式不多发更新(默认 \(base.count) 次)")
        expectEqual(updates(.classic, .wide).count <= base.count, true, "实时活动更新: 加宽放得下更长的一段,更新不会更多")
        let mid = list.shown.first { $0.contains { $0.hasSuffix("seven5") } && $0.dropFirst().first?.hasSuffix("seven4") == true }
        expectEqual(mid?.map { String($0.suffix(6)) }, ["seven3", "seven4", "seven5", "seven6", "seven7", "seven8"].prefix(mid?.count ?? 0).map { $0 },
                    "实时活动列表: 前一句、整句、后几句依次排,不漏不重(\(String(describing: mid)))")
    }

    // ---- 「歌词和副行」:译文一行放不下时跟着歌词的段一起拆,不被截断 ----
    do {
        let translation = "在天亮前安静的街上我还在寻找那句说不出口的话"
        let engine = LyricsSyncEngine()
        engine.load(lyrics: "[00:01.00]夜明け前の静かな街でまだ言えない言葉を\n[00:11.00]終わり", lyricsTr: "[00:01.00]\(translation)\n[00:11.00]结束",
                    lyricsRoma: "", lyricsYRC: "", lineBreaks: .off)
        let small: (String) -> CGFloat = { measure($0) * 0.8 }
        engine.setLayoutBudget(Text.budget(key: "s", pill: .lyricsAndSecondary, secondaryMeasure: small, measure: measure), for: .liveActivity)
        var shown: [String] = []
        for ms in stride(from: 1_000, to: 11_000, by: 100) {
            guard let part = engine.surfaceTick(.liveActivity, atMs: ms, trackEndMs: 60_000).compactLine?.translation, part != shown.last else { continue }
            shown.append(part)
        }
        expectEqual([shown.count > 1, shown.joined() == translation, shown.allSatisfy { small($0) <= Text.rowWidth }], [true, true, true],
                    "实时活动胶囊副行: 长译文按段拆开,每段都放得下(\(shown))")
    }

    // ---- 「歌词和副行」一段只有一行,更新次数压住不许涨回去 ----
    do {
        // 量宽按 12 号字的拉丁字母取。
        let measure: (String) -> CGFloat = { CGFloat($0.count) * 6.3 }
        // 长短句混着,每句按词均分时间。
        let texts = ["Stay with me", "Counting every window tonight", "The harbour lights are turning slowly home", "Oh, wait", "I keep the letters you never wanted to send",
                     "Under the bridge", "We were only passing through the rain", "Somewhere a radio is playing our song again", "Hold on", "Tell me when the morning comes around"]
        var clock = 1_000
        let yrc = (texts + texts).map { text -> String in
            let words = text.split(separator: " "), each = 620
            defer { clock += words.count * each + 400 }
            return "[\(clock),\(words.count * each)]" + words.enumerated().map { "(\(clock + $0 * each),\(each),0)\($1) " }.joined()
        }.joined(separator: "\n")
        let end = clock
        func run(_ budget: LineLayoutBudget) -> (count: Int, shortest: Int, fits: Bool) {
            let engine = LyricsSyncEngine()
            engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc, lineBreaks: .off)
            engine.setLayoutBudget(budget, for: .liveActivity)
            var shown: [(text: String, ms: Int)] = []
            for ms in stride(from: 0, to: end, by: 20) {
                let text = engine.surfaceTick(.liveActivity, atMs: ms, trackEndMs: end).compactLine?.plainText ?? ""
                if shown.last?.text != text { shown.append((text, ms)) }
            }
            let split = zip(shown, shown.dropFirst()).filter { pair in !texts.contains(pair.0.text.trimmingCharacters(in: .whitespaces)) && pair.0.text != "" }
            return (shown.count, split.map { $1.ms - $0.ms }.min() ?? 0,
                    split.allSatisfy { measure($0.0.text.trimmingCharacters(in: .whitespaces)) <= Text.singleRowWidth(Text.rowWidth) })
        }
        let base = run(Text.budget(key: "base", measure: measure))
        let single = run(Text.budget(key: "single", pill: .lyricsAndSecondary, secondaryMeasure: measure, measure: measure))
        let plain = run(LineLayoutBudget(key: "plain", maxWidth: Text.rowWidth, measure: measure))
        expectEqual([Double(single.count) <= Double(base.count) * 1.25, single.count < plain.count], [true, true],
                    "实时活动更新: 「歌词和副行」长句多的歌也只比默认多两成左右(默认 \(base.count) 次、它 \(single.count) 次、只按大字拆 \(plain.count) 次)")
        expectEqual([single.shortest >= Text.singleRowMinSegmentMs - 20, single.fits], [true, true],
                    "实时活动更新: 「歌词和副行」拆出来的每段至少 1.4 秒,小字放得下(\(single.shortest))")

        func small(_ text: String, _ pill: LiveActivityPillStyle) -> [Bool?] {
            var s = source(.lyric(SyncedLyricLine(romanization: nil, translation: nil, mainText: text, words: nil, wordGroups: nil, side: nil)))
            s.pill = pill
            return Frame.make(s, now: t0, measure: measure)?.state.rows.map(\.small) ?? []
        }
        let long = String(repeating: "a", count: Int(Text.rowWidth / measure("a")) + 1)
        expectEqual([small("ok", .lyricsAndSecondary), small(long, .lyricsAndSecondary), small(long, .coverAndLyrics)], [[nil], [true], [nil]],
                    "实时活动内容: 「歌词和副行」的主行放不下才换小字,别的样式不带")
    }

    // ---- 胶囊宽度 ----
    do {
        let styles = LiveActivityPillStyle.allCases, widest = LiveActivityPillMetrics.defaultTextWidth
        expectEqual(styles.map { [LiveActivityPillMetrics.clamped(0, style: $0), LiveActivityPillMetrics.clamped(90, style: $0), LiveActivityPillMetrics.clamped(999, style: $0)] },
                    [[66, 90, 118], [80, 90, 118], [66, 90, 118]], "实时活动胶囊宽度: 各样式的范围,最宽就是出厂的宽")
        expectEqual(styles.map { [LiveActivityPillMetrics.barWidth(LiveActivityPillMetrics.minTextWidth($0), style: $0), LiveActivityPillMetrics.barWidth(widest, style: $0)] },
                    [[100, 142], [112, 142], [142, 225]], "实时活动胶囊宽度: 界面上写的是菜单栏上占的宽")

        var store = LiveActivityPillWidthStore()
        expectEqual([store.json == nil, styles.allSatisfy { store[$0] == widest }], [true, true], "实时活动胶囊宽度: 没调过的不存,按出厂宽")
        store[.wide] = 90; store[.lyricsAndSecondary] = 10
        expectEqual([store.json ?? "", LiveActivityPillWidthStore(json: store.json).description], Array(repeating: #"{"lyricsAndSecondary":80,"wide":90}"#, count: 2),
                    "实时活动胶囊宽度: 每种样式各记各的,存了读回来一样,越界的夹回")
        store.reset(.init(style: .wide))
        expectEqual([store[.wide], store[.lyricsAndSecondary]], [widest, 80], "实时活动胶囊宽度: 恢复默认只管一种样式")
        store[.lyricsAndSecondary] = widest
        expectEqual(store.json, nil, "实时活动胶囊宽度: 拖回最宽等于没调过")
        expectEqual(["", "[]", "{", #"{"wide":"x"}"#, #"{"other":90}"#, #"{"wide":500}"#].map { LiveActivityPillWidthStore(json: $0).json }, Array(repeating: nil, count: 6),
                    "实时活动胶囊宽度: 坏数据、不认识的样式、过宽的都当没调过")

        func decoded(_ look: String) -> LiveActivityState? {
            try? JSONDecoder().decode(LiveActivityState.self, from: Data(#"{"title":"t","artist":"","line":"","rows":[],"position":0,"duration":0\#(look)}"#.utf8))
        }
        expectEqual([decoded("")?.pillTextWidth, decoded(#","look":{"pill":"wide"}"#)?.pillTextWidth, decoded(#","look":{"pill":"wide","pillWidth":9}"#)?.pillTextWidth,
                     decoded(#","look":{"pill":"lyricsAndSecondary","pillWidth":66}"#)?.pillTextWidth, decoded(#","look":{"pillWidth":4000}"#)?.pillTextWidth],
                    [widest, widest, 66, 80, widest], "实时活动胶囊宽度: 旧内容没有这一项按出厂宽,越界的夹回")
        expectEqual([LiveActivityState.Look(pillWidth: widest).isDefault, LiveActivityState.Look(pillWidth: 90).isDefault], [true, false],
                    "实时活动胶囊宽度: 出厂宽时内容里不带这一项")

        // 量宽照 12 号字的比例:汉字、谚文、假名 12,别的 6.6。
        let measure: (String) -> CGFloat = { $0.unicodeScalars.reduce(0) { $0 + ($1.value > 0x2E80 ? 12 : 6.6) } }
        let texts = ["任凭月光再皎洁照也照不透", "冥冥中给我轻轻感应这共振", "それとこれとは関係ない", "Reminded that God created something special", "understand", "你给了我一首 Love song",
                     "internationalization", "كلمات الأغنية التي لم تكتمل بعد", "夜", "The harbour lights are turning slowly home", "너와 함께 하고 싶은 일들을"]
        var clipped: [String] = [], looks = Set<Int>()
        for style in styles { for width in stride(from: LiveActivityPillMetrics.minTextWidth(style), through: widest, by: 2) {
            let budget = Text.budget(key: "w", pill: style, rowWidth: CGFloat(width), secondaryMeasure: measure, measure: measure)
            for text in texts {
                let head = Text.firstSegment(text, row: budget.main)
                var s = source(.lyric(SyncedLyricLine(romanization: nil, translation: nil, mainText: head, words: nil, wordGroups: nil, side: nil)))
                s.pill = style; s.pillWidth = width
                guard let state = Frame.make(s, now: t0, measure: measure)?.state else { clipped.append("没有内容"); continue }
                looks.insert(state.pillTextWidth - width)
                // 画的时候用的字号,跟 `LiveActivityPillViews.swift` 一样。
                let small = state.rows.first?.small == true
                let size = style == .wide ? (small || state.rows.count > 2 ? Text.wideSmallSize : 12)
                    : small || (style == .coverAndLyrics && state.rows.count > 1) ? Text.singleRowSmallSize : 12
                if width == widest, style != .lyricsAndSecondary, small { clipped.append("出厂宽度换了小字") }
                // 出厂宽度的「加宽」分成两行却只有小字放得下时照旧画大字,不在这里查。
                if width == widest, style == .wide { continue }
                for row in state.rows where measure(row.text) * CGFloat(size) / 12 > CGFloat(width) { clipped.append("\(style) \(width) \(row.text)") }
            }
        } }
        expectEqual(clipped, [], "实时活动胶囊宽度: 每种样式每个宽度,拆出来的每一行按画的字号都放得下")
        expectEqual(looks, [0], "实时活动胶囊宽度: 交给扩展的宽跟断句用的是同一个数")
        var two = source(.lyric(SyncedLyricLine(romanization: nil, translation: nil, mainText: "understand", words: [.init(text: "understand", startMs: 9_000, durationMs: 4_000)], wordGroups: nil, side: nil)))
        two.pillWidth = LiveActivityPillMetrics.minTextWidth(.coverAndLyrics)
        let running = Frame.make(two, now: t0, measure: { CGFloat($0.count) * 6.8 })
        expectEqual([running?.state.rows.map(\.small), running?.frozen(at: at(1)).state.rows.map(\.small)], [[true], [true]],
                    "实时活动胶囊宽度: 放不下的长词换小字,暂停时也还是小字")
        expectEqual(styles.map { [Text.segmentMs(1_200, pill: $0, rowWidth: Text.rowWidth), Text.segmentMs(1_200, pill: $0, rowWidth: CGFloat(LiveActivityPillMetrics.minTextWidth($0)))] },
                    Array(repeating: [1_200, 900], count: 3), "实时活动胶囊宽度: 越窄每段停得越短,出厂宽度不变")

        // 拖动:每 0.12 秒来一个新值,停住 0.4 秒才换。
        var settler = LiveActivityPillWidthSettler(), used: [Int] = []
        func tick(_ style: LiveActivityPillStyle, _ width: Int, _ t: Double) -> Date? {
            let due = settler.update(sides: .init(style: style), width: width, now: at(t))
            if used.last != settler.width { used.append(settler.width) }
            return due
        }
        _ = tick(.wide, 118, 0)
        for k in 1...10 { _ = tick(.wide, 118 - k * 2, Double(k) * 0.12) }
        expectEqual(used, [118], "实时活动胶囊宽度: 拖着的时候不换")
        let due = tick(.wide, 98, 1.3)
        expectEqual([due.map { abs($0.timeIntervalSince(at(1.6))) < 0.001 } ?? false, tick(.wide, 98, 1.61) == nil, used == [118, 98]], [true, true, true],
                    "实时活动胶囊宽度: 停住 0.4 秒换一次")
        _ = tick(.wide, 90, 2); _ = tick(.wide, 98, 2.1)
        expectEqual([tick(.coverAndLyrics, 80, 2.2) == nil, used == [118, 98, 80]], [true, true], "实时活动胶囊宽度: 拖回原处不发,换样式当场生效")
    }

    // ---- 胶囊调窄,卡片上的字不跟着变短 ----
    do {
        let measure: (String) -> CGFloat = { $0.unicodeScalars.reduce(0) { $0 + ($1.value > 0x2E80 ? 12 : 6.6) } }
        let cards: (String, LiveActivityCardFont) -> CGFloat = { measure($0) * CGFloat($1.size) / 12 * 1.05 }
        let sentences = ["任凭月光再皎洁照也照不透", "The harbour lights are turning slowly home tonight", "Hold on", "كلمات الأغنية التي لم تكتمل بعد في هذه الليلة",
                         "Somewhere a radio is playing our favourite song while every harbour light keeps turning slowly home and nobody counts the windows left open for the rain", "夜"]
        // 每句按词(没有空格的按字)均分 9.6 秒,每 10 秒一句。
        let yrc = sentences.enumerated().map { k, text -> String in
            let words = text.contains(" ") ? text.split(separator: " ").map { $0 + " " } : text.map(String.init), each = 9_600 / words.count
            return "[\((k + 1) * 10_000),9600]" + words.enumerated().map { "(\((k + 1) * 10_000 + $0 * each),\(each),0)\($1)" }.joined()
        }.joined(separator: "\n")
        func bare(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        /// 每 0.1 秒卡片和胶囊各画什么,以及一共发几次更新。
        func play(_ pill: LiveActivityPillStyle, _ width: Int, _ card: LiveActivityCardStyle, _ secondary: LyricSecondaryLine) -> (shown: [ShownCard], updates: Int) {
            let engine = LyricsSyncEngine()
            engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc, lineBreaks: .off)
            engine.setLayoutBudget(Text.budget(key: "\(pill)\(width)", pill: pill, rowWidth: CGFloat(width), secondaryMeasure: measure, measure: measure), for: .liveActivity)
            var shown: [ShownCard] = [], last: Frame?, updates = 0
            for ms in stride(from: 0, to: 70_000, by: 100) {
                let tick = engine.surfaceTick(.liveActivity, atMs: ms, trackEndMs: 80_000)
                var s = source(tick.compactLine.map { .lyric($0) } ?? .interlude, lyricsMs: ms, next: nil)
                s.card = card; s.cardOptions = .init(items: .factory(card), secondary: secondary); s.pill = pill; s.pillWidth = width
                s.nextText = tick.compactNextText
                s.cardText = s.neededCardLines.map { engine.liveActivityCardLines(tick, before: $0.before, after: $0.after) }
                let f = Frame.make(s, now: at(Double(ms) / 1000), measure: measure, cardMeasure: cards)!
                if last.map({ $0.change(to: f) != nil }) ?? true { updates += 1; last = f }
                shown.append(ShownCard(card: bare(f.state.full?.map(\.text).joined() ?? f.state.line), sub: bare(f.state.sub ?? ""), pill: bare(f.state.rows.map(\.text).joined()), state: f.state))
            }
            return (shown, updates)
        }
        var shorter: [String] = [], more: [String] = [], other: [String] = [], outside: [String] = [], next: [String] = []
        for pill in LiveActivityPillStyle.allCases { for card in LiveActivityCardStyle.allCases { for secondary in [LyricSecondaryLine.off, .nextLine] {
            let narrow = LiveActivityPillMetrics.minTextWidth(pill)
            let base = play(pill, LiveActivityPillMetrics.defaultTextWidth, card, secondary), now = play(pill, narrow, card, secondary)
            let pillOnly = zip(now.shown, now.shown.dropFirst()).filter { $0.pill != $1.pill }.count + 1
            if now.updates > pillOnly { more.append("\(pill) \(card) \(secondary) \(now.updates) > \(pillOnly)") }
            // 副行放下一句时是下一整句;句首句尾留一秒,避开换句提前的那一点。
            if card == .classic, secondary == .nextLine {
                for (k, b) in now.shown.enumerated() where (10...80).contains(k % 100) && (100..<600).contains(k) {
                    if !b.sub.contains(bare(sentences[k / 100])) { next.append("\(pill) \(k) \(b.sub)") }
                }
            }
            for (a, b) in zip(base.shown, now.shown) {
                // 长到卡片也排不下的那句按截给,两种宽度的截不一定对齐,只要求比胶囊里的多、含着胶囊那一段。
                let isLong = bare(sentences[4]).contains(b.pill)
                if !isLong, !b.card.contains(a.card) { shorter.append("\(pill) \(card) \(a.card) → \(b.card)") }
                if !isLong, a.card == bare(sentences[0]), b.card != a.card { other.append("\(pill) \(card) \(b.card)") }
                if !b.card.contains(b.pill) { outside.append("\(pill) \(card) \(b.pill) ∉ \(b.card)") }
            }
        } } }
        expectEqual(Array(shorter.prefix(5)), [], "实时活动卡片: 胶囊调到最窄,卡片上的字不比出厂宽度时少")
        expectEqual(Array(other.prefix(5)), [], "实时活动卡片: 出厂宽度没拆开的句子,调窄以后卡片上一个字不差")
        expectEqual(Array(outside.prefix(5)), [], "实时活动卡片: 卡片上的字总含着胶囊里正在显示的那一段")
        expectEqual(Array(next.prefix(5)), [], "实时活动卡片: 胶囊调窄后默认那套的副行放下一整句")
        expectEqual(more, [], "实时活动卡片: 改放整句不多发更新,只在胶囊换段时换")

        // 整句也排不下:从头起几段一截,每截都排得下,接起来是整句。
        let long = sentences[4].trimmingCharacters(in: .whitespaces), words = long.split(separator: " ").map(String.init)
        let parts = stride(from: 0, to: words.count, by: 3).map { words[$0..<min($0 + 3, words.count)].joined(separator: " ") }
        for card in LiveActivityCardStyle.allCases {
            let pieces = parts.indices.map { String(Array(long)[Text.cardPart(of: long, parts: parts, index: $0, style: card, measure: { cards($0, $1) * 1.4 })]) }
            var unique: [String] = []
            for piece in pieces where unique.last != piece { unique.append(piece) }
            expectEqual([unique.count > 1, unique.joined(separator: " ") == long, zip(pieces, parts).allSatisfy { $0.contains($1) }, unique.dropLast().allSatisfy { $0.count > parts[0].count * 2 },
                         unique.allSatisfy { Text.cardRanges(whole: $0, segment: "", style: card, measure: { cards($0, $1) * 1.4 }) != nil }],
                        Array(repeating: true, count: 5), "实时活动卡片: 整句排不下时几段接成一截,不漏字、排得下(\(card) \(unique.map(\.count)))")
        }
        expectEqual([Text.cardPart(of: " 夜 ", parts: [], index: 0, style: .classic, measure: cards), Text.cardPart(of: "夜雨", parts: ["夜", "雨"], index: 5, style: .classic, measure: { _, _ in 9_999 }),
                     Text.cardPart(of: "", parts: ["夜", "雨"], index: 1, style: .classic, measure: { _, _ in 9_999 })], [1..<2, 0..<2, 0..<0],
                    "实时活动卡片: 没有分段、段号越界、空句都不出错")

        // 出厂宽度照旧:卡片画胶囊那一段,不多要整句,内容里没有新的一项。
        let factory = play(.coverAndLyrics, LiveActivityPillMetrics.defaultTextWidth, .classic, .nextLine).shown
        var plain = source(.interlude); plain.pillWidth = LiveActivityPillMetrics.defaultTextWidth
        var thin = plain; thin.pillWidth = LiveActivityPillMetrics.defaultTextWidth - 1
        expectEqual([factory.allSatisfy { $0.card == $0.pill && $0.state.lineRtl == nil }, plain.neededCardLines == nil, thin.neededCardLines?.after == 1], [true, true, true],
                    "实时活动卡片: 出厂宽度时画的还是胶囊那一段")

        // 方向按整句判;跟胶囊那一段判出来的不一样时才带,旧内容没有这一项就跟胶囊第一行。
        func mixed(_ whole: String, _ part: String) -> LiveActivityState {
            func line(_ text: String) -> SyncedLyricLine { SyncedLyricLine(romanization: nil, translation: nil, mainText: text, words: nil, wordGroups: nil, side: nil) }
            var s = source(.lyric(line(part))); s.pillWidth = 66
            s.cardText = .init(line: line(whole), parts: [part, "x"], partIndex: 0)
            return Frame.make(s, now: t0, measure: { _ in 1 }, cardMeasure: { _, _ in 1 })!.state
        }
        let arabic = "في هذه الليلة الطويلة I wait", english = "I will wait for you until morning شمس"
        let states = [mixed(arabic, "I wait"), mixed(english, "شمس"), mixed(english, "I will wait"), mixed(arabic, "في هذه")]
        expectEqual(states.map(\.lineRtl), [true, false, nil, nil], "实时活动卡片: 整句跟胶囊那一段方向不同时才带方向")
        expectEqual(states.map(\.displayLine), ["\u{200F}" + arabic, "\u{200E}" + english, english, "\u{200F}" + arabic], "实时活动卡片: 整句按自己的方向画")
        let old = try? JSONDecoder().decode(LiveActivityState.self, from: Data(#"{"title":"t","artist":"a","line":"شمس","rows":[{"text":"شمس","rtl":true}],"position":1,"duration":2,"look":{"pillWidth":66}}"#.utf8))
        expectEqual([old?.lineRtl == nil, old?.displayLine == "\u{200F}شمس"], [true, true], "实时活动卡片: 旧内容没有这一项,照以前的画")
        // 旧扩展读新内容:不认识的那一项跳过,`line` 仍在原处。
        let earlier = try? JSONDecoder().decode(EarlierState.self, from: JSONEncoder().encode(states[0]))
        expectEqual(earlier?.line, arabic, "实时活动卡片: 旧扩展照样读得到整句")
    }

    // ---- 胶囊左右各放什么:组合、存取、宽度 ----
    do {
        let contents = LiveActivityPillContent.allCases
        let made = contents.flatMap { a in contents.compactMap { Sides(a, $0) } }
        expectEqual([made.count, made.filter { $0.contents == [.none, .none] }.count, Set(made.map(\.name)).count], [55, 0, 55],
                    "实时活动胶囊组合: 两侧重样、都不显示的造不出来,名字不重")
        expectEqual(made.allSatisfy { Sides(name: $0.name) == $0 }, true, "实时活动胶囊组合: 存下来的名字读得回来")
        expectEqual(LiveActivityPillStyle.allCases.map { Sides(style: $0).name }, LiveActivityPillStyle.allCases.map(\.rawValue),
                    "实时活动胶囊组合: 三种样式还用原来的名字")
        expectEqual(["", "-", "cover", "cover-cover", "none-none", "lyrics-lyricsAndSecondary", "cover-wave-none", "cover-x", "Cover-wave"].map { Sides(name: $0) == nil },
                    Array(repeating: true, count: 9), "实时活动胶囊组合: 坏名字都不认")
        expectEqual(LiveActivityPillPreset.allCases.map(\.sides.name), ["cover-wave", "coverAndLyrics", "wave-lyrics", "lyricsAndSecondary", "wide"], "实时活动胶囊组合: 几种预设")

        var bad: [String] = []
        for sides in made { for side in Sides.Side.allCases { for content in contents where sides.canChoose(content, on: side) {
            let next = sides.setting(side, to: content)
            if next[side] != content { bad.append("\(sides.name) \(side) \(content) → \(next.name)") }
        } } }
        expectEqual(Array(bad.prefix(5)), [], "实时活动胶囊组合: 能选的一选就是它,重样时换掉的是另一侧")
        let native = LiveActivityPillPreset.native.sides
        expectEqual([native.setting(.trailing, to: .cover).name, native.setting(.leading, to: .none).name, Sides(.cover, .none)!.canChoose(.none, on: .leading) ? "能" : "不能"],
                    ["wave-cover", "none-wave", "不能"], "实时活动胶囊组合: 选重了两侧对调,另一侧空着时不能再选不显示")
        expectEqual([native.hasText, Sides(.cover, .remaining)!.hasText, Sides(.wave, .titleAndArtist)!.hasText], [false, false, true], "实时活动胶囊组合: 有字才有宽度可调")

        let wave = LiveActivityPillPreset.waveAndLyrics.sides, title = Sides(.cover, .titleAndArtist)!
        var store = LiveActivityPillWidthStore(json: #"{"wide":90}"#)
        store[wave] = 80; store[title] = 100
        expectEqual([store[.wide], store[wave], store[title], store[.coverAndLyrics]], [90, 80, 100, 118], "实时活动胶囊组合: 宽度各记各的,原来存的照用")
        expectEqual(LiveActivityPillWidthStore(json: store.json), store, "实时活动胶囊组合: 宽度存了读回来一样")
        store[title] = LiveActivityPillMetrics.defaultTextWidth(title)
        expectEqual(LiveActivityPillWidthStore(json: #"{"cover-wave":90,"cover-cover":90,"cover-lyrics":90}"#).json, nil, "实时活动胶囊组合: 没有字的、不成立的、换了写法的宽度都不认")
        expectEqual(store.json, #"{"wave-lyrics":80,"wide":90}"#, "实时活动胶囊组合: 拖回默认宽等于没调过")
    }

    // ---- 自选组合交给扩展的内容 ----
    do {
        func made(_ sides: Sides, _ content: TouchBarLyricsContent? = nil, running: Bool = true, edit: (inout Frame.Source) -> Void = { _ in }) -> Frame {
            var s = source(content ?? .lyric(wordLine), running: running)
            s.pill = sides.textStyle; s.pillSides = sides.style == nil ? sides : nil
            s.pillWidth = LiveActivityPillMetrics.defaultTextWidth(sides)
            edit(&s)
            return Frame.make(s, now: t0, measure: measure)!
        }
        func json(_ state: LiveActivityState) -> Data {
            let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
            return (try? encoder.encode(state)) ?? Data()
        }
        var plain = source(.lyric(wordLine)); plain.waveTint = 0xFF0000; plain.waveLayers = 1
        expectEqual(json(Frame.make(plain, now: t0, measure: measure)!.state), json(Frame.make(source(.lyric(wordLine)), now: t0, measure: measure)!.state),
                    "实时活动胶囊组合: 三种样式交出去的内容里没有音浪,一个字节不多")

        let native = made(LiveActivityPillPreset.native.sides) { $0.waveTint = 0x30C0FF }
        let back = try? JSONDecoder().decode(LiveActivityState.self, from: json(native.state))
        expectEqual([back?.pillSides?.name, back?.wave?.tint.map(String.init), back?.wave.map { String($0.movingLayers) }], ["cover-wave", String(0x30C0FF), "3"],
                    "实时活动胶囊组合: 扩展读得到组合、音浪的颜色和层数")
        expectEqual([native.state.pillStyle == .coverAndLyrics, native.state.rows.isEmpty, (try? JSONDecoder().decode(EarlierState.self, from: json(native.state)))?.line == native.state.line],
                    [true, false, true], "实时活动胶囊组合: 旧扩展不认识组合,照样按封面和歌词画")
        let junk = #"{"title":"t","artist":"","line":"l","rows":[],"position":0,"duration":0,"look":{"pill":"cover-cover","pillWidth":-5}}"#
        let read = try? JSONDecoder().decode(LiveActivityState.self, from: Data(junk.utf8))
        expectEqual([read?.pillSides == nil, read?.pillStyle == .coverAndLyrics, read?.pillTextWidth == 66], [true, true, true], "实时活动胶囊组合: 坏组合按封面和歌词画")

        let wave = LiveActivityPillPreset.waveAndLyrics.sides
        expectEqual([made(wave).state.wave?.soft, made(wave, .interlude).state.wave?.soft], [nil, true], "实时活动音浪: 前奏、间奏跳得小")
        expectEqual([made(wave).change(to: made(wave) { $0.waveLayers = 1 }), made(wave).change(to: made(wave) { $0.waveTint = 1 })], ["wave", "wave"],
                    "实时活动音浪: 换层数、换颜色要重发")
        var soft = made(wave); soft.state.wave?.soft = true
        expectEqual(made(wave).change(to: soft), nil, "实时活动音浪: 只有强弱不同不多发")
        expectEqual([made(wave, running: false), made(wave).frozen(at: at(1)), made(wave) { $0.waveLayers = 0 }].map { $0.state.wave?.movingLayers }, [0, 0, 0],
                    "实时活动音浪: 暂停、冻住、减弱动态效果都不动")

        let clock = Sides(.cover, .remaining)!, elapsed = Sides(.cover, .elapsed)!
        expectEqual([made(wave).keepsMoving, made(clock).keepsMoving, made(clock, running: false).keepsMoving, made(clock) { $0.rate = 1.5 }.keepsMoving,
                     made(.init(style: .coverAndLyrics)).keepsMoving, made(Sides(.cover, .titleAndArtist)!).keepsMoving], [true, true, false, false, false, false],
                    "实时活动胶囊组合: 哪些内容会一直自己重画")
        let unknown = made(elapsed) { $0.durationMs = 0 }
        expectEqual([near(unknown.state.songStart, at(-9.7)), made(clock) { $0.durationMs = 0 }.state.songStart == nil], [true, true], "实时活动胶囊组合: 不知道曲长时已放时间照走,剩余时间没有")
        expectEqual(near(made(clock) { $0.rate = 2 }.state.songStart, at(-4.85)), true, "实时活动胶囊组合: 倍速时的起点")

        // 时间在倍速时写成倍数(`LiveActivityPillSlot.time`),两侧都是时间时只写一次。
        func drawn(_ sides: Sides, stale: Bool = false, running: Bool = true, rate: Double = 1, durationMs: Int? = nil) -> String? {
            made(sides, running: running) { $0.rate = rate; if let durationMs { $0.durationMs = durationMs } }.state.drawnPillSides(isStale: stale)?.name
        }
        let both = Sides(.elapsed, .remaining)!, swapped = Sides(.remaining, .elapsed)!
        expectEqual([1.25, 2, 0.5].flatMap { rate in [both, swapped].map { drawn($0, rate: rate) } },
                    Array(repeating: ["none-remaining", "none-elapsed"], count: 3).flatMap { $0 }, "实时活动胶囊倍速: 两侧都是时间时倍数只写在右边")
        expectEqual([drawn(both), drawn(swapped), drawn(both, running: false, rate: 1.25), drawn(both, stale: true, rate: 1.25), drawn(both, rate: 1.25, durationMs: 0)],
                    [both.name, swapped.name, both.name, both.name, both.name], "实时活动胶囊倍速: 一倍速、暂停、过期、不知道曲长时两侧照画")
        let others = LiveActivityPillContent.allCases.flatMap { a in LiveActivityPillContent.allCases.compactMap { Sides(a, $0) } }.filter { $0 != both && $0 != swapped }
        expectEqual(others.filter { drawn($0, rate: 1.25) != ($0.style == nil ? $0.name : nil) }.map(\.name), [], "实时活动胶囊倍速: 别的组合、三种样式不变,单侧时间照旧写倍数")

        var over: [String] = []
        let huge = String(repeating: "长歌词", count: 200)
        let sung = SyncedLyricLine(romanization: huge, translation: huge, mainText: nil, words: [.init(text: huge, startMs: 9_000, durationMs: 4_000)], wordGroups: nil, side: nil)
        for a in LiveActivityPillContent.allCases { for b in LiveActivityPillContent.allCases {
            guard let sides = Sides(a, b) else { continue }
            let f = made(sides, .lyric(sung)) {
                $0.title = huge; $0.artist = huge; $0.pillSecondary = .translation; $0.waveTint = 0xFFFFFF; $0.waveLayers = 1; $0.tint = [0xFFFFFF, 0xFFFFFF]
                $0.card = .list; $0.cardOptions = .init(items: [.cover, .title, .lyric, .progress, .times, .tint], secondary: .translation)
                $0.cardText = .init(line: sung, before: [huge, huge], after: Array(repeating: huge, count: 6))
            }
            if Payload.size(f.state) > 4_095 || f.state.pillSides != (sides.style == nil ? sides : nil) { over.append(sides.name) }
        } }
        expectEqual(over, [], "实时活动胶囊组合: 每种组合都不超 4095 字节,组合和音浪不会被减掉")
    }

    // ---- 看不见时,会自己一直重画的内容补一次静止的 ----
    do {
        func frame(_ sides: LiveActivityPillSides, _ now: Date) -> Frame {
            var s = source(.lyric(wordLine)); s.pill = sides.textStyle; s.pillSides = sides.style == nil ? sides : nil
            s.pillWidth = LiveActivityPillMetrics.defaultTextWidth(sides)
            return Frame.make(s, now: now, measure: measure)!
        }
        /// 发起以后锁屏、过一阵解锁,各发了什么。
        func run(_ sides: LiveActivityPillSides, hiddenAt: Double, covered: Bool = false) -> [String] {
            var p = Planner(), sent: [String] = []
            func step(_ t: Double, hidden: Bool) {
                var input = Planner.Input(isPlaying: true, isHidden: hidden && !covered, isCovered: hidden && covered, trackKey: "a")
                if p.needsContent(input) { input.frame = frame(sides, at(t)) }
                switch p.step(input, now: at(t)).action {
                case .start(let f), .replace(let f): p.noteStarted(f, trackKey: "a", now: at(t)); sent.append("start")
                case .update(let f): sent.append("\(Int(t * 10)):\(f.keepsMoving ? "动" : "静")")
                case .none: break
                case .end: sent.append("end")
                }
            }
            step(0, hidden: false)
            for t in [hiddenAt, hiddenAt + 0.6, hiddenAt + 5, hiddenAt + 30] { step(t, hidden: true) }
            step(hiddenAt + 60, hidden: false)
            return sent
        }
        let native = LiveActivityPillPreset.native.sides
        expectEqual([run(native, hiddenAt: 10), run(native, hiddenAt: 0.1), run(native, hiddenAt: 10, covered: true), run(.init(.cover, .elapsed)!, hiddenAt: 10)],
                    [["start", "100:静", "700:动"], ["start", "7:静", "601:动"], ["start", "100:静", "700:动"], ["start", "100:静", "700:动"]],
                    "实时活动音浪: 锁屏、全屏盖住时只补发一次静止的,看得见了再动起来")
        expectEqual(run(.init(style: .coverAndLyrics), hiddenAt: 10).contains { $0.hasPrefix("100") }, false, "实时活动音浪: 原来三种样式锁屏时照旧一次不发")
    }

    // ---- 封面配色 ----
    do {
        func colors(_ rgb: [UInt8]) -> [Int]? {
            let pixels = [UInt8]((0..<64).flatMap { _ in rgb + [255] })
            return pixels.withUnsafeBytes { LiveActivityTint.colors(pixels: $0, width: 8, height: 8, bytesPerRow: 32) }
        }
        let bright = [[255, 255, 255], [255, 240, 0], [0, 255, 0], [250, 120, 200], [0, 0, 0], [90, 160, 255]] as [[UInt8]]
        let low: [[UInt8]] = bright.filter { rgb in
            (colors(rgb) ?? [0xFFFFFF]).contains { c in
                LiveActivityTint.contrastWithWhite([c >> 16, c >> 8 & 0xFF, c & 0xFF].map { Double($0) / 255 }) < 6.8
            }
        }
        expectEqual(low, [[UInt8]](), "实时活动配色: 再亮的封面压暗后白字都看得清")
        let gray = colors([128, 128, 128])?.first ?? 0
        expectEqual(gray >> 16 == gray & 0xFF, true, "实时活动配色: 灰封面不染上颜色")
        expectEqual([UInt8](repeating: 0, count: 8).withUnsafeBytes { LiveActivityTint.colors(pixels: $0, width: 8, height: 8, bytesPerRow: 32) } == nil, true,
                    "实时活动配色: 像素数对不上不读越界")
    }

    // ---- 发起 / 更新 / 结束 ----
    func frame(_ text: String, stale: TimeInterval = 60) -> Frame {
        Frame(state: LiveActivityState(title: text, rows: [.init(text: text)]), staleAt: at(stale))
    }
    func input(_ text: String?, playing: Bool = true, wanted: Bool = true, allowed: Bool = true, hidden: Bool = false,
               covered: Bool = false, track: String = "A", next: TimeInterval? = nil) -> Planner.Input {
        .init(wanted: wanted, allowed: allowed, isPlaying: playing, isHidden: hidden, isCovered: covered,
              trackKey: track, frame: text.map { frame($0) }, nextChangeAt: next.map(at))
    }
    func started(_ text: String = "一") -> Planner {
        var p = Planner()
        _ = p.step(input(text), now: t0)
        p.noteStarted(frame(text), trackKey: "A", now: t0)
        return p
    }
    do {
        var p = Planner()
        var r = p.step(input("一", playing: false), now: t0)
        expectEqual(r.action == .none && r.wakeAt == nil, true, "实时活动判断: 没在放时不发、不计时")
        r = p.step(input("一", wanted: false), now: t0)
        expectEqual(r.action == .none && r.wakeAt == nil, true, "实时活动判断: 开关关着不发、不计时")
        r = p.step(input("一", allowed: false), now: t0)
        expectEqual(r.action == .none && r.wakeAt == nil, true, "实时活动判断: 系统设置里关了不发、不计时")
        r = p.step(input("一", hidden: true), now: t0)
        expectEqual(r.action, .none, "实时活动判断: 锁屏时不发起")
        r = p.step(input("一", next: 3), now: t0)
        expectEqual(r.action == .start(frame("一")) && r.wakeAt == at(3), true, "实时活动判断: 开始放歌就发起")
    }
    do {
        var p = started()
        expectEqual(p.step(input("一", next: 3), now: at(1)).action, .none, "实时活动判断: 内容没变不发")
        expectEqual(p.step(input("二", next: 6), now: at(3)).action, .update(frame("二")), "实时活动判断: 换句发一次")
        let soon = p.step(input("三", next: 6), now: at(3.2))
        expectEqual(soon.action == .none && soon.wakeAt == at(3.5), true, "实时活动判断: 两次更新至少隔 0.5 秒,到点补发")
        expectEqual(p.step(input("三", next: 6), now: at(3.5)).action, .update(frame("三")), "实时活动判断: 到点补发")
        expectEqual(p.step(input("新歌", track: "B"), now: at(5)).action, .update(frame("新歌")), "实时活动判断: 切歌还是同一条")
    }
    do {
        var p = started()
        var r = p.step(input("停住", playing: false), now: at(10))
        expectEqual(r.action == .update(frame("停住")) && r.wakeAt == at(40), true, "实时活动判断: 暂停立刻更新成静止,30 秒后再看")
        r = p.step(input("停住", playing: false), now: at(39))
        expectEqual(r.action, .none, "实时活动判断: 停着期间不更新")
        r = p.step(input("停住", playing: false), now: at(40))
        expectEqual(r.action == .end && r.wakeAt == nil && !p.isActive, true, "实时活动判断: 停满 30 秒结束,之后不计时")
        expectEqual(p.step(input("停住", playing: false), now: at(50)).action, .none, "实时活动判断: 结束后不重复结束")
        expectEqual(p.step(input("接着唱"), now: at(60)).action, .start(frame("接着唱")), "实时活动判断: 恢复播放再发起")
    }
    do {
        var p = started()
        let r = p.step(input(nil), now: at(5))
        expectEqual(r.wakeAt == at(35), true, "实时活动判断: 没有曲目按停止算")
        expectEqual(p.step(input(nil), now: at(35)).action, .end, "实时活动判断: 没有曲目 30 秒后结束")
    }
    do {
        var p = started()
        var r = p.step(input("二", hidden: true, next: 3), now: at(3))
        expectEqual(r.action == .none && r.wakeAt == at(603), true, "实时活动判断: 锁屏时不更新,只等 10 分钟")
        r = p.step(input("三", hidden: true, next: 6), now: at(100))
        expectEqual(r.action == .none && r.wakeAt == at(603), true, "实时活动判断: 锁屏期间换句也不更新")
        r = p.step(input("四", next: 203), now: at(200))
        expectEqual(r.action, .update(frame("四")), "实时活动判断: 看得见了补一次")
        _ = p.step(input("四", hidden: true), now: at(300))
        expectEqual(p.step(input("四", hidden: true), now: at(900)).action, .end, "实时活动判断: 看不见满 10 分钟结束")
        expectEqual(p.step(input("五"), now: at(1000)).action, .start(frame("五")), "实时活动判断: 再看得见重新发起")
    }
    do {
        var p = started()
        let r = p.step(input("二", covered: true, next: 3), now: at(3))
        expectEqual(r.action == .none && r.wakeAt == nil, true, "实时活动判断: 每块屏都在全屏 App 里不更新、不计时")
        expectEqual(p.step(input("三", next: 9), now: at(6)).action, .update(frame("三")), "实时活动判断: 退出全屏补一次")
        _ = p.step(input("三", playing: false, covered: true), now: at(10))
        expectEqual(p.step(input("三", playing: false, covered: true), now: at(40)).action, .end,
                    "实时活动判断: 全屏里暂停满 30 秒照样结束")
    }
    do {
        var p = started()
        expectEqual(p.step(input("二", allowed: false), now: at(3)).action, .end, "实时活动判断: 系统设置里关掉就结束")
        expectEqual(p.step(input("二", allowed: false), now: at(4)).action, .none, "实时活动判断: 关着不重试")
        var q = started()
        expectEqual(q.step(input("二", wanted: false), now: at(3)).action, .end, "实时活动判断: 关开关就结束")
    }
    do {
        var p = started()
        p.noteEndedOutside(now: at(5))
        expectEqual(p.halt, .dismissed, "实时活动判断: 别处结束的算用户手动关")
        expectEqual(p.step(input("二", track: "B"), now: at(6)).action, .none, "实时活动判断: 手动关掉后切歌也不发")
        p.resume()
        expectEqual(p.step(input("二", track: "B"), now: at(7)).action, .start(frame("二")), "实时活动判断: 「重新显示」恢复")
        p.noteStarted(frame("二"), trackKey: "B", now: at(7))
        p.noteEndedOutside(now: at(8))
        _ = p.step(input("二", wanted: false), now: at(9))
        expectEqual(p.halt == nil && p.step(input("二"), now: at(10)).action == .start(frame("二")), true,
                    "实时活动判断: 重开开关恢复")
        var old = started()
        old.noteEndedOutside(now: at(8 * 3600))
        expectEqual(old.halt == nil && !old.isActive, true, "实时活动判断: 到系统时限结束的不算手动关")
    }
    do {
        var p = Planner()
        _ = p.step(input("一"), now: t0)
        p.noteStartFailed(trackKey: "A")
        expectEqual(p.step(input("二"), now: at(3)).action, .none, "实时活动判断: 发起失败同一首不重试")
        for (n, track) in ["B", "C"].enumerated() {
            expectEqual(p.step(input("一", track: track), now: at(10)).action, .start(frame("一")), "实时活动判断: 失败后下一首再试 \(n)")
            p.noteStartFailed(trackKey: track)
        }
        expectEqual(p.halt == .failing && p.step(input("一", track: "D"), now: at(20)).action == .none, true,
                    "实时活动判断: 连着失败 3 次就停")
    }
    do {
        let hour: TimeInterval = 3600
        var p = started()
        expectEqual(p.step(input("二"), now: at(7 * hour + 5)).action, .update(frame("二")), "实时活动判断: 满 7 小时没切歌先照常")
        expectEqual(p.step(input("三", track: "B"), now: at(7 * hour + 9)).action, .replace(frame("三")),
                    "实时活动判断: 满 7 小时在切歌时换新的")
        var q = started()
        let r = q.step(input("二"), now: at(7 * hour))
        expectEqual(r.wakeAt, at(7 * hour + 50 * 60), "实时活动判断: 单曲循环等到 7 小时 50 分")
        expectEqual(q.step(input("二"), now: at(7 * hour + 50 * 60)).action, .replace(frame("二")), "实时活动判断: 7 小时 50 分直接换")
    }
    do {
        var p = Planner()
        p.noteAdopted(startedAt: t0)
        expectEqual(p.step(input("一"), now: at(1)).action, .update(frame("一")), "实时活动判断: 接管上次留下的一条,马上换成现在的内容")
        var q = Planner()
        q.noteAdopted(startedAt: t0)
        _ = q.step(input(nil), now: at(1))
        expectEqual(q.step(input(nil), now: at(31)).action, .end, "实时活动判断: 接管后没在放歌 30 秒就结束")
    }

    // ---- 停着的时候不备内容;什么时候盯无边框全屏 ----
    do {
        func needs(_ p: Planner, _ i: Planner.Input) -> Bool { p.needsContent(i) }
        func watches(_ p: Planner, _ i: Planner.Input) -> Bool { p.watchesFullScreen(i) }
        let idle = Planner(), on = started()
        var dismissed = started(); dismissed.noteEndedOutside(now: at(5))
        var failed = Planner(); failed.noteStartFailed(trackKey: "A")
        var failing = failed; failing.noteStartFailed(trackKey: "B"); failing.noteStartFailed(trackKey: "C")
        var resumed = dismissed; resumed.resume()
        expectEqual([needs(idle, input(nil)), needs(idle, input(nil, playing: false)), needs(idle, input(nil, hidden: true)),
                     needs(idle, input(nil, covered: true)), needs(idle, input(nil, allowed: false))],
                    [true, false, false, false, false], "实时活动备内容: 没在显示时只有马上要发才备")
        expectEqual([needs(on, input(nil)), needs(on, input(nil, playing: false)), needs(on, input(nil, hidden: true)),
                     needs(on, input(nil, covered: true)), needs(on, input(nil, wanted: false))],
                    [true, true, true, true, false], "实时活动备内容: 在显示时一直备,暂停、锁屏、全屏也要靠它判")
        expectEqual([needs(dismissed, input(nil)), needs(dismissed, input(nil, track: "B")), needs(failing, input(nil, track: "D")),
                     needs(failed, input(nil)), needs(failed, input(nil, track: "B")), needs(resumed, input(nil))],
                    [false, false, false, false, true, true],
                    "实时活动备内容: 手动关掉、连着失败后不备;失败一次的下一首照备,「重新显示」后照备")
        // 停着时交空内容,恢复后照样发起。
        _ = dismissed.step(input(nil), now: at(6))
        _ = dismissed.step(input(nil), now: at(100))
        dismissed.resume()
        expectEqual(dismissed.step(input("二"), now: at(101)).action, .start(frame("二")), "实时活动备内容: 停着交过空内容不影响重新显示")
        _ = failed.step(input(nil), now: at(1))
        expectEqual(failed.step(input("二", track: "B"), now: at(60)).action, .start(frame("二")), "实时活动备内容: 换歌解除照常")

        expectEqual([watches(on, input("一")), watches(on, input("一", covered: true)), watches(on, input("一", playing: false)),
                     watches(on, input("一", hidden: true)), watches(on, input("一", wanted: false)), watches(on, input("一", allowed: false))],
                    [true, true, true, false, false, false], "实时活动补查全屏: 在显示、看得见才登记,锁屏、关开关注销")
        expectEqual([watches(idle, input("一")), watches(idle, input("一", playing: false)), watches(idle, input("一", playing: false, covered: true)),
                     watches(idle, input("一", covered: true)), watches(dismissed, input("一", hidden: true, covered: true))],
                    [false, false, false, true, false], "实时活动补查全屏: 没在显示不登记,只因为被全屏盖着才没发的登记着等它退出")
        var ended = started()
        _ = ended.step(input(nil), now: at(5))
        _ = ended.step(input(nil), now: at(35))
        expectEqual(watches(ended, input(nil, playing: false)), false, "实时活动补查全屏: 停满 30 秒结束后注销")
    }

    // ---- 封面小图 ----
    do {
        var ledger = LiveActivityArtworkLedger()
        let first = StubImage(), second = StubImage()
        expectEqual([ledger.update(image: first, track: "A"), ledger.update(image: first, track: "A")], [true, false], "实时活动封面: 同一张图只编一次")
        expectEqual([ledger.finish(first, name: "1"), ledger.name(for: "A") == "1"], [true, true], "实时活动封面: 编好就给")
        // 换歌那一拍还是旧图,随后这首没有封面。
        expectEqual(ledger.update(image: first, track: "B"), false, "实时活动封面: 换歌时图没换不重新编")
        expectEqual([ledger.name(for: "B"), ledger.name(for: "A")], ["1", nil], "实时活动封面: 图没换时沿用那个文件(同一张专辑)")
        expectEqual([ledger.update(image: nil, track: "B")], [false], "实时活动封面: 没有图不编")
        expectEqual([ledger.name(for: "B"), ledger.name(for: "A")], [nil, nil], "实时活动封面: 旧图之后变成没有图,这首就没有封面")
        expectEqual(ledger.mayHaveFiles, true, "实时活动封面: 文件还在盘上,关开关时要清")
        // 编的时候图没了、又换了:编完的不算。
        _ = ledger.update(image: first, track: "C")
        _ = ledger.update(image: nil, track: "C")
        expectEqual([ledger.finish(first, name: "2"), ledger.name(for: "C") == nil], [false, true], "实时活动封面: 编完时已经没有图,不给")
        _ = ledger.update(image: first, track: "D")
        _ = ledger.update(image: second, track: "D")
        expectEqual([ledger.finish(first, name: "3"), ledger.finish(second, name: "4"), ledger.name(for: "D") == "4"], [false, true, true],
                    "实时活动封面: 编的时候又换了图,只认后一张")
        _ = ledger.update(image: first, track: "D")
        expectEqual([ledger.name(for: "D"), ledger.shownName], ["4", "4"], "实时活动封面: 同一首换更清楚的图,编好之前接着用旧的")
        expectEqual([ledger.finish(first, name: nil), ledger.name(for: "D") == nil], [true, true], "实时活动封面: 没写成就不给,不留着上一张")
        // 旧图已经放掉:新图就算落在同一个地址上也当新的。
        var reused = LiveActivityArtworkLedger()
        let codes = (0..<50).map { _ -> Bool in autoreleasepool { reused.update(image: StubImage(), track: "A") } }
        expectEqual(codes.allSatisfy { $0 }, true, "实时活动封面: 图放掉之后地址被复用也认得出是新图")
        ledger.reset()
        expectEqual([ledger.mayHaveFiles, ledger.name(for: "D") == nil], [false, true], "实时活动封面: 清掉之后什么都不剩")
    }

    // ---- 封面跟着换歌:照控制器的次序(备封面 → 合成一帧 → 判断)走,记下发出去的歌和封面 ----
    do {
        let imageA = StubImage(), imageB = StubImage()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ seconds: TimeInterval) -> Date { base.addingTimeInterval(seconds) }
        func playingA() -> ArtworkRig {
            var rig = ArtworkRig()
            rig.refresh("A", imageA, at: at(0))
            _ = rig.ledger.finish(imageA, name: "a")
            rig.refresh("A", imageA, at: at(0.03))
            return rig
        }
        expectEqual(playingA().sent, ["A:a"], "实时活动封面: 头一条等封面编好再发,不先发音符")

        var paused = playingA()
        paused.refresh("A", imageA, at: at(10), playing: false)
        paused.refresh("B", imageA, at: at(12), playing: false)
        paused.refresh("B", imageB, at: at(13), playing: false)
        _ = paused.ledger.finish(imageB, name: "b")
        paused.refresh("B", imageB, at: at(13.03), playing: false)
        expectEqual(paused.sent, ["A:a", "B:a", "B:b"], "实时活动封面: 暂停中切歌,先留着旧封面,新的到了换上,不变成音符")

        var late = playingA()
        late.refresh("B", imageA, at: at(10))
        late.refresh("B", imageA, at: at(10.6), playing: false)
        late.refresh("B", imageB, at: at(12), playing: false)
        _ = late.ledger.finish(imageB, name: "b")
        late.refresh("B", imageB, at: at(12.03), playing: false)
        expectEqual(late.sent.last, "B:b", "实时活动封面: 切歌后先暂停、封面才到,照样换上")

        var unlocked = playingA()
        unlocked.refresh("A", imageA, at: at(10), hidden: true)
        unlocked.refresh("B", imageB, at: at(60), hidden: true)
        unlocked.refresh("B", imageB, at: at(90))
        expectEqual([unlocked.sent.count == 1, unlocked.wake == at(90.5)], [true, true], "实时活动封面: 锁屏期间换过歌,解锁那一拍先等封面,定好最多等到什么时候")
        var slow = unlocked
        _ = unlocked.ledger.finish(imageB, name: "b")
        unlocked.refresh("B", imageB, at: at(90.04))
        expectEqual(unlocked.sent, ["A:a", "B:b"], "实时活动封面: 解锁后封面编好一次发对,不闪音符")
        slow.refresh("B", imageB, at: at(90.5))
        expectEqual(slow.sent, ["A:a", "B:音符"], "实时活动封面: 封面 0.5 秒还没编好就先发歌名")
        slow.refresh("C", imageB, at: at(91.1))
        expectEqual(slow.sent.last, "C:音符", "实时活动封面: 一直编不出来时后面的歌不再一首首地等")

        var none = playingA()
        none.refresh("B", nil, at: at(10))
        expectEqual(none.sent, ["A:a", "B:音符"], "实时活动封面: 没有封面的歌不等")
    }

    // ---- 从右往左的句子:胶囊和卡片同一个方向 ----
    do {
        func state(_ rtl: Bool?) -> LiveActivityState { .init(line: "Hello שלום", rows: [.init(text: "Hello", rtl: rtl), .init(text: "שלום", rtl: rtl)]) }
        expectEqual([state(false).displayLine, state(false).rows[1].displayText], ["\u{200E}Hello שלום", "\u{200E}שלום"], "实时活动方向: 标 false 的加 LRM")
        expectEqual([state(true).displayLine, state(true).rows[0].displayText, state(nil).displayLine, state(nil).rows[0].displayText, LiveActivityState().displayLine],
                    ["\u{200F}Hello שלום", "\u{200F}Hello", "Hello שלום", "Hello", ""], "实时活动方向: 从右往左的句子卡片和胶囊都定住方向,别的句子原样")
    }

    // ---- 卡片和胶囊里别的歌词:方向跟各自那一整句走 ----
    do {
        let rlm = "\u{200F}", lrm = "\u{200E}"
        // 拉丁词开头、整句从右往左 / 阿拉伯词开头、整句从左往右 / 普通句子。
        let right = "Baby حبيبي يا نور العين", left = "حبيبي oh yeah tonight", plain = "Hello there"
        func made(_ card: LiveActivityCardStyle, translation: String?, near: [String]) -> LiveActivityState {
            let line = SyncedLyricLine(romanization: nil, translation: translation, mainText: "la", words: nil, wordGroups: nil, side: nil)
            var s = source(.lyric(line))
            s.card = card; s.cardOptions = .factory(card); s.pill = .lyricsAndSecondary
            s.cardOptions.secondary = .translation; s.pillSecondary = .translation
            s.cardText = .init(line: line, before: near, after: near)
            return Frame.make(s, now: t0, measure: measure, cardMeasure: { t, _ in measure(t) })!.state
        }
        let list = made(.list, translation: right, near: [right, left, plain])
        let want = [rlm + right, lrm + left, plain]
        expectEqual([list.before ?? [], list.after ?? []], [want, want], "实时活动方向: 列表前后几句各按自己那一整句")
        expectEqual([list.pillSub, made(.list, translation: left, near: []).pillSub, made(.list, translation: plain, near: []).pillSub, made(.list, translation: nil, near: []).pillSub],
                    [rlm + right, lrm + left, plain, ""], "实时活动方向: 胶囊副行")
        let wrapped = made(.classic, translation: Array(repeating: right, count: 3).joined(separator: " "), near: []).sub ?? ""
        let rows = wrapped.split(separator: "\n")
        expectEqual([rows.count == 2, rows.allSatisfy { $0.hasPrefix(rlm) }], [true, true], "实时活动方向: 卡片副行折成两行,每行都带(\(wrapped))")
        let mixed = LyricTextDirection.directed("Hello there\nحبيبي", of: "Hello there my friend حبيبي")
        expectEqual([mixed, LyricTextDirection.directed("", of: right), LyricTextDirection.directed(right + "\n" + plain + "\n\n" + left)],
                    ["Hello there\n" + lrm + "حبيبي", "", rlm + right + "\n" + plain + "\n\n" + lrm + left],
                    "歌词方向: 一句折成几行跟着整句,几句放在一起各按自己,空行空串原样")
    }

    // ---- 整行一次画的歌词都带方向 ----
    do {
        // 画歌词的 `Text` 都套 `.lyricTypesetting`,从它往上找那个 `Text`。逐词、注音一组一组画的,和设置里的示例不用带。
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lyrimuse")
        var plain: [String] = [], directed = 0
        for folder in ["UI", "MenuBar", "LyricsManager"] {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)) ?? [] where name.hasSuffix(".swift") {
                guard let text = try? String(contentsOf: root.appendingPathComponent(folder + "/" + name), encoding: .utf8),
                      sourceBytes(text, contain: ".lyricTypesetting(") else { continue }
                let lines = text.components(separatedBy: "\n")
                for (k, line) in lines.enumerated() where line.contains(".lyricTypesetting(") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                    guard let drawn = lines[max(0, k - 14)...k].last(where: { $0.contains("Text(") && !$0.contains("func ") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") })
                    else { continue }
                    if drawn.contains("LyricTextDirection.directed(") { directed += 1 } else { plain.append(name + " " + drawn.trimmingCharacters(in: .whitespaces)) }
                }
            }
        }
        expectEqual(plain.sorted(), ["LyricsOverlayView.swift Text(Self.droppingTrailingWhitespace(w.text))", "LyricsOverlayView.swift Text(text)",
                                     "LyricsWindowView.swift Text(shownText)", "LyricsWindowView.swift Text(shownText)", "LyricsWindowView.swift return Text(label + value)"],
                    "歌词方向: 整行画的歌词都先过 LyricTextDirection.directed(带了的 \(directed) 处)")
        expectEqual(directed >= 14, true, "歌词方向: 找得到那些整行(\(directed))")
    }

    // ---- 换版本后结束旧扩展:按启动路径认,退完才算数 ----
    do {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-\(UUID().uuidString)").path
        try? FileManager.default.createDirectory(atPath: folder + "/sub", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try? FileManager.default.createSymbolicLink(atPath: folder + "/sub/old", withDestinationPath: "/bin/sleep")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: folder + "/sub/old")
        process.arguments = ["30"]
        try? process.run()
        expectEqual([LaunchedProcesses.pids(under: folder + "/sub"), LaunchedProcesses.pids(under: folder + "/su")], [[process.processIdentifier], []],
                    "结束旧扩展: 按启动路径认得出,目录名要整段对上")
        expectEqual([LaunchedProcesses.terminate(under: folder), LaunchedProcesses.pids(under: folder).isEmpty, LaunchedProcesses.terminate(under: folder)],
                    [true, true, true], "结束旧扩展: 返回时已经退完,本来就没有也算成功")
    }

    // ---- 量宽不自己存 ----
    do {
        var asked = 0
        let budget = Text.budget(key: "t") { text in asked += 1; return CGFloat(text.count) * 10 }
        _ = budget.main.measure("short")
        _ = budget.main.measure("short")
        expectEqual(asked, 2, "实时活动断句: 量过的宽度不另存一份,交给有上限的 OverlayNaturalWidth")
    }

    // ---- 换句提前量、给不给用 ----
    do {
        expectEqual([(false, true), (false, false), (true, true), (true, false)].map {
            LiveActivityLead.leadMs(hasExternalDisplay: $0.0, hasWordTiming: $0.1)
        }, [300, 600, 900, 1200], "实时活动提前量: 内建屏 / 外接屏,有没有逐字时间")
        expectEqual([(27, 3), (27, 4), (28, 0), (27, 2), (26, 9)].map { LiveActivityGate.systemSupports(major: $0.0, minor: $0.1) },
                    [true, true, true, false, false], "实时活动门槛: macOS 27.3 起")
        expectEqual([LiveActivityGate.isReleased(version: "1.17.0-beta.1"), LiveActivityGate.isReleased(version: "1.17.0")],
                    [true, true], "实时活动门槛: 正式版、测试版都提供")
        expectEqual([(27, 3), (27, 2)].map {
            LiveActivityGate.systemSupports(major: $0.0, minor: $0.1) && LiveActivityGate.isReleased(version: "1.17.0")
        }, [true, false], "实时活动门槛: 正式版 1.17.0 在 27.3 上提供、27.2 上不提供")
    }

    // ---- 界面接线:设置分段、搜索、面板格子、右键菜单都跟着同一个「给不给用」 ----
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func read(_ path: String) -> String {
            (try? String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        expectEqual(SettingsDeepLink.sectionTable["appearance"]?.values["live-activity"], SettingsSearchCatalog.liveActivitySectionValue,
                    "实时活动界面: 设置深链的分段取值")
        let settings = read("lyrimuse/SettingsView.swift")
        expectEqual(sourceHas(settings, "Section.allCases.filter { $0 != .liveActivity || liveActivity.isOffered }")
                    && sourceHas(settings, "return sections.contains(stored) ? stored : .overlay"), true,
                    "实时活动界面: 不给用时没有这一段,停在这一段的落回悬浮歌词")
        expectEqual(sourceHas(read("lyrimuse/Settings/SettingsSearch.swift"),
                              "(showsLiveActivity || $0.entry.sectionValue != SettingsSearchCatalog.liveActivitySectionValue)"), true,
                    "实时活动界面: 不给用时搜不到")
        expectEqual(sourceHas(read("lyrimuse/MenuBar/MenuBarPanel.swift"), "case .liveActivity: return playback.liveActivityOffered")
                    && sourceHas(read("lyrimuse/UI/MenuBarPanelLayoutSettings.swift"), "case .liveActivity: return liveActivity.isOffered"), true,
                    "实时活动界面: 不给用时面板和编辑里都没有这一格")
        expectEqual(sourceHas(read("lyrimuse/MenuBar/MenuBarStatusMenu.swift"), "if LiveActivityController.shared.isOffered {"), true,
                    "实时活动界面: 不给用时右键菜单没有这一项")
        expectEqual(MenuBarPanelLayout.default.contains(.liveActivity), false, "实时活动界面: 面板默认不摆这一格")
        let pillViews = read("lyrimuse/LiveActivity/LiveActivityPillViews.swift"), cardViews = read("lyrimuse/LiveActivity/LiveActivityCardViews.swift")
        let widget = read("../LiveActivity/Widget.swift") + pillViews + cardViews
        expectEqual([pillViews.components(separatedBy: ".frame(width: CGFloat(state.pillTextWidth), alignment: .leading)").count - 1,
                     pillViews.components(separatedBy: "width: \(LiveActivityPillMetrics.defaultTextWidth)").count - 1], [3, 0],
                    "实时活动界面: 三种胶囊的字都按内容里带的宽度排,跟断句是同一个数")
        expectEqual([sourceHas(widget, ".environment(\\.layoutDirection, .leftToRight)\n.scaleEffect(x: flipped ? -1 : 1, y: 8)")
                        && sourceHas(widget, "SweepBar(flipped: row.rtl == true)") && !widget.contains(".rightToLeft"),
                     sourceHas(widget, "let range = state.progressInterval {\nProgressView(timerInterval: range,"),
                     sourceHas(widget, "if let rate = state.rate {")], [true, true, true],
                    "实时活动界面: 变亮的方向按句子、进度条按倍速、倍速时不画一秒走一秒的已放时间")
        expectEqual([sourceHas(pillViews, "WideRows(state: state, isLeading: false).padding(.leading, 3).padding(.trailing, 10)\n} else if"),
                     pillViews.contains("state.rows.count > 1 { WideRows"), sourceHas(pillViews, "if rows.isEmpty { Text(verbatim: \" \") }"),
                     sourceHas(pillViews, "row.small == true ? \(Text.singleRowSmallSize) : 12")], [true, false, true, true],
                    "实时活动界面: 加宽的胶囊右半边一直占着,换句时宽度不变;「歌词和副行」小字的字号跟拆段用的一致")
        let controller = read("lyrimuse/LiveActivity/LiveActivityController.swift"), art = read("lyrimuse/LiveActivity/LiveActivityArtwork.swift")
        expectEqual([sourceHas(controller, "source.pillWidth = pillWidth.width"), sourceHas(controller, "setTimer([step.wakeAt, widthDue].compactMap { $0 }.min())"),
                     sourceHas(controller, "LineLayoutBudgets.setLiveActivity(pill: pill, width: pillWidth.width)")], [true, true, true],
                    "实时活动胶囊宽度: 断句和内容都用停住以后的宽")
        let refresh = sourceBody("private func refresh()", in: controller), toggle = sourceBody("private func setEnabled(_ on: Bool)", in: controller)
        expectEqual([sourceHas(refresh, "if planner.needsContent(input) {\nlet content = currentContent("),
                     sourceHas(refresh, "syncLayoutBudget(on: planner.halt == nil)"),
                     sourceHas(refresh, "FullScreenSpaceMonitor.shared.setInterested(self, planner.watchesFullScreen(input))"),
                     sourceHas(toggle, "if wasOn { FullScreenSpaceMonitor.shared.setInterested(self, false) }"),
                     sourceHas(sourceBody("func endAtQuit(", in: controller), "FullScreenSpaceMonitor.shared.setInterested(self, false)"),
                     sourceHas(sourceBody("private func adoptLeftover()", in: controller), "guard !isEnding, !planner.isActive,"),
                     sourceHas(refresh, "wantsArtwork: input.wantsArtwork)\ninput.frame = content.frame\ninput.artworkPending = artwork.isPending(for: trackKey)"),
                     sourceHas(controller, "if wantsArtwork || image == nil {")], Array(repeating: true, count: 8),
                    "实时活动接线: 停着不备内容不断句;盯全屏跟着判断走,关开关、退出注销;正在结束的那条不接管;没有封面当场清")
        let outdated = sourceBody("private func endOutdatedExtension()", in: controller), load = sourceBody("private func loadBridge()", in: controller)
        expectEqual([sourceHas(outdated, "guard LaunchedProcesses.terminate(under: path) else {"),
                     (outdated.range(of: "LaunchedProcesses.terminate(")?.lowerBound).map { $0 < (outdated.range(of: "defaults.set(build")?.lowerBound ?? $0) } ?? false,
                     sourceHas(load, "endOutdatedExtension()\nlet bridge = type.init()"), controller.contains("pkill")], [true, true, true, false],
                    "实时活动接线: 旧扩展退完才记构建号、才建桥,没退完下次再试")
        let prepare = sourceBody("func prepare(", in: art)
        expectEqual([sourceHas(art, "qos: .userInitiated)"), art.contains(".utility)"), art.contains("UTType.heic"),
                     (prepare.range(of: "ledger.finish(image, name: written")?.lowerBound).map { $0 < (prepare.range(of: "Self.removeAll(except: keep)")?.lowerBound ?? $0) } ?? false],
                    [true, false, false, true], "实时活动接线: 换歌那次更新在等封面,编码不排低优先级、不用慢的格式,写好先报再删旧文件")
        expectEqual([sourceHas(toggle, "if wasOn || LiveActivityArtwork.hasLeftovers { artwork.clear() }"), art.contains("ObjectIdentifier"),
                     sourceHas(controller, "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")], [true, false, true],
                    "实时活动接线: 启动时没留过封面不读目录;「打开系统设置」到「菜单栏」页")
        expectEqual([sourceHas(widget, "Text(row.displayText)"), sourceHas(widget, "Text(parts.state.displayLine)"),
                     widget.contains("state.line)"), widget.contains("Text(row.text)")], [true, true, false, false],
                    "实时活动界面: 胶囊和卡片都画定好方向的那份字")
        expectEqual(sourceHas(widget, ".minimumScaleFactor("), false,
                    "实时活动界面: 胶囊里的字不让系统自动缩,底字和遮罩会缩得不一样")
        let slots = read("lyrimuse/LiveActivity/LiveActivityPillSlots.swift"), stage = read("lyrimuse/UI/LiveActivityPreviewStage.swift")
        let views = read("lyrimuse/LiveActivity/LiveActivityPillViews.swift")
        expectEqual([views.components(separatedBy: "state.drawnPillSides(isStale: isStale)").count - 1, views.components(separatedBy: "state.pillSides").count - 1,
                     slots.components(separatedBy: "state.pillSides").count - 1, slots.components(separatedBy: "+ \"×\")").count - 1], [2, 0, 0, 1],
                    "实时活动胶囊倍速: 左右都按收过的两侧画")
        expectEqual([sourceHas(slots, ".multilineTextAlignment(side == .leading ? .leading : .trailing)"), sourceHas(slots, "alignment: side == .leading ? .leading : .trailing)")],
                    [true, true], "实时活动胶囊时间: 走着的和停着的靠同一边")
        expectEqual([slots.contains("clockHandRotationEffect"), strippingCommentLines(slots).contains("fixedSize("), strippingCommentLines(slots).contains("Timer")], [false, false, false],
                    "实时活动音浪: 不用私有接口,尺寸写死")
        let previewWave = read("lyrimuse/UI/LiveActivityPreviewWave.swift")
        expectEqual([sourceHas(stage, ".environment(\\.liveActivityWaveStandIn) { AnyView(LiveActivityPreviewWave(wave: $0)) }"),
                     sourceHas(slots, "else if layers > 0, let standIn {"), previewWave.contains("CAKeyframeAnimation"),
                     strippingCommentLines(previewWave).contains("Timer"), previewWave.contains("TimeDataSource")], [true, true, true, false, false],
                    "实时活动音浪: 设置窗口里不放计时文字,它每走一格都让整窗重新排版")
        expectEqual([sourceHas(stage, "windowVisible && isOnScreen && !reduceMotion && LiveActivityPreviewSample.hasWaveFonts"),
                     sourceHas(read("lyrimuse/Settings/LiveActivitySettingsRows.swift"), ".environment(\\.liveActivityWaveMoves, false)")], [true, true],
                    "实时活动音浪: 设置里的预览看不见就停,缩略图不动")
        let build = read("../LiveActivity/build.sh"), maker = read("../LiveActivity/make-wave-fonts.py")
        for font in ["LyrimuseWave", "LyrimuseWaveSoft"] {
            let size = (try? Data(contentsOf: sources.appendingPathComponent("../LiveActivity/fonts/\(font).ttf")))?.count ?? 0
            expectEqual([size > 10_000, slots.contains("\"\(font)\""), read("../package.sh").contains("Resources/\(font).ttf")], [true, true, true], "实时活动音浪: 字体在仓库里,缺了打包会报错(\(font))")
        }
        expectEqual([build.contains("ATSApplicationFontsPath"), build.contains("fonts/"), maker.contains("BARS, BAR, GAP, HEIGHT = 6, 117, 78, 1000"),
                     abs(LiveActivityPillMetrics.waveBarWidth / LiveActivityPillMetrics.waveHeight - 0.117) < 0.001, abs(LiveActivityPillMetrics.waveGap / LiveActivityPillMetrics.waveHeight - 0.078) < 0.001,
                     LiveActivityPillMetrics.waveBars == 6], Array(repeating: true, count: 6), "实时活动音浪: 字体随扩展登记,条宽和缝宽跟静止的那排一致")
        expectEqual(sourceHas(read("../LiveActivity/Widget.swift"), "LiveActivityCard(state: context.state, isStale: context.isStale)"), true,
                    "实时活动界面: 扩展画的就是设置预览里那几个视图")
    }
}
