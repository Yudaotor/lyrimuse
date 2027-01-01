import Foundation
import LyrimuseCore

private typealias R = NotchLyricLookReach
private typealias W = NotchUnsavedPresetDraft.Widths

// 套用时灵动岛几何:先撑宽窗口、整批写完只算一次(05 章决策 195)。
private final class Box { let id: Int; init(_ id: Int) { self.id = id } }

/// 灵动岛预设(Core `NotchStylePreset`,05 章决策 178、180):六套内置的取值、按看得见的样子判等(不比宽度)、套用时的宽度、
/// 「之前的自定义」记与恢复、我的预设存取(老 JSON 缺字段)、老用户升级零写入(干净默认认成「默认」,两份真实配置分别认成「贴顶」「极简」),
/// 以及跟 App 的接线:每个 `defaultNotch*` 常量要么进预设、要么写明不进,「默认」跟 App 的出厂值逐项一致。
func runNotchPresetTests() {
    // 跟 App `NotchEarModule.earLyric` / `yieldsEqualizer` 同一套(那两个属性的源码在 notch 组钉着)。
    let rules = NotchStylePreset.EarRules(
        earLyric: { raw in
            switch raw {
            case "lyrics": return .alternating
            case "currentLine": return .current
            case "nextLine": return .next
            default: return nil
            }
        },
        yieldsEqualizer: { $0 == "controls" })
    let builtIns = NotchStylePreset.builtIns
    func preset(_ id: String) -> NotchStylePreset { builtIns.first { $0.id == id } ?? NotchStylePreset.factoryDefault }
    func fields(_ p: NotchStylePreset) -> [String: String] {
        guard let data = try? JSONEncoder().encode(p),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (key, value) in object where key != "id" && key != "name" { out[key] = value is NSNull ? "nil" : "\(value)" }
        return out
    }
    func diff(_ p: NotchStylePreset) -> [String: String] {
        let base = fields(NotchStylePreset.factoryDefault)
        let mine = fields(p)
        var out: [String: String] = [:]
        for key in Set(base.keys).union(mine.keys) where base[key] != mine[key] { out[key] = mine[key] ?? "nil" }
        return out
    }

    // ---- 内置六套的取值(05 章「预设」逐项表) ----
    do {
        expectEqual(builtIns.map(\.id), ["builtin-default", "builtin-minimal", "builtin-flush", "builtin-full", "builtin-centered", "builtin-centered-lyrics"],
                    "预设: 六套内置,默认排第一")
        expectEqual(NotchStylePreset.BuiltInID.all, builtIns.map(\.id), "预设: 内置 id 表跟六套一致")
        expectEqual(fields(NotchStylePreset.factoryDefault).count, 37, "预设: 管 37 个设置")
        expectEqual(diff(preset("builtin-default")), [:], "预设: 「默认」就是出厂那套")
        expectEqual(builtIns.map(\.secondaryLine), [.nextLine, .off, .translation, .nextLine, .nextLine, .nextLine],
                    "预设: 「默认」「完整」副行下一句,「极简」歌词行单行(副行关),「贴顶」副行译文")
        expectEqual(builtIns.map(\.expandedLyricListLines), [5, 3, 3, 5, 5, 5], "预设: 展开多行歌词依次 5 / 3 / 3 / 5 / 5 / 5 行")
        expectEqual(diff(preset("builtin-minimal")), [
            "cardStyle": "solidBlack", "expandedCardStyle": "coverArt", "cornerRadius": "-2", "showsProgressLine": "0",
            "showLyrics": "0", "lyricsKaraoke": "0", "secondaryLine": "off", "expandedLyricListLines": "3", "collapsesWhenPaused": "1",
            "collapseLyricsWhenNoLyrics": "1", "collapsesDuringAds": "1",
        ], "预设: 「极简」")
        expectEqual(preset("builtin-minimal").lyricsLocation(rules), .hidden, "预设: 「极简」平时不显示歌词")
        expectEqual(diff(preset("builtin-flush")), [
            "expandedCardStyle": "coverArt", "leftEar": "lyrics", "rightEar": "lyrics", "earLyricsAlignment": "outer",
            "secondaryLine": "translation", "lyricRowShowsArtwork": "1", "expandedLyricListLines": "3", "expandedShowsArtwork": "1",
        ], "预设: 「贴顶」")
        expectEqual(preset("builtin-flush").lyricsLocation(rules), .ears, "预设: 「贴顶」歌词在两耳")
        expectEqual(diff(preset("builtin-full")), [
            "expandedCardStyle": "coverArt", "progressLineStyle": "bottom", "leftEar": "title", "rightEar": "artist",
            "lyricRowShowsArtwork": "1", "expandedShowsArtwork": "1",
        ], "预设: 「完整」")
        let centered = preset("builtin-centered")
        expectEqual(diff(centered), [
            "centeredControls": "1", "cardStyle": "frostedGlass", "lyricsAlignment": "center",
            "expandedLyricList": "0", "showsProgressLine": "0",
        ], "预设: 居中控制保留两侧封面和音浪，歌词在下排居中")
        let lyricOnly = preset("builtin-centered-lyrics")
        expectEqual(lyricOnly.lyricsLocation(rules), .topRow, "居中歌词: 歌词在顶行")
        expectEqual([lyricOnly.leftEar, lyricOnly.lyricsAlignment, lyricOnly.equalizerEar], ["artwork", "center", "right"],
                    "居中歌词: 封面、歌词、音浪同一排")
        expectEqual(lyricOnly.showsEqualizer && !lyricOnly.centeredControls && !lyricOnly.expandedShowsControls
                    && !lyricOnly.expandedShowsQuickActions, true, "居中歌词: 不显示控制按钮")
        for layout in [centered, lyricOnly] {
            var customized = layout
            customized.id = "custom"
            customized.collapsesDuringAds.toggle()
            expectEqual(layout.matches(customized, rules: rules), true, "居中布局: 保留用户在广告期间的收起选项")
            expectEqual(layout.appliedWidths(steady: 420, expanded: 530) == nil, true, "居中布局: 切换不改 420/530 宽度")
        }
        if let data = try? JSONEncoder().encode(centered),
           var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            json.removeValue(forKey: "centeredControls")
            let legacy = try? JSONDecoder().decode(NotchStylePreset.self, from: JSONSerialization.data(withJSONObject: json))
            expectEqual(legacy?.centeredControls, false, "预设: 旧存档不自动开启居中控制")
        }
        expectEqual(builtIns.map(\.cardStyle), ["coverArt", "solidBlack", "coverArt", "coverArt", "frostedGlass", "frostedGlass"],
                    "预设: 两套居中布局使用玻璃，「极简」纯黑，其余跟随封面")
        expectEqual(builtIns.map { $0.expandedCardStyle ?? $0.cardStyle }, ["coverArt", "coverArt", "coverArt", "coverArt", "frostedGlass", "frostedGlass"],
                    "预设: 展开时两套居中布局保留玻璃，其余跟随封面")
        var minimalSameAbove = preset("builtin-minimal")
        minimalSameAbove.expandedCardStyle = nil
        expectEqual(NotchStylePreset.firstMatch(for: minimalSameAbove, in: builtIns, rules: rules) == nil, true,
                    "预设: 极简展开背景「同上」(展开也纯黑)是自定义")
        func bounds(_ p: NotchStylePreset) -> String {
            [p.minSteadyWidth, p.maxSteadyWidth, p.fixedExpandedWidth]
                .map { $0.map { String(Int($0)) } ?? "-" }.joined(separator: "/")
        }
        expectEqual(builtIns.map(bounds), ["-/-/582", "-/200/582", "480/-/582", "-/-/582", "360/-/-", "360/-/-"],
                    "预设: 平时宽度默认、完整不带建议,极简只带最大值,贴顶只带最小值;居中布局保留展开宽度")
        for p in builtIns {
            expectEqual(builtIns.filter { $0.matches(p, rules: rules) }.map(\.id), [p.id], "预设: \(p.id) 只认得自己")
        }
    }

    // ---- 判等比任一态看得见的项,不比宽度 ----
    do {
        let flush = preset("builtin-flush")
        var x = flush
        x.secondaryFallback = .mainOnly
        x.lyricRowShowsArtwork = false
        x.fadeLyricRowOnHover = true
        expectEqual(x.matches(flush, rules: rules), true,
                    "判等: 歌词在两耳、开着多行歌词时哪一态都没有歌词行,不比无译文时、歌词行封面、悬停时淡化")
        x = flush
        x.secondaryLine = .off
        expectEqual(x.matches(flush, rules: rules), false, "判等: 贴顶关掉副行是自定义(展开时多行歌词每句下面的译文没了)")
        x = flush
        x.lyricsAlignment = "center"
        expectEqual(x.matches(flush, rules: rules), false, "判等: 歌词在两耳时也比对齐方式(展开时多行歌词按它排)")
        x = flush
        x.lyricsKaraoke = false
        expectEqual(x.matches(flush, rules: rules), false, "判等: 歌词在两耳时也比卡拉OK(展开时多行歌词逐字填色)")
        x = flush
        x.lyricsColor = .custom
        expectEqual(x.matches(flush, rules: rules), false, "判等: 歌词颜色比")
        x = flush
        x.earLyricsAlignment = .inner
        expectEqual(x.matches(flush, rules: rules), false, "判等: 歌词在两耳时比耳朵里对齐")
        var top = NotchStylePreset.factoryDefault
        top.lyricsInTopRow = true
        var y = top
        y.lyricsAlignment = "center"
        expectEqual(y.matches(top, rules: rules), false, "判等: 歌词在中间时比对齐方式")
        y = top
        y.earLyricsAlignment = .outer
        y.secondaryLine = .off
        expectEqual(y.matches(top, rules: rules), true,
                    "判等: 歌词在中间、开着多行歌词时不比耳朵里对齐,副行「下一句」跟关着一样(列表里本来就有下一句)")
        y.secondaryLine = .romanization
        expectEqual(y.matches(top, rules: rules), false, "判等: 开着多行歌词时副行读音看得见(列表每句下面那行小字)")
        var black = NotchStylePreset.factoryDefault
        black.cardStyle = "solidBlack"
        black.expandedCardStyle = "coverArt"
        var sameAbove = black
        sameAbove.expandedCardStyle = nil
        expectEqual(sameAbove.matches(black, rules: rules), false, "判等: 展开背景同上跟封面色不一样")
        var d = NotchStylePreset.factoryDefault
        d.expandedCardStyle = "coverArt"
        expectEqual(d.matches(NotchStylePreset.factoryDefault, rules: rules), true, "判等: 展开背景写成跟背景一样 = 同上")
        d = NotchStylePreset.factoryDefault
        d.secondaryFallback = .mainOnly
        expectEqual(d.matches(NotchStylePreset.factoryDefault, rules: rules), true, "判等: 副行不是译文 / 读音时不比无译文时")
        d.secondaryLine = .translation
        var e = d
        e.secondaryFallback = .nextLine
        expectEqual(d.matches(e, rules: rules), false, "判等: 副行是译文时比无译文时")
        d = NotchStylePreset.factoryDefault
        d.lyricRowArtworkPosition = "left"
        expectEqual(d.matches(NotchStylePreset.factoryDefault, rules: rules), true, "判等: 歌词行封面关着不比位置")
        d = NotchStylePreset.factoryDefault
        d.expandedShowsNextLine = false
        expectEqual(d.matches(NotchStylePreset.factoryDefault, rules: rules), true, "判等: 多行歌词开着时不比展开时预览下一句")
        var single = NotchStylePreset.factoryDefault
        single.showsProgressLine = false
        single.secondaryLine = .off
        single.expandedLyricList = false
        var m = single
        m.expandedShowsNextLine = false
        expectEqual(m.matches(single, rules: rules), false, "判等: 预览下一句画得出来时比它")
        m = single
        m.expandedLyricListLines = 3
        m.progressLineStyle = .bottom
        expectEqual(m.matches(single, rules: rules), true, "判等: 多行歌词关着不比行数,进度线关着不比样式")
        var handy = NotchStylePreset.factoryDefault
        handy.leftEar = "title"
        handy.rightEar = "controls"
        var h = handy
        h.equalizerEar = "left"
        expectEqual(h.matches(handy, rules: rules), false, "判等: 音浪换到画得出来的那只耳朵要比")
        h = handy
        h.showsEqualizer = false
        expectEqual(h.matches(handy, rules: rules), true, "判等: 音浪贴着播放控制让位时开不开看起来一样")
        d = NotchStylePreset.factoryDefault
        d.showsEqualizer = false
        d.equalizerEar = "left"
        var f = NotchStylePreset.factoryDefault
        f.showsEqualizer = false
        expectEqual(d.matches(f, rules: rules), true, "判等: 音浪关着不比贴哪只耳")
        f = NotchStylePreset.factoryDefault
        f.showLyrics = false
        d = f
        d.lyricsColor = .rainbow
        d.secondaryLine = .off
        d.secondaryFallback = .mainOnly
        d.lyricRowShowsArtwork = true
        expectEqual(d.matches(f, rules: rules), true,
                    "判等: 不显示、开着多行歌词时只剩列表:彩虹跟强调色一样,副行下一句跟关着一样,不比歌词行封面")
        d = f
        d.lyricsColor = .custom
        expectEqual(d.matches(f, rules: rules), false, "判等: 不显示时也比自定义颜色(展开时多行歌词跟它)")
        d = f
        d.lyricsKaraoke = false
        expectEqual(d.matches(f, rules: rules), false, "判等: 不显示时也比卡拉OK(展开时多行歌词逐字填色)")
        d = f
        d.lyricsAlignment = "trailing"
        expectEqual(d.matches(f, rules: rules), false, "判等: 不显示时也比对齐方式")
        // 关着多行歌词:展开那份歌词行不看「歌词放在」照画,歌词行那几项都看得见;悬停时淡化只管稳态那一行。
        f.expandedLyricList = false
        for change in ["color", "secondary", "artwork", "fallback"] {
            d = f
            switch change {
            case "color": d.lyricsColor = .rainbow
            case "secondary": d.secondaryLine = .off
            case "artwork": d.lyricRowShowsArtwork = true
            default:
                d.secondaryLine = .translation
                var g = f
                g.secondaryLine = .translation
                g.secondaryFallback = .mainOnly
                expectEqual(d.matches(g, rules: rules), false, "判等: 不显示、关着多行歌词时比无译文时(展开那份歌词行)")
                continue
            }
            expectEqual(d.matches(f, rules: rules), false, "判等: 不显示、关着多行歌词时比 \(change)(展开那份歌词行)")
        }
        d = f
        d.fadeLyricRowOnHover = true
        d.lyricRowArtworkPosition = "left"
        expectEqual(d.matches(f, rules: rules), true, "判等: 不在下方时不比悬停时淡化,封面关着不比位置")
        // 「下方」档加一只「下一句」耳朵:耳朵里的句子按耳朵里对齐摆,要比;两只耳朵都不放歌词时不比。
        var nextEar = NotchStylePreset.factoryDefault
        nextEar.rightEar = "nextLine"
        var n = nextEar
        n.earLyricsAlignment = .outer
        expectEqual(nextEar.lyricsLocation(rules), .lyricRow, "判等: 只放「下一句」的耳朵不算歌词在两耳")
        expectEqual(n.matches(nextEar, rules: rules), false, "判等: 有一只耳朵放「下一句」时比耳朵里对齐")
        n = NotchStylePreset.factoryDefault
        n.earLyricsAlignment = .outer
        expectEqual(n.matches(NotchStylePreset.factoryDefault, rules: rules), true, "判等: 耳朵都不放歌词时不比耳朵里对齐")
        // 「极简」开了卡拉OK:平时看不见,展开时列表逐字填色看得见,认成自定义。
        var minimalKaraoke = preset("builtin-minimal")
        minimalKaraoke.lyricsKaraoke = true
        expectEqual(NotchStylePreset.firstMatch(for: minimalKaraoke, in: builtIns, rules: rules) == nil, true,
                    "判等: 极简开了卡拉OK 是自定义")
        d = NotchStylePreset.factoryDefault
        d.leftEar = "lyrics"
        d.rightEar = "lyrics"
        d.lyricsInTopRow = true
        f = d
        f.lyricsInTopRow = false
        expectEqual(d.matches(f, rules: rules), true, "判等: 两耳放歌词时不比三档")
        f.earLyricsAlignment = .outer
        expectEqual(d.matches(f, rules: rules), false, "判等: 两耳放歌词时比耳朵里对齐")
        expectEqual(d.lyricsLocation(rules), .ears, "判等: 两耳都放歌词是「两耳」档")
        d = NotchStylePreset.factoryDefault
        d.collapsesDuringAds = true
        expectEqual(d.matches(NotchStylePreset.factoryDefault, rules: rules), false, "判等: 五项行为都比")
        var wide = flush
        wide.minSteadyWidth = nil
        wide.fixedExpandedWidth = nil
        wide.maxSteadyWidth = 200
        wide.id = "x"
        wide.name = "y"
        expectEqual(wide.matches(flush, rules: rules), true, "判等: 不比 id、名字、建议宽度")
    }

    // ---- 判等与设置页显隐同一份(`NotchLyricLookReach`) ----
    do {
        let hiddenList = R(location: .hidden, hasEarLyrics: false, expandedLyricList: true)
        expectEqual([hiddenList.steadyRow, hiddenList.expandedRow, hiddenList.anyLyricRow, hiddenList.earAlignment,
                     hiddenList.allLyricsColors], [false, false, false, false, false],
                    "显隐: 不显示、开着多行歌词时只剩列表")
        expectEqual([hiddenList.visibleLyricsColor(.rainbow), hiddenList.visibleLyricsColor(.custom)], [.accent, .custom],
                    "显隐: 只剩列表时彩虹看起来是强调色,自定义照样分得出")
        expectEqual(LyricSecondaryLine.allCases.map { hiddenList.visibleSecondaryLine($0) }, [.off, .off, .translation, .romanization],
                    "显隐: 只剩列表时副行只分得出译文 / 读音")
        expectEqual(LyricSecondaryLine.allCases.map { hiddenList.showsSecondaryFallback($0) }, [false, false, false, false],
                    "显隐: 只剩列表时用不上无译文时")
        let hiddenRow = R(location: .hidden, hasEarLyrics: false, expandedLyricList: false)
        expectEqual([hiddenRow.expandedRow, hiddenRow.anyLyricRow, hiddenRow.allLyricsColors, hiddenRow.steadyRow], [true, true, true, false],
                    "显隐: 关着多行歌词时展开那份歌词行照画,不看「歌词放在」")
        expectEqual(LyricSecondaryLine.allCases.map { hiddenRow.showsSecondaryFallback($0) }, [false, false, true, true],
                    "显隐: 画着歌词行时译文 / 读音才有无译文时")
        let nextEarRow = R(location: .lyricRow, hasEarLyrics: true, expandedLyricList: true)
        expectEqual([nextEarRow.earAlignment, nextEarRow.steadyRow, nextEarRow.anyLyricRow], [true, true, true],
                    "显隐: 下方加一只「下一句」耳朵时有耳朵里对齐")
        expectEqual(R(location: .topRow, hasEarLyrics: false, expandedLyricList: true).allLyricsColors, true, "显隐: 中间档平时画着歌词")
        expectEqual(preset("builtin-flush").lyricLookReach(rules),
                    R(location: .ears, hasEarLyrics: true, expandedLyricList: true), "显隐: 预设按自己的值算")
    }

    // ---- 套用时的宽度:平时那一态贴顶只抬、极简只压,默认、完整不碰;居中布局只抬平时宽度 ----
    do {
        let flush = preset("builtin-flush")
        let minimal = preset("builtin-minimal")
        func pair(_ p: (steady: Double, expanded: Double)?) -> String { p.map { "\(Int($0.steady))/\(Int($0.expanded))" } ?? "nil" }
        expectEqual(pair(flush.appliedWidths(steady: 252, expanded: 482)), "480/582", "宽度: 贴顶抬平时宽度,展开改成 582")
        expectEqual(pair(flush.appliedWidths(steady: 496, expanded: 582)), "nil", "宽度: 平时比贴顶建议宽、展开已是 582 就不动")
        expectEqual(pair(minimal.appliedWidths(steady: 480, expanded: 582)), "200/582", "宽度: 套极简压平时宽度,展开 582")
        expectEqual(pair(minimal.appliedWidths(steady: 200, expanded: 582)), "nil", "宽度: 已经是极简的宽度就不动")
        // 展开宽度:居中控制和居中歌词保留原有展开宽度，其他内置预设改成 582。
        for p in builtIns {
            for s in [200.0, 252, 480] {
                for e in [400.0, 482, 582, 650] where e >= s {
                    let after = p.appliedWidths(steady: s, expanded: e) ?? (s, e)
                    expectEqual(after.expanded, p.preservesBehavior ? e : NotchStylePreset.builtInExpandedWidth,
                                "宽度: \(p.id) 从 \(Int(s))/\(Int(e)) 套用后的展开宽度")
                }
            }
        }
        expectEqual(NotchStylePreset.builtInExpandedWidth, 582, "宽度: 展开定值 582")
        // 平时宽度规则不变:默认、完整不碰,极简压到 200,贴顶抬到 480。
        for s in [200.0, 252, 300, 480, 560, 700] {
            let expected = [s, min(s, 200), max(s, 480), s, max(s, 360), max(s, 360)]
            expectEqual(builtIns.map { ($0.appliedWidths(steady: s, expanded: max(s, 482)) ?? (s, max(s, 482))).steady }, expected,
                        "宽度: 平时宽度 \(Int(s)) 套用各预设的宽度上下限")
        }
        // 边界照现有规则:展开不比平时窄,平时比 582 宽时展开跟平时一样宽;定值超出存储区间上界时夹到上界。
        expectEqual(pair(preset("builtin-default").appliedWidths(steady: 650, expanded: 700)), "650/650",
                    "宽度: 平时 650 套默认,展开不比平时窄")
        expectEqual(pair(flush.appliedWidths(steady: 700, expanded: 800)), "700/700", "宽度: 贴顶不压平时宽度,展开不比平时窄")
        var tooWide = preset("builtin-default")
        tooWide.fixedExpandedWidth = 900
        expectEqual(pair(tooWide.appliedWidths(steady: 252, expanded: 482)), "252/800", "宽度: 展开定值超出存储区间上界时夹到上界")
        expectEqual(NotchWidthBounds.storageRange.contains(NotchStylePreset.builtInExpandedWidth), true, "宽度: 582 在存储区间里")
        // 从出厂宽度、从一份手调宽度分别套六套:平时 极简 < 默认 = 完整 < 贴顶,最后两套沿用原展开宽度。
        for (s, e) in [(252.0, 482.0), (300, 500)] {
            let after = builtIns.map { $0.appliedWidths(steady: s, expanded: e) ?? (s, e) }
            expectEqual(after[1].steady < after[0].steady && after[0].steady == after[3].steady && after[3].steady < after[2].steady
                        && after.map(\.expanded) == [582, 582, 582, 582, e, e], true,
                        "宽度: 从 \(Int(s))/\(Int(e)) 套用后平时 极简 < 默认 = 完整 < 贴顶,新布局保留展开宽度")
        }
    }

    // ---- 「之前的自定义」 ----
    do {
        let known = builtIns
        var custom = NotchStylePreset.factoryDefault
        custom.cardStyle = "solidBlack"
        custom.rightEar = "elapsed"
        expectEqual(NotchStylePreset.snapshotToRemember(current: custom, known: known, rules: rules)?.rightEar, "elapsed",
                    "自定义: 对不上任何一套时套用前记下来")
        expectEqual(NotchStylePreset.snapshotToRemember(current: preset("builtin-flush"), known: known, rules: rules) == nil, true,
                    "自定义: 对得上某一套时不记")
        expectEqual(NotchStylePreset.restorableSnapshot(custom, current: preset("builtin-full"), known: known, rules: rules)?.rightEar,
                    "elapsed", "自定义: 套用之后能点回去")
        expectEqual(NotchStylePreset.restorableSnapshot(custom, current: custom, known: known, rules: rules) == nil, true,
                    "自定义: 当前就是那套没存过的时不另出一张")
        var saved = custom
        saved.name = "我的"
        expectEqual(NotchStylePreset.restorableSnapshot(custom, current: preset("builtin-full"), known: known + [saved], rules: rules) == nil,
                    true, "自定义: 存成我的预设之后不再出")
        expectEqual(NotchStylePreset.firstMatch(for: custom, in: known + [saved], rules: rules)?.name, "我的", "自定义: 存下之后认成我的预设")

        // 首启引导「选择灵动岛样式」那一步的「之前的自定义」卡:当前对不上任何一套时就是当前设置,否则是可恢复的那份。
        func card(_ snapshot: NotchStylePreset?, _ current: NotchStylePreset, _ list: [NotchStylePreset] = known)
            -> NotchStylePreset.PreviousCustomCard? {
            NotchStylePreset.previousCustomCard(snapshot: snapshot, current: current, known: list, rules: rules)
        }
        expectEqual(card(nil, preset("builtin-default")) == nil, true, "引导卡: 全新安装(出厂即默认、没有草稿)不出")
        expectEqual(card(nil, preset("builtin-flush")) == nil, true, "引导卡: 当前是某一套、没有草稿时不出")
        expectEqual(card(nil, custom).map { [$0.isCurrent, $0.preset.rightEar == "elapsed"] }, [true, true],
                    "引导卡: 当前对不上任何一套时出,画当前设置、算选中")
        expectEqual(card(custom, preset("builtin-full")).map { [$0.isCurrent, $0.preset.rightEar == "elapsed"] }, [false, true],
                    "引导卡: 套了某一套之后出,画记下的那份、不算选中")
        expectEqual(card(custom, custom)?.isCurrent, true, "引导卡: 当前就是那份没存过的时只出一张、算选中")
        expectEqual(card(preset("builtin-flush"), preset("builtin-full")) == nil, true, "引导卡: 草稿跟某一套一样时不出")
        expectEqual(card(custom, preset("builtin-full"), known + [saved]) == nil, true, "引导卡: 草稿存成我的预设之后不出")
    }

    // ---- 「之前的自定义」连宽度一起恢复 ----
    do {
        var custom = NotchStylePreset.factoryDefault
        custom.cardStyle = "solidBlack"
        let before = W(steady: 256, expanded: 482)
        let raised = preset("builtin-flush").appliedWidths(steady: before.steady, expanded: before.expanded)
        let after = W(steady: raised?.steady ?? 0, expanded: raised?.expanded ?? 0)
        let draft = NotchUnsavedPresetDraft.remembering(custom, widthsBefore: before, widthsAfter: after)
        expectEqual(draft.widthsToRestore(current: after), before, "宽度: 套贴顶抬了宽度,恢复之前的自定义时宽度回到套用前")
        expectEqual(draft.widthsToRestore(current: W(steady: 520, expanded: 560)) == nil, true,
                    "宽度: 套用后手调过宽度,恢复时不压掉手调的值")
        expectEqual(NotchUnsavedPresetDraft.remembering(custom, widthsBefore: before, widthsAfter: before)
                        .widthsToRestore(current: before) == nil, true, "宽度: 那次套用没抬宽度,恢复不碰宽度")
        let json = draft.encodedJSON()
        expectEqual(NotchUnsavedPresetDraft.decode(json), draft, "宽度: 草稿往返,宽度跟预设字段存在同一个键")
        expectEqual(NotchStylePreset.decodeOne(json), custom, "宽度: 草稿里的预设照旧按预设解")
        expectEqual([json?.contains("widthsRaised") == true, NotchStylePreset.encodeList([custom]).contains("widths")], [true, false],
                    "宽度: 宽度只进草稿,不进预设本身")
        let old = NotchUnsavedPresetDraft.decode(custom.encodedJSON())
        expectEqual(old?.preset, custom, "宽度: 老草稿(只有预设字段)照样解")
        expectEqual(old?.widthsToRestore(current: after) == nil, true, "宽度: 老草稿没有宽度,恢复不碰宽度")
        let half = #"{"cardStyle":"solidBlack","widthsBefore":{"steady":256,"expanded":482}}"#
        expectEqual(NotchUnsavedPresetDraft.decode(half)?.widthsBefore == nil, true, "宽度: 只有一半宽度的草稿当没记宽度")

        // 套极简压窄了宽度:草稿记的是压之前的,从极简恢复时回到原值;草稿往返后照样。
        let wideBefore = W(steady: 480, expanded: 650)
        let narrowed = preset("builtin-minimal").appliedWidths(steady: wideBefore.steady, expanded: wideBefore.expanded)
        let narrowAfter = W(steady: narrowed?.steady ?? wideBefore.steady, expanded: narrowed?.expanded ?? wideBefore.expanded)
        expectEqual(narrowAfter.steady < wideBefore.steady && narrowAfter.expanded < wideBefore.expanded, true, "宽度: 套极简确实压窄了")
        let narrowDraft = NotchUnsavedPresetDraft.remembering(custom, widthsBefore: wideBefore, widthsAfter: narrowAfter)
        expectEqual(narrowDraft.widthsToRestore(current: narrowAfter), wideBefore, "宽度: 从极简恢复之前的自定义,宽度回到套用前")
        expectEqual(NotchUnsavedPresetDraft.decode(narrowDraft.encodedJSON())?.widthsToRestore(current: narrowAfter), wideBefore,
                    "宽度: 压窄的草稿往返后照样恢复")
        expectEqual(narrowDraft.widthsToRestore(current: W(steady: 260, expanded: 582)) == nil, true,
                    "宽度: 套极简后手调过宽度,恢复时不动手调的值")

        // 自定义 300/650 套默认:平时不动、展开改成 582;恢复之前的自定义连展开宽度回到 650(草稿往返后照样)。
        let start = W(steady: 300, expanded: 650)
        let afterDefault = preset("builtin-default").applyOutcome(current: custom, widths: start, remembered: nil, rules: rules)
            .resultingWidths(current: start)
        expectEqual(afterDefault, W(steady: 300, expanded: 582), "宽度: 自定义 300/650 套默认,平时不动、展开 582")
        let defaultDraft = NotchUnsavedPresetDraft.remembering(custom, widthsBefore: start, widthsAfter: afterDefault)
        for d in [defaultDraft, NotchUnsavedPresetDraft.decode(defaultDraft.encodedJSON())] {
            expectEqual(d?.restoreOutcome(current: preset("builtin-default"), widths: afterDefault, rules: rules)
                            .resultingWidths(current: afterDefault), start,
                        "宽度: 恢复之前的自定义,展开宽度连平时宽度回到 300/650")
        }
    }

    // ---- 极简压窄前的平时宽度:换回不压窄的预设时先回到它,展开宽度照套的那套 ----
    do {
        let full = preset("builtin-full")
        let minimal = preset("builtin-minimal")
        let mine = W(steady: 480, expanded: 650)
        let toMinimal = minimal.widthPlan(current: mine, remembered: nil)
        expectEqual(toMinimal.widths, W(steady: 200, expanded: 582), "压窄前: 480/650 套极简,平时压到 200、展开 582")
        expectEqual(toMinimal.remember, NotchNarrowedWidths(before: mine, narrowed: W(steady: 200, expanded: 582)),
                    "压窄前: 套极简记下压之前的宽度")
        let narrowed = toMinimal.widths ?? mine
        let back = full.widthPlan(current: narrowed, remembered: toMinimal.remember)
        expectEqual(back.widths, W(steady: 480, expanded: 582), "压窄前: 极简 → 完整,平时回到 480、展开 582")
        expectEqual(back.remember == nil, true, "压窄前: 回到之后清掉记录")
        expectEqual(preset("builtin-default").widthPlan(current: narrowed, remembered: toMinimal.remember).widths,
                    W(steady: 480, expanded: 582), "压窄前: 极简 → 默认,平时回到原值、展开 582")
        expectEqual(preset("builtin-flush").widthPlan(current: narrowed, remembered: toMinimal.remember).widths,
                    W(steady: 480, expanded: 582), "压窄前: 换回贴顶先回到 480,够贴顶的最小宽度就不再抬")
        let fromSmall = minimal.widthPlan(current: W(steady: 300, expanded: 500), remembered: nil)
        expectEqual(preset("builtin-flush").widthPlan(current: fromSmall.widths ?? W(steady: 0, expanded: 0),
                                                     remembered: fromSmall.remember).widths,
                    W(steady: 480, expanded: 582), "压窄前: 平时回到 300 再按贴顶的最小宽度抬到 480")
        let again = minimal.widthPlan(current: narrowed, remembered: toMinimal.remember)
        expectEqual(again.widths == nil && again.remember == toMinimal.remember, true, "压窄前: 再套一次极简宽度不动、记录原样留着")
        let tuned = W(steady: 260, expanded: 582)
        let afterTune = full.widthPlan(current: tuned, remembered: toMinimal.remember)
        expectEqual(afterTune.widths == nil && afterTune.remember == nil, true, "压窄前: 套极简后手调过平时宽度,记下的值不再生效、清掉")
        let tunedMinimal = minimal.widthPlan(current: tuned, remembered: toMinimal.remember)
        expectEqual(tunedMinimal.remember?.before, tuned, "压窄前: 手调后再套极简,从手调的值重新记")
        expectEqual(full.widthPlan(current: W(steady: 200, expanded: 700), remembered: toMinimal.remember).widths,
                    W(steady: 480, expanded: 582), "压窄前: 记录只管平时宽度,只调过展开宽度照样回去")
        let oldRecord = NotchNarrowedWidths(before: W(steady: 480, expanded: 560), narrowed: W(steady: 200, expanded: 400))
        expectEqual(preset("builtin-default").widthPlan(current: W(steady: 200, expanded: 582), remembered: oldRecord).widths,
                    W(steady: 480, expanded: 582), "压窄前: 老记录展开那半边对不上,平时宽度照样回去")
        let narrowAlready = minimal.widthPlan(current: W(steady: 200, expanded: 582), remembered: nil)
        expectEqual(narrowAlready.widths == nil && narrowAlready.remember == nil, true, "压窄前: 没压窄就不记")
        let expandedOnly = minimal.widthPlan(current: W(steady: 200, expanded: 400), remembered: nil)
        expectEqual(expandedOnly.widths == W(steady: 200, expanded: 582) && expandedOnly.remember == nil, true,
                    "压窄前: 只改了展开宽度不算压窄、不记")
        expectEqual(full.widthPlan(current: W(steady: 480, expanded: 582), remembered: nil).widths == nil
                    && full.widthPlan(current: W(steady: 480, expanded: 582), remembered: nil).remember == nil, true,
                    "压窄前: 没有记录、展开已是 582 时完整不碰宽度")
        var saved = full
        saved.id = "mine"
        saved.fixedExpandedWidth = nil
        expectEqual(saved.widthPlan(current: W(steady: 200, expanded: 700), remembered: toMinimal.remember).widths,
                    W(steady: 480, expanded: 700), "压窄前: 换回我的预设,平时宽度回去、展开宽度不动")
        expectEqual(NotchNarrowedWidths.decode(toMinimal.remember?.encodedJSON()), toMinimal.remember, "压窄前: 记录往返")
        expectEqual(NotchNarrowedWidths.decode("坏的") == nil && NotchNarrowedWidths.decode(nil) == nil, true, "压窄前: 坏记录当没有")
    }

    // ---- 我的预设存取 ----
    do {
        var mine = preset("builtin-full")
        mine.id = "mine-1"
        mine.name = "夜里"
        mine.minSteadyWidth = nil
        mine.maxSteadyWidth = nil
        mine.fixedExpandedWidth = nil
        mine.lyricsColor = .custom
        let json = NotchStylePreset.encodeList([mine])
        expectEqual(NotchStylePreset.decodeList(json), [mine], "存取: 编码再解码原样回来")
        expectEqual(json.contains("SteadyWidth") || json.contains("ExpandedWidth"), false, "存取: 建议宽度不存盘")
        var minimalCopy = preset("builtin-minimal")
        minimalCopy.id = "mine-2"
        expectEqual(NotchStylePreset.decodeOne(minimalCopy.encodedJSON()).map { $0.maxSteadyWidth == nil && $0.fixedExpandedWidth == nil },
                    true,
                    "存取: 照极简存的我的预设不带建议宽度")
        let old = #"[{"id":"o","name":"旧","cardStyle":"solidBlack","secondaryLine":"bogus","expandedLyricListLines":6}]"#
        let decoded = NotchStylePreset.decodeList(old)
        var expected = NotchStylePreset.factoryDefault
        expected.id = "o"
        expected.name = "旧"
        expected.cardStyle = "solidBlack"
        expected.expandedLyricListLines = 5
        expectEqual(decoded, [expected], "存取: 老 JSON 缺字段按出厂补,认不出的取值按出厂,行数夹到合法档")
        expectEqual(NotchStylePreset.decodeList("not json"), [], "存取: 整份坏了是空数组")
        expectEqual(NotchStylePreset.decodeList(nil), [], "存取: 没存过是空数组")
        expectEqual(NotchStylePreset.decodeOne(mine.encodedJSON()), mine, "存取: 之前的自定义单份往返")
    }

    // ---- 老用户升级:零写入,现算认得出 ----
    do {
        expectEqual(NotchStylePreset.firstMatch(for: NotchStylePreset.factoryDefault, in: builtIns, rules: rules)?.id, "builtin-default",
                    "迁移: 从没动过灵动岛设置的认成「默认」")
        // 副行出厂是「下一句」(05 章决策 201):没存过这个键的是两行、认成「默认」;存着「不显示」的报「自定义」。
        var oneLine = NotchStylePreset.factoryDefault
        oneLine.secondaryLine = .off
        expectEqual(NotchStylePreset.firstMatch(for: oneLine, in: builtIns, rules: rules) == nil, true,
                    "迁移: 出厂基础上关掉副行的是自定义")
        // 一份真实在用的灵动岛配置(老 JSON 的样子,字段齐全):封面色、两耳歌词靠外、副行译文、歌词行封面、展开 3 行带封面,
        // 其余出厂,宽 496 / 582。
        let author = NotchStylePreset.decodeOne(#"{"id":"u","name":"","cardStyle":"coverArt","expandedCardStyle":"coverArt","cornerRadius":-1,"expandedCornerRadius":-1,"showsProgressLine":true,"progressLineStyle":"ears","showLyrics":true,"lyricsInTopRow":false,"leftEar":"lyrics","rightEar":"lyrics","showsEqualizer":true,"equalizerEar":"right","earLyricsAlignment":"outer","lyricsAlignment":"automatic","lyricsColor":"accent","lyricsKaraoke":true,"secondaryLine":"translation","secondaryFallback":"nextLine","lyricRowShowsArtwork":true,"lyricRowArtworkPosition":"right","fadeLyricRowOnHover":false,"expandedShowsNextLine":true,"expandedLyricList":true,"expandedLyricListLines":3,"expandedShowsControls":true,"expandedShowsLyricsOffset":true,"expandedShowsQuickActions":true,"expandedShowsArtwork":true,"expandedShowsTrackTitle":true,"expandedShowsArtist":true,"expandedShowsAlbum":true,"collapsesWhenPaused":false,"collapseLyricsWhenNoLyrics":false,"collapsesDuringAds":false,"showsTrackDrop":true,"listenMilestones":true}"#)
        expectEqual(author.flatMap { NotchStylePreset.firstMatch(for: $0, in: builtIns, rules: rules)?.id }, "builtin-flush",
                    "迁移: 那份真实配置认成「贴顶」")
        expectEqual(author.map { diff($0) == diff(preset("builtin-flush")) }, true, "迁移: 那份真实配置跟「贴顶」逐字段相同,套回时预设管的键一个都不写")
        expectEqual(preset("builtin-flush").appliedWidths(steady: 496, expanded: 582) == nil, true, "迁移: 套回贴顶宽度不动")
        // 另一份真实在用的配置:纯黑、圆角跟随刘海、无进度线、歌词不显示、展开 3 行,暂停 / 无歌词 / 广告时收起,展开背景跟随封面,其余出厂。
        let blackCapsule = NotchStylePreset.decodeOne(#"{"id":"b","name":"","cardStyle":"solidBlack","expandedCardStyle":"coverArt","cornerRadius":-2,"expandedCornerRadius":-1,"showsProgressLine":false,"progressLineStyle":"ears","showLyrics":false,"lyricsInTopRow":false,"leftEar":"artwork","rightEar":"none","showsEqualizer":true,"equalizerEar":"right","earLyricsAlignment":"inner","lyricsAlignment":"automatic","lyricsColor":"accent","lyricsKaraoke":false,"secondaryLine":"off","secondaryFallback":"nextLine","lyricRowShowsArtwork":false,"lyricRowArtworkPosition":"right","fadeLyricRowOnHover":false,"expandedShowsNextLine":true,"expandedLyricList":true,"expandedLyricListLines":3,"expandedShowsControls":true,"expandedShowsLyricsOffset":true,"expandedShowsQuickActions":true,"expandedShowsArtwork":false,"expandedShowsTrackTitle":true,"expandedShowsArtist":true,"expandedShowsAlbum":true,"collapsesWhenPaused":true,"collapseLyricsWhenNoLyrics":true,"collapsesDuringAds":true,"showsTrackDrop":true,"listenMilestones":true}"#)
        expectEqual(blackCapsule.flatMap { NotchStylePreset.firstMatch(for: $0, in: builtIns, rules: rules)?.id }, "builtin-minimal",
                    "迁移: 纯黑不显示歌词那份认成「极简」")
        expectEqual(blackCapsule.map { diff($0) == diff(preset("builtin-minimal")) }, true,
                    "迁移: 那份配置跟「极简」逐字段相同,套回时预设管的键一个都不写")
        // 删掉的内置(视觉 / 实用)只是 id:深链、面板下拉按 id 在现有几套里找,找不到就什么都不做;
        // 之前按它们的样子调出来的设置现在报「自定义」,存过的「我的预设」和「之前的自定义」按值存、不受影响。
        for gone in ["builtin-vivid", "builtin-handy"] {
            expectEqual(builtIns.contains { $0.id == gone }, false, "迁移: \(gone) 不再是内置")
        }
        var oldVivid = NotchStylePreset.factoryDefault
        oldVivid.leftEar = "none"
        oldVivid.lyricsAlignment = "center"
        expectEqual(NotchStylePreset.firstMatch(for: oldVivid, in: builtIns, rules: rules) == nil, true, "迁移: 照「视觉」调的设置现在是自定义")
        var savedOld = oldVivid
        savedOld.id = "builtin-vivid"
        savedOld.name = "存过的"
        expectEqual(NotchStylePreset.decodeList(NotchStylePreset.encodeList([savedOld])).first?.isBuiltIn, false,
                    "迁移: 带旧内置 id 的存档不会被当成内置")
    }

    // ---- 悬停预览:画的是点下去之后的样子(05 章决策 192) ----
    do {
        // 作者这台:完整、480 / 582。悬停六套各看一项跟「完整」不一样的值和套用后的宽度。
        let current = preset("builtin-full")
        let now = W(steady: 480, expanded: 582)
        func look(_ id: String, widths: W = now, remembered: NotchNarrowedWidths? = nil) -> (NotchStylePreset, W) {
            let p = preset(id)
            let outcome = p.applyOutcome(current: current, widths: widths, remembered: remembered, rules: rules)
            return (outcome.writesKeys ? p : current, outcome.resultingWidths(current: widths))
        }
        expectEqual(look("builtin-default").0.leftEar, "artwork", "悬停预览: 默认左耳是封面(完整是歌名)")
        expectEqual(look("builtin-default").1, now, "悬停预览: 展开已是 582、默认不碰平时宽度,画当前宽度")
        expectEqual(look("builtin-minimal").0.cardStyle, "solidBlack", "悬停预览: 极简纯黑")
        expectEqual(look("builtin-minimal").0.expandedCardStyle, "coverArt", "悬停预览: 极简展开跟随封面")
        expectEqual(look("builtin-minimal").1, W(steady: 200, expanded: 582), "悬停预览: 极简画压窄后的 200 / 582")
        for id in NotchStylePreset.BuiltInID.all {
            for e in [400.0, 482, 650] {
                expectEqual(look(id, widths: W(steady: 252, expanded: e)).1.expanded, preset(id).preservesBehavior ? e : 582, "悬停预览: \(id) 从展开 \(Int(e)) 预览展开宽度")
            }
        }
        expectEqual(look("builtin-flush").0.lyricsLocation(rules), .ears, "悬停预览: 贴顶歌词在两耳")
        expectEqual(look("builtin-flush").1, now, "悬停预览: 480 / 582 已够贴顶,宽度不动")
        expectEqual(look("builtin-flush", widths: W(steady: 300, expanded: 500)).1, W(steady: 480, expanded: 582),
                    "悬停预览: 窄的时候贴顶画抬宽后的 480 / 582")
        let fullOutcome = current.applyOutcome(current: current, widths: now, remembered: nil, rules: rules)
        expectEqual(fullOutcome.writesKeys, false, "悬停预览: 当前就是完整时一个键都不写,画的就是当前设置")
        expectEqual(look("builtin-full").0.progressLineStyle, .bottom, "悬停预览: 完整底边进度线")
        // 极简压过的宽度:悬停完整画回压之前的宽度,跟点下去一样。
        let record = NotchNarrowedWidths(before: now, narrowed: W(steady: 200, expanded: 582))
        expectEqual(look("builtin-full", widths: W(steady: 200, expanded: 582), remembered: record).1, now,
                    "悬停预览: 极简压窄过、没手调,悬停完整画回压之前的 480 / 582")
        expectEqual(fullOutcome.resultingWidths(current: W(steady: 500, expanded: 300)), W(steady: 500, expanded: 500),
                    "悬停预览: 宽度按「展开 ≥ 稳态」归一,同落盘")
        // 「之前的自定义」:先当没有压窄记录套用,宽度仍是那次改成的值才回到套用前。
        var custom = NotchStylePreset.factoryDefault
        custom.cardStyle = "darkGradient"
        let draft = NotchUnsavedPresetDraft.remembering(custom, widthsBefore: W(steady: 300, expanded: 500),
                                                        widthsAfter: W(steady: 480, expanded: 560))
        let back = draft.restoreOutcome(current: preset("builtin-flush"), widths: W(steady: 480, expanded: 560), rules: rules)
        expectEqual([back.writesKeys ? "keys" : "-", "\(back.widths.map { "\(Int($0.steady))/\(Int($0.expanded))" } ?? "nil")",
                     back.remember == nil ? "clear" : "keep"], ["keys", "300/500", "clear"],
                    "悬停预览: 之前的自定义写回那套、宽度回到套用前、清掉压窄记录")
        expectEqual(draft.restoreOutcome(current: preset("builtin-flush"), widths: W(steady: 520, expanded: 560), rules: rules).widths == nil,
                    true, "悬停预览: 手调过宽度后之前的自定义不碰宽度")
    }

    // ---- 悬停预览的时机:进卡等一下再切,离开立刻恢复,挨张看不再等 ----
    do {
        var t = NotchPresetHoverTiming()
        expectEqual(t.enter("a", at: 10), .wait("a", after: NotchPresetHoverTiming.enterDelay), "时机: 进第一张先等")
        expectEqual(t.shown == nil, true, "时机: 等的时候预览还是当前设置")
        expectEqual(t.fire("a"), true, "时机: 等够了切过去")
        expectEqual(t.shown, "a", "时机: 切到 a")
        expectEqual(t.enter("a", at: 10.3), .none, "时机: 同一张再进不重切")
        expectEqual(t.leave("a", at: 11), true, "时机: 离开立刻恢复")
        expectEqual(t.shown == nil, true, "时机: 恢复成当前设置")
        expectEqual(t.enter("b", at: 11.2), .show("b"), "时机: 刚离开一张、马上进下一张直接切")
        _ = t.leave("b", at: 12)
        expectEqual(t.enter("c", at: 12 + NotchPresetHoverTiming.warmWindow + 0.01),
                    .wait("c", after: NotchPresetHoverTiming.enterDelay), "时机: 离开久了再进又要等")
        expectEqual(t.leave("c", at: 12.6), false, "时机: 还在等就离开,预览本来没变")
        expectEqual(t.fire("c"), false, "时机: 划过去的那张等够了也不切")
        _ = t.enter("d", at: 20)
        _ = t.enter("e", at: 20.05)
        expectEqual([t.fire("d"), t.fire("e")], [false, true], "时机: 只认最后进的那张")
        expectEqual(t.clear(), true, "时机: 点了 / 浮层关了清掉,预览恢复")
        expectEqual(t.enter("f", at: 20.1), .wait("f", after: NotchPresetHoverTiming.enterDelay), "时机: 清掉之后重新等")
        expectEqual(t.clear(), false, "时机: 还没切过去时清掉,预览本来没变")
        t.show("g")
        expectEqual(t.shown, "g", "时机: 深链直接切")
        expectEqual(t.fire("f"), false, "时机: 清掉之前在等的那张不会再切")
        _ = t.leave("g", at: 30)
        _ = t.clear()
        expectEqual(t.enter("h", at: 30.1), .wait("h", after: NotchPresetHoverTiming.enterDelay),
                    "时机: 刚离开一张就清掉(浮层关了又开),下一张照样要等")
    }

    // ---- 悬停预览只写副本:偏好原样 ----
    do {
        if let standard = InMemoryUserDefaults.make() {
            standard.set(480.0, forKey: "np:notchContentWidth")
            standard.set(582.0, forKey: "np:notchExpandedContentWidth")
            standard.set("coverArt", forKey: "np:notchCardStyle")
            standard.set("title", forKey: "np:notchLeftEar")
            let before = standard.dictionaryRepresentation() as NSDictionary
            if let copy = InMemoryUserDefaults.copying(standard) {
                expectEqual(copy.string(forKey: "np:notchLeftEar"), "title", "副本: 起步跟偏好一样")
                for (key, value) in fields(preset("builtin-minimal")) { copy.set(value, forKey: "np:" + key) }
                copy.set(200.0, forKey: "np:notchContentWidth")
                copy.set(400.0, forKey: "np:notchExpandedContentWidth")
                copy.removeObject(forKey: "np:notchCardStyle")
                expectEqual(copy.double(forKey: "np:notchContentWidth"), 200, "副本: 写进副本的宽度读得回")
            } else {
                expectEqual(false, true, "副本: 造得出来")
            }
            expectEqual(standard.dictionaryRepresentation() as NSDictionary == before, true, "副本: 写副本、删副本里的键,偏好一个字没动")
        }
    }

    // ---- 试看期间不落盘:`AppSettings.withoutSaving` 用的那个落点 ----
    do {
        let stored = InMemoryUserDefaults.make()!
        stored.set(480.0, forKey: "np:notchContentWidth")
        stored.set("title", forKey: "np:notchLeftEar")
        let slot = DefaultsSlot(stored), before = stored.dictionaryRepresentation() as NSDictionary
        expectEqual(slot.current === stored, true, "不落盘: 平时存取的就是交进来的那份")
        var ran = false
        slot.withoutSaving {
            ran = true
            expectEqual(slot.current.double(forKey: "np:notchContentWidth"), 480, "不落盘: 期间照存着的起步")
            slot.current.set(200.0, forKey: "np:notchContentWidth")
            slot.current.removeObject(forKey: "np:notchLeftEar")
            expectEqual(slot.current.double(forKey: "np:notchContentWidth"), 200, "不落盘: 期间写的当场读得回")
            slot.withoutSaving { slot.current.set(1.0, forKey: "np:notchContentWidth") }
            expectEqual(slot.current.double(forKey: "np:notchContentWidth"), 200, "不落盘: 套着用也只退回外面那层")
        }
        expectEqual([ran, stored.dictionaryRepresentation() as NSDictionary == before, slot.current === stored], [true, true, true],
                    "不落盘: 期间写的、删的都没进存着的那份,结束换回来")
        slot.current.set(300.0, forKey: "np:notchContentWidth")
        expectEqual(stored.double(forKey: "np:notchContentWidth"), 300, "不落盘: 结束后照常落盘")
    }

    // ---- 跟 App 的接线(扫源码) ----
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func app(_ rel: String) -> String { (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/" + rel), encoding: .utf8)) ?? "" }
    let settings = app("Settings/AppSettings.swift")
    let presetApp = app("Settings/NotchStylePreset+App.swift")
    let coreSource = (try? String(contentsOf: sources.appendingPathComponent("LyrimuseCore/Models/NotchStylePreset.swift"),
                                  encoding: .utf8)) ?? ""
    expectEqual(settings.isEmpty || presetApp.isEmpty || coreSource.isEmpty, false, "接线: 读到了 AppSettings 和预设的 App 侧、Core 侧")

    // 预设覆盖闸:每个 `defaultNotch*` 常量要么是预设里的一项(左边是预设字段),要么在下面写明不进的名单里。
    // 新加灵动岛设置时逼着想一下进不进预设。
    let presetConstants: [String: String] = [
        "defaultNotchCardStyle": "cardStyle", "defaultNotchExpandedCardStyle": "expandedCardStyle",
        "defaultNotchCornerRadius": "cornerRadius", "defaultNotchExpandedCornerRadius": "expandedCornerRadius",
        "defaultNotchShowsProgressLine": "showsProgressLine", "defaultNotchProgressLineStyle": "progressLineStyle",
        "defaultNotchShowLyrics": "showLyrics", "defaultNotchCenteredControls": "centeredControls", "defaultNotchLyricsInTopRow": "lyricsInTopRow",
        "defaultNotchLeftEar": "leftEar", "defaultNotchRightEar": "rightEar",
        "defaultNotchShowsEqualizer": "showsEqualizer", "defaultNotchEqualizerEar": "equalizerEar",
        "defaultNotchEarLyricsAlignment": "earLyricsAlignment", "defaultNotchLyricsAlignment": "lyricsAlignment",
        "defaultNotchLyricsColor": "lyricsColor", "defaultNotchLyricsKaraoke": "lyricsKaraoke",
        "defaultNotchSecondaryLine": "secondaryLine", "defaultNotchSecondaryFallback": "secondaryFallback",
        "defaultNotchLyricRowShowsArtwork": "lyricRowShowsArtwork", "defaultNotchLyricRowArtworkPosition": "lyricRowArtworkPosition",
        "defaultNotchFadeLyricRowOnHover": "fadeLyricRowOnHover", "defaultNotchExpandedShowsNextLine": "expandedShowsNextLine",
        "defaultNotchExpandedLyricList": "expandedLyricList", "defaultNotchExpandedLyricListLines": "expandedLyricListLines",
        "defaultNotchExpandedShowsControls": "expandedShowsControls", "defaultNotchExpandedShowsLyricsOffset": "expandedShowsLyricsOffset",
        "defaultNotchExpandedShowsQuickActions": "expandedShowsQuickActions", "defaultNotchExpandedShowsArtwork": "expandedShowsArtwork",
        "defaultNotchExpandedShowsTrackTitle": "expandedShowsTrackTitle", "defaultNotchExpandedShowsArtist": "expandedShowsArtist",
        "defaultNotchExpandedShowsAlbum": "expandedShowsAlbum", "defaultNotchCollapsesWhenPaused": "collapsesWhenPaused",
        "defaultNotchCollapseLyricsWhenNoLyrics": "collapseLyricsWhenNoLyrics", "defaultNotchCollapsesDuringAds": "collapsesDuringAds",
        "defaultNotchShowsTrackDrop": "showsTrackDrop", "defaultNotchListenMilestones": "listenMilestones",
    ]
    // 不进预设的:宽度(只带建议最小 / 最大值)、屏幕(跟机器走)、字体与行高(可读性是个人的)、自定义颜色值(个人取的)、
    // 隐私和环境类(截屏 / 暂停时隐藏、全屏时隐藏、锁屏时显示、手势、音量键提示、跟随音乐跳动)。
    let excluded: Set<String> = [
        "defaultNotchContentWidth", "defaultNotchExpandedContentWidth", "defaultNotchAllScreens", "defaultNotchFollowsActiveScreen",
        "defaultNotchScreenID", "defaultNotchFontFamilyName", "defaultNotchFontWeight", "defaultNotchFontSize",
        "defaultNotchLyricRowHeight", "defaultNotchHeight", "defaultNotchTopRowHeight", "defaultNotchLyricsColorHex", "defaultNotchHideDuringScreenCapture",
        "defaultNotchHideWhenNotPlaying", "defaultNotchHideInFullScreen", "defaultNotchShowOnLockScreen", "defaultNotchGestures",
        "defaultNotchVolumeBannerForVolumeKeys", "defaultNotchEqualizerFollowsAudio",
        "defaultNotchInlineHeader", // 同一套展开布局适用于居中控制和居中歌词，切预设保留选择。
        "defaultNotchGlassStyle", // 玻璃模糊程度跟随个人偏好。
    ]
    var declared: [String: String] = [:]
    for m in settings.matches(of: #/static let (defaultNotch\w+)(?:\s*:\s*[^=\n]+)?\s*=\s*([^\n]+)/#) {
        declared[String(m.1)] = String(m.2).trimmingCharacters(in: .whitespaces)
    }
    expectEqual(declared.count > 40, true, "预设覆盖闸: 扫到了灵动岛默认值常量(\(declared.count) 个)")
    expectEqual(declared.keys.filter { presetConstants[$0] == nil && !excluded.contains($0) }.sorted(), [],
                "预设覆盖闸: 每个灵动岛默认值常量要么进预设、要么写明不进")
    expectEqual(Set(presetConstants.values).count, fields(NotchStylePreset.factoryDefault).count, "预设覆盖闸: 37 个字段都对上了常量")
    expectEqual(presetConstants.keys.filter { declared[$0] == nil }.sorted() + excluded.filter { declared[$0] == nil }.sorted(), [],
                "预设覆盖闸: 名单里的常量都还在")

    // 「默认」跟 App 的出厂值逐项一致:常量右边是 `类型.值`、字面量,或 Core 里的几个常量。
    let coreValues = [
        "NotchOutline.defaultRadiusSetting": "\(NotchOutline.defaultRadiusSetting)",
        "NotchExpandedMetrics.defaultLyricListLineCount": "\(NotchExpandedMetrics.defaultLyricListLineCount)",
        "NotchEarLyricsAlignment.default": NotchEarLyricsAlignment.default.rawValue,
    ]
    let factory = fields(NotchStylePreset.factoryDefault)
    var mismatched: [String] = []
    for (constant, field) in presetConstants {
        guard let rhs = declared[constant] else { continue }
        let appValue: String
        if let core = coreValues[rhs] {
            appValue = core
        } else if rhs == "true" || rhs == "false" {
            appValue = rhs == "true" ? "1" : "0"
        } else if rhs == "nil" {
            appValue = "nil"
        } else {
            appValue = String(rhs.split(separator: ".").last ?? "")
        }
        let presetValue = factory[field] ?? "nil"
        let same = presetValue == appValue || Double(presetValue).map { $0 == Double(appValue) } == true
        if !same { mismatched.append("\(constant)=\(rhs) 预设=\(presetValue)") }
    }
    expectEqual(mismatched.sorted(), [], "预设: 「默认」跟 AppSettings.defaultNotch* 逐项一致")

    // 示意卡宽窄:按出厂宽度套用后的稳态宽画,极简 < 默认 = 完整 < 贴顶;卡片读的就是这个函数和出厂宽度常量。
    let factorySteady = declared["defaultNotchContentWidth"].flatMap(Double.init) ?? 0
    let factoryExpanded = declared["defaultNotchExpandedContentWidth"].flatMap(Double.init) ?? 0
    expectEqual(factorySteady > 0 && factoryExpanded > factorySteady, true, "示意卡: 读到了出厂宽度")
    for tile in [116.0, 160.0] {
        let cards = builtIns.map { $0.thumbnailCardWidth(tileWidth: tile, minCard: 62, factorySteady: factorySteady,
                                                          factoryExpanded: factoryExpanded) }
        expectEqual(cards[1] < cards[0] && cards[0] == cards[3] && cards[3] < cards[2], true,
                    "示意卡: 格宽 \(Int(tile)) 时 极简 < 默认 = 完整 < 贴顶(\(cards.map { Int($0) }))")
        expectEqual(cards[0], NotchStylePreset.thumbnailFactoryCardWidth, "示意卡: 默认画成出厂那张的宽")
        expectEqual(cards.allSatisfy { $0 >= 62 && $0 <= tile - 8 }, true, "示意卡: 夹在最窄和格宽之间")
    }
    var savedCard = preset("builtin-full")
    savedCard.id = "mine"
    expectEqual(savedCard.thumbnailCardWidth(tileWidth: 116, minCard: 62, factorySteady: factorySteady, factoryExpanded: factoryExpanded),
                NotchStylePreset.thumbnailFactoryCardWidth, "示意卡: 我的预设画成出厂那么宽")
    let thumbnail = app("UI/NotchPresetSettingsRows.swift")
    expectEqual(sourceHas(thumbnail, "let cardWidth = CGFloat(preset.thumbnailCardWidth(")
                && sourceHas(thumbnail, "factorySteady: AppSettings.defaultNotchContentWidth, factoryExpanded: AppSettings.defaultNotchExpandedContentWidth))")
                && !thumbnail.contains("minSteadyWidth"), true, "示意卡: 宽窄按出厂宽度套用后的稳态宽画")
    expectEqual(sourceHas(settings, "static let defaultNotchSecondaryLine = LyricSecondaryLine.nextLine")
                && sourceHas(settings, "static let defaultTouchBarSecondaryLine = LyricSecondaryLine.nextLine"), true,
                "预设: 灵动岛、触控栏的副行默认下一句")
    // 菜单栏副行默认下一句,只影响没存过这个键的配置:存过的照读(见 06 章决策 130)。
    expectEqual(sourceHas(settings, "static let defaultMenuBarSecondaryLine = LyricSecondaryLine.nextLine")
                && sourceHas(settings, "menuBarSecondaryLine = defaults.string(forKey: Keys.menuBarSecondaryLine)\n.flatMap(LyricSecondaryLine.init(rawValue:)) ?? Self.defaultMenuBarSecondaryLine"), true,
                "预设: 菜单栏副行默认下一句,存过的值照读")

    // 零写入:两个新键只在用户动手时写(我的预设的 didSet、套用前记「之前的自定义」),启动时只读。
    expectEqual(sourceHas(settings, "customNotchPresets = NotchStylePreset.decodeList(defaults.string(forKey: Keys.customNotchPresetsJSON))"),
                true, "迁移: 启动时只读我的预设")
    expectEqual(sourceCount(settings, "forKey: Keys.customNotchPresetsJSON)"), 2, "迁移: 我的预设只在 didSet 里写、init 里读")
    expectEqual(sourceCount(presetApp, "UserDefaults.standard.set("), 2, "迁移: 之前的自定义、压窄前的宽度各只有一处写")
    let narrowBody = sourceBody("enum NotchWidthsBeforeNarrowing {", in: presetApp)
    expectEqual(sourceCount(narrowBody, "UserDefaults.standard.set(") == 1
                && sourceHas(narrowBody, "if UserDefaults.standard.object(forKey: key) != nil { UserDefaults.standard.removeObject(forKey: key) }")
                && sourceHas(narrowBody, "if UserDefaults.standard.string(forKey: key) != json { UserDefaults.standard.set(json, forKey: key) }"),
                true, "迁移: 压窄前的宽度没变不写、没有不删")
    // 套用:已经对得上这一套就一个键都不写(「同上」不会被写成显式值);对不上才逐项判等再写、清两耳 / 不显示的记忆;
    // 宽度两种情况都按建议值抬或压、走编辑台唯一的落盘路径。
    let applyBody = sourceBody("func apply(to s: AppSettings) {", in: presetApp)
    let commitBody = sourceBody("fileprivate func commit(_ outcome: NotchPresetOutcome, to s: AppSettings) {", in: presetApp)
    let writeBody = sourceBody("fileprivate func writeKeys(to s: AppSettings) {", in: presetApp)
    expectEqual(sourceHas(applyBody, "commit(applyOutcome(current: NotchStylePreset.current(s), widths: UnsavedNotchPresetSnapshot.widths(s),\n remembered: NotchWidthsBeforeNarrowing.load(), rules: NotchStylePreset.earRules), to: s)")
                && sourceHas(commitBody, "if outcome.writesKeys { writeKeys(to: s) }\n NotchWidthsBeforeNarrowing.save(outcome.remember)\n if let widths = outcome.widths {\n NotchEditorStage.commitWidths(steady: widths.steady, expanded: widths.expanded)")
                && sourceHas(coreSource, "return NotchPresetOutcome(writesKeys: !matches(current, rules: rules), widths: plan.widths, remember: plan.remember)")
                && !applyBody.contains("set(\\.notch"), true, "套用: 对得上这一套时一个键都不写,宽度照样按建议值改")
    let batch = DeferredRecomputeBatch<Box>()
    let a = Box(1), b = Box(2)
    var log: [String] = []
    expectEqual(batch.deferIfBatching(a), false, "批量几何: 不在批量里照常算")
    batch.run(prepare: { log.append("prepare") }, {
        log.append("body")
        expectEqual(batch.deferIfBatching(a) && batch.deferIfBatching(b) && batch.deferIfBatching(a), true, "批量几何: 批量期间只登记")
        batch.run(prepare: { log.append("prepare-inner") }, {
            log.append("inner")
            _ = batch.deferIfBatching(b)
        }, flush: { log.append("flush-inner-\($0.id)") })
        log.append("after-inner")
    }, flush: { log.append("flush-\($0.id)") })
    expectEqual(Array(log.prefix(4)), ["prepare", "body", "inner", "after-inner"], "批量几何: 先撑宽再写,嵌套的不再撑、不提前算")
    expectEqual(log.dropFirst(4).sorted(), ["flush-1", "flush-2"], "批量几何: 最外层结束时每个只算一次")
    expectEqual(batch.depth == 0 && batch.deferIfBatching(a) == false, true, "批量几何: 结束后照常算")
    var flushedAfterRelease: [Int] = []
    do {
        var gone: Box? = Box(3)
        batch.run(prepare: {}, { _ = batch.deferIfBatching(gone!); gone = nil }, flush: { flushedAfterRelease.append($0.id) })
    }
    expectEqual(flushedAfterRelease, [], "批量几何: 中途释放的实例不再算")
    let current = CGRect(x: 511, y: 674, width: 448, height: 249)
    expectEqual(NotchWindowWidenAhead.frame(current: current, centerX: 735, expandedWidth: 582, margin: 24),
                CGRect(x: 420, y: 674, width: 630, height: 249), "先撑宽: 宽 = 展开宽 + 两侧余量,水平中心、高度、底边不动")
    expectEqual(NotchWindowWidenAhead.frame(current: current, centerX: 735.25, expandedWidth: 581.5, margin: 24),
                CGRect(x: 420, y: 674, width: 630, height: 249), "先撑宽: 取整同几何重算(原点向下、宽向上)")
    expectEqual([NotchWindowWidenAhead.frame(current: current, centerX: 735, expandedWidth: 400, margin: 24),
                 NotchWindowWidenAhead.frame(current: current, centerX: 735, expandedWidth: 200, margin: 24),
                 NotchWindowWidenAhead.frame(current: current, centerX: 900, expandedWidth: 582, margin: 24)],
                [nil, nil, nil], "先撑宽: 一样宽、变窄、不在原地都不动")
    let ctrl = app("UI/NotchLyricsWindowController.swift")
    let recompute = sourceBody("private func recomputeGeometry(animate: Bool) {", in: ctrl)
    let batching = sourceBody("static func batchingGeometry(expandedWidth: CGFloat, _ body: () -> Void) {", in: ctrl)
    let widen = sourceBody("private func widenWindowAhead(expandedWidth: CGFloat) {", in: ctrl)
    let deferAt = recompute.range(of: "if Self.geometryBatch.deferIfBatching(self) { return }")
    let computeAt = recompute.range(of: "guard let window, let screen = resolvedScreen() else { return }")
    expectEqual([deferAt != nil && computeAt != nil && deferAt!.upperBound <= computeAt!.lowerBound,
                 sourceHas(batching, "for controller in liveControllers.allObjects { controller.widenWindowAhead(expandedWidth: expandedWidth) }"),
                 sourceHas(batching, "}, body, flush: { $0.recomputeGeometry(animate: false) })"),
                 sourceHas(ctrl, "self.init(window: panel)\n Self.liveControllers.add(self)"),
                 sourceHas(widen, "expandedWidth: max(expandedWidth, expandedCardWidth),"),
                 sourceHas(widen, "window.setFrame(frame, display: true)\n hostingView?.frame = NSRect(origin: .zero, size: frame.size)\n hostingView?.layoutSubtreeIfNeeded()"),
                 !widen.contains("animate: true")],
                Array(repeating: true, count: 7), "批量几何: 重算先看批量、开头逐个实例先撑宽、结束各算一次、撑宽当场排版不带动画")
    let batchAt = commitBody.range(of: "NotchLyricsWindowController.batchingGeometry(expandedWidth: CGFloat(max(after.steady, after.expanded))) {")
    let writeAt = commitBody.range(of: "if outcome.writesKeys { writeKeys(to: s) }")
    let widthAt = commitBody.range(of: "NotchEditorStage.commitWidths(steady: widths.steady, expanded: widths.expanded)")
    expectEqual(batchAt != nil && writeAt != nil && widthAt != nil
                && batchAt!.upperBound <= writeAt!.lowerBound && writeAt!.lowerBound < widthAt!.lowerBound
                && sourceHas(commitBody, "let after = outcome.resultingWidths(current: UnsavedNotchPresetSnapshot.widths(s))")
                && sourceHas(sourceBody("NotchLyricsWindowController.batchingGeometry(expandedWidth: CGFloat(max(after.steady, after.expanded))) {", in: commitBody),
                             "NotchEditorStage.commitWidths(steady: widths.steady, expanded: widths.expanded)")
                && sourceCount(presetApp, "NotchLyricsWindowController.batchingGeometry(") == 2, true,
                "批量几何: 套用和恢复之前的自定义(都走 commit)、调试临时换布局整组键和宽度包在批量里,按写完的展开宽先撑宽")
    expectEqual(sourceHas(writeBody, "if s[keyPath: keyPath] != value { s[keyPath: keyPath] = value }")
                && sourceHas(writeBody, "if s.notchEarsBeforeEarLyrics != nil { s.notchEarsBeforeEarLyrics = nil }")
                && sourceHas(writeBody, "if s.notchLyricsBeforeHidden != nil { s.notchLyricsBeforeHidden = nil }"), true,
                "套用: 判等再写、清记忆")
    expectEqual(sourceCount(writeBody, "set(\\.notch"), 37, "套用: 37 个键都写到")
    // 「之前的自定义」:套用之后连同前后宽度记一份;恢复按草稿的宽度规则写回,卡片和深链同一条路。
    let keepBody = sourceBody("static func keeping(_ s: AppSettings, _ body: () -> Void) {", in: presetApp)
    let applyAt = keepBody.range(of: "        body()\n")
    let saveAt = keepBody.range(of: "save(.remembering(unsaved, widthsBefore: widthsBefore,")
    expectEqual(applyAt != nil && saveAt != nil && applyAt!.lowerBound < saveAt!.lowerBound
                && sourceHas(keepBody, "let widthsBefore = widths(s)")
                && sourceHas(sourceBody("func applyKeepingUnsaved(to s: AppSettings) {", in: presetApp), "UnsavedNotchPresetSnapshot.keeping(s) { apply(to: s) }"), true,
                "之前的自定义: 套用前记下宽度、套用后连同抬上去的宽度一起存")
    let restoreBody = sourceBody("static func restore(_ s: AppSettings) {", in: presetApp)
    expectEqual(sourceHas(restoreBody, "draft.preset.commit(draft.restoreOutcome(current: NotchStylePreset.current(s), widths: widths(s),")
                && sourceHas(coreSource, "var outcome = preset.applyOutcome(current: current, widths: widths, remembered: nil, rules: rules)\n if let back = widthsToRestore(current: widths) { outcome.widths = back }"),
                true, "之前的自定义: 当没有压窄记录那样套用(记录随之清掉),恢复时宽度仍是改成的值才写回")
    // 套用的入口都先留「之前的自定义」:浮层 / 抽屉、面板下拉、深链。
    let rows = app("UI/NotchPresetSettingsRows.swift")
    let panel = app("MenuBar/MenuBarPanelQuickSettings.swift")
    let debug = app("Settings/DebugDeepLinks.swift")
    expectEqual(sourceHas(rows, "alignment: .top), count: NotchStylePreset.BuiltInID.all.count)"), true, "浮层: 内置几套就一行几张,一行排完")
    expectEqual(sourceCount(rows, ".applyKeepingUnsaved(to: settings)") == 2
                && sourceHas(panel, "presets.first(where: { $0.id == id })?.applyKeepingUnsaved(to: settings)")
                && sourceHas(debug, "preset.applyKeepingUnsaved(to: settings)"), true, "套用: 内置、我的预设、面板、深链都先留存手调设置")
    // 首启引导「选择灵动岛样式」:点卡同样走 applyKeepingUnsaved,「之前的自定义」走带宽度的恢复(14 章决策 267)。
    let onboarding = app("OnboardingView.swift")
    let notchStep = sourceBody("private var notchStyleStep: some View {", in: onboarding)
    expectEqual([sourceHas(notchStep, "ForEach(NotchStylePreset.builtInPresets) { preset in"),
                 sourceHas(notchStep, "preset.applyKeepingUnsaved(to: settings)"),
                 sourceHas(notchStep, "let previous = UnsavedNotchPresetSnapshot.onboardingCard(settings)"),
                 sourceHas(notchStep, "if !previous.isCurrent { UnsavedNotchPresetSnapshot.restore(settings) }"),
                 !onboarding.contains(".apply(to: settings)") && !onboarding.contains("snapshot.apply("),
                 sourceHas(presetApp, "NotchStylePreset.previousCustomCard(snapshot: load(), current: NotchStylePreset.current(s), known: NotchStylePreset.known(s),")],
                Array(repeating: true, count: 6), "引导: 点卡走 applyKeepingUnsaved,之前的自定义按同一份草稿判出没、走带宽度的恢复")
    expectEqual(sourceHas(rows, "restore: { _ in UnsavedNotchPresetSnapshot.restore(settings) }")
                && sourceHas(debug, "} else if restore, UnsavedNotchPresetSnapshot.restorable(settings) != nil {\n UnsavedNotchPresetSnapshot.restore(settings)")
                && !rows.contains("snapshot.apply(to: settings)") && !debug.contains("snapshot.apply(to: settings)"), true,
                "之前的自定义: 卡片和深链都走带宽度的恢复")
    // 悬停预览的接线:卡片报进出、点了清掉,浮层收起清掉;预览 chrome、NotchPlayback、多行歌词读换得掉的那份设置;
    // 造副本不写偏好(05 章决策 192)。
    let hoverSrc = app("UI/NotchPresetHoverPreview.swift")
    let chromeSrc = app("UI/NotchPreviewChrome.swift")
    let playbackSrc = app("UI/NotchPlayback.swift")
    let listSrc = app("UI/NotchExpandedLyricList.swift")
    let stageSrc = app("UI/NotchEditorStage.swift")
    let previewBody = sourceBody("fileprivate func previewLook(_ s: AppSettings, outcome: NotchPresetOutcome) -> AppSettings? {", in: presetApp)
    expectEqual([sourceHas(previewBody, "guard let copy = s.previewCopy() else { return nil }\n if outcome.writesKeys { writeKeys(to: copy) }"),
                 sourceHas(previewBody, "NotchEditorStage.commitWidths(steady: widths.steady, expanded: widths.expanded, to: copy)"),
                 !previewBody.contains("NotchWidthsBeforeNarrowing.save") && !previewBody.contains("writeKeys(to: s)"),
                 sourceHas(settings, "InMemoryUserDefaults.copying(defaults).map { AppSettings(defaults: $0) }"),
                 sourceHas(settings, "if defaults === UserDefaults.standard { ConfigPortability.pruneObsoleteDefaults() }"),
                 !hoverSrc.contains("UserDefaults") && !hoverSrc.contains("commitWidths") && !hoverSrc.contains("applyKeepingUnsaved")],
                Array(repeating: true, count: 6), "悬停预览: 只写不落盘的副本,不记压窄、不写偏好、不套用")
    // 真窗口临时换布局(`debug/notch-look`):从存着的设置算起,抄进来时不落盘,每一项灵动岛设置要么跟着换回来、要么在不动的名单里。
    let tryout = sourceBody("enum NotchLookTryout {", in: presetApp)
    expectEqual([sourceHas(tryout, "guard let stored = settings.previewCopy() else { return false }"),
                 sourceHas(tryout, "preset.previewLook(stored)"),
                 sourceHas(tryout, "s.withoutSaving {\n NotchStylePreset.current(look).writeKeys(to: s)"),
                 !tryout.contains("UserDefaults") && !tryout.contains("NotchWidthsBeforeNarrowing") && !tryout.contains("applyKeepingUnsaved"),
                 sourceHas(settings, "private let defaultsSlot: DefaultsSlot\n private var defaults: UserDefaults { defaultsSlot.current }"),
                 sourceHas(sourceBody("func withoutSaving(_ body: () -> Void) {", in: settings), "defaultsSlot.withoutSaving(body)"),
                 sourceHas(debug, "if NotchLookTryout.shown != nil { NotchLookTryout.show(NotchLookTryout.saved, lyrics: nil, width: nil) }")],
                Array(repeating: true, count: 7), "临时换布局: 不写偏好,每次从存着的设置算起,debug/restore 换回来")
    let published = settings.components(separatedBy: "\n").compactMap { line -> String? in
        guard let range = line.range(of: "    @Published var notch"), range.lowerBound == line.startIndex else { return nil }
        return "notch" + line[range.upperBound...].prefix { $0.isLetter || $0.isNumber }
    }
    let writer = sourceBody("fileprivate func writeKeys(to s: AppSettings) {", in: presetApp)
    let missing = published.filter { name in
        name != "notchOverlayEnabled" && !writer.contains("set(\\.\(name),") && !tryout.contains("set(\\.\(name))")
            && !tryout.contains("look.\(name)")
    }
    expectEqual([published.count > 50, missing.isEmpty], [true, true], "临时换布局: 漏抄的灵动岛设置 \(missing)")
    expectEqual([sourceHas(rows, "Button {\n action()\n NotchPresetHoverPreview.shared.clear()\n } label: {"),
                 sourceHas(rows, "if let previewID { NotchPresetHoverPreview.shared.hover(previewID, inside: inside) }"),
                 sourceHas(rows, "help: NotchStylePreset.builtInHelp(preset.id), previewID: preset.id) {"),
                 sourceHas(rows, "if preset.id == restorable?.id { return NotchPresetHoverPreview.restoreID }"),
                 sourceHas(rows, ".onDisappear { NotchPresetHoverPreview.shared.clear() }"),
                 sourceHas(stageSrc, "if newValue != .preset { NotchPresetHoverPreview.shared.clear() }")],
                Array(repeating: true, count: 6), "悬停预览: 六套内置、我的预设、之前的自定义都能预览;点卡片、浮层收起都清掉")
    expectEqual([sourceHas(rows, "NotchPresetHoverPreview.shared.hover(previewID, inside: inside)"),
                 sourceHas(debug, "case let .notchPresetPointer(target, inside):\n // 跟卡片 onHover 调同一个入口,别改成 show(_:):那条不走时机。\n NotchPresetHoverPreview.shared.hover(target, inside: inside)"),
                 sourceCount(hoverSrc, "func hover(") == 1],
                Array(repeating: true, count: 3), "悬停预览: 模拟进出的深链跟卡片 onHover 调同一个 hover(_:inside:)")
    expectEqual([sourceCount(chromeSrc, "AppSettings.shared.notch"), sourceCount(chromeSrc, "AppSettings.shared.$")], [0, 2],
                "悬停预览: 预览 chrome 读设置一律经 `settings`(只有跟屏幕的两条订阅读 AppSettings.shared)")
    expectEqual([sourceHas(chromeSrc, "let next = look ?? AppSettings.shared\n guard next !== settings else { return }"),
                 sourceHas(chromeSrc, "settings = next\n observe(next)\n settingsSubject.send(next)"),
                 !sourceBody("private func bindPlayback() {", in: playbackSrc).contains("AppSettings"),
                 sourceHas(playbackSrc, "settingsSource = settings.sink { [weak self] in self?.bindSettings($0) }"),
                 !playbackSrc.contains("AppSettings.shared.$"),
                 sourceHas(listSrc, "settingsSource = settings.sink { [weak self] in self?.bindSettings($0) }"),
                 !listSrc.contains("AppSettings.shared.$"),
                 sourceHas(app("UI/NotchLyricsView.swift"), "NotchPlayback(gate: controller.feedGate, settings: controller.lookSettingsChanges)"),
                 sourceHas(app("UI/NotchLyricsView.swift"), "NotchExpandedLyricList(tint: lyricListTint, bannerTint: accentOrWhite, gate: controller.feedGate,\nsettings: controller.lookSettingsChanges)"),
                 sourceHas(app("UI/NotchCornerLive.swift"), "NotchOutline.cornerProfile(collapsedSetting: cornerOverride?.collapsed ?? live.collapsed,"),
                 sourceHas(app("UI/NotchChromeSource.swift"), "notchOffset: cardOffset, cornerOverride: cornerOverride, floating: island.floats)")],
                Array(repeating: true, count: 11), "悬停预览: 换一份设置时卡片各块(chrome、NotchPlayback、多行歌词、圆角)一起换,清掉回到当前设置")
    expectEqual([sourceHas(stageSrc, "private var steadyCardWidth: CGFloat {\n chrome.steadyWidth(base: CGFloat(drawnBaseWidth))"),
                 sourceHas(stageSrc, "expandedSetting: CGFloat(drawnExpandedBaseWidth))"),
                 sourceHas(stageSrc, "lower: baseWidth, upper: expandedBaseWidth,"),
                 sourceHas(stageSrc, "StableReadout(text: heldWidthText ?? widthValueText,"),
                 sourceHas(stageSrc, ".opacity(chrome.previewsPreset ? 0.4 : 1)\n .allowsHitTesting(!chrome.previewsPreset)"),
                 sourceHas(stageSrc, "withAnimation(reduceMotion ? nil : Self.presetPreviewAnimation) { chrome.setLook(look) }")],
                Array(repeating: true, count: 6), "悬停预览: 卡片按套用后的宽度画,调整条留在设置值上淡下去,沿弹簧切换")
    // 「我的…」(悬浮歌词主题共用):命名框开着时套了别的预设就收起,存新的、用当前覆盖都只在对不上任何一套时做。
    let library = app("UI/PresetLibrarySection.swift")
    expectEqual([sourceHas(library, ".onChange(of: isUnsaved) { _, unsaved in\n if !unsaved, editing == .naming { editing = .none }"),
                 sourceHas(library, "guard isUnsaved, !name.isEmpty else { return }"),
                 sourceHas(library, "guard isUnsaved, let index = saved.firstIndex(where: { $0.id == id }) else { return }"),
                 sourceHas(library, "Button(texts.overwrite, systemImage: \"square.and.arrow.down\") { overwrite(item.id) }\n .disabled(!isUnsaved)"),
                 sourceHas(debug, "} else if let save, NotchStylePreset.currentMatch(settings) == nil {")],
                Array(repeating: true, count: 5), "我的预设: 当前已是某一套时不存重复副本(命名框收起、保存和覆盖都拦,深链同)")
    // 设置页「歌词行」组、工具栏摘要、面板快捷设置的显隐走 `NotchLyricLookReach`,跟判等同一份。
    let lyricRows = sourceBody("struct NotchLyricRowSettingsRows: View", in: app("SettingsView.swift"))
    let stageSource = app("UI/NotchEditorStage.swift")
    let summary = sourceBody("private var lyricRowSummary: String {", in: stageSource)
    let quick = panel.components(separatedBy: "row(L10n.t(\"预设\")) { PanelNotchPresetMenu() }").dropFirst().first?
        .components(separatedBy: "case .surface(.menuBar):").first ?? ""
    expectEqual([sourceHas(settings, "hasEarLyrics: notchLeftEar.earLyric != nil || notchRightEar.earLyric != nil,\n expandedLyricList: notchExpandedLyricList)"),
                 sourceHas(lyricRows, "let reach = settings.notchLyricLookReach"),
                 !lyricRows.contains("location != .hidden") && !lyricRows.contains("location == .lyricRow"),
                 sourceHas(lyricRows, "if reach.earAlignment {\n CardDivider()\n NotchEarLyricsAlignmentRow()"),
                 sourceHas(lyricRows, "if reach.showsSecondaryFallback(settings.notchSecondaryLine) {"),
                 sourceHas(lyricRows, "if reach.anyLyricRow {\n NotchBehaviorToggleTile(item: .lyricRowArtwork)"),
                 sourceHas(summary, "let reach = settings.notchLyricLookReach"),
                 !summary.contains("location == .") && !summary.contains("location != ."),
                 sourceHas(quick, "if reach.showsSecondaryFallback(settings.notchSecondaryLine) {"),
                 !quick.contains("if location != .ears {")],
                Array(repeating: true, count: 10), "显隐: 设置页、摘要、面板按任一态看得见判,跟预设判等同一份")
    expectEqual(sourceHas(app("UI/NotchEditorStage.swift"), "summary: NotchStylePreset.currentLabel,"), true, "工具栏: 预设摘要报当前那套或自定义")
    expectEqual(sourceHas(app("Settings/ConfigPortability.swift"), "UnsavedNotchPresetSnapshot.key,")
                && sourceHas(app("Settings/ConfigPortability.swift"), "NotchWidthsBeforeNarrowing.key,"), true,
                "导出: 之前的自定义、压窄前的宽度是本机记账,不随配置导出")
}
