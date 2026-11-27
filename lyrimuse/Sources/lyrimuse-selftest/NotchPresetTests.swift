import Foundation
import LyrimuseCore

/// 灵动岛预设(Core `NotchStylePreset`,05 章决策 178、180):四套内置的取值、按看得见的样子判等(不比宽度)、宽度只抬不压、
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

    // ---- 内置四套的取值(05 章「预设」逐项表) ----
    do {
        expectEqual(builtIns.map(\.id), ["builtin-default", "builtin-minimal", "builtin-flush", "builtin-full"],
                    "预设: 四套内置,默认排第一")
        expectEqual(NotchStylePreset.BuiltInID.all, builtIns.map(\.id), "预设: 内置 id 表跟四套一致")
        expectEqual(fields(NotchStylePreset.factoryDefault).count, 36, "预设: 管 36 个设置")
        expectEqual(diff(preset("builtin-default")), [:], "预设: 「默认」就是出厂那套")
        expectEqual(builtIns.map(\.secondaryLine), [.off, .off, .translation, .translation],
                    "预设: 「默认」「极简」歌词行单行(副行关),「贴顶」「完整」副行译文")
        expectEqual(diff(preset("builtin-minimal")), [
            "cardStyle": "solidBlack", "cornerRadius": "-2", "showsProgressLine": "0", "showLyrics": "0", "lyricsKaraoke": "0",
            "expandedLyricListLines": "3", "collapsesWhenPaused": "1", "collapseLyricsWhenNoLyrics": "1",
            "collapsesDuringAds": "1",
        ], "预设: 「极简」")
        expectEqual(preset("builtin-minimal").lyricsLocation(rules), .hidden, "预设: 「极简」平时不显示歌词")
        expectEqual(diff(preset("builtin-flush")), [
            "expandedCardStyle": "coverArt", "leftEar": "lyrics", "rightEar": "lyrics", "earLyricsAlignment": "outer",
            "secondaryLine": "translation", "lyricRowShowsArtwork": "1", "expandedLyricListLines": "3", "expandedShowsArtwork": "1",
        ], "预设: 「贴顶」")
        expectEqual(preset("builtin-flush").lyricsLocation(rules), .ears, "预设: 「贴顶」歌词在两耳")
        expectEqual(diff(preset("builtin-full")), [
            "cardStyle": "darkGradient", "expandedCardStyle": "coverArt", "progressLineStyle": "bottom", "leftEar": "title",
            "rightEar": "artist", "secondaryLine": "translation", "lyricRowShowsArtwork": "1", "expandedLyricListLines": "7",
            "expandedShowsArtwork": "1",
        ], "预设: 「完整」")
        expectEqual(builtIns.map { "\($0.minSteadyWidth.map { Int($0) } ?? 0)/\($0.minExpandedWidth.map { Int($0) } ?? 0)" },
                    ["0/0", "0/0", "480/560", "400/560"], "预设: 只有贴顶、完整带建议最小宽度")
        for p in builtIns {
            expectEqual(builtIns.filter { $0.matches(p, rules: rules) }.map(\.id), [p.id], "预设: \(p.id) 只认得自己")
        }
    }

    // ---- 判等只比看得见的项,不比宽度 ----
    do {
        let flush = preset("builtin-flush")
        var x = flush
        x.secondaryLine = .nextLine
        x.secondaryFallback = .mainOnly
        x.lyricRowShowsArtwork = false
        x.fadeLyricRowOnHover = true
        x.lyricsAlignment = "center"
        expectEqual(x.matches(flush, rules: rules), true, "判等: 歌词在两耳时不比副行、歌词行封面、悬停时淡化、下方对齐")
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
        y.secondaryLine = .translation
        expectEqual(y.matches(top, rules: rules), true, "判等: 歌词在中间时不比耳朵里对齐和副行")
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
        d = NotchStylePreset.factoryDefault
        d.showLyrics = false
        d.lyricsColor = .rainbow
        d.lyricsKaraoke = false
        f = NotchStylePreset.factoryDefault
        f.showLyrics = false
        expectEqual(d.matches(f, rules: rules), true, "判等: 歌词不显示时不比歌词颜色和卡拉OK")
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
        wide.minExpandedWidth = nil
        wide.id = "x"
        wide.name = "y"
        expectEqual(wide.matches(flush, rules: rules), true, "判等: 不比 id、名字、建议宽度")
    }

    // ---- 宽度只抬不压 ----
    do {
        let flush = preset("builtin-flush")
        func pair(_ p: (steady: Double, expanded: Double)?) -> String { p.map { "\(Int($0.steady))/\(Int($0.expanded))" } ?? "nil" }
        expectEqual(pair(flush.raisedWidths(steady: 252, expanded: 482)), "480/560", "宽度: 比建议窄的两个都抬")
        expectEqual(pair(flush.raisedWidths(steady: 496, expanded: 582)), "nil", "宽度: 都比建议宽就不动")
        expectEqual(pair(flush.raisedWidths(steady: 500, expanded: 520)), "500/560", "宽度: 只抬窄的那个")
        expectEqual(pair(preset("builtin-full").raisedWidths(steady: 600, expanded: 300)), "600/600", "宽度: 展开不比稳态窄")
        expectEqual(pair(preset("builtin-default").raisedWidths(steady: 252, expanded: 482)), "nil", "宽度: 没有建议宽度的不碰宽度")
        expectEqual(pair(preset("builtin-minimal").raisedWidths(steady: 700, expanded: 800)), "nil", "宽度: 不往窄里压")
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
    }

    // ---- 我的预设存取 ----
    do {
        var mine = preset("builtin-full")
        mine.id = "mine-1"
        mine.name = "夜里"
        mine.minSteadyWidth = nil
        mine.minExpandedWidth = nil
        mine.lyricsColor = .custom
        let json = NotchStylePreset.encodeList([mine])
        expectEqual(NotchStylePreset.decodeList(json), [mine], "存取: 编码再解码原样回来")
        expectEqual(json.contains("minSteadyWidth"), false, "存取: 建议宽度不存盘")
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
        // 副行默认从下一句改成不显示(05 章决策 183):自己选过「下一句」的存着键、照旧双行,现在报「自定义」。
        var twoLines = NotchStylePreset.factoryDefault
        twoLines.secondaryLine = .nextLine
        expectEqual(NotchStylePreset.firstMatch(for: twoLines, in: builtIns, rules: rules) == nil, true,
                    "迁移: 出厂基础上副行选了下一句的是自定义")
        // 一份真实在用的灵动岛配置(老 JSON 的样子,字段齐全):封面色、两耳歌词靠外、副行译文、歌词行封面、展开 3 行带封面,
        // 其余出厂,宽 496 / 582。
        let author = NotchStylePreset.decodeOne(#"{"id":"u","name":"","cardStyle":"coverArt","expandedCardStyle":"coverArt","cornerRadius":-1,"expandedCornerRadius":-1,"showsProgressLine":true,"progressLineStyle":"ears","showLyrics":true,"lyricsInTopRow":false,"leftEar":"lyrics","rightEar":"lyrics","showsEqualizer":true,"equalizerEar":"right","earLyricsAlignment":"outer","lyricsAlignment":"automatic","lyricsColor":"accent","lyricsKaraoke":true,"secondaryLine":"translation","secondaryFallback":"nextLine","lyricRowShowsArtwork":true,"lyricRowArtworkPosition":"right","fadeLyricRowOnHover":false,"expandedShowsNextLine":true,"expandedLyricList":true,"expandedLyricListLines":3,"expandedShowsControls":true,"expandedShowsLyricsOffset":true,"expandedShowsQuickActions":true,"expandedShowsArtwork":true,"expandedShowsTrackTitle":true,"expandedShowsArtist":true,"expandedShowsAlbum":true,"collapsesWhenPaused":false,"collapseLyricsWhenNoLyrics":false,"collapsesDuringAds":false,"showsTrackDrop":true,"listenMilestones":true}"#)
        expectEqual(author.flatMap { NotchStylePreset.firstMatch(for: $0, in: builtIns, rules: rules)?.id }, "builtin-flush",
                    "迁移: 那份真实配置认成「贴顶」")
        expectEqual(author.map { diff($0) == diff(preset("builtin-flush")) }, true, "迁移: 那份真实配置跟「贴顶」逐字段相同,套回时预设管的键一个都不写")
        expectEqual(preset("builtin-flush").raisedWidths(steady: 496, expanded: 582) == nil, true, "迁移: 套回贴顶宽度不动")
        // 另一份真实在用的配置:纯黑、圆角跟随刘海、无进度线、歌词不显示、展开 3 行,暂停 / 无歌词 / 广告时收起,其余出厂。
        let blackCapsule = NotchStylePreset.decodeOne(#"{"id":"b","name":"","cardStyle":"solidBlack","expandedCardStyle":null,"cornerRadius":-2,"expandedCornerRadius":-1,"showsProgressLine":false,"progressLineStyle":"ears","showLyrics":false,"lyricsInTopRow":false,"leftEar":"artwork","rightEar":"none","showsEqualizer":true,"equalizerEar":"right","earLyricsAlignment":"inner","lyricsAlignment":"automatic","lyricsColor":"accent","lyricsKaraoke":false,"secondaryLine":"off","secondaryFallback":"nextLine","lyricRowShowsArtwork":false,"lyricRowArtworkPosition":"right","fadeLyricRowOnHover":false,"expandedShowsNextLine":true,"expandedLyricList":true,"expandedLyricListLines":3,"expandedShowsControls":true,"expandedShowsLyricsOffset":true,"expandedShowsQuickActions":true,"expandedShowsArtwork":false,"expandedShowsTrackTitle":true,"expandedShowsArtist":true,"expandedShowsAlbum":true,"collapsesWhenPaused":true,"collapseLyricsWhenNoLyrics":true,"collapsesDuringAds":true,"showsTrackDrop":true,"listenMilestones":true}"#)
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

    // ---- 跟 App 的接线(扫源码) ----
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func app(_ rel: String) -> String { (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/" + rel), encoding: .utf8)) ?? "" }
    let settings = app("Settings/AppSettings.swift")
    let presetApp = app("Settings/NotchStylePreset+App.swift")
    expectEqual(settings.isEmpty || presetApp.isEmpty, false, "接线: 读到了 AppSettings 和预设的 App 侧")

    // 预设覆盖闸:每个 `defaultNotch*` 常量要么是预设里的一项(左边是预设字段),要么在下面写明不进的名单里。
    // 新加灵动岛设置时逼着想一下进不进预设。
    let presetConstants: [String: String] = [
        "defaultNotchCardStyle": "cardStyle", "defaultNotchExpandedCardStyle": "expandedCardStyle",
        "defaultNotchCornerRadius": "cornerRadius", "defaultNotchExpandedCornerRadius": "expandedCornerRadius",
        "defaultNotchShowsProgressLine": "showsProgressLine", "defaultNotchProgressLineStyle": "progressLineStyle",
        "defaultNotchShowLyrics": "showLyrics", "defaultNotchLyricsInTopRow": "lyricsInTopRow",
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
    // 不进预设的:宽度(只带建议最小值、只抬不压)、屏幕(跟机器走)、字体与行高(可读性是个人的)、自定义颜色值(个人取的)、
    // 隐私和环境类(截屏 / 暂停时隐藏、全屏时隐藏、锁屏时显示、手势、音量键提示、跟随音乐跳动)。
    let excluded: Set<String> = [
        "defaultNotchContentWidth", "defaultNotchExpandedContentWidth", "defaultNotchAllScreens", "defaultNotchFollowsActiveScreen",
        "defaultNotchScreenID", "defaultNotchFontFamilyName", "defaultNotchFontWeight", "defaultNotchFontSize",
        "defaultNotchLyricRowHeight", "defaultNotchLyricsColorHex", "defaultNotchHideDuringScreenCapture",
        "defaultNotchHideWhenNotPlaying", "defaultNotchHideInFullScreen", "defaultNotchShowOnLockScreen", "defaultNotchGestures",
        "defaultNotchVolumeBannerForVolumeKeys", "defaultNotchEqualizerFollowsAudio",
    ]
    var declared: [String: String] = [:]
    for m in settings.matches(of: #/static let (defaultNotch\w+)(?:\s*:\s*[^=\n]+)?\s*=\s*([^\n]+)/#) {
        declared[String(m.1)] = String(m.2).trimmingCharacters(in: .whitespaces)
    }
    expectEqual(declared.count > 40, true, "预设覆盖闸: 扫到了灵动岛默认值常量(\(declared.count) 个)")
    expectEqual(declared.keys.filter { presetConstants[$0] == nil && !excluded.contains($0) }.sorted(), [],
                "预设覆盖闸: 每个灵动岛默认值常量要么进预设、要么写明不进")
    expectEqual(Set(presetConstants.values).count, fields(NotchStylePreset.factoryDefault).count, "预设覆盖闸: 36 个字段都对上了常量")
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
    expectEqual(sourceHas(settings, "static let defaultMenuBarSecondaryLine = LyricSecondaryLine.nextLine")
                && sourceHas(settings, "static let defaultTouchBarSecondaryLine = LyricSecondaryLine.nextLine"), true,
                "预设: 灵动岛副行默认不显示只管灵动岛,菜单栏、触控栏仍默认下一句")

    // 零写入:两个新键只在用户动手时写(我的预设的 didSet、套用前记「之前的自定义」),启动时只读。
    expectEqual(sourceHas(settings, "customNotchPresets = NotchStylePreset.decodeList(defaults.string(forKey: Keys.customNotchPresetsJSON))"),
                true, "迁移: 启动时只读我的预设")
    expectEqual(sourceCount(settings, "forKey: Keys.customNotchPresetsJSON)"), 2, "迁移: 我的预设只在 didSet 里写、init 里读")
    expectEqual(sourceCount(presetApp, "UserDefaults.standard.set("), 1, "迁移: 之前的自定义只在套用前记一份时写")
    // 套用只写跟现在不一样的项、清两耳 / 不显示的记忆、宽度走编辑台唯一的落盘路径。
    let applyBody = sourceBody("func apply(to s: AppSettings) {", in: presetApp)
    expectEqual(sourceHas(applyBody, "if s[keyPath: keyPath] != value { s[keyPath: keyPath] = value }")
                && sourceHas(applyBody, "if s.notchEarsBeforeEarLyrics != nil { s.notchEarsBeforeEarLyrics = nil }")
                && sourceHas(applyBody, "if s.notchLyricsBeforeHidden != nil { s.notchLyricsBeforeHidden = nil }")
                && sourceHas(applyBody, "NotchEditorStage.commitWidths(steady: widths.steady, expanded: widths.expanded)"), true,
                "套用: 判等再写、清记忆、宽度只抬走 commitWidths")
    expectEqual(sourceCount(applyBody, "set(\\.notch"), 36, "套用: 36 个键都写到")
    // 套用的入口都先留「之前的自定义」:浮层 / 抽屉、面板下拉、深链。
    let rows = app("UI/NotchPresetSettingsRows.swift")
    let panel = app("MenuBar/MenuBarPanelQuickSettings.swift")
    let debug = app("Settings/DebugDeepLinks.swift")
    expectEqual(sourceHas(rows, "alignment: .top), count: \(builtIns.count))"), true, "浮层: 内置几套就一行几张,一行排完")
    expectEqual(sourceCount(rows, ".applyKeepingUnsaved(to: settings)") == 2
                && sourceHas(panel, "presets.first(where: { $0.id == id })?.applyKeepingUnsaved(to: settings)")
                && sourceHas(debug, "preset.applyKeepingUnsaved(to: settings)"), true, "套用: 内置、我的预设、面板、深链都先留存手调设置")
    expectEqual(sourceHas(app("UI/NotchEditorStage.swift"), "summary: NotchStylePreset.currentLabel,"), true, "工具栏: 预设摘要报当前那套或自定义")
    expectEqual(sourceHas(app("Settings/ConfigPortability.swift"), "UnsavedNotchPresetSnapshot.key,"), true,
                "导出: 之前的自定义是本机草稿,不随配置导出")
}
