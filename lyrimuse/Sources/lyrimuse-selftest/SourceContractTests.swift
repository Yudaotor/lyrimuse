import LyrimuseCore
import Foundation

// 跨文件契约(多数靠 #filePath 扫源码文本)。按小节分成四组(main.swift 注册表里 contracts-*),各起一个进程并行跑:
// 往哪一组加断言就写进对应函数体里(顺序执行,失败只计数不中断),挑耗时少的那组。要开新的一组见 main.swift 顶部说明。

private struct CatalogPairs {
    var zh: [String: String] = [:]
    /// 简体以外每种语言的表(catalog 语言码 → 键 → 值)。
    var translations: [String: [String: String]] = [:]
    /// 缺译的「语言 键」。新加文案必须把当前支持的语言都写全,所以这里不回退简体放行,
    /// 而是记下来让下面那条断言红(生成脚本对同一情况也是直接失败)。
    var missing: [String] = []
    /// 显式 zh-Hans 值和键不一致的键。简体就是键本身,值不等于键时界面显示的是值,
    /// 改了键(源码字面量)界面照旧显示旧文案。
    var staleHans: [String] = []
}

/// 生成的 .strings 里一行 `"键" = "值";` 按字节解析,返回键、值在这一行里的字节范围(还没反转义);不是这个形状
/// 返回 nil(调用方再交给正则)。反斜杠后面跟的不是 ASCII 字符也返回 nil。
private func stringsLine(_ line: UnsafeBufferPointer<UInt8>) -> (Range<Int>, Range<Int>)? {
    var i = 0
    func skipSpaces() {
        while i < line.count {
            switch line[i] {
            case 0x20, 0x09, 0x0B, 0x0C, 0x0D: i += 1
            default: return
            }
        }
    }
    func quoted() -> Range<Int>? {
        guard i < line.count, line[i] == UInt8(ascii: "\"") else { return nil }
        let start = i + 1
        var j = start
        while j < line.count {
            if line[j] == UInt8(ascii: "\\") {
                guard j + 1 < line.count, line[j + 1] < 0x80 else { return nil }
                j += 2
            } else if line[j] == UInt8(ascii: "\"") {
                i = j + 1
                return start ..< j
            } else {
                j += 1
            }
        }
        return nil
    }
    skipSpaces()
    guard let key = quoted() else { return nil }
    skipSpaces()
    guard i < line.count, line[i] == UInt8(ascii: "=") else { return nil }
    i += 1
    skipSpaces()
    guard let value = quoted() else { return nil }
    skipSpaces()
    guard i < line.count, line[i] == UInt8(ascii: ";") else { return nil }
    return (key, value)
}

/// 记下探针各在哪条线程上析构(「后台析构」那几条用)。
private final class ReleaseThreadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var onMain: [Bool] = []
    func note() { lock.lock(); onMain.append(Thread.isMainThread); lock.unlock() }
    var seen: [Bool] { lock.lock(); defer { lock.unlock() }; return onMain }
}

private final class ReleaseProbe {
    private let log: ReleaseThreadLog
    init(_ log: ReleaseThreadLog) { self.log = log }
    deinit { log.note() }
}

@MainActor
func runSourceContractTests() {
    checkNoPreferenceSuites()
    // 歌词窗口播控排两侧的随机 / 循环格:按钮不显示时照样占着定宽,主三键居中;两颗键各按播放器此刻能切哪几档显示。
    do {
        let window = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(window, "        ZStack {\n            if shown {\n                Button(action: action) {"), true,
                    "歌词窗口播控排: 随机 / 循环那一格外层是 ZStack,按钮不显示时定宽不塌")
        expectEqual(window.contains("shown: playback.playbackMode != nil && playback.playbackModeOptions.contains(.shuffle),")
                        && window.contains("shown: mode != nil && options.canRepeat,")
                        && sourceHas(window, "(mode ?? .list).nextRepeat(allowsRepeatOne: options.contains(.repeatOne),\n"
                                           + "                                           allowsRepeatAll: options.contains(.repeatAll)))"), true,
                    "歌词窗口播控排: 随机、循环各按能切哪几档显示,循环键按有没有单曲循环 / 列表循环走三态 / 两态")
        expectEqual(window.contains("                .help(label)\n")
                        && sourceHas(window, ".accessibilityLabel(label)\n                .accessibilityAddTraits(active ? .isSelected : [])")
                        && window.contains("label: mode == .repeatOne ? L10n.t(\"单曲循环\") : L10n.t(\"循环播放\")"), true,
                    "歌词窗口播控排: 随机 / 循环键的读屏名跟悬停提示同一串(单曲循环时读「单曲循环」),点亮时带「已选择」")
    }

    // 歌词窗口的纯图标键都要有读屏名:只挂 .help 的话 VoiceOver 读符号自带的描述,跟键的作用对不上,也不跟界面语言走。
    do {
        let window = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/LyricsWindowView.swift"), encoding: .utf8)) ?? ""
        // 单行的 .help(…) 后面紧跟 .accessibilityLabel(…)(中间可以隔注释行);带文字的控件读的是自己的字,列在 textHelps 里。
        let textHelps = [".help(L10n.t(\"重置\"))", ".help(L10n.t(destination == .listenBrainz ? \"在设置中查看 ListenBrainz\" : \"在设置中查看 Last.fm\"))",
                         ".help(love.failed ? ListeningLoveCoordinator.failureNote(service) : \"\")",
                         ".help(L10n.t(\"近 12 周的收听热力", ".help(L10n.t(\"在 Apple Music 中打开\"))",
                         // 简介面板带链接的那几行(「网页」、Megalobiz 和 AMLL 的「来源」),读的是「平台名 ↗」。
                         ".help(link.help ?? \"\")"]
        let lines = window.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        var unlabeled: [String] = []
        for (i, line) in lines.enumerated() where line.hasPrefix(".help(")
            && line.filter({ $0 == "(" }).count == line.filter({ $0 == ")" }).count
            && !textHelps.contains(where: { line.hasPrefix($0) }) {
            let next = lines[(i + 1)...].first { !$0.hasPrefix("//") } ?? ""
            if !next.hasPrefix(".accessibilityLabel(") { unlabeled.append(line) }
        }
        expectEqual(window.isEmpty, false, "歌词窗口纯图标键: 读不到 UI/LyricsWindowView.swift")
        expectEqual(unlabeled, [], "歌词窗口纯图标键: 悬停提示后面要紧跟读屏名(带文字的控件加进 textHelps)")
        expectEqual(window.contains(".accessibilityLabel(windowController.isAlwaysOnTop ? L10n.t(\"取消置顶\") : L10n.t(\"置于最顶层\"))")
                        && sourceHas(window, "circleIcon(\"ellipsis\")\n            }\n            .buttonStyle(SettingsGlassHoverButtonStyle(pressScale: 0.9))\n            .accessibilityLabel(L10n.t(\"更多\"))"), true,
                    "歌词窗口纯图标键: 置顶(提示是两句、读屏名只取前一句)和「⋯」(没有悬停提示)也有读屏名")
    }

    // 私有函数一律运行时 dlsym 查找、查不到降级(BackgroundCursor、FullScreenSpaceMonitor 的写法),不用 @_silgen_name 强链接:
    // 系统哪天拿掉一个强链接的私有符号,整个 App 启动时就被 dyld 拦下,连降级的机会都没有。
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var scanned = 0, linked: [String] = []
        for dir in ["lyrimuse", "LyrimuseCore"] {
            let root = sources.appendingPathComponent(dir)
            guard let walker = FileManager.default.enumerator(atPath: root.path) else { continue }
            for case let rel as String in walker where rel.hasSuffix(".swift") {
                guard let text = try? String(contentsOfFile: root.appendingPathComponent(rel).path, encoding: .utf8) else { continue }
                scanned += 1
                if sourceBytes(text, contain: "@_silgen_name") { linked.append("\(dir)/\(rel)") }
            }
        }
        expectEqual(scanned > 100, true, "私有符号: 至少扫到 100 个源文件(实际 \(scanned)),少了说明路径不对")
        expectEqual(linked, [], "私有符号: 不用 @_silgen_name 强链接,改成 dlsym 运行时查找、查不到降级")
    }

    // 把窗口藏到用户看不见的地方只有一个层级:WindowActivation.invisibleLevel(墙纸后面)。墙纸窗口就在桌面层减一,
    // 桌面层、桌面层减一的窗口排在墙纸前面,桌面露出来处看得见;别处另写桌面层的算式容易又写成减一(07 章决策 214)。
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var scanned = 0, desktopLevels: [String] = []
        for dir in ["lyrimuse", "LyrimuseCore"] {
            let root = sources.appendingPathComponent(dir)
            guard let walker = FileManager.default.enumerator(atPath: root.path) else { continue }
            for case let rel as String in walker where rel.hasSuffix(".swift") {
                guard let text = try? String(contentsOfFile: root.appendingPathComponent(rel).path, encoding: .utf8) else { continue }
                scanned += 1
                if ["CGWindowLevelForKey(.desktop", "kCGDesktopWindowLevel", "kCGDesktopIconWindowLevel", "CGWindowLevelKey.desktop"]
                    .contains(where: { sourceBytes(text, contain: $0) }) {
                    desktopLevels.append("\(dir)/\(rel)")
                }
            }
        }
        expectEqual(scanned > 100, true, "藏窗口层级: 至少扫到 100 个源文件(实际 \(scanned)),少了说明路径不对")
        expectEqual(desktopLevels, ["lyrimuse/Settings/WindowActivation.swift"],
                    "藏窗口层级: 桌面层的算式只在 WindowActivation.invisibleLevel 写一处,别处藏窗口引用它")
    }

    // 换歌后要及时做的去抖挂主队列(01 章决策 11):Combine 挂 RunLoop.main 的计时器只在默认模式走,菜单栏菜单开着时不触发。
    do {
        let appSources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String {
            (try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
        }
        let coordinator = read("PlaybackCoordinator.swift")
        expectEqual(coordinator.contains("scheduler: DispatchQueue.main") && !coordinator.contains("scheduler: RunLoop.main"), true,
                    "调度器: 协调器里换歌后的去抖(高清封面、收藏 / 随机状态、Spotify 原图)都挂主队列")
        for (file, label) in [("UI/ListenMilestoneCenter.swift", "收听里程碑"), ("Settings/DiscordPresenceController.swift", "Discord 状态"),
                              ("Settings/NowPlayingNotifier.swift", "换歌通知"), ("UI/NotchLyricsWindowController.swift", "换歌翻牌"),
                              ("UI/EditorialNotes.swift", "简介预取")] {
            let text = read(file)
            expectEqual(text.contains("scheduler: DispatchQueue.main") && !text.contains("scheduler: RunLoop.main"), true,
                        "调度器: \(label)的去抖挂主队列,菜单开着时也照常走")
        }
    }

    // 菜单栏歌词的订阅(换句、当前句、播放态、悬停三键、对表…)都挂主队列(06 章决策 56):RunLoop.main 只在默认模式投递,
    // App 自己的菜单开着、拖滑杆、拖窗口时状态栏歌词会整个停住。只有宽度滑杆那条 debounce 故意留在 RunLoop.main(01 章决策 11)。
    do {
        let appSources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        var files = ((try? FileManager.default.contentsOfDirectory(atPath: appSources.appendingPathComponent("MenuBar").path)) ?? [])
            .filter { $0.hasSuffix(".swift") }.map { "MenuBar/" + $0 }
        files += ["UI/MenuBarEditorStage.swift", "UI/MenuBarIconPicker.swift"]
        var scanned = 0, offenders: [String] = []
        for rel in files.sorted() {
            guard let text = try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8) else { continue }
            scanned += 1
            if text.contains("receive(on: RunLoop.main)") { offenders.append(rel) }
        }
        expectEqual(scanned > 15, true, "调度器: 菜单栏至少扫到 16 个源文件(实际 \(scanned)),少了说明路径不对")
        expectEqual(offenders, [], "调度器: 菜单栏的订阅挂 DispatchQueue.main,别 receive(on: RunLoop.main),菜单开着时状态栏歌词会停住")
        let picker = (try? String(contentsOfFile: appSources.appendingPathComponent("UI/MenuBarIconPicker.swift").path, encoding: .utf8)) ?? ""
        let artworkCard = sourceBody("private struct MenuBarArtworkCard: View", in: picker)
        expectEqual(!sourceHas(artworkCard, "PlaybackCoordinator.shared") && sourceHas(artworkCard, "MenuBarIconArtwork.playingSource()")
                    && sourceHas(artworkCard, ".onReceive(MenuBarIconArtwork.playingSourceChanges)"), true,
                    "图标卡: 「专辑封面」卡只订阅封面那几项、跟真菜单栏同一套取图(广告时退回图标),不整个观察协调器")
        let search = (try? String(contentsOfFile: appSources.appendingPathComponent("LyricsManager/LyricsSearchSheet.swift").path, encoding: .utf8)) ?? ""
        expectEqual(!search.contains("L10n.current == \"en\"") && search.contains("L10n.usesFullWidthBrackets"), true,
                    "括号: 搜索面板拼的括号按 L10n.usesFullWidthBrackets 选,法语德语这些不会夹全角括号")
        let item = (try? String(contentsOfFile: appSources.appendingPathComponent("MenuBar/MenuBarStatusItem.swift").path, encoding: .utf8)) ?? ""
        expectEqual(item.components(separatedBy: "scheduler: RunLoop.main").count - 1, 1, "调度器: 菜单栏只剩宽度滑杆那一条挂 RunLoop.main")
        expectEqual(sourceHas(item, "settings.$menuBarLyricsWidth.dropFirst()\n.debounce(for: .milliseconds(250), scheduler: RunLoop.main)"), true,
                    "调度器: 宽度滑杆的 debounce 留在 RunLoop.main,拖动中不重建状态项(01 章决策 11)")
        expectEqual(item.components(separatedBy: ".receive(on: DispatchQueue.main)").count - 1 >= 28, true,
                    "调度器: 菜单栏状态项的订阅都 receive(on: DispatchQueue.main)")
    }

    // 菜单栏歌词静止时的对齐:两种宽度模式都按「对齐方式」;按钮自己画字那条路恒居中,格子比文字宽的句子
    // 改走图层,两条路落点一致(06 章决策 56、71)。
    do {
        let menuBar = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/MenuBar")
        let label = (try? String(contentsOfFile: menuBar.appendingPathComponent("MenuBarScrollingLabel.swift").path, encoding: .utf8)) ?? ""
        expectEqual(sourceHas(label, "alignment: alignmentOverride\n?? Self.restingAlignment(setting: AppSettings.shared.menuBarLyricsAlignment),")
                        && !label.contains("widthMode == .fixed ? setting : .leading"), true,
                    "菜单栏对齐: 两种宽度模式都按「对齐方式」(正中那份标签固定居中)")
        // 自适应的地板撑着时,歌词格宽按撑开后的槽宽反推,对齐在整格里落位(06 章决策 75)。
        let item = (try? String(contentsOfFile: menuBar.appendingPathComponent("MenuBarStatusItem.swift").path, encoding: .utf8)) ?? ""
        expectEqual(item.contains("let slotRoom = w - reserved - Self.lyricsSlotPadding")
                        && item.contains("let slotTextW = slotRoom > 0 ? slotRoom : textW")
                        && item.contains("windowWidth: slotTextW, textWidth: mainW,")
                        && item.contains("showFixedWidth($0, text: text, windowWidth: slotTextW,"), true,
                    "菜单栏对齐: 歌词格宽按槽里真有的宽算,撑宽的那截算进去、保持旧槽时不按文字全宽画(判图层和画图层都用 slotTextW)")
    }

    // 音符 / 歌词列表 / 三连音符 / 麦克风的摇摆绕图标中心转:挂裸图层 movingPart,不挂 imageView 的背板层
    // (anchorPoint 是 (0,0),转起来绕左下角;06 章决策 7、06 章决策 56)。
    do {
        let menuBar = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/MenuBar")
        let live = (try? String(contentsOfFile: menuBar.appendingPathComponent("MenuBarLiveIconView.swift").path, encoding: .utf8)) ?? ""
        if let r = live.range(of: "private func buildSway(") {
            let body = String(live[r.lowerBound...].prefix(900))
            expectEqual(body.contains("movingPart.add(") && !body.contains("imageView.layer?.add(") && !body.contains("imageView.image ="), true,
                        "图标摇摆: 摇摆动画挂在裸图层 movingPart 上,不碰 imageView 的背板层")
        } else {
            expectEqual(true, false, "图标摇摆: 读不到 buildSway(改名了?)")
        }
        expectEqual(live.contains("case .note, .noteList, .quarternotes, .mic: return true")
                        && sourceHas(live, "case let style? where Self.swings(style):\n// anchor 在中心,position 就是图标中心。")
                        && live.contains("setTinted(movingPart, key: \"sway-\\(style.rawValue)\")"), true,
                    "图标摇摆: 四款摇摆的图层按中心摆位、现染模板图")
        expectEqual(live.components(separatedBy: "imageView.layer?.add(").count - 1, 1,
                    "图标摇摆: imageView 背板层上只剩音叉那条平移(平移跟 anchorPoint 无关)")
    }

    // 换歌翻牌用的封面指纹、耳朵里的小封面在后台先算好,不在下拉动画开头那几帧里把整张图缩小(05 章决策 70)。
    do {
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        func read(_ name: String) -> String {
            (try? String(contentsOfFile: ui.appendingPathComponent(name).path, encoding: .utf8)) ?? ""
        }
        let cache = read("ArtworkThumbnailCache.swift"), flip = read("NotchTrackChangeViews.swift")
        expectEqual(cache.contains("static func prefetch(_ image: NSImage)") && cache.contains("Task.detached(priority: .userInitiated)")
                        && cache.contains("private static let sourceLimit = 3"), true,
                    "封面预算: 小封面缓存在后台按最近要过的尺寸先缩,源图留 3 张")
        expectEqual(flip.contains("static func prefetch(_ image: NSImage)") && flip.contains("Task.detached(priority: .userInitiated)"), true,
                    "封面预算: 翻牌指纹在后台先算")
        expectEqual(sourceHas(flip, ".onChange(of: input, initial: true) { old, new in\n            prefetchArtwork()\n            react(from: old, to: new)"), true,
                    "封面预算: 翻牌视图出现时和输入一变都先排上后台预算,再走翻牌规划(出现时就对一次账,不然停在构造时那一面)")
    }

    // 设置页灵动岛预览:替身 chrome 里现读设置的属性不发布变化,不改卡片尺寸的开关要靠这串订阅才会重画(05 章决策 137)。
    do {
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        let chrome = (try? String(contentsOfFile: ui.appendingPathComponent("NotchPreviewChrome.swift").path, encoding: .utf8)) ?? ""
        expectEqual(chrome.contains("settingsSubscription = Publishers.MergeMany(") && chrome.contains("self?.objectWillChange.send()"), true,
                    "灵动岛预览: 设置一变就通知重画")
        for key in ["notchExpandedShowsQuickActions", "notchQuickSlots", "notchLyricsKaraoke", "classicOverlayEnabled",
                    "showLyricsInMenuBar", "lockPosition"] {
            expectEqual(chrome.contains("changed(s.$\(key))"), true, "灵动岛预览: 快捷操作读的 \(key) 变了也重画")
        }
    }

    // 待机页「刚才在听」的封面:取数那一刻主缓存还没解码完时,歌词经「正在放的这一条」拿得到、封面拿不到,
    // 卡片又只在换歌时取一次 —— 有词没图一直挂到下一首。两头都要守:查封面也看那份快照,卡片在缓存换了内容时补封面。
    do {
        let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ path: String) -> String {
            guard let text = try? String(contentsOfFile: sourcesRoot.appendingPathComponent(path).path, encoding: .utf8) else { return "" }
            return strippingCommentLines(text)
        }
        let reader = code("LyrimuseCore/Local/EnrichCacheReader.swift")
        if let r = reader.range(of: "public static func albumMatchedCoverURL(") {
            let body = String(reader[r.lowerBound...].prefix(700))
            expectEqual(body.contains("freshPlayingEntry(forKey: key)"), true,
                        "待机封面(契约): albumMatchedCoverURL 要先看「正在放的这一条」,跟 lookup 同一条判据")
        } else {
            expectEqual(true, false, "待机封面(契约): 读不到 albumMatchedCoverURL(改名了?)")
        }
        for fn in ["albumMatchedMotionCover(", "albumVerifiedCoverURL("] {
            if let r = reader.range(of: "public static func " + fn) {
                expectEqual(String(reader[r.lowerBound...].prefix(700)).contains("freshPlayingEntry(forKey: key)"), true,
                            "待机封面(契约): \(fn) 也要先看「正在放的这一条」")
            } else {
                expectEqual(true, false, "待机封面(契约): 读不到 \(fn)(改名了?)")
            }
        }
        let recent = code("lyrimuse/UI/RecentListensPanel.swift")
        expectEqual(recent.contains("$enrichContentVersion") && recent.contains("let _ = enrichVersion"), true,
                    "待机封面(契约): 待补提交那几行现查封面,缓存换了内容要重绘")
        let stats = code("lyrimuse/Settings/LastfmStatsService.swift")
        expectEqual(code("lyrimuse/Settings/ListeningStatsHub.swift").contains("self?.lastfm.refreshLocalCachesOnAdvance()")
                    && stats.contains("self.refreshLocalCoversIfCacheChanged()"), true,
                    "待机封面(契约): 本机封面兜底要挂在 5 秒一拍上跟着缓存版本重算")
        let idle = code("lyrimuse/UI/IdleStandbyView.swift")
        expectEqual(idle.contains("$enrichContentVersion") && idle.contains("reloadCoverIfMissing()"), true,
                    "待机封面(契约): 「刚才在听」要在缓存换了内容时补封面")

        // 读缓存派生出来的东西,在新的一版还在后台解码时算了一次之后,解完要再算一次(见 08 章决策 71)。
        expectEqual(sourceHas(reader, "var version = contentVersion(decodedMTime: cachedMTime, freshPlayingMTime: freshPlayingEntry()?.mtime)\nversion.indexed = indexedRevision")
                    && sourceHas(sourceBody("public nonisolated static func contentVersion(", in: reader),
                                 "ContentVersion(decoded: decodedMTime, playing: freshPlayingMTime)"), true,
                    "解码完再算(契约): 内容版本带上已解码那一代,快照比它新时解完也推进")
        let quick = code("lyrimuse/LyricsManager/LyricsQuickSearchWindow.swift")
        expectEqual(sourceHas(sourceBody("private func checkCacheFileChanged(", in: quick),
                              "let version = EnrichCacheReader.decodedContentVersion")
                    && sourceHas(quick, "|| version != markedContentVersion"), true,
                    "解码完再算(契约): 搜索窗口「当前使用」也跟内容版本走(只写了单条快照、整份还攒着时文件时间不变)")
        let manager = code("lyrimuse/LyricsManager/LyricsManagerView.swift")
        expectEqual(sourceHas(manager, ".onReceive(LocalPlaybackSource.shared.$enrichContentVersion.removeDuplicates().dropFirst())")
                    && sourceHas(manager, "refreshReaderDerivedDetail(key: key)"), true,
                    "解码完再算(契约): 歌词管理详情页从读取器取的同组写法、偏移兄弟跟着内容版本重算")
        let window = code("lyrimuse/UI/LyricsWindowView.swift")
        expectEqual(sourceHas(window, ".onReceive(LocalPlaybackSource.shared.$enrichContentVersion.removeDuplicates().dropFirst())")
                    && sourceHas(window, "loadInfoPanelDetails()"), true,
                    "解码完再算(契约): 歌词窗口「显示简介」开着时跟着内容版本重取来源和链接")
        let web = code("lyrimuse/WebLyrics/WebLyricsScreen.swift")
        expectEqual(sourceHas(sourceBody("private func infoRows(", in: web), "LocalPlaybackSource.shared.enrichContentVersion"), true,
                    "解码完再算(契约): 网页歌词「显示简介」的来源和链接按曲目加内容版本记")
    }

    // ---- 「歌词显示」页分段的跨文件契约 ----
    //
    // 菜单栏面板的「全部设置…」靠往一个 UserDefaults 键写这几个字符串,把设置窗口直接翻到
    // 对应那一段。键名和取值必须跟 SettingsView 里 AppearanceSettingsTab.Section 前三个 case 的
    // rawValue 对得上 —— 对不上不会编译报错,只会表现成"长按灵动岛、设置窗口却停在悬浮歌词那一段"。
    // 这里能钉住的是本侧这一半;另一半在那个 enum 上留了 注释。

    expectEqual(LyricsSurface.allCases.map(\.rawValue), ["overlay", "notch", "menuBar"],
                "形态: 三个取值与设置页前三段一致")
    expectEqual(LyricsSurface.appearanceSectionStorageKey, "settings:appearanceSection",
                "形态: 分段存储键名")
    expectEqual(LyricsSurface.notch.appearanceSectionRawValue, "notch", "形态: 灵动岛 → notch 段")
    expectEqual(LyricsSurface(rawValue: "menuBar"), .menuBar, "形态: rawValue 往回认得出来")
    // 「歌词显示」页的第四段:是一个分段取值,但不是一个形态 —— 拿这个键的值往回认形态的地方
    // 都得接住 nil。
    expectEqual(LyricsSurface(rawValue: SettingsSearchCatalog.lyricsWindowSectionValue), nil,
                "形态: 「歌词窗口」段不属于任何一个形态")

    // ---- 本地化:Localizable.xcstrings 是唯一真源,生成的 .strings 必须与它逐键逐值一致 ----
    //
    // String Catalog:词条只在
    // Localization/Localizable.xcstrings 里维护,两份 .lproj/Localizable.strings 是
    // generate-strings.py 的生成物、随仓库一起提交 —— 终端用户 `swift build`/build.sh
    // 完全不需要 Xcode(xcstringstool 只在完整 Xcode 里,CLT 没有)。
    // 这道守卫盯的就是"改了 catalog 忘了重新生成"和"手改了生成物"两种漂移:
    // 任何一边动了而另一边没跟上,这里立刻红,并指名去跑生成脚本。
    //
    // 用 #filePath 定位仓库内文件:文件真不在(目录挪了)就 FAIL 而不是静默跳过 ——
    // 守卫自身失效也必须看得见。
    do {
        // 生成物解析:一行一条 `"key" = "value";`。用 #/…/# 扩展定界符 —— 裸斜杠正则
        // 字面量在 5.9 工具链要开特性开关,扩展定界符不用。
        //
        // 每行先按字节解析(`stringsLine`),解析不了的行再交给正则;两条路认的写法一样,见 15 章决策 154。
        func stringsPairs(_ path: String) -> [String: String]? {
            guard var content = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
            func unescape(_ s: Substring) -> String {
                guard sourceBytes(s, contain: "\\") else { return String(s) }
                return s.replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\t", with: "\t")
                    .replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\")
            }
            var pairs: [String: String] = [:]
            let pattern = #/^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;/#
            var duplicate = false
            content.withUTF8 { bytes in
                var lineStart = 0
                while lineStart <= bytes.count, !duplicate {
                    let lineEnd = lineStart < bytes.count
                        ? memchr(bytes.baseAddress! + lineStart, 0x0A, bytes.count - lineStart)
                            .map { bytes.baseAddress!.distance(to: $0.assumingMemoryBound(to: UInt8.self)) } ?? bytes.count
                        : bytes.count
                    let line = UnsafeBufferPointer(rebasing: bytes[lineStart ..< lineEnd])
                    var parsed: (Substring, Substring)?
                    if let (k, v) = stringsLine(line) {
                        parsed = (Substring(String(decoding: UnsafeBufferPointer(rebasing: line[k]), as: UTF8.self)),
                                  Substring(String(decoding: UnsafeBufferPointer(rebasing: line[v]), as: UTF8.self)))
                    } else if let m = Substring(String(decoding: line, as: UTF8.self)).firstMatch(of: pattern) {
                        parsed = (m.1, m.2)
                    }
                    if let (k, v) = parsed {
                        let key = unescape(k)
                        // 同键后者静默覆盖前者,是排查不出来的那种坑 —— 当场红。
                        if pairs[key] != nil { duplicate = true }
                        pairs[key] = unescape(v)
                    }
                    lineStart = lineEnd + 1
                }
            }
            return duplicate ? nil : pairs
        }
        let sourcesDir = URL(fileURLWithPath: #filePath)    // …/Sources/lyrimuse-selftest/SourceContractTests.swift
            .deletingLastPathComponent()                    // …/Sources/lyrimuse-selftest
            .deletingLastPathComponent()                    // …/Sources
        let catalogPath = sourcesDir.deletingLastPathComponent()
            .appendingPathComponent("Localization/Localizable.xcstrings").path
        let resources = sourcesDir.appendingPathComponent("lyrimuse/Resources")

        func catalogPairs(_ path: String, languages: [String]) -> CatalogPairs? {
            guard let data = FileManager.default.contents(atPath: path),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj["sourceLanguage"] as? String == "zh-Hans",
                  let strings = obj["strings"] as? [String: Any], !strings.isEmpty
            else { return nil }
            var out = CatalogPairs()
            for (key, raw) in strings {
                let localizations = (raw as? [String: Any])?["localizations"] as? [String: Any]
                func unit(_ node: Any?) -> String? {
                    ((node as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
                }
                // 写成 plural 变体的语言:值取 other,one / few / many 生成到「键#one」「键#few」「键#many」(同 generate-strings.py 的 forms)。
                func plural(_ lang: String) -> [String: Any]? {
                    ((localizations?[lang] as? [String: Any])?["variations"] as? [String: Any])?["plural"] as? [String: Any]
                }
                func value(_ lang: String) -> String? {
                    if let plural = plural(lang) { return unit(plural["other"]) }
                    return unit(localizations?[lang])
                }
                func derived(_ lang: String) -> [(String, String)] {
                    guard let plural = plural(lang) else { return [] }
                    return ["one", "few", "many"].compactMap { form in unit(plural[form]).map { (form, $0) } }
                }
                // 源语言允许省略(值即键,跟 generate-strings.py 同一条规则);别的语言缺翻译
                // 必须红 —— 静默回退成中文正是这套守卫要消灭的事故。
                out.zh[key] = value("zh-Hans") ?? key
                if let hans = value("zh-Hans"), hans != key { out.staleHans.append(key) }
                for lang in languages {
                    guard let translated = value(lang), !translated.isEmpty else {
                        out.missing.append("\(lang) \(key.prefix(60))")
                        continue
                    }
                    out.translations[lang, default: [:]][key] = translated
                    for (form, v) in derived(lang) { out.translations[lang, default: [:]][key + "#" + form] = v }
                }
            }
            return out
        }

        // 简体以外的语言:语言包目录名 → catalog 语言码(同 generate-strings.py 的 TARGETS)。
        let packLanguages = UILanguage.packs.filter { $0 != "zh-hans" }.map { (pack: $0, lang: UILanguage.localeIdentifier(for: $0)) }
        if let catalog = catalogPairs(catalogPath, languages: packLanguages.map(\.lang)),
           let zhGen = stringsPairs(resources.appendingPathComponent("zh-hans.lproj/Localizable.strings").path) {
            expectEqual(catalog.zh.isEmpty, false, "本地化: catalog 解析出键")
            expectEqual(catalog.missing.sorted(), [],
                        "本地化: 每个键都要有每种语言的译文(新加文案必须把支持的语言写全,见 AGENTS.md「本地化」与 Localization/<语言>-STYLE.md)")
            expectEqual(catalog.staleHans.sorted(), [],
                        "本地化: 显式 zh-Hans 值必须等于键(简体就是键本身;改简体文案要连键一起改,否则界面照旧显示旧值)")
            // 逐键逐值一致。两个方向的差集分别报,谁多谁少一目了然;值不同单独报。
            func diff(_ a: [String: String], _ b: [String: String], _ tag: String) {
                var missing: [String] = [], valueDiff: [String] = []
                for (key, value) in a {
                    if let other = b[key] {
                        if other != value { valueDiff.append(key) }
                    } else {
                        missing.append(key)
                    }
                }
                expectEqual(missing.sorted(), [],
                            "本地化: catalog 有而 \(tag) 生成物缺的键(跑 Localization/generate-strings.py)")
                expectEqual(b.keys.filter { a[$0] == nil }.sorted(), [],
                            "本地化: \(tag) 生成物有而 catalog 缺的键(生成物只能由脚本生成,别手改)")
                expectEqual(valueDiff.sorted(), [], "本地化: \(tag) 生成物与 catalog 值不一致(跑 generate-strings.py)")
            }
            diff(catalog.zh, zhGen, "zh-hans")
            for (pack, lang) in packLanguages {
                let generated = stringsPairs(resources.appendingPathComponent("\(pack).lproj/Localizable.strings").path) ?? [:]
                diff(catalog.translations[lang] ?? [:], generated, pack)
            }

            // 格式参数:各语言的值(含 plural 变体的派生键「键#one / #few / #many」)要跟键用同一组参数 —— 第几个参数、什么类型。调用方按键的参数表
            // 传值,String(format:) 却按译文里的格式符取:译文把 %d 写成 %@ 会把整数当对象指针解引用(崩溃)。规则跟
            // generate-strings.py 的 format_arg_problems 同一套:%% 不算参数,不认空格标志,长度修饰同属整数。
            let spec = #/%(?:(\d+)\$)?[-+0#]*\d*(?:\.\d+)?(?:hh|ll|h|l|q|z|t|j)?([@dDiuUxXoOfeEgGcCsSpaA%])/#
            var kinds: [Character: String] = ["@": "object", "p": "pointer"]
            for c in "dDiuUxXoO" { kinds[c] = "int" }
            for c in "feEgGaA" { kinds[c] = "float" }
            for c in "cC" { kinds[c] = "char" }
            for c in "sS" { kinds[c] = "cstring" }
            func argSignature(_ s: String) -> [Int: String]? {
                if !s.utf8.contains(UInt8(ascii: "%")) { return [:] }
                var sig: [Int: String] = [:]
                var next = 1
                for m in s.matches(of: spec) {
                    guard let conv = m.2.first, conv != "%", let kind = kinds[conv] else { continue }
                    let index: Int
                    if let pos = m.1 {
                        index = Int(pos) ?? 0
                    } else {
                        index = next
                        next += 1
                    }
                    if let existing = sig[index], existing != kind { return nil }
                    sig[index] = kind
                }
                return sig
            }
            expectEqual(argSignature("%d 首") == argSignature("%@ songs"), false, "本地化: 格式参数比对认得 %d 写成 %@")
            expectEqual(argSignature("%d 首") == argSignature("songs"), false, "本地化: 格式参数比对认得少写参数")
            expectEqual(argSignature("%1$@ 的 %2$d") == argSignature("%2$d of %1$@"), true, "本地化: 带序号的参数换序不算不一致")
            expectEqual(argSignature("%d%%") == argSignature("%lld%%"), true, "本地化: 长度修饰同属整数,%% 不算参数")
            expectEqual(argSignature("相差 25% 以上") == argSignature("more than 25% of"), true, "本地化: 字面百分号不算参数")
            expectEqual(argSignature("%1$@ %1$d") == nil, true, "本地化: 同一序号两种类型判为不合法")
            // 按译文表逐条找它对应的键(本身是键,或「键#one / #few / #many」),一条对上两个键时两个都核。
            let keyArgs = Dictionary(uniqueKeysWithValues: catalog.zh.keys.map { ($0, argSignature($0)) })
            func argMismatches(_ table: [String: String], _ tag: String) -> [String] {
                var out: [String] = []
                for (k, value) in table {
                    var owners: [String] = keyArgs[k] != nil ? [k] : []
                    if let hash = k.lastIndex(of: "#"), ["one", "few", "many"].contains(k[k.index(after: hash)...]),
                       keyArgs[String(k[..<hash])] != nil {
                        owners.append(String(k[..<hash]))
                    }
                    for owner in owners {
                        let want = keyArgs[owner] ?? nil
                        if want == nil || argSignature(value) != want { out.append("\(tag) \(k.prefix(60))") }
                    }
                }
                return out.sorted()
            }
            expectEqual(catalog.zh.keys.filter { !(argSignature($0) ?? [:]).isEmpty }.isEmpty, false,
                        "本地化: catalog 里有带格式参数的键(格式参数比对没跑空)")
            expectEqual(packLanguages.flatMap { argMismatches(catalog.translations[$0.lang] ?? [:], $0.lang) }, [],
                        "本地化: 译文的格式参数跟键对不上(String(format:) 按译文取参数,类型错会崩溃或乱码)")

            // Info.plist 的用途说明:各语言包的 InfoPlist.strings 由 generate-strings.py 按 INFO_PLIST_KEYS 生成,
            // 简体那份的值就是 catalog 键,另两份是那一条的译文。英文原文另写在 build.sh 的 Info.plist 里
            // (没有对应语言包时系统用它),必须跟 catalog 的英文一致。
            let infoZh = stringsPairs(resources.appendingPathComponent("zh-hans.lproj/InfoPlist.strings").path) ?? [:]
            let infoPacks = packLanguages.map {
                (pack: $0.pack, lang: $0.lang,
                 pairs: stringsPairs(resources.appendingPathComponent("\($0.pack).lproj/InfoPlist.strings").path) ?? [:])
            }
            expectEqual(infoZh["NSAppleEventsUsageDescription"] != nil, true,
                        "本地化: 语言包里有 InfoPlist.strings,含自动化权限的用途说明(跑 generate-strings.py)")
            expectEqual(infoPacks.filter { Set($0.pairs.keys) != Set(infoZh.keys) }.map(\.pack), [],
                        "本地化: 各语言包 InfoPlist.strings 的键跟简体那份一致")
            let buildScript = (try? String(contentsOf: sourcesDir.deletingLastPathComponent()
                .appendingPathComponent("build.sh"), encoding: .utf8)) ?? ""
            for (plistKey, catalogKey) in infoZh.sorted(by: { $0.key < $1.key }) {
                expectEqual(catalog.zh[catalogKey] != nil, true, "本地化: InfoPlist.strings 的 \(plistKey) 是 catalog 里的键")
                for info in infoPacks {
                    expectEqual(info.pairs[plistKey], catalog.translations[info.lang]?[catalogKey],
                                "本地化: \(info.pack) InfoPlist.strings 的 \(plistKey) 跟 catalog 一致")
                }
                let english = (catalog.translations["en"]?[catalogKey] ?? "\u{0}")
                    .replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                expectEqual(sourceHas(buildScript, "<key>\(plistKey)</key>\n    <string>\(english)</string>"), true,
                            "本地化: build.sh 写进 Info.plist 的 \(plistKey) 英文原文跟 catalog 的英文一致")
            }

            // ---- 语言协商:系统首选语言列表 → 语言包目录名,规则见 UILanguage ----
            func resolve(_ tags: String...) -> String { UILanguage.resolve(preferredLanguages: tags) }
            expectEqual(resolve("zh-Hans-CN"), "zh-hans", "本地化: zh-Hans-CN → 简体包")
            expectEqual(resolve("zh"), "zh-hans", "本地化: 裸 zh → 简体包")
            expectEqual(resolve("zh-SG"), "zh-hans", "本地化: zh-SG → 简体包")
            expectEqual(resolve("zh-Hant-TW"), "zh-hant", "本地化: zh-Hant-TW → 繁体包")
            expectEqual(resolve("zh-TW"), "zh-hant", "本地化: zh-TW → 繁体包")

            // ---- 跟随系统时的协商结果记 1 秒,手动选的界面语言每次照读(14 章决策 190)----
            do {
                var clock: TimeInterval = 100
                var tags = ["ja-JP"]
                var reads = 0
                let cache = SystemUILanguageCache(now: { clock }, preferredLanguages: { reads += 1; return tags })
                let first = (0..<500).map { _ in cache.language() }
                expectEqual(Set(first) == ["ja"] && cache.resolveCount == 1 && reads == 1, true,
                            "界面语言缓存: 1 秒内查五百次只协商一次")
                tags = ["fr-FR"]
                clock += SystemUILanguageCache.ttl - 0.01
                expectEqual(cache.language(), "ja", "界面语言缓存: 不到 1 秒沿用上次的结果")
                clock += 0.02
                expectEqual([cache.language(), "\(cache.resolveCount)"], ["fr", "2"], "界面语言缓存: 过了 1 秒按新的系统语言重算")
                tags = ["de-DE"]
                cache.invalidate()
                expectEqual(cache.language(), "de", "界面语言缓存: 系统语言 / 地区变了作废之后当场重算")
                clock -= 10
                tags = ["ko-KR"]
                expectEqual(cache.language(), "ko", "界面语言缓存: 时钟往回调不沿用旧结果")
                let l10nSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("lyrimuse/L10n.swift"), encoding: .utf8)) ?? ""
                expectEqual(sourceHas(l10nSource, "static var current: String {\n        if let override = languageOverride, UILanguage.packs.contains(override) { return override }")
                            && sourceHas(l10nSource, "static var languageOverride: String? { UserDefaults.standard.string(forKey: languageOverrideKey) }")
                            && sourceHas(l10nSource, "return systemLanguage.language()")
                            && sourceHas(l10nSource, "forName: NSLocale.currentLocaleDidChangeNotification")
                            && !l10nSource.contains("UILanguage.resolve(preferredLanguages: Locale.preferredLanguages)"), true,
                            "界面语言缓存(契约): 手动选的界面语言每次照读、切换当场生效;只有跟随系统时走缓存,系统地区变了作废")
            }
            expectEqual(resolve("zh-HK"), "zh-hant", "本地化: zh-HK → 繁体包")
            expectEqual(resolve("zh-MO"), "zh-hant", "本地化: zh-MO → 繁体包")
            expectEqual(resolve("zh-Hans-HK"), "zh-hans", "本地化: zh-Hans-HK 显式 Hans 优先于地区码 → 简体包")
            expectEqual(resolve("zh-Hant-CN"), "zh-hant", "本地化: zh-Hant-CN 显式 Hant 优先于地区码 → 繁体包")
            expectEqual(resolve("en-GB"), "en", "本地化: en-GB → 英文包")
            expectEqual(resolve("EN"), "en", "本地化: 大小写不敏感")
            expectEqual(resolve("pl-PL"), "en", "本地化: 没有语言包的系统语言用英文")
            expectEqual(resolve(), "en", "本地化: 首选语言列表为空用英文")
            expectEqual(resolve("pl-PL", "zh-Hans-CN", "en"), "zh-hans", "本地化: 按首选列表顺序取第一个有语言包的")
            expectEqual(resolve("pl", "en-US", "zh-Hans"), "en", "本地化: 前面的语言没有包就看下一项")
            expectEqual(resolve("zhx-Latn", "en"), "en", "本地化: 只认 zh 和 zh- 开头的标签是中文")
            expectEqual(resolve("ja-JP"), "ja", "本地化: ja-JP → 日语包")
            expectEqual(resolve("ko-KR"), "ko", "本地化: ko-KR → 韩语包")
            expectEqual(resolve("pl-PL", "ko", "en"), "ko", "本地化: 列表里先出现的韩语优先于英文")
            expectEqual([resolve("es-ES"), resolve("es-419"), resolve("es-MX"), resolve("pl-PL", "es-AR", "en")], ["es", "es", "es", "es"],
                        "本地化: 各地区的西班牙语都归西语包")
            expectEqual([resolve("fr-FR"), resolve("fr-CA"), resolve("fr-BE"), resolve("pl-PL", "fr-CH", "en")], ["fr", "fr", "fr", "fr"],
                        "本地化: 各地区的法语都归法语包")
            expectEqual([resolve("de-DE"), resolve("de-AT"), resolve("de-CH"), resolve("pl-PL", "de-LI", "en")], ["de", "de", "de", "de"],
                        "本地化: 各地区的德语都归德语包")
            expectEqual([resolve("it-IT"), resolve("it-CH"), resolve("it-SM"), resolve("pl-PL", "it-VA", "en")], ["it", "it", "it", "it"],
                        "本地化: 各地区的意大利语都归意大利语包")
            expectEqual([resolve("pt-BR"), resolve("pt-PT"), resolve("pt"), resolve("PT_br"), resolve("pl-PL", "pt-AO", "en")], ["pt-br", "pt-br", "pt-br", "pt-br", "pt-br"],
                        "本地化: 各地区的葡萄牙语都归巴西葡语包")
            expectEqual([resolve("vi"), resolve("vi-VN"), resolve("VI_vn"), resolve("pl-PL", "vi-VN", "en")], ["vi", "vi", "vi", "vi"],
                        "本地化: 越南语归越南语包")
            expectEqual([resolve("ru"), resolve("ru-RU"), resolve("RU_ua"), resolve("ru-KZ"), resolve("pl-PL", "ru-BY", "en")], ["ru", "ru", "ru", "ru", "ru"],
                        "本地化: 各地区的俄语都归俄语包")
            expectEqual([resolve("uk"), resolve("uk-UA"), resolve("UK_ua"), resolve("pl-PL", "uk-UA", "en"), resolve("uk", "ru"), resolve("ru", "uk")], ["uk", "uk", "uk", "uk", "uk", "ru"],
                        "本地化: 各地区的乌克兰语都归乌克兰语包;系统列表「uk, ru」按首选落到乌克兰语,「ru, uk」落到俄语")
            expectEqual([resolve("th"), resolve("th-TH"), resolve("th_TH"), resolve("TH-th"), resolve("pl-PL", "th-TH", "en"), resolve("th", "en"), resolve("en", "th")], ["th", "th", "th", "th", "th", "th", "en"],
                        "本地化: 各地区的泰语都归泰语包;按首选顺序取第一个有包的")
            expectEqual([resolve("tr"), resolve("tr-TR"), resolve("tr_TR"), resolve("TR-cy"), resolve("pl-PL", "tr-TR", "en"), resolve("tr", "en"), resolve("en", "tr")], ["tr", "tr", "tr", "tr", "tr", "tr", "en"],
                        "本地化: 各地区的土耳其语都归土耳其语包;按首选顺序取第一个有包的")
            expectEqual([0, 1, 2, 5].map { UILanguage.pluralCategory($0, pack: "tr").rawValue }, ["other", "one", "other", "other"],
                        "本地化: 土耳其语数量类别照默认规则算(catalog 里不写变体,取哪类都是同一条)")
            expectEqual([resolve("hi"), resolve("hi-IN"), resolve("hi_IN"), resolve("HI-in"), resolve("pl-PL", "hi-IN", "en"), resolve("hi", "en"), resolve("en", "hi"), resolve("hi-Latn", "en"), resolve("hi_Latn_IN", "hi")], ["hi", "hi", "hi", "hi", "hi", "hi", "en", "en", "hi"],
                        "本地化: 各地区的印地语都归印地语包,拉丁字母印地语(hi-Latn)不归;按首选顺序取第一个有包的")
            expectEqual([0, 1, 2, 5, 11, 21].map { UILanguage.pluralCategory($0, pack: "hi").rawValue }, ["one", "one", "other", "other", "other", "other"],
                        "本地化: 印地语 0 和 1 都是 one(CLDR i = 0 or n = 1)")
            func categories(_ pack: String, _ counts: [Int] = [0, 1, 2]) -> [String] {
                counts.map { UILanguage.pluralCategory($0, pack: pack).rawValue }
            }
            expectEqual(categories("it"), ["other", "one", "other"], "本地化: 意大利语只有 1 用单数、0 用复数")
            expectEqual(categories("pt-br"), ["one", "one", "other"], "本地化: 巴西葡语跟法语一样 0 和 1 用单数")
            expectEqual(categories("fr") + categories("en"), ["one", "one", "other", "other", "one", "other"],
                        "本地化: 法语 0 和 1 用单数,别的语言只有 1")
            expectEqual(categories("ru", [0, 1, 2, 5, 11, 21, 22, 25, 111, 12, 14, 104]),
                        ["many", "one", "few", "many", "many", "one", "few", "many", "many", "many", "many", "few"],
                        "本地化: 俄语按 CLDR 分 one / few / many(个位 1 且不是 11、个位 2～4 且不是 12～14)")
            expectEqual(categories("uk", [0, 1, 2, 5, 11, 12, 14, 21, 22, 25, 104, 111]),
                        ["many", "one", "few", "many", "many", "many", "many", "one", "few", "many", "few", "many"],
                        "本地化: 乌克兰语跟俄语同一套 CLDR 整数规则(1 трек / 2 треки / 5 треків / 21 трек)")
            expectEqual(["ja", "Japanese", "ja_JP", "ko", "Korean", "ko_KR", "es", "Spanish", "es_419", "fr", "French", "fr_CA", "de", "German", "de_AT", "it", "Italian", "it_CH", "pt", "Portuguese", "pt_BR", "pt_PT", "vi", "Vietnamese", "vi_VN", "ru", "Russian", "ru_RU", "uk", "Ukrainian", "uk_UA", "th", "Thai", "th_TH", "tr", "Turkish", "tr_TR", "hi", "Hindi", "hi_IN"].map { UILanguage.pack(forLocalization: $0) ?? "-" },
                        ["ja", "ja", "ja", "ko", "ko", "ko", "es", "es", "es", "fr", "fr", "fr", "de", "de", "de", "it", "it", "it", "pt-br", "pt-br", "pt-br", "pt-br", "vi", "vi", "vi", "ru", "ru", "ru", "uk", "uk", "uk", "th", "th", "th", "tr", "tr", "tr", "hi", "hi", "hi"],
                        "本地化: 别的 App 的日语、韩语、西语、法语、德语、意大利语、葡萄牙语、越南语、俄语、乌克兰语、泰语、土耳其语、印地语本地化目录归对应的包")
            expectEqual(UILanguage.packs.allSatisfy { resolve($0) == $0 && UILanguage.nativeName(of: $0) != $0 }, true,
                        "本地化: 每个语言包认得自己的标签、有自己写法的语言名")
            expectEqual(UILanguage.isTraditionalChineseTag("ja-JP"), false, "本地化: isTraditionalChineseTag 只管 zh 家族")
            expectEqual([resolve("yue-Hant-HK"), resolve("yue"), resolve("yue-HK"), resolve("YUE_hant"), resolve("yue-Hans-CN"), resolve("yue_Hans"),
                         resolve("pl-PL", "yue-Hant-HK", "en"), resolve("en", "yue-Hant-HK")],
                        ["zh-hant", "zh-hant", "zh-hant", "zh-hant", "zh-hans", "zh-hans", "zh-hant", "en"],
                        "本地化: 粤语归中文包 —— 没写文字或写 Hant 归繁体,写 Hans 归简体;按首选顺序取第一个有包的")
            expectEqual(["zh", "zh-Hant-TW", "yue", "yue-Hant-HK", "YUE_hans", "zhx-Latn", "yuex", "ja-JP", ""].map(UILanguage.isChineseFamilyTag),
                        [true, true, true, true, true, false, false, false, false],
                        "本地化: isChineseFamilyTag 认 zh、zh-*、yue、yue-*,不认只是同前缀的别的语言")
            expectEqual(["yue-Hans-CN", "yue-HK", "zh_TW", "zh-Hans-HK"].map(UILanguage.isTraditionalChineseTag), [false, true, true, false],
                        "本地化: isTraditionalChineseTag 认粤语、认下划线写法")
            do {
                let year = { (id: String) -> String in
                    let f = DateFormatter()
                    f.locale = Locale(identifier: id)
                    f.timeZone = TimeZone(identifier: "UTC")
                    f.dateFormat = "y"
                    return f.string(from: Date(timeIntervalSince1970: 1_780_000_000))
                }
                expectEqual([UILanguage.formattingLocaleIdentifier(for: "th", systemCalendar: "gregorian"), UILanguage.formattingLocaleIdentifier(for: "th", systemCalendar: "buddhist"),
                             UILanguage.formattingLocaleIdentifier(for: "th", systemCalendar: ""), UILanguage.formattingLocaleIdentifier(for: "pt-br", systemCalendar: "buddhist")],
                            ["th@calendar=gregorian", "th@calendar=buddhist", "th", "pt-BR"], "本地化: 泰语格式器带上系统日历,其余语言不动")
                expectEqual([UILanguage.thaiList(["Apple Music", "QQ Music", "Spotify"]), UILanguage.thaiList(["Apple Music", "Spotify"]),
                             UILanguage.thaiList(["สี", "แบบอักษร", "เนื้อหา"]), UILanguage.thaiList(["Spotify"])],
                            ["Apple Music, QQ Music และ Spotify", "Apple Music และ Spotify", nil, nil],
                            "本地化: 泰语列表项里有拉丁名时用逗号分隔,纯泰文交给系统")
                expectEqual([year("th@calendar=gregorian"), year("th@calendar=buddhist"), year("th")], ["2026", "2569", "2569"],
                            "本地化: 泰语界面跟系统日历显示年份(Locale(\"th\") 自带佛历)")
            }
            expectEqual(["en", "zh-hans", "zh-hant", "ja", "ko", "es", "fr", "de", "it", "pt-br", "vi", "ru", "uk", "th", "tr", "hi"].map(UILanguage.localeIdentifier(for:)), ["en", "zh-Hans", "zh-Hant", "ja", "ko", "es", "fr", "de", "it", "pt-BR", "vi", "ru", "uk", "th", "tr", "hi"],
                        "本地化: 语言包目录名 → locale 标识")
            expectEqual(["zh_CN", "zh-Hans", "zh", "Chinese", "zh_TW", "zh_HK", "zh-Hant", "en", "en_GB", "English", "Base", "pl_PL"]
                            .map { UILanguage.pack(forLocalization: $0) ?? "-" },
                        ["zh-hans", "zh-hans", "zh-hans", "zh-hans", "zh-hant", "zh-hant", "zh-hant", "en", "en", "en", "-", "-"],
                        "本地化: 别的 App 的本地化目录名归哪个语言包,界面没有的语言不归")

            // ---- 第三条:源码里每一个 L10n.t("字面量") 都必须在 catalog 里 ----
            //
            // 上面两条只对账 catalog 与 生成物,**从不看源码**,于是"加了个 L10n.t 却忘了往 catalog
            // 补词条"这类漏网全绿。而 L10n.t 的兜底是 `bundle.localizedString(forKey:value:key)`
            // —— 找不到就**静默返回键本身**(也就是原始中文),不崩、不空白。表现是英文界面下同一行
            // 中英混排(隔壁「来源」已经是 "Source"、这一格「偏移」还是汉字),极不显眼。
            // 一次性核出 31 个这样的键,分布在歌词管理/歌词窗口/Last.fm 面板/关于页
            // —— 全都是"写代码时顺手 L10n.t 了一下"留下的,没有任何守卫拦得住,故补这一条。
            //
            // 只认**字面量**入参。`L10n.t(someVariable)` 这种拿不到键,自然扫不到,那是接受的
            // 盲区(真要覆盖得做全量语义分析);反过来说,新增文案时别绕开字面量写法。
            // 这是**纯文本扫描**,不区分代码和注释:注释里把一次调用整句写出来,同样算数。
            //    所以注释里引用调用点时别写全(写成「那个 L10n 键」即可),或者干脆把那个键留在
            //    catalog 里 —— 真撞上时红灯信息里会直接点名是哪个键,不难查。
            // 只扫 Sources/lyrimuse(全部调用点都在这个 target;LyrimuseCore 是纯逻辑库、不碰 UI 文案),
            // 顺带把本文件排除在外 —— 下面那条正则的**模式串本身**长得就像一次调用。
            let uiSources = sourcesDir.appendingPathComponent("lyrimuse")
            let callPattern = #/L10n\.t\(\s*"((?:[^"\\]|\\.)*)"\s*\)/#
            var literalKeys: Set<String> = []
            var scannedFiles = 0
            if let walker = FileManager.default.enumerator(atPath: uiSources.path) {
                for case let rel as String in walker where rel.hasSuffix(".swift") {
                    let path = uiSources.appendingPathComponent(rel).path
                    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
                    scannedFiles += 1
                    guard sourceBytes(text, contain: "L10n.t(") else { continue }
                    for m in text.matches(of: callPattern) {
                        literalKeys.insert(
                            String(m.1)
                                .replacingOccurrences(of: "\\n", with: "\n")
                                .replacingOccurrences(of: "\\t", with: "\t")
                                .replacingOccurrences(of: "\\\"", with: "\"")
                                .replacingOccurrences(of: "\\\\", with: "\\"))
                    }
                }
            }
            // 一个都没扫到 = 目录挪了或正则失效,守卫自身失效必须看得见(同 #filePath 那条)。
            expectEqual(scannedFiles > 0 && !literalKeys.isEmpty, true,
                        "本地化: 源码扫描到了 L10n.t 调用点(扫到 \(scannedFiles) 个文件、\(literalKeys.count) 个键)")
            expectEqual(literalKeys.subtracting(catalog.zh.keys).sorted(), [],
                        "本地化: 源码用了但 catalog 里没有的键(英文界面会静默显示中文 —— 补进 Localization/Localizable.xcstrings 再跑 generate-strings.py)")

            // L10n.plural 的键:同样要在 catalog 里,而且英文要写了单数变体(没写就跟 L10n.t 一样,数到 1 还是复数)。
            let pluralPattern = #/L10n\.plural\(\s*"((?:[^"\\]|\\.)*)"\s*,/#
            var pluralKeys: Set<String> = []
            if let walker = FileManager.default.enumerator(atPath: uiSources.path) {
                for case let rel as String in walker where rel.hasSuffix(".swift") {
                    guard let text = try? String(contentsOfFile: uiSources.appendingPathComponent(rel).path, encoding: .utf8)
                    else { continue }
                    guard sourceBytes(text, contain: "L10n.plural(") else { continue }
                    for m in text.matches(of: pluralPattern) { pluralKeys.insert(String(m.1)) }
                }
            }
            expectEqual(!pluralKeys.isEmpty, true, "本地化: 源码扫描到了 L10n.plural 调用点(\(pluralKeys.count) 个键)")
            expectEqual(pluralKeys.subtracting(catalog.zh.keys).sorted(), [],
                        "本地化: L10n.plural 用了但 catalog 里没有的键")
            let english = catalog.translations["en"] ?? [:]
            expectEqual(pluralKeys.filter { english[$0 + "#one"] == nil }.sorted(), [],
                        "本地化: L10n.plural 的键英文要写 plural 变体(one / other)")
            let catalogPluralKeys = Set(english.keys.filter { $0.hasSuffix("#one") }.map { String($0.dropLast(4)) })
            expectEqual(catalogPluralKeys.subtracting(pluralKeys).sorted(), [],
                        "本地化: 写了 plural 变体的键要用 L10n.plural 取(用 L10n.t 取不到单数那条)")
        } else {
            expectEqual(true, false,
                        "本地化: catalog/生成物读不出来 —— 文件缺失,或生成物有重复键")
        }
    }

    // ---- 滑杆刻度:界面里不许再出现"带步长入参的原生 Slider" ----
    //
    // macOS 的 SwiftUI Slider 一旦拿到步长入参,就会在轨道下面画一排刻度点,而且关不掉
    // (没有对应修饰符,底层也不是 NSSlider 包出来的,拿不到 numberOfTickMarks 清零 ——
    // 详见 SettingsDesignSystem.swift 里 SteppedSlider 的注释)。
    //
    // 为什么要上一条守卫而不是"注意点":用户为这排点报过两次。第一次报的是悬浮
    // 歌词那一根,当时就地改掉了;又报了设置页其余**全部**滑杆 —— 因为"每个调用点
    // 自己记得别传"根本挡不住后来新写的滑杆,五处里有四处是那之后新加的。所以改成:量化一律
    // 走 SteppedSlider(它内部那次调用本身不带步长入参,天然不会被算进来),这里盯着别复发。
    //
    // 纯文本扫描,不区分代码和注释(同上面 L10n 那条守卫的盲区)。注释里提到"带步长的那个
    //    构造器"时用中文描述,别把那句调用整句写全,否则会被当成一次真调用。
    // 只看**第一层**参数区:嵌套调用里的同名参数标签(比如 SteppedSlider 自己 body 里
    //    那句 snap 调用)不算,不然它会把自己判红。
    do {
        let uiSources = URL(fileURLWithPath: #filePath)    // …/Sources/lyrimuse-selftest/SourceContractTests.swift
            .deletingLastPathComponent()                   // …/Sources/lyrimuse-selftest
            .deletingLastPathComponent()                   // …/Sources
            .appendingPathComponent("lyrimuse")

        // 从左括号开始做括号配平,只把**深度 1**(也就是这次调用自己的参数区)的字符收集起来。
        // 配不平或超出上限就返回 nil —— 宁可漏报也不误报。
        func topLevelArguments(_ chars: [Character], openIndex: Int) -> String? {
            var depth = 0
            var collected: [Character] = []
            var i = openIndex
            let limit = min(chars.count, openIndex + 4000)
            while i < limit {
                let c = chars[i]
                if c == "(" {
                    depth += 1
                    if depth > 1 { collected.append(c) }
                } else if c == ")" {
                    depth -= 1
                    if depth == 0 { return String(collected) }
                    collected.append(c)
                } else if depth >= 1 {
                    if depth == 1 { collected.append(c) }
                }
                i += 1
            }
            return nil
        }

        let needle = Array("Slider(")
        var scannedFiles = 0
        var directCallSites = 0
        var offenders: [String] = []
        if let walker = FileManager.default.enumerator(atPath: uiSources.path) {
            for case let rel as String in walker where rel.hasSuffix(".swift") {
                guard let text = try? String(contentsOfFile: uiSources.appendingPathComponent(rel).path,
                                             encoding: .utf8) else { continue }
                scannedFiles += 1
                // 逐字符扫在 debug 构建下很慢:不含 Slider( 的文件直接跳过,扫的时候先比首字符。
                guard sourceBytes(text, contain: "Slider(") else { continue }
                let chars = Array(text)
                var i = 0
                while i + needle.count <= chars.count {
                    guard chars[i] == needle[0], Array(chars[i ..< (i + needle.count)]) == needle else { i += 1; continue }
                    // 前一个字符是标识符字符 = 这是 SteppedSlider( / volumeSlider( 这类别的名字,
                    // 不是对原生 Slider 的直接调用。
                    let prev: Character? = i > 0 ? chars[i - 1] : nil
                    let isDirectCall = prev.map { !($0.isLetter || $0.isNumber || $0 == "_") } ?? true
                    if isDirectCall {
                        directCallSites += 1
                        if let args = topLevelArguments(chars, openIndex: i + needle.count - 1),
                           args.contains("step:") {
                            offenders.append(rel)
                        }
                    }
                    i += needle.count
                }
            }
        }
        // 一个都没扫到 = 目录挪了或匹配失效。守卫自身失效必须看得见(同 L10n 那条)。
        expectEqual(scannedFiles > 0 && directCallSites > 0, true,
                    "滑杆刻度: 扫到了对原生 Slider 的直接调用(\(scannedFiles) 个文件、\(directCallSites) 处)")
        expectEqual(offenders.sorted(), [],
                    "滑杆刻度: 这些文件里的 Slider 还带着步长入参 —— 会在轨道下面画一排刻度点,换成 SteppedSlider")
    }

    // ---- 封面消费面必须用高清替代优先的口径----
    //
    // `PlaybackCoordinator.highResArtworkImage` 的契约是"系统那份太小/不像封面时才有值,
    // 否则 nil、消费方退回 artworkImage" —— 也就是说**每个消费面都有义务**写
    // `highResArtworkImage ?? artworkImage`。
    //
    // 为什么要上机械闸:这条口径靠"记得写"维护了三个月,漏了三处才被发现 —— 现象是
    // 「为什么这两个地方的封面不一样」(方大同《白发》,Chrome 里放 YouTube Music),菜单栏
    // 快捷面板显示的是系统给的**一帧 150×84 的 MV 截帧**,而歌词窗口显示的是缓存里正确的
    // 专辑封面。同一天连带查出灵动岛收起态左耳、Last.fm「正在播放」行也漏了同一个 `?? `。
    // 漏了**不会编译报错、也不会崩**,只表现成"两个地方的封面不一样",而新增一个消费面时
    // 最容易忘的就是这一句。
    //
    // 纯文本扫描,同 L10n / 滑杆刻度那两条守卫的盲区:注释里写 `playback.artworkImage`
    // 时**不要**写成 `if let image = playback.artworkImage {` 这种完整取值形态。
    do {
        let uiSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // …/Sources/lyrimuse-selftest
            .deletingLastPathComponent()   // …/Sources
            .appendingPathComponent("lyrimuse")

        // 认"取值"而不是"声明/订阅/赋值":`<something>.artworkImage` 前面有个点、且这一行
        // 不是 @Published 声明、不是 Combine 订阅、不是赋值左值。
        var offenders: [String] = []
        var scannedFiles = 0
        var readSites = 0
        if let walker = FileManager.default.enumerator(atPath: uiSources.path) {
            for case let rel as String in walker where rel.hasSuffix(".swift") {
                guard let text = try? String(contentsOfFile: uiSources.appendingPathComponent(rel).path,
                                             encoding: .utf8) else { continue }
                scannedFiles += 1
                guard sourceBytes(text, contain: ".artworkImage") else { continue }
                for (i, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                where rawLine.contains(".artworkImage") {
                    let line = String(rawLine)
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("//") || trimmed.hasPrefix("///") { continue }
                    guard line.contains(".artworkImage") else { continue }
                    // 声明 / 订阅 / 赋值 / KeyPath —— 都不是"消费"。
                    if line.contains("@Published") || line.contains("$artworkImage")
                        || line.contains("removeDuplicates") || line.contains(".sink")
                        || line.contains("\\.artworkImage") || line.contains("artworkImage = ") {
                        continue
                    }
                    readSites += 1
                    // 消费点必须自带高清替代优先(直接写 `?? `,或走已经包好的 displayArtworkImage)。
                    // 换歌翻牌那枚翻牌(`NotchEarArtworkFlip`)两张都要:换歌时两张都记成旧图;显示哪张它自己按高清替代优先取。
                    if line.contains("highResArtworkImage ?? ") || line.contains("displayArtworkImage")
                        || line.contains("highResImage: playback.highResArtworkImage") {
                        continue
                    }
                    offenders.append("\(rel):\(i + 1)")
                }
            }
        }
        // 一个都没扫到 = 目录挪了或匹配失效,守卫自身失效必须看得见(同前两条守卫)。
        expectEqual(scannedFiles > 0 && readSites > 0, true,
                    "封面口径: 扫到了 artworkImage 的取值点(\(scannedFiles) 个文件、\(readSites) 处)")
        expectEqual(offenders.sorted(), [],
                    "封面口径: 这些地方裸读 artworkImage、没走高清替代优先 —— 会跟别处显示成两张不同的图(写 `highResArtworkImage ?? artworkImage`,或用 displayArtworkImage)")
    }

    // ---- Spotify 原生客户端:通知广告分类 + 位置探针顺带取封面地址的接线----
    //
    // 三处接线漏一处都不报错:LocalPlaybackSource 换曲那一拍要先问通知提示再退 AppleScript(否则每首歌照旧白
    // fork 一次 osascript);SpotifyPositionProbe 的脚本要顺带带回 `spotify url` 与 `artwork url`(否则
    // spotifyArtworkURL 永远 nil、PlaybackCoordinator 那条原图档替代路永远不跑);PlaybackCoordinator 要订阅
    // $spotifyArtworkURL。形态同下面「对齐方式」那条源码扫描守卫(剔注释行再数)。
    do {
        let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let core = sourcesRoot.appendingPathComponent("LyrimuseCore/Local")
        let app = sourcesRoot.appendingPathComponent("lyrimuse")
        func code(_ url: URL) -> String? {
            guard let text = try? String(contentsOfFile: url.path, encoding: .utf8) else { return nil }
            return strippingCommentLines(text)
        }
        func count(_ text: String, _ needle: String) -> Int { text.components(separatedBy: needle).count - 1 }
        if let lps = code(core.appendingPathComponent("LocalPlaybackSource.swift")) {
            expectEqual(count(lps, "classifySpotifyViaAppleScript(forKey:"), 2,
                        "Spotify 通知分类: AppleScript 复核只在两处退路调用:spotifyNativeAdCheckForNewTrack 对不上通知时、字段启发式判中又没有这一条的通知时(现 \(count(lps, "classifySpotifyViaAppleScript(forKey:")) 处)")
            expectEqual(count(lps, "spotifyNativeAdCheckForNewTrack(snapshot: snapshot)") >= 1, true,
                        "Spotify 通知分类: 换曲那一拍要走 spotifyNativeAdCheckForNewTrack")
            expectEqual(lps.contains("SpotifyNotificationHint(userInfo: note.userInfo)"), true,
                        "Spotify 通知分类: Spotify 那条通知的观察者要把 userInfo 解析成 SpotifyNotificationHint")
            expectEqual(lps.contains("SpotifyPositionProbe.shared.setArtworkSink"), true,
                        "Spotify 封面: LocalPlaybackSource 要给位置探针挂 artwork sink")
            expectEqual(lps.contains("BrowserPositionProbe.shared.setArtworkSink"), true,
                        "Spotify 封面: 网页版那条(BrowserPositionProbe)同样要挂 artwork sink")
            expectEqual(count(lps, "unmarkedMusicVideo: Self.snapshotSaysNotMusicVideo("), 2,
                        "Spotify MV: 查缓存用的时长与 MV 键两处都要认「明说不是 MV」")
            expectEqual(lps.contains("guard Self.pollResultIsCurrent(generation: generation"), true,
                        "poll 世代: poll() 要经 pollResultIsCurrent 决定用不用这一轮")
            expectEqual(lps.contains("self.pollAppliedGeneration = generation"), true,
                        "poll 世代: 用了的那一轮要记成已生效")
            expectEqual(lps.contains("pollInvalidatedThrough = pollGeneration"), true,
                        "poll 世代: seek 要把在飞的那几轮记成作废")
            if let mcc = code(core.appendingPathComponent("MediaControlClient.swift")) {
                expectEqual(mcc.contains("return spotifyFallbackCaughtUp(mediaControl, waited:"), true,
                            "Spotify 回退: adaptedSnapshot 问不到 Spotify 时要经 spotifyFallbackCaughtUp 补上等掉的时间")
                expectEqual(mcc.contains("if let fromNotice = spotifyNoticeReading(mediaControl, notice: currentSpotifyNotice(),"), true,
                            "Spotify 回退: 问不到 AppleScript 时先试 Spotify 通知里的位置")
                expectEqual(mcc.contains("snapshot.isMusicVideo = Self.spotifyMusicVideoMark(bundleID: bundleID, mediaType: raw.mediaType)"), true,
                            "Spotify MV: media-control 那份按系统会话类型打视频版标记")
                expectEqual(mcc.contains("return carryingSpotifyMusicVideoMark(spotifyReading(mediaControl), from: mediaControl)"), true,
                            "Spotify MV: adaptedSnapshot 整份顶替后要把视频版标记带过去")
                // 只勾 Apple Music 那条路也要先过切歌那一下的重读(自动识别 / 多选那条见「适配优先」)。
                expectEqual(mcc.contains("guard let snapshot = settledAppleMusicSnapshot() else { return nil }"), true,
                            "Apple Music 切歌: radioAwareAppleMusicSnapshot 要经 settledAppleMusicSnapshot 读")
            }
            if let watcher = code(core.appendingPathComponent("MediaControlStreamWatcher.swift")) {
                expectEqual(watcher.contains("MediaControlClient.noteTitleChangeObserved("), true,
                            "Apple Music 切歌: watcher 看到换歌要把换走的曲名记下来,否则重读那道判据永远不成立")
            } else {
                expectEqual(true, false, "Apple Music 切歌: 读不到 LyrimuseCore/Local/MediaControlStreamWatcher.swift(路径挪了?)")
            }
            if lps.contains("if let hint { MediaControlClient.noteSpotifyNotice(hint) }") == false {
                expectEqual(true, false, "Spotify 回退: 收到 Spotify 那条通知要记进 MediaControlClient.noteSpotifyNotice")
            }
            expectEqual(lps.contains("BrowserPositionProbe.shared.setSpotifyTrackIDSink"), true,
                        "网页版 Spotify 曲目 ID: 位置探针读到的 ID 要接到 noteWebSpotifyTrackID")
            expectEqual(lps.contains("web.key == snapshot.identityKey && web.bundleID == bundleID ? web.id : nil"), true,
                        "网页版 Spotify 曲目 ID: 只写给同一个播放器的同一首")
        } else {
            expectEqual(true, false, "Spotify 接线: 读不到 LyrimuseCore/Local/LocalPlaybackSource.swift(路径挪了?)")
        }
        if let web = code(core.appendingPathComponent("BrowserPositionProbe.swift")) {
            expectEqual(web.contains("img[data-testid=cover-art-image]"), true,
                        "网页版 Spotify 封面: 位置探针 JS 要读 now-playing-widget 里的 cover-art-image")
            expectEqual(web.contains("return parseReading(fromPageOutput:"), true,
                        "网页版 Spotify 封面: probe() 要走 parseReading(带第三段),不能退回只解秒数的老入口")
            expectEqual(web.contains("lead < __CT_SLACK__") && web.contains(#"replacingOccurrences(of: "__CT_SLACK__""#), true,
                        "网页探针精确读数: JS 里的 currentTime 窗口占位符要在执行前替换掉")
            expectEqual(web.contains("js: filledScript(rule.script, expectedDuration: expectedDuration)"), true,
                        "网页探针: 真跑的脚本跟 selftest 跑的 filledSiteScript 是同一份")
        } else {
            expectEqual(true, false, "Spotify 接线: 读不到 LyrimuseCore/Local/BrowserPositionProbe.swift(路径挪了?)")
        }
        if let probe = code(core.appendingPathComponent("SpotifyPositionProbe.swift")) {
            for needle in ["player position", "spotify url of current track", "artwork url of current track"] {
                expectEqual(probe.contains(needle), true, "Spotify 探针脚本要带回 \(needle)")
            }
        } else {
            expectEqual(true, false, "Spotify 接线: 读不到 LyrimuseCore/Local/SpotifyPositionProbe.swift(路径挪了?)")
        }
        // 「在 Spotify 中显示」深链 + 随机键按 `shuffling enabled` 闸控:三个文件各自的接线漏一处
        // 都不会编译失败 —— 菜单那行退回只激活 App、随机键退回无条件显示、两条回读路径对同一状态答案分家。
        if let mpc = code(core.appendingPathComponent("MusicPlaybackController.swift")) {
            expectEqual(count(mpc, "shuffling enabled") >= 2, true,
                        "Spotify 随机闸: extendedControlsState 与 spotifyModePartScript 两段脚本都要读 shuffling enabled(现 \(count(mpc, "shuffling enabled")) 处)")
            expectEqual(count(mpc, "spotifyPlaybackState(fromModePart") >= 3, true,
                        "Spotify 随机 / 循环闸: 声明 + extendedControlsState + playbackMode(for:) 两条回读都要走同一个解析(现 \(count(mpc, "spotifyPlaybackState(fromModePart")) 处)")
            expectEqual(count(mpc, "repeating enabled") >= 2, true,
                        "Spotify 循环闸: extendedControlsState 与 spotifyModePartScript 两段脚本都要读 repeating enabled(现 \(count(mpc, "repeating enabled")) 处)")
            expectEqual(mpc.contains("public static func spotifyCurrentTrackURI()"), true,
                        "Spotify 深链: MusicPlaybackController 要有 spotifyCurrentTrackURI()")
        } else {
            expectEqual(true, false, "Spotify 接线: 读不到 LyrimuseCore/Local/MusicPlaybackController.swift(路径挪了?)")
        }
        if let reveal = code(app.appendingPathComponent("SpotifyReveal.swift")) {
            expectEqual(reveal.contains("MusicPlaybackController.spotifyCurrentTrackURI()"), true,
                        "Spotify 深链: SpotifyReveal 取数走 spotifyCurrentTrackURI")
            expectEqual(reveal.contains("SpotifyURI.deepLink"), true,
                        "Spotify 深链: SpotifyReveal 要经 SpotifyURI.deepLink 过滤,不能把 URI 原样转发")
            expectEqual(reveal.contains("withApplicationAt:"), true,
                        "Spotify 深链: 要交给正在跑的那份 Spotify.app(open(_:withApplicationAt:)),不能按 scheme 默认处理器开")
        } else {
            expectEqual(true, false, "Spotify 接线: 读不到 lyrimuse/SpotifyReveal.swift(路径挪了?)")
        }
        if let lwv = code(app.appendingPathComponent("UI/LyricsMoreMenuModel.swift")) {
            expectEqual(lwv.contains("SpotifyReveal.revealCurrentTrack"), true,
                        "Spotify 深链: 歌词窗「在 %@ 中显示」那行(LyricsMoreMenuModel.revealInPlayer)要给 Spotify 原生分一支走 SpotifyReveal")
        } else {
            expectEqual(true, false, "Spotify 接线: 读不到 lyrimuse/UI/LyricsMoreMenuModel.swift(路径挪了?)")
        }
        if let pc = code(app.appendingPathComponent("PlaybackCoordinator.swift")) {
            expectEqual(pc.contains("s.$spotifyArtworkURL"), true, "Spotify 封面: PlaybackCoordinator 要订阅 $spotifyArtworkURL")
            expectEqual(count(pc, "refreshSpotifyOriginalCover(") >= 2, true,
                        "Spotify 封面: refreshSpotifyOriginalCover 要有声明 + 订阅点那次调用")
            // 封面尺寸一律按像素比(NSImage.pixelWidth,CachedImage.swift 里的 extension),不能用 NSImage.size 的点数:
            // Spotify 图床原图带 797 dpi,2000px 的图 size.width 只有 181,用点数就会把原图当小图丢掉。
            expectEqual(count(pc, "image.size.width"), 0,
                        "封面尺寸: PlaybackCoordinator 里不该再用 image.size.width 比大小(现 \(count(pc, "image.size.width")) 处)")
            expectEqual(count(pc, ".pixelWidth") >= 3, true,
                        "封面尺寸: 系统那份、高清替代候选、Spotify 原图候选都要走 NSImage.pixelWidth(现 \(count(pc, ".pixelWidth")) 处)")
        } else {
            expectEqual(true, false, "Spotify 接线: 读不到 lyrimuse/PlaybackCoordinator.swift(路径挪了?)")
        }
        if let cached = code(app.appendingPathComponent("UI/CachedImage.swift")) {
            expectEqual(cached.contains("image.pixelWidth * image.pixelHeight"), true,
                        "图片缓存: ImageMemoryCache.store 的 cost 要按像素算,不是 NSImage.size 的点数")
            expectEqual(cached.contains("var pixelWidth: Int"), true, "图片缓存: NSImage.pixelWidth 这个 extension 得在 CachedImage.swift 里")
            // 换了 url 取不到时换回占位,不留着上一张图(见 03 章决策 75)。
            let reload = sourceBody(".task(id: url) {", in: cached)
            expectEqual(sourceHas(reload, "let loaded = await ImageMemoryCache.shared.load(url, variant: variant)\n"
                                  + "guard !Task.isCancelled else { return }\nif image !== loaded { image = loaded }")
                        && !sourceHas(reload, "guard let loaded"), true,
                        "图片缓存: CachedImage 换了 url 取不到时换回占位,不把上一张图一直挂着")
        } else {
            expectEqual(true, false, "图片缓存: 读不到 lyrimuse/UI/CachedImage.swift(路径挪了?)")
        }
    }

    // ---- Spotify 走 AppleScript 整份顶替:接线 + 毫秒换算 ----
    //
    // 接线漏了不编译失败:悬浮歌词还在走 media-control;毫秒换算漏了 → duration 大 1000 倍,
    // 进度条分母、口白判据、歌词时长匹配全废。引擎的位置取自 App 的播放状态,没有自己的一份。
    do {
        let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ url: URL) -> String? {
            guard let text = try? String(contentsOfFile: url.path, encoding: .utf8) else { return nil }
            return strippingCommentLines(text)
        }
        func count(_ text: String, _ needle: String) -> Int { text.components(separatedBy: needle).count - 1 }
        if let mcc = code(sourcesRoot.appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift")) {
            expectEqual(mcc.contains("case PlaybackPlayer.spotify.bundleIdentifier:"), true,
                        "Spotify/AppleScript: adaptedSnapshot 要认 Spotify 这一支,不然它还走 media-control")
            expectEqual(count(mcc, "fetchSpotifySnapshot()"), 4,
                        "Spotify/AppleScript: 1 处定义 + 3 个消费点(adaptedSnapshot、snapshotAfterFocusLost、snapshotWhileChannelBroken),现 \(count(mcc, "fetchSpotifySnapshot()")) 处")
            expectEqual(mcc.contains("duration: t.duration() / 1000"), true,
                        "Spotify/AppleScript: Spotify 的 duration 是毫秒,脚本里必须除 1000")
        } else {
            expectEqual(true, false, "Spotify/AppleScript: 读不到 LyrimuseCore/Local/MediaControlClient.swift(路径挪了?)")
        }
    }

    // ---- Last.fm 按播放器排除的接线(「只控制 lastfm 的上送」)----
    //
    // 一份 features.json 键、两侧各一套读写、引擎两处 Last.fm 出口:任何一处漏接都不会编译失败 —— App 存了、
    // 引擎不读,或读了却只挡一处,表现都是"设置里关了、Last.fm 照记"。反向守卫:这项只属于 Last.fm 页,
    // 播放器页与 ListenBrainz 那条漏斗不该出现它(它不是全局「收听历史」)。
    do {
        let sourcesRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let repo = sourcesRoot.deletingLastPathComponent().deletingLastPathComponent()
        func code(_ url: URL) -> String? {
            guard let text = try? String(contentsOfFile: url.path, encoding: .utf8) else { return nil }
            return strippingCommentLines(text)
        }
        func count(_ text: String, _ needle: String) -> Int { text.components(separatedBy: needle).count - 1 }
        if let poller = code(repo.appendingPathComponent("lyrimuse-engine/poller.go")) {
            expectEqual(count(poller, "= lastfmExcluded(p.cur.Bundle)"), 2, "Last.fm 播放器排除: 换曲与单曲循环重开两处开会话都要算一次标记")
            expectEqual(count(poller, "s.lastfmExcluded") >= 1, true, "Last.fm 播放器排除: recordLastfmListen 要按标记跳过镜像与本地日志")
            expectEqual(count(poller, "!lastfmSkip") >= 1, true, "Last.fm 播放器排除: announce 的 now-playing 镜像要按标记跳过")
            expectEqual(count(poller, "!p.sess.lastfmExcluded") >= 1, true, "Last.fm 播放器排除: 退出兜底那条也不挂 Last.fm 收听")
            expectEqual(count(poller, "historyExcluded"), 0, "Last.fm 播放器排除: 全局「收听历史」那版的标记不该残留(ListenBrainz 那条漏斗看自己那份名单 lbExcluded)")
        } else {
            expectEqual(true, false, "Last.fm 播放器排除: 读不到 lyrimuse-engine/poller.go(路径挪了?)")
        }
        if let features = code(repo.appendingPathComponent("lyrimuse-engine/features.go")) {
            expectEqual(features.contains("json:\"lastfm_excluded_bundles,omitempty\""), true, "Last.fm 播放器排除: features.go 的 json 键要叫 lastfm_excluded_bundles")
            expectEqual(features.contains("resolveLastfmExcludedBundles(f.LastfmExcludedBundles)"), true, "Last.fm 播放器排除: loadFeatureFlags 要把它清洗进 featureFlags")
        } else {
            expectEqual(true, false, "Last.fm 播放器排除: 读不到 lyrimuse-engine/features.go(路径挪了?)")
        }
        if let store = code(sourcesRoot.appendingPathComponent("lyrimuse/Settings/FeatureSettingsStore.swift")) {
            expectEqual(store.contains("case lastfmExcludedBundles = \"lastfm_excluded_bundles\""), true, "Last.fm 播放器排除: Swift 侧 CodingKey 要跟 Go 的 json 键逐字相同")
            expectEqual(count(store, "lastfmExcludedBundles") >= 6, true,
                        "Last.fm 播放器排除: 文件字段 / 发布属性 / 快照写 / 读盘 / updateLastfmExclusion 都要接上(现 \(count(store, "lastfmExcludedBundles")) 处)")
        } else {
            expectEqual(true, false, "Last.fm 播放器排除: 读不到 lyrimuse/Settings/FeatureSettingsStore.swift(路径挪了?)")
        }
        if let tab = code(sourcesRoot.appendingPathComponent("lyrimuse/AccountLinkingTab.swift")) {
            expectEqual(count(tab, "PlayerBundleChipsRow(") == 3, true,
                        "Last.fm 播放器排除: 「Scrobble 的播放器」、ListenBrainz「提交收听的播放器」与 Discord「显示哪些播放器」用同一个组件(现 \(count(tab, "PlayerBundleChipsRow(")) 处)")
            expectEqual(count(tab, "updateLastfmExclusion(") >= 1, true, "Last.fm 播放器排除: 勾选要经 updateLastfmExclusion 落盘")
            // 内置播放器与信任列表里的浏览器必须摆进**同一排**芯片:
            // 候选拼装在 playerBundleChoices 里,信任项若又退回一人一行的 SettingsRow 就等于回到旧形态。
            expectEqual(tab.contains("builtIn + trusted"), true, "Last.fm 播放器排除: 内置播放器与信任的浏览器要拼成同一排候选")
        } else {
            expectEqual(true, false, "Last.fm 播放器排除: 读不到 lyrimuse/AccountLinkingTab.swift(路径挪了?)")
        }
        // 行上只有副标题和「选择…」,芯片在浮层里:十几枚芯片摆在行尾会铺成两行。
        if let row = code(sourcesRoot.appendingPathComponent("lyrimuse/Settings/PlayerLinkageRow.swift")) {
            expectEqual(row.contains("Button(L10n.t(\"选择…\")) { showsChips = true }")
                        && row.contains(".popover(isPresented: $showsChips, arrowEdge: .bottom)")
                        && row.contains("L10n.t(\"除 %@ 外\")"), true,
                        "Last.fm 播放器排除: 芯片收进「选择…」弹出的浮层,副标题写全部 / 除了哪几个")
        } else {
            expectEqual(true, false, "Last.fm 播放器排除: 读不到 lyrimuse/Settings/PlayerLinkageRow.swift(路径挪了?)")
        }
        // ---- 电台:两条链路都要把"整档节目"的值换成单曲口径----
        //
        // 判据是载荷里的 radioStationHash;换值必须发生在**构造快照那一处**,好让下游(伺服 / 锚点 /
        // 歌词引擎 / 打卡阈值 / 歌词缓存的 resolved_duration)一行都不用改。漏任一处的表现都是
        // "歌词出来了但进度全错" 或 "缓存里存了整档节目的时长",不会编译失败。
        do {
            let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            func text(_ rel: String) -> String? {
                try? String(contentsOfFile: repoRoot.appendingPathComponent(rel).path, encoding: .utf8)
            }
            if let mcc = text("lyrimuse/Sources/LyrimuseCore/Local/MediaControlClient.swift") {
                expectEqual(mcc.contains("radioStationHash"), true, "电台: RawPayload 要解 radioStationHash 这个判据字段")
                expectEqual(mcc.contains("RadioTrackClock.advance("), true, "电台: 位置要走 RadioTrackClock(纯算术在 Core,selftest 钉住)")
                // 反向守卫:电台的 duration **必须原样传**,置成 nil 的话,
                // 结果 LocalPlaybackSource 建进度锚点那一支的闸 `duration > 0` 不成立、锚点建不起来,
                // 电台放到歌也没有歌词。这一侧的 duration 只影响进度条分母,不写歌词缓存。
                expectEqual(mcc.contains("duration: isRadio ? nil"), false,
                            "电台: App 侧不能把 duration 置空 —— 进度锚点以 duration > 0 为闸,置空等于整档没歌词")
                expectEqual(sourceHas(mcc, "let positions: [Double?] = [amazonPosition, radioPosition, pine?.position, cog?.position, iina?.position, vlc?.position, bodian?.position, swinsian?.position, foobarLoop, stretched]"), true,
                            "电台: 位置要用自己那块单曲表,取不到再退回原读数")
                expectEqual(mcc.contains("guard mediaControl.isRadio != true || perTrackRadio else { return mediaControl }"), true,
                            "电台: 整档节目口径的台不能借 AppleScript 那份位置(它同样是整档节目的);只有判成单曲位置的那首才借")
                // 起表时刻(现象是「歌词进度偏慢」):必须用 stream watcher 观察到
                // 换歌的那一刻,不是这一拍轮询的时刻。差的那 0.4~1.8 秒会变成整首歌的恒定滞后,
                // 而这条链路断了不会编译失败 —— 只是位置又从 0 起,表现成"整首歌恒慢一点"。
                expectEqual(mcc.contains("startedAt: Self.lastTrackChangeObserved(forKey: trackKey)"), true,
                            "电台: 起表要用观察到换歌的那一刻,不是轮询那一拍")
                // 落盘副本:重启后接得回去。这两处任一断掉都不会编译失败 ——
                // 只是又变回"一重启就从 0 起",而那正是现象是过的现象。
                expectEqual(mcc.contains("RadioClockFile.restorable("), true, "电台: 冷启动要尝试接上一个进程的表")
                expectEqual(mcc.contains("RadioClockFile.write(record)"), true, "电台: 推进时要落盘,否则下次没得接")
                // 「只勾了 Apple Music」这条路:它走纯 JXA,AppleScript 拿不到
                // radioStationHash,于是电台整层在这一种配置下曾经完全不生效 —— 而判据本身一处
                // bundleID 都不认,所以这是唯一不生效的配置。退回去直接调 fetchAppleMusicSnapshot
                // 不会编译失败,只会让电台在那种配置下再次"安静地没有"。
                expectEqual(sourceHas(mcc, "if players == [.appleMusic] {\n            forgetPausedFocusPreference()\n            return radioAwareAppleMusicSnapshot()\n        }"), true,
                            "电台: 只勾 Apple Music 那条路要过 radioAwareAppleMusicSnapshot,不能直接调 fetchAppleMusicSnapshot")
                expectEqual(mcc.contains("radio.perTrack ? playable.markedRadio() : playable.withRadio(position: radio.position)"), true,
                            "电台: 纯 JXA 那条路同样要把位置换成单曲表(否则判据补上了、位置还是整档节目的);单曲位置的台保留 AppleScript 读数")
                expectEqual(mcc.contains("guard raw.bundleIdentifier == PlaybackPlayer.appleMusic.bundleIdentifier else { return nil }"), true,
                            "电台: 探针必须核对 Now Playing 焦点是 Apple Music —— 别人的台标哈希不能扣到 Music.app 头上")
            } else {
                expectEqual(true, false, "电台: 读不到 LyrimuseCore/Local/MediaControlClient.swift(路径挪了?)")
            }
            // withRadio 的形状:MediaControlSnapshot 的 memberwise init 是 internal,
            // selftest 够不着,只能在源文本上钉住这三件事。三件都不会编译失败,错了只会安静地错。
            if let mcs = text("lyrimuse/Sources/LyrimuseCore/Local/MediaControlSnapshot.swift") {
                expectEqual(mcs.contains("elapsedTime: position, playing: playing"), true,
                            "电台: withRadio 要把位置换成单曲表")
                expectEqual(mcs.contains("anchorElapsedTime: position, isRadio: true"), true,
                            "电台: withRadio 的锚点要跟着换 —— 留着原值,下游判「是不是开播锚点」会按整档节目的钟解读")
                // 只有 withRadio 是这个形状:withAlbum 那处是 `album: newAlbum, duration: duration`,
                // withDuration 那处是 `album: album, duration: newDuration`。
                expectEqual(mcs.contains("album: album, duration: duration,"), true,
                            "电台: withRadio 不能动 duration(置空会让进度锚点建不起来,整档没歌词)")
            } else {
                expectEqual(true, false, "电台: 读不到 LyrimuseCore/Local/MediaControlSnapshot.swift(路径挪了?)")
            }
            // 被歌词顶掉的署名:引擎发布、App 读。两个进程靠一个**约定的文件名**
            // 通信,改一边不改另一边不会编译失败,只会安静地失效 —— 而失效的后果比不修
            // 更糟(引擎按真署名写歌词缓存,App 按脏署名查,一条都查不到)。
            let artistFixFile = "lyrimuse-player-artist-fix.json"
            if let paf = text("lyrimuse/Sources/LyrimuseCore/Local/PlayerArtistFix.swift") {
                expectEqual(paf.contains(artistFixFile), true,
                            "署名纠正: App 读的文件名要跟引擎写的那个一致")
            } else {
                expectEqual(true, false, "署名纠正: 读不到 LyrimuseCore/Local/PlayerArtistFix.swift(路径挪了?)")
            }
            if let sweep = text("lyrimuse-engine/lyricsfillsweep.go") {
                expectEqual(sweep.contains("\"-player-artist-fix.json\""), true,
                            "署名纠正: 引擎那边要把这条通道的路径注册上,否则永远不发布")
            } else {
                expectEqual(true, false, "署名纠正: 读不到 lyrimuse-engine/lyricsfillsweep.go(路径挪了?)")
            }
            // 共享限流窗口:同样靠约定的文件名和键通信,改一边不改另一边只会安静失效。
            if let shared = text("lyrimuse-engine/sharedcooldown.go") {
                expectEqual(shared.contains("\"\(OutboundCooldowns.itunesSearchKey)\""), true,
                            "共享限流窗口: iTunes 搜索的键两边写法一致")
                expectEqual(shared.contains("\"\(OutboundCooldowns.musicBrainzKey)\""), true,
                            "共享限流窗口: MusicBrainz 的键两边写法一致")
                expectEqual(shared.contains("\"\(OutboundCooldowns.lastfmKey)\""), true,
                            "共享限流窗口: Last.fm 的键两边写法一致")
                expectEqual(shared.contains("`json:\"endpoints\"`"), true,
                            "共享限流窗口: JSON 形状两边一致")
            } else {
                expectEqual(true, false, "共享限流窗口: 读不到 lyrimuse-engine/sharedcooldown.go(路径挪了?)")
            }
            if let sweep2 = text("lyrimuse-engine/lyricsfillsweep.go") {
                expectEqual(OutboundCooldowns.fileName, "lyrimuse-outbound-cooldowns.json",
                            "共享限流窗口: App 读写的文件名")
                expectEqual(sweep2.contains("\"-outbound-cooldowns.json\""), true,
                            "共享限流窗口: 引擎那边要把同名文件注册上")
            }
            if let mcc2 = text("lyrimuse/Sources/LyrimuseCore/Local/MediaControlClient.swift") {
                expectEqual(mcc2.contains("let raw = rawSnapshot(players: players)")
                                && mcc2.contains("to: PlayerOpenFile.applied(to: PlayerTitleSplit.applied(to: PinePlayerInfo.adapted(PlayerSubtitles.adapted(raw))))))")
                                && mcc2.contains("PlayerPreviewFix.applied(to: PlayerArtistFix.applied(to: identified, state: fixState))")
                                && mcc2.contains("fetchSnapshotWithProvenance(players: players).snapshot"), true,
                            "署名纠正: 要套在取快照的唯一出口上(fetchSnapshot 也经它),漏了哪条路那条路就还是脏的")
                // 封面是另一次独立取回的载荷。两条封面路(系统级焦点 / per-client 探针)
                // 都要过同一把尺子,否则核对恒不相等、封面被无声无息地丢光。
                expectEqual(mcc2.contains("PlayerArtistFix.correctedTrackKey(bundle: bundleID"), true,
                            "署名纠正: fetchArtwork 的曲目身份要过纠正")
            } else {
                expectEqual(true, false, "署名纠正: 读不到 LyrimuseCore/Local/MediaControlClient.swift(路径挪了?)")
            }
            if let lps2 = text("lyrimuse/Sources/LyrimuseCore/Local/LocalPlaybackSource.swift") {
                // 换歌判定与封面核对必须是同一把尺子。用回 trackKey 的话,署名不可信的播放器
                // 换歌头几秒身份会抖好几次,取图的完成回调每次都被丢 —— 表现是永远没有封面,
                // 而且不报错。
                expectEqual(lps2.contains("let key = snapshot.identityKey"), true,
                            "署名纠正: 换歌判定要用剔除过署名的身份")
            } else {
                expectEqual(true, false, "署名纠正: 读不到 LyrimuseCore/Local/LocalPlaybackSource.swift(路径挪了?)")
            }
            if let mcs2 = text("lyrimuse/Sources/LyrimuseCore/Local/MediaControlSnapshot.swift") {
                expectEqual(mcs2.contains("PlayerArtistFix.correctedTrackKey(bundle: bundleIdentifier"), true,
                            "署名纠正: identityKey 要委托给封面核对用的同一个函数,别各写一遍")
            } else {
                expectEqual(true, false, "署名纠正: 读不到 LyrimuseCore/Local/MediaControlSnapshot.swift(路径挪了?)")
            }
            if let probe = text("lyrimuse/Sources/LyrimuseCore/Local/NowPlayingClientsProbe.swift") {
                expectEqual(probe.contains("PlayerArtistFix.correctedTrackKey("), true,
                            "署名纠正: per-client 探针取回的封面同样要过纠正")
            } else {
                expectEqual(true, false, "署名纠正: 读不到 LyrimuseCore/Local/NowPlayingClientsProbe.swift(路径挪了?)")
            }
            if let src = text("lyrimuse-engine/appsource.go") {
                expectEqual(src.contains("rawTitle, rawArtist := t.Raw.Title, t.Raw.Artist\n")
                                && src.contains("j.fixedTrack(rec.Player, rawTitle, rawArtist, t.Raw.Album"), true,
                            "署名纠正: 引擎要拿 App 状态里的原始标签判,纠正后的署名看不见署名在变")
            } else {
                expectEqual(true, false, "署名纠正: 读不到 lyrimuse-engine/appsource.go(路径挪了?)")
            }
            // ---- 播放器先推占位图、真封面晚几秒才推 ----
            //
            // 酷狗 3.3.2 换歌后头 8 秒推的是它内置的那张蓝底黑胶唱片。那是一张合法的
            // 600×600 JPEG,取图路上没有任何一道判据识破得了它 —— 只确认一次的话整首歌都挂着
            // 它,而引擎那边还会把它永久写成 cover_source=device(之后一律不再换源)。
            if let lps3 = text("lyrimuse/Sources/LyrimuseCore/Local/LocalPlaybackSource.swift") {
                expectEqual(lps3.contains("artworkConfirmDelays: [TimeInterval] = ["), true,
                            "封面沉降: 二次确认要是一张间隔表,只确认一次会整首歌卡在占位图上")
                expectEqual(lps3.contains("for delay in Self.artworkConfirmDelays {"), true,
                            "封面沉降: 间隔表要真的逐档跑")
                if let r = lps3.range(of: "confirmData != self.artworkData else {") {
                    let tail = lps3[r.upperBound...].prefix(900)
                    expectEqual(sourceHas(tail, "continue\n                }") && !tail.prefix(700).contains("return\n"), true,
                                "封面沉降: 某一档读空要 continue 不能 return,否则撞上一次空载荷就没有第二次机会")
                } else {
                    expectEqual(true, false, "封面沉降: 找不到二次确认那道 guard")
                }
                // 首轮没等到这首的图(载荷仍是上一首的 / 洛雪标题换了图还是上一首的 / 是登记在案的占位图)不能当成"没有封面"清空:
                // Spotify 换歌后系统侧常要 3~30 秒才切过来,清空会让歌词窗口整窗回落再闪回来。
                expectEqual(lps3.components(separatedBy: "holdingPrevious = true").count - 1, 4,
                            "封面沉降: 载荷仍是上一首的、洛雪图还是上一首的、认出占位图、同一首换文件后没取到图,四种都要留着旧封面等二次确认")
                expectEqual(lps3.contains("expected=\\(expectedKey, privacy: .public), dropping"), false,
                            "封面沉降: 重试打满仍是别的歌的图时别再把封面置空")
                // 清旧封面在确认循环里做,别交给定时器:确认间隔和兜底期限都是 3 秒,必然撞在同一档上。
                expectEqual(lps3.contains("if holdingPrevious, waited >= Self.artworkHoldLimit {"), true,
                            "封面沉降: 等不到真图时要在确认循环里按期限清旧封面")
                expectEqual(lps3.contains("after: Self.artworkConfirmDelays.first.map"), false,
                            "封面沉降: 兜底期限别再按第一档确认去推,会跟第二档撞上")
                // 二次确认换上真图时要撤兜底任务,不然留着旧封面那条路上它几秒后会把真封面清掉。
                if let r = lps3.range(of: "artwork confirm pass replaced cover after") {
                    let tail = lps3[r.upperBound...].prefix(500)
                    expectEqual(tail.contains("self.artworkStaleTimeoutTask?.cancel()"), true,
                                "封面沉降: 二次确认换上真图时要一起撤掉兜底任务")
                } else {
                    expectEqual(true, false, "封面沉降: 找不到二次确认换图那段")
                }
            } else {
                expectEqual(true, false, "封面沉降: 读不到 LyrimuseCore/Local/LocalPlaybackSource.swift(路径挪了?)")
            }
            // 歌词窗口的"暗底"判定要跟实际画的背景同源:背景按「高清替代 ?? 系统那份」烘焙,
            // Spotify 在系统那份还没有时会先挂原图档,只看系统那份的话暗背景上是深色字。
            if let win = text("lyrimuse/Sources/lyrimuse/UI/LyricsWindowView.swift") {
                expectEqual(win.contains("return playback.artworkData != nil || playback.highResArtworkImage != nil"), true,
                            "封面沉降: 歌词窗口判「有封面背景」要把高清替代算进去")
            } else {
                expectEqual(true, false, "封面沉降: 读不到 LyricsWindowView.swift(路径挪了?)")
            }
            // Spotify 原图档挂上之后,系统封面到货 / 被清掉都不该把它撤掉再放回(中间背景整块消失一下)。
            if let pc = text("lyrimuse/Sources/lyrimuse/PlaybackCoordinator.swift") {
                expectEqual(pc.contains("if let applied = spotifyCoverAppliedURL, applied == s.spotifyArtworkURL, highResArtworkImage != nil {"), true,
                            "封面沉降: 高清替代那条路别撤当前这首的 Spotify 原图")
            } else {
                expectEqual(true, false, "封面沉降: 读不到 PlaybackCoordinator.swift(路径挪了?)")
            }
            // 交给引擎的设备封面像不像封面只在 App 判:发布当前封面先过 artworkForEngine,引擎拿到就用。
            if let psf = text("lyrimuse/Sources/LyrimuseCore/Local/PlaybackStateFile.swift"),
               let r = psf.range(of: "public func noteArtwork(_ data: Data?) {") {
                expectEqual(psf[r.upperBound...].prefix(160).contains("guard let data = Self.artworkForEngine(data) else {"), true,
                            "设备封面: 发布当前封面要先过 artworkForEngine")
                expectEqual(psf[r.upperBound...].prefix(400).contains("if let frame = Self.videoFrameForEngine(data) {"), true,
                            "设备封面: 不像封面的按视频帧交(videoFrameForEngine)")
            } else {
                expectEqual(true, false, "设备封面: 读不到 PlaybackStatePublisher.noteArtwork(改名了?)")
            }
            // ---- 换下来的大表在后台析构(BackgroundRelease) ----
            do {
                let freed = ReleaseThreadLog()
                var table: [String: ReleaseProbe]? = ["a": ReleaseProbe(freed), "b": ReleaseProbe(freed)]
                let old = BackgroundRelease(table)
                table = nil
                expectEqual(freed.seen.count, 0, "后台析构: 原来的变量置空时旧表还握着,不在这条线程上放")
                old.inBackground()
                let done = DispatchSemaphore(value: 0)
                BackgroundRelease.afterPending { done.signal() }
                expectEqual(done.wait(timeout: .now() + 10) == .success, true, "后台析构: 排在后面的活会跑")
                expectEqual(freed.seen, [false, false], "后台析构: 两条都在后台线程上放掉,afterPending 排在放完之后")
                expectEqual(table == nil, true, "后台析构: 原来的变量已经空了")
            }
            // 歌词管理那份快照同样是几万条:换上新的、清空都经 replaceSnapshot / applySummaries,旧的交后台放。
            if let store = text("lyrimuse/Sources/lyrimuse/LyricsManager/EnrichCacheStore.swift") {
                expectEqual(sourceHas(sourceBody("private func replaceSnapshot(", in: store), "let old = BackgroundRelease(raw, reloadBase)"), true,
                            "后台析构: 歌词管理换快照时旧的交后台")
                expectEqual(sourceHas(sourceBody("private func applySummaries(", in: store), "let old = BackgroundRelease(summaries,"), true,
                            "后台析构: 歌词管理换列表时旧的交后台")
                expectEqual(["raw = snapshot", "raw = EnrichRawSnapshot()", "raw = result.raw"].filter {
                    store.contains("\n            \($0)\n") || store.contains("\n        \($0)\n")
                }, [], "后台析构: 歌词管理的快照不绕过 replaceSnapshot 直接换")
                expectEqual(sourceHas(sourceBody("private func dropSnapshotIfIdle()", in: store),
                                      "BackgroundRelease.afterPending { _ = malloc_zone_pressure_relief(nil, 0) }"), true,
                            "后台析构: 催分配器还页排在放完之后,不占主线程")
            } else {
                expectEqual(true, false, "后台析构: 读不到 EnrichCacheStore.swift(路径挪了?)")
            }
            // ---- 歌词缓存直读(EnrichCacheReader)的线程与卡顿 ----
            //
            // 它是 @MainActor,静态缓存(整份条目、宽松索引、正文小文件……)没有锁。Swift 5 模式下从
            // Task.detached 里同步调它只报警告、不切线程,于是后台线程跟轮询并发改同一批字典。
            let nonisolatedReaderAPIs = ["nativeSizedCoverURL", "coverAlbumVerified", "artistTitleKey",
                                         "coverURLString", "coverIndexByArtistTitle", "indexFileName"]
            for rel in ["lyrimuse/Sources/lyrimuse/UI/LyricsWindowView.swift",
                        "lyrimuse/Sources/lyrimuse/UI/IdleStandbyView.swift"] {
                guard let src = text(rel) else {
                    expectEqual(true, false, "缓存直读: 读不到 \(rel)(路径挪了?)")
                    continue
                }
                var offending: [String] = []
                var rest = Substring(src)
                while let r = rest.range(of: "Task.detached") {
                    guard let open = rest[r.upperBound...].firstIndex(of: "{") else { break }
                    var depth = 0
                    var end = open
                    for i in rest[open...].indices {
                        if rest[i] == "{" { depth += 1 }
                        if rest[i] == "}" { depth -= 1; if depth == 0 { end = i; break } }
                    }
                    let body = rest[open...end]
                    var scan = body
                    while let c = scan.range(of: "EnrichCacheReader.") {
                        let name = scan[c.upperBound...].prefix { $0.isLetter || $0.isNumber }
                        if !nonisolatedReaderAPIs.contains(String(name)) { offending.append(String(name)) }
                        scan = scan[c.upperBound...]
                    }
                    rest = rest[end...]
                }
                expectEqual(offending, [], "缓存直读: \(rel) 在 Task.detached 里调了只许主线程用的 EnrichCacheReader")
            }
            // 「歌词管理」改完之后的重读、以及内存压力让出之后的重建,都不能在主线程同步解 32MB 的索引
            // (release 实测 125~200ms,四个展示面一起卡)。
            if let reader = text("lyrimuse/Sources/LyrimuseCore/Local/EnrichCacheReader.swift"),
               let lps = text("lyrimuse/Sources/LyrimuseCore/Local/LocalPlaybackSource.swift") {
                expectEqual(reader.contains("static func reloadNow("), false,
                            "缓存直读: 强制重读别再是同步解码")
                expectEqual(sourceHas(sourceBody("private static func loadEntries() ->", in: reader),
                                      "if cachedEntries == nil, !releasedUnderMemoryPressure { decodeColdStart() }"), true,
                            "缓存直读: 压力让出后正在重建时 loadEntries 不解,冷启动走后台解码")
                expectEqual(reader.contains("makeMemoryPressureSource(eventMask: [.critical], queue: .main)"), true,
                            "缓存直读: 只在内存「严重」时让出缓存,警告级别不让(见 15 章决策 28)")
                // 清空时旧的几万条不能在主线程上析构:清空只走 dropDecoded,里面置空的每一张表都先交给 BackgroundRelease。
                expectEqual(sourceHas(sourceBody("public static func installMemoryPressureRelief()", in: reader), "dropDecoded()"), true,
                            "缓存直读: 内存压力让出走 dropDecoded")
                let dropped = sourceBody("private static func dropDecoded()", in: reader)
                let cleared = dropped.components(separatedBy: " = nil").dropLast()
                    .compactMap { $0.split(whereSeparator: { !$0.isLetter }).last.map(String.init) }
                let heldArgs = dropped.components(separatedBy: "BackgroundRelease(").dropFirst().first?
                    .components(separatedBy: ")").first ?? ""
                let held = Set(heldArgs.split(whereSeparator: { !$0.isLetter }).map(String.init))
                expectEqual(cleared.count >= 8, true, "缓存直读: dropDecoded 里认得出置空的那几张表")
                expectEqual(cleared.filter { $0 != "cachedMTime" && !held.contains($0) }, [],
                            "缓存直读: dropDecoded 置空的表都先交后台析构(见 15 章决策 218)")
                for table in ["cachedEntries", "cachedAliasTables"] {
                    expectEqual(reader.components(separatedBy: "\(table) = nil").count - 1, 1,
                                "缓存直读: \(table) 只在交后台析构的那一处置空")
                }
                if let r = lps.range(of: "public func forceReloadLyricsForCurrentTrack() {") {
                    let body = lps[r.upperBound...].prefix(700)
                    expectEqual(body.contains("EnrichCacheReader.reloadSoon()"), true,
                                "缓存直读: 强制重读要走后台解码")
                } else {
                    expectEqual(true, false, "缓存直读: 找不到 forceReloadLyricsForCurrentTrack")
                }
                expectEqual(lps.contains("&& !enrichRebuilding) {"), true,
                            "缓存直读: 重建期间同一首歌不因版本变化去重灌")
            } else {
                expectEqual(true, false, "缓存直读: 读不到 EnrichCacheReader / LocalPlaybackSource(路径挪了?)")
            }
            if let enrich = text("lyrimuse-engine/enrich.go") {
                expectEqual(enrich.components(separatedBy: "go settleDeviceCover(").count - 1, 3,
                            "封面沉降: 首次解析(开头取到、收尾才取到)和已有条目升级三处都要盯后面那几秒,少挂一处那条路上的占位图就永久留下")
            } else {
                expectEqual(true, false, "封面沉降: 读不到 lyrimuse-engine/enrich.go(路径挪了?)")
            }
            if let lps = text("lyrimuse/Sources/LyrimuseCore/Local/LocalPlaybackSource.swift") {
                // 主持人说话那一段收歌词。判定必须用**快照里没被夹过的**位置:
                // 进度锚点会把位置夹在 [0, duration],从那边永远看不到"越过曲长"。
                expectEqual(lps.contains("RadioTrackClock.passedTrackEnd("), true,
                            "电台: 越过真曲长要把歌词收掉(主持人说话那一两分钟)")
                expectEqual(lps.contains("private var lyricLinesSuppressed: Bool { radioTrackFinished || isCurrentTrackAdBreak }")
                            && sourceHas(lps, "if lyricLinesSuppressed {\n            clearLineDisplay()"), true,
                            "电台 / 广告: 收歌词的闸要挂在 20Hz 那条 tick 上,不然只有 2 秒轮询那一拍生效")
                expectEqual(lps.contains("syncEngine.hasContent, !lyricLinesSuppressed else {")
                            && lps.contains("if !lyricLinesSuppressed, let pos = anchor?.extrapolatedPositionMs() ?? pausedPositionMs {"), true,
                            "电台 / 广告: 暂停时那一次解析、展示面改宽度时那一次发布也要先看 lyricLinesSuppressed")
                // 台卡:开台那一刻是唯一能拿到台名台标的时机,漏抓就永远没有。
                expectEqual(lps.contains("RadioStationCardFile.stationName("), true,
                            "电台: 开台那一刻要把台名记下来(口白期间系统什么都不给)")
                // 台卡也算「不是歌」:不收的话开台那几十秒会走到「搜索歌词中…」再到
                // 「暂无歌词」——现象是过一次。判据要跟引擎那侧的 radioStationCard 同义。
                expectEqual(lps.contains("let finished = stationCardName != nil || RadioTrackClock.passedTrackEnd("), true,
                            "电台: 台卡期间要跟口白一样收歌词,不能当成一首歌去搜")
                expectEqual(lps.contains("noteRadioStationArtwork(data, forKey: expectedKey)"), true,
                            "电台: 台标要在取图落地那一刻补进台卡(台卡那一拍常常还没有图)")
                // 时间轴校正分流:电台上调的必须落进电台那一档。写错桶不会报错,
                // 表现是"正常播放这首歌反而不准了"——实测正常播放本来是对的,这是整个需求的要害。
                expectEqual(lps.contains("LyricsOffsetStore.shared.nudgeRadio(by: deltaMs, forKey: radioKey)"), true,
                            "电台: 微调要落进电台那一档,不能写进按曲目那层")
                expectEqual(lps.contains("radioKey: radioKey"), true,
                            "电台: 生效偏移要把电台那一层算进去,否则调了没反应")
            } else {
                expectEqual(true, false, "电台: 读不到 LyrimuseCore/Local/LocalPlaybackSource.swift(路径挪了?)")
            }
            // 三个展示面在口白期间都要把歌词那一格换成「口白」。少一个不会编译失败,只会那一面
            // 继续显示「搜索歌词中…」——元数据在口白期间还停在上一首,拦不住就是这个后果。
            // 四个面,不是三个(对拍报的就是漏掉的那一个:歌词窗口的**空状态**
            // 那一格,跟它的元数据行是两条独立分支)。菜单栏面板走的是共用判定链 LyricsLineDisplay。
            for (rel, face) in [("lyrimuse/Sources/lyrimuse/UI/NotchLyricsView.swift", "灵动岛"),
                                ("lyrimuse/Sources/lyrimuse/UI/LyricsOverlayView.swift", "桌面悬浮歌词"),
                                ("lyrimuse/Sources/lyrimuse/UI/LyricsWindowView.swift", "歌词窗口"),
                                ("lyrimuse/Sources/lyrimuse/MenuBar/MenuBarPanel.swift", "菜单栏面板")] {
                if let face_text = rel.hasSuffix("/NotchLyricsView.swift")
                    ? notchCardSourceIfReadable({ text("lyrimuse/Sources/lyrimuse/UI/" + $0) }) : text(rel) {
                    expectEqual(face_text.contains("L10n.t(\"口白\")"), true, "电台: \(face)要显示「口白」")
                    // 歌词窗口有**三条**独立分支:元数据行(lyricsKind)、空状态(emptyStateSpec),
                    // 以及整段歌词列表那一栏(rightPane)。每漏一条都出过一次现象是障:
                    // 只补元数据行 → 标题对了、中间那格还在转圈搜(第一次截图);
                    // 再补空状态仍不够 → 口白期间上一首的 allLines 原样留着,走不到空状态,
                    // 那一栏继续滚上一首的词(第二次截图)。灵动岛 / 悬浮窗只显示
                    // "当前这一行",各自的 isRadioTalkBreak 分支天然盖住,唯独这里是整段列表。
                    if rel.hasSuffix("LyricsWindowView.swift") {
                        // 判定顺序(口白排在搜索中之前)在 Core,lyrics-window 组有行为测试;这里只钉
                        // 视图确实走那套判定、并给口白配了文案。
                        expectEqual(face_text.contains("LyricsWindowEmptyState.resolve(")
                                    && face_text.contains("case .radioTalk: text = L10n.t(\"口白\")"), true,
                                    "电台: 歌词窗口的空状态那一格也要认口白,不能只改元数据行")
                        expectEqual(face_text.contains("private var lyricsOnHold: Bool { playback.isRadioTalkBreak || playback.isCurrentTrackAdBreak }")
                                    && sourceHas(face_text, "if lyricsOnHold {\n            // 口白、广告期间不显示任何歌词"), true,
                                    "电台 / 广告: 歌词窗口的歌词列表那一栏要在口白、广告期间整段挡掉(闸要排在 allLines.isEmpty 之前)")
                    }
                } else {
                    expectEqual(true, false, "电台: 读不到 \(rel)(路径挪了?)")
                }
            }
            if let watcher = text("lyrimuse/Sources/LyrimuseCore/Local/MediaControlStreamWatcher.swift") {
                expectEqual(watcher.contains("MediaControlClient.noteTrackChangeObserved(key: changed, at: at)"), true,
                            "电台: watcher 看到换歌要把时刻记下来,否则上面那个 startedAt 恒为 nil")
            } else {
                expectEqual(true, false, "电台: 读不到 LyrimuseCore/Local/MediaControlStreamWatcher.swift(路径挪了?)")
            }
            if let enrich = text("lyrimuse-engine/enrich.go") {
                // 引擎那侧的对称守卫:台卡不能拿去搜歌词,否则每开一次台就往歌词缓存里
                // 写一条 `|台名|` 空壳(发现时已攒了 6 条)。判据在 radiostationcard.go,Go 单测钉住。
                expectEqual(enrich.contains("if radioStationCard(radio, artist, title) {"), true,
                            "电台: 引擎不能把台卡写进歌词缓存")
            } else {
                expectEqual(true, false, "电台: 读不到 lyrimuse-engine/enrich.go(路径挪了?)")
            }
            // 「歌词引擎未运行」:灵动岛、悬浮歌词各有一份内联的判定链(菜单栏面板、歌词窗口、网页歌词走 Core 的两条,行为测试钉着)。
            // 排错了不报错,只会在引擎不在时照旧一直「搜索歌词中…」,或者把缓存里已有的「暂无歌词」压掉。见 15 章决策 115。
            do {
                func ordered(_ src: String, _ snippets: [String]) -> Bool {
                    let collapsed = src.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    let spots = snippets.map { collapsed.range(of: $0.split(whereSeparator: \.isWhitespace).joined(separator: " "))?.lowerBound }
                    guard spots.allSatisfy({ $0 != nil }) else { return false }
                    let found = spots.compactMap { $0 }
                    return zip(found, found.dropFirst()).allSatisfy { $0 < $1 }
                }
                let chain = ["} else if playback.currentTrackHasNoLyrics {",
                             "} else if playback.engineNotRunning && playback.isPlayingNow && !playback.hasLyricsContent {",
                             "L10n.t(\"歌词引擎未运行\")",
                             "} else if playback.engineNetworkDown && !playback.hasLyricsContent {",
                             "} else if playback.isPlayingNow && !playback.hasLyricsContent {"]
                if let overlay = text("lyrimuse/Sources/lyrimuse/UI/LyricsOverlayView.swift") {
                    expectEqual(ordered(overlay, chain), true,
                                "引擎未运行: 悬浮歌词那一档排在「暂无歌词」后、「网络连接失败」和「搜索歌词中…」前")
                } else {
                    expectEqual(true, false, "引擎未运行: 读不到 LyricsOverlayView.swift(路径挪了?)")
                }
                if let notch = notchCardSourceIfReadable({ text("lyrimuse/Sources/lyrimuse/UI/" + $0) }) {
                    expectEqual(ordered(notch, chain), true,
                                "引擎未运行: 灵动岛那一档排在「暂无歌词」后、「网络连接失败」和「搜索歌词中…」前")
                } else {
                    expectEqual(true, false, "引擎未运行: 读不到灵动岛卡片源码(路径挪了?)")
                }
                for (rel, face) in [("lyrimuse/Sources/lyrimuse/MenuBar/MenuBarPanel.swift", "菜单栏面板"),
                                    ("lyrimuse/Sources/lyrimuse/UI/LyricsWindowView.swift", "歌词窗口"),
                                    ("lyrimuse/Sources/lyrimuse/WebLyrics/WebLyricsScreen.swift", "网页歌词")] {
                    if let src = text(rel) {
                        expectEqual(sourceHas(src, "engineNotRunning: playback.engineNotRunning"), true,
                                    "引擎未运行: \(face)要把引擎状态喂进共用判定链")
                    } else {
                        expectEqual(true, false, "引擎未运行: 读不到 \(rel)(路径挪了?)")
                    }
                }
                if let lps = text("lyrimuse/Sources/LyrimuseCore/Local/LocalPlaybackSource.swift") {
                    expectEqual(sourceBody("private func apply(_ rawSnapshot: MediaControlSnapshot)", in: lps)
                                    .contains("refreshEngineHealth()")
                                && sourceHas(sourceBody("private func refreshEngineHealth()", in: lps),
                                             "let present = EngineDaemonProbe.daemonPID() != nil")
                                && sourceHas(sourceBody("private func finishEngineStatusRead(", in: lps),
                                             "engineLiveness.observe(daemonPresent: present, now: ProcessInfo.processInfo.systemUptime)"),
                                true, "引擎未运行: 每拍在后台看一眼常驻进程,经宽限判定器再发布")
                } else {
                    expectEqual(true, false, "引擎未运行: 读不到 LocalPlaybackSource.swift(路径挪了?)")
                }
            }
            // 分母:位置换成单曲口径之后,时长也得换,否则显示成「2:29 / 56:30」。真曲长由引擎
            // 从 Apple 目录查到写进歌词缓存,App 在 apply 里读出来替换 —— 读不到时**保留**快照那份,
            // 绝不置 0(进度锚点按 durationMs 夹位置,0 会把位置钉死在开头、整档没歌词)。
            if let lps = text("lyrimuse/Sources/LyrimuseCore/Local/LocalPlaybackSource.swift") {
                expectEqual(lps.contains("EnrichCacheReader.trackDurationSecs("), true,
                            "电台: apply 要用缓存里的真曲长当分母")
                expectEqual(lps.contains("rawSnapshot.withDuration(cached)"), true,
                            "电台: 换分母走 withDuration,别就地用 memberwise init")
            } else {
                expectEqual(true, false, "电台: 读不到 LyrimuseCore/Local/LocalPlaybackSource.swift(路径挪了?)")
            }
            if let src = text("lyrimuse-engine/appsource.go") {
                expectEqual(src.contains("if s.Radio || catalogDuration > 0 {"), true,
                            "电台: 引擎侧电台的曲长只认目录查到的真曲长(查不到是 0 = 未知),绝不留整档节目那个数")
            } else {
                expectEqual(true, false, "电台: 读不到 lyrimuse-engine/appsource.go(路径挪了?)")
            }
            if let poller = text("lyrimuse-engine/poller.go") {
                expectEqual(poller.contains("if p.cur.Artist == \"\" {"), true,
                            "电台台标: 没有歌手不宣布正在播放(两个平台都把 artist 当必填,发过去只会 400)")
                expectEqual(poller.contains("if lm.ArtistName == \"\" {"), true, "电台台标: 没有歌手不提交收听")
                expectEqual(poller.contains("if artistName == \"\" {"), true, "电台台标: 没有歌手不记 Last.fm")
                // 电台真曲长由 Apple 目录**异步**给出,实测比会话起点晚 4.7 秒,而 sess.meta 是会话创建那一刻的快照 ——
                // 不回填的话 listenThreshold 拿到 0、退回 240s 上限,2~4 分钟的电台曲目永远够不着。
                expectEqual(poller.contains("needsRadioDurationBackfill("), true,
                            "电台: 真曲长晚到时要补进会话元数据,否则打卡阈值退回 240s、电台一条都记不上")
            } else {
                expectEqual(true, false, "电台: 读不到 lyrimuse-engine/poller.go(路径挪了?)")
            }
            if let st = text("lyrimuse-engine/appstate.go") {
                expectEqual(st.contains("Radio: t.Radio != nil"), true, "电台: 引擎的电台判据取 App 状态里的 track.radio")
            } else {
                expectEqual(true, false, "电台: 读不到 lyrimuse-engine/appstate.go(路径挪了?)")
            }
        }

        // ---- 已适配的播放器不准退回通用通路 ----
        //
        // media-control 在取快照这一层只回答"现在是谁在放"。识别出来的播放器有自己的适配方式
        // (目前只有 Apple Music:AppleScript 直接问 Music.app 的播放头)就必须走那条,跟用户勾
        // 没勾「自动识别」无关。退回通用通路不会编译失败,表现是 Apple Music 的位置重新受
        // media-control 锚点摆布 —— 整首歌恒定偏移、一暂停才纠回来。
        do {
            let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            func text(_ rel: String) -> String? {
                try? String(contentsOfFile: repoRoot.appendingPathComponent(rel).path, encoding: .utf8)
            }
            if let mcc = text("lyrimuse/Sources/LyrimuseCore/Local/MediaControlClient.swift") {
                // 走 media-control 的两条路径都要过 adaptedSnapshot,少一条就有一种配置漏网。
                expectEqual(mcc.contains("return adaptedSnapshot(bundleID: bundleID, mediaControl: snapshot)"), true,
                            "适配优先: 多选路径要把快照交给 adaptedSnapshot")
                let probed = mcc.components(
                    separatedBy: "bundleID: bundleID, mediaControl: snapshotWithProbedAlbum(snapshot))").count - 1
                expectEqual(probed, 2,
                            "适配优先: 自动识别与多选的信任分支都要交给 adaptedSnapshot(现在 \(probed) 处)")
                // 整份顶替,不是只借一个字段 —— 只借字段就得配一道"差多少以内才肯借"的闸,
                // 而那道闸恰好会在锚点偏得最狠的时候把真值挡在门外。
                expectEqual(mcc.contains("guard let apple = settledAppleMusicSnapshot() else { return mediaControl }"), true,
                            "适配优先: Apple Music 那档要整份用 AppleScript 快照(切歌那一下先过重读),拿不到才退回 media-control")
                expectEqual(mcc.contains("let timed = fillingMissingAppleDuration(apple, from: mediaControl)"), true,
                            "适配优先: AppleScript 时长为空时只补 media-control 的 duration,不借位置")
                expectEqual(mcc.contains("let playable = supplementingMissingAppleDuration(snapshot, radioProbe: takeRadioProbeReply())"), true,
                            "只勾 Apple Music: 时长为空时按曲目向系统探一次,否则建不起锚点;这一拍判电台已经问过的就用那一份")
                expectEqual(mcc.contains("let system = appleMusicSystemSnapshot(raw)") && mcc.contains("noteRadioProbeReply(ran: true, reply: system)"), true,
                            "只勾 Apple Music: 电台判据那次探测的应答要留给补时长用,同一首别为时长再起一次 media-control")
                // 必须留的例外(电台那条钉在上面「电台」那一段里,不重复)。
                expectEqual(mcc.contains("guard mediaControl.playing == true else { return mediaControl }"), true,
                            "适配优先: 暂停态不问 AppleScript(冻结的 elapsedTime 本来就是精确值)")
            } else {
                expectEqual(true, false, "适配优先: 读不到 MediaControlClient.swift(路径挪了?)")
            }
        }

        // ---- Spotify 自然切歌(gapless)锚点偏置:公式与可信区间钉住 ----
        //
        // LocalPlaybackSource.naturalAdvanceCorrection 的偏置公式与可信区间上下限。位置只有 App 这一份,
        // 引擎推给网页的进度也取自 App 的播放状态。
        do {
            let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            func text(_ rel: String) -> String? {
                try? String(contentsOfFile: repoRoot.appendingPathComponent(rel).path, encoding: .utf8)
            }
            if let swiftSrc = text("lyrimuse/Sources/LyrimuseCore/Local/LocalPlaybackSource.swift") {
                expectEqual(swiftSrc.contains("naturalAdvanceMaxBiasSecs = 2.5"), true,
                            "自然切歌偏置: App 侧可信上限该是 2.5")
                expectEqual(swiftSrc.contains("naturalAdvanceMinBiasSecs = 0.05"), true,
                            "自然切歌偏置: App 侧可信下限该是 0.05")
                expectEqual(swiftSrc.contains("let bias = reported - overrun"), true,
                            "自然切歌偏置: App 侧公式要是 reported - overrun")
                expectEqual(swiftSrc.contains("guard bias > naturalAdvanceMinBiasSecs, bias <= naturalAdvanceMaxBiasSecs else { return nil }"), true,
                            "自然切歌偏置: App 侧可信区间判据要 > 下限、<= 上限")
            } else {
                expectEqual(true, false, "自然切歌偏置: 读不到 LocalPlaybackSource.swift(路径挪了?)")
            }
        }

        // ---- 配置热重读:改设置不再需要重启引擎 ----
        //
        // 引擎侧 features.json(featuresreload.go)与 config.json(configreload.go)都按 mtime 热重读,
        // lyrics_dir 也在运行中切换(lyricsdirswitch.go),所以 App 侧保存路径一律不重启。
        // 这套契约横跨 App / Go 两处,任何一处脱节的表现都是"改了没反应、重启才生效"
        // 或者反过来"白白停摆 40 秒",两种都不报错,只能靠源码扫描钉。
        do {
            let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            func goFile(_ name: String) -> String? {
                try? String(contentsOfFile: repoRoot.appendingPathComponent("lyrimuse-engine/\(name)").path, encoding: .utf8)
            }
            func appFile(_ rel: String) -> String? {
                try? String(contentsOfFile: repoRoot.appendingPathComponent("lyrimuse/Sources/lyrimuse/\(rel)").path, encoding: .utf8)
            }
            let goMain = goFile("main.go")
            let reloadGo = goFile("featuresreload.go")
            let configReloadGo = goFile("configreload.go")
            let excludeGo = goFile("lastfmexclude.go")
            let sourcesGo = goFile("lyricsourcesreload.go")

            // ① 两个设置 store 保存时都不重启引擎。
            for rel in ["Settings/FeatureSettingsStore.swift", "Settings/ConfigStore.swift"] {
                let src = appFile(rel)
                expectEqual(src == nil, false, "配置热重读: 读得到 \(rel)")
                expectEqual(src?.contains("EngineRestartCoordinator.shared.requestRestart()") ?? true, false,
                            "配置热重读: \(rel) 保存时不该再重启引擎(两份配置文件都已热重读)")
            }

            // ② Go 侧热重读不许在快照里保留任何字段的旧值(那样改它永远不生效);lyrics_dir 改由换快照后
            //    另起一步切换。
            expectEqual(reloadGo?.contains(" = cur.") ?? true, false,
                        "配置热重读: featuresreload.go 不该在快照里保留旧值(next.X = cur.X)")
            expectEqual(reloadGo?.contains("switchLyricsDir(next.LyricsDir)") ?? false, true,
                        "配置热重读: 改了 lyrics_dir 要拉起 switchLyricsDir,否则歌词文件夹停在启动时那个")

            // ②' config.json 热重读:main() 登记路径,坏 JSON 保留当前快照。
            // 基线取读之前那一刻的 stat(setLiveConfigAt 的第三个参数):读完到登记之间还要跑完整串启动迁移。
            expectEqual(goMain?.contains("setLiveConfigAt(*cfgPath, cfg, cfgBaseline)") ?? false, true,
                        "配置热重读: main() 要有 setLiveConfigAt(*cfgPath, cfg, cfgBaseline),否则 config.json 永远停在启动值")
            expectEqual(configReloadGo?.contains("json.Unmarshal(data, &probe)") ?? false, true,
                        "配置热重读: configreload.go 要先确认整份 JSON 能解析,半截文件不能把凭据清空")

            // ③ main() 要登记路径,否则整套热重读静默失效(features() 永远返回启动那份)。
            expectEqual(goMain?.contains("setFeaturesPathAt(featureFlagsPath, featuresBaseline)") ?? false, true,
                        "配置热重读: main() 要有 setFeaturesPathAt(featureFlagsPath, featuresBaseline),否则配置永远停在启动值")

            // ④ 热重读必须走**不吞错**的那条读取路径。用 loadFeatureFlags 的话,文件坏一下就等于
            //    把用户所有设置当场重置成出厂值 —— 比"这次没更新成"严重得多。
            expectEqual(reloadGo?.contains("readFeatureFlags(") ?? false, true,
                        "配置热重读: 要用不吞错的 readFeatureFlags,坏文件时保留当前快照")
            expectEqual(reloadGo?.contains("loadFeatureFlags(") ?? false, false,
                        "配置热重读: 热重读不能用会吞错回落默认值的 loadFeatureFlags(坏文件会清空用户设置)")

            // ⑤ mtime + size 判据与节流,缺了就是"每次读都进内核"或"改了永远看不见"。
            for needle in ["os.Stat(", "featuresMTime", "featuresCheckedAt", "featuresReloadInterval"] {
                expectEqual(reloadGo?.contains(needle) ?? false, true, "配置热重读: featuresreload.go 要有 \(needle)")
            }

            // ⑥ 两个按键的老热读器仍在(它们读同一个文件、结论与 features() 一致,属冗余但无害)。
            //    留着守卫是因为消费点还在走它们:哪天真去掉,这两条会直接红、提醒把调用点一起收掉。
            for needle in ["setLastfmExcludePath(featureFlagsPath)", "setLyricSourcesPath(featureFlagsPath)"] {
                expectEqual(goMain?.contains(needle) ?? false, true,
                            "配置热重读: main() 要有 \(needle),否则那两个热读器永远退回启动值")
            }
            expectEqual(excludeGo?.contains("currentLastfmExcludedBundles()") ?? false, true,
                        "配置热重读: lastfmexclude.go 要有 currentLastfmExcludedBundles()")
            expectEqual(sourcesGo?.contains("resolveLyricsSources(") ?? false, true,
                        "配置热重读: lyricsourcesreload.go 要有 resolveLyricsSources(")
        }

        // 芯片换行的算术必须走 Core 里那份被 selftest 钉住的纯函数(settings-ui 组):在 Layout 里另写一遍,
        // 测试照样绿、界面照样能裁掉半枚芯片。Layout 的 Subviews 在测试里造不出来,这条源码守卫是唯一的拴绳。
        if let row = code(sourcesRoot.appendingPathComponent("lyrimuse/Settings/SettingsDesignSystem.swift")) {
            expectEqual(count(row, "ChipFlowGeometry.rows(") >= 2, true,
                        "芯片换行: SettingsFlowRow 的量尺与落位都要调 ChipFlowGeometry.rows(现 \(count(row, "ChipFlowGeometry.rows(")) 处)")
            expectEqual(row.contains("ChipFlowGeometry.size("), true, "芯片换行: 整块尺寸也走同一份纯函数")
            let flow = sourceBody("struct SettingsFlowRow: Layout {", in: row)
            expectEqual(sourceHas(sourceBody("private func measure(", in: flow), "ChipFlowGeometry.narrowedWidth(")
                        && sourceHas(sourceBody("func sizeThatFits(", in: flow), "measure(subviews, available: proposal.width)")
                        && sourceHas(sourceBody("func placeSubviews(", in: flow), "measure(subviews, available: bounds.width)"),
                        true, "芯片换行: 量尺与落位都按整行宽度再问超宽项(SettingsFlowRow.measure → narrowedWidth)")
            let accessoryRow = sourceBody("struct SettingsTrailingAccessoryRow: Layout {", in: row)
            expectEqual(sourceHas(sourceBody("private func arrange(", in: accessoryRow), "ChipFlowGeometry.fitsBeside(")
                        && sourceHas(sourceBody("func sizeThatFits(", in: accessoryRow), "arrange(width: width, subviews)")
                        && sourceHas(sourceBody("func placeSubviews(", in: accessoryRow), "arrange(width: bounds.width, subviews)"),
                        true, "按钮并排: 量尺与落位都走 arrange → ChipFlowGeometry.fitsBeside")
        } else {
            expectEqual(true, false, "芯片换行: 读不到 lyrimuse/Settings/SettingsDesignSystem.swift(路径挪了?)")
        }
        if let view = code(sourcesRoot.appendingPathComponent("lyrimuse/SettingsView.swift")) {
            expectEqual(count(view, "listenHistoryCard") + count(view, "historyExcludedBundles"), 0,
                        "Last.fm 播放器排除: 播放器页不该再有「收听历史」卡(这项设置只属于 Last.fm 页)")
            // 换逐字格式时删文件之前的自动快照没写成(盘满、打包失败),不能照删:确认框承诺了先备份。
            let apply = sourceBody("private func applyLyricsWordFormats", in: view)
            let guardAt = apply.range(of: "hasNoLyricsFiles()")?.lowerBound
            let writeAt = apply.range(of: "features.lyricsWordFormats = formats")?.lowerBound
            expectEqual(apply.contains("writeAutoSnapshot(reason: \"word-format\") == nil") && guardAt != nil && writeAt != nil
                        && guardAt! < writeAt! && sourceHas(apply, "return } } features.lyricsWordFormats"), true,
                        "逐字歌词格式: 备份没写成、又有歌词文件时要在改设置之前返回")
            // 换格式的反馈:备份没写成时撤掉「正在备份」;设置写下之后才开始等引擎(状态文件按这一刻判新旧);进度只重画这一行。
            expectEqual(sourceHas(apply, "monitor.beginBackup(to: formats, removing: deletingCopies)")
                        && sourceHas(apply, "monitor.cancel() let alert = NSAlert.notice(")
                        && sourceHas(apply, "await features.save() monitor.requested(formats, removing: deletingCopies)"), true,
                        "逐字歌词格式: 备份 / 撤回 / 写下设置后开始等引擎,三处都接上进度")
            // 「删除副本…」那一趟要把删的格式带给进度那一行,不然显示的是「正在改存为 主格式」。
            expectEqual(sourceHas(sourceBody("private func confirmDeleteLyricsWordFormatCopies", in: view),
                                  "backup: true, deletingCopies: copies)"), true,
                        "逐字歌词副本: 删除副本把删的格式交给进度那一行")
            expectEqual(sourceHas(view, "@ObservedObject private var monitor = LyricsWordFormatSwitchMonitor.shared")
                        && sourceHas(view, ".disabled(monitor.isBusy)")
                        && !sourceHas(sourceBody("private struct LyricsSettingsTab: View {", in: view), "@ObservedObject private var monitor"), true,
                        "逐字歌词格式: 进度只在那一行的小视图里订阅(整页不跟着每 0.25 秒重画),切换中锁住下拉框")
            // 新装机默认 TTML 只能落在「文件不存在 + isFreshInstall + 文件夹还空」这一支:老配置缺这个键要照旧是 YRC。
            let store = code(sourcesRoot.appendingPathComponent("lyrimuse/Settings/FeatureSettingsStore.swift")) ?? ""
            let load = sourceBody("public func load()", in: store)
            let fresh = sourceBody("if Self.isFreshInstall", in: load)
            expectEqual(count(store, "lyricsWordFormats = [.ttml]") == 1
                        && fresh.contains("hasNoLyricsFiles(in: effectiveLyricsDir) { lyricsWordFormats = [.ttml] }")
                        && sourceHas(store, "@Published public var lyricsWordFormats: [LyricsWordFormat] = [.yrc]"), true,
                        "逐字歌词格式: 只有全新装机、歌词文件夹还空时默认 TTML,初值仍是 YRC")
            let featureList = (try? String(contentsOf: sourcesRoot.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("shared/feature-list.json"), encoding: .utf8)) ?? ""
            expectEqual(featureList.contains("逐字时间轴默认存为 TTML") && featureList.contains("Word timing is saved as TTML by default")
                        && featureList.contains("逐字時間軸預設存為 TTML"), true,
                        "逐字歌词格式: 对外功能清单三语都写新装默认 TTML")
            expectEqual(count(view, "joined(separator: \"、\")"), 0,
                        "设置页列表拼接: 用 L10n.list(按界面语言拼),写死「、」英文界面会显示成 YRC、TTML")
        } else {
            expectEqual(true, false, "Last.fm 播放器排除: 读不到 lyrimuse/SettingsView.swift(路径挪了?)")
        }

        // 设置页的定时刷新一律走 settingsPolling(窗口看不见时整个循环停掉)。直接写
        // Timer.publish 的话,设置窗口被挡住 / 最小化时它照样每拍醒来,不报错、只是白耗电。
        for file in ["lyrimuse/SettingsView.swift", "lyrimuse/AccountLinkingTab.swift"] {
            if let text = code(sourcesRoot.appendingPathComponent(file)) {
                expectEqual(count(text, "Timer.publish"), 0,
                            "设置页轮询: \(file) 里不该直接用 Timer.publish,改用 .settingsPolling(every:)")
            } else {
                expectEqual(true, false, "设置页轮询: 读不到 \(file)(路径挪了?)")
            }
        }
        // 只给设置页看的两个状态观察器不起自己的定时器,定时重读挂在侧栏的实验室那一行(settingsPolling)。
        let relay = code(sourcesRoot.appendingPathComponent("lyrimuse/Settings/RelayPushStatusWatcher.swift")) ?? ""
        let notify = code(sourcesRoot.appendingPathComponent("lyrimuse/Settings/NotificationChannelsSection.swift")) ?? ""
        let labs = code(sourcesRoot.appendingPathComponent("lyrimuse/Settings/LabsPage.swift")) ?? ""
        expectEqual(!relay.isEmpty && !relay.contains("Timer(")
                    && !sourceBody("final class NotificationDeliveryWatcher", in: notify).contains("Timer(")
                    && sourceHas(sourceBody("struct LabsSidebarRow: View {", in: labs), """
                        .settingsPolling(every: 5, runsOnAppear: true) {
                            RelayPushStatusWatcher.shared.refresh()
                            NotificationDeliveryWatcher.shared.refresh()
                        }
                        """), true,
                    "设置页轮询: 网页推送状态、推送记录只在设置窗口看得见时重读,挂在实验室侧栏那一行")
    }

}

@MainActor
func runSourceContractSurfaceTests() {
    // ---- 灵动岛「字体」组的接线----
    //
    // 三个字体设置只影响渲染,漏接任何一处都不报错,只表现成"改了字体、某处没跟着变"。要吃字体的五处歌词
    // 文字(主行 / 副行 / 展开态「下一句」预览 / 广告态那一格的「广告中」与倒计时)和一处随字号走的主行高度,
    // 都从 `NotchPlayback` 读派生值,视图里不再给歌词文字写 `.system(size: 13, weight: .semibold)` 这类硬编码。
    // 形态同下面「对齐方式」那条源码扫描守卫(剔掉注释行再数,盲区也相同)。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        if let notch = notchCardSourceIfReadable({
            try? String(contentsOfFile: appSources.appendingPathComponent("UI/" + $0).path, encoding: .utf8)
        }) {
            let code = notch.split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            func count(_ needle: String) -> Int { code.components(separatedBy: needle).count - 1 }
            // 广告态那一格(`adStatusColumn`)也要跟字体走 —— 但它跟字体设置是两条并行推进的改动,
            // 按"这一格在不在"决定要不要数它,别让两边谁先入库都把对方的闸打红。
            let hasAdRow = code.contains("adCountdown")
            expectEqual(count("playback.mainFont)") >= (hasAdRow ? 2 : 1), true,
                        "灵动岛字体: 主行(以及广告态「广告中」)要读 playback.mainFont(现 \(count("playback.mainFont)")) 处)")
            expectEqual(code.contains(".font(playback.secondaryFont)")
                        && code.contains("secondaryLineHeight(forMain: playback.mainFontSize)")
                        && code.contains("trackInfoHeight: 0, text: controller.textMetrics)"),
                        true, "灵动岛字体: 副行随大字档放大，展开时下一句的预留高度也跟随字号")
            if hasAdRow {
                expectEqual(count("playback.mainDetailFont)") >= 1, true, "灵动岛字体: 广告态倒计时读 playback.mainDetailFont")
            }
            expectEqual(count("playback.mainLineHeight") >= 1, true,
                        "灵动岛字体: 副行开着时主行那一格的高度要随字号走(playback.mainLineHeight)")
            for needle in ["s.$notchMainFont", "s.$notchMainDetailFont", "s.$notchSecondaryFont", "s.$notchFontSize"] {
                expectEqual(code.contains(needle), true, "灵动岛字体: NotchPlayback 要镜像 \(needle)")
            }
        } else {
            expectEqual(true, false, "灵动岛字体: 读不到 UI/NotchLyricsView.swift(路径挪了?)")
        }
    }

    // ---- 灵动岛「对齐方式」的三条接线必须都在----
    //
    // 这一项是纯 App target 的(枚举 `LyricsRestingAlignment` 和两个消费点都在
    // Sources/lyrimuse 里),selftest 只链 LyrimuseCore、拿不到类型,所以只能做**源码文本扫描**
    // —— 同上面「封面口径」「滑杆刻度」两条守卫的形态和盲区(注释里别写成完整取值形态)。
    //
    // 为什么值得上闸:三条接线漏任何一条**都不会编译报错**,只表现成"设置改了但某处没跟着变"。
    // 而这个仓库为同一类漏改付过两次代价 —— ①悬浮歌词的「对齐方式」当年在预览条上静默失效,
    // 根因是补对齐时只改了静态文本那一条路径、逐字填色那条漏了(见 OverlayStyleSettingsRows
    // 顶部注释);②封面口径那条(上面那个 do 块)漏了三处才被发现。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String? {
            try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8)
        }

        // ① 灵动岛的**三处**歌词文本都要吃这个设置:收起态主歌词行(MarqueeText 的
        //    restingAlignment)、副行、展开态「下一句」预览(那两行自己的 .frame(alignment:))。
        //    只接一处的表现正是"选了居中之后主行居中、预览还贴左",看起来就是没做完。
        //    加「自动」后三处各读一个**解析过声部**的值(`NotchPlayback.mainLyricAlignment` /
        //    `secondaryLyricAlignment` / `nextLineAlignment`),不许再直接读 `lyricsAlignment.swiftUIAlignment`
        //    ——直接读的话「自动」会退化成左对齐、且不报错。
        if let notch = notchCardSourceIfReadable({ read("UI/" + $0) }) {
            let code = notch.split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            expectEqual(code.components(separatedBy: "playback.lyricsAlignment.swiftUIAlignment").count - 1, 0,
                        "灵动岛对齐: 视图里不许直接读 lyricsAlignment.swiftUIAlignment(「自动」会静默退化成左对齐)")
            for accessor in ["playback.mainLyricAlignment", "playback.secondaryLyricAlignment", "playback.nextLineAlignment"] {
                expectEqual(code.contains(accessor), true, "灵动岛对齐: \(accessor) 要有消费点(主行 / 副行 / 展开态「下一句」各一处)")
            }
            expectEqual(code.contains("resolved(duetSide: displayLine?.side)"), true, "灵动岛对齐: 主行按当前句声部解析「自动」")
            expectEqual(code.contains("resolved(duetSide: nextLineSide)"), true, "灵动岛对齐: 展开态「下一句」按下一句声部解析「自动」")
            expectEqual(code.contains("expandedNextLine(next: lyrics.nextSide, afterCompact: lyrics.compactNextSide)"), true,
                        "灵动岛对齐: NotchPlayback 要镜像下一句的声部(按主行显示的那句取)")
        } else {
            expectEqual(true, false, "灵动岛对齐: 读不到 UI/NotchLyricsView.swift(路径挪了?)")
        }

        // ② 编辑台的「重置 ▾」要恢复这一项。漏了的表现是"点了重置,对齐没回到左对齐"——
        //    这个仓库给灵动岛加重置按钮时定过纪律:init() 的 fallback 和重置按钮读**同一份**
        //    `AppSettings.defaultXxx` 常量,不各自硬编码。
        if let stage = notchStageSourceIfReadable({ read("UI/" + $0) }) {
            expectEqual(stage.contains("settings.notchLyricsAlignment = AppSettings.defaultNotchLyricsAlignment"),
                        true, "灵动岛对齐: NotchStyleDefaults.restoreDefaults() 要覆盖这一项、且读默认值常量")
        } else {
            expectEqual(true, false, "灵动岛对齐: 读不到 UI/NotchEditorStage.swift(路径挪了?)")
        }

        // ③ 手搓的分段控件**只允许存在两份**:`LyricsAlignmentSegmentedControl`(菜单栏 +
        //    灵动岛共用,3 选项)和 `OverlayAlignmentSegmentedControl`(悬浮歌词那个 4 选项的
        //    对唱覆盖,语义不同、刻意分开)。给灵动岛加这一项时**没有**复制第三份,
        //    而是把菜单栏那份改名搬去 UI/LyricsAlignmentSegmentedControl.swift —— 这两个控件
        //    的头注里记着"不用系统 segmented picker"和 `.fixedSize()` 两条实测踩出来的尺寸坑,
        //    再多一份就等于下次改尺寸要记得改三处。
        var controlDefs: [String] = []
        if let walker = FileManager.default.enumerator(atPath: appSources.path) {
            for case let rel as String in walker where rel.hasSuffix(".swift") {
                guard let text = read(rel), sourceBytes(text, contain: "AlignmentSegmentedControl") else { continue }
                for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false)
                where rawLine.contains("AlignmentSegmentedControl") {
                    let line = String(rawLine).trimmingCharacters(in: .whitespaces)
                    guard line.hasPrefix("struct "), line.contains("AlignmentSegmentedControl"),
                          line.contains(": View") else { continue }
                    controlDefs.append(rel)
                }
            }
        }
        expectEqual(controlDefs.sorted(),
                    ["UI/LyricsAlignmentSegmentedControl.swift", "UI/OverlayStyleSettingsRows.swift"],
                    "灵动岛对齐: 手搓对齐分段控件只该有这两份(多出来的是复制的第三份,见上面注释)")

        // ④ 「自动」只有灵动岛提供:共用的枚举多了 `.automatic`,两个宿主必须**显式**传
        //    选项列表 —— 控件和面板里再出现 `allCases` 就会把「自动」漏给菜单栏(那一格没有声部可跟,
        //    选了没效果)。菜单栏渲染侧的两个 switch 也得把 `.automatic` 跟 `.leading` 归在一起兜底。
        if let control = read("UI/LyricsAlignmentSegmentedControl.swift") {
            expectEqual(control.contains("LyricsRestingAlignment.allCases"), false, "对齐自动: 分段控件不许再用 allCases,按 options 画")
        }
        if let stage = read("UI/MenuBarEditorStage.swift") {
            expectEqual(stage.contains("options: LyricsRestingAlignment.menuBarOptions"), true, "对齐自动: 菜单栏编辑台传 menuBarOptions")
        }
        if let settings = read("SettingsView.swift") {
            expectEqual(settings.contains("options: LyricsRestingAlignment.notchOptions"), true, "对齐自动: 灵动岛设置行传 notchOptions")
        }
        if let panel = read("MenuBar/MenuBarPanelQuickSettings.swift") {
            expectEqual(panel.contains("options: LyricsRestingAlignment.menuBarOptions"), true, "对齐自动: 面板菜单栏行传 menuBarOptions")
            expectEqual(panel.contains("options: LyricsRestingAlignment.notchOptions"), true, "对齐自动: 面板灵动岛行传 notchOptions")
            expectEqual(panel.contains("ForEach(Value.allCases"), false, "对齐自动: 面板 alignmentRow 不许再按 allCases 画")
        }
        if let label = read("MenuBar/MenuBarScrollingLabel.swift") {
            expectEqual(label.components(separatedBy: "case .leading, .automatic:").count - 1, 2,
                        "对齐自动: 菜单栏两处 switch 把 .automatic 当左对齐兜底")
        }
        if let app = read("Settings/AppSettings.swift") {
            expectEqual(app.contains("static var menuBarOptions: [LyricsRestingAlignment] { [.leading, .center, .trailing] }"), true,
                        "对齐自动: menuBarOptions 三档、不含 automatic")
            expectEqual(app.contains("case nil: return .leading"), true, "对齐自动: 没有声部信息时兜底左对齐(不是居中)")
        }
    }

    // ---- 灵动岛歌词行「副行」----
    //
    // 四条接线各有一处漏了就静默失效的坑:①视图里主行必须读合成后的 `displayLine`,不能再直接读
    // `compactLine` —— 否则副行开着时主行仍"唱完就切",跟下面那行下一句撞成两行同一句;②展开区「下一句
    // 预览」画不画的判据只有 Core 那一份,真窗口和设置页替身都得调它,各自手写 `&&` 迟早漂开;③编辑台
    // 「重置」要覆盖这一项且读默认值常量;④副行那一行也要吃「对齐方式」;⑤副行选「下一句」时「展开态」
    // 里那颗被顶掉的开关要隐藏。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String? {
            try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8)
        }
        if let notch = notchCardSourceIfReadable({ read("UI/" + $0) }) {
            expectEqual(notch.components(separatedBy: "playback.compactLine").count - 1, 0,
                        "副行: NotchLyricsView 不许再直接读 playback.compactLine,主行读合成后的 displayLine")
            expectEqual(notch.contains("secondary.displayedLine(compactLine: compact, currentLine: current)"), true,
                        "副行: displayLine 的取句规则走 Core 的 LyricSecondaryLine.displayedLine(副行开着取 currentLine、关着取 compactLine)")
            expectEqual(notch.contains("playback.displayLine?.words"), true, "副行: 逐字填色按 displayLine 走")
            expectEqual(notch.contains("alignment: playback.secondaryLyricAlignment"), true,
                        "副行: 副行那一行也要接「对齐方式」(读解析过声部的 secondaryLyricAlignment)")
        } else {
            expectEqual(true, false, "副行: 读不到 UI/NotchLyricsView.swift(路径挪了?)")
        }
        let rule = "LyricSecondaryLine.expandedNextLinePreviewVisible("
        for rel in ["UI/NotchLyricsWindowController.swift", "UI/NotchEditorStage.swift"] {
            if let text = rel.hasSuffix("/NotchEditorStage.swift") ? notchStageSourceIfReadable({ read("UI/" + $0) }) : read(rel) {
                expectEqual(text.contains(rule), true, "副行: \(rel) 的展开区预览判据要调 Core 那一份,不许手写 &&")
            } else {
                expectEqual(true, false, "副行: 读不到 \(rel)(路径挪了?)")
            }
        }
        if let stage = notchStageSourceIfReadable({ read("UI/" + $0) }) {
            expectEqual(stage.contains("settings.notchSecondaryLine = AppSettings.defaultNotchSecondaryLine"), true,
                        "副行: NotchStyleDefaults.restoreDefaults() 要覆盖这一项、且读默认值常量")
        }
        if let settingsView = read("SettingsView.swift") {
            // 那颗开关住在「歌词行」组、紧跟「副行」(NotchLyricRowSettingsRows),显隐判据不变。
            expectEqual(settingsView.contains("!settings.notchSecondaryLine.hidesExpandedNextLinePreview"), true,
                        "副行: 副行选「下一句」时「展开时预览下一句」开关要隐藏(翻了也没效果的开关不显示)")
        }
        if let stage = notchStageSourceIfReadable({ read("UI/" + $0) }) {
            expectEqual(sourceHas(stage, "!settings.notchSecondaryLine.hidesExpandedNextLinePreview, !settings.notchExpandedLyricList,\n settings.notchExpandedShowsNextLine"), true,
                        "副行: 「歌词行」按钮摘要列「展开时预览下一句」要按同一判据(被副行或多行歌词顶掉时不列)")
        }
    }

    // ---- 菜单栏双排(副行)的接线----
    //
    // 几何与取值规则在 Core 有 selftest,这里守接线:①本体按副行档位在 currentLine / compactLine 之间切、
    // 主行字体只从 mainFont(for:twoRows:) 一个入口取;②自适应装得下的句子在双排时也要走图层(button.title
    // 只能画一行);③预览把副行传给 Representable(不然设置页看不到副行、跟真机不一致);④「重置」覆盖这一项、
    // 「字号」随副行显隐;⑤灵动岛副行取值改走 Core 那份共享规则,不再自己 switch。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String? {
            try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8)
        }
        if let item = read("MenuBar/MenuBarStatusItem.swift") {
            expectEqual(item.contains("secondaryKind.displayedLine(compactLine: coordinator.menuBarLyrics.compactLine, currentLine: coordinator.menuBarLyrics.line)"), true,
                        "菜单栏双排: 取句规则走 Core 的 LyricSecondaryLine.displayedLine(跟灵动岛同一份)")
            expectEqual(sourceHas(item, "MenuBarSlotPolicy.adaptiveDrawsWithLayers(\nhasFillPath: fillPath != nil, hasIcon: icon != nil, twoRows: rowState.twoRows,"), true,
                        "菜单栏双排: 自适应装得下的句子双排时也走图层渲染")
            expectEqual(item.contains("MenuBarMarqueeRenderer.mainFont(for: text, twoRows: twoRows)"), true,
                        "菜单栏双排: 主行字体只从 mainFont(for:twoRows:) 一个入口取")
            // 填色取显示句自己的逐字时间轴:提前量里亮出的下一句也有路径(边界停在 0)。彩虹没路径就整句全亮,
            // 开唱挂上路径又压暗重填(06 章决策 12)。跟唱滚动仍只接当前演唱句。
            let fillBody = sourceBody("private func karaokeFillPath(for text: String)", in: item)
            expectEqual(fillBody.contains(".displayedLine(") && !fillBody.contains("guard let line = PlaybackCoordinator.shared.menuBarLyrics.line"), true,
                        "菜单栏填色: 取显示句(提前量里亮出的下一句也给路径)")
            expectEqual(fillBody.contains("displayedLineIsCurrent"), false,
                        "菜单栏填色: 不要求显示句就是当前演唱句")
            expectEqual(sourceBody("private func followReadingPath(for text: String)", in: item).contains("displayedLineIsCurrent(line)"), true,
                        "菜单栏跟唱: 仍只接当前演唱句")
            expectEqual(item.components(separatedBy: "font: rowState.mainFont").count - 1 >= 3, true,
                        "菜单栏双排: 测宽 / 排版 / 逐字边界都用 rowState.mainFont(至少 3 处)")
            expectEqual(item.contains("settings.$menuBarSecondaryLine.dropFirst()"), true,
                        "菜单栏双排: 副行档位一变要 refresh()")
        } else {
            expectEqual(true, false, "菜单栏双排: 读不到 MenuBar/MenuBarStatusItem.swift(路径挪了?)")
        }
        if let label = read("MenuBar/MenuBarScrollingLabel.swift") {
            expectEqual(label.contains("MenuBarLyricRows.layout("), true, "菜单栏双排: 两行落位调 Core 的 MenuBarLyricRows.layout")
            expectEqual(label.contains("MenuBarLyricRows.secondaryOpacity(for:"), true, "菜单栏双排: 副行透明度读 Core 那张表")
            expectEqual(label.contains("secondaryKind.showsSecondaryRow == next.secondaryKind.showsSecondaryRow"), true,
                        "菜单栏双排: 单双排切换算滚动参数变化(主行字体变了,滚动距离也变),只换副行文字不算")
            expectEqual(label.contains("buttonHeight: bounds.height, secondaryOnTop: plan.secondaryOnTop)"), true,
                        "菜单栏双排: 读音在上时把那一位传进 MenuBarLyricRows.layout,别在渲染侧另算落点")
            expectEqual(label.contains("secondaryKind.readingSitsAboveMain(")
                            && label.contains("AppSettings.shared.perWordReadingPosition"), true,
                        "菜单栏双排: 读音排哪一边走 LyricSecondaryLine.readingSitsAboveMain,跟逐词读音同一个设置")
            expectEqual(label.contains("plan?.secondaryOnTop == next.secondaryOnTop"), false,
                        "菜单栏双排: 对调不进重排位图的判定(两张图一个像素没变,只是落位换了)")
        }
        if let renderer = read("MenuBar/MenuBarMarqueeRenderer.swift") {
            expectEqual(renderer.contains("let system = NSFont.menuBarFont(ofSize: font.pointSize)")
                        && renderer.contains("MenuBarLyricRows.rowMetrics(ascender: system.ascender, descender: system.descender)"), true,
                        "菜单栏双排: 行高 / 基线按同字号系统字体算,不按用户字体自报的上伸下伸(字高大的会叠、小的会裁)")
            expectEqual(renderer.contains("draw(with: NSRect(x: 0, y: rowMetrics.baseline"), true,
                        "菜单栏双排: 文字画在系统字体的基线上,不用 draw(at:) 按字体自己的文本框落位")
        }
        for (name, path) in [("灵动岛", "UI/NotchLyricsView+LyricRow.swift"),
                             ("菜单栏", "MenuBar/MenuBarScrollingLabel.swift"),
                             ("触控栏", "TouchBar/TouchBarLyricsController.swift")] {
            guard let text = read(path) else {
                expectEqual(true, false, "读音在上: 读不到 \(path)(路径挪了?)")
                continue
            }
            expectEqual(text.contains("readingSitsAboveMain("), true,
                        "读音在上: \(name)的副行排哪一边走 Core 那一个判据,别各写一遍 == .romanization && 上方")
        }
        if let preview = read("UI/SectionPreviewBars.swift") {
            expectEqual(preview.components(separatedBy: "secondaryText: secondaryText, secondaryKind: secondaryKind").count - 1, 2,
                        "菜单栏双排: 预览两条 Representable 都要把副行传进去")
            expectEqual(sourceHas(preview, "if readingOnTop { hotspot(.secondaryLine) }\nhotspot(.mainLine)\nif twoRows, !readingOnTop { hotspot(.secondaryLine) }"), true,
                        "菜单栏双排: 预览上主行 / 副行那两块可点区域跟着两行一起换上下")
            expectEqual(sourceHas(preview, "MenuBarSlotPolicy.adaptiveDrawsWithLayers(\nhasFillPath: karaokeFillPath != nil, hasIcon: previewIconBadge != nil, twoRows: twoRows,"), true,
                        "菜单栏双排: 预览跟真机同一条岔路,双排走图层")
        }
        if let stage = read("UI/MenuBarEditorStage.swift") {
            expectEqual(stage.contains("settings.menuBarSecondaryLine = AppSettings.defaultMenuBarSecondaryLine")
                        && stage.contains("settings.menuBarTranslationInline = AppSettings.defaultMenuBarTranslationInline"),
                        true, "菜单栏双排: 「重置」要覆盖副行和「同一行」、且读默认值常量")
            // 「字号」那一行常显、副行开着时尾部换成「由副行决定」(滑杆让位),浮层与抽屉调同一份
            // MenuBarFontRows —— 判据只在 MenuBarFontSizeRow 里出现一次。「显示内容」选了歌名时没有副行,滑杆照常。
            expectEqual(stage.components(separatedBy: "if !settings.menuBarFontSizeApplies {").count - 1, 1,
                        "菜单栏双排: 「字号」滑杆在用不上时让位(判据只在 MenuBarFontSizeRow 一处;同一行接着译文、只显示歌词时照常)")
            expectEqual(stage.components(separatedBy: "MenuBarFontRows()").count - 1, 2,
                        "菜单栏双排: 「字体」浮层与抽屉「字体」组调同一份 MenuBarFontRows(两处装配)")
        }
        if let notch = notchCardSourceIfReadable({ read("UI/" + $0) }) {
            expectEqual(notch.contains("secondary.secondaryText(currentLine: current, nextLineText: next)"), true,
                        "菜单栏双排: 灵动岛副行取值走 Core 共享规则,不再自己 switch")
        }
    }

    // ---- 副行整首没有译文 / 读音时的回退(灵动岛、菜单栏,同触控栏 17 章决策 58)----
    //
    // 判据在 Core(`LyricSecondaryLine.resolved`),各面经 `PlaybackCoordinator.shownSecondaryLine` 取。漏接一处不报错,只表现成
    // 副行照旧整首空着、或主行取句 / 断句 / 字号跟画出来的行数对不上。灵动岛的歌词行高度、展开区留不留「下一句」那一行仍按设置,
    // 卡片不随歌变高变矮。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String { (try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8)) ?? "" }
        let notchPlayback = read("UI/NotchPlayback.swift")
        expectEqual(sourceHas(notchPlayback,
                              "let shown = p.shownSecondaryLinePublisher(setting: s.$notchSecondaryLine, fallback: s.$notchSecondaryFallback)")
                        && sourceHas(notchPlayback, "s.$notchLyricsKaraoke, shown)")
                        && sourceHas(notchPlayback, "Publishers.CombineLatest3(shownCurrentLine, p.$notchLyrics.map(\\.nextText), shown)")
                        && sourceHas(notchPlayback, "secondary.expandedPreviewText(next: lyrics.nextText, afterCompact: lyrics.compactNextText)")
                        && sourceHas(notchPlayback, "Publishers.CombineLatest(p.$notchLyrics, shown)")
                        && notchPlayback.components(separatedBy: "s.$notchSecondaryLine").count - 1 == 2, true,
                    "副行回退: 灵动岛主行取句、副行文字、展开区预览都认这首实际用的那一档(设置本身只喂 shown 和快捷操作)")
        let notchCard = notchCardSourceIfReadable({ rel in Optional(read("UI/" + rel)) }) ?? ""
        expectEqual(notchCard.contains("if playback.shownSecondaryLine.showsSecondaryRow, !showsStatusTextOnly {")
                        && notchCard.contains("playback.shownSecondaryLine.gapDotsWindow(")
                        && notchCard.contains("translation: playback.shownSecondaryLine == .translation")
                        && notchCard.contains("switch playback.shownSecondaryLine {")
                        && !notchCard.contains("playback.secondaryLine.showsSecondaryRow"), true,
                    "副行回退: 灵动岛排一行还是两行、副行透明度和排字、三点窗口按这首实际用的那一档")
        expectEqual(read("UI/NotchLyricsWindowController.swift").contains("$notchSecondaryFallback"), false,
                    "副行回退: 灵动岛歌词行高度和展开区高度只按设置,卡片不随歌变")
        let budgets = read("UI/LineLayoutBudgets.swift")
        expectEqual(sourceHas(budgets, "let notchKind = p.shownSecondaryLinePublisher(setting: s.$notchSecondaryLine, fallback: s.$notchSecondaryFallback)")
                        && sourceHas(budgets, "s.$notchSecondaryNSFont, notchKind)")
                        && sourceHas(budgets, "let menuBarKind = p.shownSecondaryLinePublisher(setting: menuBarLayout, fallback: s.$menuBarSecondaryFallback)")
                        && sourceHas(budgets, ".combineLatest(menuBarKind)"), true,
                    "副行回退: 灵动岛、菜单栏断句预算按这首实际用的那一档报")
        let item = read("MenuBar/MenuBarStatusItem.swift")
        expectEqual(sourceHas(sourceBody("private var shownSecondaryLine: LyricSecondaryLine", in: item),
                              "PlaybackCoordinator.shared.shownSecondaryLine(settings.menuBarLayoutSecondaryLine,\nfallback: settings.menuBarSecondaryFallback)")
                        && item.contains("let secondaryKind = shownSecondaryLine")
                        && item.components(separatedBy: "menuBarLayoutSecondaryLine").count - 1 == 1
                        && sourceHas(item, "coordinator.shownSecondaryLinePublisher(setting: settings.$menuBarSecondaryLine, fallback: settings.$menuBarSecondaryFallback)"),
                    true, "副行回退: 菜单栏(状态栏那一格与正中那扇)取句、排几行、填色、三点都认这首实际用的那一档,整首歌词一变就重排")
        expectEqual(sourceHas(read("UI/SectionPreviewBars.swift"),
                              "PlaybackCoordinator.shared.shownSecondaryLine(settings.menuBarLayoutSecondaryLine,\nfallback: settings.menuBarSecondaryFallback)"),
                    true, "副行回退: 菜单栏预览跟本体同一份档位")
        let settingsSource = read("Settings/AppSettings.swift")
        expectEqual(sourceHas(sourceBody("var menuBarShowsSecondaryFallback: Bool", in: settingsSource),
                              "menuBarLyricsContent == .lyrics && menuBarLayoutSecondaryLine.isPerLineText")
                        && sourceHas(sourceBody("var menuBarFontSizeApplies: Bool", in: settingsSource),
                                     "!menuBarUsesTwoRows || menuBarLayoutSecondaryLine.mayShowMainOnly(fallback: menuBarSecondaryFallback)"),
                    true, "副行回退: 菜单栏那一行只在两行的译文 / 读音时出现(同一行译文没有这一行),「字号」按会不会排一行判")
        // 设置页:那一行紧跟「副行」、只在译文 / 读音时出现;重置管到;面板快捷设置各一行;「字号」摘要也按能不能用判。
        let notchRows = sourceBody("struct NotchLyricRowSettingsRows: View", in: read("SettingsView.swift"))
        let secondaryAt = notchRows.range(of: "LyricSecondaryLineRow()")?.lowerBound
        let fallbackAt = notchRows.range(of: "LyricSecondaryFallbackRow(secondary: settings.notchSecondaryLine,")?.lowerBound
        let heightAt = notchRows.range(of: "NotchLyricRowHeightRow()")?.lowerBound
        expectEqual(notchRows.contains("if reach.showsSecondaryFallback(settings.notchSecondaryLine) {") && secondaryAt != nil && fallbackAt != nil
                        && heightAt != nil && secondaryAt! < fallbackAt! && fallbackAt! < heightAt!, true,
                    "副行回退: 灵动岛「无译文时 / 无读音时」只在译文 / 读音时出现,排在副行和高度之间")
        let menuBarStage = read("UI/MenuBarEditorStage.swift")
        let contentRows = sourceBody("struct MenuBarContentRows: View", in: menuBarStage)
        let mbSecondaryAt = contentRows.range(of: "MenuBarSecondaryLineRow()")?.lowerBound
        let mbFallbackAt = contentRows.range(of: "LyricSecondaryFallbackRow(secondary: settings.menuBarSecondaryLine,")?.lowerBound
        expectEqual(contentRows.contains("if settings.menuBarShowsSecondaryFallback {") && mbSecondaryAt != nil && mbFallbackAt != nil
                        && mbSecondaryAt! < mbFallbackAt!, true,
                    "副行回退: 菜单栏「无译文时 / 无读音时」排在副行下面,按 menuBarShowsSecondaryFallback 显隐")
        expectEqual(menuBarStage.contains("settings.menuBarSecondaryFallback = AppSettings.defaultMenuBarSecondaryFallback")
                        && read("UI/NotchSettingsRows.swift").contains("settings.notchSecondaryFallback = AppSettings.defaultNotchSecondaryFallback"),
                    true, "副行回退: 菜单栏、灵动岛的「恢复默认」管到这一项")
        expectEqual(menuBarStage.contains("if settings.menuBarFontSizeApplies, settings.menuBarLyricsFontSize > 0 {"), true,
                    "副行回退: 菜单栏「字体」摘要报字号的条件同「字号」那一行")
        let quick = read("MenuBar/MenuBarPanelQuickSettings.swift")
        expectEqual(quick.contains("secondaryFallbackRow(secondary: settings.notchSecondaryLine, selection: $settings.notchSecondaryFallback)")
                        && quick.contains("if reach.showsSecondaryFallback(settings.notchSecondaryLine) {")
                        && quick.contains("if settings.menuBarShowsSecondaryFallback {")
                        && quick.contains("secondaryFallbackRow(secondary: settings.menuBarSecondaryLine, selection: $settings.menuBarSecondaryFallback)")
                        && quick.contains("if !settings.menuBarFontSizeApplies {")
                        && !quick.contains("settings.menuBarUsesTwoRows"), true,
                    "副行回退: 面板快捷设置灵动岛、菜单栏两格各有这一行,菜单栏「字号」同设置页的判据")
    }

    // ---- 菜单栏面板「快捷设置」的旋钮清单----
    //
    // 这块面板(长按 / 右键圆钮块展开的那一小片)建的,头注写死了收录判据:**这个形态
    // 自己的、调了立刻看得见的旋钮**。问题不在判据,在**回补**:此后三个形态各自新增的旋钮里,
    // 只有「对齐方式」(09-03)和灵动岛「显示歌词」(09-06)被补进来过,而同期加的
    // 「副行」(09-06)和字号(菜单栏 09-03 / 灵动岛 09-09)一直漏在外面 —— 一漏就是静默的:
    // 面板照常能用,只是少了两个本该在的旋钮,没有任何东西会红。这一组钉住补齐后的清单。
    //
    // 顺带钉住同日的两件事:①灵动岛宽度合成**一根双滑块**(跟编辑台形态取齐,也是腾出行数的前提);
    // ②两个字号区间都读真源常量,不在面板里抄字面量(抄一份就会出现"别处够不到的值",
    // 见 NotchWidthBounds.storageRange 头注那条规矩)。
    //
    // 第二排的「歌词窗口」那一格后来也能翻面(⑦⑧):它是这块面板里唯一一个**不是** LyricsSurface
    // 的去处,而且它缺的两项(颜色 / 字体)是被控件形态挡住的、不是被判据排除的 —— 两件事都容易
    // 在下一次改动里被"顺手统一"掉,所以一并钉住。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String? {
            try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8)
        }
        // 「歌词旁的图标」下面那行「图标样式 ›」跳到 通用 ›「菜单栏图标」:按目录里的标题键找那一行,改那一行的标题要连着改这里。
        if let stage = read("UI/MenuBarEditorStage.swift") {
            expectEqual(stage.contains(#"SettingsSearchRouter.shared.revealEntry(titleKey: "菜单栏图标", alsoHighlighting: ["App 图标", "专辑封面"])"#),
                        true, "图标样式链接: 跳到「菜单栏图标」并点亮「App 图标」「专辑封面」")
            expectEqual(["菜单栏图标", "App 图标", "专辑封面"].filter { key in !SettingsSearchCatalog.entries.contains { $0.titleKey == key } },
                        [], "图标样式链接: 几个标题键都在设置目录里(找不到就跳不过去、点不亮)")
        }
        // 「封面当图标」的占位尺寸只看开关、不看这一刻有没有封面:封面是换歌后异步到的,尺寸跟着它变
        // 每首歌多一次状态栏项重建(06 章决策 60)。三处算尺寸的地方都只许读开关和「图标大小」。
        if let art = read("MenuBar/MenuBarIconArtwork.swift"), let progress = read("MenuBar/MenuBarProgressIcon.swift"),
           let status = read("MenuBar/MenuBarStatusItem.swift") {
            expectEqual(art.contains("static func footprint(style: MenuBarIconStyle, showsArtwork: Bool, size: MenuBarIconSize) -> CGSize"),
                        true, "封面当图标: 占位尺寸只由款式、开关和图标大小决定")
            expectEqual(sourceHas(progress, "MenuBarIconArtwork.footprint(style: icon.style, showsArtwork: icon.showsArtwork, size: icon.size)"),
                        true, "封面当图标: 进度图标的尺寸读开关,不读这一刻有没有封面")
            expectEqual(sourceHas(status, "MenuBarIconArtwork.footprint(style: settings.menuBarIconStyle,\nshowsArtwork: settings.menuBarIconShowsArtwork,\nsize: settings.menuBarIconSize)"),
                        true, "封面当图标: 图标态槽宽读开关,不读这一刻有没有封面")
            // 「图标大小」改的是槽宽,槽宽只在项出生时算数:必须走 refresh 重建,且进度图标的位图判定要带上它。
            expectEqual(sourceHas(status, "settings.$menuBarIconSize.dropFirst().receive(on: DispatchQueue.main)\n.sink { [weak self] _ in self?.scheduleRefresh() }"),
                        true, "图标大小: 改了立刻走 refresh")
            expectEqual(sourceHas(status, "if collapseDelay > 0, displayClass != \"icon\" {"),
                        true, "图标大小: 已经是图标槽时换宽度不开收缩观察窗(否则暂停时要 8 秒才变宽)")
            expectEqual(sourceHas(read("MenuBar/MenuBarScrollingLabel.swift") ?? "", "&& a.artwork === b.artwork && a.size == b.size"),
                        true, "图标大小: 进度图标的相等判定带上大小,不然换大小要等下一句才重出位图")
        }
        if let panel = read("MenuBar/MenuBarPanelQuickSettings.swift") {
            // ① 两个形态都要有「副行」。共用同一个枚举、各存各的键,所以是同一个行组件传两个 Binding。
            expectEqual(panel.contains("secondaryLineRow(selection: $settings.notchSecondaryLine)"), true,
                        "面板旋钮: 灵动岛那格要有「副行」(设置页 2026-09-06 就加了,别再漏回补)")
            expectEqual(panel.contains("PanelGlassMenuPicker(selection: $settings.menuBarSecondaryChoice,"), true,
                        "面板旋钮: 菜单栏那格要有「副行」(设置页 2026-09-06 就加了,别再漏回补;五档含「译文(同一行)」)")
            // ② 两个形态都要有「字号」——三个形态里原先只有悬浮歌词有,那是漏补不是判过不收。
            expectEqual(panel.contains("Self.notchFontSizeRange"), true,
                        "面板旋钮: 灵动岛那格要有「字号」(设置页 2026-09-09 就加了)")
            expectEqual(panel.contains("Self.menuBarFontSizeRange"), true,
                        "面板旋钮: 菜单栏那格要有「字号」(设置页 2026-09-03 就加了)")
            expectEqual(panel.contains("sliderRow(L10n.t(\"字号\")"), true, "面板旋钮: 悬浮歌词那根「字号」还在")
            // ③ 区间读真源,不抄字面量。两个真源各自还带着"上限是倒推出来的"那套理由,抄一份就断了。
            expectEqual(panel.contains("NotchLyricRowMetrics.mainFontSizeRange"), true,
                        "面板旋钮: 灵动岛字号区间读 Core 真源(11…17 是按 44pt 行高倒推的,别写字面量)")
            expectEqual(panel.contains("MenuBarMarqueeRenderer.fontSizeRange"), true,
                        "面板旋钮: 菜单栏字号区间读 renderer 真源(10…16 由状态栏项 22pt 高推出)")
            // ④ 菜单栏字号在副行开着时让位成一句灰字,跟设置页 MenuBarFontSizeRow 同进同出 ——
            //    两行字号由行高推出,滑杆翻了没效果;整行隐藏会变成"字号去哪了",所以是让位不是隐藏。
            expectEqual(panel.contains("if !settings.menuBarFontSizeApplies {"), true,
                        "面板旋钮: 菜单栏「字号」要跟设置页一样在用不上时让位(显示歌名、译文、同一行、只显示歌词时不让位)")
            expectEqual(panel.contains("selection: $settings.menuBarLyricsContent"), true,
                        "面板旋钮: 菜单栏那格要有「显示内容」(藏副行的原因得在面板里看得见)")
            expectEqual(panel.contains("由副行决定"), true,
                        "面板旋钮: 让位时显示的是「由副行决定」,跟设置页同一句词条")
            // ⑤ 灵动岛的字号**不跟**副行耦合:副行与展开预览固定 11pt、不随主行字号变(Core
            //    NotchLyricRowMetrics 刻意的取舍)。照搬菜单栏那条会停掉一个其实有效的旋钮。
            expectEqual(panel.contains("settings.notchSecondaryLine.showsSecondaryRow"), false,
                        "面板旋钮: 灵动岛字号不许跟副行耦合(副行固定 11pt,主行字号照样生效)")
            // ⑥ 灵动岛宽度是一根双滑块,不是两根单滑块。
            expectEqual(panel.contains("RangeSlider("), true,
                        "面板旋钮: 灵动岛宽度用 RangeSlider 一行双滑块(跟编辑台那根形态取齐)")
            expectEqual(panel.contains("sliderRow(L10n.t(\"展开宽度\")"), false,
                        "面板旋钮: 「展开宽度」不再单占一行(已并进双滑块的右边那只)")
            expectEqual(panel.contains("range: NotchEditorStage.usableExpandedWidthRangeOnCurrentScreen"), false,
                        "面板旋钮: 双滑块两只共用 usableWidthRange,「展开不许比稳态窄」由 NotchWidthRangeDrag 管")
            // ⑦ 「歌词窗口」那一格也能翻面。它**不是**一个 LyricsSurface(没有常驻开关),所以
            //    快捷设置的去处是 PanelQuickTarget 而不是 LyricsSurface? —— 别为了少包一层
            //    往那个枚举里塞第四个 case(它前三个 rawValue 是跨文件契约,见 LyricsSurface 头注)。
            expectEqual(panel.contains("case .lyricsWindow:"), true,
                        "面板旋钮: 「歌词窗口」那一格要有自己的快捷设置")
            expectEqual(panel.contains("$settings.lyricsWindowBackgroundMode"), true,
                        "面板旋钮: 歌词窗口那格要有「样式」(背景档位,改了那扇窗当场变)")
            expectEqual(panel.contains("$settings.lyricsWindowGradientDirection"), true,
                        "面板旋钮: 歌词窗口那格要有「方向」(只在渐变档出现,同设置页那个 if)")
            expectEqual(panel.contains("$settings.motionCoverEnabled"), true,
                        "面板旋钮: 歌词窗口那格要有「动态封面」(协调器订阅着它,拨一下当场重算)")
            //    底栏那颗「全部设置…」翻到第四段,取值读 Core 常量而不是抄 "lyricsWindow" 字面量。
            expectEqual(panel.contains("SettingsSearchCatalog.lyricsWindowSectionValue"), true,
                        "面板旋钮: 歌词窗口那格的「全部设置…」读 Core 的分段取值,别抄字面量")
            // ⑧ 颜色和字体**刻意不收**,而且理由不是判据(它们改了同样立刻看得见):这两个控件
            //    自带 `.popover`,而这片设置住在一扇 .transient 的 NSPopover 里 —— 子 popover 是
            //    另一扇窗,点它等于"点在面板外面",整个面板会当场被收掉。搬进来就是"点一下颜色块
            //    面板就没了"。
            //    判的是**调用**(带左括号)而不是出现过这个名字 —— 文件头注那条约束正是拿这两个
            //    名字讲的,连名字一起禁会把写理由的注释也判红。
            expectEqual(panel.contains("AppColorPicker("), false,
                        "面板旋钮: 别把 AppColorPicker 搬进面板(嵌套 popover 会把 .transient 面板点没)")
            expectEqual(panel.contains("FontFamilyPicker("), false,
                        "面板旋钮: 别把 FontFamilyPicker 搬进面板(同上,它也是 .popover)")
            // ⑨ 盘点补的四处(06 章决策 100):绑的跟设置页是同一个属性、同一套写法,别另写一份。
            let settingsView = read("SettingsView.swift") ?? ""
            let styleRows = read("UI/OverlayStyleSettingsRows.swift") ?? ""
            expectEqual(panel.contains("row(L10n.t(\"主题\")) { PanelThemeMenu() }")
                        && panel.contains("let themes = ColorTheme.builtInPresets + settings.customColorThemes")
                        && panel.contains("let selected = themes.first { $0.hasSameColors(as: current) }?.id")
                        && panel.contains("?.applyKeepingUnsaved(to: settings) }),")
                        && panel.contains("OverlayThemeSettingsRows.currentThemeLabel")
                        && styleRows.contains("theme.applyKeepingUnsaved(to: settings)"), true,
                        "面板旋钮: 悬浮歌词那格要有「主题」(内置 + 自存,勾当前那套,套用同设置页)")
            let panelCode = panel.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            expectEqual(panelCode.contains("Toggle(isOn: Binding(") || panelCode.contains("Image(nsImage:"), false,
                        "面板旋钮: 面板下拉条目只用纯文字 Picker,Menu 里的 Toggle 条目 / NSImage 图标实测让整份菜单画不出来(04 章决策 21)")
            expectEqual(panel.contains("toggleRow(L10n.t(\"下一句\"), isOn: $settings.showNextLinePreview)")
                        && styleRows.contains("title: L10n.t(\"下一句\"), isOn: $settings.showNextLinePreview)"), true,
                        "面板旋钮: 悬浮歌词那格要有「下一句」,跟设置页同一个属性")
            expectEqual(panel.contains("alignmentRow(selection: $settings.lyricsWindowLyricsAlignment,")
                        && settingsView.contains("alignment: $settings.lyricsWindowLyricsAlignment,"), true,
                        "面板旋钮: 歌词窗口那格要有「对齐方式」,跟设置页同一个属性")
            expectEqual(panel.contains("get: { miniFontSizeThrottle.value(or: settings.lyricsWindowMiniFontSize) },")
                        && panel.contains("range: AppSettings.lyricsWindowMiniFontSizeRange,")
                        && settingsView.contains("fontSize: $settings.lyricsWindowMiniFontSize,"), true,
                        "面板旋钮: 迷你窗口那格要有「字号」(完整尺寸的字号随窗口推出、没有滑杆),跟设置页同一个属性和区间")
            let machine = "set: { features.lyricsMachineTranslation = $0; Task { await features.save() } }"
            expectEqual(panel.contains(machine) && settingsView.contains(machine), true,
                        "面板旋钮: 译文那格要有「无译文时自动翻译」,跟设置页一样写引擎配置并存盘")
            expectEqual(panel.contains("if reading.option == .japanese, settings.romanizationScripts.contains(.japanese) {")
                        && panel.contains("LocalPlaybackSource.shared.japaneseReading = newValue")
                        && settingsView.contains("if settings.romanizationScripts.contains(.japanese) {")
                        && settingsView.contains("local.japaneseReading = newValue"), true,
                        "面板旋钮: 读音那格要有「日语读音」,日语勾着才出现、改了当场重载,同设置页")
        } else {
            expectEqual(true, false, "面板旋钮: 读不到 MenuBar/MenuBarPanelQuickSettings.swift(路径挪了?)")
        }
        if let panelBody = read("MenuBar/MenuBarPanel.swift") {
            expectEqual(panelBody.contains("quick: .lyricsWindow"), true,
                        "面板旋钮: 「歌词窗口」那一格要把快捷设置接上(不接的话长按/右键退化成普通按一下)")
            expectEqual(panelBody.contains("symbol: PanelQuickTarget.lyricsWindow.symbolName"), true,
                        "面板旋钮: 格子和它翻过来的背面读同一个符号,别各挑一个")
        } else {
            expectEqual(true, false, "面板旋钮: 读不到 MenuBar/MenuBarPanel.swift(路径挪了?)")
        }
    }

    // ---- 歌词窗口迷你尺寸:时间行 + 悬停控制条 ----
    //
    // 迷你窗从"只读一句歌词"补成"看得见时间、按得到播放"。下面几条都是**静默**型不变量 ——
    // 破坏了界面照常能用,只是某种情况下发虚,没有任何东西会红:
    //   ① 控制条悬停才出现,**拖进度期间强制留着**(指针滑出窗口 onHover 就报 false,控制条
    //      连同正在拖的条子一起消失 = 手势被当作取消,松手根本不 seek);
    //   ② 预览里整个不摆 —— 设置页那张预览按下去会真的切歌/改音量;
    //   ③ 下一行与控制条共用一格、靠 opacity 互换,**下一行不摘**:摘了是真重排,当前行上下弹;
    //      而想用祖先 `.animation(_:value:)` 压住那一跳,就会把同一帧的逐字填色一起补间;
    //   ④ 藏着的控制条不吃点击(否则光标从窗上划过就能按到看不见的「下一首」);
    //   ⑤ 拖动位置存 @GestureState(手势被取消时自动复位,@State 会永久冻住);
    //   ⑥ 时间行的秒表钉**曲目位置**的整秒而不是墙钟整秒,且复用既有的 mmss。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String? {
            try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8)
        }
        if let lwv = read("UI/LyricsWindowView.swift") {
            expectEqual(lwv.contains("!previewMode && (miniHovered || miniScrubFraction != nil)"), true,
                        "迷你控制条: 悬停才出现、拖进度时强制留着、预览里不摆 —— 三个条件缺一不可")
            expectEqual(lwv.contains("@GestureState private var miniScrubFraction"), true,
                        "迷你控制条: 拖动位置必须是 @GestureState(手势取消时自动复位)")
            expectEqual(lwv.contains(".allowsHitTesting(miniControlsVisible)"), true,
                        "迷你控制条: 藏着的时候不许吃点击")
            // 控制条钉在窗底、而且是 overlay ——「不参与布局」是它进出时歌词一动不动的前提。
            expectEqual(lwv.contains(".overlay(alignment: .bottom) {"), true,
                        "迷你控制条: 钉在最底部,且必须是 overlay(参与布局的话它一出现歌词就被顶上去)")
            expectEqual(lwv.contains("Self.miniDeckBottomInset"), true,
                        "迷你控制条: 离窗底的距离读常量,别在视图里写字面量")
            // 进度条悬停变粗**不许**改它占的布局高度:它是 VStack 最后一格,长高就把歌词顶上去
            // (用户实测报过"鼠标一放上去歌词就动一下")。变粗只能底对齐往上溢出地画。
            expectEqual(lwv.contains(".frame(height: Self.miniBarHeight)"), true,
                        "迷你进度条: 布局高度恒为 miniBarHeight —— 悬停变粗不许改它,否则歌词跟着上移")
            expectEqual(lwv.contains(".frame(height: g.size.height, alignment: .bottom)"), true,
                        "迷你进度条: 变粗靠底对齐向上溢出地画,不是把 frame 撑高")
            expectEqual(lwv.contains("NotchTimeFormat.clockSchedule(for: anchor)"), true,
                        "迷你时间行: 秒表钉曲目位置的整秒(墙钟整秒会让这一行整首歌慢一拍)")
            expectEqual(lwv.contains("NotchTimeFormat.mmss(ms:"), true,
                        "迷你时间行: 复用既有的 mmss,别为这一行再写第二个格式化函数")
            // 音量那颗走同一个 WindowVolumeCapsule 的紧凑档,不是另抄一份滑杆。
            expectEqual(lwv.contains("compact: true"), true,
                        "迷你控制条: 音量复用 WindowVolumeCapsule 的紧凑档,别再抄一份滑杆")
        } else {
            expectEqual(true, false, "迷你控制条: 读不到 UI/LyricsWindowView.swift(路径挪了?)")
        }
        // ---- 文字颜色不再是背景的派生物 ----
        //
        // 「文字颜色」那颗设置只管**歌词**(正文 / 译文 / 罗马音 / 间奏三点),窗口 chrome(音量胶囊、
        // 进度条、玻璃描边)仍按背景亮度走 —— 那几样要跟**背景**有对比度才看得见,跟用户给歌词挑了
        // 什么颜色无关。接错了的表现很隐蔽:选个深色文字,玻璃胶囊那圈亮边跟着翻黑,玻璃质感没了。
        if let lwv = read("UI/LyricsWindowView.swift") {
            expectEqual(lwv.contains("private var lyricTextColor: Color"), true,
                        "文字颜色: 窗口层要有解析好的歌词正文色(`.auto` 才回去问背景亮度)")
            // `.auto` 档的色调映射在 Core(`LyricsWindowTextColorMode.tone`),lyrics-window 组有行为测试。
            expectEqual(lwv.contains("switch activeTextColorMode.tone(hasArtworkBackground: hasArtworkBackground)")
                        && lwv.contains("case .systemPrimary: return .primary"), true,
                        "文字颜色: `.auto` 档必须逐字保持加这颗设置之前的行为,否则老用户升级观感就变了")
            // 行视图不许自己从 onArtwork 推文字色 —— 推了就把这颗设置绕过去了。
            expectEqual(lwv.contains("let base: Color = onArtwork ? .white : .primary"), false,
                        "文字颜色: LyricsLineRow 不许再自己从 onArtwork 推正文色,颜色由窗口层传进来")
            expectEqual(lwv.contains("a.textColor == b.textColor"), true,
                        "文字颜色: LyricsLineRow 的 Equatable 要比这两个颜色,漏了就是「改了没反应」")
            // 迷你控制条的总开关。
            expectEqual(lwv.contains("playback.miniShowsControls && !previewMode"), true,
                        "迷你控制条: 要能整个关掉(关了之后悬停只剩窗口控件那颗胶囊)")
            expectEqual(lwv.contains("rectangle.bottomthird.inset.filled"), true,
                        "迷你控制条: 右上角那颗开关用「矩形底部一条」表达它管的是什么")
            // 迷你顶部信息**不许**直接摆播放器报的 title:广告期间那个字段装的是广告物料
            // (实测 Spotify 塞的是「Listen to music, ad-free.」),照搬出来就是把广告词当歌名。
            expectEqual(lwv.contains("if playback.isCurrentTrackAdBreak { return [] }"), true,
                        "迷你顶部信息: 广告期间整行不摆(歌词区已经在说「广告中」,头上再说一遍是重复)")
            expectEqual(lwv.contains("radioTalkStation?.image ?? playback.highResArtworkImage"), true,
                        "迷你封面: 台卡优先、其次高清替代,口径跟完整布局那张大封面一字不差")
            // 广告期间封面位让位成广告标识 —— 全 App 的封面位统一这么让位,这是第五个。
            expectEqual(lwv.contains("megaphone.fill"), true,
                        "迷你封面: 广告期间让位成广告标识,别把广告物料的缩略图当专辑封面摆出来")
            // 顶部信息最多两行:第一样独占一行,其余合成第二行。三样全串一行,长歌名一挤歌手专辑
            // 就全被省略号切掉;拆成三行,歌词区又被压矮一截。
            expectEqual(lwv.contains("VStack(spacing: m.lineSpacing)"), true,
                        "迷你顶部信息: 竖排(别改回三样串一行)")
            expectEqual(lwv.contains("rest.isEmpty ? [[first]] : [[first], rest]")
                        && lwv.contains("if j > 0 { Text(verbatim: \" — \").foregroundStyle(color) }"), true,
                        "迷你顶部信息: 第一样之外的几样合成第二行(「歌手 — 专辑」),别再一样拆一行")
            expectEqual(lwv.contains("return min(m.coverMaxSide, max(m.coverMinSide, height.rounded()))"), true,
                        "迷你封面: 有上限,行多时不跟着文字块长成一块方图")
            // 顶部信息只让文字居中:「封面 | 文字 | 同宽透明占位」。overlay + alignmentGuide 挂出去
            // 那种写法真机上封面直接压在文字上,别换回去。
            expectEqual(lwv.contains("Color.clear.frame(width: miniCoverSide(m), height: 1)"), true,
                        "迷你顶部信息: 文字右侧有跟封面同宽的透明占位,文字才在正中")
            expectEqual(lwv.contains("d[.trailing] + Self.miniCoverGap") || lwv.contains("d[.trailing] + m.coverGap"), false,
                        "迷你顶部信息: 别用 alignmentGuide 把封面挂到文字外面(真机上会压在文字上)")
            // 迷你尺寸单独持久化:拖过的大小下次进迷你还是它,且绝不写进完整窗口那份 frame。
            expectEqual(lwv.contains("private static let miniSizeKey = \"np:lyricsWindowMiniSize\""), true,
                        "迷你窗: 用户拖出来的迷你尺寸单独存一个键")
            expectEqual(sourceHas(lwv, "            return\n        }\n        defaults.set(NSStringFromRect(window.frame), forKey: Self.frameKey)"), true,
                        "迷你窗: 迷你期间只存迷你尺寸就返回,不能落到完整窗口那份 frame 上")
            expectEqual(lwv.contains("let size = Self.miniTargetSize(on: window.screen)"), true,
                        "迷你窗: 进迷你时先读存过的尺寸(夹在下限与屏幕可见区之间)")
            // 迷你位置:跟完整窗口同一条不变量 —— 先认屏幕,那块屏不在了就不摆旧坐标。
            expectEqual(lwv.contains("let screen = ScreenIdentity.screen(withID: id) else { return nil }"), true,
                        "迷你窗: 恢复位置先认屏幕,屏幕不在了交回默认摆法")
            expectEqual(lwv.contains("let target = Self.restoredMiniFrame(size: size) ?? {"), true,
                        "迷你窗: 进迷你时优先回到上次迷你窗待过的位置")
            // 悬停控制条不藏下一行:那一格常驻预留,控制条浮出来谁也不压谁、歌词也不动。
            expectEqual(lwv.contains("MiniWindowScaffold(deckReserve: miniDeckReserve,"), true,
                        "迷你控制条: 歌词区下面常驻预留控制条那一格")
            expectEqual(lwv.contains(".opacity(miniControlsVisible ? 0 : 1)"), false,
                        "迷你控制条: 浮出时别再把下一行淡掉")
            // 迷你换句要顺:行按 id 保持同一视图原地升格、两个位置同一套渲染结构、大小靠缩放不靠字号,
            // 外面挡一层 Equatable。
            expectEqual(lwv.contains("private struct MiniLyricsReel: View, Equatable"), true,
                        "迷你歌词: 当前行 + 下一行收进一个 Equatable 子视图")
            expectEqual(lwv.contains("WrappedKaraokeRows(")
                        && sourceHas(lwv, "isActive: false,\n                isPlaying: isPlaying,\n                fillSettled: false,"), true,
                        "迷你歌词: 换行档带逐字的当前行走图层(WrappedKaraokeRows),下一行是时钟全停的 KaraokeLineText")
            expectEqual(lwv.contains(".scaleEffect(scale, anchor: .top)"), true,
                        "迷你歌词: 下一行靠缩放变小(折行不变),别改回按 0.62 字号排版")
            // 迷你换句不做动画、逐字不上浮(07 章决策 42)。
            expectEqual(lwv.contains("MiniLyricsReel.transition"), false,
                        "迷你歌词: 换句不做动画,新的一句直接替上来")
            expectEqual(sourceHas(lwv, "字一抬一抬只显得在晃。\n                rises: false,"), true,
                        "迷你歌词: 逐字填色不上浮(完整布局照旧上浮)")
            // 迷你默认高度要装下「当前行 + 罗马音 + 译文 + 下一行 + 悬停控制条」;旧默认登记成已退役,
            // 挪过窗(于是存下了旧默认)的老用户也换到新默认;设置页预览按同一个尺寸画。
            expectEqual(lwv.contains("static let size = CGSize(width: 420, height: 320)"), true,
                        "迷你尺寸: 默认 420×320(250 高时悬停控制条被挤出窗口下沿)")
            expectEqual(lwv.contains("static let retiredSizes = [CGSize(width: 420, height: 250)]"), true,
                        "迷你尺寸: 旧默认 420×250 登记为已退役")
            expectEqual(lwv.contains("retiredDefaults: LyricsWindowMiniMetrics.retiredSizes)"), true,
                        "迷你尺寸: 取尺寸时带上已退役的旧默认")
            if let stage = read("UI/LyricsWindowPreviewStage.swift") {
                expectEqual(stage.contains("mini ? LyricsWindowMiniMetrics.size : Self.contentSize"), true,
                            "迷你尺寸: 设置页预览按真窗口默认尺寸画,不另写一个高度")
            } else {
                expectEqual(true, false, "迷你尺寸: 读不到 UI/LyricsWindowPreviewStage.swift(路径挪了?)")
            }
            // 逐词排版里每个词的 Text 左对齐:继承外层居中 / 靠右时词尾空格不参与对齐,行末那个词前的空格会被吃掉。
            expectEqual(sourceHas(lwv, ".font(.system(size: fontSize, weight: .bold))\n        // 每个词自己的 Text 必须左对齐"), true,
                        "逐词歌词: KaraokeLineText 在 WrapLayout 外钉 .multilineTextAlignment(.leading)")
            expectEqual(sourceHas(lwv, "        .multilineTextAlignment(.leading)\n        .environment(\\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)\n    }\n"), true,
                        "逐词歌词: 左对齐钉在 KaraokeLineText.lineContent 的末尾(对唱靠右 / 居中行也受保护)")
            // 简介入口只接鼠标点按:报了按钮特征就得给辅助功能的「按下」,否则 VoiceOver 按不开。
            expectEqual(sourceHas(lwv, ".accessibilityHint(available ? hint : \"\")\n            // onTapGesture 不接辅助功能的「按下」"), true,
                        "简介入口: EditorialLinkText 给辅助功能的按下动作")
            expectEqual(lwv.contains(".accessibilityAction { if available { action() } }"), true,
                        "简介入口: 按下动作只在有简介时执行")
            // 迷你长句处理:滚动档的当前行走悬浮歌词那条图层版跟唱滚动,不走 MarqueeText 包 SwiftUI 填色。
            expectEqual(lwv.contains("OverlayScrollingLyricRow("), true,
                        "迷你长句处理: 滚动档带逐字的当前行走 OverlayScrollingLyricRow(图层版跟唱滚动)")
            expectEqual(lwv.contains("lineOverflow: playback.miniLineOverflow,"), true,
                        "迷你长句处理: reel 读迷你自己那颗设置,不是悬浮歌词那颗")
            // 图层那一行的填色是装好就自己跑的关键帧动画:时间基准一变(拖进度 / 重锚 / 调偏移)得有人
            // 叫它重对一次,而 reel 那层 Equatable 会把能纠正它的重算全挡掉 —— 所以指纹必须进 reel。
            expectEqual(lwv.contains("timing: miniReelTiming,"), true,
                        "迷你长句处理: 两档都把时间基准指纹喂给 reel(否则拖进度后填色一直按旧时间跑)")
            expectEqual(lwv.components(separatedBy: "timingEpoch: timing.epoch,\n").count - 1, 2,
                        "迷你长句处理: 指纹交进两档图层行的 Spec(调一次 200ms 的偏移小于图层行的漂移门,只让 reel 重算不够)")
            if let row = read("UI/OverlayScrollingLyricRow.swift") {
                expectEqual(row.contains("if installedAtMs == nil, let nowProvider { return nowProvider() }"), true,
                            "跟唱滚动行: 首次排版还没装过动画时问真时钟,别拿 predictedMs(恒 0)按整首歌第 0 毫秒装填色")
            } else {
                expectEqual(true, false, "跟唱滚动行: 读不到 UI/OverlayScrollingLyricRow.swift(路径挪了?)")
            }
            // 迷你「多行」复用完整布局那份整页列表和那一套自动滚动,不另写(07 章决策 46)。
            expectEqual(sourceHas(lwv, "rightPane(leading: Self.miniListHorizontalInset, trailing: Self.miniListHorizontalInset,\n                                  centered: true, wordRise: false)"), true,
                        "迷你多行: 用完整布局那份 rightPane 列表,居中、逐字不上浮(同两行那套)")
            expectEqual(lwv.contains("&& a.wordRise == b.wordRise"), true,
                        "迷你多行: 行的 == 必须比 wordRise,否则切换后整表行不重画")
            expectEqual(lwv.contains("&& a.centered == b.centered"), true,
                        "迷你多行: 行的 == 必须比 centered,否则切换后整表行不重画")
            expectEqual(lwv.components(separatedBy: "lyricsScrollReader {").count - 1, 2,
                        "迷你多行: 完整布局和迷你多行共用同一个 lyricsScrollReader(自动滚动只有一份)")
            expectEqual(lwv.contains("playback.miniLyricsLayout == .list && !playback.allLines.isEmpty && !lyricsOnHold"), true,
                        "迷你多行: 没有同步歌词 / 口白、广告期间退回两行那套(列表的占位按大窗口尺寸画)")
            // 迷你「单行」:下一句按布局筛过再交给 reel(判据在 MiniLyricsSelection.showsNextLine)。
            expectEqual(lwv.contains("next: (showsNext && !lyricsOnHold) ? miniReelNextLine(after: slot) : nil,"), true,
                        "迷你单行: reel 的下一句走 miniReelNextLine,不直接用 miniNextLine")
            expectEqual(lwv.contains("guard MiniLyricsSelection.showsNextLine(layout: playback.miniLyricsLayout) else { return nil }"), true,
                        "迷你单行: miniReelNextLine 按当前布局判要不要画下一句")
            if let settingsView = read("SettingsView.swift") {
                expectEqual(settingsView.contains("if miniLyricsLayout.wrappedValue != .list, let lineOverflow {"), true,
                            "迷你单行: 长句处理在单行 / 双行两档都摆,只有多行不摆")
                expectEqual(settingsView.contains("if settings.lyricsWindowMiniLyricsLayout != .list, settings.lyricsWindowMiniLineOverflow == .scroll {"), true,
                            "迷你单行: 工具栏「布局」摘要在单行 / 双行两档都报滚动")
            } else {
                expectEqual(true, false, "迷你单行: 读不到 SettingsView.swift(路径挪了?)")
            }
            // 打开 / 关闭不做动画(07 章决策 51);进出迷你时真窗口一步跳到位,动画只在临时窗里跑(决策 125)。
            // 窗口一放进视图树就同步 attach(恢复尺寸、关动画都得赶在首次显示之前),不等下一拍
            // —— 等下一拍的话窗口先按默认尺寸显示、再一闪跳成上次的大小(07 章决策 52)。
            expectEqual(lwv.contains("override func viewDidMoveToWindow()"), true,
                        "歌词窗口: 在 viewDidMoveToWindow 里同步拿到窗口")
            expectEqual(sourceHas(lwv, "DispatchQueue.main.async {\n            if let window = view.window {\n                controller.attach(window)"), false,
                        "歌词窗口: 别改回下一拍才 attach")
            // 恢复完整尺寸时把系统按场景 id 存的那份 frame 也改写掉,否则它后套用、把窗口摆回迷你尺寸
            // (07 章决策 88)。名字必须跟 App.swift 的 Window 场景 id 一致。
            expectEqual(lwv.contains("window.saveFrame(usingName: Self.sceneFrameAutosaveName)")
                        && lwv.contains("private static let sceneFrameAutosaveName = \"lyrics-window\""), true,
                        "歌词窗口: 恢复尺寸时同步系统那份 frame")
            if let app = read("App.swift") {
                expectEqual(app.contains("Window(L10n.t(\"歌词窗口\"), id: \"lyrics-window\")"), true,
                            "歌词窗口: 场景 id 跟 sceneFrameAutosaveName 一致")
            }
            expectEqual(lwv.contains("window.animationBehavior = .none"), true,
                        "歌词窗口: 打开 / 关闭没有系统缩放淡入淡出")
            expectEqual(lwv.contains("if let window, window.frame != target { window.setFrame(target, display: false) }")
                        && !lwv.contains("display: true, animate: true"), true,
                        "歌词窗口: 进出迷你一步摆到位,窗口自己不做尺寸动画")
            expectEqual(lwv.contains("NSAnimationContext.runAnimationGroup"), false,
                        "歌词窗口: 进出迷你不走 NSAnimationContext 缩放动画")
            // 进出迷你的动画只在临时窗里由 Core Animation 跑:真窗口不做尺寸动画,也不靠 AppKit 在主线程逐帧改 frame(07 章决策 125)。
            if let morph = read("UI/LyricsWindowFormMorph.swift") {
                expectEqual(morph.contains("animator()") || morph.contains("NSAnimationContext") || morph.contains("animate: true"), false,
                            "变形动画: 不走 AppKit 的窗口动画")
                expectEqual(morph.contains("CABasicAnimation(keyPath: keyPath)"), true, "变形动画: 卡片几何是显式的 Core Animation 动画")
                expectEqual(morph.components(separatedBy: "SCShareableContent.").count
                                == morph.components(separatedBy: "SCShareableContent.currentProcess").count, true,
                            "变形动画: 截图只列本进程的窗口(不经录屏授权),不用 SCShareableContent.current")
                // 墙纸窗口就在桌面层减一,同层后上屏的排在墙纸前面:藏真窗口跟隐身开窗共用墙纸后面那一层(07 章决策 214)。
                expectEqual(sourceHas(morph, "static let hiddenLevel = WindowActivation.invisibleLevel")
                                && !sourceBytes(morph, contain: "CGWindowLevelForKey"), true,
                            "变形动画: 真窗口压在墙纸后面,层级跟隐身开窗共用 WindowActivation.invisibleLevel(透明度为 0 截出来全透明)")
                expectEqual(morph.contains("accessibilityDisplayShouldReduceMotion"), true, "变形动画: 减弱动态效果时不做")
                // 新图要在卡片起步时就在手里,跟几何同一条曲线淡入;卡片起步后才去截,尺寸走完才换内容(07 章决策 205)。
                expectEqual(sourceHas(morph, "let staged = Task { @MainActor () -> (window: NSWindow, level: NSWindow.Level)? in")
                                && (morph.range(of: "let staged = Task {")?.lowerBound ?? morph.endIndex)
                                    < (morph.range(of: "guard let old = await capture(source,")?.lowerBound ?? morph.startIndex)
                                && sourceHas(morph, "overlay.animate(from: start, to: target, duration: Plan.duration, timing: timing, delay: Plan.newImageWait)\n        CATransaction.flush()")
                                && sourceHas(morph, "let early = await Self.value(of: newImage, within: Plan.newImageWait)")
                                && sourceHas(morph, "overlay.animate(from: start, to: target, duration: Plan.duration, timing: timing, delay: 0)\n            overlay.fadeIn(new, duration: Plan.duration, timing: timing, delay: 0)")
                                && sourceHas(morph, "animation.beginTime = beginTime\n            animation.fillMode = .backwards"),
                            true, "变形动画: 目标窗口跟第一张截图同时备,新图跟卡片几何同一时长、同一曲线淡入;卡片推迟起步交给渲染进程,主线程被占住也按时动")
                // 目标窗口藏着期间它自己的控制器挂上来会直接改层级(迷你面板默认置顶),顶到卡片上面:看守着压回去,收尾按它要的还。
                expectEqual(sourceHas(morph, "window.level = Self.hiddenLevel\n            self.holdHidden(window)")
                                && sourceHas(morph, "let wanted = releaseHold()\n        destination.level = levelAfterMorph ?? wanted ?? destinationLevel"),
                            true, "变形动画: 目标窗口藏着期间被改层级会压回桌面以下,收尾按改成的层级还")
                // 看守同时登记给 WindowActivation:目标面板自己的控制器置顶(setLevel)、隐身窗口还原(reveal)都只记下,
                // 不在墙纸前露一下;没开出来的那条路也放掉看守(07 章决策 215)。
                let holdBody = sourceBody("func holdHidden(_ window: NSWindow) {", in: morph)
                expectEqual([sourceHas(holdBody, "WindowActivation.beginTransitionHold(window) window.level = Self.hiddenLevel if hold?.window === window { return }"),
                             sourceHas(sourceBody("func releaseHold() -> NSWindow.Level? {", in: morph),
                                       "let wanted = WindowActivation.endTransitionHold(held.window) ?? held.wanted"),
                             sourceHas(morph, "guard let (destination, level) = await staged.value else { _ = releaseHold() isRunning = false return failed() }"),
                             sourceHas(sourceBody("static func canAnimate(_ window: NSWindow, to target: NSRect) -> Bool {", in: morph),
                                       "&& !WindowActivation.isInvisible")],
                            [true, true, true, true],
                            "变形动画: 看守登记给 WindowActivation、没开出来也放掉;隐身开窗的切换不做动画")
                // 07 章决策 128:上沿伸进菜单栏的普通窗口上屏时会被往下推,卡片跟着下移。
                expectEqual(morph.contains("override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }")
                                && morph.contains("let window = MorphWindow(contentRect: frame, styleMask: [.borderless]"), true,
                            "变形动画: 临时窗不让系统往屏内推")
            } else {
                expectEqual(true, false, "变形动画: 读不到 UI/LyricsWindowFormMorph.swift")
            }
            expectEqual(lwv.contains("windowController.toggleMini(animated: true)"), true, "歌词窗口: 切换键带变形动画")
            expectEqual(lwv.contains("guard !formMorph.isRunning else { return false }"), true, "歌词窗口: 动画没走完时不再切")
            expectEqual(lwv.contains("if formMorph.isRunning { formMorph.levelAfterMorph = level } else { WindowActivation.setLevel(level, of: window) }"), true,
                        "歌词窗口: 动画期间置顶不直接改窗口层级")
            // 逐字填色那层必须是 overlay、不进布局链:放回布局链的话每帧一失效,SwiftUI 就把整张
            // 列表 / 整扇窗从下往上重测一遍(07 章决策 50)。
            expectEqual(sourceHas(lwv, ".opacity(0)\n                .overlay { animatedGlyph }"), true,
                        "逐字填色: 底层透明字占位、逐帧换色的那层走 overlay")
            // 非当前行只画一层静态字,省掉一半 Text 和 TimelineView(07 章决策 53)。
            expectEqual(sourceHas(lwv, "if forceFilled {\n            Text(shownText)"), true,
                        "逐字填色: 非当前行的字只画一层静态字")
            // 拖窗口边角 / 切迷你期间歌词栏尺寸只量不提交,否则字号逐帧变、整张列表逐帧重排(07 章决策 53)。
            expectEqual(lwv.contains("NSWindow.willStartLiveResizeNotification")
                        && lwv.contains("NSWindow.didEndLiveResizeNotification"), true,
                        "歌词窗口: 跟踪 live resize 开始 / 结束")
            expectEqual(lwv.contains("windowController.isLiveResizing || windowController.isSwitchingForm"), true,
                        "歌词窗口: 拖动中、切迷你中都不提交歌词栏尺寸")
            expectEqual(lwv.contains("if !defersLyricsPaneResize { setLyricsPaneSize(size) }"), true,
                        "歌词窗口: 尺寸变化只在不延后时提交")
            expectEqual(lwv.contains("lyricsColumnWidth = w") || lwv.contains("lyricsViewportHeight = h"), false,
                        "歌词窗口: 别改回尺寸一变就直接写字号依据")
            expectEqual(sourceHas(lwv, "UserDefaults.standard.set(true, forKey: LyricsWindowSession.miniModeKey)\n        isSwitchingForm = true")
                        && sourceHas(lwv, "UserDefaults.standard.set(false, forKey: LyricsWindowSession.miniModeKey)\n        isSwitchingForm = true"), true,
                        "歌词窗口: 进出迷你一开始就进入切换态")
            // 播控排两侧只放随机 / 循环,够不到就空着占位;喜欢只进「⋯」菜单(07 章决策 54),打到统计来源那一边(12 章 §10)。
            expectEqual(lwv.contains("LastfmLoveTransportButton"), false,
                        "歌词窗口: 播控排不放 Last.fm 喜欢的心")
            expectEqual(lwv.contains("ListeningLoveMenuRow()") && sourceBody("private struct ListeningLoveMenuRow: View {", in: lwv)
                            .contains("ListeningLoveCoordinator.shared"), true,
                        "歌词窗口: 「⋯」菜单里有喜欢,经 ListeningLoveCoordinator")
            // 窗口动作胶囊的图标要有悬停 / 按下态,底块不参与布局(07 章「窗口动作胶囊」)。
            expectEqual(lwv.contains(".buttonStyle(WindowActionButtonStyle(onArtwork: hasArtworkBackground))"), true,
                        "窗口动作胶囊: 图标走带悬停态的按钮样式")
            expectEqual(sourceHas(lwv, "                    .padding(-inset)\n            }\n            .contentShape(Rectangle().inset(by: -inset))"), true,
                        "悬停底块: 画在 background 里向外扩、命中区跟着扩,不挤开邻居")
            // 迷你控制条里的键也要有悬停态(播控 / 喇叭 / 歌词时间轴 ± / 设置)。
            expectEqual(lwv.components(separatedBy: ".modifier(miniDeckHover)").count - 1, 5,
                        "迷你控制条: 上一首 / 播放暂停 / 下一首 / 设置 / 搜索歌词 五颗都挂悬停底块")
            expectEqual(lwv.contains(".buttonStyle(WindowActionButtonStyle(onArtwork: hasArtworkBackground, inset: 0, cornerRadius: 6))"), true,
                        "迷你控制条: 歌词时间轴 ± 有悬停 / 按下态")
            expectEqual(lwv.contains(".buttonStyle(WindowActionButtonStyle(onArtwork: onArtwork, inset: 4))"), true,
                        "音量胶囊: 喇叭键有悬停 / 按下态")
            if let love = read("Settings/LastfmLoveModel.swift") {
                // 喜欢必须打在引擎上送的写法上:Last.fm 回报的 nowplaying 对得上本机这首时用它。
                expectEqual(love.contains("stats.apiNowPlayingIsFresh"), true,
                            "Last.fm 喜欢: 优先用 Last.fm 回报的 nowplaying 写法")
                expectEqual(love.contains("\"track.love\" : \"track.unlove\""), true,
                            "Last.fm 喜欢: 写走 track.love / track.unlove")
                expectEqual(love.contains("LastfmAuthFlow.signParams(params, secret: creds.secret)"), true,
                            "Last.fm 喜欢: 写请求签名复用 LastfmAuthFlow.signParams")
                expectEqual(love.contains("LastfmLove.parseUserLoved(json)"), true,
                            "Last.fm 喜欢: 状态读 track.getInfo 的 userloved")
                expectEqual(love.contains("priority: LastfmRateLimiter.Priority = .interactive")
                            && love.contains("await LastfmRateLimiter.shared.acquire(priority: priority)")
                            && love.contains("NetworkAuditLog.record("), true,
                            "Last.fm 喜欢: 请求过全局限速队列(默认交互档)并记审计日志")
                expectEqual(love.contains("sendRead(apiKey: apiKey, operation: \"user.getLovedTracks\", priority: .background)"), true,
                            "Last.fm 喜欢列表: 整份列表走后台档,不跟点心抢队头")
                expectEqual(love.contains("guard consumers > 0"), true,
                            "Last.fm 喜欢: 没有展示面挂着时不读状态")
            } else {
                expectEqual(true, false, "Last.fm 喜欢: 读不到 Settings/LastfmLoveModel.swift(路径挪了?)")
            }
            // 背景光斑动画必须在 Core Animation 里跑:SwiftUI 的 repeatForever 是主线程逐帧推进的,
            // 这扇窗开着就一直重算依赖图 + 提交图层,实测多出约 30% 持续 CPU(07 章决策 48)。
            expectEqual(lwv.contains("CAKeyframeAnimation(keyPath: \"transform.rotation.z\")"), true,
                        "歌词窗口背景: 光斑往复摆动是 Core Animation 关键帧动画")
            expectEqual(sourceHas(lwv, ".rotationEffect(\n                            .degrees(pose.initialAngle"), false,
                        "歌词窗口背景: 别改回 SwiftUI rotationEffect + repeatForever")
            expectEqual(lwv.contains("animating: windowController.isSurfaceVisible && playback.isPlayingNow)"), true,
                        "歌词窗口背景: 窗口不可见 / 暂停播放时光斑定格")
            expectEqual(sourceHas(lwv, "paused: !playback.isPlayingNow || !windowController.isSurfaceVisible || !miniProgressBarShown) { now in"), true,
                        "迷你进度条: 暂停 / 不可见 / 条子没显示时停表")
            // 迷你窗:红绿灯只留关闭和最小化;进迷你默认置顶,退出时置顶状态原样还回去。
            expectEqual(lwv.contains("hidden || (type == .zoomButton && isMini)"), true,
                        "迷你窗: 绿键单独藏起来,只留关闭和最小化")
            expectEqual(sourceHas(lwv, "if isMiniPanel {\n            isMini = true\n            observeGameLevel(window)\n            setAlwaysOnTop(true)\n        }"), true,
                        "迷你窗: 迷你面板挂上来就是迷你、默认置顶(07 章决策 133)")
            expectEqual(lwv.contains("alwaysOnTopBeforeMini"), false,
                        "迷你窗: 完整尺寸那扇窗的置顶不随切迷你改(两扇窗各管各的)")
            // 封面边长必须是**算出来**的:它要先知道边长才能按像素预先重采样,跟着布局撑开
            // 就只剩运行期缩一条路,而那会把半调网点封面缩出摩尔纹黑斑。
            expectEqual(lwv.contains("private func miniCoverSide(_ m: MiniHeaderMetrics) -> CGFloat"), true,
                        "迷你封面: 边长按开着几行算出来,不靠 SwiftUI 撑开(撑开就没法预先重采样)")
            // 右上角窗口控件:迷你切换用画中画那对符号,几颗共用同一字号字重。
            expectEqual(lwv.contains("showsMiniLayout ? \"arrow.up.left.square\" : \"rectangle.inset.bottomright.filled\"")
                        && !lwv.contains("\"pip.enter\"") && !lwv.contains("\"pip.exit\""), true,
                        "窗口控件: 进迷你用「窗口缩到角落」、回完整用指向左上的箭头,不用画中画符号(07 章决策 131、137)")
            // 迷你尺寸在每个桌面都出现、能浮在别的 App 的全屏上;完整尺寸照旧能进原生全屏。持续守护和切换那一拍都按形态补(07 章决策 131)。
            expectEqual(sourceHas(lwv, "case (true, true):\n            wanted = [.canJoinAllSpaces, .fullScreenAuxiliary]")
                        && sourceHas(lwv, "case (false, _):\n            wanted = [.fullScreenPrimary]")
                        && lwv.contains("Self.enforceSpaceBehavior(win, mini: self?.isMini ?? false, floating: self?.isAlwaysOnTop ?? false)")
                        && (read("UI/LyricsMiniPanel.swift") ?? "").contains("collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]")
                        && !lwv.contains("enforceFullScreenCapability"), true,
                        "窗口控件: 迷你尺寸跟着切换桌面、浮在别的 App 的全屏上,完整尺寸能进原生全屏")
            // 迷你不置顶时就是一扇普通窗口:不跨桌面、不进别人的全屏 Space;切置顶当场补(07 章决策 134)。
            expectEqual(sourceHas(lwv, "case (true, false):\n            wanted = []\n            unwanted = [.fullScreenPrimary, .canJoinAllSpaces, .fullScreenAuxiliary]")
                        && lwv.contains("Self.enforceSpaceBehavior(window, mini: isMini, floating: on)"), true,
                        "窗口控件: 迷你不置顶时不跨桌面、不浮在全屏上,切置顶当场生效")
            // 迷你是一扇不激活 App 的面板,完整尺寸仍是场景那扇窗,切换是两扇窗交接;入口按形态分流(07 章决策 133)。
            let miniPanel = read("UI/LyricsMiniPanel.swift") ?? ""
            let morph = read("UI/LyricsWindowFormMorph.swift") ?? ""
            expectEqual(miniPanel.contains(".nonactivatingPanel]") && miniPanel.contains("becomesKeyOnlyIfNeeded = true")
                        && miniPanel.contains("override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }")
                        && miniPanel.contains("LyricsMiniHostingView(rootView: LyricsWindowView(hostsMiniPanel: true))"), true,
                        "迷你面板: 不激活 App、不当 key、认第一下点击,里面挂迷你那一份歌词窗口")
            expectEqual(sourceHas(lwv, "if window is LyricsMiniPanel {\n            switchToFullWindow(from: window, animated: animated)")
                        && lwv.contains("prepare: { done in done(LyricsMiniPanelHost.make(frame: target)) },")
                        && lwv.contains("AppActions.shared.openLyricsWindowScene?()")
                        && morph.contains("window.level = Self.hiddenLevel")
                        && morph.contains("finish(destination)")
                        && !morph.contains("func run(window:"), true,
                        "迷你面板: 进出迷你是两扇窗交接,变形动画截源窗口和目标窗口")
            // 反复切换:关掉的源窗口层级要还回去,复用的场景窗靠轮询拿到、先藏再摆出来(07 章决策 135)。
            expectEqual(sourceHas(morph, "finish(destination)\n        // 关掉的源窗口层级还回去")
                        && sourceHas(morph, "        source.level = sourceLevel\n        CATransaction.flush()")
                        && lwv.contains("if let scene = sceneWindow, scene.isVisible { return deliverFullWindow(scene) }")
                        && sourceHas(lwv, "} else {\n            LyricsWindowSession.sceneWindow = window\n        }")
                        && lwv.contains("reused.level = LyricsWindowFormMorph.hiddenLevel")
                        && sourceHas(lwv, "if window == nil, let reused { _ = self?.formMorph.releaseHold() reused.level = reusedLevel }"), true,
                        "迷你面板: 反复切换时关掉的窗口层级还原、复用的场景窗拿得到")
            // 出迷你:复用的完整那扇在开窗入口打开它之前就压下、看守上(开窗入口会把隐身压着的同一扇还回原层级);
            // 隐身压着的面板交接期间由切换管着,不被正常打开先还上来(07 章决策 215)。
            let toFull = sourceBody("private func switchToFullWindow(from panel: NSWindow, animated: Bool) {", in: lwv)
            let heldAt = toFull.range(of: "self?.formMorph.holdHidden(reused)")?.lowerBound
            let openAt = toFull.range(of: "AppActions.shared.openLyricsWindowScene?()")?.lowerBound
            expectEqual([heldAt != nil && openAt != nil && heldAt! < openAt!,
                         sourceHas(toFull, "WindowActivation.levelBeforeHiding($0) ??"),
                         sourceHas(toFull, "let holdsPanel = WindowActivation.isHidden(panel) if holdsPanel { WindowActivation.beginTransitionHold(panel) }"),
                         sourceHas(toFull, "self?.closeForHandoff(panel) if holdsPanel { _ = WindowActivation.endTransitionHold(panel) }"),
                         sourceHas(toFull, "if holdsPanel, let level = WindowActivation.endTransitionHold(panel) { panel.level = level }")],
                        [true, true, true, true, true],
                        "迷你面板: 出迷你先压复用的完整那扇再开窗;隐身压着的面板交接到关掉都不还层级,没开出来才按想要的还")
            expectEqual(sourceHas(lwv, "if mini {\n            LyricsMiniPanelHost.show()\n            WindowActivation.hideNewWindows()\n        } else {\n            LyricsMiniPanelHost.closeHeldPanel()\n            openScene()\n        }")
                        && lwv.contains("if formRequest.map({ !$0.mini && $0.isFresh(now: Date()) }) == true { return }"), true,
                        "迷你面板: 打开入口按形态分流,面板开着、要完整尺寸时交给面板自己切")
            expectEqual(lwv.contains("let inactive = window is LyricsMiniPanel ? !miniPointerInside : !(debugKeyOverride ?? window.isKeyWindow)")
                        && lwv.contains("if !hostsMiniPanel { AuxiliaryWindowActivation.windowDidAppear(\"lyrics-window\") }")
                        && lwv.contains("if !isMiniPanel { addToWindowsMenu(window) }"), true,
                        "迷你面板: 红绿灯跟着指针显隐,不参与 Dock 图标记账、不进窗口菜单")
            expectEqual(lwv.contains("rectangle.compress.vertical"), false,
                        "窗口控件: 别换回「横杠夹箭头」那颗,Apple 自家 App 里看不懂它管什么")
            expectEqual(lwv.components(separatedBy: ".font(Self.windowActionIconFont)").count - 1, 4,
                        "窗口控件: 四个图标位(置顶/全屏/控制条/迷你)都走同一个字号字重常量")
            // 迷你窗那颗「设置…」在底部控制条最右(07 章决策 121),不在右上角胶囊里;
            // 点了翻到 设置 › 歌词显示 › 歌词窗口,预览停在迷你尺寸。
            if let r = lwv.range(of: "private func windowActionsCapsule() -> some View {") {
                let capsule = String(lwv[r.upperBound...].prefix(2500))
                expectEqual(capsule.contains("openMiniWindowSettings()"), false,
                            "窗口控件: 「设置…」不在右上角胶囊里")
            } else {
                expectEqual(true, false, "窗口控件(契约): 读不到 windowActionsCapsule(改名了?)")
            }
            if let r = lwv.range(of: "private func openMiniWindowSettings() {") {
                let body = String(lwv[r.upperBound...].prefix(600))
                let steps = ["forKey: LyricsSurface.appearanceSectionStorageKey)",
                             "UserDefaults.standard.set(true, forKey: LyricsWindowPreviewStage.showsMiniStorageKey)",
                             "AppActions.shared.requestSettings(.tab(.appearance))",
                             "AppActions.shared.openSettings?()"]
                let positions = steps.compactMap { body.range(of: $0)?.lowerBound }
                expectEqual(positions.count == steps.count && zip(positions, positions.dropFirst()).allSatisfy { $0.0 < $0.1 }, true,
                            "窗口控件: 「设置…」先写分段键和迷你预览、再请求「歌词显示」、最后打开设置窗口")
                expectEqual(body.contains("UserDefaults.standard.set(SettingsSearchCatalog.lyricsWindowSectionValue,"), true,
                            "窗口控件: 分段取值读 Core 常量,别抄 \"lyricsWindow\" 字面量")
            } else {
                expectEqual(true, false, "窗口控件(契约): 读不到 openMiniWindowSettings(改名了?)")
            }
        } else {
            expectEqual(true, false, "文字颜色: 读不到 UI/LyricsWindowView.swift(路径挪了?)")
        }
        if let settings = read("Settings/AppSettings.swift") {
            expectEqual(settings.contains("lyricsWindowTextColorMode")
                        && settings.contains("lyricsWindowMiniTextColorMode"), true,
                        "文字颜色: 完整 / 迷你各存一套,同这一族其余外观设置")
            expectEqual(
                settings.contains(
                    "(defaults.object(forKey: Keys.lyricsWindowMiniShowsControls) as? Bool) ?? true"),
                true,
                "迷你控制条: 默认开,且判「没存过」要用 object(forKey:) 而不是 bool(forKey:)")
        }
        if let settings = read("Settings/AppSettings.swift") {
            // `bool(forKey:)` 对"没存过"也返回 false,会把默认悄悄变成关 —— 时间行要让所有人
            // (含老用户)升级即可见,所以必须走 object(forKey:) as? Bool 这条。
            expectEqual(
                settings.contains(
                    "(defaults.object(forKey: Keys.lyricsWindowMiniShowsTime) as? Bool) ?? true"),
                true,
                "迷你时间行: 默认开,且判「没存过」要用 object(forKey:) 而不是 bool(forKey:)")
        } else {
            expectEqual(true, false, "迷你控制条: 读不到 Settings/AppSettings.swift(路径挪了?)")
        }
        // 迷你顶部信息宽度 = 窗口宽度的百分比(07 章决策 74)。
        if let settings = read("Settings/AppSettings.swift") {
            expectEqual(sourceHas(settings, "(defaults.object(forKey: Keys.lyricsWindowMiniHeaderWidthPercent) as? Double)\n            ?? LyricsWindowMiniHeaderWidth.defaultPercent"),
                        true, "迷你顶部宽度: 没存过按 Core 里那个默认值读")
            expectEqual(sourceHas(settings, "(defaults.object(forKey: Keys.lyricsWindowMiniHeaderHeightPercent) as? Double)\n            ?? LyricsWindowMiniHeaderSize.defaultPercent"),
                        true, "迷你顶部高度: 没存过按 Core 里那个默认值读")
        }
        if let lwv = read("UI/LyricsWindowView.swift") {
            expectEqual(lwv.contains("miniTopInfo(windowSize: geo.size)"), true,
                        "迷你顶部宽度 / 高度: 按这扇窗此刻的尺寸算")
            expectEqual(lwv.contains("windowHeight: windowSize.height, percent: playback.miniHeaderHeightPercent))"), true,
                        "迷你顶部高度: 倍率按窗口高度和「高度」百分比算")
            expectEqual(lwv.contains("private static let miniInfoFontSize"), false,
                        "迷你顶部高度: 基准字号只在 Core 那一份(LyricsWindowMiniHeaderSize),视图里别再写死一份")
            expectEqual(sourceHas(lwv, ".frame(width: width)\n            // 预览里报出这一组的范围"), true,
                        "迷你顶部宽度: 先定宽再报范围,预览虚线框画的就是这块宽度")
            expectEqual(lwv.contains(".padding(.horizontal, 76)"), false,
                        "迷你顶部宽度: 不再按两侧固定边距摆")
        }
        if let settingsView = read("SettingsView.swift") {
            expectEqual(settingsView.contains("in: LyricsWindowMiniHeaderWidth.percentRange, step: LyricsWindowMiniHeaderWidth.percentStep,"), true,
                        "迷你顶部宽度: 「顶部信息」浮层里那根滑杆的范围和步长读 Core")
            expectEqual(settingsView.contains("s.lyricsWindowMiniHeaderWidthPercent = LyricsWindowMiniHeaderWidth.defaultPercent"), true,
                        "迷你顶部宽度: 迷你「重置」把宽度一起还原")
            expectEqual(settingsView.contains("in: LyricsWindowMiniHeaderSize.percentRange, step: LyricsWindowMiniHeaderSize.percentStep,"), true,
                        "迷你顶部高度: 「顶部信息」浮层里那根滑杆的范围和步长读 Core")
            expectEqual(settingsView.contains("s.lyricsWindowMiniHeaderHeightPercent = LyricsWindowMiniHeaderSize.defaultPercent"), true,
                        "迷你顶部高度: 迷你「重置」把高度一起还原")
            expectEqual(settingsView.contains("LyricsWindowPreviewStage(highlightsHeader: lyricsWindowPopover == .info)"), true,
                        "迷你顶部宽度: 工具栏「顶部信息」浮层开着时预览虚线框亮着")
        }
    }

    // ---- 悬浮歌词:滚动模式 / 快捷菜单 / 描边与字号的接线 ----
    //
    // 这几条都是**静默**型:改坏了界面照常能用,只在某种时刻不对劲,没有别的测试会红。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String? {
            try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8)
        }
        if let view = read("UI/LyricsOverlayView.swift") {
            // 换句动画(样子见 04 章决策 52,做法见 04 章决策 54):开关关着、或开了「减弱动态效果」时不用舞台;开着时两格交给
            // OverlayLineChangeStage,位移、放大、淡入淡出由它装 Core Animation 动画,卡片上不挂 SwiftUI 的配对 / 过渡动画。
            expectEqual(sourceHas(sourceBody("private var animatesLineChange: Bool", in: view), "playback.lineChangeAnimation && !reduceMotion")
                        && sourceHas(view, "            if animatesLineChange {\n                lineChangeRows\n            } else if let alternate = alternatePlacement {")
                        && view.contains("OverlayLineChangeStage(")
                        && view.contains("private var nextSlotID: String { \"line\\((playback.lineIndex ?? -1) + 1)\" }")
                        && !view.contains("matchedGeometryEffect")
                        && !view.contains(".animation(Self.animation, value: key)"), true,
                        "悬浮换句动画: 只在开着时用舞台;卡片上不挂 SwiftUI 的配对 / 过渡动画(每一帧都要整张卡片过一遍更新)")
            // 设置里「换句动画」那一格:系统开着「减弱动态效果」时多一行小字说明不会播放,开关照常能拨(04 章决策 102)。
            // 说明跟上面那道判断读同一个环境值;判断不再看它、或说明换了条件,都只表现成「说了不播却在播」或者反过来。
            let layoutRows = sourceBody("struct OverlayLayoutSettingsRows: View", in: read("UI/OverlayStyleSettingsRows.swift") ?? "")
            expectEqual(sourceHas(layoutRows, "@Environment(\\.accessibilityReduceMotion) private var reduceMotion")
                        && sourceHas(layoutRows, "title: L10n.t(\"换句动画\")")
                        && sourceHas(layoutRows, "detail: reduceMotion ? L10n.t(\"系统已开启「减弱动态效果」，不会播放\") : nil,\n                    isOn: $settings.overlayLineChangeAnimation")
                        && !layoutRows.contains("disabled(reduceMotion")
                        && sourceHas(sourceBody("private var animatesLineChange: Bool", in: view), "&& !reduceMotion")
                        && sourceHas(view, "@Environment(\\.accessibilityReduceMotion) private var reduceMotion"), true,
                        "悬浮换句动画: 减弱动态效果开着时设置那一格说明不会播放,开关不置灰,跟视图的判断读同一个环境值")
            // 前奏 / 间奏「•••」下方那句的整行读音、译文按那一句的声部和对唱留白摆(04 章决策 121):换句动画关着、开着两条路
            // 都套 `upcomingLineAnnotation`。按当前句摆时对唱歌里落到正中或卡片边上,界面照常能用,别的测试不会红。
            // 读音排在那句上面、下面各一处,译文一处。
            let annotation = sourceBody("private func upcomingLineAnnotation<", in: view)
            let plainRows = sourceBody("private var lyricsRows: some View", in: view)
            let upcomingRows = sourceBody("private var upcomingPlainRows: AnyView", in: view)
            let singingRows = sourceBody("private var singingPlainRows: AnyView", in: view)
            let stageRows = sourceBody("private var lineChangeRows: some View", in: view)
            expectEqual([sourceHas(annotation, "row.frame(maxWidth: .infinity, alignment: frameAlignment(for: nextLineDuetSide))"),
                         sourceHas(annotation, ".multilineTextAlignment(textAlignment(for: nextLineDuetSide))"),
                         sourceHas(annotation, ".padding(.leading, nextLineInsetsDelta.leading)"),
                         sourceHas(annotation, ".padding(.trailing, nextLineInsetsDelta.trailing)")]
                        + [upcomingRows, stageRows].flatMap { rows in
                            [sourceCount(rows, "upcomingLineAnnotation(romanizationRow)") == 2,
                             sourceCount(rows, "upcomingLineAnnotation(translationRow)") == 1]
                        },
                        Array(repeating: true, count: 8),
                        "悬浮歌词前奏: 「•••」下方那句的读音、译文按那一句的声部和对唱留白摆,换句动画关着、开着都是")
            // 前奏 / 间奏「•••」下方那句的整行读音、译文只在「下一句」画着时出现(`OverlayRowPlan`),不会直接接在圆点下面。读音排在
            // 那句上面时它顶上用「下一句」那一项(负值夹到 0),那句顶上用读音那一项;换句动画里排在上面的读音是下一格最顶上那一行,
            // 顶上由两格之间的间距给(04 章决策 133)。
            let romaGap = sourceBody("private var upcomingRomanizationSpacing: CGFloat", in: view)
            let trGap = sourceBody("private var upcomingTranslationSpacing: CGFloat", in: view)
            expectEqual([sourceHas(romaGap, "romanizationRowAbove ? nextLineSpacing : CGFloat(rowSpacing.romanization)"),
                         sourceHas(trGap, "translationSpacing(afterReadings: translationFollowsNextReadings, afterRomanizationRow: romanizationRowBelow)"),
                         !view.contains("upcomingAnnotationFollowsDots"),
                         sourceCount(upcomingRows, ".padding(.top, upcomingRomanizationSpacing)") == 2,
                         sourceCount(stageRows, ".padding(.top, upcomingRomanizationSpacing)") == 1,
                         sourceHas(stageRows, ".padding(.top, line == nil && romanizationRowAbove ? CGFloat(rowSpacing.romanization) : 0)"),
                         sourceCount(upcomingRows, ".padding(.top, upcomingTranslationSpacing)") == 1,
                         sourceCount(stageRows, ".padding(.top, upcomingTranslationSpacing)") == 1,
                         sourceHas(stageRows, "annotationsAbove: line == nil && romanizationRowAbove),")],
                        Array(repeating: true, count: 9),
                        "悬浮歌词前奏: 「•••」下方那句的读音按「注音位置」排在那句上面或下面,间距换句动画关着、开着同一套")
            // 「下一句」那一行顶上的间距(04 章决策 123):紧跟「•••」、紧跟读音带,或它自己顶上是逐词读音时负值夹到 0;换句动画两格之间
            // 下一格没画「下一句」时同样夹;上下交替两格之间按上面那一格的底边、下面那一格的顶边判。漏了的话负间距压到圆点或读音上,
            // 别的测试不会红。
            let nextGap = sourceBody("private var nextLineSpacing: CGFloat", in: view)
            let followsReadings = sourceBody("private var nextLineFollowsLineReadings: Bool", in: view)
            let readingsOnTop = sourceBody("private var nextLineReadingsOnTop: Bool", in: view)
            let stageGap = sourceBody("private var lineChangeStageSpacing: CGFloat", in: view)
            let altGap = sourceBody("private var alternateSpacing: OverlayRowSpacing.AlternateSlotSpacing", in: view)
            expectEqual([sourceHas(nextGap, "OverlayRowSpacing.spacing(nextLine: rowSpacing.nextLine, belowIntroDots: line == nil,"),
                         sourceHas(nextGap, "belowReadings: nextLineFollowsLineReadings, readingsOnTop: nextLineReadingsOnTop"),
                         sourceHas(followsReadings, "line != nil && translationRowText == nil"),
                         sourceHas(followsReadings, "(romanizationRowBelow || (usesPerWordRomanization && playback.readingPosition == .below))"),
                         sourceHas(readingsOnTop, "upcomingWordGroups != nil && playback.readingPosition == .above"),
                         sourceHas(stageGap, "OverlayRowSpacing.spacing(lineChangeStage: Double(nextLineSpacing), nextLineDrawn: nextRowNow.id != nil)"),
                         sourceHas(stageRows, "spacing: lineChangeStageSpacing,"),
                         sourceHas(upcomingRows, ".padding(.top, romanizationRowAbove ? CGFloat(rowSpacing.romanization) : nextLineSpacing)"),
                         sourceCount(singingRows, ".padding(.top, nextLineSpacing)") == 1,
                         sourceHas(altGap, "current: .init(perWordReadings: line != nil && usesPerWordRomanization,"),
                         sourceHas(altGap, "readingRow: romanizationRowText != nil, translationRow: translationRowText != nil),"),
                         sourceHas(altGap, "next: .init(perWordReadings: nextLineText != nil && upcomingWordGroups != nil,"),
                         sourceHas(altGap, "readingRow: alternateNextRomanization != nil, translationRow: alternateNextTranslation != nil),"),
                         sourceHas(plainRows, "alternateNextSlot.padding(.top, CGFloat(alternateSpacing.gapBelowCurrent))"),
                         sourceHas(plainRows, "alternateMainSlot.padding(.top, CGFloat(alternateSpacing.gapBelowNext))"),
                         sourceCount(view, "CGFloat(rowSpacing.nextLine)") == 0],
                        Array(repeating: true, count: 16),
                        "悬浮歌词下一句: 紧跟「•••」/ 读音带、顶上是读音时负间距夹到 0,换句动画、上下交替、不交替三条路都是")
            if let stage = read("UI/OverlayLineChangeStage.swift") {
                // 新主句跟上一拍下一句同号才从它那一格、按它的字号起步,否则原地淡入。
                expectEqual(stage.contains("if lastNextRow.id == m.id, let oldNext = next, oldNext.id == m.id {")
                            && stage.contains("pendingEntry = .rise(from: oldNext.contentBox(in: oldNext.view.frame), scale: lastNextRow.scale,")
                            && stage.contains("pendingEntry = .fade"), true,
                            "悬浮换句动画: 新主句跟上一拍下一句同号才走上来,否则原地淡入")
                // 走上来的那一句只有一份:按预览的字号、跟预览一样的亮度起步,边走边放大、变实;不跟旧的下一句叠着交叉淡化
                // (路上看得出两份在替换)。起步亮度按描边、未唱色算,下一句预览的颜色跟它用同一个常量。
                expectEqual(stage.contains("layer.add(Self.fade(from: Float(riseStartOpacity), to: 1, duration: OverlayLineRise.duration,")
                            && !stage.contains("lineCrossfade")
                            && view.contains("riseStartOpacity: OverlayLineRise.startOpacity(")
                            && view.contains(": playback.displayForegroundColor.opacity(OverlayLineRise.previewOpacity)"), true,
                            "悬浮换句动画: 走上来的那一句按预览的亮度起步、边走边变实,不跟旧下一句交叉淡化")
                // 主句上下的读音、译文跟主句同一个变换走上来,另外从透明渐显(起步时常在窗口底边以外,整块实着走会露出被裁掉的半截);
                // 上一拍下一句那一格本来就带着它们(前奏 / 间奏)时不渐显。读音排在上方时单独一格(head)摆在主句正上方,
                // 摆放、上报位置、撑高、淡出、拆除都跟 tail 一样带上(04 章决策 133)。
                expectEqual([stage.contains("annotationsFade: !lastNextRow.carriesAnnotations,"),
                             stage.contains("fromLeadsWithHead: lastNextRow.carriesAnnotations && lastNextRow.annotationsAbove)"),
                             stage.contains("let annotationLayers = [main.headView?.layer, main.tailView?.layer].compactMap { $0 }"),
                             sourceCount(stage, "for target in [layer] + annotationLayers {") == 2,
                             stage.contains("if annotationsFade {\n                    for target in annotationLayers {"),
                             stage.contains("OverlayLineRise.riseAlignsHead(fromLeadsWithHead: fromLeadsWithHead, hasHead: main.headView != nil)"),
                             stage.contains("if let head = main?.headView, head.frame != headFrame { head.frame = headFrame }"),
                             stage.contains("if main.headView != nil { origins[main.headID] = headFrame.origin }"),
                             stage.contains("OverlayLineRise.stageColumn(head: main?.headHeight(width: width) ?? 0,"),
                             stage.contains("if let head = cell.headView { addSubview(head) }"),
                             stage.contains("if let head = cell.headView { retire(view: head) }"),
                             stage.contains("main?.headView?.removeFromSuperview()"),
                             stage.contains("Self.sync(&headHost, slot.head, slot.alignment, superview: host.view.superview)"),
                             sourceHas(stageRows, "head: line == nil || !romanizationRowAbove ? nil"),
                             sourceHas(stageRows, "AnyView(lineChangeSlot(mainSlotID + \"#head\", alignment: duetFrameAlignment, insets: pad) {"),
                             sourceHas(stageRows, "if !romanizationRowAbove {\n                                    romanizationRow.reportsContentRow(.romanization, in: contentRowRectsSpace)")],
                            Array(repeating: true, count: 16),
                            "悬浮换句动画: 读音、译文跟主句一起走上来、从透明渐显;间奏接回时不渐显;读音在上方时单独一格摆在主句上面")
                // 走上来的那行路上不挡东西:旧下一句当场收掉,新的后半程才淡入,旧主句原地淡完。
                expectEqual(sourceHas(stage, "next?.view.removeFromSuperview()\n            next = install(n)")
                            && stage.contains("lateIn.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + OverlayLineRise.lateInDelay")
                            && stage.contains("Self.fade(from: 1, to: 0, duration: OverlayLineRise.fadeOutDuration,"), true,
                            "悬浮换句动画: 旧的下一句当场收掉、新的后半程淡入,旧主句原地淡完")
                // 舞台不接鼠标;换句前比换句后高时撑住高度,到新主句走完再放开。
                expectEqual(stage.contains("override func hitTest(_ point: NSPoint) -> NSView? { nil }")
                            && stage.contains("return CGSize(width: width, height: max(contentHeight(width: width), heldHeight ?? 0))"), true,
                            "悬浮换句动画: 舞台不接鼠标;换句前更高时撑住高度(不然走上来的那一句起步时被窗口下沿裁掉)")
                // 对唱留白由舞台每一格各自带,卡片外面不加:换人唱时舞台不横移,正在淡出的旧句不被带着横跳;
                // 新主句起步时按两头字那一块的对齐点横向也挪,不只挪纵向。
                expectEqual(view.contains(".padding(.leading, animatesLineChange ? 0 : duetPadding.leading)")
                            && stage.contains("let offset = CGVector(dx: from.minX + from.width * fraction - anchor.x, dy: from.minY - box.minY)"), true,
                            "悬浮换句动画: 对唱留白在格子里、换人唱时舞台不横移;新主句起步横向对上预览那一块")
                expectEqual(stage.components(separatedBy: "host.safeAreaRegions = []").count - 1, 2,
                            "悬浮换句动画: 两种托管视图都不吃窗口安全区,编辑台超宽卡片伸到侧边栏底下时字不右移(04 章决策 79)")
            } else {
                expectEqual(true, false, "悬浮换句动画: 读不到 UI/OverlayLineChangeStage.swift(路径挪了?)")
            }
            // 读音、译文跟着自己那一句走:两格(这一句 / 下一句);格子里量的矩形在格子根部接住、清零,由外层按舞台位置发出。
            // 坐标空间定义在撑满整宽的那一层上,量出来的才是相对格子左上角的(定义在内容自己身上会少算居中 / 靠右的横向偏移)。
            expectEqual(view.components(separatedBy: "content: AnyView(lineChangeSlot(").count - 1 == 2
                        && sourceHas(view, "content: content().frame(maxWidth: .infinity, alignment: alignment)\n                                      .padding(.leading, insets.leading).padding(.trailing, insets.trailing))")
                        && view.contains(".transformPreference(LyricsTextRectPreferenceKey.self) { $0 = .zero }")
                        && view.contains(".background(OverlayLineChangeReportEmitter(reports: lineChangeReports, coordinateSpace: overlayCoordSpaceName,"), true,
                        "悬浮换句动画: 开着时卡片里只有这一句 / 下一句两格;格子撑满整宽后量矩形,接住清零、由外层按舞台位置发出")
            // 默认 loops = true 是给灵动岛歌名那类常驻标签的;歌词行滚一遍停在句尾,等换句才归零。
            expectEqual(view.contains("MarqueeText(id: id, restingAlignment: alignment, loops: false)"), true,
                        "悬浮滚动: overlayScroll 的跑马灯必须 loops: false(否则滚完一行又跳回开头)")
            // 还没轮到唱的下一句不滚:预览那一段里不许再出现滚动 / 配速行。
            if let a = view.range(of: "private func nextLinePreviewContent"),
               let b = view.range(of: "private func upcomingGroupColumns"), a.upperBound < b.lowerBound {
                let body = String(view[a.upperBound..<b.lowerBound])
                expectEqual(body.contains("stillUpcomingText(next"), true, "悬浮滚动: 下一句在滚动模式下固定显示")
                expectEqual(body.contains("overlayScroll(") || body.contains("pacedLayerRow("), false,
                            "悬浮滚动: 下一句预览里不许再挂滚动(还没唱的内容不该动)")
                expectEqual(body.contains(".frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)"), true,
                            "悬浮滚动: 放不下的逐词列从开头显示(frame 要带 minWidth: 0,否则被居中、两头都裁)")
            } else {
                expectEqual(true, false, "悬浮滚动: 找不到 nextLinePreviewContent / upcomingGroupColumns(改名了?)")
            }
            // 截断的那一行先撑满再描边,否则描边剪影在另一个宽度上截断、轮廓对不上字。
            if let a = view.range(of: "private func stillUpcomingText"), let b = view.range(of: "/// 按显示时长配速的图层行") {
                expectEqual(String(view[a.upperBound..<b.lowerBound]).contains("lyricStroke(base.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading), ink: color, translation: translation)"), true,
                            "描边: 不滚的那一行截断时先撑满整行再描边")
            } else {
                expectEqual(true, false, "描边: 找不到 stillUpcomingText(改名了?)")
            }
            // 换行模式那条 SwiftUI 描边跟滚动模式的图层描边同一组参数。
            let stroke = (read("UI/LyricTextStroke.swift") ?? "").components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            expectEqual(sourceCount(stroke, "width: width.points"), 2,
                        "描边: SwiftUI 那条的粗细取设置里那一档(`OverlayTextStrokeWidth`)")
            expectEqual(sourceHas(stroke, "LyricStrokeMask.expand(px, width: w, height: h, sigma: width, scale: scale, opacity: opacity)"), true,
                        "描边: SwiftUI 那条跟图层行共用同一段模糊加拉伸")
            // Canvas、`.blur`、取 `cgImage` 都走系统的 GPU 渲染器,换一句进程内存冲高几十 MB(04 章决策 150)。
            expectEqual(["Canvas", ".blur(", ".alphaThreshold(", "cgImage", "nsImage"].filter { stroke.contains($0) }, [],
                        "描边: SwiftUI 那条在 CPU 上出图,不走 GPU 渲染器")
            // 半透明的混排文字离屏画时,换了字体的字透明度乘两次、描边变细:剪影用实色,字色的透明度乘进结果。
            expectEqual(sourceHas(stroke, "silhouette\n.foregroundStyle(.black)\n.padding(width * 2)")
                        && sourceHas(stroke, "$0.resolve(in: environment).opacity"), true,
                        "描边: 剪影用实色画,字色透明度另乘")
            // 描边颜色只在贴图时上:颜色进了出图那一层的字段,改色、跟随封面渐变时每一步都要重画。
            let raster = sourceBody("private struct LyricStrokeRaster<Silhouette: View>: View {", in: stroke)
            expectEqual(!raster.isEmpty && !raster.contains(": Color") && !raster.contains("foregroundStyle(color") && sourceHas(raster, ".renderingMode(.template)"), true,
                        "描边: 颜色不进位图")
            // 内容变高、窗口还没跟上的那几帧:没有 minHeight: 0,frame 取内容高度、被宿主垂直居中,整块上跳。
            expectEqual(view.contains(".frame(minHeight: 0, maxHeight: .infinity, alignment: playback.placementMode.anchorsBottom ? .bottom : .top)"), true,
                        "悬浮高度: 根视图贴锚边那条 frame 必须带 minHeight: 0(否则换行变高时整块跳一下)")
            // 控制排只在背景透明时跟着歌词块换边;有背景、或「仅按钮」加自动对齐时落在窗口正中,落点和留白两处都要认这条。
            expectEqual(sourceHas(view, "playback.hoverControlsTrigger.controlsFollowLyrics( backgroundVisible: playback.backgroundIsVisible, alignment: alignmentOverride)"), true,
                        "悬浮控制排: 跟不跟歌词块由背景是否可见、触发区域和对齐方式决定")
            expectEqual(view.components(separatedBy: "guard controlsFollowLyrics else").count - 1, 2,
                        "悬浮控制排: controlsFrameAlignment 与 controlsInsets 都要在有背景时退回居中 / 零留白")
        } else {
            expectEqual(true, false, "悬浮滚动: 读不到 UI/LyricsOverlayView.swift(路径挪了?)")
        }
        // 「调整宽度」模式在锁定、窗口藏起来、关掉「悬停时显示控制条」时都得退出 —— 漏一处就会留下一圈
        // 虚线,或者一条没人能收回的点击穿透缺口。
        if let ctrl = read("UI/LyricsOverlayWindowController.swift") {
            if let a = ctrl.range(of: "func setLocked("), let b = ctrl.range(of: "private func maybeShowDragHintOnFirstUnlock") {
                expectEqual(String(ctrl[a.upperBound..<b.lowerBound]).contains("setAdjustingWidth(false)"), true,
                            "悬浮调宽: 锁定时退出调整宽度模式")
            } else {
                expectEqual(true, false, "悬浮调宽: 找不到 setLocked(改名了?)")
            }
            if let a = ctrl.range(of: "private func removeMouseMonitors()"), let b = ctrl.range(of: "private func installMouseMonitors()") {
                expectEqual(String(ctrl[a.upperBound..<b.lowerBound]).contains("setAdjustingWidth(false)"), true,
                            "悬浮调宽: 窗口藏起来(卸监听器)时退出调整宽度模式")
            } else {
                expectEqual(true, false, "悬浮调宽: 找不到 removeMouseMonitors(改名了?)")
            }
            expectEqual(ctrl.contains("if !newValue { self.setAdjustingWidth(false) }"), true,
                        "悬浮调宽: 关掉「悬停时显示控制条」时退出调整宽度模式")
            expectEqual(ctrl.components(separatedBy: "window?.ignoresMouseEvents = true").count - 1 >= 1
                        && ctrl.contains("private func releaseEdgeCapture()"), true,
                        "悬浮调宽: 边缘捕获有统一的还原入口")
            // 后台光标开关与重设定时器只在压着边的那段时间开着,还原时一起收掉。
            if let a = ctrl.range(of: "private func releaseEdgeCapture()"), let b = ctrl.range(of: "private func applyWidthDrag(") {
                let body = String(ctrl[a.upperBound..<b.lowerBound])
                expectEqual(body.contains("BackgroundCursor.setEnabled(false, for: ObjectIdentifier(self))") && body.contains("edgeCursorTimer?.invalidate()"), true,
                            "悬浮调宽: 离开边缘时关掉后台光标并停掉重设定时器")
            } else {
                expectEqual(true, false, "悬浮调宽: 找不到 releaseEdgeCapture / applyWidthDrag(改名了?)")
            }
        } else {
            expectEqual(true, false, "悬浮调宽: 读不到 UI/LyricsOverlayWindowController.swift")
        }
        // 灵动岛展开区的随机 / 循环键只在这个播放器此刻随机、循环都能切时出现;模式与能切哪几档必须一起赋值。
        if let notch = notchCardSourceIfReadable({ read("UI/" + $0) }), let coordinator = read("PlaybackCoordinator.swift") {
            expectEqual(notch.contains(".map { mode, options in options.contains(.shuffle) && options.canRepeat ? mode : nil }"),
                        true, "灵动岛模式键: 只在随机、循环都能切时给出播放模式")
            expectEqual(coordinator.components(separatedBy: "playbackMode = ").count - 1, 1,
                        "灵动岛模式键: playbackMode 只在 applyPlaybackMode 里赋值(跟 playbackModeOptions 一起)")
            expectEqual(coordinator.components(separatedBy: "playbackModeOptions = ").count - 1, 1,
                        "灵动岛模式键: playbackModeOptions 只在 applyPlaybackMode 里赋值")
            // 上次没读到模式时 playbackModeOptions 是空集合,设模式不能拿它判档(会把要的档全降成列表)。
            expectEqual(sourceHas(coordinator, "playbackMode == nil ? nil : playbackModeOptions"), true,
                        "设模式: 没读到模式时已知的能切哪几档是 nil,不是空集合")
            for signature in ["func setPlaybackMode(_ target:", "private func setYouTubeMusicWebMode("] {
                let body = sourceBody(signature, in: coordinator)
                expectEqual(sourceHas(body, "let known = knownPlaybackModeOptions")
                                && sourceHas(body, "playbackModeWrite(")
                                && !body.contains("allows(target)"), true,
                            "设模式: \(signature) 经 playbackModeWrite 判档,上次没读到时当场重读")
            }
        } else {
            expectEqual(true, false, "灵动岛模式键: 读不到 NotchLyricsView.swift / PlaybackCoordinator.swift")
        }
        if let row = read("UI/OverlayScrollingLyricRow.swift") {
            // 静置(暂停 / 这句唱完)摆在此刻该在的滚动位置,不是起点 —— 否则唱完那一刻跳回开头。
            expectEqual(row.contains("let offset = MenuBarMarquee.karaokeFillX(atMs: nowMs, path: scrollPath)"), true,
                        "图层滚动行: 静置位置按此刻的滚动偏移取")
            expectEqual(row.contains("restingX - pixelAligned(offset)"), true, "图层滚动行: 静置时减去此刻的偏移")
            // 位图像素数跟图层点尺寸 × 比例对不上,或长图停在半像素上,Core Animation 都会重采样,1x 屏上整行发糊。
            expectEqual(row.contains("boxHeight: alignedUp(blockHeight + 2 * inset, scale: scale)")
                        && row.contains("imageWidth: alignedUp(r.boxWidth, scale: scale)")
                        && row.contains("Int((g.imageWidth * g.scale).rounded(.up))"), true,
                        "图层滚动行: 位图宽高对齐到整像素,贴图不拉伸")
            expectEqual(row.contains("let restingX = pixelAligned(") && row.contains("pixelAligned((bounds.height - (boxHeight - inkPadTop - inkPadBottom)) / 2) - inkPadBottom"), true,
                        "图层滚动行: 静置落点对齐到整像素")
            // 暂停时外推要冻住,否则停着也会每 250ms 判一次漂移重装。
            expectEqual(row.contains("if spec?.paused == true { return installed }"), true,
                        "图层滚动行: 暂停时 predictedMs 冻在装动画那一刻")
            expectEqual(row.contains("let width = stroke.width.points") && row.contains("LyricStrokeMask.expand(") && row.contains("sigma: width, scale: scale"), true,
                        "描边: 图层那条取同一档粗细,跟换行模式共用同一段模糊加拉伸")
        } else {
            expectEqual(true, false, "图层滚动行: 读不到 UI/OverlayScrollingLyricRow.swift(路径挪了?)")
        }
        if let ctl = read("UI/LyricsOverlayWindowController.swift") {
            // 点 ⚙ 是全局监听器收到的;同步 popUp 会让菜单整个跟踪循环嵌在那次事件派发里跑。
            expectEqual(ctl.contains("self.isQuickMenuOpen = true") && ctl.contains("self.isQuickMenuOpen = false"), true,
                        "快捷菜单: 弹出期间标记 isQuickMenuOpen")
            expectEqual(ctl.contains("guard let window, !isQuickMenuOpen else { return }"), true,
                        "快捷菜单: 菜单开着时悬停逻辑整段跳过(菜单盖在悬浮窗上,判坐标会反复重渲染)")
            if let r = ctl.range(of: "case .settingsMenu:") {
                let after = String(ctl[r.upperBound...].prefix(600))
                expectEqual(after.contains("let timer = Timer(timeInterval: 0, repeats: false)")
                                && after.contains("RunLoop.main.add(timer, forMode: .common)"), true,
                            "快捷菜单: 推迟一拍再弹,别在鼠标监听器回调里同步 popUp")
                // 菜单跟踪循环嵌在主队列任务里时,菜单开着期间主队列别的任务全停(当前句换图、换句更新都卡住)。
                expectEqual(after.contains("DispatchQueue.main.async"), false,
                            "快捷菜单: 不用主队列任务推迟弹出,菜单开着时歌词照常走")
            } else {
                expectEqual(true, false, "快捷菜单: 找不到 case .settingsMenu(改名了?)")
            }
        }
        if let hk = read("Settings/GlobalHotkeys.swift") {
            // KeyboardShortcuts 1.15.0 菜单跟踪期间的 runloop 观察者会把事件队列整个取空再塞回。
            expectEqual(hk.contains("pauseWhileMenuTracking()"), true, "全局快捷键: registerAll 里接上菜单跟踪期暂停")
            expectEqual(hk.contains("NSMenu.didBeginTrackingNotification") && hk.contains("setPaused(true, for: .menuTracking)"), true,
                        "全局快捷键: 菜单开始跟踪时关掉 KeyboardShortcuts")
            expectEqual(hk.contains("NSMenu.didEndTrackingNotification") && hk.contains("setPaused(false, for: .menuTracking)")
                            && hk.contains("KeyboardShortcuts.isEnabled = pause.enabled"), true,
                        "全局快捷键: 菜单结束跟踪时撤掉这一个暂停原因,录制中照旧关着")
            // 灵动岛、悬浮歌词都没开时回声另外交给触控栏和菜单栏歌词(14 章决策 60)。漏了不报错,只表现成只用这两样的人按键没回声;
            // 菜单栏那条要是走了 present 就是为一条提示重建状态项,提示期间 refresh 不早退就会被下一拍换回歌词。
            // 灵动岛开着但此刻显示不了横幅(收起、关了「显示歌词」)也要交出去,否则只开灵动岛的人暂停时按键没有任何回声;
            // 先判开关再读控制器,灵动岛关着时引用 .shared 会把窗口建出来。
            expectEqual(sourceHas(hk, "let notchShowsHint = settings.notchOverlayEnabled && NotchLyricsWindowController.shared.showsTransientBanner"),
                        true, "全局快捷键: 灵动岛显示不了横幅时回声照样交出去,且先判开关再读控制器")
            let notchController = read("UI/NotchLyricsWindowController.swift") ?? ""
            expectEqual(sourceHas(notchController, "lastAppliedShouldShow == true && !isVanished && !isCollapsed && hasTrack"), true,
                        "全局快捷键: 灵动岛能显示横幅 = 在屏、没缩进刘海、没收起、有曲目(关着歌词行时卡片为横幅多长一截)")
            expectEqual(sourceHas(hk, "guard !notchShowsHint, !settings.classicOverlayEnabled else { return }\n"
                                    + "        TouchBarLyricsController.shared.flashHint(text, seconds: hintSeconds)\n"
                                    + "        MenuBarStatusItem.shared.flashHint(text, seconds: hintSeconds)"), true,
                        "全局快捷键: 灵动岛、悬浮歌词都没开时回声交给触控栏和菜单栏歌词")
            let touchBar = read("TouchBar/TouchBarLyricsController.swift") ?? ""
            expectEqual(sourceHas(touchBar, "guard enabled, bar.isVisible else { return }\n        hint = (text, PlaybackCoordinator.shared.lyricsTimelineMs())")
                            && touchBar.contains("lyricsView.apply(spec: TouchBarLyricsCell.hintSpec(hint.text, row), nowMs: nowMs)"), true,
                        "全局快捷键: 触控栏展开着时歌词那一格换成回声")
            let menuBar = read("MenuBar/MenuBarStatusItem.swift") ?? ""
            let menuHint = sourceBody("func flashHint(_ text: String, seconds: TimeInterval) {", in: menuBar)
            expectEqual(!menuHint.isEmpty && !menuHint.contains("present(")
                            && menuHint.contains("showFixedWidth(button, text: lineText, windowWidth: win, pacing: pacing, icon: icon)")
                            && menuBar.contains("guard !hoverControlsEngaged, !centerLyrics.hoverEngaged, !hintActive else { return }"), true,
                        "全局快捷键: 菜单栏回声按此刻的槽宽画、不重建状态项,提示期间 refresh 早退")
        }
        // 字号范围只有一份:设置页浮层和菜单栏面板两根滑杆都读它。
        for rel in ["UI/OverlayStyleSettingsRows.swift", "MenuBar/MenuBarPanelQuickSettings.swift"] {
            guard let src = read(rel) else { expectEqual(true, false, "字号范围: 读不到 \(rel)"); continue }
            expectEqual(src.contains("AppSettings.overlayFontSizeRange"), true, "字号范围: \(rel) 读共享常量")
            expectEqual(src.contains("14...36"), false, "字号范围: \(rel) 不许再写死 14...36")
        }
    }

    // ---- 悬浮歌词 / 歌词窗口的读音、译文各管各的(04 章决策 42)----
    //
    // 悬浮歌词读 overlayShow*,歌词窗口读 show*。哪一处接错了都是静默的:开关照样能拨,只是改了这一面、动的是另一面。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String {
            (try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
        }
        let overlay = read("UI/LyricsOverlayView.swift")
        expectEqual(overlay.contains("s.$overlayShowRomanization") && overlay.contains("s.$overlayShowTranslation")
                        && !overlay.contains("s.$showRomanization") && !overlay.contains("s.$showTranslation"), true,
                    "内容开关: 悬浮歌词视图订阅它自己那份读音 / 译文")
        expectEqual(read("UI/LineLayoutBudgets.swift").contains("s.$overlayShowTranslation, s.$overlayShowRomanization"), true,
                    "内容开关: 悬浮歌词的断句预算按它自己那份算行")
        let menu = read("UI/OverlayQuickSettingsMenu.swift")
        expectEqual(menu.contains("AppSettings.shared.overlayShowTranslation.toggle()")
                        && menu.contains("AppSettings.shared.overlayShowRomanization.toggle()")
                        && !menu.contains("AppSettings.shared.showTranslation")
                        && !menu.contains("AppSettings.shared.showRomanization"), true,
                    "内容开关: ⚙ 菜单改悬浮歌词那份,不连带歌词窗口")
        let window = read("UI/LyricsWindowView.swift")
        expectEqual(window.contains("s.$showRomanization") && window.contains("s.$showTranslation")
                        && !window.contains("overlayShowRomanization") && !window.contains("overlayShowTranslation"), true,
                    "内容开关: 歌词窗口读它自己那份")
        expectEqual(read("AppDelegate.swift").contains("settings.$overlayShowTranslation"), true,
                    "内容开关: 「简繁转换」露不露看悬浮歌词那份译文(只有悬浮歌词 ⚙ 菜单用这条判据)")
        let actions = read("Settings/LyrimuseActionRunner.swift")
        expectEqual(actions.contains("s.overlayShowTranslation = show") && actions.contains("s.showTranslation = show")
                        && actions.contains("s.overlayShowRomanization = show") && actions.contains("s.showRomanization = show"), true,
                    "内容开关: 全局快捷键 / 深链两份一起切")
        let model = read("Settings/AppSettings.swift")
        expectEqual(model.contains("if !defaults.bool(forKey: Keys.overlayContentTogglesMigrated) {")
                        && model.contains("defaults.set(true, forKey: Keys.overlayContentTogglesMigrated)"), true,
                    "内容开关: 悬浮歌词那份只在第一次从歌词窗口那份抄一次,之后不再继承")
        // 编辑台预览上的可点区域(04 章决策 43)。
        let stage = read("UI/OverlayEditorStage.swift")
        expectEqual(stage.contains("get: { popover == target && popoverAnchor == .toolbar }"), true,
                    "可点区域: 工具栏那份浮层只在锚点是工具栏时亮,同一个浮层不会两处同时弹")
        expectEqual(stage.contains("CardHotspot(kind: .mainLine, rect: rect, target: .type)")
                        && stage.contains("CardHotspot(kind: .content, rect: rect, target: .content)"), true,
                    "可点区域: 主行开「文字」,读音 / 译文 / 下一句开「内容」")
        expectEqual(overlay.contains("value.merge(nextValue()) { $0.union($1) }"), true,
                    "可点区域: 各行矩形的 reduce 是合并,别的分支报的空表冲不掉量到的")
        expectEqual(read("UI/LyricsOverlayWindowController.swift").contains("contentRowRectsSpace"), false,
                    "可点区域: 真窗口不量各行矩形")
    }

    // ---- 悬浮歌词换句时在后台出图(04 章决策 50)----
    //
    // 换行模式的几行长图交给出图队列画、画好整句一起换上。退回主线程画、或者出图任务强引用行视图,都不会报错。
    do {
        let ui = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        func read(_ name: String) -> String {
            (try? String(contentsOfFile: ui.appendingPathComponent(name).path, encoding: .utf8)) ?? ""
        }
        let wrap = read("WrappedKaraokeRows.swift")
        let row = read("OverlayScrollingLyricRow.swift")
        expectEqual(wrap.contains("Self.rasterQueue.async {")
                        && wrap.contains("batch.items.map { OverlayRowRaster.render($0.0, spec: $0.1) }"), true,
                    "后台出图: 换句时几行的长图在出图队列上画")
        expectEqual(wrap.contains("let owner = WeakRowsView(self)")
                        && wrap.contains("owner.view?.finishRender(generation: generation, images: result.images)"), true,
                    "后台出图: 出图任务只拿弱引用,画好回主线程按世代号装")
        expectEqual(wrap.contains("if rowViews.isEmpty {") && wrap.contains("$0.showsImages(of: $1.spec)"), true,
                    "后台出图: 第一次出现当场画,不换图的变化走快路径")
        expectEqual(row.contains("enum OverlayRowRaster {") && !row.contains("    private func drawText("), true,
                    "后台出图: 三张长图在不碰视图状态的 OverlayRowRaster 里画,行视图自己不再画")
        expectEqual(wrap.contains("guard latest.isCurrent(generation) else { return }"), true,
                    "后台出图: 排队期间又来了更新的一批时,过时的这批不画")
        expectEqual(sourceHas(wrap, "WrappedRowImageCache.images(for: t.spec, scale: g.scale) ?? {")
                        && sourceHas(wrap, "OverlayScrollingLyricRow.Spec.sameImageKey(a, b)"), true,
                    "后台出图: 第一次出现先找出图缓存,缓存按字和样式认、不看逐字时间戳")
        // 换句开销:排版连同长图一起记,上下交替时开唱的那一句直接用上一拍量好的墨迹出框(按位图量的那一步);
        // 折行几何按(规格, 宽度)记住,sizeThatFits 反复问不重排(04 章决策 111)。
        let cacheBody = sourceBody("enum WrappedRowImageCache {", in: wrap)
        expectEqual([sourceHas(wrap, "OverlayLyricScrollView.geometry(spec: $0.spec, scale: scale,\n ink: WrappedRowImageCache.ink(for: $0.spec, scale: scale))"),
                     sourceHas(cacheBody, "entries.last { $0.geometry.scale == scale && sameImageKey($0.spec, spec) }?.geometry.ink"),
                     sourceHas(row, "let ink = knownInk ?? OverlayRowRaster.inkOverflow(first, spec: spec)")
                        && sourceHas(row, "g.ink = ink"),
                     sourceHas(wrap, "WrappedRowImageCache.store(rendered, geometry: g, for: t.spec)"),
                     sourceHas(wrap, "WrappedRowImageCache.store(rowImages, geometry: geometry, for: target.spec)"),
                     sourceHas(wrap, "let geo = nsView.geometry(spec: spec, width:"),
                     sourceHas(wrap, "if geometryMemoSpec != spec || geometryMemo.count >= 8 {"),
                     wrap.contains("WrappedKaraokeRowsView.Geometry(spec: spec")],
                    [true, true, true, true, true, true, true, false],
                    "换句开销: 换行逐字行的墨迹出框随长图缓存,折行几何按规格和宽度记住")
        // 上下交替时开唱的那一句命中长图缓存,靠的是下一句那一格跟开唱后同一个规格构造、只多停表一项(停表不进键);
        // 调试深链开着时每排一句记一行命中与否、没命中差在哪几项(04 章决策 111)。
        let nextSpecBody = sourceBody("private func alternateNextSpec(_ next: String, words: [SyncedLyricWord])",
                                      in: read("LyricsOverlayView.swift"))
        expectEqual([sourceHas(nextSpecBody, "var spec = wrappedKaraokeSpec(lineKey: next, words: words, groups: upcomingWordGroups, rowAlignment: nextLineRowAlignment)\n spec.paused = true\n return spec"),
                     sourceHas(wrap, "if DebugDeepLinks.isEnabled { WrappedRowImageCache.logLookup(targets.map(\\.spec), scale: scale, fresh: rowViews.isEmpty) }"),
                     sourceHas(sourceBody("static func logLookup(", in: wrap), "if images(for: spec, scale: scale) != nil { return \"hit[\\(text)]\" }")],
                    [true, true, true], "换句开销: 上下交替的下一句跟开唱后同一个规格,只差停表;调试时记长图缓存命中")
        let overlayView = read("LyricsOverlayView.swift")
        // 关掉 / 自动收起的悬浮歌词换句时不重求 body:窄订阅代理换句才变的那几项走闸,窗口上屏之前开闸、收走之后关闸(05 章决策 157)。
        let overlayFeedView = read("LyricsOverlayView.swift")
        let overlayController = read("LyricsOverlayWindowController.swift")
        let gatedOverlayFields = ["currentLine", "lineIndex", "nextLineText", "nextLineSide", "nextLineRomanization",
                                  "nextLineTranslation", "currentLineWindow", "nextLineWordGroups", "nextLineWords",
                                  "currentLineFillSettled", "rawGapWindow", "inMarkedInterlude"]
        expectEqual(gatedOverlayFields.filter { !overlayFeedView.contains("gated(by: live, assign: \\.\($0), on: self)") }, [],
                    "换句停发: 悬浮歌词换句才变的几项都走闸")
        expectEqual(gatedOverlayFields.filter { overlayFeedView.contains("self?.\($0) = $0") }, [],
                    "换句停发: 悬浮歌词换句才变的几项没有绕过闸的直写")
        expectEqual([sourceHas(overlayFeedView, ".onAppear { playback.follow(overlayController.feedGate) }"),
                     sourceHas(overlayController, "var feedGate: SurfaceFeedGate? { surfaceFeed }"),
                     sourceHas(overlayController, "if shouldShow {\n surfaceFeed.set(true)\n window?.orderFront(nil)\n } else {\n window?.orderOut(nil)\n surfaceFeed.set(false)")],
                    [true, true, true], "换句停发: 悬浮歌词真窗口接闸,上屏之前开、收走之后关")
        expectEqual(sourceHas(overlayView, "if animatesLineChange, let words = playback.nextLineWords")
                        && sourceHas(overlayView, "prewarmOnly: true)")
                        && sourceHas(overlayView, ".background { nextMainPrewarm }"), true,
                    "换句动画: 下一句按主句的样式在后台预先出图,换句那一刻不在主线程当场画")
        expectEqual(sourceHas(wrap, "let trailing = row.indices.last.map { geo.trailingSpaceWidths[$0] } ?? 0"), true,
                    "换行模式: 对齐不算行尾空格,居中不左偏、靠右贴边")
    }

    // ---- 日文汉字修回的接线----
    //
    // `JapaneseKanjiRepair` 的规则有 selftest 钉着(romanization 组),这里守的是它**接在哪**:正文和
    // 逐字数据都要过它、译文不能过(译文是中文,过了会被"修"成繁体)、整首判定要用正文。三条里任何一条
    // 漏了都是静默的——日文歌照常显示,只是该修的字没修 / 不该动的译文动了。
    do {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        let path = sources.appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift").path
        if let text = try? String(contentsOfFile: path, encoding: .utf8) {
            expectEqual(text.contains("lyrics: variant.converted(JapaneseKanjiRepair.repair(text, japaneseSong: japaneseSong))"), true,
                        "日文修回接线: 正文要先过 JapaneseKanjiRepair 再过简繁转换")
            expectEqual(text.contains("lyricsYRC: variant.converted(JapaneseKanjiRepair.repair(rawYRC, japaneseSong: japaneseSong))"), true,
                        "日文修回接线: 逐字数据也要过 JapaneseKanjiRepair")
            expectEqual(text.contains("lyricsTr: variant.converted(HanCompatibility.normalized(shownTr))"), true,
                        "日文修回接线: 译文是中文,不许过 JapaneseKanjiRepair")
            expectEqual(text.contains("Romanizer.looksJapaneseSong(text.isEmpty ? rawYRC : text)"), true,
                        "日文修回接线: 整首判定按正文(正文为空才看逐字串)")
        } else {
            expectEqual(true, false, "日文修回接线: 读不到 LyrimuseCore/Local/LocalPlaybackSource.swift(路径挪了?)")
        }
    }

    // ---- 引导页的装饰动画不走 SwiftUI repeatForever ----
    //
    // `repeatForever` 是主线程逐帧推进的,窗口被挡住、最小化也照跑(显示方式页四张示意图实测屏幕外的窗口里
    // 仍占约 1.3% CPU);来回动的示意交给 Core Animation(`LayerLoop`),它自己按窗口可见性停。见 14 章决策 109。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        var offenders: [String] = []
        for rel in ["OnboardingView.swift", "UI/OnboardingIntroView.swift"] {
            guard let text = try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8) else {
                expectEqual(true, false, "引导页动画: 读不到 \(rel)(路径挪了?)")
                continue
            }
            for (index, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if !line.hasPrefix("//"), line.contains(".repeatForever(") { offenders.append("\(rel):\(index + 1)") }
            }
            if rel == "OnboardingView.swift" {
                expectEqual(text.contains("LayerLoop(motion:"), true, "引导页动画: 显示方式示意图的往复走 LayerLoop")
            }
        }
        expectEqual(offenders, [], "引导页动画: 别用 SwiftUI .repeatForever 做常驻循环,改 LayerLoop(Core Animation)")
    }

    // ---- 引导页与设置页的"同一件事只有一份实现"----
    //
    // 这一轮做了三件事:引导页播放器从单选改多选、加一格 YouTube Music、后面新增「配对浏览器」
    // 一步。三件事都天然诱使人在引导页**照抄**一份设置页已有的逻辑,而那三份逻辑里都带着
    // 实测结论:①"选中集合不能清空"(清空会让引擎读到非法状态);②`trustAndPair` 的
    // 四步顺序(配对先写、信任后跑、引擎族先落盘、气泡让出一拍);③"信任是候选的来源不是前提"。
    // 抄一份就等于给这些约束开了第二个漂移点。
    //
    // 同上几条守卫:纯文本扫描,只链 LyrimuseCore 的 selftest 拿不到 App target 的类型。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String? {
            try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8)
        }

        // ① 播放器多选:引导页和设置页都必须走 `features.togglePlayer`,不准自己 insert/remove。
        //    裸写 `features.players = [player]`(改多选之前引导页就是这么写的)会绕开非空不变量。
        for rel in ["OnboardingView.swift", "SettingsView.swift"] {
            guard let text = read(rel) else {
                expectEqual(true, false, "引导页一份实现: 读不到 \(rel)(路径挪了?)")
                continue
            }
            let offenders = text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("//") && !$0.hasPrefix("///") }
                .filter { $0.contains("features.players.insert") || $0.contains("features.players.remove")
                            || $0.contains("features.players = [") }
            expectEqual(offenders, [],
                        "引导页一份实现: \(rel) 里直接改 features.players —— 会绕开「选中集合不能清空」那条不变量,改用 features.togglePlayer")
        }

        // ② 配对浏览器:引导页必须调 `BrowserPairing.trustAndPair`,不准自己拼那四步。
        if let onboarding = read("OnboardingView.swift") {
            expectEqual(onboarding.contains("BrowserPairing.trustAndPair("), true,
                        "引导页一份实现: 「配对浏览器」那一步要走 BrowserPairing.trustAndPair(那个函数体里的顺序是实测结论)")
            // 引导页不该自己碰 browserPlatformPairs —— 那是 BrowserPairing 的地盘。
            //
            // 必须**过滤注释行**。整份 `contains` 会被自己打红:引导页的注释里
            // 两处提到这个符号名(讲"探针按它跑""真正落盘的是它"),而那正是应该写在注释里的
            // 说明。这个文件里另外几条源码扫描守卫本来就都跳 `//`/`///`,这条漏了。
            let offenders = onboarding.split(separator: "\n", omittingEmptySubsequences: false)
                .enumerated()
                .filter { _, raw in
                    let line = String(raw).trimmingCharacters(in: .whitespaces)
                    return !line.hasPrefix("//") && !line.hasPrefix("///")
                        && line.contains("browserPlatformPairs")
                }
                .map { "OnboardingView.swift:\($0.offset + 1)" }
            expectEqual(offenders, [],
                        "引导页一份实现: 引导页不该直接写 browserPlatformPairs,走 BrowserPairing 的 pair/unpair")
        } else {
            expectEqual(true, false, "引导页一份实现: 读不到 OnboardingView.swift(路径挪了?)")
        }

        // ③ 配对逻辑本体只有一份:`BrowserPairing.swift` 里。设置页那几个同名方法只准转发。
        if let settings = read("SettingsView.swift") {
            // 「歌词窗口」设置段同另外三段:预览上面一排工具栏(浮层 + 重置)、预览下面一张卡(打开窗口)、
            // 默认折叠的全部设置抽屉,外观行只有一份、两处共用(07 章决策 44、45)。
            expectEqual(sourceHas(settings, "lyricsWindowToolbar\n            LyricsWindowPreviewStage("), true,
                        "歌词窗口设置: 工具栏在预览上面")
            expectEqual(sourceHas(settings, "LyricsWindowPreviewStage(highlightsHeader: lyricsWindowPopover == .info) {\n                lyricsWindowPopoverContent(.info)\n            }"), true,
                        "歌词窗口设置: 预览里顶部信息那块点开的浮层跟工具栏「顶部信息」是同一份")
            if let stage = read("UI/LyricsWindowPreviewStage.swift"), let view = read("UI/LyricsWindowView.swift") {
                expectEqual(stage.contains("StrokeStyle(lineWidth: 1, dash: [4, 3])"), true,
                            "歌词窗口预览: 顶部信息可点区域悬停是虚线框(跟灵动岛编辑台同一套)")
                expectEqual(stage.contains(".popover(isPresented: $headerPopoverShown, arrowEdge: .bottom) { headerPopover() }"), true,
                            "歌词窗口预览: 点顶部信息弹出浮层")
                expectEqual(sourceHas(stage, "preview(scale: Self.miniScale)\n                    if let headerRect {"), true,
                            "歌词窗口预览: 可点区域叠在预览外面(预览本体仍整块 allowsHitTesting(false))")
                expectEqual(sourceHas(sourceBody("private var fullSizer: some View {", in: stage),
                                      ".aspectRatio(Self.contentSize, contentMode: .fit)\n            .frame(maxWidth: Self.previewWidth)")
                                && sourceHas(sourceBody("private var fullStage: some View {", in: stage), "fullSizer\n.overlay("), true,
                            "歌词窗口预览: 完整尺寸跟着列宽缩放、不钉死宽度(07 章决策 189)")
                // 两档共用一块舞台,高度不跟档位变:切档时下面的切换控件和卡片不挪(07 章决策 206)。
                expectEqual(sourceHas(sourceBody("private var stage: some View {", in: stage),
                                      "ZStack(alignment: .bottom) {\nfullSizer\nColor.clear.frame(width: 0, height: LyricsWindowMiniMetrics.size.height)\nif mini {"), true,
                            "歌词窗口预览: 舞台两档同高(完整那张的高、至少迷你窗的高),迷你贴底")
                if let design = read("Settings/SettingsDesignSystem.swift") {
                    let pill = sourceBody("struct SettingsPillSegmentedControl<T: Hashable>: View {", in: design)
                    expectEqual(!pill.isEmpty && !pill.contains("value: selection)")
                                    && sourceHas(pill, "Capsule().fill(dimmed ? Color.secondary.opacity(0.55) : Color.accentColor)\n.animation(fade) { $0.opacity(isSelected ? 1 : 0) }"), true,
                                "胶囊分段: 换档动画只套在选中底透明度和字色上,不整排挂 .animation(value:)(07 章决策 206)")
                } else {
                    expectEqual(true, false, "胶囊分段: 读不到 Settings/SettingsDesignSystem.swift(路径挪了?)")
                }
                expectEqual(sourceHas(sourceBody("private var sectionPicker: some View {", in: settings), "SettingsPageTabPicker("), true,
                            "设置页头 tab: 放不下时换紧凑档 / 下拉,不把分栏撑出窗口(07 章决策 189)")
                // 设置页里自己定宽的几块在内容列窄于它时会把整个分栏撑出窗口(14 章决策 154)。
                expectEqual(sourceHas(sourceBody("private struct HotkeyGrid: View {", in: settings), "ViewThatFits(in: .horizontal) {\n            grid(columns: 2)\n            grid(columns: 1)")
                                && sourceHas(sourceBody("private struct HotkeyCell<Recorder: View>: View {", in: settings),
                                             ".frame(minWidth: 104, idealWidth: 104, maxWidth: .infinity, alignment: .leading)"), true,
                            "快捷键格子: 两列放不下改一列,判据靠名字列理想宽度 = 下限(14 章决策 154)")
                if let heatmap = read("ListeningHeatmapView.swift"), let lastfm = read("LastfmStatsSection.swift") {
                    expectEqual(heatmap.contains(".frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)\n        .padding(.horizontal, Self.horizontalPadding)"), true,
                                "热力图: 量宽度那层下限写 0,不然格子比卡身宽时量到的是撑开的宽度(14 章决策 154)")
                    expectEqual(sourceHas(lastfm, "ViewThatFits(in: .horizontal) {\n                        chartFilters(kindStyle: .tabs)\n                        chartFilters(kindStyle: .compactTabs)\n                        chartFilters(kindStyle: .menu)"), true,
                                "榜单卡头: 筛选控件放不下逐档换窄(14 章决策 154)")
                }
                expectEqual(view.components(separatedBy: "anchorPreference(key: LyricsWindowPreviewHeaderAnchorKey.self").count - 1, 2,
                            "歌词窗口预览: 迷你顶部信息两种形态(有文字 / 只有封面)都报出范围")
                // 迷你窗的停播页(07 章决策 64、67):跟完整布局同一个判据、同一层柔光底,停播时不出控制条。
                expectEqual(sourceHas(view, "if isIdle {\n                    miniIdleView"), true,
                            "迷你停播页: 停播时整块换成停播页,不摆顶部信息 / 歌词 / 进度条")
                expectEqual(sourceHas(view, "IdleStandbyBackground(wide: false)\n                        .opacity(isIdle ? 1 : 0)"), true,
                            "迷你停播页: 背景叠完整布局那层中心柔光,透明度交叉淡入")
                expectEqual(sourceHas(view, "if isIdle { miniIdleView } else { MiniWindowScaffold(") && sourceHas(view, "} deck: { if !previewMode { miniDeck"), true,
                            "迷你停播页: 停播时悬停控制条不出来")
                expectEqual(view.contains("return MiniIdleStandby("), true,
                            "迷你停播页: 版式在 MiniIdleStandby(上次那首 + 一句歌词)")
                // 拖窗口边角期间关掉行模糊(07 章决策 71):模糊是这扇窗拖动时渲染服务的大头,
                // 漏进比较函数的话,拖动开始 / 结束时行不重画,模糊关不掉也回不来。
                expectEqual(view.contains("suspendsBlur: windowController.isLiveResizing,"), true,
                            "歌词窗口拖动: 行模糊跟着 isLiveResizing 暂停")
                expectEqual(view.contains("blur: (reduceMotion || isHovered || suspendsBlur) ? 0 : lineBlur,"), true,
                            "歌词窗口拖动: 暂停时模糊为 0")
                expectEqual(view.contains("&& a.suspendsBlur == b.suspendsBlur"), true,
                            "歌词窗口拖动: 行的 Equatable 比较带上 suspendsBlur")
                // 歌词窗口跨重启接着上次:开着没有、是不是迷你(07 章决策 72)。
                expectEqual(view.contains("if !AppExit.isTerminating, !handoff { LyricsWindowSession.forgetOpen() }"), true,
                            "歌词窗口重开: 退出 App 途中、两扇窗交接时的关窗都不清「开着」标记")
                expectEqual(sourceHas(view, "if !isMiniPanel, UserDefaults.standard.bool(forKey: LyricsWindowSession.miniModeKey) {\n            DispatchQueue.main.async { [weak self] in self?.toggleMini() }"), true,
                            "歌词窗口重开: 首次 attach 按上次状态进迷你")
                // 「设置 › 打开」按预览的形态开窗(07 章决策 77)。
                expectEqual(sourceHas(view, "if !isMiniPanel, let requested = LyricsWindowSession.takeFormRequest() {\n            UserDefaults.standard.set(requested, forKey: LyricsWindowSession.miniModeKey)\n        }\n        // 场景窗在迷你形态下开出来(打开入口已经分流到面板,剩下系统恢复窗口这类路):上屏之后交接给面板。\n        if !isMiniPanel, UserDefaults.standard.bool(forKey: LyricsWindowSession.miniModeKey) {\n            DispatchQueue.main.async { [weak self] in self?.toggleMini() }"), true,
                            "开窗形态: 首次 attach 先取「设置 › 打开」的请求,再按迷你那个键进不进迷你")
                expectEqual(view.contains("guard let window, window.isVisible, let requested = LyricsWindowSession.takeFormRequest() else { return }"), true,
                            "开窗形态: 窗口上屏了才取请求(关着时取走了就切不过去)")
                expectEqual(view.contains("if LyricsWindowSession.hasPendingFormRequest { self?.applyFormRequest() }"), true,
                            "开窗形态: 关了再开同一扇窗时,上屏那一下补上请求的形态")
                expectEqual(view.contains("forName: LyricsWindowSession.formRequestNotification, object: nil, queue: .main"), true,
                            "开窗形态: 窗口已经开着时收通知当场切")
                // attach 会被 updateNSView 反复调用:「开着」只在真的在屏上、而且值不一样时才写。
                expectEqual(view.contains("guard window.isVisible else { return }\n        LyricsWindowSession.markOpen()")
                            && view.contains("guard LyricsWindowOpenRecord.markOpen(.standard, invisibly: invisibly) else { return }"), true,
                            "歌词窗口重开: 记「开着」只在窗口在屏上、且原来不是 true 时写")
                expectEqual(sourceHas(view, "            UserDefaults.standard.set(true, forKey: LyricsWindowSession.openKey)\n            return\n"), false,
                            "歌词窗口重开: 同一扇窗再次 attach 时别无条件写「开着」(关窗后保活的视图树一刷新就会写回去)")
                if let settingsView = read("SettingsView.swift") {
                    expectEqual(sourceHas(settingsView, "if !LyricsWindowSession.requestForm(mini: lyricsWindowPreviewShowsMini) { AppActions.shared.openLyricsWindow?() }"), true,
                                "开窗形态: 「打开」先按预览的形态发请求,开着的窗口没当场接走才开窗")
                }
                if let restore = view.range(of: "restorePersistedFrame(window)\n"),
                   let enterMini = view.range(of: "DispatchQueue.main.async { [weak self] in self?.toggleMini() }") {
                    expectEqual(restore.lowerBound < enterMini.lowerBound, true,
                                "歌词窗口重开: 先恢复完整 frame 再进迷你(退出迷你要回到那份 frame)")
                }
                if let actions = read("MenuBar/MenuBarSceneActions.swift") {
                    expectEqual(actions.contains("if plan.reopensLyricsWindow {"), true,
                                "歌词窗口重开: 启动时上次开着就再开,引导没走完、静默启动时不开(LaunchWindowPlan)")
                    // 启动重开不激活 App(07 章决策 123):先标记再直接开窗,手动打开的入口照旧先激活。
                    expectEqual(sourceHas(actions, "LyricsMiniPanelHost.show(atLaunch: true)\n                        } else {\n                            LyricsWindowSession.markRestoringAtLaunch()\n                            openWindowAction(id: \"lyrics-window\")"), true,
                                "歌词窗口重开: 启动时先置标记、再直接开窗")
                    expectEqual(sourceHas(actions, "LyricsWindowSession.shouldReopenAtLaunch {\n                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {\n                        AppActions.shared.openLyricsWindow?()"), false,
                                "歌词窗口重开: 启动时不走先激活 App 的 openLyricsWindow")
                    expectEqual(sourceHas(actions, "AppActions.shared.openLyricsWindow = {\n                    LyricsWindowSession.open {\n                        WindowActivation.openScene(\"lyrics-window\") { openWindowAction(id: \"lyrics-window\") }"), true,
                                "歌词窗口: 菜单、快捷键这些手动打开的入口照旧先激活 App")
                }
                expectEqual(view.contains("if LyricsWindowSession.takeRestoringAtLaunch() { window.orderFrontRegardless() }"), true,
                            "歌词窗口重开: 启动重开那一次在首次 attach 里摆到最前、不激活")
                expectEqual(sourceHas(view, "defer { restoringAtLaunch = false }\n        return restoringAtLaunch"), true,
                            "歌词窗口重开: 启动重开的标记取一次就清掉")
                if let exit = read("AppExit.swift") {
                    expectEqual(sourceHas(exit, "isTerminating = true\n        let reason = pendingReason"), true,
                                "歌词窗口重开: 进退出流程第一件事就置 isTerminating")
                }
                if let portability = read("Settings/ConfigPortability.swift") {
                    expectEqual(portability.contains("\"np:lyricsWindowOpen\",") && portability.contains("\"np:lyricsWindowMiniMode\",")
                                && portability.contains("LyricsWindowOpenRecord.invisibleOpenKey,"), true,
                                "歌词窗口重开: 会话状态键(含隐身开窗标记)不进配置备份")
                }
                if let mini = read("UI/MiniIdleStandby.swift") {
                    expectEqual(mini.contains("在 %@ 播放任意歌曲"), false,
                                "迷你停播页: 不用一句话点名某家播放器(用户往往勾了好几家)")
                    expectEqual(mini.contains("LyricQuotePicker.phrases("), true,
                                "迷你停播页: 挑句子跟完整停播页同一个 LyricQuotePicker")
                    expectEqual(mini.components(separatedBy: "ViewThatFits(in: .vertical)").count - 1, 3,
                                "迷你停播页: 三种数据情形都按窗口高度逐档退化")
                } else {
                    expectEqual(true, false, "迷你停播页: 读不到 MiniIdleStandby.swift")
                }
            } else {
                expectEqual(true, false, "歌词窗口预览: 读不到 LyricsWindowPreviewStage.swift / LyricsWindowView.swift")
            }
            expectEqual(settings.contains("LyricsWindowAllSettingsDrawer(groupNames: lyricsWindowDrawerGroupNames) {"), true,
                        "歌词窗口设置: 全量配置收进「全部设置」抽屉")
            expectEqual(settings.contains("Button(lyricsWindowOpen ? L10n.t(\"显示\") : L10n.t(\"打开\")) {")
                        && sourceHas(settings, "if !LyricsWindowSession.requestForm(mini: lyricsWindowPreviewShowsMini) { AppActions.shared.openLyricsWindow?() }"), true,
                        "歌词窗口设置: 预览下面那张卡里有打开窗口的按钮,走 AppActions 那个统一入口(先按预览的形态发请求)")
            expectEqual(settings.contains("private var lyricsWindowResetForm: StyleResetForm { lyricsWindowPreviewShowsMini ? .lyricsWindowMini : .lyricsWindow }"), true,
                        "歌词窗口设置: 工具栏「重置 ▾」只恢复当前预览的那个尺寸")
            // 作用范围那句:工具栏那颗和抽屉那一行同一份,点名迷你 / 完整,别回到「当前预览的尺寸」
            // (读起来像"把窗口大小恢复默认")。
            expectEqual(settings.contains("EditorToolbarResetMenu(form: lyricsWindowResetForm, scope: lyricsWindowResetScope)")
                        && settings.contains("subtitle: lyricsWindowResetScope"), true,
                        "歌词窗口设置: 「重置」的作用范围工具栏和抽屉共用 lyricsWindowResetScope")
            expectEqual(settings.contains("只恢复当前预览的尺寸"), false,
                        "歌词窗口设置: 作用范围别写成「只恢复当前预览的尺寸」")
            expectEqual(settings.contains("private func lyricsWindowAppearanceCard("), false,
                        "歌词窗口设置: 外观行只有 lyricsWindowAppearanceRowsImpl 一份,别再长回整张卡")
        }
        if let settings = read("SettingsView.swift") {
            for forwarded in ["BrowserPairing.trustAndPair(", "BrowserPairing.pair(",
                              "BrowserPairing.unpair(", "BrowserPairing.addableBrowsers(",
                              "BrowserPairing.rememberManualBrowser(",
                              "BrowserPairing.chooseFromApplications(",
                              "BrowserPairing.forgetManualBrowserIfUnpaired("] {
                expectEqual(settings.contains(forwarded), true,
                            "引导页一份实现: SettingsView 里 \(forwarded) 这条转发不见了(逻辑被抄回去了?)")
            }
        } else {
            expectEqual(true, false, "引导页一份实现: 读不到 SettingsView.swift(路径挪了?)")
        }

        // ④ **平台 → 图标那张查表**只允许一份(从 SettingsView 的 private 类型里
        //    搬出来的原因就是引导页够不着)。
        //
        // 判据容易写错,记下来:别断言"`YouTubeMusicIcon`/`SpotifyIcon`
        // 这两个资源名只该出现在 WebPlatformIcon.swift 里" —— 那个**前提本身就是错的**,
        // 不是漏改:`FeatureSettingsStore.swift` 里 `case .spotify: return "SpotifyIcon"` 是真
        // 代码且完全合理(Spotify **桌面版**那张播放器卡复用同一张 PNG,`AppIconResolver` 的
        // 注释写着"不用再拷一份")。真正该守的不是"资源名只出现一次",而是"把 platformID 翻成
        // 图标的那张表只有一处",所以改成扫 `case "youtubeMusic"` 这个映射形态。
        // 返回文案的那种 case 行(带 `L10n.t(`)不算:平台 → 悬停介绍(`PlayerChoiceCard.about(webPlatform:)`)是另一张表。
        var platformTables: [String] = []
        if let walker = FileManager.default.enumerator(atPath: appSources.path) {
            for case let rel as String in walker where rel.hasSuffix(".swift") {
                guard let text = read(rel), sourceBytes(text, contain: "case \"youtubeMusic\"") else { continue }
                let hit = text.split(separator: "\n", omittingEmptySubsequences: false).contains { raw in
                    let line = String(raw).trimmingCharacters(in: .whitespaces)
                    return !line.hasPrefix("//") && !line.hasPrefix("///")
                        && line.contains("case \"youtubeMusic\"") && !line.contains("L10n.t(")
                }
                if hit { platformTables.append(rel) }
            }
        }
        expectEqual(platformTables.sorted(), ["Settings/WebPlatformIcon.swift"],
                    "引导页一份实现: platformID → 图标那张查表只该有一份(在 WebPlatformIcon.swift)")

        // 同一份 id 的另一张表:网页版平台格的悬停介绍。按 id 分 case,漏了不会编译报错、只是悬停不弹,所以每个支持的
        // 平台都要有一句;设置页那格要挂上(只挂图标和名字那块,头像的详情气泡开着时不弹)。
        if let card = read("Settings/PlayerChoiceCard.swift"), let settings = read("SettingsView.swift") {
            for platform in BrowserPositionProbe.supportedPlatforms {
                expectEqual(card.contains("case \"\(platform.id)\": return L10n.t(\""), true,
                            "网页版悬停介绍: \(platform.id) 少了一句(PlayerChoiceCard.about(webPlatform:))")
            }
            expectEqual(settings.contains("let about = PlayerChoiceCard.about(webPlatform: platform.id)")
                        && settings.contains(".hoverNote(expandedBrowserPlatformID == platform.id ? nil : about)"), true,
                        "网页版悬停介绍: 设置页的平台格(browserPlatformCard)没挂上介绍")
        } else {
            expectEqual(true, false, "网页版悬停介绍: 读不到 PlayerChoiceCard.swift / SettingsView.swift(路径挪了?)")
        }

        // 「歌词来源」每一格悬停说一句它是什么(`LyricsSource.about`,switch 不写 default、漏了编译不过);这里守的是那一格真挂上了,
        // 而且用的是自绘气泡、不是只在前台才弹的系统 `.help`。
        if let store = read("Settings/FeatureSettingsStore.swift"), let settings = read("SettingsView.swift") {
            expectEqual(sourceBytes(store, contain: "public var about: String {\n        switch self {"), true,
                        "歌词来源悬停介绍: LyricsSource.about 不见了")
            expectEqual(settings.contains("note: source.about, color: source.color")
                        && settings.contains("        .hoverNote(note)\n        .onHover { hoveredSource = $0 ? id"), true,
                        "歌词来源悬停介绍: 设置页那一格(sourceCheckbox)没挂上介绍")
            expectEqual(settings.contains(".help(sourceHelpText(id))"), false,
                        "歌词来源悬停介绍: 别再挂系统 .help,两种都弹时会出两个")
        } else {
            expectEqual(true, false, "歌词来源悬停介绍: 读不到 FeatureSettingsStore.swift / SettingsView.swift(路径挪了?)")
        }

        // lyrics_sources / lyrics_source_order 里这个版本不认识的源名(更新的版本加的)读的时候记下、写回时带上:丢掉的话装回旧版写一次盘,
        // 那个源就从勾选里没了,新版的迁移标记又已经写过、不会再补勾。
        if let store = read("Settings/FeatureSettingsStore.swift") {
            expectEqual(sourceHas(store, "lyricsSources: (lyricsSources.map(\\.rawValue) + unknownLyricsSources).sorted(),")
                        && sourceHas(store, "lyricsSourceOrder: lyricsPriorityOrder.map(\\.rawValue) + unknownLyricsOrder,"), true,
                        "未知源名保留: 写回 lyrics_sources / lyrics_source_order 时没带上不认识的源名")
            expectEqual(sourceHas(store, "unknownLyricsSources = Self.unknownNames(storedSources) { LyricsSource(rawValue: $0) != nil }")
                        && sourceHas(store, "unknownLyricsOrder = Self.unknownNames(storedOrder) { LyricsPriorityEntry(rawValue: $0) != nil }"), true,
                        "未知源名保留: 读设置时没记下不认识的源名")
        } else {
            expectEqual(true, false, "未知源名保留: 读不到 FeatureSettingsStore.swift(路径挪了?)")
        }

        // 悬停说明不能只信 onHover(App 不在前台时「离开」会丢):到点核对指针还在锚点里、弹出后轮询,
        // 量位置的 NSView 不接点击(垫在按钮背后)。
        if let help = read("HelpButton.swift") {
            expectEqual(help.contains("guard !inside || anchor.containsMouse else { return }")
                        && help.contains("if !anchor.containsMouse {")
                        && help.contains(".background(HoverAnchorView(anchor: anchor))"), true,
                        "悬停说明: HoverNote 要按锚点位置核对指针(到点一次、弹出后轮询)")
            expectEqual(help.contains("override func hitTest(_ point: NSPoint) -> NSView? { nil }"), true,
                        "悬停说明: 量位置的 NSView 不能接点击")
        } else {
            expectEqual(true, false, "悬停说明: 读不到 HelpButton.swift(路径挪了?)")
        }

        // ⑤ **引导页只允许"一次点击取消一个配对",不准批量删**(真出过事)。
        //
        // `toggleYouTubeMusic` 一旦在取消勾选时 `for bundleID in pairedBrowsers { unpair }`
        // —— 一个播放器网格里的格子,顺手把设置页里配好的一整份浏览器配对删空,没有二次确认、
        // 没有撤销。实测把用户 youtubeMusic 的四个配对删到 `{}`(配对值靠会话记录恢复)。
        // 这条闸钉住:整个引导页 `BrowserPairing.unpair(` 只允许出现**一次**(每张卡自己那次)。
        if let onboarding = read("OnboardingView.swift") {
            let unpairCalls = onboarding.split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("//") && !$0.hasPrefix("///") }
                .filter { $0.contains("BrowserPairing.unpair(") }
                .count
            expectEqual(unpairCalls, 1,
                        "引导页只删一个: BrowserPairing.unpair( 在引导页只该有一处调用(每张卡自己那次);批量删配对属于设置页那种能逐个确认的粒度")

            // ⑥ 浏览器候选必须**一份稳定列表**渲染,不准再按"已配对/未配对"分两组 —— 分组时
            //    点一下会让那张卡从一组跳到另一组、在网格里换位置(「点了以后图标会
            //    切换位置」),而"位置变了 + 边框变了"混在一起读不出"我刚取消了它"。
            expectEqual(onboarding.contains("BrowserPairing.candidateBrowsers("), true,
                        "引导页不换位: 浏览器网格要铺 candidateBrowsers(一份稳定列表),不按已配对/未配对分两组")
            let splitGroups = onboarding.split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("//") && !$0.hasPrefix("///") }
                .filter { $0.contains("BrowserPairing.addableBrowsers(")
                            || $0.contains("BrowserPairing.pairedBrowsers(") }
            expectEqual(splitGroups, [],
                        "引导页不换位: 引导页不该用 addableBrowsers/pairedBrowsers 分组渲染(那是「点一下换位置」的来源),用 candidateBrowsers + 每张卡现读 isPaired")
        } else {
            expectEqual(true, false, "引导页不换位: 读不到 OnboardingView.swift(路径挪了?)")
        }

        // ⑦ **不准再写 `steps[step]`** —— 那是一处真的会崩的越界(修)。
        //
        // 原来的论证是"能让 steps 变短的控件全都在 index 1,所以安全",而它默认"引导页是
        // 唯一宿主":`features.players` 是 @Published,设置窗口能同时开着改它,引导页自己的
        // `.lastfm` 那一步还有个按钮专门去打开设置窗。走到最后一步再去设置里取消勾选
        // Apple Music,`steps` 少一项 → `steps[count]` 数组越界。守卫是 `currentStep`
        // (夹住下标)+ `.onChange(of: steps)`(把存储值本身按步骤身份挪进新序列)那一对。
        if let onboarding = read("OnboardingView.swift") {
            let rawIndexing = onboarding.split(separator: "\n", omittingEmptySubsequences: false)
                .enumerated()
                .filter { _, raw in
                    let line = String(raw).trimmingCharacters(in: .whitespaces)
                    return !line.hasPrefix("//") && !line.hasPrefix("///")
                        && line.contains("steps[step]")
                }
                .map { "OnboardingView.swift:\($0.offset + 1)" }
            expectEqual(rawIndexing, [],
                        "引导页不越界: 不准直接写 steps[step](设置窗口能同时改 features.players 让 steps 变短),用 currentStep")
            expectEqual(onboarding.contains("private var currentStep: Step"), true,
                        "引导页不越界: currentStep 这个夹住下标的访问器不见了")
            expectEqual(onboarding.contains(".onChange(of: steps) { old, new in")
                            && onboarding.contains("OnboardingFlow.remapped(.init(step: step, furthest: furthestStep), from: old, to: new)"), true,
                        "引导页不越界: 少了把 step 存储值按步骤身份挪进新序列的 onChange(of: steps)")

            // ⑧ 自动化权限那一步/那张卡:判据、状态、请求三样都必须走**同一个**共享实现。
            //    判据是 `Set<PlaybackPlayer>.playersNeedingAutomation`(行为断言在 players 组),
            //    它同时认具体播放器和 `.auto` —— `adaptedSnapshot` 的分派只看在播的是谁、完全
            //    不看 features.players,而 players 的默认值恰恰是 [.auto],漏掉它等于让"保持
            //    默认"的人永远不被问这份权限。原来只钉了引导页这一处,结果**设置页那张卡漏了
            //    .auto 一直没人发现**:引导里问过的权限,回设置里找不到入口。
            //    状态/请求收在 `PlayerAutomationPermissions`:需要权限的播放器不止一个,每家一套
            //    "请求中 / 超时 / 已确定"状态机分散在两个界面里必然漂。
            expectEqual(onboarding.contains("automation.visiblePlayers(for: features.players)"), true,
                        "引导页权限判据: 必须走共享模型的 visiblePlayers,别再自己写一份")
            // 选中即请求:两处的播放器网格是同一个 `PlayerPicker`,「勾上就把系统弹窗要出来」收在它里面。
            expectEqual(onboarding.contains("PlayerPicker(features: features)"), true,
                        "引导页选中即请求: 播放器网格必须用共享的 PlayerPicker,别再自己写一份点击逻辑")
            if let picker = read("Settings/PlayerPicker.swift") {
                expectEqual(picker.contains("requestOnSelect(justEnabled: player)"), true,
                            "选中即请求: PlayerPicker 勾上一个播放器要主动把系统弹窗要出来,别等它第一次播歌")
            } else {
                expectEqual(true, false, "选中即请求: 读不到 Settings/PlayerPicker.swift(路径挪了?)")
            }
            if let settingsSource = read("SettingsView.swift") {
                expectEqual(settingsSource.contains("automation.visiblePlayers(for: stores.players)"), true,
                            "设置页权限卡: 显示条件必须用同一个判据(漏掉 .auto = 默认配置的人找不到重新授权的入口)")
                expectEqual(settingsSource.contains("PlayerPicker(features: FeatureSettingsStore.shared, compact: true)"), true,
                            "设置页选中即请求: 播放器网格必须用共享的 PlayerPicker,别再自己写一份点击逻辑")
            } else {
                expectEqual(true, false, "设置页权限卡: 读不到 SettingsView.swift(路径挪了?)")
            }
            // 自动识别是唯一选项时，必须能先从设置页勾选一个具体播放器。
            if let cards = read("Settings/PlayerChoiceCard.swift"),
               let compactTile = cards.range(of: "struct PlayerCompactTile: View") {
                expectEqual(cards[compactTile.upperBound...].contains("Button(action: onSelect)"), true,
                            "设置页播放器卡: 自动识别开启时也要把点击交给勾选逻辑")
            } else {
                expectEqual(true, false, "设置页播放器卡: 读不到 PlayerCompactTile")
            }
            // 两个界面都不许再各自 new 一份状态:`PlayerAutomationPermissions.shared` 是单例,
            // 各写各的 @State 会让"设置页里刚授权完、引导页还显示未授权"这种矛盾重新长出来。
            for (file, text) in [("OnboardingView.swift", onboarding),
                                 ("SettingsView.swift", read("SettingsView.swift") ?? "")] {
                expectEqual(text.contains("PlayerAutomationPermissions.shared"), true,
                            "自动化权限: \(file) 要用共享单例,不是自己另起一份状态")
                // 判据只能钉**播放器**那份状态的名字。这两个文件里
                // `MusicAutomationPermissionStatus` 还有个合法用法:「网页播放器」卡里每个
                // 浏览器自己的授权状态 —— 那是另一条线(BrowserPositionProbe),不归这里管。
                expectEqual(text.contains("@State private var automationStatus"), false,
                            "自动化权限: \(file) 不该再自己存一份播放器授权状态(状态在 PlayerAutomationPermissions 里)")
                expectEqual(text.contains("isRequestingAutomation"), false,
                            "自动化权限: \(file) 不该再自己管一套「请求中」(会跟共享模型各说各的)")
            }

            // ⑨ 「下一步」那道锁**不准再把 automation 关进去**。基础歌词来自 media-control
            //    通道,这个权限管的是进度精度和播放控制 —— 没有它歌词照样显示,多选之后更
            //    是"只对其中一个播放器有意义的权限挡住所有人"。诚实报告的活交给 doneStep
            //    的体检清单(见 ⑪)。
            let lockLines = onboarding.split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("//") && !$0.hasPrefix("///") }
                .filter { $0.contains("nextIsLocked") && $0.contains("automation") }
            expectEqual(lockLines, [],
                        "引导页不硬锁权限: automation 不该回到 nextIsLocked 里(没有它歌词照样显示,病根在 doneStep 撒谎、不在按钮不够严)")

            // ⑩ **后台服务没起来就不算走完引导**。`hasCompletedOnboarding` 一置真这扇窗口
            //    再也不会自动出现,而它是把引擎装起来的主要入口(15 章记的那条不可
            //    自愈死路)。判据本身的行为断言在 onboarding 组(`OnboardingFlow.marksCompleted`),
            //    这里钉住 finish() 走的是它。
            let onboardingCode = onboarding.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            let completionGuard = onboardingCode.firstIndex { $0.contains("OnboardingFlow.marksCompleted(engineRunning:") }
            let setsCompleted = onboardingCode.firstIndex { $0.contains("settings.hasCompletedOnboarding = true") }
            expectEqual(completionGuard != nil && setsCompleted != nil && completionGuard! + 1 == setsCompleted!, true,
                        "引导页不留死路: finish() 里 hasCompletedOnboarding 必须紧跟在 OnboardingFlow.marksCompleted 的判断里(服务没装+引导标记完成=桌面永久停在「搜索歌词中…」)")

            // ⑪ 最后一步必须是**体检清单**,不是无条件一句"一切就绪"。
            expectEqual(onboarding.contains("private var readinessItems: [OnboardingFlow.ReadinessItem]"), true,
                        "引导页要体检: doneStep 的清单(readinessItems)不见了 —— 那是 automation 解锁之后唯一如实报告缺什么的地方")

            // ⑪b 流程判断都在 `OnboardingFlow`(行为断言在 onboarding 组)。引导页自己再写一份
            //     步骤序列 / 夹取 / 锁 / 清单 / 收尾页顺序,那些断言就钉不到真正在跑的代码了。
            for call in ["OnboardingFlow.steps(", "OnboardingFlow.step(at:", "OnboardingFlow.nextIsLocked(",
                         "OnboardingFlow.navigate(", "OnboardingFlow.canJump(",
                         "OnboardingFlow.index(of:", "OnboardingFlow.readinessItems(", "OnboardingFlow.chosenEntries(",
                         "OnboardingFlow.anyDisplayModeEnabled(", "OnboardingFlow.remapped("] {
                expectEqual(onboardingCode.contains { $0.contains(call) }, true,
                            "引导页走共享流程: 少了 \(call) —— 判断被抄回视图里了?")
            }
            // 两个网格共用的勾选切换、勾选即请求权限,判断本体在 LyrimuseCore(行为断言在 players 组)。
            for (rel, call) in [("Settings/FeatureSettingsStore.swift", "players.toggling(player)"),
                                ("Settings/PlayerAutomationPermissions.swift", "AutomationRequestPlan.onSelect(")] {
                expectEqual(read(rel)?.contains(call), true,
                            "引导页走共享流程: \(rel) 里少了 \(call) —— 判断被抄回 App target 了?")
            }

            // ⑫ 引导页的「配对浏览器」必须有"自己挑一个"的出口。只铺 knownBrowserBundleIDs
            //    的话,Vivaldi / Opera 这类用户在引导里完全走不通。
            expectEqual(onboarding.contains("BrowserPairing.chooseFromApplications("), true,
                        "引导页配对有出口: 少了「从应用程序中选择…」,默认名单只有 Chrome/Edge/Safari 三个")
        }

        // ⑬ 首启那个"⌘+拖拽可以挪位置"的一次性气泡,必须等引导走完再弹。
        //    时间线:T+0.5s 弹引导窗口、T+1.5s 弹气泡、T+9.5s 它自动消失 —— 而"决定要展示"
        //    这一刻就把标记置真了,于是这个一辈子只出现一次的提示,恰好在用户盯着引导读第一
        //    屏的时候在旁边闪 8 秒然后永久消失。
        if let statusItem = read("MenuBar/MenuBarStatusItem.swift") {
            let gate = statusItem.split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("//") && !$0.hasPrefix("///") }
                .contains { $0.contains("AppSettings.shared.hasCompletedOnboarding") }
            expectEqual(gate, true,
                        "菜单栏位置提示不抢引导: hasShownMenuBarPositionHint 那个分支要同时判 hasCompletedOnboarding,否则一次性提示会被引导窗口盖掉并烧掉标记")
        } else {
            expectEqual(true, false, "菜单栏位置提示不抢引导: 读不到 MenuBarStatusItem.swift(路径挪了?)")
        }

        // ⑭ **`lyrics_tr_source` 的哨兵字符串必须跟引擎逐字节一致**。
        //
        // Swift 侧 `LyricsTranslationSource.machineSentinel` 和 Go 侧 translate.go 的
        // `lyricsTrSourceMachine` 之间**没有任何编译期耦合**。哪天 Go 那边把它改成
        // "auto"/"mt"/别的,Swift 这边不会报错,只会**静默**把所有机翻译文重新算成社区译文:
        // 设置页统计面板的两个数字对调、歌词管理里那枚紫色徽章集体变绿,没有任何东西会红。
        // 这条闸直接去扫 Go 源码对账 —— 跟「缓存 key 与引擎逐字节一致」那组同源。
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Sources/lyrimuse-selftest
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // lyrimuse
            .deletingLastPathComponent()   // 仓库根
        let translateGoPath = repoRoot.appendingPathComponent("lyrimuse-engine/translate.go").path
        if let goSource = try? String(contentsOfFile: translateGoPath, encoding: .utf8) {
            // 形如:  const lyricsTrSourceMachine = "machine"
            let goSentinel = goSource
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .first { $0.hasPrefix("const lyricsTrSourceMachine") }
                .flatMap { line -> String? in
                    guard let open = line.firstIndex(of: "\""),
                          let close = line.lastIndex(of: "\""), open < close else { return nil }
                    return String(line[line.index(after: open)..<close])
                }
            expectEqual(goSentinel, LyricsTranslationSource.machineSentinel,
                        "译文来源哨兵: 引擎 translate.go 的 lyricsTrSourceMachine 必须逐字节等于 Swift 的 LyricsTranslationSource.machineSentinel(改一边不改另一边会静默把机翻全算成社区译文)")
        } else {
            expectEqual(true, false, "译文来源哨兵: 读不到 lyrimuse-engine/translate.go(路径挪了?)")
        }

        // ⑮ **整行罗马音的判定阶梯只允许有一份**。
        //
        // 播放引擎的客户端兜底和引擎的 `lyrics-romanize` 预生成都要决定"这一行走
        // 日语形态分析还是 ICU 音译",两边必须**同一个函数**(`Romanizer.lineReading`)。
        // 各写一份的话,同一首歌"装了缓存"和"现算"读音可能不一样 —— 而这种不一致**不报错**,
        // 只表现成用户偶尔觉得"某句罗马音怎么变了"。
        let coreLyrics = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Lyrics")
        func readCore(_ name: String) -> String? {
            try? String(contentsOfFile: coreLyrics.appendingPathComponent(name).path, encoding: .utf8)
        }
        if let engine = readCore("LyricsSyncEngine.swift") {
            expectEqual(engine.contains("Romanizer.lineReading("), true,
                        "罗马音阶梯一份: LyricsSyncEngine 要走 Romanizer.lineReading(别把阶梯抄回来)")
            let inlined = engine.split(separator: "\n", omittingEmptySubsequences: false)
                .enumerated()
                .filter { _, raw in
                    let line = String(raw).trimmingCharacters(in: .whitespaces)
                    return !line.hasPrefix("//") && !line.hasPrefix("///")
                        && line.contains("Romanizer.readingFromSegments(")
                }
                .map { "LyricsSyncEngine.swift:\($0.offset + 1)" }
            expectEqual(inlined, [],
                        "罗马音阶梯一份: 引擎里又出现了 readingFromSegments 直调 —— 那是阶梯被抄回来的形状,走 Romanizer.lineReading")
        } else {
            expectEqual(true, false, "罗马音阶梯一份: 读不到 LyricsSyncEngine.swift(路径挪了?)")
        }
        if let helper = try? String(
            contentsOfFile: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("lyrics-romanize/main.swift").path, encoding: .utf8) {
            expectEqual(helper.contains("LyricsRomanization.romanizeLRC("), true,
                        "罗马音阶梯一份: helper 要走 LyricsRomanization.romanizeLRC,不准自己拼一套")
        } else {
            expectEqual(true, false, "罗马音阶梯一份: 读不到 Sources/lyrics-romanize/main.swift")
        }
        if let romanization = readCore("LyricsRomanization.swift") {
            expectEqual(romanization.contains("Romanizer.lineReading("), true,
                        "罗马音阶梯一份: LyricsRomanization 要走 Romanizer.lineReading")
        } else {
            expectEqual(true, false, "罗马音阶梯一份: 读不到 LyricsRomanization.swift")
        }
    }

    // ---- 反馈链接 ----
    //
    // 反馈要打开的链接(见 14 章决策 57、59)。钉五件事:① 选择页带版本、系统、播放器,空的不带,「+」编成 %2B(不然到
    // GitHub 那边成了空格);② 歌词类表单直接打开,歌曲信息带齐,标题里空的那一段不带;③ 邮件写给反馈邮箱,正文末尾带版本;
    // ④ App 带的参数名都是仓库里那张表单的字段 id,各入口都走 FeedbackReporter,歌词反馈的来源认面板里刚采纳的那条;
    // ⑤ 引导收尾页那句点名的菜单项跟菜单栏右键菜单同名。
    do {
        func query(_ url: URL) -> [String: String] {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        }
        let env = FeedbackLinks.Environment(appVersion: "1.9.0 (Apple Silicon)", macOSVersion: "27.0.1", player: "QQ 音乐")
        let chooser = FeedbackLinks.newIssueURL(env)
        expectEqual(chooser.path, "/Yudaotor/lyrimuse/issues/new/choose", "反馈链接: 进 issue 模板选择页")
        expectEqual(query(chooser), ["version": "1.9.0 (Apple Silicon)", "macos": "27.0.1", "player": "QQ 音乐"],
                    "反馈链接: 版本、系统、播放器按表单字段 id 带上,原样解得回来")
        let bare = FeedbackLinks.newIssueURL(.init(appVersion: "1.9.0 (Intel)", macOSVersion: "14.6.1"))
        expectEqual(Set(query(bare).keys), ["version", "macos"], "反馈链接: 播放器为空时不带")
        let plus = FeedbackLinks.newIssueURL(.init(appVersion: "1.9.0", macOSVersion: "26.0", player: "Player+"))
        expectEqual(plus.absoluteString.contains("player=Player%2B"), true, "反馈链接: 「+」编成 %2B")
        let lyrics = FeedbackLinks.lyricsIssueURL(.init(song: "Flavor", artist: "Khalil Fong", source: "汽水音乐",
                                                        answered: "汽水音乐、酷我音乐"), environment: env)
        expectEqual(lyrics.path, "/Yudaotor/lyrimuse/issues/new", "反馈链接: 歌词类表单不经选择页")
        expectEqual(query(lyrics), ["template": "2-lyrics.yml", "title": "[Lyrics] Title: Flavor · Artist: Khalil Fong", "song": "Flavor",
                                    "artist": "Khalil Fong", "player": "QQ 音乐", "source": "汽水音乐",
                                    "answered": "汽水音乐、酷我音乐", "version": "1.9.0 (Apple Silicon)"],
                    "反馈链接: 歌词类表单带齐歌曲信息,空的专辑不带")
        let withAlbum = FeedbackLinks.lyricsIssueURL(.init(song: "Flavor", artist: "Khalil Fong", album: "JOURNEY TO THE WEST"),
                                                     environment: env)
        expectEqual(query(withAlbum)["title"], "[Lyrics] Title: Flavor · Artist: Khalil Fong · Album: JOURNEY TO THE WEST",
                    "反馈链接: 有专辑时标题带 Album 那一段")
        let noArtist = FeedbackLinks.lyricsIssueURL(.init(song: "Flavor", artist: "", album: "JOURNEY TO THE WEST"), environment: env)
        expectEqual(query(noArtist)["title"], "[Lyrics] Title: Flavor · Album: JOURNEY TO THE WEST",
                    "反馈链接: 标题里空的那一段不带")
        let playerRequest = FeedbackLinks.playerRequestURL(appVersion: env.appVersion)
        expectEqual(query(playerRequest), ["template": "3-player.yml", "version": "1.9.0 (Apple Silicon)"],
                    "反馈链接: 播放器请求直接打开那张表单,带上版本")
        let mail = FeedbackLinks.emailURL(subject: "Lyrimuse 反馈", environment: env)
        expectEqual(mail.absoluteString.hasPrefix("mailto:yudaotor@qq.com?"), true, "反馈链接: 邮件写给反馈邮箱")
        expectEqual(query(mail)["subject"], "Lyrimuse 反馈", "反馈链接: 邮件主题原样带上")
        expectEqual(query(mail)["body"]?.hasSuffix("Lyrimuse 1.9.0 (Apple Silicon) · macOS 27.0.1 · QQ 音乐"), true,
                    "反馈链接: 邮件正文末尾带版本、系统、播放器")
        expectEqual(FeedbackLinks.helpURL.absoluteString, "https://github.com/Yudaotor/lyrimuse/discussions/categories/q-a",
                    "反馈链接: 使用求助进讨论区问答分类")
        expectEqual(["en", "zh-hans", "zh-hant", "ja", "ko", "es", "fr", "de", "it", "pt-br", "vi", "ru", "uk", "th", "tr", "hi", "pl"].map { FeedbackLinks.featureListURL(language: $0).absoluteString },
                    ["https://yudaotor.github.io/lyrimuse/features/", "https://yudaotor.github.io/lyrimuse/zh/features/",
                     "https://yudaotor.github.io/lyrimuse/zh-Hant/features/", "https://yudaotor.github.io/lyrimuse/ja/features/",
                     "https://yudaotor.github.io/lyrimuse/ko/features/", "https://yudaotor.github.io/lyrimuse/es/features/",
                     "https://yudaotor.github.io/lyrimuse/fr/features/", "https://yudaotor.github.io/lyrimuse/de/features/",
                     "https://yudaotor.github.io/lyrimuse/it/features/", "https://yudaotor.github.io/lyrimuse/pt-BR/features/", "https://yudaotor.github.io/lyrimuse/vi/features/", "https://yudaotor.github.io/lyrimuse/ru/features/", "https://yudaotor.github.io/lyrimuse/uk/features/", "https://yudaotor.github.io/lyrimuse/th/features/",
                     "https://yudaotor.github.io/lyrimuse/tr/features/", "https://yudaotor.github.io/lyrimuse/hi/features/", "https://yudaotor.github.io/lyrimuse/features/"],
                    "反馈链接: 功能清单按界面语言开落地页对应的那一份,认不出的语言开英文")
        expectEqual(["en", "zh-hans", "zh-hant", "ja", "ko", "es", "fr", "de", "it", "pt-br", "vi", "ru", "uk", "th", "tr", "hi", "pl"].map { FeedbackLinks.websiteURL(language: $0).absoluteString },
                    ["https://yudaotor.github.io/lyrimuse/", "https://yudaotor.github.io/lyrimuse/zh/",
                     "https://yudaotor.github.io/lyrimuse/zh-Hant/", "https://yudaotor.github.io/lyrimuse/ja/",
                     "https://yudaotor.github.io/lyrimuse/ko/", "https://yudaotor.github.io/lyrimuse/es/",
                     "https://yudaotor.github.io/lyrimuse/fr/", "https://yudaotor.github.io/lyrimuse/de/", "https://yudaotor.github.io/lyrimuse/it/",
                     "https://yudaotor.github.io/lyrimuse/pt-BR/", "https://yudaotor.github.io/lyrimuse/vi/", "https://yudaotor.github.io/lyrimuse/ru/", "https://yudaotor.github.io/lyrimuse/uk/", "https://yudaotor.github.io/lyrimuse/th/", "https://yudaotor.github.io/lyrimuse/tr/", "https://yudaotor.github.io/lyrimuse/hi/", "https://yudaotor.github.io/lyrimuse/"],
                    "反馈链接: 官网按界面语言开落地页对应的那一份,认不出的语言开英文")
        let changelogDirs = ["", "zh/", "zh-Hant/", "ja/", "ko/", "es/", "fr/", "de/", "it/", "pt-BR/", "vi/", "ru/", "uk/", "th/", "tr/", "hi/", ""]
        expectEqual(["en", "zh-hans", "zh-hant", "ja", "ko", "es", "fr", "de", "it", "pt-br", "vi", "ru", "uk", "th", "tr", "hi", "pl"].map {
                        FeedbackLinks.changelogURL(language: $0, version: "1.15.1").absoluteString },
                    changelogDirs.map { "https://yudaotor.github.io/lyrimuse/\($0)changelog/#v1.15.1" },
                    "反馈链接: 更新日志按界面语言开落地页那一份、带这一版的锚点,认不出的语言开英文")
        expectEqual(["1.16.0-beta.1", "", "1.15.", "dev"].map { FeedbackLinks.changelogURL(language: "de", version: $0).absoluteString },
                    Array(repeating: "https://yudaotor.github.io/lyrimuse/de/changelog/", count: 4),
                    "反馈链接: 测试版、空版本、不像版本号的不带锚点,只开页面顶部")
        // 捐赠页认得的语言代码(Yudaotor/donate 的 index.html 字典键),每种界面语言都要落到其中一个、互不相同。
        let donatePageCodes: Set<String> = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "es", "fr", "de", "it", "pt-BR", "vi", "ru",
                                            "uk", "th", "tr", "hi"]
        let donateCodes = UILanguage.packs.map { query(FeedbackLinks.donatePageURL(language: $0))["lang"] ?? "" }
        expectEqual(donateCodes.filter { !donatePageCodes.contains($0) }, [], "捐赠链接: 每种界面语言都映射成捐赠页认得的代码")
        expectEqual(Set(donateCodes).count, UILanguage.packs.count, "捐赠链接: 不同界面语言映射成不同的代码")
        expectEqual(["zh-hans", "zh-hant", "en", "ja", "pt-br", "pl", ""].map { FeedbackLinks.donatePageURL(language: $0).absoluteString },
                    ["https://yudaotor.github.io/donate/?lang=zh-Hans", "https://yudaotor.github.io/donate/?lang=zh-Hant",
                     "https://yudaotor.github.io/donate/?lang=en", "https://yudaotor.github.io/donate/?lang=ja",
                     "https://yudaotor.github.io/donate/?lang=pt-BR", "https://yudaotor.github.io/donate/?lang=en",
                     "https://yudaotor.github.io/donate/?lang=en"],
                    "捐赠链接: 按界面语言带 ?lang=,认不出的语言带英文")
        expectEqual(FeedbackLinks.macOSVersionString(OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 1)),
                    "27.0.1", "反馈链接: 系统版本号三段")
        expectEqual([FeedbackLinks.architectureName(nativeArm64: true, translated: false),
                     FeedbackLinks.architectureName(nativeArm64: false, translated: false),
                     FeedbackLinks.architectureName(nativeArm64: false, translated: true)],
                    ["Apple Silicon", "Intel", "Apple Silicon, Rosetta"], "反馈链接: 芯片架构,经 Rosetta 转译时如实写出")

        let packageDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let templates = packageDir.deletingLastPathComponent().appendingPathComponent(".github/ISSUE_TEMPLATE")
        func formText(_ name: String) -> String {
            (try? String(contentsOf: templates.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        func formIDs(_ name: String) -> Set<String> {
            Set(formText(name).split(separator: "\n").compactMap { line -> String? in
                let t = line.trimmingCharacters(in: .whitespaces)
                return t.hasPrefix("id: ") ? String(t.dropFirst(4)) : nil
            })
        }
        let chooserParams = Set(query(chooser).keys)
        let bugIDs = formIDs("1-bug.yml")
        expectEqual(chooserParams.subtracting(bugIDs), [], "反馈链接: 选择页带的参数都是「问题反馈」表单的字段 id")
        let lyricsParams = Set(query(lyrics).keys).subtracting(["template", "title"])
        expectEqual(lyricsParams.subtracting(formIDs(FeedbackLinks.lyricsTemplate)), [],
                    "反馈链接: 歌词类表单带的参数都是那张表单的字段 id")
        let playerParams = Set(query(playerRequest).keys).subtracting(["template"])
        expectEqual(playerParams.subtracting(formIDs(FeedbackLinks.playerRequestTemplate)), [],
                    "反馈链接: 播放器请求带的参数都是那张表单的字段 id")
        let playerVersion = FeedbackLinks.playerVersionIssueURL(player: "Reamp 2.1.0", testedTo: "1.7.0",
                                                                appVersion: env.appVersion, macOSVersion: env.macOSVersion)
        expectEqual(query(playerVersion), ["template": "5-player-version.yml", "player": "Reamp 2.1.0", "tested": "1.7.0",
                                           "version": "1.9.0 (Apple Silicon)", "macos": "27.0.1"],
                    "反馈链接: 版本落后反馈带上播放器、实测到、版本、系统")
        let playerVersionParams = Set(query(playerVersion).keys).subtracting(["template"])
        expectEqual(playerVersionParams.subtracting(formIDs(FeedbackLinks.playerVersionTemplate)), [],
                    "反馈链接: 版本落后反馈带的参数都是那张表单的字段 id")
        expectEqual(sourceBytes(formText(FeedbackLinks.lyricsTemplate), contain: "title: \"\(FeedbackLinks.lyricsTitlePrefix)\""), true,
                    "反馈链接: 歌词类表单的标题前缀跟 App 填的一致")

        let appDir = packageDir.appendingPathComponent("Sources/lyrimuse")
        func read(_ rel: String) -> String { (try? String(contentsOf: appDir.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
        let settingsSrc = read("SettingsView.swift")
        expectEqual(sourceBytes(settingsSrc, contain: "FeedbackReporter.openNewIssue()")
                    && sourceBytes(settingsSrc, contain: "FeedbackReporter.openEmail()")
                    && sourceBytes(read("MenuBar/AppMainMenu.swift"), contain: "static func reportIssue() { FeedbackReporter.openNewIssue() }")
                    && sourceBytes(read("MenuBar/MenuBarStatusMenu.swift"), contain: "AppMenuActions.reportIssue()")
                    && sourceBytes(read("LyricsManager/LyricsSearchSheet.swift"), contain: "FeedbackReporter.openLyricsIssue(")
                    && sourceBytes(read("Settings/PlayerPicker.swift"), contain: "FeedbackLinks.playerRequestURL(appVersion: FeedbackReporter.appVersion())"),
                    true, "反馈链接: 「关于」页、菜单栏右键菜单、歌词搜索面板、选播放器弹层都走 FeedbackReporter")
        let accountSrc = read("AccountLinkingTab.swift") + read("Settings/LastfmAccountSuggestions.swift")
        expectEqual([sourceBytes(settingsSrc, contain: "ExternalOpener.open(FeedbackLinks.donatePageURL(language: L10n.current))"),
                     sourceBytes(accountSrc, contain: "ExternalOpener.open(FeedbackLinks.donatePageURL(language: L10n.current))"),
                     sourceBytes(read("AccountLinkingTab.swift"), contain: "FeedbackLinks.donatePageURL("),
                     sourceBytes(settingsSrc + accountSrc, contain: "yudaotor.github.io/donate")],
                    [true, true, false, false], "捐赠链接: 「关于」页和 Last.fm 那几处「赞助」都走 donatePageURL(Last.fm 的统一走 openLyrimuseSponsorPage),不再写死不带语言的地址")
        // App 主菜单(显示 Dock 图标时)跟状态栏菜单对齐:「关于」翻到设置关于页、帮助换成反馈问题 / 重新运行引导,系统插的
        // 「发送反馈给 Apple」按 action 移掉,引导和搜索小窗不进「窗口」菜单。这几样退回去都不会编译报错。
        let mainMenuSrc = read("MenuBar/AppMainMenu.swift")
        let appScenes = read("App.swift")
        func sceneBlock(_ id: String) -> String {
            appScenes.components(separatedBy: "id: \"\(id)\")").dropFirst().first?.components(separatedBy: "\n        Window(").first ?? ""
        }
        expectEqual(sourceBytes(mainMenuSrc, contain: "CommandGroup(replacing: .appInfo)")
                    && sourceBytes(mainMenuSrc, contain: "Button(L10n.t(\"关于 Lyrimuse\")) { AppMenuActions.openAbout() }")
                    && sourceBytes(mainMenuSrc, contain: "CommandGroup(replacing: .help)")
                    && sourceBytes(mainMenuSrc, contain: "Button(L10n.t(\"反馈问题…\")) { AppMenuActions.reportIssue() }")
                    && sourceBytes(appScenes, contain: ".commands { AppMainMenuCommands() }")
                    && sourceBytes(read("MenuBar/MenuBarStatusMenu.swift"), contain: "@objc private func openAbout() { AppMenuActions.openAbout() }"),
                    true, "主菜单: 「关于」和帮助菜单跟状态栏菜单走同一组动作")
        expectEqual(sourceBytes(mainMenuSrc, contain: "Selector((\"_openFeedbackAssistant:\"))")
                    && sourceBytes(mainMenuSrc, contain: "menu.items[index].action == action")
                    && sourceBytes(appScenes, contain: "HelpMenuFeedbackItem.installRemoval()"),
                    true, "主菜单: 系统插的发送反馈给 Apple 那一项按 action 移掉")
        expectEqual(sceneBlock("onboarding").contains(".commandsRemoved()")
                    && sceneBlock("lyrics-quick-search").contains(".commandsRemoved()")
                    && !sceneBlock("lyrics-manager").contains(".commandsRemoved()"),
                    true, "主菜单: 引导和搜索小窗不进「窗口」菜单,歌词管理照常列")
        expectEqual(sceneBlock("lyrics-window").contains(".commandsRemoved()")
                    && sourceBytes(mainMenuSrc, contain: "CommandGroup(after: .singleWindowList) {\n            Button(L10n.t(\"打开歌词窗口\")) { AppActions.shared.openLyricsWindow?() }"),
                    true, "主菜单: 歌词窗口不用 SwiftUI 自动加的那一项(绕过开迷你还是完整那一层),改用走 openLyricsWindow 的「打开歌词窗口」")
        expectEqual(sourceBytes(settingsSrc, contain: "lyrimuse/issues\")!")
                    || sourceBytes(settingsSrc, contain: "discussions/categories/ideas"), false,
                    "反馈链接: 设置页不再自己拼 issue 列表 / 想法分类的链接")
        expectEqual(sourceBytes(settingsSrc, contain: "FeedbackReporter.copyEmailAddress()"), true,
                    "反馈链接: 邮件图标按右键可拷贝地址")
        let sheetSrc = read("LyricsManager/LyricsSearchSheet.swift")
        expectEqual(sourceBytes(sheetSrc, contain: "source: reportedCurrentSource,")
                    && sourceBytes(sheetSrc, contain: "let source = effectiveCurrentSource"), true,
                    "反馈链接: 歌词反馈带的来源认本次面板里刚采纳的那条,不认打开面板时的快照")

        let hint = "遇到问题时，可右键点按菜单栏图标，选择「帮助」›「反馈问题…」"
        expectEqual(sourceBytes(read("OnboardingView.swift"), contain: "L10n.t(\"\(hint)\")")
                    && sourceBytes(read("MenuBar/MenuBarStatusMenu.swift"), contain: "L10n.t(\"反馈问题…\")")
                    && sourceBytes(read("MenuBar/MenuBarStatusMenu.swift"), contain: "submenu(L10n.t(\"帮助\")"), true,
                    "反馈链接: 引导收尾页那句和菜单栏右键菜单那一项还用这两个键")
        let catalogData = (try? Data(contentsOf: packageDir.appendingPathComponent("Localization/Localizable.xcstrings"))) ?? Data()
        let catalogStrings = ((try? JSONSerialization.jsonObject(with: catalogData)) as? [String: Any])?["strings"] as? [String: Any] ?? [:]
        func localized(_ key: String, _ lang: String) -> String {
            let units = (catalogStrings[key] as? [String: Any])?["localizations"] as? [String: Any]
            return ((units?[lang] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String ?? ""
        }
        for lang in ["zh-Hans", "zh-Hant", "en"] {
            let item = localized("反馈问题…", lang)
            let parent = localized("帮助", lang)
            expectEqual(!item.isEmpty && !parent.isEmpty
                            && localized(hint, lang).contains(item) && localized(hint, lang).contains(parent), true,
                        "反馈链接: 引导收尾页那句点名的子菜单和菜单项跟菜单栏右键菜单同名(\(lang))")
        }
    }

    // ---- 第三方 App 名按界面语言取 ----
    //
    // 反馈里的播放器名跟界面语言走(见 14 章决策 59)。造三个假的 App 包:带简繁两种名字的、只带简体名的、像系统 App 那样
    // 把名字放在 InfoPlist.loctable 里的。没有界面那种语言时用 Info.plist 里的原名,不拿别的语言凑数。
    do {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("lyrimuse-appname-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        func makeApp(_ raw: String, names: [String: String], loctable: [String: [String: String]]? = nil) -> URL {
            let app = dir.appendingPathComponent(raw + ".app")
            let res = app.appendingPathComponent("Contents/Resources")
            try? fm.createDirectory(at: res, withIntermediateDirectories: true)
            let info: [String: Any] = ["CFBundleIdentifier": "com.example." + raw, "CFBundleName": raw,
                                       "CFBundleDisplayName": raw, "CFBundlePackageType": "APPL"]
            if let data = try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0) {
                try? data.write(to: app.appendingPathComponent("Contents/Info.plist"))
            }
            for (loc, name) in names {
                let lproj = res.appendingPathComponent(loc + ".lproj")
                try? fm.createDirectory(at: lproj, withIntermediateDirectories: true)
                if !name.isEmpty {
                    try? "\"CFBundleDisplayName\" = \"\(name)\";\n".write(to: lproj.appendingPathComponent("InfoPlist.strings"),
                                                                           atomically: true, encoding: .utf8)
                }
            }
            if let loctable, let data = try? PropertyListSerialization.data(fromPropertyList: loctable, format: .binary, options: 0) {
                try? data.write(to: res.appendingPathComponent("InfoPlist.loctable"))
            }
            return app
        }
        let browser = makeApp("Browser", names: ["zh_CN": "浏览器", "zh_TW": "瀏覽器", "en": ""])
        expectEqual(LocalizedAppName.name(bundleURL: browser, uiLanguage: "zh-hans"), "浏览器", "App 名: 简体界面取简体名")
        expectEqual(LocalizedAppName.name(bundleURL: browser, uiLanguage: "zh-hant"), "瀏覽器", "App 名: 繁体界面取繁体名")
        expectEqual(LocalizedAppName.name(bundleURL: browser, uiLanguage: "en"), "Browser", "App 名: 英文界面没有英文名时用原名")
        let onlyHans = makeApp("OnlyHans", names: ["zh-Hans": "只有简体"])
        expectEqual(LocalizedAppName.name(bundleURL: onlyHans, uiLanguage: "en"), "OnlyHans",
                    "App 名: 没有界面那种语言时用原名,不拿简体名凑数")
        let system = makeApp("SystemApp", names: ["zh_CN": "", "en": ""],
                             loctable: ["zh_CN": ["CFBundleDisplayName": "系统应用"], "en": ["CFBundleDisplayName": "System App"]])
        expectEqual(LocalizedAppName.name(bundleURL: system, uiLanguage: "zh-hans"), "系统应用", "App 名: 系统 App 的 loctable 也认")
        expectEqual(LocalizedAppName.name(bundleURL: system, uiLanguage: "en"), "System App", "App 名: loctable 里按界面语言取")
        let settingsReporter = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/Settings/FeedbackReporter.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(settingsReporter, contain: "LocalizedAppName.name(bundleURL: url, uiLanguage: L10n.current)")
                    && !sourceBytes(settingsReporter, contain: "displayName(atPath:"), true,
                    "App 名: 反馈里取播放器名按界面语言,不用系统语言的 displayName")
    }

    // ---- 使用与版权说明 / 第三方许可----
    //
    // 说明正文只在 README 维护(中英各一节),App 里两处入口(设置「关于」页两行、引导欢迎页一句)都只是
    // 链接;THIRD_PARTY_LICENSES 随包分发,「第三方许可」那一行打开的是包里那份。钉四件事:
    // ① 链接按语言指对文件和锚点;② README 里那两个标题还在 —— 改标题 = GitHub 锚点变 = 链接静默失效
    // (页面照常打开,只是不跳到那一节,肉眼看不出);③ 两处入口都走 LegalNotices,不准各自拼 URL;
    // ④ build.sh 还在把 THIRD_PARTY_LICENSES 拷进包、CI 还在跑声明覆盖检查。
    do {
        let en = LegalNoticeLinks.usageNoticeURL(language: "en")
        expectEqual(en.absoluteString, "https://github.com/Yudaotor/lyrimuse/blob/main/README.md#license-and-copyright",
                    "版权说明: 英文界面开英文 README 的 License and Copyright 一节")
        let hans = LegalNoticeLinks.usageNoticeURL(language: "zh-hans")
        expectEqual(hans.absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/README.zh-CN.md#%E8%AE%B8%E5%8F%AF%E4%B8%8E%E7%89%88%E6%9D%83%E8%AF%B4%E6%98%8E",
                    "版权说明: 简体界面开中文 README 的「许可与版权说明」,锚点百分号编码")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "zh-hant"), hans, "版权说明: 繁体界面跟简体开同一份中文 README")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "system"), en, "版权说明: 认不出的取值当英文")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "ja").absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/README.ja.md#%E3%83%A9%E3%82%A4%E3%82%BB%E3%83%B3%E3%82%B9%E3%81%A8%E8%91%97%E4%BD%9C%E6%A8%A9",
                    "版权说明: 日文界面开日文 README 的「ライセンスと著作権」")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "ko").absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/README.ko.md#%EB%9D%BC%EC%9D%B4%EC%84%A0%EC%8A%A4-%EB%B0%8F-%EC%A0%80%EC%9E%91%EA%B6%8C",
                    "版权说明: 韩文界面开韩文 README 的「라이선스 및 저작권」,空格在锚点里是连字符")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "es").absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/README.es.md#licencia-y-derechos-de-autor",
                    "版权说明: 西语界面开西语 README 的「Licencia y derechos de autor」")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "fr").absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/README.fr.md#licence-et-droits-dauteur",
                    "版权说明: 法语界面开法语 README 的「Licence et droits d’auteur」")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "de").absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/README.de.md#lizenz-und-urheberrecht",
                    "版权说明: 德语界面开德语 README 的「Lizenz und Urheberrecht」")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "it").absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/README.it.md#licenza-e-diritti-dautore",
                    "版权说明: 意大利语界面开意大利语 README 的「Licenza e diritti d’autore」")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "pt-br").absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/README.pt-BR.md#licen%C3%A7a-e-direitos-autorais",
                    "版权说明: 巴西葡语界面开巴西葡语 README 的「Licença e direitos autorais」")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "vi").absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/README.vi.md#gi%E1%BA%A5y-ph%C3%A9p-v%C3%A0-b%E1%BA%A3n-quy%E1%BB%81n",
                    "版权说明: 越南语界面开越南语 README 的「Giấy phép và bản quyền」(GitHub 锚点保留声调字母)")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "ru").absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/README.ru.md#%D0%BB%D0%B8%D1%86%D0%B5%D0%BD%D0%B7%D0%B8%D1%8F-%D0%B8-%D0%B0%D0%B2%D1%82%D0%BE%D1%80%D1%81%D0%BA%D0%B8%D0%B5-%D0%BF%D1%80%D0%B0%D0%B2%D0%B0",
                    "版权说明: 俄语界面开俄语 README 的「Лицензия и авторские права」(GitHub 锚点把西里尔字母转小写、保留原字母)")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "uk").absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/README.uk.md#%D0%BB%D1%96%D1%86%D0%B5%D0%BD%D0%B7%D1%96%D1%8F-%D1%82%D0%B0-%D0%B0%D0%B2%D1%82%D0%BE%D1%80%D1%81%D1%8C%D0%BA%D1%96-%D0%BF%D1%80%D0%B0%D0%B2%D0%B0",
                    "版权说明: 乌克兰语界面开乌克兰语 README 的「Ліцензія та авторські права」(GitHub 锚点转小写、保留西里尔字母)")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "th").absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/README.th.md#%E0%B8%AA%E0%B8%B1%E0%B8%8D%E0%B8%8D%E0%B8%B2%E0%B8%AD%E0%B8%99%E0%B8%B8%E0%B8%8D%E0%B8%B2%E0%B8%95%E0%B9%81%E0%B8%A5%E0%B8%B0%E0%B8%A5%E0%B8%B4%E0%B8%82%E0%B8%AA%E0%B8%B4%E0%B8%97%E0%B8%98%E0%B8%B4%E0%B9%8C",
                    "版权说明: 泰语界面开泰语 README 的「สัญญาอนุญาตและลิขสิทธิ์」(GitHub 锚点保留泰文的元音和声调符号)")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "tr").absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/README.tr.md#lisans-ve-telif-hakk%C4%B1",
                    "版权说明: 土耳其语界面开土耳其语 README 的「Lisans ve telif hakkı」(GitHub 锚点转小写、保留无点 ı)")
        expectEqual(LegalNoticeLinks.usageNoticeURL(language: "hi").absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/README.hi.md#%E0%A4%B2%E0%A4%BE%E0%A4%87%E0%A4%B8%E0%A5%87%E0%A4%82%E0%A4%B8-%E0%A4%94%E0%A4%B0-%E0%A4%95%E0%A5%89%E0%A4%AA%E0%A5%80%E0%A4%B0%E0%A4%BE%E0%A4%87%E0%A4%9F",
                    "版权说明: 印地语界面开印地语 README 的「लाइसेंस और कॉपीराइट」(GitHub 锚点保留天城文的元音符号)")
        expectEqual(LegalNoticeLinks.thirdPartyLicensesOnGitHub.absoluteString,
                    "https://github.com/Yudaotor/lyrimuse/blob/main/THIRD_PARTY_LICENSES", "版权说明: 第三方许可的 GitHub 兜底指向仓库根那份")

        let packageDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()  // …/lyrimuse(包目录)
        let repoRoot = packageDir.deletingLastPathComponent()
        func read(_ url: URL) -> String? { try? String(contentsOfFile: url.path, encoding: .utf8) }
        func codeLines(_ text: String) -> [String] {
            text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("//") && !$0.hasPrefix("///") }
        }
        if let readme = read(repoRoot.appendingPathComponent("README.md")) {
            expectEqual(readme.contains("\n## License and Copyright\n"), true,
                        "版权说明: README.md 要有「## License and Copyright」—— 锚点 license-and-copyright 由它生成")
        } else {
            expectEqual(true, false, "版权说明: 读不到 README.md(路径挪了?)")
        }
        for (file, heading) in [("README.zh-CN.md", "许可与版权说明"), ("README.ja.md", "ライセンスと著作権"), ("README.ko.md", "라이선스 및 저작권"), ("README.es.md", "Licencia y derechos de autor"), ("README.fr.md", "Licence et droits d’auteur"), ("README.de.md", "Lizenz und Urheberrecht"), ("README.it.md", "Licenza e diritti d’autore"), ("README.pt-BR.md", "Licença e direitos autorais"), ("README.vi.md", "Giấy phép và bản quyền"), ("README.ru.md", "Лицензия и авторские права"), ("README.uk.md", "Ліцензія та авторські права"), ("README.th.md", "สัญญาอนุญาตและลิขสิทธิ์"), ("README.tr.md", "Lisans ve telif hakkı"), ("README.hi.md", "लाइसेंस और कॉपीराइट")] {
            if let readme = read(repoRoot.appendingPathComponent(file)) {
                expectEqual(readme.contains("\n## \(heading)\n"), true,
                            "版权说明: \(file) 要有「## \(heading)」—— 锚点由它生成")
            } else {
                expectEqual(true, false, "版权说明: 读不到 \(file)(路径挪了?)")
            }
        }
        let appSources = packageDir.appendingPathComponent("Sources/lyrimuse")
        if let settings = read(appSources.appendingPathComponent("SettingsView.swift")) {
            let code = codeLines(settings)
            expectEqual(code.contains { $0.contains("LegalNotices.openUsageNotice()") }, true,
                        "版权说明: 关于页要有「使用与版权说明」入口且走 LegalNotices")
            expectEqual(code.contains { $0.contains("LegalNotices.openThirdPartyLicenses()") }, true,
                        "版权说明: 关于页要有「第三方许可」入口且走 LegalNotices")
            expectEqual(code.contains { $0.contains("README.zh-CN.md") || $0.contains("license-and-copyright") }, false,
                        "版权说明: 设置页不准自己拼 README 链接,走 LegalNoticeLinks")
        } else {
            expectEqual(true, false, "版权说明: 读不到 SettingsView.swift(路径挪了?)")
        }
        if let onboarding = read(appSources.appendingPathComponent("OnboardingView.swift")) {
            let code = codeLines(onboarding)
            expectEqual(code.contains { $0.contains("LegalNotices.openUsageNotice()") }, true,
                        "版权说明: 引导欢迎页要有那句告知且走 LegalNotices")
            expectEqual(code.contains { $0.contains("README.zh-CN.md") || $0.contains("license-and-copyright") }, false,
                        "版权说明: 引导页不准自己拼 README 链接,走 LegalNoticeLinks")
        } else {
            expectEqual(true, false, "版权说明: 读不到 OnboardingView.swift(路径挪了?)")
        }
        if let buildScript = read(packageDir.appendingPathComponent("build.sh")) {
            let copies = buildScript.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .contains { $0.hasPrefix("cp ") && $0.contains("THIRD_PARTY_LICENSES") && $0.contains("Contents/Resources") }
            expectEqual(copies, true, "版权说明: build.sh 要把 THIRD_PARTY_LICENSES 拷进 Contents/Resources —— 「第三方许可」打开的是这份")
        } else {
            expectEqual(true, false, "版权说明: 读不到 build.sh(路径挪了?)")
        }
        if let ci = read(repoRoot.appendingPathComponent(".github/workflows/ci.yml")) {
            expectEqual(ci.contains("scripts/check_third_party_licenses.py"), true, "版权说明: CI 要跑第三方声明覆盖检查")
        } else {
            expectEqual(true, false, "版权说明: 读不到 .github/workflows/ci.yml(路径挪了?)")
        }
    }

}

@MainActor
func runSourceContractSettingsTests() {
    // ---- 设置页:跨进程调用不许出现在 view body 里 ----
    //
    // 真机 `sample` 抓栈坐实的卡顿(现象是「设置页切分页有延迟、不跟手」):「播放器」页的
    // body 里直接调了 `MusicAutomationPermission.check`(底下是 AEDeterminePermissionToAutomateTarget
    // → semaphore_wait_trap,跨进程问 tccd,独立脚本实测单次 3–48ms)、`BrowserAutomationPermission
    // .status`(读 Chromium Preferences 文件)、`EngineServiceManager.state`(起 launchctl 子进程
    // 并 waitUntilExit)。4 个浏览器 × 每次 body 重算 → 主线程一次阻塞 20–380ms;60 秒切分页采样
    // 主线程 70% 在忙、其中 `browserAvatarButton` 一条路径 524 个采样。PlayerHealthMonitor 同款。
    //
    // 修法是"查在后台、画只读缓存"。这条闸钉住的不是"别调这些函数",而是**只能在这几个
    // refresh 函数里、而且必须包在 Task.detached 里调**——别人以后顺手在某个 card 的 body 里
    // 再写一句 `MusicAutomationPermission.check(...)`,这里当场红,而不是等用户再报一次"卡"。
    // 判定是纯文本的:找到调用行往上最近的 `func X`,X 必须在白名单里,且从那行 func 到调用行
    // 之间要出现过 `Task.detached`。注释行(// 或 ///)不算调用。
    do {
        let sourcesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Sources/lyrimuse-selftest
            .deletingLastPathComponent()   // Sources
        let ipcCalls = ["MusicAutomationPermission.check(", "BrowserAutomationPermission.status(",
                        "EngineServiceManager.state", "EngineServiceManager.isRunning"]
        let allow: [(file: String, funcs: Set<String>)] = [
            ("lyrimuse/SettingsView.swift", ["refreshBrowserLiveStatus", "refreshAutomationStatus", "refreshEngineState"]),
            ("lyrimuse/Settings/PlayerHealthMonitor.swift", ["refresh"]),
        ]
        for entry in allow {
            let path = sourcesDir.appendingPathComponent(entry.file).path
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                expectEqual(true, false, "设置页 IPC 闸: 读不到 \(entry.file)(路径挪了?)")
                continue
            }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            var offenders: [String] = []
            var checked = 0
            for (i, raw) in lines.enumerated() {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("//") { continue }
                guard ipcCalls.contains(where: { line.contains($0) }) else { continue }
                checked += 1
                // 往上找最近的 func 声明
                var funcName = "<无所属函数>"
                var funcLine = 0
                for j in stride(from: i, through: 0, by: -1) {
                    let t = lines[j].trimmingCharacters(in: .whitespaces)
                    if let r = t.range(of: "func ") , !t.hasPrefix("//") {
                        let after = t[r.upperBound...]
                        funcName = String(after.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
                        funcLine = j
                        break
                    }
                }
                let between = lines[funcLine...i].joined(separator: "\n")
                let inAllowedFunc = entry.funcs.contains(funcName)
                let detached = between.contains("Task.detached")
                if !(inAllowedFunc && detached) {
                    offenders.append("\(entry.file):\(i + 1) 在 \(funcName)()\(detached ? "" : "、且不在 Task.detached 里"): \(line.prefix(80))")
                }
            }
            expectEqual(checked > 0, true, "设置页 IPC 闸: \(entry.file) 里扫到了跨进程调用(扫不到 = 名字变了,先修这条闸)")
            expectEqual(offenders, [], "设置页 IPC 闸: 跨进程调用(AE 权限查询 / 读浏览器配置文件 / launchctl)只许在后台 refresh 函数的 Task.detached 里,别写进 view body(会同步阻塞主线程几十到几百毫秒)")
        }
    }

    // ---- 自动化权限查询只能经 BlockingCallGate ----
    //
    // `AEDeterminePermissionToAutomateTarget` 可能永远不返回(02 章决策 8)。包在 `Task.detached`
    // 里也不行:它占住的是 Swift 协作线程池的线程,卡满以后连超时计时都跑不动;在主线程上同步调
    // 则整个 App 冻住。一律走 `MusicAutomationPermission.status(...)` 或基于它的
    // `checkAppleMusicSafely`,同步的 `check(` 只许留在 MusicAutomationPermission 自己里面。
    do {
        let sourcesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        let syncCallAllowed: Set<String> = ["Settings/MusicAutomationPermission.swift"]
        var offenders: [String] = []
        let files = FileManager.default.enumerator(at: sourcesDir, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        expectEqual(files.isEmpty, false, "AE 权限闸: 扫不到 Sources/lyrimuse 下的 swift 文件(路径挪了?)")
        for file in files {
            let rel = String(file.path.dropFirst(sourcesDir.path.count + 1))
            let calls = ["MusicAutomationPermission.check(", "AEDeterminePermissionToAutomateTarget("]
            guard !syncCallAllowed.contains(rel),
                  let text = try? String(contentsOf: file, encoding: .utf8),
                  calls.contains(where: { sourceBytes(text, contain: $0) }) else { continue }
            for (i, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("//") { continue }
                if calls.contains(where: { sourceBytes(line, contain: $0) }) {
                    offenders.append("\(rel):\(i + 1): \(line.prefix(80))")
                }
            }
        }
        expectEqual(offenders, [], "AE 权限闸: 要用 MusicAutomationPermission.status(...) / checkAppleMusicSafely,别直接调同步 check / AEDeterminePermissionToAutomateTarget")

        let permissionFile = sourcesDir.appendingPathComponent("Settings/MusicAutomationPermission.swift")
        if let text = try? String(contentsOf: permissionFile, encoding: .utf8) {
            let code = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            expectEqual(code.contains { $0.contains("withTaskGroup") || $0.contains("Task.detached") }, false,
                        "AE 权限闸: MusicAutomationPermission 里的超时要靠 BlockingCallGate,别用任务组赛跑(任务组退出要等卡住的子任务)")
            // 本进程查到拒绝时交给新起的本程序进程复查(长时间运行后本进程的发送方身份可能被系统丢掉);
            // 子进程只调底层查询、不弹窗,不能再走 check(否则无限递归)。
            let checkBody = sourceBody("static func check(bundleID: String, askIfNeeded: Bool)", in: text)
            let childBody = sourceBody("static func runFreshProcessQueryIfRequested(", in: text)
            expectEqual(sourceHas(checkBody, "guard status == .denied, let fresh = freshProcessStatus(bundleID: bundleID) else { return status }")
                        && sourceHas(childBody, "query(bundleID: bundleID, askIfNeeded: false)")
                        && !sourceHas(childBody, "check("), true,
                        "AE 权限闸: 查到拒绝要用新进程复查,子进程只调 query(askIfNeeded: false)")
            let entry = (try? String(contentsOf: sourcesDir.appendingPathComponent("StorageMigrationRunner.swift"), encoding: .utf8)) ?? ""
            expectEqual(sourceHas(sourceBody("static func main()", in: entry),
                                  "static func main() { MusicAutomationPermission.runFreshProcessQueryIfRequested() AccessibilityAccess.runFreshProcessQueryIfRequested() DisplayCycleLimit"), true,
                        "AE 权限闸: 新进程查询模式要在 AppEntry.main 最前面接住,别起 App")
        } else {
            expectEqual(true, false, "AE 权限闸: 读不到 Settings/MusicAutomationPermission.swift(路径挪了?)")
        }

        // 目标没在运行时系统查不出授权状态,权限卡显示它上次运行时查到的结论;只有连这份也没有才写「未在运行」。
        // 记下的结论可能过时,显示它的那几家照样能发起请求;「在运行」要查询前后都成立,菜单栏那次检查也按真的在不在运行记。
        // 这份结论属于机器状态,配置导出时排除。
        let rows = try? String(contentsOf: sourcesDir.appendingPathComponent("Settings/PlayerAutomationPermissions.swift"),
                               encoding: .utf8)
        let portability = try? String(contentsOf: sourcesDir.appendingPathComponent("Settings/ConfigPortability.swift"),
                                      encoding: .utf8)
        let alertMonitor = try? String(contentsOf: sourcesDir.appendingPathComponent("Settings/AutomationAlertMonitor.swift"),
                                       encoding: .utf8)
        expectEqual((rows?.contains("let remembered = unknown ? AutomationLastStatusMemory.last(player) : nil") ?? false)
                    && (rows?.contains("setNotRunning(player, unknown && remembered == nil)") ?? false)
                    && (rows?.contains("guard status(player) == .notDetermined || fromMemory.contains(player) else { return }") ?? false)
                    && (rows?.contains("let running = runningBefore && MusicAutomationPermission.isRunning(bundleID: bundleID)") ?? false)
                    && !(alertMonitor?.contains("targetRunning: true") ?? true)
                    && (portability?.contains("\"np:automationLastStatus\",") ?? false), true,
                    "自动化权限: 目标没在运行时显示上次查到的结论,没有才写「未在运行」;记下的结论照样能请求;这份结论不随配置导出")
    }

    // ---- 「重置」必须覆盖它那个形态的每一个默认值常量 ----
    //
    // 一天之内在同一类疏漏上栽了三次:菜单栏「重置」漏了「歌词旁的图标」和
    // 「悬停时显示播放控制」、灵动岛「重置」漏了两个自动隐藏开关(都是设置项加进浮层时没同步
    // restoreDefaults())、灵动岛和菜单栏的「全部设置」抽屉各漏了一行「重置」兜底入口。
    // 这类漏**不会报错**,表现只是"点了重置有一项没变",用户很难判断是漏了还是本来就不该变。
    //
    // 可机械检查的规律:仓库纪律本来就是"进重置范围的项必须有 `AppSettings.defaultXxx` 命名
    // 常量"(init() 的兜底和重置按钮读同一份,不各自硬编码);反过来 —— **有常量就该在重置里**。
    //
    // 只覆盖 Notch / MenuBar 两族。悬浮歌词那边的常量不带形态前缀(defaultFollowsCoverArt /
    // defaultFontFamilyName / defaultFontSize / defaultOverlayFontWeight),而且它有几项默认值
    // 来自 `ColorTheme.defaultTheme` 而不是常量,按名字归类只能靠猜 —— 与其写一条似是而非的
    // 闸,不如只钉住规律确实成立的那两族。
    //
    // 扫的是 **restoreDefaults() 的函数体**(靠大括号配平截出来)、并且**剔掉注释行**,不是
    // 整文件扫。那两个文件的注释里都写着"默认值只在 AppSettings.defaultMenuBarXxx 里出现一次"
    // 这类句子,整文件扫会把注释当成赋值放过去 —— 这个仓库的源码扫描守卫已经吃过好几次
    // "纯文本扫描不区分代码与注释"的亏(本地化那条、滑杆那条的头注都记着)。
    do {
        let sourcesDir = URL(fileURLWithPath: #filePath)    // …/Sources/lyrimuse-selftest/SourceContractTests.swift
            .deletingLastPathComponent()                    // …/Sources/lyrimuse-selftest
            .deletingLastPathComponent()                    // …/Sources

        /// 把某个文件里 `static func restoreDefaults()` 的函数体抠出来(去掉整行注释)。
        func restoreDefaultsBody(_ relativePath: String) -> String? {
            let path = sourcesDir.appendingPathComponent(relativePath).path
            guard let text = try? String(contentsOfFile: path, encoding: .utf8),
                  let start = text.range(of: "static func restoreDefaults() {") else { return nil }
            var depth = 0
            var body = ""
            for ch in text[start.lowerBound...] {
                body.append(ch)
                if ch == "{" { depth += 1 }
                if ch == "}" {
                    depth -= 1
                    if depth == 0 { break }
                }
            }
            return strippingCommentLines(body)
        }

        let settingsPath = sourcesDir.appendingPathComponent("lyrimuse/Settings/AppSettings.swift").path
        if let settings = try? String(contentsOfFile: settingsPath, encoding: .utf8),
           let notchBody = restoreDefaultsBody("lyrimuse/UI/NotchSettingsRows.swift"),
           let menuBarBody = restoreDefaultsBody("lyrimuse/UI/MenuBarEditorStage.swift") {
            var notchConsts: [String] = []
            var menuBarConsts: [String] = []
            for m in settings.matches(of: #/static let (default(?:Notch|MenuBar)\w+)/#) {
                let name = String(m.1)
                if name.hasPrefix("defaultNotch") { notchConsts.append(name) } else { menuBarConsts.append(name) }
            }
            // 一个都没扫到 = 命名规范变了或正则失效,守卫自身失效必须看得见(同其它几条)。
            expectEqual(notchConsts.isEmpty || menuBarConsts.isEmpty, false,
                        "重置覆盖闸: 扫到了两族默认值常量(灵动岛 \(notchConsts.count) 个 / 菜单栏 \(menuBarConsts.count) 个)")

            // 明确豁免名单(实测 30 个常量 0 例外;一项)。
            // 真有一项"有常量但故意不进重置"才加到这里,并在旁边写清楚理由 ——
            // 名单短比写一条含糊的例外更有价值,它逼着下一个人去想清楚。
            //
            //  - `defaultNotchContentWidth`:灵动岛稳态宽 / 展开宽共用的默认值(宽度变成一对时
            //    抽出来的,为了两个键"没存过"时一定相等)。宽度是**结构性尺寸**设置,「重置」按既定取舍
            //    不碰它(见 AppSettings 那段注释与 05 章「重置」节:不含总开关和宽度),抽屉里那一行的
            //    副标题也写着「不含宽度和「灵动岛歌词」开关」—— 把它塞进 restoreDefaults() 才是违背文案。
            //  - `defaultNotchExpandedContentWidth`:同上,展开态那一半(从共用稳态常量拆出来,
            //    用户把自己在用的 252 / 482 定为默认时两个数不再相等)。同样是宽度,同样不进「重置」。
            let exempt: Set<String> = ["defaultNotchContentWidth", "defaultNotchExpandedContentWidth"]

            expectEqual(notchConsts.filter { !exempt.contains($0) && !notchBody.contains("AppSettings.\($0)") }.sorted(), [],
                        "重置覆盖闸: 灵动岛的默认值常量都在 NotchStyleDefaults.restoreDefaults() 里被赋值(漏了不报错,只表现为'点了重置有一项没变')")
            expectEqual(menuBarConsts.filter { !exempt.contains($0) && !menuBarBody.contains("AppSettings.\($0)") }.sorted(), [],
                        "重置覆盖闸: 菜单栏的默认值常量都在 MenuBarStyleDefaults.restoreDefaults() 里被赋值")
        } else {
            expectEqual(true, false,
                        "重置覆盖闸: 读不到 AppSettings.swift / NotchSettingsRows.swift / MenuBarEditorStage.swift,或里面找不到 restoreDefaults()(文件挪了或函数改名了?)")
        }
    }

    // ---- 悬浮歌词默认字重闸 ----
    //
    // `PlayerIdentityTests` 里「当前默认档」那组断言硬编码了 `.semibold`,因为 selftest 只依赖
    // LyrimuseCore(见 Package.swift),读不到 App 层的 `AppSettings.defaultOverlayFontWeight`。
    // 硬编码就会漂:哪天有人改了那个常量、这边没跟上,那组断言就从"钉住默认档"退化成"钉住
    // 一个没人在用的档位",而且**照样全绿**。这条闸直接扫源码里那一行,把两处绑在一起。
    do {
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/AppSettings.swift").path
        if let text = try? String(contentsOfFile: path, encoding: .utf8) {
            let m = text.firstMatch(of: #/static let defaultOverlayFontWeight: OverlayFontWeight = \.(\w+)/#)
            expectEqual(m.map { String($0.1) }, "semibold",
                        "悬浮歌词默认字重闸: AppSettings.defaultOverlayFontWeight 必须跟 PlayerIdentityTests 里「当前默认档」那组断言用的档位一致(改了常量就同步改那组断言)")
        } else {
            expectEqual(true, false, "悬浮歌词默认字重闸: 读不到 AppSettings.swift(文件挪了?)")
        }
    }

    // ---- 「歌词显示」四段的「全部设置」抽屉都必须有「重置」兜底入口 ----
    //
    // 抽屉的定位是**键盘 / VoiceOver 的全量兜底通路**,而工具栏那颗「重置 ▾」是 SwiftUI `Menu`。
    // 新加一段抽屉时把它补进下面这张表,漏了这一行既不报错、也不影响鼠标用户,只有键盘 /
    // VoiceOver 用户会发现那一段没法恢复默认。
    do {
        let sourcesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        // 抽屉分别住在这几个文件里(灵动岛、歌词窗口那两个内嵌在 SettingsView.swift),各自那一行的名字。
        let drawers = [
            ("悬浮歌词", "lyrimuse/UI/OverlayAllSettingsDrawer.swift", "resetRow"),
            ("灵动岛", "lyrimuse/SettingsView.swift", "resetRow"),
            ("菜单栏", "lyrimuse/UI/MenuBarEditorStage.swift", "resetRow"),
            ("歌词窗口", "lyrimuse/SettingsView.swift", "lyricsWindowResetRow"),
        ]
        var missing: [String] = []
        var unreadable: [String] = []
        for (surface, rel, row) in drawers {
            let path = sourcesDir.appendingPathComponent(rel).path
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                unreadable.append(surface)
                continue
            }
            // 要求同时有**定义**和**装配**:只定义不装配等于没有。
            let defined = text.contains("private var \(row): some View")
            // 装配点:抽屉 body 里单独一行(前面只有缩进,后面直接换行;缩进随外面套了几层卡而变)。
            let mounted = text.range(of: "\n +\(row)\n", options: .regularExpression) != nil
            if !(defined && mounted) { missing.append("\(surface)(定义=\(defined) 装配=\(mounted))") }
        }
        expectEqual(unreadable, [], "抽屉重置闸: 四个抽屉的宿主文件都读得到(读不到 = 路径挪了)")
        expectEqual(missing, [],
                    "抽屉重置闸: 「歌词显示」四段的「全部设置」抽屉都要有重置那一行 —— 抽屉是键盘/VoiceOver 的全量兜底通路,工具栏那颗 Menu 不能算数")
    }

    // ---- 「全部设置」抽屉是工具栏浮层的镜像 ----
    //
    // 抽屉是键盘 / VoiceOver 的全量兜底通路:编辑台工具栏每个浮层里的项、舞台上的宽度条,抽屉里都得有。
    // 四段现在靠"浮层和抽屉调同一份行视图"做到这一点,但没有东西拦着下一次改动 —— 往浮层里直接加一行、
    // 或者新开一个浮层却没进抽屉,既不报错、也不影响鼠标用户。这里从源码读出每个浮层渲染的是哪份行视图,
    // 要求抽屉的 body 装配了同一份。新开浮层时它的内容也得是一份共享行视图(下面几条正则认的就是这个形状),
    // 认不出来会直接报出来。总开关不在此列:它常驻在编辑台下面那张卡上,不收进抽屉。
    do {
        let sourcesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        // 读源码并剥掉注释行,注释里提到的写法不该被当成装配。
        func code(_ rel: String) -> String {
            guard let text = try? String(contentsOfFile: sourcesDir.appendingPathComponent(rel).path, encoding: .utf8)
            else { return "" }
            return strippingCommentLines(text)
        }
        func captures(_ pattern: String, in text: String) -> [[String]] {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return [] }
            let ns = text as NSString
            return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
                (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
            }
        }
        // 枚举声明里独占一行的 `case xxx`(计算属性里的 `case .xxx:` 不算)。
        func enumCases(_ signature: String, in text: String) -> Set<String> {
            Set(captures(#"^\s*case (\w+)\s*$"#, in: sourceBody(signature, in: text)).map { $0[0] })
        }

        let overlayStage = code("lyrimuse/UI/OverlayEditorStage.swift")
        let overlayDrawerFile = code("lyrimuse/UI/OverlayAllSettingsDrawer.swift")
        let notchStage = notchStageSource { code("lyrimuse/UI/" + $0) }
        let menuBarStage = code("lyrimuse/UI/MenuBarEditorStage.swift")
        let settingsView = code("lyrimuse/SettingsView.swift")
        expectEqual([overlayStage, overlayDrawerFile, notchStage, menuBarStage, settingsView].filter(\.isEmpty).count, 0,
                    "抽屉镜像: 编辑台和抽屉的宿主文件都读得到(读不到 = 路径挪了)")

        // 悬浮歌词:popoverRows(for:) 的每个 case 直接是一份行视图(可以带只在编辑台用的参数,如「内容」的 showsRowSizes);
        // 抽屉 body 里装配的组是本文件的 private var,展开一层再找。
        let overlayStageCases = enumCases("private enum StagePopover: Hashable, CaseIterable {", in: overlayStage)
        let overlayRows = captures(#"case \.(\w+): (Overlay\w+SettingsRows)\([^)\n]*\)"#,
                                   in: sourceBody("private func popoverRows(for target: StagePopover) -> some View {", in: overlayStage))
        expectEqual(overlayStageCases.isEmpty, false, "抽屉镜像(悬浮歌词): 认得出浮层枚举")
        expectEqual(Set(overlayRows.map { $0[0] }), overlayStageCases,
                    "抽屉镜像(悬浮歌词): 每个浮层的内容都是一份共享行视图")
        var overlayDrawer = sourceBody("var body: some View {", in: overlayDrawerFile)
        for name in captures(#"private var (\w+): some View \{"#, in: overlayDrawerFile).map({ $0[0] })
        where overlayDrawer.range(of: #"\b\#(name)\b"#, options: .regularExpression) != nil {
            overlayDrawer += "\n" + sourceBody("private var \(name): some View {", in: overlayDrawerFile)
        }
        expectEqual(overlayRows.map { $0[1] }.filter { !overlayDrawer.contains("\($0)()") }, [],
                    "抽屉镜像(悬浮歌词): 浮层里的行视图抽屉都要装配")
        expectEqual(overlayDrawer.contains("in: OverlayEditorStage.widthRange"), true,
                    "抽屉镜像(悬浮歌词): 舞台上的宽度条在抽屉里有「宽度」一行(同一个区间)")

        // 灵动岛:popoverContent(for:) 的每个 case 是一个 NotchXxxPopover,它的 body 里是一份行视图;
        // 左右耳是同一份行视图带 side 参数,抽屉里两边都要有。
        let notchStageCases = enumCases("private enum StagePopover: String, Equatable {", in: notchStage)
        let notchCases = captures(#"case \.(\w+): (Notch\w+Popover)\((.*)$"#,
                                  in: sourceBody("private func popoverContent(for target: StagePopover) -> some View {", in: notchStage))
        expectEqual(notchStageCases.isEmpty, false, "抽屉镜像(灵动岛): 认得出浮层枚举")
        expectEqual(Set(notchCases.map { $0[0] }), notchStageCases,
                    "抽屉镜像(灵动岛): 每个浮层都是一个 NotchXxxPopover")
        let notchDrawerStruct = sourceBody("private struct NotchAllSettingsDrawer: View {", in: settingsView)
        let notchDrawer = sourceBody("var body: some View {", in: notchDrawerStruct)
        var notchMissing: [String] = []
        for c in notchCases {
            let popover = sourceBody("struct \(c[1]): View {", in: notchStage + "\n" + settingsView)
            guard let rows = captures(#"(Notch\w+SettingsRows)\("#, in: popover).first?[0] else {
                notchMissing.append("\(c[1]) 里认不出行视图")
                continue
            }
            let call = captures(#"side: \.(\w+)"#, in: c[2]).first.map { "\(rows)(side: .\($0[0]))" } ?? "\(rows)("
            if !notchDrawer.contains(call) { notchMissing.append(call) }
        }
        expectEqual(notchMissing, [], "抽屉镜像(灵动岛): 浮层里的行视图抽屉都要装配")
        // 「宽度」组只剩宽度、展开宽度两根滑杆(左右耳恒等宽,05 章决策 171)。
        let notchWidthCard = sourceBody("SettingsGroupCard(title: L10n.t(\"宽度\")) {", in: notchDrawer)
        expectEqual(sourceHas(notchWidthCard, "VStack(spacing: 0) {\nwidthRow\nCardDivider()\nexpandedWidthRow\n}"), true,
                    "抽屉镜像(灵动岛): 「宽度」组是宽度、展开宽度两根滑杆")
        expectEqual(captures(#"^\s*(widthRow|expandedWidthRow)\s*$"#, in: notchDrawer).map { $0[0] }.sorted(),
                    ["expandedWidthRow", "widthRow"],
                    "抽屉镜像(灵动岛): 舞台上双滑块宽度条的两只滑块,抽屉里各装配一行")
        expectEqual(notchDrawerStruct.contains("commitWidths(steady:") && notchDrawerStruct.contains("commitWidths(expanded:"), true,
                    "抽屉镜像(灵动岛): 抽屉那两行写回走编辑台同一个 commitWidths")

        // 菜单栏:MenuBarSettingsGroup.popoverContent() 的每个 case 是一个 MenuBarXxxPopover,它的 body 里是一份 MenuBarXxxRows。
        let menuBarGroup = sourceBody("enum MenuBarSettingsGroup: Equatable {", in: menuBarStage)
        let menuBarStageCases = enumCases("enum MenuBarSettingsGroup: Equatable {", in: menuBarStage)
        let menuBarCases = captures(#"case \.(\w+): (MenuBar\w+Popover)\(\)"#,
                                    in: sourceBody("func popoverContent() -> some View {", in: menuBarGroup))
        expectEqual(menuBarStageCases.isEmpty, false, "抽屉镜像(菜单栏): 认得出浮层枚举")
        expectEqual(Set(menuBarCases.map { $0[0] }), menuBarStageCases,
                    "抽屉镜像(菜单栏): 每个浮层都是一个 MenuBarXxxPopover")
        let menuBarDrawer = sourceBody("var body: some View {", in: sourceBody("struct MenuBarAllSettingsDrawer: View {", in: menuBarStage))
        var menuBarMissing: [String] = []
        for c in menuBarCases {
            guard let rows = captures(#"(MenuBar\w+Rows)\(\)"#, in: sourceBody("struct \(c[1]): View {", in: menuBarStage)).first?[0] else {
                menuBarMissing.append("\(c[1]) 里认不出行视图")
                continue
            }
            if !menuBarDrawer.contains("\(rows)()") { menuBarMissing.append(rows) }
        }
        expectEqual(menuBarMissing, [], "抽屉镜像(菜单栏): 浮层里的行视图抽屉都要装配")
        expectEqual(menuBarDrawer.contains("MenuBarWidthRow()"), true,
                    "抽屉镜像(菜单栏): 舞台上的「最大宽度」条在抽屉里有同一行")

        // 歌词窗口:浮层和抽屉都在 SettingsView 里,调的是同一组 lyricsWindowXxxRows。抽屉跟着预览的「完整 / 迷你」
        // 只装配那一套,跟工具栏同一个条件,这里只比"浮层里出现过的,抽屉里也出现过"。
        let lyricsWindowRows = #"(lyricsWindow\w+Rows(?:\(\.\w+\))?)"#
        let lyricsWindowPopover = sourceBody("private func lyricsWindowPopoverContent(_ item: LyricsWindowToolbarItem) -> some View {", in: settingsView)
        let lyricsWindowPopoverRows = Set(captures(lyricsWindowRows, in: lyricsWindowPopover).map { $0[0] })
        let lyricsWindowDrawerRows = Set(captures(lyricsWindowRows, in: sourceBody("LyricsWindowAllSettingsDrawer(groupNames: lyricsWindowDrawerGroupNames) {", in: settingsView)).map { $0[0] })
        expectEqual(Set(captures(#"case \.(\w+):"#, in: lyricsWindowPopover).map { $0[0] }),
                    enumCases("enum LyricsWindowToolbarItem: Equatable {", in: settingsView),
                    "抽屉镜像(歌词窗口): 每个工具栏入口都有浮层内容")
        expectEqual(lyricsWindowPopoverRows.isEmpty, false, "抽屉镜像(歌词窗口): 认得出浮层里的行(认不出 = 写法变了,先改这条正则)")
        expectEqual(lyricsWindowPopoverRows.subtracting(lyricsWindowDrawerRows).sorted(), [],
                    "抽屉镜像(歌词窗口): 浮层里的行抽屉都要装配")

        // 触控栏:工具栏、浮层、抽屉都在 TouchBarSettingsRows.swift,每个工具栏入口的浮层是一份 TouchBarXxxRows,抽屉装配同一组。
        let touchBarFile = code("lyrimuse/UI/TouchBarSettingsRows.swift")
        expectEqual(touchBarFile.isEmpty, false, "抽屉镜像(触控栏): 宿主文件读得到(读不到 = 路径挪了)")
        let touchBarGroups = enumCases("enum TouchBarSettingsGroup: CaseIterable {", in: touchBarFile)
        let touchBarPopovers = captures(#"case \.(\w+): SettingsPopoverShell\([^\n]*\{ (TouchBar\w+Rows)\(\) \}"#,
                                        in: sourceBody("func popoverContent() -> some View {", in: touchBarFile))
        expectEqual(touchBarGroups.isEmpty, false, "抽屉镜像(触控栏): 认得出工具栏入口的枚举")
        expectEqual(Set(touchBarPopovers.map { $0[0] }), touchBarGroups,
                    "抽屉镜像(触控栏): 每个工具栏入口的浮层都是一份 TouchBarXxxRows")
        let touchBarDrawer = sourceBody("var body: some View {", in: sourceBody("struct TouchBarAllSettingsDrawer: View {", in: touchBarFile))
        expectEqual(touchBarPopovers.map { $0[1] }.filter { !touchBarDrawer.contains("\($0)()") }, [],
                    "抽屉镜像(触控栏): 浮层里的行视图抽屉都要装配")
    }

    // ---- 设置窗口是全部配置的兜底入口(14 章决策 239) ----
    //
    // 设置窗口外面能改配置的地方(菜单栏面板与快捷设置、状态菜单、各窗口里的按钮和右键菜单、快捷指令、网页歌词、引导页),
    // 改的每一个 AppSettings 键,设置窗口里都得有写它的控件:「歌词显示」四段落在各自的「全部设置」抽屉(抽屉镜像那条守着
    // 浮层 → 抽屉),别的页就是那一页本身。只在窗口里能切、设置页找不到的配置,键盘 / VoiceOver 用户和忘了按钮在哪的人都没法改。
    // 新开一处能改配置的界面,把文件加进 surfaces;刻意不进设置窗口的键写进 exempt 并写明理由。
    do {
        let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func code(_ rel: String) -> String? {
            guard let text = try? String(contentsOf: appDir.appendingPathComponent(rel), encoding: .utf8) else { return nil }
            return strippingCommentLines(text)
        }
        func matches(_ pattern: String, in text: String) -> [String] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            let ns = text as NSString
            return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
        }
        let surfaces = [
            "MenuBar/MenuBarPanel.swift", "MenuBar/MenuBarPanelQuickSettings.swift", "MenuBar/MenuBarStatusMenu.swift",
            "Settings/LyrimuseActionRunner.swift", "TouchBar/TouchBarLyricsController.swift",
            "UI/LyricsOverlayWindowController.swift", "UI/OverlayQuickSettingsMenu.swift", "UI/LyricsWindowView.swift",
            "UI/NotchLyricsWindowController.swift", "UI/NotchLyricsView+Expanded.swift",
            "WebLyrics/WebLyricsScreen.swift", "OnboardingView.swift",
        ]
        // 不算设置窗口的:模型本身、调试深链。
        let notSettingsWindow: Set<String> = [
            "Settings/AppSettings.swift", "Settings/AppSettings+Telemetry.swift", "Settings/AppSettingsMirror.swift",
            "Settings/DebugDeepLinks.swift",
        ]
        let exempt: [String: String] = [
            "classicOverlayEnabled": "总开关只经 LyricsOverlayWindowController.setVisible 落盘,设置页那张开关卡调的就是它",
            "notchOverlayEnabled": "总开关只经 NotchLyricsWindowController.setVisible 落盘,设置页那张开关卡调的就是它",
            "hasCompletedOnboarding": "引导走没走完的标记,不是配置",
        ]
        let settingsText = code("Settings/AppSettings.swift") ?? ""
        let keys = Set(matches(#"@Published (?:private\(set\) )?var (\w+)"#, in: settingsText))
        // AppSettings 里带 set 的组合属性(如 lyricsWindowListTuning):写它就是写它 set 里赋值的那几个键。
        var composite: [String: Set<String>] = [:]
        for name in matches(#"\n    var (\w+): [^{\n]+\{\n\s*get \{"#, in: settingsText) {
            let setter = sourceBody("set {", in: sourceBody("var \(name):", in: settingsText))
            let written = Set(matches(#"(\w+) = "#, in: setter)).intersection(keys)
            if !written.isEmpty { composite[name] = written }
        }
        let direct = [#"AppSettings\.shared\.(\w+)\s*(?:=(?!=)|\.toggle\()"#, #"\bsettings\.(\w+)\s*(?:=(?!=)|\.toggle\()"#,
                      #"\$settings\.(\w+)"#, #"\bs\.(\w+)\s*(?:=(?!=)|\.toggle\()"#]
        func writes(_ text: String, keyPaths: Bool) -> Set<String> {
            var out = Set(direct.flatMap { matches($0, in: text) })
            if keyPaths { out.formUnion(matches(#"\\(?:AppSettings)?\.(\w+)"#, in: text)) }
            for (name, written) in composite where sourceBytes(text, contain: "." + name)
                && text.range(of: #"\.\#(name)\b[^\n=]*=(?!=)"#, options: .regularExpression) != nil {
                out.formUnion(written)
            }
            return out.intersection(keys)
        }
        var outside: [String: [String]] = [:]
        var unreadable: [String] = []
        for rel in surfaces {
            guard let text = code(rel) else { unreadable.append(rel); continue }
            for key in writes(text, keyPaths: false) { outside[key, default: []].append(rel) }
        }
        var inside = Set<String>()
        let enumerator = FileManager.default.enumerator(at: appDir, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let rel = String(url.path.dropFirst(appDir.path.count + 1))
            guard !surfaces.contains(rel), !notSettingsWindow.contains(rel), var text = code(rel) else { continue }
            // 「恢复默认」只把键写回默认值,不算能调。
            while let hit = text.range(of: #"static func restore(?:Defaults|TextAndColors)\("#, options: .regularExpression) {
                let body = sourceBody(String(text[hit]), in: text)
                guard !body.isEmpty else { break }
                text = text.replacingOccurrences(of: body, with: "")
            }
            inside.formUnion(writes(text, keyPaths: true))
        }
        expectEqual(unreadable, [], "设置窗口兜底: 外面那几处界面的文件都读得到(读不到 = 挪了,改 surfaces)")
        expectEqual(keys.count > 200 && outside.count > 30 && composite["lyricsWindowListTuning"]?.contains("lyricsWindowFontScalePercent") == true,
                    true, "设置窗口兜底: 认得出设置键、外面的写入点和组合属性(认不出 = 写法变了,先改这里的正则)")
        let missing = outside.keys.filter { !inside.contains($0) && exempt[$0] == nil }.sorted()
            .map { "\($0) @ \(outside[$0]!.sorted().joined(separator: ","))" }
        expectEqual(missing, [], "设置窗口兜底: 设置窗口外能改的配置,设置窗口里都要有写它的控件(「歌词显示」四段在「全部设置」抽屉)")
        expectEqual(exempt.keys.filter { outside[$0] == nil || inside.contains($0) }.sorted(), [],
                    "设置窗口兜底: 豁免名单里的键都还只在外面写(进了设置窗口就从名单里删掉)")
    }

    // ---- 编辑台工具栏第二行的对齐占位(菜单栏)与按内容分宽(灵动岛) ----
    //
    // 按钮宽度是**一行之内平分**出来的,第一行末尾那颗「重置 ▾」占掉的一截就是两行错位的全部原因
    // (机制、代价与离屏实测见 `EditorToolbarResetReserve` 头注)。占位漏掉既不报错也不影响功能,
    // 只会让两行按钮重新错开一截 —— 正是那种下次重排工具栏时会被顺手删掉、且没人看得出来的东西。
    // 悬浮歌词不在这里:它第二行五颗、第一行三颗,本来对不成列,放了占位只会把五颗的摘要一起压成「…」(19 章决策 19)。
    // 菜单栏第二行两颗、第一行三颗,第二行再补一颗隐藏副本凑成同列数。悬浮歌词、灵动岛两行都按内容分宽,不对列(04 章决策 80)。
    do {
        let sourcesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let notch = try? String(contentsOfFile: sourcesDir.appendingPathComponent("lyrimuse/UI/NotchEditorStage.swift").path, encoding: .utf8)
        let menuBar = try? String(contentsOfFile: sourcesDir.appendingPathComponent("lyrimuse/UI/MenuBarEditorStage.swift").path, encoding: .utf8)
        let overlay = try? String(contentsOfFile: sourcesDir.appendingPathComponent("lyrimuse/UI/OverlayEditorStage.swift").path, encoding: .utf8)
        expectEqual(notch != nil && menuBar != nil && overlay != nil, true, "工具栏对齐闸: 三段编辑台的文件都读得到(读不到 = 路径挪了)")
        // 两行按内容分宽(摘要长短差得多,等分时短的也陪着被截),不放占位、不跟上一行对列;每颗按钮挂上摘要能让多少宽,
        // 漏了那颗就不压、亏空全给别的。
        for (name, file) in [("灵动岛", notch), ("悬浮歌词", overlay)] {
            expectEqual(file.map { sourceHas($0, "private var toolbar: some View {\nHStack(spacing: 8) {\nEditorToolbarContentWidthRow(spacing: 8) {")
                                    && sourceHas($0, "private var toolbarRow2: some View {\nEditorToolbarContentWidthRow(spacing: 8) {")
                                    && sourceHas($0, "fitsContent: true)")
                                    && sourceHas($0, "EditorToolbarHeldSummary(summary: summary) { measured in")
                                    && sourceHas($0, "summary: summary, detail: detail, fitsContent: true)\n.measuring(measured)")
                                    && !$0.contains("EditorToolbarResetReserve()") }, true,
                        "工具栏分宽: \(name)两行按内容分宽,标签报文字本身的宽,按钮经 EditorToolbarHeldSummary 挂摘要可让宽度,不放「重置 ▾」占位")
        }
        expectEqual(menuBar.map { $0.contains("EditorToolbarResetReserve()") && $0.contains("toolbarGhostButton(icon:") }, true,
                    "工具栏对齐闸: 菜单栏工具栏第二行末尾要有第一行第三颗的隐藏副本和 EditorToolbarResetReserve(),否则两颗比上面宽一截")
    }

    // ---- 液态玻璃门控(AGENTS.md「分层边界」成文的那条)----
    //
    // 部署目标 macOS 14、CI 跑 macos-26:没 #available 门控的 .glassEffect / .glass / GlassEffectContainer
    // 在 CI 编得过、在用户机器上启动即崩,编译器不会替你拦。规则是玻璃只经 SettingsDesignSystem 的入口
    // (展示面自己套时同样门控,现有唯一例外 LyricsOverlayView),这里把它做成机械闸:扫 App target 全部
    // 源文件的**非注释行**,这些 API 的调用点只允许出现在白名单文件里,且用到的文件必须含那句 #available。
    // 文本级检查,不是类型级:它拦的是"新开一个文件直接写玻璃"这种最常见的漏法,不是所有漏法。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        // SwiftUI 的修饰符 / 容器 / 按钮样式(`.glass` 与带参数的 `.glass(.clear)` 两种写法),加上 AppKit 的 NSGlassEffectView
        // 一族。自家的 `.glassIcon()` / `.glassListRow` 样式名不含这些片段,不会误中。
        let glassAPIs = ["glassEffect(", "glassEffectID(", "glassEffectTransition(", "glassEffectUnion(",
                         "GlassEffectContainer(", ".glassProminent", "buttonStyle(.glass)", "buttonStyle(.glass(",
                         "NSGlassEffectView", "NSGlassEffectContainerView"]
        for sample in [".buttonStyle(.glass(.clear))", "let host = NSGlassEffectView()", "NSGlassEffectContainerView(frame: .zero)"] {
            expectEqual(glassAPIs.contains(where: { sample.contains($0) }), true, "玻璃门控: 扫描清单认得 \(sample)")
        }
        for sample in [".buttonStyle(.glassIcon())", ".buttonStyle(.glassListRow)"] {
            expectEqual(glassAPIs.contains(where: { sample.contains($0) }), false, "玻璃门控: 自家样式 \(sample) 不算玻璃 API")
        }
        let allowed: Set<String> = ["Settings/SettingsDesignSystem.swift", "UI/LyricsOverlayView.swift"]
        var offenders: [String] = []
        var filesUsingGlass: Set<String> = []
        var missingGate: [String] = []
        var scanned = 0
        if let files = FileManager.default.enumerator(at: appSources, includingPropertiesForKeys: nil) {
            for case let url as URL in files where url.pathExtension == "swift" {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                scanned += 1
                // 整个文件一个 API 都没有就不用逐行切。
                guard glassAPIs.contains(where: { sourceBytes(text, contain: $0) }) else { continue }
                let rel = url.path.replacingOccurrences(of: appSources.path + "/", with: "")
                var uses = false
                for (index, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    let line = String(raw).trimmingCharacters(in: .whitespaces)
                    if line.hasPrefix("//") { continue }
                    guard glassAPIs.contains(where: { line.contains($0) }) else { continue }
                    uses = true
                    if !allowed.contains(rel) { offenders.append("\(rel):\(index + 1)") }
                }
                if uses {
                    filesUsingGlass.insert(rel)
                    if !text.contains("#available(macOS 26.0, *)") { missingGate.append(rel) }
                }
            }
        }
        expectEqual(scanned > 50, true, "玻璃门控: 扫到了 App target 的源文件(守卫自身没跑空)")
        expectEqual(offenders.sorted(), [],
                    "玻璃门控: 液态玻璃 API 只准出现在 SettingsDesignSystem / LyricsOverlayView 里,别处走设计系统的入口(AGENTS.md「分层边界」)")
        expectEqual(missingGate.sorted(), [],
                    "玻璃门控: 用了 macOS 26 API 的文件必须有 #available(macOS 26.0, *) —— CI 在 macos-26 上编得过,用户的 macOS 14 上会崩")
        expectEqual(filesUsingGlass.contains("Settings/SettingsDesignSystem.swift"), true,
                    "玻璃门控: 设计系统那份入口还在(没扫到说明扫描本身失效了)")
        if let designSystem = try? String(contentsOf: appSources.appendingPathComponent("Settings/SettingsDesignSystem.swift"), encoding: .utf8) {
            for entry in ["func settingsCardBackground(", "func settingsGlassButtons(", "func settingsProminentGlassButton(",
                          "func clearGlassCapsule(", "struct SettingsGlassContainer"] {
                expectEqual(designSystem.contains(entry), true, "玻璃门控: AGENTS.md 点名的入口 \(entry) 还在设计系统里")
            }
        } else {
            expectEqual(true, false, "玻璃门控: 读不到 SettingsDesignSystem.swift(路径挪了?)")
        }

        // ⑯ **「开机启动」这个开关不准碰 launchctl、不准起任何进程**(同一个
        //    「点一下就闪退」修了三次才收口)。
        //
        // 两个方向各有一个坑,而且**都不产生 crash report**,极难查:
        //   · 关:`launchctl bootout gui/<uid>/me.yudaotor.lyrimuse` —— App 本身就是那个
        //     job(当年 build.sh 装完走 bootstrap+kickstart,开机自启同理),等于让 launchd 给
        //     自己发一记 SIGTERM(日志里是 signal(2) SIGTERM(15))。
        //   · 开:`launchctl bootstrap` + plist 里的 RunAtLoad=true —— 当场再起一个
        //     lyrimuse,老进程让位退出(日志里是 `Process exited: voluntary`,新进程在
        //     **同一秒**启动)。
        //
        // 「开机启动」改成系统登录项(SMAppService.mainApp,进程内 API,只改注册
        // 状态、不起不杀进程),旧 plist 只剩"启动时删掉"这一件事 —— 这条闸的形状不变:这个
        // 文件里不准出现 launchctl,也不准起子进程。
        if let loginItem = try? String(
            contentsOf: appSources.appendingPathComponent("Settings/LoginItemManager.swift"),
            encoding: .utf8) {
            let offenders = loginItem.split(separator: "\n", omittingEmptySubsequences: false)
                .enumerated()
                .filter { _, raw in
                    let line = String(raw).trimmingCharacters(in: .whitespaces)
                    guard !line.hasPrefix("//"), !line.hasPrefix("///") else { return false }
                    return line.contains("launchctl") || line.contains("Process()")
                }
                .map { "LoginItemManager.swift:\($0.offset + 1)" }
            expectEqual(offenders, [],
                        "开关不起进程: LoginItemManager 只准走 SMAppService / 删旧 plist —— 出现 launchctl 或起子进程,就是「点一下开机启动就闪退」那个 bug 的形状")
        } else {
            expectEqual(true, false, "开关不起进程: 读不到 LoginItemManager.swift(路径挪了?)")
        }
    }

    // ---- 原生控件闸(AGENTS.md「设置及相关界面的改动优先用液态玻璃」那条)----
    //
    // 设置、歌词管理、引导、菜单栏面板里的下拉 / 分段 / 菜单都已换成设计系统的玻璃件,这里拦新写的原生控件:
    // App target 的非注释行里不许有 `.pickerStyle(.menu)` / `.pickerStyle(.segmented)` / `.buttonStyle(.bordered)`
    // (旧系统的回退只在 SettingsDesignSystem 里);`.menuStyle(.borderlessButton)` 必须在随后几行里套上
    // `settingsGlassMenu()` / `settingsGlassMenuCapsule()`。确要原生控件时先在设计系统里加一个玻璃件。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        let banned = [".pickerStyle(.menu)", ".pickerStyle(.segmented)", ".buttonStyle(.bordered)"]
        let menuStyle = ".menuStyle(.borderlessButton)"
        var offenders: [String] = []
        var scanned = 0
        if let files = FileManager.default.enumerator(at: appSources, includingPropertiesForKeys: nil) {
            for case let url as URL in files where url.pathExtension == "swift" {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                scanned += 1
                let rel = url.path.replacingOccurrences(of: appSources.path + "/", with: "")
                if rel == "Settings/SettingsDesignSystem.swift" { continue }
                guard (banned + [menuStyle]).contains(where: { sourceBytes(text, contain: $0) }) else { continue }
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { String($0).trimmingCharacters(in: .whitespaces) }
                for (index, line) in lines.enumerated() where !line.hasPrefix("//") {
                    if banned.contains(where: { line.contains($0) }) { offenders.append("\(rel):\(index + 1)") }
                    if line.contains(menuStyle) {
                        let following = lines[(index + 1)..<min(index + 9, lines.count)]
                        if !following.contains(where: { $0.contains("settingsGlassMenu") }) {
                            offenders.append("\(rel):\(index + 1)")
                        }
                    }
                }
            }
        }
        expectEqual(scanned > 50, true, "原生控件闸: 扫到了 App target 的源文件(守卫自身没跑空)")
        expectEqual(offenders.sorted(), [],
                    "原生控件闸: 下拉用 SettingsGlassMenuPicker、几选一用 SettingsGlassTabPicker、按钮用 settingsGlassButtons,菜单套 settingsGlassMenu / settingsGlassMenuCapsule(AGENTS.md「设置及相关界面的改动优先用液态玻璃」)")
    }

    // ---- 玻璃控件闸(同上那条规则,14 章决策 331)----
    //
    // 上面只拦明写的原生样式;一个样式都没落到身上的 Button / Picker / Menu 走系统默认,macOS 26 上画成灰色平底按钮。
    // 判法和例外表见 GlassControlGate.swift 头注:自己或外围容器挂了样式、在系统菜单类闭包里、放进自带玻璃的插槽,
    // 都没有时追到函数 / body 的每个调用点。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        let files = GlassControlGate.load(appSources: appSources)
        let result = GlassControlGate.scan(files: files)
        expectEqual(result.scanned > 50, true, "玻璃控件闸: 扫到了 App target 的源文件(守卫自身没跑空)")
        expectEqual(result.glassModifiers.contains("SettingsGlassButtons") && !result.slots.isEmpty, true,
                    "玻璃控件闸: 认得出玻璃修饰和自带玻璃的插槽(认不出时整套判断都会偏)")
        expectEqual(result.offenders, [],
                    "玻璃控件闸: 这些控件没有任何样式,按钮挂 settingsGlassButtons()(sheet 里传 inSheet: true,提交动作用 settingsProminentGlassButton)、下拉用 SettingsGlassMenuPicker;确要系统样子的进 GlassControlGate.exceptions 并写明理由")

        // ---- 控件名字闸(14 章决策 401)----
        // 判法和例外表见 ControlNameGate.swift 头注。用同一份读好的源码。
        let named = ControlNameGate.offenders(in: files)
        expectEqual(named.checked > 200, true, "控件名字闸: 扫到了开关、滑杆和按钮(守卫自身没跑空)")
        expectEqual(named.offenders, [],
                    "控件名字闸: 这些控件读屏念不出名字,开关用 SettingsSwitch、滑杆用 SteppedSlider(名字取所在那一行的标题),只有图标的按钮挂 iconButtonName(_:),输入框挂 namedForAccessibility(_:),文字旁边的装饰图标挂 accessibilityHidden(true)")
        for exception in ControlNameGate.exceptions {
            expectEqual(files.contains { $0.rel == exception.file && String(decoding: $0.raw, as: UTF8.self).contains(exception.lineContains) },
                        true, "控件名字闸: 例外还在用(\(exception.file)),不在了就从表里删掉")
        }
        let values = ControlNameGate.unnamedValueControls(in: files.map { String(decoding: $0.raw, as: UTF8.self) })
        expectEqual(values.checked > 15, true, "控件名字闸: 扫到了共用的取值控件(守卫自身没跑空)")
        expectEqual(values.offenders, [],
                    "控件名字闸: 这些共用的取值控件没取所在那一行的标题,一排按钮的挂 namedGroupForAccessibility(),写着当前值的下拉挂 namedValueForAccessibility(_:)")
        let control = "struct Tabs<T: Hashable>: View {\n@Binding var selection: T\nvar body: some View { HStack {} }\n}"
        expectEqual([control, control.replacingOccurrences(of: "HStack {}", with: "HStack {}.namedGroupForAccessibility()"),
                     control.replacingOccurrences(of: "HStack {}", with: "SettingsSwitch(isOn: $on)")].map { ControlNameGate.unnamedValueControls(in: [$0]).offenders },
                    [["Tabs"], [], []], "控件名字闸(判法): 几选一没取行标题的抓得到,取了的、转手交给取了的不算")
        func offendersOf(_ code: String) -> Int {
            ControlNameGate.offenders(in: [GlassControlGate.SourceFile(rel: "x.swift", raw: [UInt8](code.utf8))]).offenders.count
        }
        let icon = "Button { go() } label: { Image(systemName: \"plus\") }"
        for (code, count, what) in [
            ("Toggle(\"\", isOn: $on).labelsHidden()", 1, "空标题的开关没名字"),
            ("Toggle(\"\", isOn: $on).labelsHidden().accessibilityLabel(title)", 0, "空标题的开关自己给了名字"),
            ("Toggle(L10n.t(\"自动\"), isOn: $on)", 0, "带标题的开关"),
            ("Slider(value: $v, in: 0...1) { _ in }.controlSize(.small)", 1, "原生滑杆没名字"),
            (icon + ".buttonStyle(.plain).help(tip)", 1, "图标按钮只有提示"),
            (icon + ".buttonStyle(.plain).iconButtonName(tip)", 0, "图标按钮有名字"),
            ("Button(action: go) { HStack { Image(systemName: \"plus\"); Text(name) } }", 0, "按钮里有文字"),
            ("Menu { " + icon + " } label: { Text(name) }", 0, "菜单项由系统画"),
            ("Button(action: go) { Text(Image(systemName: \"plus\")) }.help(tip)", 1, "图标包在 Text 里的按钮只有提示"),
            ("TextField(L10n.t(\"搜索\"), text: $q).textFieldStyle(.plain)", 1, "标题当占位的输入框没名字"),
            ("TextField(L10n.t(\"搜索\"), text: $q).namedForAccessibility(L10n.t(\"搜索\"))", 0, "标题当占位的输入框给了名字"),
            ("HStack { Image(systemName: \"clock\").font(.body)\nText(name) }", 1, "文字旁边的裸图标"),
            ("HStack { if on { Image(systemName: \"clock\") }\nText(name) }", 1, "文字旁边、包在 if 里的裸图标"),
            ("HStack { if let icon { Image(systemName: icon) }\nText(name) }", 1, "包在 if let icon 里的不当成 icon: 闭包"),
            ("Row(title: name, icon: { Image(systemName: \"clock\") }) { Text(name) }.help(tip)", 0, "icon: 闭包里的图标"),
            ("HStack { Image(systemName: \"clock\")\nTextField(\"\", text: $q).namedForAccessibility(name) }", 1, "输入框旁边的裸图标"),
            ("HStack { Image(systemName: \"clock\").accessibilityHidden(true)\nText(name) }", 0, "文字旁边的图标藏好了"),
            ("HStack { Image(systemName: \"clock\")\nText(name) }.accessibilityElement(children: .combine)", 0, "整行合成一个元素"),
            ("Button(action: go) { HStack { Image(systemName: \"clock\")\nText(name) } }", 0, "按钮里的图标随按钮"),
        ] {
            expectEqual(offendersOf(code), count, "控件名字闸(判法): \(what)")
        }
    }

    // ---- sheet 里强调玻璃按钮的形状(14 章决策 331)----
    //
    // sheet 里 `settingsGlassButtons(inSheet: true)` 画成胶囊,常规尺寸的 .glassProminent 默认圆角矩形:
    // 强调按钮前 15 行内有 sheet 玻璃按钮时(同一排的取消 / 次要按钮),它得传 `inSheet: true` 换成胶囊。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        let prominent = ".settingsProminentGlassButton("
        let sheetGlass = "settingsGlassButtons(inSheet: true)"
        func offendingLines(_ lines: [String]) -> [Int] {
            lines.indices.filter { i in
                lines[i].contains(prominent) && !lines[i].contains("inSheet: true")
                    && lines[max(0, i - 15)..<i].contains { $0.contains(sheetGlass) }
            }
        }
        let bad = ["Button(\"取消\") {}", ".settingsGlassButtons(inSheet: true)", "Button(\"保存\") {}",
                   ".settingsProminentGlassButton(tint: .accentColor)"]
        let good = bad.dropLast() + [".settingsProminentGlassButton(tint: .accentColor, inSheet: true)"]
        expectEqual(offendingLines(bad), [3], "sheet 强调按钮形状: 挨着 sheet 胶囊按钮、没传 inSheet 的判出来")
        expectEqual(offendingLines(Array(good)), [], "sheet 强调按钮形状: 传了 inSheet 的放过")
        var offenders: [String] = []
        var sheetSites = 0
        if let files = FileManager.default.enumerator(at: appSources, includingPropertiesForKeys: nil) {
            for case let url as URL in files where url.pathExtension == "swift" && url.lastPathComponent != "SettingsDesignSystem.swift" {
                guard let text = try? String(contentsOf: url, encoding: .utf8),
                      sourceBytes(text, contain: prominent), sourceBytes(text, contain: sheetGlass) else { continue }
                let rel = url.path.replacingOccurrences(of: appSources.path + "/", with: "")
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                sheetSites += lines.filter { $0.contains(prominent) && $0.contains("inSheet: true") }.count
                offenders += offendingLines(lines).map { "\(rel):\($0 + 1)" }
            }
        }
        expectEqual(sheetSites >= 3, true, "sheet 强调按钮形状: 扫到了 sheet 里的强调按钮(守卫自身没跑空)")
        expectEqual(offenders.sorted(), [],
                    "sheet 强调按钮形状: 跟 settingsGlassButtons(inSheet: true) 并排的强调按钮写 settingsProminentGlassButton(tint:, inSheet: true)")
    }

    // ---- 从不激活的面板里的强调按钮(07 章决策 249)----
    //
    // 迷你歌词窗口、菜单栏图标位置提示从不激活,`.glassProminent` 在里面恒是灰的、像禁用。入口那一支要同时换成
    // .borderedProminent 和激活状态的环境值,而且排在玻璃那一支前面;这两份视图里的强调按钮都得传 `inInactivePanel: true`。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String {
            (try? String(contentsOf: appSources.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let prominentBody = sourceBody("private struct SettingsProminentGlassButton: ViewModifier {", in: read("Settings/SettingsDesignSystem.swift"))
        expectEqual(sourceHas(strippingCommentLines(prominentBody),
                              "func body(content: Content) -> some View { if inInactivePanel { content.buttonStyle(.borderedProminent).tint(tint).environment(\\.controlActiveState, .key) } else if #available(macOS 26.0, *), !glassDisabled {"),
                    true, "不激活面板强调按钮: 入口走 .borderedProminent 加激活状态,两样都在、排在玻璃那一支前面")
        for (rel, count) in [("UI/MiniIdleStandby.swift", 2), ("MenuBar/MenuBarPositionHint.swift", 1)] {
            let text = read(rel)
            expectEqual([sourceCount(text, ".settingsProminentGlassButton("),
                         sourceCount(text, ".settingsProminentGlassButton(tint: .accentColor, inInactivePanel: true)")], [count, count],
                        "不激活面板强调按钮: \(rel) 里每颗强调按钮都传 inInactivePanel: true")
        }
        expectEqual(sourceHas(read("UI/MiniIdleStandby.swift"), "button.settingsGlassButtons().environment(\\.controlActiveState, .key)"), true,
                    "不激活面板强调按钮: 迷你停播页的普通「打开」也按激活状态画,字不发灰")
    }

    // ---- glassRow 标签边距(14 章决策 325)----
    //
    // `.glassRow` 的淡底按标签往里收 4pt:行内边距写在 Button 外面时,标签只有字那么高,悬停淡底只剩一条扁横条。
    // 每处 `.buttonStyle(.glassRow)` 的 Button,标签收尾那几行修饰符里必须有 `.padding(.vertical`。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        let style = ".buttonStyle(.glassRow)"
        /// 从 `.buttonStyle(.glassRow)` 往上找标签的收尾 `}`,看它前面最近 6 行代码里有没有上下边距。
        func labelPadded(_ lines: [String], styleLine: Int) -> Bool {
            var i = styleLine - 1
            while i >= 0, lines[i] != "}" { i -= 1 }
            guard i > 0 else { return false }
            let tail = lines[..<i].reversed().filter { !$0.isEmpty && !$0.hasPrefix("//") }.prefix(6)
            return tail.contains { $0.hasPrefix(".padding(.vertical") }
        }
        let bad = ["Button {", "} label: {", "Text(\"x\")", ".padding(.horizontal, 14)", ".padding(.top, 12)",
                   ".contentShape(Rectangle())", "}", style]
        let good = ["Button {", "} label: {", "Text(\"x\")", ".padding(.vertical, 12)", ".contentShape(Rectangle())", "}", style]
        expectEqual(labelPadded(bad, styleLine: bad.count - 1), false, "glassRow 标签边距: 只有上边距的标签判成没垫")
        expectEqual(labelPadded(good, styleLine: good.count - 1), true, "glassRow 标签边距: 标签里垫了上下边距判成垫了")
        var offenders: [String] = []
        var sites = 0
        if let files = FileManager.default.enumerator(at: appSources, includingPropertiesForKeys: nil) {
            for case let url as URL in files where url.pathExtension == "swift" {
                guard let text = try? String(contentsOf: url, encoding: .utf8), sourceBytes(text, contain: style) else { continue }
                let rel = url.path.replacingOccurrences(of: appSources.path + "/", with: "")
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { String($0).trimmingCharacters(in: .whitespaces) }
                for (index, line) in lines.enumerated() where line == style {
                    sites += 1
                    if !labelPadded(lines, styleLine: index) { offenders.append("\(rel):\(index + 1)") }
                }
            }
        }
        expectEqual(sites >= 8, true, "glassRow 标签边距: 扫到了各处 .glassRow(守卫自身没跑空)")
        expectEqual(offenders.sorted(), [],
                    "glassRow 标签边距: 行内上下边距写进 Button 的标签里(标签收尾的 .padding(.vertical, …)),别写在 Button 外面")
    }

    // ---- 玻璃输入框(AGENTS.md「设置及相关界面的改动优先用液态玻璃」那条,14 章决策 289)----
    //
    // 设置及相关界面里卡片、面板、浮层中的单行输入框都套 `settingsGlassTextField`:App target 里不许再写原生描边
    // `.textFieldStyle(.roundedBorder)`(歌词编辑表里时间戳那一格的行内编辑例外);下面这些文件各有几处输入框就有几处玻璃。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func text(_ rel: String) -> String {
            (try? String(contentsOf: appSources.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let roundedAllowed = ["LyricsManager/LyricsManagerParts.swift": 1]
        var offenders: [String] = []
        var scanned = 0
        if let files = FileManager.default.enumerator(at: appSources, includingPropertiesForKeys: nil) {
            for case let url as URL in files where url.pathExtension == "swift" {
                guard let source = try? String(contentsOf: url, encoding: .utf8) else { continue }
                scanned += 1
                guard sourceBytes(source, contain: ".textFieldStyle(.roundedBorder)") else { continue }
                let rel = url.path.replacingOccurrences(of: appSources.path + "/", with: "")
                let count = source.split(separator: "\n").filter {
                    !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") && $0.contains(".textFieldStyle(.roundedBorder)")
                }.count
                if count != roundedAllowed[rel] { offenders.append("\(rel): \(count)") }
            }
        }
        expectEqual(scanned > 50, true, "玻璃输入框: 扫到了 App target 的源文件(守卫自身没跑空)")
        expectEqual(offenders.sorted(), [], "玻璃输入框: 原生描边输入框只留歌词编辑表的时间戳格")
        let expected = [
            "AccountLinkingTab.swift": 6, "LastfmStatsSection.swift": 1, "Settings/WebLyricsSettingsCard.swift": 1,
            "Settings/NetworkProxyServerRow.swift": 1, "Settings/NotificationChannelsSection.swift": 4,
            "UI/PresetLibrarySection.swift": 1, "UI/AppColorPicker.swift": 1,
            "LyricsManager/LyricsImportLibrary.swift": 1, "LyricsManager/LyricsManagerParts.swift": 1,
        ]
        for (rel, count) in expected.sorted(by: { $0.key < $1.key }) {
            expectEqual(sourceCount(text(rel), ".settingsGlassTextField("), count, "玻璃输入框: \(rel) 的输入框都套玻璃")
        }
        expectEqual(sourceCount(text("Settings/NotificationChannelsSection.swift"), ".settingsGlassTextField(inSheet: true"), 4,
                    "玻璃输入框: 推送渠道面板在 sheet 里,画替身")
        expectEqual(sourceHas(text("LyricsManager/LyricsImportLibrary.swift"), ".settingsGlassTextField(inSheet: true)"), true,
                    "玻璃输入框: 导入库在 sheet 里,画替身")
        for rel in ["Settings/WebLyricsSettingsCard.swift", "Settings/NetworkProxyServerRow.swift"] {
            expectEqual(sourceHas(text(rel), ".focused($focused) .controlSize(.small) .settingsGlassTextField(focused: focused")
                            && !text(rel).contains("settingsSearchFieldBackground"), true,
                        "玻璃输入框: \(rel) 换成小号玻璃输入框,焦点描边跟自己的焦点状态走")
        }
        let picker = text("UI/AppColorPicker.swift")
        let hexField = sourceBody("private struct AppColorPickerHexField: View {", in: picker)
        expectEqual(sourceBody("struct AppColorPicker: View {", in: picker).contains("@FocusState"), false,
                    "玻璃输入框: 取色器的焦点状态不声明在弹出浮层的那一层(浮层里的框绑不上)")
        expectEqual(sourceHas(hexField, "@FocusState private var focused: Bool") && sourceHas(hexField, ".focused($focused)")
                        && sourceHas(hexField, ".settingsGlassTextField(focused: focused)"), true,
                    "玻璃输入框: 取色器十六进制框的焦点状态声明在浮层内容里,描边跟着它走")
        let field = sourceBody("private struct SettingsGlassTextField: ViewModifier {", in: text("Settings/SettingsDesignSystem.swift"))
        expectEqual(sourceHas(field, "let focused: Bool?") && sourceHas(field, "@FocusState private var ownFocus: Bool")
                        && sourceHas(field, "if focused == nil { content.focused($ownFocus) } else { content }")
                        && sourceHas(field, "let isFocused = focused ?? ownFocus"), true,
                    "玻璃输入框: 调用方不传焦点时自己挂一个焦点状态,获得焦点照样换强调色描边")
    }

    // ---- 退出原因日志(AGENTS.md「容易踩的具体坑 → 退出路径」)----
    //
    // 两侧的退出路径都要打 `exiting reason=<code>`:App 侧所有主动 terminate 只准经 AppExit.request
    // (applicationShouldTerminate 兜底、SIGTERM 由 AppExit 接住),引擎常驻路径(main.go)不准再出现裸
    // os.Exit / log.Fatalf,一律走 exitreason.go 的 logExit / fatalExit。纯文本扫描:它拦的是"新加一条退出
    // 路径忘了打日志"这种最常见的漏法。
    do {
        let packageDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let appSources = packageDir.appendingPathComponent("Sources/lyrimuse")
        let repoRoot = packageDir.deletingLastPathComponent()
        func codeLines(_ text: String) -> [(Int, String)] {
            text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { index, raw in
                let line = String(raw).trimmingCharacters(in: .whitespaces)
                return line.hasPrefix("//") ? nil : (index + 1, line)
            }
        }
        // ① App:terminate 调用点只准在 AppExit.swift 里。
        var offenders: [String] = []
        var scanned = 0
        if let files = FileManager.default.enumerator(at: appSources, includingPropertiesForKeys: nil) {
            for case let url as URL in files where url.pathExtension == "swift" {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                scanned += 1
                let rel = url.path.replacingOccurrences(of: appSources.path + "/", with: "")
                if rel == "AppExit.swift" { continue }
                guard sourceBytes(text, contain: "terminate(") else { continue }
                for (lineNo, line) in codeLines(text)
                where line.contains("NSApp.terminate(") || line.contains("NSApplication.shared.terminate(") {
                    offenders.append("\(rel):\(lineNo)")
                }
            }
        }
        expectEqual(scanned > 50, true, "退出原因: 扫到了 App target 的源文件(守卫自身没跑空)")
        expectEqual(offenders.sorted(), [], "退出原因: App 里主动 terminate 只准经 AppExit.request,别处直接 terminate 不会留下 exiting reason= 日志")
        if let appExit = try? String(contentsOf: appSources.appendingPathComponent("AppExit.swift"), encoding: .utf8) {
            expectEqual(appExit.contains("exiting reason="), true, "退出原因: AppExit 打的是 `exiting reason=` 前缀(引擎同款,grep 契约)")
            expectEqual(appExit.contains("category: \"lifecycle\""), true, "退出原因: 走 lifecycle 分类的 Logger,不走 NSLog")
            let request = sourceBody("@MainActor static func request(_ reason: Reason) {", in: appExit)
            expectEqual(sourceHas(request, "NestedLoopLaunch.nextTurn { NSApp.terminate(nil) }"), true,
                        "退出原因: request 把 terminate 排到下一轮主 run loop,在主队列 block 里同步调遇上 terminateLater 会卡死(15 章决策 161)")
            expectEqual(codeLines(appExit).filter { $0.1.contains("NSApp.terminate(") }.count, 1,
                        "退出原因: AppExit 里只有 request 那一处 terminate")
        } else {
            expectEqual(true, false, "退出原因: 读不到 AppExit.swift(路径挪了?)")
        }
        if let delegate = try? String(contentsOf: appSources.appendingPathComponent("AppDelegate.swift"), encoding: .utf8) {
            let code = codeLines(delegate).map(\.1)
            expectEqual(code.contains { $0.contains("AppExit.logTermination(") }, true, "退出原因: applicationShouldTerminate 要调 AppExit.logTermination 兜底(⌘Q / Dock 退出 / Sparkle 重启都只经这里)")
            expectEqual(code.contains { $0.contains("AppExit.installSigtermHandler()") }, true, "退出原因: 启动时要装 SIGTERM 处理器,否则 kickstart -k 那条路连 delegate 都到不了")
            expectEqual(code.contains { $0.contains("NSLog(") }, false, "退出原因: AppDelegate 里不再有 NSLog(诊断导出按 subsystem 查不到它)")
        } else {
            expectEqual(true, false, "退出原因: 读不到 AppDelegate.swift(路径挪了?)")
        }
        // ② 引擎:main.go 的常驻路径不准裸 os.Exit / log.Fatalf。
        if let mainGo = try? String(contentsOf: repoRoot.appendingPathComponent("lyrimuse-engine/main.go"), encoding: .utf8) {
            let bare = codeLines(mainGo).filter { $0.1.contains("log.Fatal") }.map { "main.go:\($0.0)" }
            expectEqual(bare, [], "退出原因: 引擎 main.go 不准再用 log.Fatal*,走 exitreason.go 的 fatalExit(reason:)")
            let exits = codeLines(mainGo).filter { $0.1.contains("os.Exit(") }
            expectEqual(exits.count, 1, "退出原因: main.go 里唯一一处 os.Exit 是拿不到单实例锁那条(前面一行 logExit(already_running))")
        } else {
            expectEqual(true, false, "退出原因: 读不到 lyrimuse-engine/main.go(路径挪了?)")
        }
        if let exitReason = try? String(contentsOf: repoRoot.appendingPathComponent("lyrimuse-engine/exitreason.go"), encoding: .utf8) {
            expectEqual(exitReason.contains("\"exiting reason=%s\""), true, "退出原因: 引擎前缀与 App 一致")
        } else {
            expectEqual(true, false, "退出原因: 读不到 lyrimuse-engine/exitreason.go(路径挪了?)")
        }
    }

    // ---- 推送提醒第二期的界面接线与两侧常量(15 章决策 72)----
    //
    // 路由跟着渠道增删变、默认唯一这些规则在 Core `NotificationRouting`(settings-ui 组测逻辑),这里钉的是界面真的走它:
    // 卡上加 / 改 / 删渠道调的是 adding / updating / removing,四档行把引擎的事件名传给下拉,路由落盘到 notification_routes
    // (空了删键),推送时间、每类列出接到了界面上;事件名、推送时间缺省、条数上下限两边一致。
    do {
        let packageDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let repoRoot = packageDir.deletingLastPathComponent()
        func read(_ rel: String) -> String {
            let text = (try? String(contentsOf: packageDir.appendingPathComponent(rel), encoding: .utf8)) ?? ""
            expectEqual(text.isEmpty, false, "推送提醒第二期: 读到了 \(rel)")
            return text
        }
        func engine(_ name: String) -> String {
            let text = (try? String(contentsOf: repoRoot.appendingPathComponent("lyrimuse-engine/\(name)"), encoding: .utf8)) ?? ""
            expectEqual(text.isEmpty, false, "推送提醒第二期: 读到了 lyrimuse-engine/\(name)")
            return text
        }
        let section = read("Sources/lyrimuse/Settings/NotificationChannelsSection.swift")
        let tab = read("Sources/lyrimuse/AccountLinkingTab.swift")
        let store = read("Sources/lyrimuse/Settings/ConfigStore.swift")
        let featureStore = read("Sources/lyrimuse/Settings/FeatureSettingsStore.swift")
        let card = sourceBody("struct NotificationChannelsCard: View {", in: section)
        expectEqual(sourceHas(sourceBody("private func save(_ channel: NotificationChannel) {", in: card),
                              "NotificationRouting.updating(channel, in: config.notificationChannels)")
                        && sourceHas(card, "NotificationRouting.adding(channel, to: config.notificationChannels, routes: config.notificationRoutes)")
                        && sourceHas(sourceBody("private func delete(_ channel: NotificationChannel) {", in: card),
                                     "NotificationRouting.removing(id: channel.id, from: config.notificationChannels, routes: config.notificationRoutes)"),
                    true, "推送提醒第二期: 渠道卡加 / 改 / 删都走 NotificationRouting(路由跟着变)")
        expectEqual(card.contains("config.notificationChannels.append(") || card.contains("config.notificationChannels.removeAll"), false,
                    "推送提醒第二期: 渠道卡不再绕过 NotificationRouting 直接改列表")
        expectEqual(section.contains("isDefault") || section.contains("设为默认"), false,
                    "推送渠道: 没有「默认渠道」了(新渠道四档都推,见 NotificationRouting.adding)")
        expectEqual(sourceHas(section, "Toggle(L10n.t(\"启用\"), isOn: $draft.enabled)"), true,
                    "推送渠道: 编辑表单最后一行「启用」改的是草稿的 enabled(跟列表行右边的开关同一个)")
        let fieldsBody = sourceBody("private var fields: some View {", in: section)
        expectEqual((fieldsBody.range(of: "Text(L10n.t(\"名称\"))")?.lowerBound).map { $0 < (fieldsBody.range(of: "Text(platform.fieldLabel)")?.lowerBound ?? $0) },
                    true, "推送渠道: 编辑表单第一行是名称")
        let pushRow = sourceBody("struct DigestPushTimeCell: View {", in: section)
        expectEqual(sourceHas(pushRow, "features.digestPushMinutes = value Task { await features.save() }")
                        && sourceHas(pushRow, "DigestPushTime.timeZoneText(.autoupdatingCurrent)")
                        && sourceHas(tab, "DigestPushTimeCell()") && !card.contains("DigestPushTimeCell"),
                    true, "推送时间: 那一块在听歌报告卡的「所有报告共用」里(不在渠道卡),ⓘ 写明时区,改了就落盘")
        expectEqual(sourceHas(tab, "if digestSourcesChoosable {")
                        && sourceHas(tab, "config.lastfmBridgeMissingHint() == nil && config.isListenBrainzReadable"),
                    true, "推送提醒第二期: 两个账号都能读统计时才给选数据源(分段和右键都是)")
        let resolvedSource = sourceBody("private func resolvedDigestSource(preference: String) -> String {", in: tab)
        let digestSourceGo = engine("digest.go")
        expectEqual(sourceHas(resolvedSource, "if lastfmOK, !lastfmReadsBlocked { return \"lastfm\" } if lbOK { return \"listenbrainz\" } if lastfmOK { return \"lastfm\" }")
                        && sourceHas(resolvedSource, "case \"lastfm\": if lastfmOK { return \"lastfm\" }")
                        && sourceHas(tab, "mirrorStatus.readBlock(ownKey: lastfmOwnKey).blocked")
                        && sourceHas(sourceBody("func resolveDigestSource(", in: digestSourceGo),
                                     "case lastfmConfigured && lastfmReadable: return digestSourceLastfm case listenBrainzConfigured: return digestSourceListenBrainz case lastfmConfigured: return digestSourceLastfm")
                        && sourceHas(digestSourceGo, "!lastfmReadsRejectedOnEveryKey(cfg.lastfmReadPrimaryKey())"),
                    true, "听歌报告来源: 跟随档 Last.fm 每把 key 都被拒时改用 ListenBrainz、手选的不换,App 与引擎同一套规则")
        let digestTileBody = sourceBody("private func digestTile(", in: tab)
        expectEqual(sourceHas(sourceBody("private func digestUnavailable(preference: String) -> Bool {", in: tab),
                              "resolvedDigestSource(preference: preference) == \"lastfm\" && lastfmReadsBlocked")
                        && sourceHas(digestTileBody, "let unavailable = digestUnavailable(preference: features[keyPath: source])")
                        && sourceHas(digestTileBody, "if unavailable { subtitle = L10n.t(\"需要 Last.fm Pro\") }")
                        && !digestTileBody.contains("可改用"),
                    true, "听歌报告可不可用: 这一档解析出来用 Last.fm 而读不通时小字只写「需要 Last.fm Pro」,不提示改用别的源(15 章决策 164)")
        expectEqual(sourceHas(digestTileBody, "NotificationRoutePicker(config: config, event: event) } .disabled(unavailable) .contentShape(Rectangle()) .contextMenu {")
                        && !sourceBody("private func digestEnabledBinding(", in: tab).contains("unavailable")
                        && sourceHas(sourceBody("struct SettingsToggleTile<Accessory: View>: View {", in: read("Sources/lyrimuse/Settings/SettingsDesignSystem.swift")),
                                     "Text(detail) .font(.system(size: 10.5)) .foregroundStyle(isEnabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))"),
                    true, "听歌报告可不可用: 不可用的那一档整块置灰(图标、名字、小字变淡)、开关点不了、开关的值不动;禁用在右键菜单里面,右键仍能换来源(15 章决策 164)")
        expectEqual(sourceHas(tab, ".disabled(allDigestsUnavailable) DigestPushTimeCell() .disabled(allDigestsUnavailable)")
                        && sourceHas(sourceBody("private var allDigestsUnavailable: Bool {", in: tab), "Self.digestSourceKeys.allSatisfy { digestUnavailable(preference: features[keyPath: $0]) }")
                        && sourceHas(tab, "compact: true, isDisabled: { $0 == \"lastfm\" && lastfmReadsBlocked }, disabledHelp: { _ in lastfmReadsBlockedHelp } )")
                        && !sourceBody("SettingsTileGrid(title: L10n.t(\"所有报告共用\"), columns: 1) {", in: tab).contains(".disabled(")
                        && sourceHas(tab, ".lineLimit(1) } } } SettingsTileGrid(columns: 2) {"),
                    true, "听歌报告可不可用: 四档都不可用时「每类列出」「推送时间」置灰;「数据来源」不置灰,只把 Last.fm 那一档变灰(15 章决策 164)")
        let glassTabPicker = sourceBody("struct SettingsGlassTabPicker<T: Hashable>: View {", in: read("Sources/lyrimuse/Settings/SettingsDesignSystem.swift"))
        expectEqual([sourceHas(sourceBody("private var lastfmReadsBlockedHelp: String {", in: tab),
                               "mirrorStatus.readBlock(ownKey: lastfmOwnKey).builtin ? L10n.t(\"内置 API Key 未开通 Pro，听歌报告读不到 Last.fm 数据\") : L10n.t(\"你的 API Key 未开通 Pro，听歌报告读不到 Last.fm 数据\")"),
                     sourceHas(glassTabPicker, "let note = disabled ? disabledHelp?(option) : nil Button { if !disabled { selection = option } }")
                        && sourceHas(glassTabPicker, ".disabled(disabled && note == nil)")
                        && !sourceHas(glassTabPicker, ".disabled(disabled)")
                        && sourceHas(glassTabPicker, ".modifier(DisabledOptionNote(attached: disabledHelp != nil, text: note))"),
                     sourceHas(read("Sources/lyrimuse/Settings/SettingsDesignSystem.swift"), "if attached { content.hoverNote(text) } else { content }")],
                    [true, true, true],
                    "听歌报告数据来源: 灰掉的 Last.fm 那一档悬停说明为什么(内置 / 个人 key 分开说);给了说明的档不挂 .disabled(收不到悬停)、点了不切档,说明走 hoverNote(15 章决策 181)")
        expectEqual(sourceHas(sourceBody("struct NotificationRoutePicker: View {", in: section),
                              "if NotificationRouting.showsChoice(channelCount: config.notificationChannels.count) {")
                        && sourceHas(section, "config.notificationRoutes = NotificationRouting.toggling("), true,
                    "推送提醒第二期: 每档的下拉只在两个以上渠道时出现,勾选走 NotificationRouting.toggling")
        expectEqual(section.contains("isDeferred") || section.contains("静默"), false, "推送时间: 静默时段和「延后」都拿掉了")
        let events = ["dailyDigest", "weeklyDigest", "monthlyDigest", "yearlyDigest"]
        expectEqual(events.map { tab.contains("event: NotificationRouting.\($0), enabled: \\.\($0),") }, [true, true, true, true],
                    "推送提醒第二期: 四档行各把自己的事件名传给下拉")
        expectEqual(sourceHas(sourceBody("private func digestTile(", in: tab), "NotificationRoutePicker(config: config, event: event)"), true,
                    "推送提醒第二期: 下拉在每档小块里、开关左边")
        expectEqual(sourceHas(tab, "SettingsControlCell(icon: \"list.number\", title: L10n.t(\"每类列出\"), help: L10n.t(\"歌手、专辑、歌曲各列前几名\")) {")
                        && sourceHas(tab, "features.digestTopN = next Task { await features.save() }"), true,
                    "推送提醒第二期: 「每类列出」那一块接到 features.digestTopN 并落盘")
        // 推送提醒页收紧(15 章决策 92):四档是两列开关小块,三项共用设置是一组控件小块;两个弹窗里的几选一用胶囊分段、按钮用 sheet 里的玻璃。
        let editorSource = read("Sources/lyrimuse/Settings/DigestTemplateEditor.swift")
        // 模板输入框:程序化换文字进撤销栈、单行标题横着滚。
        let placeholderView = read("Sources/lyrimuse/Settings/PlaceholderTextView.swift")
        expectEqual(sourceHas(sourceBody("func updateNSView(", in: placeholderView), "context.coordinator.replaceAll(tv, with: text)")
                        && sourceHas(sourceBody("func replaceAll(", in: placeholderView), "tv.shouldChangeText(in: full, replacementString: text)")
                        && sourceHas(sourceBody("func replaceAll(", in: placeholderView), "tv.didChangeText()")
                        && sourceHas(placeholderView, "tv.textContainer?.widthTracksTextView = false")
                        && !placeholderView.contains(".byTruncatingTail"), true,
                    "推送内容编辑器: 点预设换文字可撤销、标题超宽横着滚不截断")
        expectEqual(sourceHas(sourceBody("func updateNSView(", in: placeholderView), "!tv.hasMarkedText(), tv.string != text"), true,
                    "推送内容编辑器: 输入法组字期间不拿外部文字整段替换(会抹掉没上屏的拼音)")
        expectEqual(sourceHas(tab, "SettingsTileGrid(title: L10n.t(\"所有报告共用\"), columns: 1) {")
                        && sourceHas(sourceBody("private func digestTile(", in: tab), "SettingsToggleTile(icon: icon, title: title, detail: subtitle,")
                        && !section.contains("SettingsGlassTabPicker") && !editorSource.contains("SettingsGlassTabPicker")
                        && sourceHas(section, ".settingsCardBackground(cornerRadius: 12, inSheet: true)")
                        && sourceHas(section, ".settingsGlassButtons(inSheet: true)")
                        && sourceHas(editorSource, ".settingsGlassButtons(inSheet: true)"), true,
                    "推送提醒页: 四档小块、所有报告共用一组;弹窗里不用玻璃分段,卡片和按钮画 sheet 替身")
        expectEqual(sourceHas(tab, ".environment(\\.settingsOutlinedTiles, true)")
                        && sourceHas(sourceBody("struct NotificationLogCard: View {", in: section), "Button(showAll ? L10n.t(\"收起\") : L10n.t(\"展开\")) {"), true,
                    "推送提醒页: 听歌报告卡的小块画淡底加描边,不用默认灰底;推送记录的按钮只写展开 / 收起,不报条数(15 章决策 93)")
        expectEqual(sourceHas(store, "if !notificationRoutes.isEmpty { fields[\"notification_routes\"] = notificationRoutes }")
                        && sourceHas(store, "knownKeys: Set(fields.keys).union([\"notification_routes\"")
                        && sourceHas(store, "notificationRoutes = NotificationRouting.routes(fromConfig: raw)")
                        && sourceHas(store, "notificationChannels: notificationChannels, notificationRoutes: notificationRoutes"), true,
                    "推送提醒第二期: 路由读进来、算进未保存改动、落盘(空了删键)")
        expectEqual(sourceHas(featureStore, "digestTopN: DigestTopN.resolved(digestTopN), digestPushTime: DigestPushTime.clockText(digestPushMinutes),")
                        && sourceHas(featureStore, "digestTopN = DigestTopN.resolved(f.digestTopN) digestPushMinutes = DigestPushTime.resolved(f.digestPushTime)")
                        && sourceHas(featureStore, "case digestPushTime = \"digest_push_time\""),
                    true, "推送时间: 每类列出、推送时间进 features.json 的整份快照、加载时读回")
        expectEqual(sourceHas(tab, "DigestPushTimeCell()") && !tab.contains("DigestTemplateRow()")
                        && sourceHas(featureStore, "digestTemplate: DigestTemplateFile(digestTemplate),")
                        && sourceHas(featureStore, "digestTemplate = DigestTemplate.resolved(title: f.digestTemplate?.title, body: f.digestTemplate?.body)")
                        && sourceHas(featureStore, "case digestTemplate = \"digest_template\""),
                    true, "推送内容: 听歌报告卡里不再有共用的那一行,features.json 的 digest_template 照旧读回、给没选过的渠道沿用(15 章决策 84、90)")
        expectEqual(sourceHas(section, "original: channel.pinningDigestStyle(legacy: FeatureSettingsStore.shared.digestTemplate),")
                        && sourceHas(section, "let digest = channel.resolvedDigest(legacy: FeatureSettingsStore.shared.digestTemplate)")
                        && sourceHas(section, ".sheet(item: $templateEdit, onDismiss: templateEditorClosed) { edit in")
                        && sourceHas(section, "DigestTemplateEditor(original: edit.seed)")
                        && sourceHas(section, "DigestTemplateExpression(template: shownTemplate)")
                        && sourceHas(section, "let style = DigestStyle.matching(saved, lang: .ui)")
                        && sourceHas(section, "signed: !cleaned.secret.isEmpty, style: digestStyle, template: draft.digestTemplate)"),
                    true, "报告内容: 渠道编辑弹窗写明沿用的那一套、自定义开模板编辑器,收起(含按 Esc)时没模板退回;两处预览按渠道那一套画(15 章决策 90)")
        // 推送记录展开全部时高度封顶、在卡里滚;这一页的下拉 / 步进器 / 按钮用设计系统的玻璃件(15 章决策 83)。
        let logCard = sourceBody("struct NotificationLogCard: View {", in: section)
        expectEqual(sourceHas(logCard, ".frame(maxHeight: Self.expandedMaxHeight)\n.fixedSize(horizontal: false, vertical: true)")
                        && logCard.contains("ScrollView {"), true,
                    "推送记录: 展开全部时高度封顶、在卡里滚,不把页面越撑越长")
        expectEqual(section.contains("Color.primary.opacity(0.08)") || section.contains(".buttonStyle(.borderless)")
                        || section.contains(" Menu {"), false,
                    "推送提醒: 页面里不再有手画淡底的控件、无边框按钮和原生菜单")
        expectEqual(sourceHas(sourceBody("struct NotificationClockField: View {", in: section), "SettingsGlassMenuPicker(selection: $minutes,")
                        && sourceHas(sourceBody("struct DigestTopNStepper: View {", in: section),
                                     ".buttonStyle(SettingsGlassHoverButtonStyle(pressScale: 0.9))\n.settingsCardBackground(cornerRadius: 14)")
                        && sourceHas(sourceBody("struct NotificationRoutePicker: View {", in: section),
                                     ".buttonStyle(SettingsGlassHoverButtonStyle(isOpen: open))\n.settingsCardBackground(cornerRadius: 14)"),
                    true, "推送提醒: 推送时间、每类列出、推到哪些渠道三个控件是玻璃件")

        // 两边常量对账:事件名、推送时间缺省与「推当天」的分界、条数缺省与上下限。
        let channelGo = engine("notifychannel.go")
        let goEvents = ["notifyEventDaily": NotificationRouting.dailyDigest, "notifyEventWeekly": NotificationRouting.weeklyDigest,
                        "notifyEventMonthly": NotificationRouting.monthlyDigest, "notifyEventYearly": NotificationRouting.yearlyDigest]
        for (name, value) in goEvents.sorted(by: { $0.key < $1.key }) {
            expectEqual(sourceHas(channelGo, "\(name) = \"\(value)\""), true, "推送提醒第二期: 事件名 \(name) 两边一致")
        }
        let scheduleGo = engine("digestschedule.go")
        expectEqual(sourceHas(scheduleGo, "defaultDigestPushMinutes = \(DigestPushTime.defaultMinutes / 60) * 60 digestPushSameDayFrom = \(DigestPushTime.sameDayFrom / 60) * 60")
                        && sourceHas(engine("features.go"), "DigestPushTime string `json:\"digest_push_time,omitempty\"`"),
                    true, "推送时间: 缺省、推当天的分界、字段名两边一致")
        let digestGo = engine("digest.go")
        expectEqual(sourceHas(digestGo, "defaultDigestTopN = \(DigestTopN.defaultValue) minDigestTopN = \(DigestTopN.range.lowerBound) maxDigestTopN = \(DigestTopN.range.upperBound)"),
                    true, "推送提醒第二期: 每类列出的缺省与上下限两边一致")
    }

    // ---- features.json 键两侧镜像----
    //
    // Swift `FeatureFlagsFile.CodingKeys` 里 App 写给引擎的每个键,引擎 features.go 都得有同名 json tag ——
    // App 写了、引擎不认的键会**静默无效**(「跟随播放器启动」改逐播放器那次加的 launch_lyrimuse_on_players 就是
    // 这种键,漏了 Go 侧就是"设置里勾了、引擎照旧盯全部")。只 App 读的键反过来不许出现在 Go 侧:四个遗留键
    // (加载时迁成新写法后删掉)和 xxx_lyrics 迁移标记,迁移只在 App 做,引擎只认文件(14 章决策 47);还有 App 侧门控键
    // player_variants_off:关掉的版本在 App 取快照时就挡下,引擎只读 App 写的播放状态,见不到它(02 章决策 362)。
    // 引擎自己的诊断键(lyrics_decision_trace)App 不管,靠 unknownFileKeys 原样保留。
    do {
        let packageDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let repoRoot = packageDir.deletingLastPathComponent()
        let swiftPath = packageDir.appendingPathComponent("Sources/lyrimuse/Settings/FeatureSettingsStore.swift").path
        let goPath = repoRoot.appendingPathComponent("lyrimuse-engine/features.go").path
        if let swift = try? String(contentsOfFile: swiftPath, encoding: .utf8),
           let go = try? String(contentsOfFile: goPath, encoding: .utf8) {
            var keys: [String] = []
            var inEnum = false
            for raw in swift.split(separator: "\n") {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("enum CodingKeys: String, CodingKey, CaseIterable {") { inEnum = true; continue }
                guard inEnum else { continue }
                if line == "}" { break }
                guard line.hasPrefix("case ") else { continue }
                let body = line.dropFirst(5)
                if let eq = body.range(of: " = \"") {
                    keys.append(String(body[eq.upperBound...].dropLast()))
                } else {
                    keys.append(String(body).trimmingCharacters(in: .whitespaces))
                }
            }
            expectEqual(keys.count > 10, true, "features 键镜像: 解析到了 FeatureFlagsFile.CodingKeys(守卫自身没跑空)")
            let appOnlyLegacy: Set<String> = ["player", "lastfm_scrobble_artist_mode", "lastfm_scrobble_first_artist_only",
                                              "launch_lyrimuse_on_music_open"]
            expectEqual(appOnlyLegacy.subtracting(keys), [], "features 键镜像: 四个遗留键还在 CodingKeys 里(读老文件要用)")
            // 以 _lyrics 结尾、却是两侧都认的开关(不是迁移标记)。
            let sharedLyricsSwitches: Set<String> = ["song_entity_share_lyrics", "prefer_local_file_lyrics"]
            let appGate: Set<String> = ["player_variants_off"]
            expectEqual(appGate.subtracting(keys), [], "features 键镜像: App 侧门控键还在 CodingKeys 里")
            let appOnly = keys.filter { appOnlyLegacy.contains($0) || appGate.contains($0)
                || ($0.hasSuffix("_lyrics") && !sharedLyricsSwitches.contains($0)) }
            let tagged = { (key: String) in go.contains("json:\"\(key),omitempty\"") || go.contains("json:\"\(key)\"") }
            let missing = keys.filter { !appOnly.contains($0) && !tagged($0) }
            expectEqual(missing, [], "features 键镜像: 引擎 features.go 缺这些键的 json tag,App 写了引擎不认")
            expectEqual(appOnly.filter(tagged), [], "features 键镜像: 只 App 读的键(遗留键 / 迁移标记 / App 侧门控键)引擎不该再认")
        } else {
            expectEqual(true, false, "features 键镜像: 读不到 FeatureSettingsStore.swift 或 features.go(路径挪了?)")
        }
    }

    // ---- 「代理」设置两侧同一套取值、同一套地址判据(引擎 networkproxy.go,App NetworkProxySetting.swift)----
    do {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if let go = try? String(contentsOf: repoRoot.appendingPathComponent("lyrimuse-engine/networkproxy.go"), encoding: .utf8) {
            for mode in NetworkProxyMode.allCases {
                expectEqual(go.contains("= \"\(mode.rawValue)\""), true, "代理设置: 引擎认档位 \(mode.rawValue)")
            }
        } else {
            expectEqual(true, false, "代理设置: 读不到 lyrimuse-engine/networkproxy.go(路径挪了?)")
        }
        for (text, ok) in [("127.0.0.1:7890", true), (" 127.0.0.1:7890 ", true), ("socks5://127.0.0.1:7891", true),
                           ("http://u:p@127.0.0.1:8080", true), ("[::1]:7890", true), ("SOCKS5H://proxy.lan:1080", true),
                           ("", false), ("127.0.0.1", false), ("127.0.0.1:0", false), ("127.0.0.1:65536", false),
                           (":7890", false), ("ftp://127.0.0.1:21", false), ("127.0.0.1:port", false)] {
            expectEqual(NetworkProxyServer.isValid(text), ok, "代理设置: 代理服务器「\(text)」判据跟引擎 parseProxyServer 一致")
        }
    }

    // ---- 「这一轮没跑完整」两侧同一套判据----
    //
    // 起因是《One Last Kiss》"这里可以搜到,但是首次播放的时候显示无歌词":那 36 秒
    // 直连 DNS 全挂,九个源里七个因熔断被整轮跳过、一条候选都没有,而封面/Apple 链接从别处
    // 照常拿到了 —— 于是条目照常落盘带上 ts,而 App 侧判"搜完了没有"的唯一依据就是 ts,
    // 一次网络事故就这样被读成了这首歌的属性。
    //
    // 修法是两侧各多认一位:引擎的 needsLyricsFirstFill 欠这类条目一次快速补搜,
    // App 的 EnrichCacheLyrics.searchIncomplete 在那次补搜跑完之前不下"暂无歌词"的结论。
    // 两边闸口必须**同一套**:App 严了就提前认输(回到这个 bug),松了就在补搜跑完之后继续
    // 转圈(那是同一天早些时候《1999 (Edit)》那个"没有时间上限"的老问题)。字段名同样是
    // 契约 —— Go 的 struct tag 改了而 Swift 的 CodingKeys 没跟,解码恒为 nil、守卫全绿而
    // 功能静默失效,所以这里连 JSON 键一起钉。
    do {
        let packageDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let repoRoot = packageDir.deletingLastPathComponent()
        func read(_ url: URL) -> String? { try? String(contentsOfFile: url.path, encoding: .utf8) }
        let enrichGo = read(repoRoot.appendingPathComponent("lyrimuse-engine/enrich.go"))
        let breakerGo = read(repoRoot.appendingPathComponent("lyrimuse-engine/sourcebreaker.go"))
        let reader = read(packageDir.appendingPathComponent("Sources/LyrimuseCore/Local/EnrichCacheReader.swift"))
        let source = read(packageDir.appendingPathComponent("Sources/LyrimuseCore/Local/LocalPlaybackSource.swift"))
        if let enrichGo, let breakerGo, let reader, let source {
            // ① 引擎侧闸口:三个条件 + 冷却与否分两档。
            expectEqual(enrichGo.contains("if len(e.LyricsSourcesSkipped) > 0 && e.LyricsFillCount == 0 {"), true,
                        "没跑完整: 引擎快速补搜的闸口仍是「有源被跳过 + 还没补过」")
            expectEqual(enrichGo.contains("if !anyLyricSourceCooling(e.LyricsSourcesSkipped) {"), true,
                        "没跑完整: 快速补搜要先问熔断器那些源还冷不冷却")
            // ② 两个 JSON 键:Go 的 struct tag 与 Swift 的 CodingKeys 一一对上。
            for (tag, codingKey) in [("lyrics_sources_skipped", "case lyricsSourcesSkipped = \"lyrics_sources_skipped\""),
                                     ("lyrics_fill_count", "case lyricsFillCount = \"lyrics_fill_count\"")] {
                expectEqual(enrichGo.contains("json:\"\(tag),omitempty\""), true,
                            "没跑完整: 引擎的 \(tag) struct tag")
                expectEqual(reader.contains(codingKey), true,
                            "没跑完整: Swift 侧解码 \(tag)(键没对上就恒为 nil,功能静默失效)")
            }
            // ③ App 侧判据本体,以及它真的被 currentTrackHasNoLyrics 读到。
            expectEqual(reader.contains("lyrics.isEmpty && !sourcesSkipped.isEmpty && fillCount == 0"), true,
                        "没跑完整: App 侧判据跟引擎闸口逐条对上")
            expectEqual(source.contains("&& !(found?.searchIncomplete ?? false)"), true,
                        "没跑完整: currentTrackHasNoLyrics 要把这一位算进去")
            // ④ 熔断阶梯按「熔断了几轮」升档,不是按「失败了几个请求」——后者正是这次事故里
            // 一次 2 秒抖动换来五分钟停摆的原因(见 sourcebreaker.go 那段 提醒)。
            expectEqual(breakerGo.contains("idx := st.trips"), true,
                        "熔断阶梯: 档位取自 trips(熔断轮次)")
            // 只看非注释行:那段 注释里原样引着旧写法当反面教材,连注释一起扫会永远红。
            let breakerCode = breakerGo.split(separator: "\n").filter {
                !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//")
            }.joined(separator: "\n")
            expectEqual(breakerCode.contains("st.consecutive - lyricSourceBreakerTripAfter"), false,
                        "熔断阶梯: 不准回到用失败请求数当档位")
        } else {
            expectEqual(true, false, "没跑完整: 读不到 enrich.go / sourcebreaker.go / EnrichCacheReader.swift / LocalPlaybackSource.swift(路径挪了?)")
        }
        // 判据真值表(判据抽成自由函数就是为了能在这里直接跑)。
        expectEqual(enrichLyricsSearchIncomplete(lyrics: "", sourcesSkipped: ["netease"], fillCount: 0), true,
                    "没跑完整: 空歌词 + 有源被跳过 + 还没补过 = 结论未定")
        expectEqual(enrichLyricsSearchIncomplete(lyrics: "[00:00.00] a", sourcesSkipped: ["netease"], fillCount: 0), false,
                    "没跑完整: 已经有歌词了就不是这条路径的事")
        expectEqual(enrichLyricsSearchIncomplete(lyrics: "", sourcesSkipped: [], fillCount: 0), false,
                    "没跑完整: 九个源都问过了、就是没有 —— 那是确证查无,该说「暂无歌词」")
        expectEqual(enrichLyricsSearchIncomplete(lyrics: "", sourcesSkipped: ["netease"], fillCount: 1), false,
                    "没跑完整: 快速补搜跑过一次就落定,不许无限转圈")
    }

    // ---- 动态封面「专辑身份核验」这一位:引擎写、App 读,两侧的接线----
    //
    // 引擎靠专辑身份核验放行一段动画时(首帧跟封面对不上,但这条的封面就是 Apple 那张
    // 专辑的官方封面),在 enrich 上记 `motion_cover_identity_verified`;App 见到它、显示的又是引擎那张封面时跳过中段帧
    // 终审 —— 那道终审跟首帧比对是同一个代理判据,不跳过就会把刚确认的身份原样否掉
    // (Taylor Swift《Midnights》、XLOV《I,God》那一类)。这条链上有三处一改就会静默失效、
    // 其它守卫还全绿的地方,钉在这里:
    // ① JSON 键:Go 的 struct tag 与 Swift 的 CodingKeys 一字不差(对不上就恒为 nil);
    // ② 引擎里每一处**逐字段**拷 motion 字段的地方都带上这一位(按"拷 MotionPreviewURL 的
    //    行数 == 写这一位的行数"数 —— 漏一处就是地址落下了、这一位没落,App 照常终审);
    // ③ App 侧真的据它跳过中段帧终审;
    // ④ 对照封面那一位(`motion_cover_for`)同样两侧键一致、每处逐字段拷都带上(漏了结论就一直作废)。
    do {
        let packageDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let repoRoot = packageDir.deletingLastPathComponent()
        func read(_ url: URL) -> String? { try? String(contentsOfFile: url.path, encoding: .utf8) }
        func code(_ text: String) -> [Substring] {
            text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        }
        let enrichGo = read(repoRoot.appendingPathComponent("lyrimuse-engine/enrich.go"))
        let recheckGo = read(repoRoot.appendingPathComponent("lyrimuse-engine/motionrecheckcli.go"))
        let reader = read(packageDir.appendingPathComponent("Sources/LyrimuseCore/Local/EnrichCacheReader.swift"))
        let coordinator = read(packageDir.appendingPathComponent("Sources/lyrimuse/PlaybackCoordinator.swift"))
        if let enrichGo, let recheckGo, let reader, let coordinator {
            expectEqual(enrichGo.contains("json:\"motion_cover_identity_verified,omitempty\""), true,
                        "动态封面身份核验: 引擎的 struct tag")
            expectEqual(reader.contains("case motionCoverIdentityVerified = \"motion_cover_identity_verified\""), true,
                        "动态封面身份核验: Swift 侧 CodingKeys(键没对上就恒为 nil,Midnights 那一类又会被终审否掉)")
            expectEqual(enrichGo.contains("json:\"motion_cover_for,omitempty\"")
                            && reader.contains("case motionCoverFor = \"motion_cover_for\""), true,
                        "动态封面对照封面: 两侧 JSON 键一字不差(对不上就恒为 nil,封面换过的动画照样叠上去)")
            for (name, text) in [("enrich.go", enrichGo), ("motionrecheckcli.go", recheckGo)] {
                let lines = code(text)
                let previewCopies = lines.filter { $0.contains("MotionPreviewURL = ") }.count
                let identityCopies = lines.filter { $0.contains("MotionCoverIdentityVerified = ") }.count
                expectEqual(previewCopies > 0 && previewCopies == identityCopies, true,
                            "动态封面身份核验: \(name) 里每处拷 MotionPreviewURL 的地方都得带上这一位"
                            + "(拷地址 \(previewCopies) 处 / 写这一位 \(identityCopies) 处)")
                let pinCopies = lines.filter { $0.contains("MotionCoverFor = ") }.count
                expectEqual(previewCopies == pinCopies, true,
                            "动态封面对照封面: \(name) 里每处拷 MotionPreviewURL 的地方都得带上 MotionCoverFor"
                            + "(拷地址 \(previewCopies) 处 / 写对照封面 \(pinCopies) 处)")
                let sourcesCopies = lines.filter { $0.contains("MotionCoverSources = ") }.count
                expectEqual(previewCopies == sourcesCopies, true,
                            "动态封面来源: \(name) 里每处拷 MotionPreviewURL 的地方都得带上 MotionCoverSources(03 章决策 71)"
                            + "(拷地址 \(previewCopies) 处 / 写来源 \(sourcesCopies) 处)")
            }
            expectEqual(coordinator.contains("let engineCover = found.identityVerified ? found.cover.map(EnrichCacheReader.nativeSizedCoverURL) : nil")
                            && coordinator.contains("reference: compareFrame ? reference : nil"), true,
                        "动态封面身份核验: refreshMotionCover 据这一位、显示的就是引擎那张封面时跳过中段帧终审")
            // 终审用的封面指纹在后台算(03 章决策 34):放回主线程不报错,只表现成换歌那一下掉几帧。
            expectEqual(coordinator.contains("let reference = await Task.detached(priority: .utility) { CoverFingerprint.reference(of: shown) }.value")
                            && coordinator.components(separatedBy: "CoverFingerprint.reference(of:").count == 2
                            && coordinator.contains("await Task.detached(priority: .utility) { CoverFingerprint.matches(cover, reference: reference).same }.value"),
                        true, "动态封面: 终审用的封面指纹、核对是不是引擎那张封面,都只在后台闭包里算")
        } else {
            expectEqual(true, false, "动态封面身份核验: 读不到 enrich.go / motionrecheckcli.go / EnrichCacheReader.swift / PlaybackCoordinator.swift(路径挪了?)")
        }
    }

    // ---- 歌词源名单:Go/Swift 两份逐个相等,App 侧只准有一份----
    //
    // 名单在引擎侧是登记表里的联网源(lyricproviderbuiltin.go 各描述符的 `Order`;进度分母、断路器轮次、合并序都数它),
    // 冻结在 lyricsourceexpect_test.go 的 `lyricSourceNames` 里,引擎自己的测试钉着「登记表推出来的 == 这一行」;
    // App 侧是 `LyricsSource.allCases`(FeatureSettingsStore.swift,设置页「歌词源」列表)。「搜索
    // 候选歌词」弹窗原来还手抄了第三份,给头部「x/y」徽标的分母和「歌词源可用情况」列表用,注释
    // 写着"手工保持一致"——加咪咕时前两份都改了、第三份漏了,弹窗头部「0/8」、空状态
    // 却写着「九个源都没找到」,用户当场看出来。现在弹窗直接读 LyricsSource.allCases;这里钉三件事:
    // ① Go/Swift 两份名单逐个相等;② 弹窗文件里不再出现手抄名单;③ 空状态那句「N个源都没找到
    // 可用的候选」的中文数字等于源数——它是本地化键的一部分,加源时得连 xcstrings 的键一起改
    // (en 那句「No Lyrics from Any Source」不带数字,不用动),守卫红了就是提醒去改那个键;那句
    // 若被改成不带数字的措辞,③自然不再有东西可查,只剩①②。
    // selftest 不能 import App 模块,两份名单都从源码文本里抠(同上面 features 键镜像的做法)。
    do {
        let packageDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let repoRoot = packageDir.deletingLastPathComponent()
        func read(_ url: URL) -> String? { try? String(contentsOfFile: url.path, encoding: .utf8) }
        let swiftEnum = read(packageDir.appendingPathComponent("Sources/lyrimuse/Settings/FeatureSettingsStore.swift"))
        let go = read(repoRoot.appendingPathComponent("lyrimuse-engine/lyricsourceexpect_test.go"))
        let sheet = read(packageDir.appendingPathComponent("Sources/lyrimuse/LyricsManager/LyricsSearchSheet.swift"))
        if let swiftEnum, let go, let sheet {
            // Swift:`public enum LyricsSource: String, …{` 到它的收尾 `}` 之间的 case 行(一行多个 case 用逗号分开)。
            var swiftNames: [String] = []
            var inEnum = false
            for raw in swiftEnum.split(separator: "\n") {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("public enum LyricsSource: String") { inEnum = true; continue }
                guard inEnum else { continue }
                if line == "}" { break }
                guard line.hasPrefix("case ") else { continue }
                swiftNames += line.dropFirst(5).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            }
            // Go:`var lyricSourceNames = []string{"a", "b", …}` 一行。
            var goNames: [String] = []
            if let start = go.range(of: "var lyricSourceNames = []string{"),
               let end = go[start.upperBound...].range(of: "}") {
                goNames = go[start.upperBound..<end.lowerBound].split(separator: ",").map {
                    $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                }
            }
            expectEqual(swiftNames.count >= 9, true, "歌词源名单: 解析到了 LyricsSource 的 case(守卫自身没跑空)")
            expectEqual(goNames.count >= 9, true, "歌词源名单: 解析到了引擎 lyricsourceexpect_test.go 的 lyricSourceNames(守卫自身没跑空)")
            expectEqual(Set(swiftNames).count, swiftNames.count, "歌词源名单: Swift 侧没有重复 case")
            expectEqual(Set(swiftNames), Set(goNames),
                        "歌词源名单: 引擎 lyricSourceNames 与 App LyricsSource.allCases 逐个相等(加源两侧都要改)")
            // ② 弹窗只准读 LyricsSource.allCases,不准再抄一份。
            expectEqual(sheet.contains("LyricsSource.allCases"), true, "歌词源名单: LyricsSearchSheet 读的是 LyricsSource.allCases")
            expectEqual(sheet.contains("[\"netease\""), false, "歌词源名单: LyricsSearchSheet 里没有手抄的源名数组")
            // ③ 空状态那句的中文数字。一…九、十、十一…九十九够用;源再多不如把这句改成不带数字。
            func chineseNumber(_ s: Substring) -> Int? {
                let digits: [Character: Int] = ["一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
                let chars = Array(s)
                switch chars.count {
                case 1: return chars[0] == "十" ? 10 : digits[chars[0]]
                case 2 where chars[0] == "十": return digits[chars[1]].map { 10 + $0 }
                case 2 where chars[1] == "十": return digits[chars[0]].map { $0 * 10 }
                case 3 where chars[1] == "十":
                    if let a = digits[chars[0]], let b = digits[chars[2]] { return a * 10 + b }
                    return nil
                default: return nil
                }
            }
            let marker = "个源都没找到可用的候选\")"
            if let end = sheet.range(of: marker),
               let start = sheet[..<end.lowerBound].range(of: "L10n.t(\"", options: .backwards) {
                let numeral = sheet[start.upperBound..<end.lowerBound]
                expectEqual(chineseNumber(numeral), swiftNames.count,
                            "歌词源名单: 空状态「\(numeral)个源都没找到可用的候选」的数字等于源数 \(swiftNames.count)(改这句要连 xcstrings 的键一起改)")
            }
            // 那句不在了(措辞改成不带数字、或按源拆开)就没有第三份数字可漂,不算失败——①②仍然钉着。
        } else {
            expectEqual(true, false, "歌词源名单: 读不到 FeatureSettingsStore.swift / enrich.go / LyricsSearchSheet.swift(路径挪了?)")
        }
    }

    // ---- 「采纳候选」的入口只有一处----
    //
    // `LyricsSearchSheet` 只有一个调用点(「搜索歌词…」独立窗口,悬浮窗 ⚙、菜单栏、歌词窗口、歌词管理都开它),
    // 每一处的 onApply 都要有同一套分流与参数:纯文本候选走 `savePlainTextEdit`(否则把没有
    // 时间戳的纯文本当 LRC 喂进 saveEdit,这首歌在别的展示面上从"至少有静态文字"退化成"看
    // 起来完全没有歌词"),带时间戳的走 `saveEdit` 且 `markManual` 读 `manualPickLocksLyrics`、
    // `fromManualPick: true`。这个仓库为"改了两处漏第三处"付过两次代价:补
    // markManual 时漏了歌词窗口那处;发现小窗那处从 08-30 加纯文本候选起就没有
    // 分流。守卫先数清楚调用点(多一处也要红 —— 新入口必须来这里登记,顺便读一遍上面的规矩),
    // 再逐处查五个记号(加 currentFingerprint:「当前使用」双判据的正文指纹,两处都得传;加 songKey:预览判断面板这首是不是正在放的那首;加 isMarkedInstrumental /
    // onSetInstrumental:面板里标 / 撤纯音乐,按打开面板时那首写回)。只数非注释行:别处的注释会提到 `LyricsSearchSheet(` 让人去 grep。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String? {
            try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8)
        }
        var callSites: [String] = []
        if let walker = FileManager.default.enumerator(atPath: appSources.path) {
            for case let rel as String in walker where rel.hasSuffix(".swift") {
                guard rel != "LyricsManager/LyricsSearchSheet.swift", let text = read(rel),
                      sourceBytes(text, contain: "LyricsSearchSheet(") else { continue }
                let hit = text.split(separator: "\n").contains { raw in
                    let line = raw.trimmingCharacters(in: .whitespaces)
                    return !line.hasPrefix("//") && line.contains("LyricsSearchSheet(")
                }
                if hit { callSites.append(rel) }
            }
        }
        expectEqual(callSites.sorted(), ["LyricsManager/LyricsQuickSearchWindow.swift"],
                    "采纳候选入口: LyricsSearchSheet 的调用点就这一处(多了/少了都要来这条守卫登记)")
        for rel in callSites.sorted() {
            guard let text = read(rel) else { continue }
            for marker in ["isPlainTextOnly", "savePlainTextEdit(", "manualPickLocksLyrics", "fromManualPick: true", "bg: candidate.lyricsBG", "trLang: candidate.lyricsTrLang", "onDevice: candidate.onDevice", "currentFingerprint:", "songKey:",
                           "isMarkedInstrumental:", "onSetInstrumental:", "setInstrumental(key:",
                           "onAutoMatch:", "LyricsRematchRunner.run(key:"] {
                expectEqual(text.contains(marker), true, "采纳候选入口: \(rel) 缺 \(marker)")
            }
        }
        let sheet = read("LyricsManager/LyricsSearchSheet.swift") ?? ""
        expectEqual(sourceHas(sheet, "autoMatchButton(iconOnly: iconOnly)\n            instrumentalButton(iconOnly: iconOnly)\n")
                    && sourceHas(sheet, "toolbarRow(showsTitle: true, iconOnly: false)\n                toolbarRow(showsTitle: false, iconOnly: false)\n                toolbarRow(showsTitle: false, iconOnly: true)")
                    && sheet.contains("toolbarLabel(markedInstrumental ? L10n.t(\"取消纯音乐标记\") : L10n.t(\"标为纯音乐\"),")
                    && sourceHas(sheet, "detailToolbar\n            nowPlayingBanner\n            instrumentalBanner\n")
                    && sheet.contains("instrumentalOverride = false"), true,
                    "采纳候选入口: 搜索面板右侧标题行常驻带文字的标 / 撤纯音乐按钮,标上时说明条挂在那一行下面,采纳成功后跟着撤")
        // 「重新自动匹配」:面板和歌词管理详情页走同一个 runner、同一套结论说法(管理页不留自己那份 rematchText),
        // 自动匹配在飞时采纳、标纯音乐都置灰(期间改了条目,引擎那一轮就作废)。
        let managerView = read("LyricsManager/LyricsManagerView.swift") ?? ""
        expectEqual(sourceHas(managerView, "guard let line = await LyricsRematchRunner.run(\n            key: key, id: id,")
                    && !managerView.contains("func rematchText(")
                    && sheet.contains("Label(LyricsRematchRunner.text(line), systemImage: LyricsRematchRunner.icon(line.tone))"), true,
                    "搜索候选歌词: 重新自动匹配跟歌词管理同一个 runner、同一套结论文案")
        expectEqual(sheet.contains(".disabled(applyingSource != nil || settingInstrumental || autoMatching)")
                    && sheet.contains(".disabled(settingInstrumental || applyingSource != nil || autoMatching)")
                    && sheet.contains("guard applyingSource == nil, !autoMatching else { return }"), true,
                    "搜索候选歌词: 自动匹配在飞时不采纳、不标纯音乐")
        // 搜索进度只在侧栏表头下面那一行(用户定的):右边还没有候选时空着,别再放一个大转圈。
        expectEqual(sheet.components(separatedBy: "L10n.t(\"正在查询各个歌词源…\")").count - 1 == 1
                    && sourceHas(sourceBody("private var candidatesHeader: some View", in: sheet), "Text(searchProgressText)"), true,
                    "搜索候选歌词: 搜索进度只在侧栏那一行,右边还没有候选时空着")
        // 来源名、来源色走全局 sourceDisplayName / sourceColor:本地歌词那几家不在 LyricsSource 里(11 章决策 88)。
        expectEqual(!sheet.contains("LyricsSource(rawValue:")
                    && sourceHas(sheet, "let tint = sourceColor(source)\n        let badge = Text(sourceDisplayName(source) + (link == nil ? \"\" : \" ↗\"))")
                    && sheet.contains("let name = sourceDisplayName(c.source)")
                    && sheet.contains("let anchor = sourceDisplayName(duplicate.anchor)"), true,
                    "搜索候选歌词: 来源名和来源色走全局那一份,Spotify / Amazon Music / KKBOX 不露小写的原始 id")
        // 表头、徽标一打开就在,进度跟「候选 N」同一行、表头定高:搜索中和搜完列表都不跳(用户:「不要页面发生跳动」),
        // 搜完也不在表头下面留一截空行。别把进度挪回单独一行。
        expectEqual(!sheet.contains("if sourcesTotal > 0 || !candidates.isEmpty {")
                    && !sourceHas(sheet, "if sourcesTotal > 0 {\n            Button {\n                showSourceAvailability = true")
                    && sourceHas(sheet, "private var candidatesHeader: some View {\n        HStack(alignment: .center, spacing: 6) {")
                    && sourceHas(sheet, "            sourceAvailabilityBadge\n                .layoutPriority(1)\n        }\n        .frame(height: 24)"), true,
                    "搜索候选歌词: 表头和徽标一打开就在,进度在表头同一行、表头定高,列表不跳也不留空行")
        // 独立窗口标题栏透明、红灯就是关闭,面板不画「关闭」、Esc 由一颗不可见的按钮接。透明要靠场景的
        // .windowStyle(.hiddenTitleBar):手设 titlebarAppearsTransparent 会在窗口激活时被 SwiftUI 盖回去,顶上留一条
        // 模糊底色带。这几样退回去都不会编译报错。
        let quick = read("LyricsManager/LyricsQuickSearchWindow.swift") ?? ""
        expectEqual(quick.contains(".background(EmptyUnifiedToolbar())"), true,
                    "搜索候选歌词: 独立窗口挂空工具栏")
        let quickScene = (read("App.swift") ?? "")
            .components(separatedBy: "Window(L10n.t(\"搜索歌词…\"), id: \"lyrics-quick-search\")").dropFirst().first?
            .components(separatedBy: "\n        Window(").first ?? ""
        expectEqual(quickScene.contains(".windowStyle(.hiddenTitleBar)"), true,
                    "搜索候选歌词: 独立小窗的透明标题栏由场景的 .windowStyle(.hiddenTitleBar) 负责")
        expectEqual((read("LyricsManager/SheetWindowAffordances.swift") ?? "").contains("titlebarAppearsTransparent = "), false,
                    "搜索候选歌词: 不在窗口上手设 titlebarAppearsTransparent(激活时会被 SwiftUI 盖回去)")
        expectEqual(!sheet.contains("Button(L10n.t(\"关闭\"))")
                    && sourceHas(sheet, "Button(\"\") { dismiss() }\n .keyboardShortcut(.cancelAction)\n .opacity(0)"), true,
                    "搜索候选歌词: 不画「关闭」,Esc 由不可见的按钮接")
        // 宿主只剩独立窗口一种(11 章决策 130、131):sheet 那几支(采纳后关窗、右上角「关闭」、玻璃替身)别再长回来,
        // 第一次开按场景的 .defaultSize,宽到两栏对照摆得出来。
        expectEqual(!sheet.contains("standaloneWindow") && !sheet.contains("keepsOpenAfterApply") && !sheet.contains("presentedAsSheet")
                    && sourceHas(read("App.swift") ?? "", "LyricsQuickSearchWindow() } .defaultSize(LyricsSearchSheet.defaultSize)"), true,
                    "搜索候选歌词: 只有独立窗口一种宿主,第一次开按 defaultSize")
        expectEqual(sheet.components(separatedBy: "markInstrumentalAction\n").count - 1, 2,
                    "采纳候选入口: 「纯音乐」「已匹配曲目 · 无歌词文本」两个空状态里有「标为纯音乐」")
        // 「搜索歌词…」独立小窗算「当前使用」的正文指纹取条目里存着的那份:标了纯音乐时 lyrics 是空的,撤标之后
        // 判据会退成只比来源。
        expectEqual((read("LyricsManager/LyricsQuickSearchWindow.swift") ?? "")
                        .components(separatedBy: "let lyrics = cached?.storedLyrics ?? \"\"").count - 1 == 2, true,
                    "采纳候选入口: 「当前使用」的正文指纹取 storedLyrics")
        let manager = read("LyricsManager/LyricsManagerView.swift") ?? ""
        // 歌词管理指定的那一首按 key 原样取:lookup 会按正在播放的快照、时长变体去认,同名的另一份录音在放时取错。
        // 歌词管理把选中那首交给窗口,窗口采纳 / 撤销采纳 / 自动匹配之后告诉它,它重载编辑框、挂结论。
        expectEqual(quick.contains("let stored = EnrichCacheReader.storedEntry(forKey: key)")
                    && manager.contains("AppActions.shared.openLyricsSearch(for: LyricsSearchTarget(")
                    && quick.contains("if result.ok { AppActions.shared.lyricsSearchApplied.send(context.key) }")
                    && quick.contains("AppActions.shared.lyricsSearchRematched.send(")
                    && manager.contains(".onReceive(AppActions.shared.lyricsSearchApplied) { key in")
                    && manager.contains(".onReceive(AppActions.shared.lyricsSearchRematched) { result in"), true,
                    "采纳候选入口: 歌词管理开的那一首按 key 取「当前使用」指纹,采纳 / 自动匹配之后回报歌词管理")
        // 搜哪一首由打开的入口定,窗口读的时候不清:新开的窗口 .task 和刷新信号各读一遍,读一次就清的话后一次又换回正在放的那首。
        let actions = read("Settings/AppActions.swift") ?? ""
        expectEqual(!quick.contains("lyricsSearchTarget = nil")
                    && sourceHas(actions, "return { [weak self] in\n self?.lyricsSearchTarget = nil\n present()\n }")
                    && sourceHas(actions, "lyricsSearchTarget = target\n present()"), true,
                    "采纳候选入口: 搜哪一首由打开的入口写,窗口读时不清")
        // 编辑缓冲跟「这是哪首」绑在一起:换选中的旁路(右键菜单、「定位」、全选)先问有没有没保存的改动;删掉正在改的那首、
        // 详情页卸载再装回来时编辑状态跟着收口,不把上一首的底稿带到下一首。
        expectEqual(manager.contains("let editingThis = editMode != .preview && editingKey == summary.key")
                    && manager.contains("guard select(key), scroll else { return }")
                    && manager.contains("listSelectionChanged(Set(selectableFiltered.map(\\.key)))")
                    && manager.contains("if editBase?.key == key { captureEditBase() } else { endEditing() }")
                    && manager.contains("if editingKey == key, isEditorDirty { return }")
                    && manager.contains("if line.tone == .changed, editingKey == key, !isEditorDirty { loadDetail(key: key) }")
                    && manager.components(separatedBy: "dropEditorIfEntryGone()").count - 1 >= 4
                    && manager.contains("!showSongVersions, !windowFrame.hasAttachedSheet"), true,
                    "歌词管理: 右键菜单、「定位」、全选、删除、详情页重装、换歌跟随都不冲掉没保存的编辑")
        expectEqual(manager.contains("editMode != .preview && editorBufferDiffers")
                    && manager.components(separatedBy: "discardStalePreviewBuffer()").count - 1 >= 2, true,
                    "歌词管理: 预览状态下缓冲跟盘上不一样不算未保存的修改,进编辑前按盘上重载")
        expectEqual([("lyrics", "lyricsBodyEdit"), ("word", "wordBodyEdit"), ("tr", "trBodyEdit"), ("roma", "romaBodyEdit")].allSatisfy {
                        sourceHas(manager, "if editMode == .preview { logPreviewBufferWrite(\"\($0.0)\", key: key, edit: \($0.1), body: newBody) return }")
                    }
                    && sourceHas(manager, "defer { if let summary = store.summary(forKey: key) { resetBodyEdits(title: summary.title, artist: summary.artist, split: true) } } guard editorBufferDiffers else { return }"), true,
                    "歌词管理: 预览时四格正文都不往完整原文写回,进编辑前按完整原文重拆正文")
        let design = read("Settings/SettingsDesignSystem.swift") ?? ""
        expectEqual(design.contains(".glassEffect(.regular.interactive(), in: Capsule())\n                .modifier(GlassMenuFeedback())")
                    && design.contains(".onHover { hovering = $0 }")
                    && design.contains("NSMenu.didEndTrackingNotification")
                    && design.contains("glassEffect(.regular.interactive(), in: Capsule())\n                .modifier(GlassMenuFeedback())\n        } else {\n            background("), true,
                    "设计系统: 玻璃菜单(「⋯」、菜单胶囊)自己补悬停 / 展开反馈(菜单接走鼠标事件,外层可交互玻璃收不到)")
        expectEqual((read("LyricsManager/LyricsSearchSheet.swift") ?? "").contains(".settingsHoverRow(cornerRadius: 13, inset: 0)")
                    && (read("ListeningHeatmapView.swift") ?? "").contains(".modifier(HeatmapCellHover())")
                    && (read("OnboardingView.swift") ?? "").contains("if inside { hoveredDot = i }")
                    && (read("MenuBar/MenuBarPanel.swift") ?? "").contains("Color.primary.opacity(enabled && hovering ? 0.06 : 0)")
                    && (read("LyricsManager/LyricsManagerParts.swift") ?? "").contains("isRunning && hoveringCard ? 0.05 : 0"), true,
                    "悬停反馈: 候选歌词行、热度图格子、引导页进度点、面板归零、自动匹配进度卡")
        expectEqual(sourceHas(read("UI/LyricsWindowView.swift") ?? "",
                              ".buttonStyle(SettingsGlassHoverButtonStyle()) .environment(\\.colorScheme, .dark) .clearGlassCapsule(rim:"), true,
                    "歌词窗口: 封面上「暂无歌词」的「搜索歌词…」按深色外观画悬停,淡底是提亮不是压暗")
        expectEqual((read("LyricsManager/LyricsQuickSearchWindow.swift") ?? "")
                        .contains("title: EnrichCacheKeys.normalizedTitle(EnrichCacheKeys.strippingDurationVariantTitle(summary.title))")
                    && manager.contains("AppActions.shared.openLyricsSearch(for: LyricsSearchTarget(summary: summary))"), true,
                    "歌词管理: 搜索候选歌词的歌名去掉时长变体位「~durN」、再按自动解析同一份归一")
        expectEqual(sheet.contains("private var effectiveCurrentSource: String? { appliedSource ?? host.source }")
                    && sourceHas(sheet, ".onChange(of: markedInstrumental) { _, _ in\n            storedCandidate = makeStoredCandidate()")
                    && sheet.contains("[originalArtist, originalTitle, originalAlbum, songKey, String(durationSecs)]")
                    && sheet.contains("String(Self.byteHash(c.lyrics)), String(Self.byteHash(current.lyrics))"), true,
                    "搜索候选歌词: 逐批回调读宿主的最新值、撤标后重建「当前使用」、同名另一份录音也重搜、对照缓存看时间轴")
        expectEqual((read("LyricsManager/LyricsSearchService.swift") ?? "").contains("if handle.isCancelled { process.terminate() }"), true,
                    "搜索候选歌词: 取消落在登记和起进程之间时,进程起来之后马上停")
        expectEqual((read("LyricsManager/EnrichEditChannel.swift") ?? "")
                        .contains("return await Task.detached(priority: .userInitiated) { await deliver(data) }.value"), true,
                    "改动请求: 交出去之后不跟调用方一起取消,轮询不空转")
        expectEqual(manager.contains("if case let .only(wanted) = kindFilter, kind != wanted { return false }")
                    && manager.contains("statusFilter.matches(statusFacts(s, kind: kind))"), true,
                    "歌词管理: 歌词类型和状态胶囊跟设置页统计同一个阶梯(LyricsKind.classify)")
        let managerParts = read("LyricsManager/LyricsManagerParts.swift") ?? ""
        let songTable = read("LyricsManager/LyricsManagerSongTable.swift") ?? ""
        expectEqual(managerParts.contains(".onChange(of: stampDraft) { _, draft in")
                    && managerParts.contains("shiftIndices(afterRemoving: removed)")
                    && managerParts.contains("main.lines[index].timesMs.map")
                    && managerParts.contains("private var secondaryPairs: [Int: Int] { secondary.map { $0.pairing(to: main) } ?? [:] }"), true,
                    "逐句编辑: 时间戳边敲边写回、还原删行后焦点跟着挪、多时间戳的行逐个认当前句、译文按配对表挂")
        expectEqual((manager + managerParts).components(separatedBy: "!summary.hasLyrics || summary.isInstrumental").count - 1, 2,
                    "歌词管理: 标了纯音乐的条目存着歌词也显示「纯音乐」(列表行、详情页标签)")
        expectEqual(manager.contains("LyricsWordTimingEdit.editableText(yrc: loadedYRC)")
                    && manager.contains("LyricsWordTimingEdit.apply(edited: editedWordText, yrc: loadedYRC, lrc: lyrics)")
                    && manager.contains("store.saveEdit(key: key, lyrics: lyrics, tr: tr, roma: roma, yrc: yrc,")
                    && manager.contains("trLang: trLang.isEmpty ? nil : trLang, kanaUser: kanaUser, undoable: true)")
                    && manager.contains("carryOffset(summary, from: before, to: (after.lyrics, after.yrc))"), true,
                    "歌词管理: 逐字歌词的编辑框只改字、套回逐字,只改字时单曲偏移跟着搬")
        // 预览时间列:▶ 不进排版、悬停状态在每一行自己身上;图标进排版的话悬停会来回切换停不下来(11 章决策 61)。
        let previewRow = (managerParts.components(separatedBy: "private struct LyricsManagerPreviewRow: View").dropFirst().first ?? "")
            .components(separatedBy: "/// 当前句逐字染色的上面那层").first ?? ""
        expectEqual(!previewRow.isEmpty && previewRow.contains("@State private var hovered = false")
                    && !managerParts.contains("hoveredTime"), true,
                    "歌词管理: 预览的悬停状态在每一行自己身上,不放在整张预览上")
        expectEqual(previewRow.contains(".overlay(alignment: .leading) {") && previewRow.contains("Image(systemName: \"play.fill\")")
                    && !previewRow.contains("HStack(spacing: 4)"), true,
                    "歌词管理: 预览时间列的 ▶ 画在 overlay 里,不进排版")
        // 逐句格子只有焦点所在那一句是输入框,其余画成文字:每句都是输入框的话滚动时边滚边建,掉帧(11 章决策 65)。
        let lineEditorSource = managerParts.components(separatedBy: "struct LyricsManagerLineEditor: View").dropFirst().first ?? ""
        expectEqual(lineEditorSource.contains("if active {")
                    && lineEditorSource.components(separatedBy: "TextField(\"\", text: Binding(get: { text }, set: onChange))").count - 1 == 1
                    && lineEditorSource.contains(".onTapGesture { location in"), true,
                    "歌词管理: 逐句格子只有焦点所在那一句是输入框,其余画成文字、点上去才换")
        // 列表行不放悬停按钮:会盖住来源和小标记(11 章决策 66)。
        let songRowSource = (managerParts.components(separatedBy: "struct LyricsManagerSongRow: View").dropFirst().first ?? "")
            .components(separatedBy: "/// 按专辑分组时的组头").first ?? ""
        expectEqual(!songRowSource.isEmpty && !songRowSource.contains(".onHover"), true,
                    "歌词管理: 列表行不放悬停按钮")
        // 模式切换高亮实际显示的那一档,这首没有的那一档不亮。
        expectEqual(managerParts.contains("shown == option ? Color.accentColor : Color.clear")
                    && manager.contains("shown: effectiveDisplayMode(summary),"), true,
                    "歌词管理: 模式切换高亮这首实际显示的那一档")
        // 开窗、换歌只选中不滚动,只有「定位」滚动(11 章决策 64)。
        expectEqual(manager.components(separatedBy: "focusCurrentlyPlaying(scroll: false)").count - 1, 2,
                    "歌词管理: 开窗和换歌只选中正在播放的那首,列表不滚动")
        // 按专辑分组时组头和歌摊平成一层交给表格,组头是选不中的一行(11 章决策 70)。
        expectEqual(manager.contains("entries: groupByAlbum ? .grouped(albumEntries) : .flat(sortedFiltered),")
                    && !manager.contains("ForEach(group.items)")
                    && sourceHas(songTable, "func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {\n parent.entries.key(at: row) != nil"), true,
                    "歌词管理: 按专辑分组摊平成一层,组头是不能选中的一行")
        // 播放器没报歌手(网易云云盘里没匹配到曲库的歌)时,列表和详情显示引擎认出来的歌手;查缓存、写回仍用键里的(03 章决策 32)。
        let storeSource = read("LyricsManager/EnrichCacheStore.swift") ?? ""
        expectEqual(storeSource.contains("let inferredArtist = parts.artist.isEmpty")
                    && storeSource.contains("var shownArtist: String { artist.isEmpty ? inferredArtist : artist }")
                    && managerParts.contains("summary.shownArtist.isEmpty ? L10n.t(\"未知歌手\") : summary.shownArtist")
                    && manager.contains("Text(summary.shownArtist.isEmpty ? L10n.t(\"未知歌手\") : summary.shownArtist)"), true,
                    "歌词管理: 播放器没报歌手时列表和详情显示引擎认出来的歌手")
        // 预览当前句的逐字染色:逐帧时钟在 overlay 里、不进排版,时间基准跟歌词窗口一样(11 章决策 71)。
        let karaokeOverlay = (managerParts.components(separatedBy: "private struct LyricsManagerKaraokeOverlay: View").dropFirst().first ?? "")
            .components(separatedBy: "/// 逐字染色那一层里,一段字是第几段").first ?? ""
        expectEqual(previewRow.contains(".overlay(alignment: .topLeading) {")
                    && sourceHas(previewRow, "LyricsManagerKaraokeOverlay(segments: segments, isPlaying: isPlaying, pausedMs: pausedMs,\n                                                    offsetMs: karaokeOffsetMs,")
                    && karaokeOverlay.contains("FrameTimeline(minimumInterval: Self.refreshInterval, paused: !isPlaying)")
                    && karaokeOverlay.contains("LyricsManagerKaraokeHost(clock: clock, content: AnyView(")
                    && karaokeOverlay.contains(".textRenderer(LyricsManagerKaraokeRenderer(")
                    && sourceHas(karaokeOverlay, "return (coordinator.anchor?.extrapolatedPositionMs(now: date) ?? coordinator.pausedPositionMs ?? 0)\n            + (offsetMs ?? coordinator.currentLyricsOffsetMs)"),
                    true, "歌词管理: 预览当前句的逐字染色画在 overlay 里,时间基准含歌词偏移(搜索候选传它自己的偏移)")
        // 换句过渡:各行同一个字重(当前句只换颜色,不重新折行),颜色和逐字染色那一层按同一条曲线淡入淡出。
        expectEqual(!managerParts.contains("weight: isCurrent ? .semibold : .regular")
                    && previewRow.contains(".animation(LyricsManagerPreviewMotion.line, value: isCurrent)")
                    && sourceHas(previewRow, "owner: LyricsKaraokeLayerOwner(lease: karaokeLease, key: index))\n.transition(isPlaying ? LyricsManagerPreviewMotion.karaokeLayer : .identity)")
                    && managerParts.components(separatedBy: ".transition(isPlaying ? LyricsManagerPreviewMotion.karaokeLayer : .identity)").count == 3
                    && !managerParts.contains(".transition(LyricsManagerPreviewMotion.karaokeLayer)")
                    && managerParts.contains("static let karaokeLayer: AnyTransition = .asymmetric(insertion: .identity, removal: .opacity)")
                    && !managerParts.contains("pausedMs: pausedMs)\n                            .transition(.opacity)")
                    && sourceHas(karaokeOverlay, "text\n.font(.system(size: 16))"),
                    true, "歌词管理: 预览换句时颜色淡入淡出、逐字染色层进场直接出现(不吃掉第一个字)退场淡出(暂停时不做过渡),字重不变")
        // 逐字染色那一层只在它那句还是当前句(或刚换走、还在淡出)时画:外层过渡停住时换走的层还留在树里,不能一句句留成实色。
        // 行容器每次重算当前句时登记,正文按行号、对照栏按那份自己的句号(11 章决策 199)。
        let previewRowsBody = sourceBody("struct LyricsManagerPreviewRows: View, Equatable", in: managerParts)
        expectEqual([sourceHas(karaokeOverlay, ".opacity(owner.lease.allowsDrawing(owner, at: date) ? 1 : 0)"),
                     sourceHas(previewRowsBody, "let _ = karaokeLease.note(main: current, compare: compareIndex)"),
                     sourceHas(previewRowsBody, "compareCurrentIndex: compareLine == nil ? nil : compareIndex,"),
                     sourceHas(previewRowsBody, "&& a.karaokeLease === b.karaokeLease"),
                     sourceHas(previewRow, "LyricsKaraokeLayerOwner(lease: karaokeLease, compare: true, key: $0)"),
                     sourceHas(managerParts, "if let segments = shownKaraoke, let karaokeOwner {\n LyricsManagerKaraokeOverlay(segments: segments, isPlaying: isPlaying, pausedMs: pausedMs,\n owner: karaokeOwner)"),
                     sourceHas(managerView, ".environment(\\.previewHostVisible, windowSurface.isVisible)")],
                    [true, true, true, true, true, true, true],
                    "歌词管理: 逐字染色层只画当前句和刚换走在淡出的那句;歌词管理窗口把可见性传给预览(进 debug/state)")
        // 预览的滚动容器是 AppKit NSScrollView,跟随播放一次落位、clip view 图层上挂加法动画由渲染服务播;别换回 SwiftUI ScrollView + scrollTo
        //(11 章决策 146),也别换回主线程逐帧推的 animator(换句那一刻主线程一忙就被吃掉前半截,11 章决策 187)。
        let previewScroll = read("LyricsManager/LyricsPreviewScrollView.swift") ?? ""
        expectEqual(managerParts.contains("LyricsPreviewScrollView(scrollRequest: scrollRequest, topFadeHeight: Self.topFadeHeight,")
                    && !managerParts.contains("ScrollViewReader { proxy in\n            ScrollView {\n                LazyVStack(alignment: .leading, spacing: 13)")
                    && managerParts.contains(".lyricsPreviewRowFrame(index)")
                    && previewScroll.contains("CABasicAnimation(keyPath: \"bounds.origin.y\")")
                    && previewScroll.contains("animation.isAdditive = true")
                    && sourceHas(previewScroll, "clip.scroll(to: origin)\n scrollView.reflectScrolledClipView(clip)\n if animated { slide(clip, by: slideDistance(shown - origin.y, clip)) }")
                    && sourceHas(previewScroll, "guard rowBox.stack != nil else { return distance }")
                    && !previewScroll.contains("animator()")
                    && previewScroll.contains("static var scrollAnimationDuration: TimeInterval { 0.45 }")
                    && previewScroll.contains("host.safeAreaRegions = []")
                    && previewScroll.contains("if event.momentumPhase.isEmpty, event.phase.isEmpty || event.phase.contains(.began) || event.phase.contains(.changed) {\n            onUserScroll?()"),
                    true, "歌词管理: 预览滚动用 NSScrollView、渲染服务播的加法动画滚到当前句,手动滚动暂停跟随(惯性阶段不算)")
        // 滚动容器每轮布局都调 relayout:只比尺寸、不量内层宿主;内容总高由内容自己报上来(15 章决策 109、11 章决策 187)。
        let previewRelayout = sourceBody("func relayout()", in: previewScroll)
        expectEqual(previewRelayout.contains("guard width != laidOutWidth || height != laidOutHeight else { return }")
                    && !previewScroll.contains("sizeThatFits(")
                    && previewScroll.contains("Color.clear.preference(key: LyricsPreviewContentHeightKey.self, value: proxy.size.height)")
                    && sourceHas(previewScroll, ".onPreferenceChange(LyricsPreviewContentHeightKey.self) { [weak self] height in\n self?.contentHeightChanged(height)"),
                    true, "歌词管理: 预览在布局里只比尺寸、不量内层宿主,总高由内容自己报")
        // 嵌在窗口里的托管视图(预览内容、逐字染色那一层)刷新时不置父类的 needsUpdateConstraints:不然这一下沿父视图报到窗口根,
        // 逐字染色每帧都让整扇窗重排、重算最小尺寸,换句滚动只剩一两帧(11 章决策 187)。
        // 但自己那一趟约束更新不能省:NSHostingView 在那一趟里推进隐式动画,省掉了换句颜色、逐字染色层的退场都停在起点,
        // 唱过的句子一句句留成实色(11 章决策 199)。待更新记在自己这里、getter 照报,layout 里先跑这一子树的约束更新;
        // 直接调 updateConstraints() 不推进动画,getter 不报也不推进(复现程序实测)。
        let quietHost = sourceBody("class QuietHostingView<Content: View>: NSHostingView<Content>", in: previewScroll)
        expectEqual([sourceHas(quietHost, "get { updatePending || super.needsUpdateConstraints }"),
                      sourceHas(quietHost, "if newValue {\n updatePending = true\n needsLayout = true\n } else {\n updatePending = false\n super.needsUpdateConstraints = false\n }"),
                      sourceHas(quietHost, "override func layout() {\n if updatePending { updateConstraintsForSubtreeIfNeeded() }\n updatePending = false\n super.layout()\n }"),
                      !quietHost.contains("super.needsUpdateConstraints = true"),
                      !quietHost.contains("super.needsUpdateConstraints = newValue")],
                    [true, true, true, true, true],
                    "歌词预览: QuietHostingView 不往上报约束失效,但自己那一趟约束更新照跑(隐式动画才走得完)")
        expectEqual(previewScroll.contains("let host = QuietHostingView<AnyView>(rootView: AnyView(EmptyView()))")
                    && !previewScroll.contains("NSHostingController")
                    && managerParts.contains("private final class LyricsManagerKaraokeHostingView: QuietHostingView<AnyView> {")
                    && songTable.contains("host = QuietHostingView(rootView: content)"),
                    true, "歌词预览 / 歌词管理列表: 内容宿主、逐字染色宿主、列表单元格都是 QuietHostingView,刷新不往窗口根报约束失效")
        // 换句滑动那 0.45 秒里 clip view 已在目标位置、图层还在路上:落在可视区里的鼠标事件在本地事件监听里改写成画面上那一点,
        // 按住到松开用按下时那一份滑动量(11 章决策 189)。SwiftUI 按窗口正在分发的事件取位置:在 hitTest / 视图的 mouseDown 里挪点
        // 不生效,在 mouseDown 里先停住滑动会让这次按下作废,两种都别回去。
        let redirectBody = sourceBody("private func redirect(_ event: NSEvent) -> NSEvent", in: previewScroll)
        expectEqual([sourceHas(previewScroll, "eventMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.redirectedEvents) { [weak self] event in"),
                     sourceHas(redirectBody, "pressOffset = contains(event) ? shownOffset() : nil"),
                     sourceHas(redirectBody, "case .leftMouseUp, .rightMouseUp, .otherMouseUp:\n offset = pressOffset\n pressOffset = nil"),
                     sourceHas(redirectBody, "return Self.shifted(event, by: offset, in: document) ?? event"),
                     sourceHas(previewScroll, "point.y += view.isFlipped ? offset : -offset"),
                     sourceHas(previewScroll, "scrollView.shownOffset = { [weak coordinator] in coordinator?.shownOffset() }"),
                     sourceHas(sourceBody("func shownOffset() -> CGFloat?", in: previewScroll),
                               "let offset = shownOriginY(clip) - clip.bounds.origin.y"),
                     sourceHas(previewScroll, "if let e = event(.leftMouseDown) { NSApp.sendEvent(e) }"),
                     previewScroll.contains("override func hitTest("),
                     previewScroll.contains("override func mouseDown(")],
                    [true, true, true, true, true, true, true, true, false, false],
                    "歌词预览: 换句滑动途中的鼠标事件在分发之前改写到画面位置,点中、悬停的都是画面上那一句,滑动本身不停")
        expectEqual(sourceHas(sourceBody("private func updatePosition()", in: managerParts), "playback.tracksCurrent = highlight == .playingLine"),
                    true, "歌词预览: 按候选自己的时间轴找当前句时不转发播放侧的当前句,换句不多重算一遍")
        expectEqual([previewScroll.contains("coordinator.settle = request.animated ? nil : request"),
                     previewScroll.contains("if pending == nil, let settle { pending = settle }"),
                     previewScroll.contains("coordinator?.settle = nil")], [true, true, true],
                    "歌词管理: 换显示档 / 换歌那次不带动画的定位,新行位置送到时按它再对一次;用户一滚就作废")
        // 标签和小标记的颜色都读 LyricsFeatureTint,跟搜索候选歌词面板同一份,不在调用点各写一份(11 章决策 79)。
        let headerTagsSource = (manager.components(separatedBy: "private func headerTags(").dropFirst().first ?? "")
            .components(separatedBy: "private func factsRow(").first ?? ""
        let paletteTints = [".blue", ".green", ".purple", ".orange", ".indigo", ".teal", ".red", ".pink", ".mint", ".cyan",
                            ".brown", ".yellow"]
        let searchSheetSource = read("LyricsManager/LyricsSearchSheet.swift") ?? ""
        expectEqual(!songRowSource.isEmpty && !headerTagsSource.isEmpty
                    && !paletteTints.contains(where: { songRowSource.contains("tint: \($0)") || headerTagsSource.contains("tint: \($0)") })
                    && songRowSource.contains("LyricsFeatureTint.wordTiming") && headerTagsSource.contains("LyricsFeatureTint.wordTiming")
                    && searchSheetSource.contains("characteristicBadge(L10n.t(\"逐字时间轴\"), \"text.word.spacing\", LyricsFeatureTint.wordTiming)"),
                    true, "歌词管理: 标签和小标记的颜色读 LyricsFeatureTint,跟搜索候选歌词面板同一份")
        // 状态胶囊全都摆在侧栏那一行,每一档都在(11 章决策 80、191)。
        expectEqual(manager.contains("private static let statusOrder: [LyricsManagerStatus] = [.all, .missing, .instrumental, .adjusted, .lowConfidence]")
                    && Set(LyricsManagerStatus.allCases) == [.all, .missing, .instrumental, .adjusted, .lowConfidence], true,
                    "歌词管理: 状态胶囊全都在侧栏那一行,每一档都在")
        expectEqual(sourceBytes(storeSource, contain: "lyricsScore: entry[\"lyrics_score\"] as? Int ?? 0")
                    && sourceBytes(manager, contain: "isLowConfidence: LyricsManagerStatus.isLowConfidence(score: s.lyricsScore, kind: kind,")
                    && sourceBytes(manager, contain: "hasManualPick: !s.manualPickSHA.isEmpty")
                    && sourceBytes(manager, contain: "isConfirmed: s.isConfirmed")
                    && sourceHas(storeSource, "isConfirmed: !((entry[LyricsConfirmation.entryKey] as? String) ?? \"\").isEmpty"),
                    true, "歌词管理: 「低可信」胶囊读条目的 lyrics_score,按 isLowConfidence 认,手动采纳的、认可过的不算")
        // 「歌词正确」只记认可:走 confirm_lyrics,带上看着的那份正文的指纹,不走 save_edit;字段名、错误码跟引擎一致。
        let confirmBody = sourceBody("func setConfirmed(key: String, _ value: Bool, lyrics: String)", in: storeSource)
        let engineDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lyrimuse-engine")
        let confirmGo = (try? String(contentsOf: engineDir.appendingPathComponent("lyricsconfirm.go"), encoding: .utf8)) ?? ""
        let entryGo = (try? String(contentsOf: engineDir.appendingPathComponent("enrich.go"), encoding: .utf8)) ?? ""
        expectEqual(confirmBody.contains("commit(\"confirm_lyrics\"") && confirmBody.contains("ManualPickLock.fingerprint(lyrics: lyrics)")
                    && !confirmBody.contains("save_edit")
                    && sourceHas(sourceBody("private func setConfirmed(_ key: String)", in: manager), "store.setConfirmed(key: key, true, lyrics: loadedLyrics)")
                    && confirmGo.contains("lyricsConfirmErrChanged = \"\(LyricsConfirmation.changedCode)\"")
                    && entryGo.contains("`json:\"\(LyricsConfirmation.entryKey),omitempty\"`"),
                    true, "歌词管理: 「歌词正确」走 confirm_lyrics,字段名和错误码跟引擎一致")
        // 列表空着就出那一页说明:占位行也过筛选,不能因为有占位行就留一片空白。
        expectEqual(sourceHas(manager, "} else if store.unreadable != nil || sortedFiltered.isEmpty {") && !sourceHas(manager, "placeholderSummary == nil {\nemptyListState"),
                    true, "歌词管理: 列表空着就说明原因,不看有没有占位行")
        // 在某一类里搜不到时整库按同一个词数一遍,放在后台;跟列表筛选用同一个谓词。
        let countBody = sourceBody("private func countLibraryMatches()", in: manager)
        expectEqual(countBody.contains("Task.detached") && countBody.contains("matchesSearch(q)")
                    && countBody.contains("token == libraryMatchesToken")
                    && sourceHas(sourceBody("private var filtered: [EnrichCacheStore.Summary]", in: manager), "!s.matchesSearch(q)"),
                    true, "歌词管理: 全库首数在后台数,跟列表同一个谓词,条件变了就作废")
        // 选了歌手,专辑只列他的;换歌手时不属于他的专辑去掉。
        expectEqual(sourceHas(manager, "options: albumOptions.map")
                    && sourceBody("private var albumOptions", in: manager).contains("$0.normPrimaryArtist == artist")
                    && sourceBody("private var artistChip", in: manager).contains("dropAlbumOfOtherArtist()")
                    && sourceBody("private func dropAlbumOfOtherArtist()", in: manager).contains("albumOptions.contains(where: { $0.key == album })"),
                    true, "歌词管理: 专辑跟着选的歌手收窄,换歌手时去掉不是他的专辑")
        // 「会自动备份」:画界面只读后台查好的那份,没查到(刚开窗、刚换文件夹)时说会备份,答应过的照着备份;没答应的删之前在后台再查一次卷。
        let deleteBody = sourceBody("public func delete(keys: Set<String>, snapshot promised: Bool = false) async", in: storeSource)
        let wording = sourceBody("func deletionTakesSnapshot(count: Int) -> Bool {", in: storeSource)
        expectEqual([sourceHas(deleteBody, "var snapshot = promised || victims.count >= Self.autoSnapshotDeleteThreshold\nif !snapshot { snapshot = await Task.detached(priority: .userInitiated) { Self.missesTrash(lyricsDir: lyricsDir) }.value }\nif snapshot {"),
                     sourceBody("private var deletionNotice", in: manager).contains("store.deletionTakesSnapshot(count: pendingDeleteKeys.count)"),
                     sourceBody("private var batchSelectionPanel", in: manager).contains("store.deletionTakesSnapshot(count: picked.count)"),
                     sourceHas(wording, "guard let trashVolume, trashVolume.lyricsDir == Self.lyricsDir else { return true }"),
                     wording.contains("missesTrash("),
                     sourceHas(sourceBody("func refreshTrashVolume()", in: storeSource), "guard dir == Self.lyricsDir else { return }"),
                     sourceHas(sourceBody("private func performPendingDelete()", in: manager), "let promised = deletionNotice.promisesBackup\nTask {\nawait store.delete(keys: victims, snapshot: promised)"),
                     sourceCount(manager, "store.refreshTrashVolume()") == 2,
                     sourceHas(manager, ".onReceive(FeatureSettingsStore.shared.$lyricsDir.dropFirst().removeDuplicates().receive(on: DispatchQueue.main))")],
                    [true, true, true, true, false, true, true, true, true],
                    "歌词管理: 删除文案不在画界面时查卷,没查到不说错,换了歌词文件夹重查")
        // 弹确认框的菜单项带「…」。
        expectEqual(["清空全部缓存…", "清空全部时间轴校准…", "清空全部电台校准…"].allSatisfy { sourceBytes(manager, contain: "Label(L10n.t(\"\($0)\")") }
                    && sourceBody("private func multiItemMenu", in: manager).contains("删除选中的 %@ 条…"),
                    true, "歌词管理: 弹确认框的菜单项带「…」")
        // 逐句编辑也标出正在唱的那一句,找法同预览(11 章决策 81)。
        expectEqual(lineEditorSource.contains("LyricsPreviewText.currentRow(times: entries.map(\\.ms),")
                    && lineEditorSource.contains("row(index, isCurrent: index == current, changed: changed, sIndex: pairs[index])")
                    && sourceHas(manager, "focus: $focusedLine,\n                isNowPlaying: summary.key == nowPlayingKey)"), true,
                    "歌词管理: 逐句编辑标出正在唱的那一句")
        // 换分组、换排序之后滚回选中的那一首(11 章决策 75)。
        expectEqual(manager.contains(".onChange(of: groupByAlbum) { _, _ in revealSelection() }")
                    && manager.contains(".onChange(of: sortOption) { _, _ in revealSelection() }"), true,
                    "歌词管理: 换分组、换排序之后滚回选中的那一首")
        // 正在放的那首在列表行、多选清单里跟详情页头部一样用播放器给的封面(11 章决策 78)。
        expectEqual(songTable.contains("artwork: isNowPlaying ? nowPlaying.artwork : nil")
                    && manager.contains("listNowPlaying.update(key: nowPlayingKey, artwork: nowPlaying.artwork,")
                    && sourceHas(manager, "LyricsManagerCover(url: summary.coverURL, image: summary.key == nowPlayingKey ? nowPlaying.artwork : nil,\n                               size: 32, radius: 6)")
                    && managerParts.contains("LyricsManagerCover(url: summary.coverURL, image: artwork, size: 40, radius: 7)"), true,
                    "歌词管理: 正在放的那首在列表里用播放器给的封面")
        // 「清理无效记录」按 Core 的判据挑,正在放的那首不算,确认框只在开着时算正文(11 章决策 83)。
        expectEqual(manager.contains("LyricsManagerCleanup.isInvalid(artist: $0.shownArtist, kind: Self.kind($0), isManual: $0.isManual,")
                    && manager.contains("return filteredCache.cleanup.filter { $0 != nowPlayingKey }")
                    && manager.contains("if showCleanupConfirm { Text(cleanupMessage) }"), true,
                    "歌词管理: 清理无效记录按 Core 判据挑,正在放的那首不算")
        // 「正在播放」那一行整行是按钮(11 章决策 82)。
        expectEqual(sourceHas(managerParts, "Button(action: onLocate) {\n            HStack(spacing: 10) {"), true,
                    "歌词管理: 「正在播放」整行点着定位")
        // 排序和分组记在 UserDefaults(11 章决策 84)。
        expectEqual(manager.contains("@AppStorage(\"np:lyricsManagerSortOption\") private var sortOption: LyricsSortOption = .updatedDescending")
                    && manager.contains("@AppStorage(\"np:lyricsManagerGroupByAlbum\") private var groupByAlbum = false"), true,
                    "歌词管理: 排序和分组下次开窗照旧")
        // 解析决策面板开着时换歌不跟随,面板读的那首不变(11 章决策 86)。
        expectEqual(manager.contains("guard followsPlayback, !isEditorDirty, editMode == .preview, !showDecisionSheet,"),
                    true, "歌词管理: 解析决策面板开着时换歌不跟随")
        // 审查之后那几处修法:搜索面板打开那一刻拍下查询词;多选标纯音乐一次请求;编辑中的那一行不受筛选;偏移输入走 Core 的
        // 解析(nan / inf / 1e20 直接转 Int 会崩);调偏移不再整库重建;逐句编辑一进来就有焦点,静态格子读屏能按(11 章决策 92)。
        expectEqual(manager.contains("AppActions.shared.openLyricsSearch(for: LyricsSearchTarget(")
                    && !manager.contains("$showSearchSheet")
                    && manager.contains("await store.setInstrumental(keys: keys, true, undoable: true)")
                    && manager.contains("if s.key == kept { return true }")
                    && manager.contains("guard let ms = LyricsOffsetInput.milliseconds(from: editedOffsetSeconds) else {")
                    && !manager.contains("Int((seconds * 1000).rounded())")
                    && !manager.contains("rebuildSummaries()")
                    && lineEditorSource.contains(".onAppear(perform: activateInitialLine)")
                    && lineEditorSource.contains(".accessibilityAction {"), true,
                    "歌词管理: 审查之后的修法(搜索面板快照、批量标纯音乐、编辑中的行留在列表、偏移输入、逐句编辑的焦点)")
        // 列表是自己管数据源的表格,行高固定 56、不量自动行高:滚到某一行一次就落准,AppKit 不估算行高(11 章决策 170,原来的估算行高见决策 62)。
        expectEqual(songTable.contains("static let rowHeight: CGFloat = 56")
                    && songTable.contains("table.rowHeight = Self.rowHeight")
                    && songTable.contains("table.usesAutomaticRowHeights = false")
                    && songTable.contains("table.intercellSpacing = .zero")
                    && songTable.contains("let origin = clip.constrainBoundsRect(proposed).origin")
                    && sourceHas(manager, "private func centerListRow(_ key: String) {\n DispatchQueue.main.async { songTable.center(key) }"), true,
                    "歌词管理: 列表行高固定 56,滚到一行按行号算、一次落准")
        let songCell = sourceBody("final class LyricsManagerSongCell: NSTableCellView", in: songTable)
        expectEqual(sourceCount(songCell, "host.frame =") == 1 && !sourceBody("override func resizeSubviews(withOldSize oldSize: NSSize)", in: songCell).contains(".insetBy(dx")
                    && sourceHas(songCell, "host.frame = NSRect(x: 0, y: 4, width: bounds.width, height: max(0, bounds.height - 8))"), true,
                    "歌词管理: 列表格子只在有了尺寸之后摆内容,不拿零大小的边框内缩出无穷大坐标")
        // 换数据才整表重载,只是行上的字变了就只重画屏上的行;不再挂 SwiftUI List(三万行时数据一变就整表比对一秒多,11 章决策 170)。
        let tableUpdate = sourceBody("func updateNSView(_ scroll: NSScrollView, context: Context)", in: songTable)
        expectEqual(!manager.contains("List(selection:") && !manager.contains("ScrollViewReader")
                    && tableUpdate.contains("sameData: entries.isSameArray(as: old.entries),")
                    && tableUpdate.contains("rowInputsChanged: query != old.query || pins != old.pins || language != old.language)")
                    && tableUpdate.contains("case .reload: coordinator.reload()")
                    && tableUpdate.contains("case .visibleRows: coordinator.refreshVisibleRows()")
                    && sourceHas(songTable, "a.count == b.count && a.withUnsafeBufferPointer { pa in b.withUnsafeBufferPointer { pa.baseAddress == $0.baseAddress } }"), true,
                    "歌词管理: 列表换了一份数据才整表重载,同一份数组只重画屏上的行")
        // 选中双向同步:用户点的经 tableViewSelectionDidChange 报上来,代码改的选中按 key 换算成行号写回表格(屏幕外的行当场对上,
        // 11 章决策 91);代码在改表格期间表格报上来的不算。换了数据之后按 key 把选中对回去。外层 onReceive 列表那份选中
        // (11 章决策 89)。
        let tableReload = sourceBody("func reload()", in: songTable)
        expectEqual(manager.contains("selection: listSelection,")
                    && manager.contains(".onReceive(listSelection.$keys) { keys in listSelectionChanged(keys) }")
                    && manager.contains("if listSelection.keys != keys { listSelection.keys = keys }")
                    && songTable.contains("selectionSink = selection.$keys.sink { [weak self] keys in")
                    && songTable.contains("let rows = LyricsManagerListTable.rows(of: keys, count: entries.count, key: entries.key(at:))")
                    && songTable.contains("table.selectRowIndexes(rows, byExtendingSelection: false)")
                    && sourceHas(songTable, "guard !applyingSelection, let table else { return }\n let keys = LyricsManagerListTable.keys(atRows: table.selectedRowIndexes, key: parent.entries.key(at:))")
                    && sourceHas(tableReload, "applyingSelection = true\n table.reloadData()\n applyingSelection = false\n applySelection(parent.selection.keys)")
                    && !manager.contains("store.summaries.first(where:"), true,
                    "歌词管理: 列表选中双向同步,代码改的选中按 key 写回表格,换数据后对回去")
        // 右键菜单按点在哪一行现建:点在选中区里是整个选区,点在没选中的行上是那一行,空白处和组头是空集(只给「全选」)。
        expectEqual(songTable.contains("for item in parent.menu(menuKeys(clickedRow: table.clickedRow)) { menu.addItem(item.menuItem()) }")
                    && songTable.contains("return LyricsManagerListTable.menuKeys(clickedRow: clickedRow, selectedRows: table.selectedRowIndexes,")
                    && manager.contains("menu: { keys in listMenu(keys) },")
                    && !sourceBody("private func listMenu(_ keys: Set<String>) -> [LyricsManagerListMenuItem]", in: manager).contains("selectedKeys"), true,
                    "歌词管理: 右键菜单按点在哪一行定作用于哪几首,不读 selectedKeys")
        // 右键点没选中的歌:表格在 menu(for:) 里先把选中收到那一行(照用户点选往上报,经 listSelectionChanged),再交给 AppKit
        // 建菜单;有没保存的修改时不跟。
        let rightClick = sourceBody("final class LyricsManagerSongTableView: NSTableView", in: songTable)
        let rightClicked = sourceBody("func rightClicked(row: Int)", in: songTable)
        expectEqual(songTable.contains("let table = LyricsManagerSongTableView()")
                    && sourceHas(rightClick, "let row = row(at: convert(event.locationInWindow, from: nil))\n (delegate as? LyricsManagerSongTable.Coordinator)?.rightClicked(row: row)\n return super.menu(for: event)")
                    && sourceHas(rightClicked, "guard let table, let rows = LyricsManagerListTable.rightClickSelection(\n clickedRow: row, selectedRows: table.selectedRowIndexes,\n mayMoveSelection: parent.rightClickMovesSelection(), key: parent.entries.key(at:)) else { return }\n table.selectRowIndexes(rows, byExtendingSelection: false)")
                    && !rightClicked.contains("applyingSelection")
                    && manager.contains("rightClickMovesSelection: { !isEditorDirty })"), true,
                    "歌词管理: 右键点没选中的歌先把选中收到那一行,有没保存的修改时不跟")
        // 换一首歌只让主线程停一下(11 章决策 172):详情跟选中同一拍载好,详情页 onChange(key) 见到载好了不重载;同组写法走
        // 同曲索引,不整表建 songMemberships();预览按理想高度排;标题和 ⌘⌫ 只数选中里看得见几首;表格写回选中先比选中行。
        let preload = sourceBody("private func preloadDetail(for keys: Set<String>)", in: manager)
        expectEqual(sourceHas(preload, "if editingKey == key, isEditorDirty { return }\n store.dismissEditError()\n if editingKey != key { endEditing() }\n loadDetail(key: key)"),
                    true, "歌词管理: 点回还在编辑的那首(搜索筛掉、选中空了又点回)时没保存的改动留着,不按盘上重载")
        let loadDetailBody = sourceBody("private func loadDetail(key: String)", in: manager)
        let preview = read("LyricsManager/LyricsPreviewScrollView.swift") ?? ""
        let store = read("LyricsManager/EnrichCacheStore.swift") ?? ""
        expectEqual(sourceHas(manager, "preloadDetail(for: keys)\n selectedKeys = keys\n }")
                    && sourceHas(manager, "preloadDetail(for: [key])\n selectedKeys = [key]\n return true")
                    && sourceHas(preload, "guard keys.count == 1, let key = keys.first, key != singleSelectedKey, store.summary(forKey: key) != nil else { return }")
                    && preload.contains("loadDetail(key: key)")
                    && sourceHas(manager, "endEditing()\n // 经 preloadDetail 换过来的已经载好了。\n if editingKey != newKey { loadDetail(key: newKey) }")
                    && sourceHas(loadDetailBody, "instrumentalFollowsGroup = followsGroupInReader(key: key)")
                    && sourceHas(sourceBody("private func followsGroupInReader(key: String)", in: manager),
                                 "EnrichCacheReader.songShareMembers(of: own).contains { $0 != key }")
                    && !sourceBody("private func followsGroupInReader(key: String)", in: manager).contains("songMemberships()")
                    && !loadDetailBody.contains("songMemberships()")
                    && store.contains("var keys = Set(EnrichCacheReader.songShareMembers(of: own))")
                    && sourceHas(preview, "content\n .fixedSize(horizontal: false, vertical: true)\n .coordinateSpace(name: LyricsPreviewRowFrameKey.space)")
                    && manager.contains(".disabled(selectedVisibleCount == 0)")
                    && sourceHas(manager, "let picked = selectedVisibleCount\n if picked > 1 {")
                    && !sourceBody("private var shortcutButtons: some View", in: manager).contains("selectedVisibleKeys")
                    && sourceHas(sourceBody("private var selectedVisibleCount: Int", in: manager),
                                 "visible = Set(filtered.lazy.filter { !$0.isSearching }.map(\\.key))")
                    && sourceHas(sourceBody("private var selectedVisibleCount: Int", in: manager),
                                 "return selectedKeys.reduce(0) { $0 + (visible.contains($1) ? 1 : 0) }")
                    && sourceHas(manager, "filteredCache.selectable = nil\n filteredCache.visibleKeys = nil")
                    && sourceHas(sourceBody("func applySelection(_ keys: Set<String>)", in: songTable),
                                 "if LyricsManagerListTable.selectionMatches(keys, selectedRows: table.selectedRowIndexes, key: entries.key(at:)) { return }\n let rows = LyricsManagerListTable.rows(of: keys"), true,
                    "歌词管理: 换一首歌时详情同一拍载好、同组写法走索引、预览按理想高度排、选中计数不整表排")
        let borrowedName = sourceBody("private func borrowedOffsetDisplayName(_ name: String, ownKey: String) -> String", in: manager)
        expectEqual(sourceHas(borrowedName, "EnrichCacheReader.songWritings(of: song).first { LyricsOffsetSiblings.name(ofWritingKey: $0) == name }")
                    && !borrowedName.contains("songMemberships()"), true,
                    "歌词管理: 换到偏移借自同曲别的写法的歌时,借来那条的名字从同曲索引里找,不整表建 songMemberships()")
        // 预览换歌原地换内容,不按 key 重建整个滚动容器:回到开头(在跟随就落到当前句),这一下不带换句过渡。
        let previewList = sourceBody("struct LyricsManagerPreviewList: View", in: managerParts)
        let previewRowsView = sourceBody("struct LyricsManagerPreviewRows: View, Equatable", in: managerParts)
        // 预览刷新只换变了的部分:滚动容器只在内容 `!=` 时换托管视图的根视图;内容按版本号比行,当前句在内容里自己重算;
        // 行不存闭包、按 `.equatable()` 跳过,`==` 漏比一个字段这一行改了就不重画;搜索小窗的对照格按输入记住同一份数组(11 章决策 196)。
        let previewRowEq = sourceBody("static func == (a: Self, b: Self) -> Bool", in: previewRow)
        let previewRowsEq = sourceBody("static func == (a: Self, b: Self) -> Bool", in: previewRowsView)
        func storedFields(_ source: String, until marker: String) -> [String] {
            let head = source.components(separatedBy: marker).first ?? ""
            return head.split(separator: "\n").compactMap { line -> String? in
                let words = line.split(whereSeparator: { $0 == " " || $0 == ":" }).map(String.init)
                guard let at = words.firstIndex(where: { $0 == "let" || $0 == "var" }), at + 1 < words.count,
                      words[..<at].allSatisfy({ $0.hasPrefix("@") || $0 == "private" }) else { return nil }
                return words[at + 1]
            }
        }
        let rowFields = storedFields(previewRow, until: "static func ==")
        let rowsFields = storedFields(previewRowsView, until: "static func ==")
        let missingRowFields = rowFields.filter { !["row", "compare", "readingPositionRaw", "hovered"].contains($0) && !previewRowEq.contains("a.\($0) ") }
        let missingRowsFields = rowsFields.filter { !["rows", "compare"].contains($0) && !previewRowsEq.contains("a.\($0) ") }
        let searchPreview = sourceBody("private func lyricsPreview(_ c: LyricsSearchService.Candidate, rows: PreviewRows,", in: read("LyricsManager/LyricsSearchSheet.swift") ?? "")
        expectEqual([sourceHas(previewScroll, "struct LyricsPreviewScrollView<Content: View & Equatable>: NSViewRepresentable {"),
                     sourceHas(previewScroll, "if coordinator.shownContent != content {\n coordinator.shownContent = content\n coordinator.contentStale = true\n }")
                        && sourceHas(sourceBody("func showContent()", in: previewScroll),
                                     "guard contentStale, let content = shownContent else { return }\n contentStale = false\n host?.rootView = AnyView("),
                     rowFields.count >= 15 && missingRowFields.isEmpty, rowsFields.count >= 15 && missingRowsFields.isEmpty,
                     !previewRow.contains("-> Void") && previewRow.contains("rowBody.lyricsPreviewRowFrame(index)"),
                     sourceHas(previewRowsView, "LyricsPreviewRowColumn(count: rows.count, spacing: Self.rowSpacing) { index in"),
                     previewRowsView.contains(".equatable()") && !previewList.contains("ForEach("),
                     previewRowsView.contains("pausedMs: isCurrent ? playback.pausedMs : nil")
                        && previewRowsView.contains("karaokeOffsetMs: isCurrent ? karaokeOffset : nil")
                        && previewRowsView.contains("comparePausedMs: compareLine == nil ? nil : playback.pausedMs"),
                     previewList.contains("let version = contentVersion.value(rows: rows, compare: compare)") && sourceHas(previewList, "version: version,\n mode: mode,"),
                     searchPreview.contains("compareCellsMemo.build(") && !searchPreview.contains(".map {")],
                    Array(repeating: true, count: 10),
                    "歌词预览: 只在内容变了时换根视图、行可比较且不存闭包、换句只发给新旧当前句、对照格记住同一份(行漏比 \(missingRowFields),内容漏比 \(missingRowsFields))")
        // 长内容只建视口附近的行:一次建满几千行,打开要停好几秒、内存涨几个 GB(11 章决策 204)。
        let previewColumn = read("LyricsManager/LyricsPreviewRowColumn.swift") ?? ""
        let previewColumnBody = sourceBody("struct LyricsPreviewRowColumn<Row: View>: View", in: previewColumn)
        expectEqual([sourceHas(previewList, "guard rows.count >= LyricsLayerRowWindow.previewPartialRows(isIntel: Self.isIntel) else { return nil }")
                        && sourceHas(previewList, "private static var isIntel: Bool {\n #if arch(x86_64)\n return true\n #else\n return false\n #endif\n }"),
                     sourceHas(previewList, "rowsID: rowsID, rowPlan: rowPlan(rowsID), rowBox: rowBox,"),
                     sourceHas(previewColumnBody, "if let built {\n LyricsPreviewRowsLayout(box: built.box, generation: built.generation) {\n ForEach(built.rows.filter { $0 < count }, id: \\.self) { index in"),
                     sourceHas(previewColumnBody, "VStack(alignment: .leading, spacing: spacing) {\n ForEach(0..<count, id: \\.self) { index in row(index) }"),
                     sourceHas(previewScroll, ".environment(\\.lyricsPreviewBuiltRows, plan == nil ? nil : LyricsPreviewBuiltRows("),
                     sourceHas(sourceBody("private func fillRows()", in: previewScroll),
                               "if rowBox.stack?.show(scrolls: scrolls, viewport: viewport, trims: true) == true { contentStale = true }"),
                     sourceHas(sourceBody("private func clipMoved()", in: previewScroll), "if !syncing { buildRows() }"),
                     sourceHas(sourceBody("private func clipMoved()", in: previewScroll),
                               "if !placing, !syncing, scroll != lastScroll { settle = nil }"),
                     sourceHas(previewScroll, "scrollView.onLayout = { [weak coordinator] in coordinator?.viewportChanged() }"),
                     sourceHas(previewScroll, "if rowPlan == nil { coordinator.showContent() }")],
                    Array(repeating: true, count: 10), "歌词预览: 几百行以上只建视口附近的行、滚动和改大小时补建,普通歌曲整份常驻")
        let previewAdopt = sourceBody("func adopt(_ new: LyricsPreviewRowPlan?, id: LyricsPreviewRowsID) -> Bool", in: previewScroll)
        expectEqual([sourceHas(previewList, ".onChange(of: rowsID) { _, _ in\n updatePosition()\n scrollToCurrent(animated: false)\n }"),
                     sourceHas(previewList, "LyricsPreviewRowsID(version: version, mode: mode, showsTimeColumn: showsTimeColumn,\n resetKey: resetKey, rowCount: rows.count)"),
                     sourceHas(previewColumn, "old?.resetKey == resetKey && old?.rowCount == rowCount"),
                     sourceHas(previewAdopt, "if keepsPlace, let place = readingPlace() { settle = place }"),
                     sourceHas(previewAdopt, "if !keepsPlace { anchor = nil }"),
                     sourceHas(previewScroll, "coordinator.relayout()\n if keepsPlace { coordinator.holdAnchor() }")],
                    Array(repeating: true, count: 6),
                    "歌词预览: 切原文 / 译文 / 读音、开关对照后当场重新对位,没在跟随时留住读到的那一行")
        expectEqual(manager.contains("resetKey: summary.key)")
                    && !sourceBody("private func lyricsArea(_ summary: EnrichCacheStore.Summary) -> some View", in: manager).contains(".id(")
                    && previewRowsView.contains(".transaction(value: resetKey) { $0.disablesAnimations = true }")
                    && sourceHas(sourceBody("static func marked(_ text: String, marks: Set<Int>) -> AttributedString", in: managerParts),
                                 "guard !marks.isEmpty else { return AttributedString(prefix + shown) }\n var out = AttributedString(prefix)\n for (offset, character) in shown.enumerated() {")
                    && sourceHas(previewList, ".onChange(of: resetKey) { _, _ in\n updatePosition()\n if follow, isNowPlaying, !rows.isEmpty {\n scrollToCurrent(animated: false)\n } else {\n scrollRequest = LyricsPreviewScrollRequest(row: 0, anchor: .top, animated: false,"), true,
                    "歌词管理: 预览换歌原地换内容、回到开头、不带过渡")
        // 行自己读强调色、正在放的那首和它的封面;选中且有焦点的行换白字那一套。表格那一层不碰 nowPlayingKey(11 章决策 67、89、94)。
        let listRow = sourceBody("struct LyricsManagerSongListRow: View", in: songTable)
        expectEqual(listRow.contains("let isEmphasized = emphasis.keys.contains(summary.key)")
                    && listRow.contains("@ObservedObject var nowPlaying: LyricsManagerListNowPlaying")
                    && listRow.contains(".environment(\\.colorScheme, isEmphasized ? .dark : colorScheme)")
                    && !songTable.contains("nowPlayingKey") && !songTable.contains("nowPlayingArtwork")
                    && manager.contains(".onChange(of: nowPlayingKey, initial: true) { _, _ in syncListNowPlaying() }")
                    && manager.contains(".onChange(of: nowPlaying.artwork) { _, _ in syncListNowPlaying() }"), true,
                    "歌词管理: 行自己读强调色和正在播放,选中有焦点时换白字")
        expectEqual(sourceHas(storeSource, "            return Summary(\n                key: Self.nativeKey(key),\n")
                    && storeSource.contains("native.makeContiguousUTF8()"), true,
                    "歌词管理: 条目的 key 转成原生字符串再存")
        // 正文是桥接字符串时,详情页拆行、比较、算指纹每一遍都慢几十倍;控制行每次重画都要偏移键(11 章决策 204)。
        let detailBody = sourceBody("public func detail(for key: String,", in: storeSource)
        expectEqual(["lyrics", "lyrics_tr", "lyrics_roma", "lyrics_yrc"].map { detailBody.contains("Self.nativeText(entry[\"\($0)\"])") }
                        + [detailBody.contains("as? String"),
                           sourceBody("public func plainLyrics(for key: String)", in: storeSource).contains("Self.nativeText(raw[key]?[\"plain_lyrics\"])"),
                           sourceHas(sourceBody("private nonisolated static func nativeText(", in: storeSource), "nativeKey(value as? String ?? \"\")")],
                    [true, true, true, true, false, true, true], "歌词管理: 详情的四份正文和纯文本都转成原生字符串再交出去")
        let offsetKeyBody = sourceBody("private func currentOffsetKey(", in: manager)
        expectEqual([offsetKeyBody.contains("offsetContent.key(artist: summary.artist, title: summary.title)"), offsetKeyBody.contains("trackKey("),
                     sourceBody("private func controlsRow(", in: manager).contains("trackKey("), sourceCount(manager, "offsetContent = content") == 1 && sourceCount(manager, "offsetContent = ") == 2],
                    [true, false, false, true], "歌词管理: 控制行用换正文时算好的偏移键,不在重画时现算指纹")
        // 缓存里已经有正在放的那首时占位行不并进列表:同一个键两行,表格的选中会多出一行、落到下一组的组头上(11 章决策 118)。
        expectEqual(sourceHas(manager, "let placeholder = placeholderSummary.flatMap { store.hasEntry(forKey: $0.key) ? nil : $0 }\n        let base = placeholder.map { store.summaries + [$0] } ?? store.summaries"), true,
                    "歌词管理: 真条目到了之后占位行不再并进列表")
        // 换歌时预览不拿上一首的行去建,编辑框的正文在 loadDetail 里当场拆好(11 章决策 96)。
        expectEqual(manager.contains("guard previewInputs.first == summary.key else { return [] }")
                    && sourceHas(manager, "            resetBodyEdits(title: summary.title, artist: summary.artist, split: editMode != .preview)\n            refreshOffsetState("), true,
                    "歌词管理: 换歌时预览不用上一首的行,编辑框正文随载入一起拆好")
        // 整份逐行算的几处都走多核那条路:在主线程上一行一行算,几千行的内容打开要停一秒(11 章决策 205)。
        let creditRules = sourceBody("static func strippingCreditLines(", in: read("../LyrimuseCore/Lyrics/LyricsSyncEngine.swift") ?? "")
        expectEqual(["ParallelLineMap.map(texts, creditProbeText)", "ParallelLineMap.map(Array(texts.enumerated()))"].allSatisfy { creditRules.contains($0) }, true,
                    "长内容解析: 署名规则按行分给几个核")
        // App.swift 里每扇 Window 场景的标题都要另挂一份 .navigationTitle:场景那个标题只在构造时求值一次,切了界面语言不跟着变
        // (14 章决策 61)。
        let sceneTitles = (read("App.swift") ?? "").components(separatedBy: "Window(L10n.t(\"").dropFirst()
            .compactMap { $0.components(separatedBy: "\"), id:").first }
        var titledScenes: Set<String> = []
        if let walker = FileManager.default.enumerator(atPath: appSources.path) {
            for case let rel as String in walker where rel.hasSuffix(".swift") {
                guard let text = read(rel), sourceBytes(text, contain: ".navigationTitle(") else { continue }
                for title in sceneTitles where sourceBytes(text, contain: ".navigationTitle(L10n.t(\"\(title)\"))") { titledScenes.insert(title) }
            }
        }
        expectEqual(sceneTitles.count >= 4 && titledScenes == Set(sceneTitles), true,
                    "窗口标题: 每扇 Window 场景都挂了跟着界面语言走的 .navigationTitle(缺: \(Set(sceneTitles).subtracting(titledScenes).sorted()))")
        // 分组标题按数量分单复数,英文 1 首写「1 song」(14 章决策 61)。
        expectEqual(managerParts.contains("Text(String(format: L10n.plural(\"%@ 首歌\", count: count), count.formatted()))"), true,
                    "歌词管理: 分组标题按数量分单复数")
    }

    // ---- 设置页顶层分类记忆----
    //
    // 顶层分类的落盘键必须是 `settings:` 前缀:ConfigPortability 只导出 `np:` / `KeyboardShortcuts_`,
    // 界面停留位置是机器状态、不该随备份走 —— 这个前缀正好自然排除。守卫两头:键名前缀没被改掉、
    // 导出过滤没有悄悄把 `settings:` 加进去;再钉住"初值直接读盘"(不在 onAppear 里补跳)和"只在
    // .tab 分支写回"(账号页不记,理由见 SettingsView 那处注释)。纯 App target,只能扫源码文本。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String? {
            try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8)
        }
        if let settings = read("SettingsView.swift") {
            expectEqual(settings.contains("static let lastTabStorageKey = \"settings:lastTab\""), true,
                        "顶层分类记忆: 键名与 settings: 前缀")
            expectEqual(settings.contains("@AppStorage(SettingsTab.lastTabStorageKey)"), true,
                        "顶层分类记忆: @AppStorage 挂常量而不是字面量")
            expectEqual(settings.contains(".tab(SettingsTab.restoredLastTab())"), true,
                        "顶层分类记忆: selection 初值直接读盘,不在 onAppear 里补跳")
            expectEqual(settings.contains("if case .tab(let tab)? = item { lastTabRaw = tab.rawValue }"), true,
                        "顶层分类记忆: 只在 .tab 分支写回,账号页不记")
        } else {
            expectEqual(true, false, "顶层分类记忆: 读不到 SettingsView.swift(路径挪了?)")
        }
        if let portability = read("Settings/ConfigPortability.swift") {
            expectEqual(portability.contains("hasPrefix(\"settings:\")"), false,
                        "顶层分类记忆: settings: 前缀的界面停留位置不该进配置导出")
        } else {
            expectEqual(true, false, "顶层分类记忆: 读不到 Settings/ConfigPortability.swift(路径挪了?)")
        }
    }

    // ---- 菜单栏跟唱滚动----
    //
    // 有逐字时间轴的句子滚动跟着正在唱的字走(MenuBarMarquee.followReadingPath / followScrollPath)。
    // 三件容易被"顺手统一"掉的事只能扫源码守:① 阅读位置路径**不看**卡拉OK开关 —— 不染色也要跟着唱到的
    // 位置滚,它跟 karaokeFillPath 长得像但少一道守卫,合并它们就把关着染色的用户退回匀速配速;② 本体和
    // 设置页预览都把 followPath 传给标签(预览复用本体视图,少传一处预览就跟真机不一样);③ 标签把 followPath
    // 当滚动参数比对 —— 开唱那一刻它从 nil 变非 nil 必须装上跟唱动画。
    do {
        let appSources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String? {
            try? String(contentsOfFile: appSources.appendingPathComponent(rel).path, encoding: .utf8)
        }
        /// 取 `marker` 起的那一个函数体(sourceBody),找不到返回 nil。
        func body(of source: String, from marker: String) -> String? {
            let found = sourceBody(marker, in: source)
            return found.isEmpty ? nil : found
        }
        for (file, marker) in [("MenuBar/MenuBarStatusItem.swift", "private func followReadingPath(for text: String)"),
                               ("UI/SectionPreviewBars.swift", "private var followReadingPath:")] {
            guard let source = read(file) else {
                expectEqual(true, false, "跟唱滚动: 读不到 \(file)(路径挪了?)")
                continue
            }
            guard let fn = body(of: source, from: marker) else {
                expectEqual(true, false, "跟唱滚动: \(file) 里找不到 followReadingPath")
                continue
            }
            expectEqual(fn.contains("menuBarLyricsKaraoke"), false,
                        "跟唱滚动: \(file) 的阅读位置路径不看卡拉OK开关")
            expectEqual(fn.contains("MenuBarMarquee.followReadingPath("), true,
                        "跟唱滚动: \(file) 走 Core 的 followReadingPath")
            expectEqual(source.contains("followPath: followReadingPath"), true,
                        "跟唱滚动: \(file) 把 followPath 传给了标签")
        }
        if let label = read("MenuBar/MenuBarScrollingLabel.swift") {
            expectEqual(label.contains("$0.followPath == next.followPath"), true,
                        "跟唱滚动: 标签把 followPath 当滚动参数比对")
            expectEqual(label.contains("MenuBarMarquee.followScrollPath("), true,
                        "跟唱滚动: 标签按自己的格子宽 / 长图宽算偏移路径")
        } else {
            expectEqual(true, false, "跟唱滚动: 读不到 MenuBar/MenuBarScrollingLabel.swift(路径挪了?)")
        }
    }

    // ---- 菜单栏自绘位图的栅格化比例----
    //
    // 三样自绘位图(歌词长图 / 进度图标 / 活体图标)都要按**按钮所在窗口**的 backingScaleFactor 栅格化
    // (NSView.menuBarBitmapScale),不许再拿 NSScreen.main(有键盘焦点的屏)猜、也不许写死 2 ——
    // 混接不同 DPI 的显示器时前者按错屏、后者在 1x 屏上白费两倍位图。比例变化靠
    // viewDidChangeBackingProperties / viewDidMoveToWindow 接住重排。纯 AppKit,只能扫源码。
    do {
        let menuBarDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/MenuBar")
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: menuBarDir.path)) ?? [])
            .filter { $0.hasSuffix(".swift") }.sorted()
        expectEqual(files.isEmpty, false, "位图比例: 找得到 MenuBar 目录")
        var offenders: [String] = []
        let hardcoded = try? NSRegularExpression(pattern: #"contentsScale\s*=\s*[0-9]"#)
        for f in files {
            guard let src = try? String(contentsOfFile: menuBarDir.appendingPathComponent(f).path, encoding: .utf8) else { continue }
            if src.contains("NSScreen.main?.backingScaleFactor") { offenders.append("\(f): NSScreen.main 猜屏") }
            if let hardcoded,
               hardcoded.firstMatch(in: src, range: NSRange(src.startIndex..., in: src)) != nil {
                offenders.append("\(f): contentsScale 写死数字")
            }
        }
        expectEqual(offenders, [], "位图比例: 不许猜 NSScreen.main、不许写死 contentsScale")
        for f in ["MenuBarScrollingLabel.swift", "MenuBarLiveIconView.swift"] {
            let src = (try? String(contentsOfFile: menuBarDir.appendingPathComponent(f).path, encoding: .utf8)) ?? ""
            expectEqual(src.contains("override func viewDidChangeBackingProperties()"), true,
                        "位图比例: \(f) 接住换屏重排")
            expectEqual(src.contains("menuBarBitmapScale"), true, "位图比例: \(f) 用所在窗口的比例")
        }
        // 外接屏菜单栏显示的是复制品:现画的内容按那块屏的比例重画,塞进 contents 的位图只能原样缩放,1x 屏上发软。
        let label = (try? String(contentsOfFile: menuBarDir.appendingPathComponent("MenuBarScrollingLabel.swift").path, encoding: .utf8)) ?? ""
        for name in ["textLayer", "fillTextLayer", "secondaryTextLayer", "iconBaseLayer", "iconFillLayer"] {
            expectEqual(label.contains("private let \(name) = MenuBarDrawnLayer()"), true,
                        "菜单栏现画: \(name) 是 MenuBarDrawnLayer")
            expectEqual(label.contains("\(name).contents = "), false, "菜单栏现画: \(name) 不塞位图")
        }
        // 缓存命中 / 外观回调连发时交回的是同一份画法,不重画。
        let renderer = (try? String(contentsOfFile: menuBarDir.appendingPathComponent("MenuBarMarqueeRenderer.swift").path, encoding: .utf8)) ?? ""
        expectEqual(renderer.contains("guard painter !== oldValue else { return }"), true,
                    "菜单栏现画: 同一份画法不重画")
    }

    // ---- 菜单栏明暗观察点:只登记 / 报信,不当场读(预览"重建时闪一下")----
    //
    // MenuBarAppearanceStore 记着"真菜单栏此刻是深是浅",设置页的色块、预览整块舞台都按它解析。
    // 状态栏项每次重建(自适应模式逐句都可能)新建的按钮 appearance 先是错的(App 自己那一档),
    // ~60ms 后状态栏排版时 viewDidChangeEffectiveAppearance 连发七次才落定 —— 谁在这两个时机
    // **当场读**并写进 isDark,预览就会随每次换句闪一下浅色。契约:① isDark 只能由 store 自己在
    // 延迟读数(settle)里改;② 喂值方(MenuBarHoverControlsView)只调 observe / hostAppearanceDidChange,
    // 不再有 update(from:) 这种"读完直接写"的入口;③ store 里必须有 settleDelay 这道延迟。
    // 纯 AppKit 时序,selftest 只能扫源码;时间线本体见 scripts/statusitem-appearance-probe.swift。
    do {
        let menuBarDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/MenuBar")
        let store = (try? String(contentsOfFile: menuBarDir.appendingPathComponent("MenuBarAppearance.swift").path,
                                 encoding: .utf8)) ?? ""
        expectEqual(store.isEmpty, false, "菜单栏明暗: 读得到 MenuBarAppearance.swift")
        expectEqual(store.contains("static let settleDelay: TimeInterval"), true, "菜单栏明暗: 有 settleDelay 延迟读数")
        expectEqual(store.contains("func observe(_ view: NSView)"), true, "菜单栏明暗: 喂值方只能登记观察点")
        expectEqual(store.contains("func hostAppearanceDidChange()"), true, "菜单栏明暗: 喂值方只能报信")
        expectEqual(store.contains("func update(from"), false, "菜单栏明暗: 不再有当场读写的 update(from:)")
        // isDark 的写点只在 store 自己的 settle 里(初值那一行不算)。
        let writes = store.components(separatedBy: "\n").filter {
            $0.contains("isDark = ") && !$0.contains("@Published")
        }
        expectEqual(writes.count, 1, "菜单栏明暗: isDark 只有 settle 一处写点(现有 \(writes.count))")
        let hover = (try? String(contentsOfFile: menuBarDir.appendingPathComponent("MenuBarHoverControlsView.swift").path,
                                 encoding: .utf8)) ?? ""
        expectEqual(hover.contains("MenuBarAppearanceStore.shared.observe(host)"), true, "菜单栏明暗: installTracking 登记观察点")
        expectEqual(hover.contains("MenuBarAppearanceStore.shared.hostAppearanceDidChange()"), true,
                    "菜单栏明暗: viewDidChangeEffectiveAppearance 只报信")
        expectEqual(hover.contains("effectiveAppearance.bestMatch"), false,
                    "菜单栏明暗: 悬停层自己不解析明暗写进 store")
    }

    // ---- 共享配置文件的读写口径----
    //
    // ConfigStore / FeatureSettingsStore 两份共享 JSON 文件的读盘、合并、写盘必须走 Core 的 JSONConfigDocument
    // (三态:missing / loaded / corrupt,corrupt 拒绝保存;写盘成功后才更新内存)。不许再各自
    // `try? Data(contentsOf:)` + `try? JSONSerialization` 把「文件不存在」和「文件坏了」混成一回事,也不许
    // 绕开文档直接 write —— 那正是 config.json 一个语法错误之后被 14 个空串覆盖的那条路。两个 Store 在
    // app target,selftest 只能扫源码;逻辑本体由 ops-diagnostics 组「配置文件三态读写」钉着。
    do {
        let appDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func codeLines(_ rel: String) -> String {
            let src = (try? String(contentsOfFile: appDir.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
            // 只看代码行:两个文件的注释里大段引用了旧写法当反例。
            return strippingCommentLines(src)
        }
        for f in ["Settings/ConfigStore.swift", "Settings/FeatureSettingsStore.swift"] {
            let code = codeLines(f)
            expectEqual(code.isEmpty, false, "配置读写口径: 读得到 \(f)")
            expectEqual(code.contains("JSONConfigDocument.load(url:"), true, "配置读写口径: \(f) 读盘走 JSONConfigDocument")
            expectEqual(code.contains("document.save(fields:"), true, "配置读写口径: \(f) 写盘走 JSONConfigDocument.save")
            expectEqual(code.contains("Data(contentsOf:"), false, "配置读写口径: \(f) 不许自己读盘")
            expectEqual(code.contains(".write(to:"), false, "配置读写口径: \(f) 不许绕开文档直接写盘")
            expectEqual(code.contains("writeSecurely(to:"), false, "配置读写口径: \(f) 不许绕开文档直接写盘(secure)")
            expectEqual(code.contains("var loadFailure: String?"), true, "配置读写口径: \(f) 暴露 loadFailure 给横幅")
            expectEqual(code.contains("catch ConfigFileSaveError.refusedCorruptFile"), true,
                        "配置读写口径: \(f) 的 save() 把「拒绝」和「写失败」分开报")
            expectEqual(code.contains("func discardCorruptFileAndSave()"), true, "配置读写口径: \(f) 提供放弃坏文件的出口")
        }
        let settingsView = codeLines("SettingsView.swift")
        expectEqual(settingsView.contains("ConfigFileDamageBanner()"), true, "配置读写口径: 损坏横幅挂在设置窗口 detail 列")
        let banner = codeLines("Settings/ConfigFileDamageBanner.swift")
        expectEqual(banner.contains("discardCorruptFileAndSave()"), true, "配置读写口径: 横幅接了放弃出口")
        expectEqual(banner.contains("activateFileViewerSelecting"), true, "配置读写口径: 横幅给「在访达中显示」让用户自己修")
    }

    // ---- 诊断包值级脱敏的名单 ----
    //
    // 诊断包要贴进公开 issue:配置里的用户名(Last.fm 两个、ListenBrainz)和网页中继地址认得出是谁,引擎日志里又常见
    // (Last.fm 请求失败时整条 URL 带着 user=…,中继每次写入都打地址)。ConfigStore 在 app target,只能扫源码:
    // secretsForRedaction 要把它们连同凭据一起交给 LogRedactor。
    do {
        let appDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        let src = (try? String(contentsOfFile: appDir.appendingPathComponent("Settings/ConfigStore.swift").path, encoding: .utf8)) ?? ""
        let start = src.range(of: "public var secretsForRedaction: [String: String] {")
        let body = start.map { String(src[$0.upperBound...].prefix(1200)) } ?? ""
        expectEqual(body.isEmpty, false, "诊断脱敏名单: 找得到 secretsForRedaction")
        for field in ["lastfmUser", "lastfmScrobbleUsername", "listenbrainzUser", "stateRelayURL",
                      "listenbrainzToken", "stateRelayToken", "lastfmScrobbleSessionKey"] {
            expectEqual(body.contains("\"\(field)\": \(field),"), true, "诊断脱敏名单: secretsForRedaction 收 \(field)")
        }
        // 引擎日志里只带中继主机名的行(请求汇总按主机计数)比带整条地址的多得多,主机名要另收一项。
        expectEqual(body.contains("\"stateRelayHost\": URL(string: stateRelayURL"), true, "诊断脱敏名单: 中继主机名另收一项")
    }

    // ---- 后台服务应用状态可见----
    //
    // 功能开关 / 账号凭据保存后的引擎重启结果,原来只写进两个 Store 的 lastError、全仓没人读。现在由设置窗口
    // 底部一条状态条统一显示。钉住:状态条挂上了并读三种态;协调器暴露进行中态;两个 Store 在重启失败后先看服务
    // 是否被主动停用再定性,并给状态条关闭出口;失败文案换成说清后果的那句。文案键由本地化 parity 守卫管。
    do {
        let appDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func code(_ rel: String) -> String {
            (try? String(contentsOfFile: appDir.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
        }
        expectEqual(code("SettingsView.swift").contains("EngineApplyStatusBar()"), true, "应用状态: 状态条挂在设置窗口 detail 列")
        let bar = code("Settings/EngineApplyStatusBar.swift")
        expectEqual(bar.isEmpty, false, "应用状态: 读得到 EngineApplyStatusBar.swift")
        expectEqual(bar.contains(".isRestarting"), true, "应用状态: 状态条读协调器的进行中态")
        expectEqual(bar.contains(".pendingUntilServiceEnabled"), true, "应用状态: 状态条读「服务已停用」态")
        expectEqual(bar.contains(".lastError"), true, "应用状态: 状态条读 lastError(它终于有人读了)")
        expectEqual(bar.contains("L10n.t(\"重试\")"), true, "应用状态: 失败态带「重试」")
        expectEqual(bar.contains("clearApplyStatus()"), true, "应用状态: 状态条接了关闭出口")
        let coordinator = code("Settings/EngineRestartCoordinator.swift")
        expectEqual(coordinator.contains("@Published public private(set) var isRestarting"), true, "应用状态: 协调器暴露进行中态")
        expectEqual(coordinator.contains("isRestarting = !waiters.isEmpty"), true, "应用状态: 重启完成后按还有没有排队者收工")
        for f in ["Settings/ConfigStore.swift", "Settings/FeatureSettingsStore.swift"] {
            let s = code(f)
            expectEqual(s.contains("var pendingUntilServiceEnabled"), true, "应用状态: \(f) 区分「服务已停用」与「重启失败」")
            // 看开关、不问 launchctl:每次保存都走这里,isRunning 会在主线程同步起子进程;状态条本来也只在开关关着时提示。
            expectEqual(s.contains("pendingUntilServiceEnabled = !AppSettings.shared.engineServiceEnabled"), true,
                        "应用状态: \(f) 保存后按后台服务开关定性,关着才提示「服务已停用」")
            expectEqual(s.contains("pendingUntilServiceEnabled = !EngineServiceManager.isRunning"), false,
                        "应用状态: \(f) 保存路径不在主线程同步问 launchctl")
            expectEqual(s.contains("func clearApplyStatus()"), true, "应用状态: \(f) 给状态条一个关闭出口")
            expectEqual(s.contains("L10n.t(\"后台采集服务重启失败\")"), false, "应用状态: \(f) 的失败文案换成说清后果的那句")
        }
    }

    // ---- 预发布闸与测试版频道的发布链路(「接收测试版」开关)----
    //
    // 这条链路只在真打 tag 时跑得到,出错全是静默的(全体用户被推到测试版 / beta 用户收不到 beta.2)。能在本机
    // 钉住的只有形状:release.yml 对含 - 的 tag 标 prerelease、enclosure 指 tag 自己的目录而不是 latest、预发布
    // item 带 beta channel、构建号走同一份脚本;build.sh 把构建号写进 CFBundleVersion、展示版本留在
    // CFBundleShortVersionString;开关是机器专属键;Sparkle 委托接了两个改决策的方法。
    do {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func read(_ rel: String) -> String {
            (try? String(contentsOfFile: repoRoot.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
        }
        let yml = read(".github/workflows/release.yml")
        expectEqual(yml.isEmpty, false, "发布链路: 读得到 release.yml")
        expectEqual(yml.contains("prerelease: ${{ needs.tag.outputs.is_prerelease == 'true' }}"), true,
                    "发布链路: 含 - 的 tag 标 prerelease(GitHub 的 latest 不含它,正式用户看不见)")
        expectEqual(yml.contains("releases/latest/download/${"), false, "发布链路: enclosure 不指 latest(预发布下会 404)")
        expectEqual(yml.contains("releases/download/${TAG}/${UPDATE_NAME}")
                    && yml.contains("releases/download/${TAG}/${INTEL_UPDATE_NAME}"), true, "发布链路: 两个 enclosure 都指 tag 自己的目录")
        // 更新包是 tar.xz,zip 只给 Homebrew cask 和手动下载(15 章决策 34):release.yml 签的、appcast 指的是 tar.xz,
        // package.sh 产出它,check_appcast.py 按它判。
        expectEqual(yml.contains("UPDATE_NAME=\"${{ needs.tag.outputs.asset_base }}-apple-silicon.tar.xz\"")
                    && yml.contains("INTEL_UPDATE_NAME=\"${{ needs.tag.outputs.asset_base }}-intel.tar.xz\""), true,
                    "发布链路: appcast 的更新包是 tar.xz")
        expectEqual(read(".github/scripts/check_appcast.py").contains("UPDATE_SUFFIX = \".tar.xz\""), true,
                    "发布链路: appcast 自检按 tar.xz 判 enclosure")
        // 更新包用 xz 命令行压(大字典,按架构选滤镜),归档自检跟 Sparkle 一样从标准输入解(15 章决策 169、190)。
        let packageSh = read("lyrimuse/package.sh")
        expectEqual(packageSh.contains("arm64) filters=(--lzma2=preset=9e,dict=256MiB,lc=0,lp=2,pb=2) ;;")
                    && packageSh.contains("x86_64) filters=(--x86 --lzma2=preset=9e,dict=256MiB) ;;")
                    && packageSh.contains("| \"$XZ_BIN\" -T1 \"${filters[@]}\" > \"$out\"")
                    && packageSh.contains("pack_update_archive \"$want\" \"$app\" \"$DIST/$base.tar.xz\"")
                    && packageSh.contains("*.tar.xz) /usr/bin/tar -zxC \"$out\" < \"$archive\" ;;"), true,
                    "发布链路: 更新包是 tar.xz,换大字典、按架构选滤镜,自检按 Sparkle 的解法解")
        expectEqual(yml.contains("command -v xz || brew install xz"), true, "发布链路: CI 先备好 xz 命令行")
        // 增量更新:生成失败不拦发布,appcast 列的增量跟生成的一致,上传、核对、镜像都按同一份 deltas.txt。
        if let deltasAt = yml.range(of: "- name: Generate delta updates")?.lowerBound,
           let packageAt = yml.range(of: "- name: Build + package release assets")?.lowerBound,
           let appcastAt = yml.range(of: "- name: Generate signed appcast")?.lowerBound {
            expectEqual(packageAt < deltasAt && deltasAt < appcastAt, true, "增量更新: 打包之后、写 appcast 之前生成")
            let step = String(yml[deltasAt..<appcastAt])
            expectEqual(step.contains("continue-on-error: true") && step.contains("make_deltas.py --tag"), true,
                        "增量更新: 生成失败不拦发布")
        } else {
            expectEqual(false, true, "增量更新: release.yml 有生成增量那一步")
        }
        expectEqual(yml.contains("--deltas \"$DELTA_DIR/deltas.txt\"")
                    && yml.components(separatedBy: "done < \"$RUNNER_TEMP/deltas/deltas.txt\"").count - 1 == 3, true,
                    "增量更新: appcast 自检、传 R2、上线探测、R2 镜像都按同一份 deltas.txt")
        // 增量包和崩溃符号包只放 R2,GitHub Release 只留 9 个包加 appcast.xml(15 章决策 170、190)。
        if let r2DeltasAt = yml.range(of: "- name: Upload delta updates to R2")?.lowerBound,
           let r2SymbolsAt = yml.range(of: "- name: Upload crash-report symbols to R2")?.lowerBound,
           let deltasAt = yml.range(of: "- name: Generate delta updates")?.lowerBound,
           let appcastAt = yml.range(of: "- name: Generate signed appcast")?.lowerBound,
           let draftAt = yml.range(of: "- name: Create GitHub Release")?.lowerBound,
           let verifyDraftAt = yml.range(of: "- name: Verify draft assets")?.lowerBound,
           let publishAt = yml.range(of: "- name: Publish")?.lowerBound {
            expectEqual(deltasAt < r2DeltasAt && r2DeltasAt < appcastAt && r2SymbolsAt < draftAt, true,
                        "R2 独有: 增量包在写 appcast 之前、符号包在建草稿之前传 R2")
            let appcastStep = String(yml[appcastAt..<draftAt])
            expectEqual(appcastStep.contains("[ \"${{ steps.r2deltas.outcome }}\" != \"success\" ]"), true,
                        "R2 独有: 增量包没传上 R2 就不进 appcast")
            let draftStep = String(yml[draftAt..<verifyDraftAt])
            expectEqual(draftStep.contains(".delta") || draftStep.contains("symbols_base"), false,
                        "R2 独有: 增量包和符号包不挂 GitHub Release")
            expectEqual(draftStep.components(separatedBy: "lyrimuse/dist/${{ needs.tag.outputs.asset_base }}").count - 1 == 9
                        && draftStep.contains("appcast.xml"), true, "R2 独有: Release 只挂 9 个包加 appcast.xml")
            expectEqual(draftStep.components(separatedBy: "-universal.").count - 1 == 1 && draftStep.contains("-universal.dmg"), true,
                        "三个安装包: 兼容包只挂一个 dmg")
            let verifyDraft = String(yml[verifyDraftAt..<publishAt])
            expectEqual(verifyDraft.contains("\"lyrimuse/dist/$BASE-universal.dmg\""), true, "三个安装包: 草稿核对也查兼容包的 dmg")
            expectEqual(verifyDraft.contains("jq '.assets | length'") && !verifyDraft.contains("symbols"), true,
                        "R2 独有: 草稿核对卡死附件个数")
        } else {
            expectEqual(false, true, "R2 独有: release.yml 有传增量包、传符号包两步")
        }
        // 三个安装包(15 章决策 190):一批切片组装,两个单架构包从兼容包切;Intel 包先在 Intel 机器上真启动过才许发布。
        expectEqual(["\"-apple-silicon|arm64|zip tar.xz dmg|Lyrimuse\"", "\"-intel|x86_64|zip tar.xz dmg|Lyrimuse (Intel)\"",
                     "\"-universal|arm64 x86_64|dmg|Lyrimuse (Universal)\""].allSatisfy { packageSh.contains($0) }, true,
                    "三个安装包: 各自的架构集和格式,兼容包只出 dmg")
        expectEqual(sourceHas(packageSh, "build_args=(--universal --dest \"$built\")")
                    && sourceHas(packageSh, "then ./scripts/thin-app.sh \"$built\" \"$want\" \"$app\"; fi")
                    && packageSh.components(separatedBy: "./build.sh \"${build_args[@]}\"").count - 1 == 1, true,
                    "三个安装包: 只编一次,单架构的两个从同一份切")
        let archProblems = sourceBody("arch_problems() {", in: packageSh)
        expectEqual(archProblems.contains("(缺 $a)") && archProblems.contains("(多余 $a)")
                    && packageSh.components(separatedBy: "bad=\"$(arch_problems ").count - 1 == 2
                    && ["\"$DIST/$base.zip\" \"$want\"", "\"$DIST/$base.tar.xz\" \"$want\"", "\"$DIST/$base.dmg\" \"$want\""]
                        .allSatisfy { packageSh.contains("verify_archive \"$label\" " + $0) }, true,
                    "三个安装包: 缺架构、多架构都拦,打包前查一遍,每个归档解开再查一遍")
        if let launchAt = yml.range(of: "\n  intel-launch:\n")?.lowerBound,
           let publishJobAt = yml.range(of: "\n  publish:\n")?.lowerBound,
           let generateDeltasAt = yml.range(of: "- name: Generate delta updates")?.lowerBound {
            let launchJob = String(yml[launchAt..<max(launchAt, publishJobAt)])
            expectEqual(launchJob.contains("os: [macos-15-intel, macos-26-intel]") && !launchJob.contains("continue-on-error")
                        && launchJob.contains("check-app-launch.sh \"lyrimuse/dist/${{ needs.build.outputs.asset_base }}-intel.tar.xz\" x86_64\n")
                        && launchJob.contains("check-app-launch.sh \"lyrimuse/dist/${{ needs.build.outputs.asset_base }}-universal.dmg\" x86_64\n"), true,
                        "三个安装包: Intel 包和兼容包在 Intel 机器上真启动一次,失败不放过")
            let launchCheck = read("lyrimuse/scripts/check-app-launch.sh")
            expectEqual(!launchJob.contains("METAL_") && launchCheck.components(separatedBy: "METAL_ERROR_MODE").count - 1 == 1
                        && sourceHas(launchCheck, "[ \"${GITHUB_ACTIONS:-}\" = true ] && metal_archive_quirk \"$host_arch\"")
                        && sourceHas(launchCheck, "[ -z \"$unexpected\" ] || fail"), true,
                        "三个安装包: 只在认得的虚拟显卡上把 Metal 断言改成只记日志,别的断言照样判失败")
            expectEqual(read("scripts/commit-checks.sh").contains("runner-gpu_test.sh")
                        && read(".github/workflows/ci.yml").contains("runner-gpu_test.sh"), true,
                        "三个安装包: 显卡判断的自测在提交校验和 CI 里跑")
            expectEqual(publishJobAt < generateDeltasAt
                        && sourceHas(String(yml[publishJobAt...].prefix(900)), "needs: [tag, checks, live-activity, build, intel-launch]\nif: >-\n"
                                     + "!cancelled() && startsWith(github.ref, 'refs/tags/') && needs.tag.result == 'success' &&\n"
                                     + "(needs.tag.outputs.prebuilt != '' ||\n"
                                     + "(needs.checks.result == 'success' && needs.build.result == 'success' && needs.intel-launch.result == 'success' &&\n"
                                     + "(needs.live-activity.result == 'success' || needs.tag.outputs.live_activity == 'off')))\n"), true,
                        "三个安装包: 发布作业等整套 CI 检查和 Intel 启动自检都过了才跑(这次跑的,或同一提交的预编跑过的),只在打 tag 时跑")
        } else {
            expectEqual(false, true, "三个安装包: release.yml 有 intel-launch 和 publish 两个作业")
        }
        expectEqual(read("scripts/commit-checks.sh").contains(".github/scripts/test_check_appcast.py")
                    && read(".github/workflows/ci.yml").contains(".github/scripts/test_check_appcast.py"), true,
                    "三个安装包: appcast 自检脚本的自测在提交校验和 CI 里跑")
        let mirrorBaseLine = "MIRROR_BASE = \"\(UpdateSource.mirrorBase)\""
        expectEqual(read(".github/scripts/make_deltas.py").contains(mirrorBaseLine)
                    && read(".github/scripts/make_deltas.py").contains("default=MIRROR_BASE")
                    && read(".github/scripts/check_appcast.py").contains(mirrorBaseLine), true,
                    "R2 独有: appcast 里的增量地址根、自检判的根 = App 读的 UpdateSource.mirrorBase")
        expectEqual(yml.contains("<sparkle:channel>beta</sparkle:channel>"), true, "发布链路: 预发布 item 带 beta channel")
        expectEqual(yml.contains("scripts/build-version.sh"), true, "发布链路: tag 形态与构建号走同一份脚本")
        expectEqual(yml.contains("check_appcast.py appcast.xml --tag"), true, "发布链路: appcast 自检带 tag / 版本 / 预发布参数")
        // R2 镜像(15 章决策 167):Release 公开之后才同步、失败不拦发布但要报出来;脚本里的公开地址跟 App 读的同一个前缀
        let mirrorScript = read(".github/scripts/mirror_to_r2.py")
        let mirrorAt = yml.range(of: "- name: Mirror to R2")?.lowerBound
        let verifiedAt = yml.range(of: "- name: Verify published download URLs")?.lowerBound
        expectEqual(mirrorAt != nil && verifiedAt != nil && verifiedAt! < mirrorAt!, true, "R2 镜像: 同步步排在公开下载地址校验之后")
        expectEqual(yml.contains("python3 .github/scripts/mirror_to_r2.py --tag"), true, "R2 镜像: release.yml 调 mirror_to_r2.py")
        if let m = mirrorAt {
            let tail = String(yml[m...].prefix(1600))
            expectEqual(tail.contains("continue-on-error: true"), true, "R2 镜像: 同步失败不拦发布")
            expectEqual(tail.contains("steps.mirror.outcome == 'failure'") && tail.contains("::error"), true,
                        "R2 镜像: 同步失败打 error 注解")
        }
        expectEqual(mirrorScript.contains("PUBLIC_BASE = \"\(UpdateSource.mirrorBase)\""), true,
                    "R2 镜像: 脚本写进 appcast 的地址前缀 = App 读的 UpdateSource.mirrorBase")
        expectEqual(mirrorScript.contains("(f\"{PREFIX}/symbols/{os.path.basename(p)}\", p)")
                    && mirrorScript.contains("keys = s3.list_keys(f\"{PREFIX}/v\")"), true,
                    "R2 独有: 符号包放 symbols/,不在 --keep 清理的 v* 目录里")
        expectEqual(mirrorScript.contains("key = f\"{PREFIX}/{t}/appcast.xml\"")
                    && mirrorScript.contains("targets = [] if prerelease else [\"latest\"]")
                    && mirrorScript.contains("targets.append(\"beta\")")
                    && UpdateSource.mirrorAppcastURL(beta: false).absoluteString == UpdateSource.mirrorBase + "/latest/appcast.xml"
                    && UpdateSource.mirrorAppcastURL(beta: true).absoluteString == UpdateSource.mirrorBase + "/beta/appcast.xml", true,
                    "R2 镜像: 脚本写的 latest/ beta/ 两份 appcast 路径跟 App 读的一致")
        let buildSh = read("lyrimuse/build.sh")
        expectEqual(buildSh.contains("scripts/build-version.sh"), true, "发布链路: build.sh 的 CFBundleVersion 走同一份脚本")
        expectEqual(sourceHas(buildSh, "<key>CFBundleVersion</key>\n    <string>${BUILD_VERSION}</string>"), true,
                    "发布链路: CFBundleVersion 写构建号")
        expectEqual(sourceHas(buildSh, "<key>CFBundleShortVersionString</key>\n    <string>${APP_VERSION}</string>"), true,
                    "发布链路: CFBundleShortVersionString 仍是展示版本(tag 原文)")
        let portability = read("lyrimuse/Sources/lyrimuse/Settings/ConfigPortability.swift")
        expectEqual(portability.contains("\"np:receiveBetaUpdates\""), true, "发布链路: 「接收测试版」是这台机器的偏好,不随配置搬家")
        let sparkle = read("lyrimuse/Sources/lyrimuse/Settings/SparkleUpdaterManager.swift")
        expectEqual(sparkle.contains("func feedURLString(for updater: SPUUpdater) -> String?"), true, "发布链路: Sparkle 委托接了 feedURLString")
        expectEqual(sparkle.contains("func allowedChannels(for updater: SPUUpdater) -> Set<String>"), true, "发布链路: Sparkle 委托接了 allowedChannels")
        expectEqual(sparkle.contains("UpdateChannel.betaChannelName"), true, "发布链路: channel 名从 Core 常量来,跟 release.yml 那个字符串一处对齐")
        expectEqual(sparkle.contains("func updater(_ updater: SPUUpdater, willScheduleUpdateCheckAfterDelay delay: TimeInterval)")
                    && sourceHas(sparkle, "try? await Task.sleep(for: .seconds(max(0, delay - UpdateChannel.prefetchLead)))"), true,
                    "发布链路: Sparkle 排下一轮周期检查时提前刷新测试版地址(不然测试版发布后要晚一轮才查得到)")

        // tag 构建前硬校验:annotated / 正文非空 / 能拆成中英两份,判据只在
        // check_release_tag.sh 一份;校验步排在装任何工具链之前;正文只读一次,appcast 与 Release 引用同一个输出。
        let checkTag = read(".github/scripts/check_release_tag.sh")
        expectEqual(checkTag.isEmpty, false, "tag 校验: 读得到 check_release_tag.sh")
        expectEqual(checkTag.contains("git cat-file -t"), true, "tag 校验: 查 tag 对象类型(拒轻量 tag / 浅克隆剥过的 tag)")
        expectEqual(checkTag.contains("split_release_notes.py"), true, "tag 校验: 双语判据复用同一份拆分脚本(两种格式都认)")
        expectEqual(checkTag.contains("scripts/build-version.sh"), true, "tag 校验: 形态判据委托 build-version.sh,不另写正则")
        expectEqual(checkTag.contains("${BODY//"), false, "tag 校验: 不用 bash 模式替换处理正文(bash 3.2 对 18KB 中文正文要跑 98 秒)")
        expectEqual(yml.contains("check_release_tag.sh"), true, "tag 校验: release.yml 调那份脚本,不在 yaml 里另写判据")
        let validateAt = yml.range(of: "- name: Validate release tag")?.lowerBound
        let setupGoAt = yml.range(of: "- name: Set up Go")?.lowerBound
        let buildAt = yml.range(of: "- name: Build + package release assets")?.lowerBound
        expectEqual(validateAt != nil && setupGoAt != nil && buildAt != nil, true, "tag 校验: 三个步骤名都在")
        if let v = validateAt, let g = setupGoAt, let b = buildAt {
            expectEqual(v < g && v < b, true, "tag 校验: 校验步排在装工具链与构建之前(失败零构建成本)")
        }
        expectEqual(yml.contains("steps.changelog."), false, "tag 校验: 旧的 Extract tag changelog 步已并入校验步")
        expectEqual(yml.contains("display: ${{ steps.tag.outputs.display }}") && yml.contains("--display-out")
                    && !yml.contains("outputs.body"), true, "tag 校验: 校验 job 读一次正文,只输出显示用说明一份")
        expectEqual(yml.components(separatedBy: "needs.tag.outputs.display").count - 1 == 3
                    && yml.components(separatedBy: "NOTES_RAW: ${{ needs.tag.outputs.display }}").count - 1 == 2
                    && yml.contains("body: ${{ needs.tag.outputs.display }}")
                    && (yml.range(of: "- name: Announce on Discord").map { String(yml[$0.upperBound...]) } ?? "")
                        .components(separatedBy: "- name:")[0].contains("NOTES_RAW: ${{ needs.tag.outputs.display }}"),
                    true, "显示用说明: appcast、Release 正文和 Discord 公告都用每版一段、补丁版接上同一大版本更早各版的那份(15 章决策 146)")
        expectEqual(checkTag.contains(#"python3 "$SCRIPT_DIR/compose_release_notes.py" "$TAG""#) && read(".github/workflows/ci.yml").contains("compose_release_notes.py --self-test"),
                    true, "补丁版说明: tag 校验调同一份合并脚本并校验拆得开,CI 跑它的自测")
        // 发版流水线的几道关卡:对被发布的 commit 整套跑 CI、appcast 签名用包内公钥验过、先草稿后公开、
        // 证书私钥不可导出、dmgbuild 按哈希装。
        expectEqual(yml.contains("uses: ./.github/workflows/ci.yml") && yml.contains("needs: [tag, checks, live-activity, build, intel-launch]"), true,
                    "发版关卡: 发布依赖 tag 校验与整套 CI 检查(构建跟检查同时跑)")
        expectEqual(read(".github/workflows/ci.yml").contains("workflow_call:"), true, "发版关卡: ci.yml 可被发版流程复用")
        expectEqual(yml.contains("swift .github/scripts/verify_sparkle_signature.swift"), true,
                    "发版关卡: 写 appcast 之前用包内 SUPublicEDKey 验签")
        expectEqual(read(".github/scripts/verify_sparkle_signature.swift").contains("SUPublicEDKey"), true,
                    "发版关卡: 验签脚本读的是 App 自己内置的公钥")
        expectEqual(yml.contains("draft: true") && yml.contains("gh release edit") && yml.contains("--draft=false"), true,
                    "发版关卡: Release 先草稿、核对资产后再公开")
        expectEqual(yml.contains("-T /usr/bin/codesign -x") && yml.contains("--require-hashes -r .github/scripts/dmgbuild-requirements.txt"), true,
                    "发版关卡: 签名私钥不可导出,dmgbuild 按哈希安装")
    }

}

@MainActor
func runSourceContractIdentityTests() {
    // ---- 身份与路径收口----
    //
    // 配置目录 `~/.config/lyrimuse`、两个 launchd label、两份日志文件名,在 Swift 侧只许出现在 Core
    // LyrimuseIdentity.swift 一处(App / Core 其余文件一律经 LyrimusePaths / LogFiles / LyrimuseIdentity 取);
    // Go 侧只许出现在 paths.go(其余文件经 configDir() / configFilePath() / logFilePath())。路径只有一处来源,
    // 任何漏网的字面量都是将来改目录 / 改名时会漏改的地方。App spawn 的每个引擎
    // 子命令都必须带 LyrimusePaths.engineProcessEnvironment(),否则子命令落回默认目录、跟本 App 不是同一份数据。
    do {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fm = FileManager.default
        func swiftFiles(under rel: String) -> [String] {
            let base = repoRoot.appendingPathComponent(rel).path
            guard let e = fm.enumerator(atPath: base) else { return [] }
            return e.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.map { base + "/" + $0 }.sorted()
        }
        func codeLines(_ path: String) -> [(Int, String)] {
            let src = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            return src.split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { i, line in
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("//") { return nil }
                // 行内注释里的举例不算:只看注释符之前的代码
                let code = String(line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
                return (i + 1, code)
            }
        }
        var offenders: [String] = []
        for path in swiftFiles(under: "lyrimuse/Sources/LyrimuseCore") + swiftFiles(under: "lyrimuse/Sources/lyrimuse") {
            let name = path.split(separator: "/").last.map(String.init) ?? path
            if name == "LyrimuseIdentity.swift" { continue }
            // 整个文件一个字面量都没有就不用逐行切(下面每一条都要求行里含其中之一)。
            let markers = [".config/lyrimuse", "Library/Logs/lyrimuse", "Library/Logs/Lyrimuse", "\"com.lyrimuse.collector",
                           "\"me.yudaotor.lyrimuse\"", "/Applications/Lyrimuse.app",
                           "Contents/Resources/collector", "Contents/Resources/lyrimuse-engine"]
            guard let whole = try? String(contentsOfFile: path, encoding: .utf8),
                  markers.contains(where: { sourceBytes(whole, contain: $0) }) else { continue }
            for (n, code) in codeLines(path) {
                if sourceBytes(code, contain: "L10n.t(") { continue }   // 面向用户的文案里写路径是给人看的,不是取值
                if sourceBytes(code, contain: ".config/lyrimuse") { offenders.append("\(name):\(n) .config/lyrimuse") }
                if sourceBytes(code, contain: "Library/Logs/lyrimuse") || sourceBytes(code, contain: "Library/Logs/Lyrimuse") {
                    offenders.append("\(name):\(n) 日志路径字面量(走 LogFiles)")
                }
                if sourceBytes(code, contain: "\"com.lyrimuse.collector") { offenders.append("\(name):\(n) 引擎 label 字面量") }
                if sourceBytes(code, contain: "\"me.yudaotor.lyrimuse\""), !sourceBytes(code, contain: "subsystem"), !sourceBytes(code, contain: "DispatchQueue(label:") {
                    offenders.append("\(name):\(n) bundle id 字面量(只许 Logger subsystem / 队列名用)")
                }
                if sourceBytes(code, contain: "/Applications/Lyrimuse.app") { offenders.append("\(name):\(n) 安装路径字面量") }
                if sourceBytes(code, contain: "Contents/Resources/collector") || sourceBytes(code, contain: "Contents/Resources/lyrimuse-engine") {
                    offenders.append("\(name):\(n) 引擎路径字面量(走 LyrimusePaths.bundledEnginePath)")
                }
            }
        }
        expectEqual(offenders, [], "身份收口(Swift): 配置目录 / 日志 / label / 安装路径 / 引擎路径只许在 LyrimuseIdentity.swift 里写字面量")

        var goOffenders: [String] = []
        let goDir = repoRoot.appendingPathComponent("lyrimuse-engine").path
        // `os.UserHomeDir()` 本身**不是**违规:读外部 App 的缓存(Music.app / 酷狗 / 网易云 /
        // QQ 音乐 / 汽水音乐 / Spotify 的容器目录)只能从家目录拼,`configDir()` 表达不了别人家的
        // 路径,那些函数头上也都写着"外部 App 的路径,不走 paths.go 那套身份口径"。这条守的是
        // 「别自己拼**这个项目**的目录」——所以只在同一个函数里拼出自家字样时才算违规。
        // 别改回"见到 os.UserHomeDir() 就红":那样每加一个读本地客户端数据的源都要来改闸,
        // 而闸想防的(改目录/改名时漏改一处)跟外部路径毫无关系。
        let ownPathMarkers = [".config", "library/logs", "lyrimuse", "clientname"]
        var externalHomeUses = 0
        for f in ((try? fm.contentsOfDirectory(atPath: goDir)) ?? []).filter({ $0.hasSuffix(".go") && !$0.hasSuffix("_test.go") && $0 != "paths.go" }).sorted() {
            // 下面每一条都要求行里含这几段之一,整个文件都没有就不用逐行切。
            guard let goText = try? String(contentsOfFile: goDir + "/" + f, encoding: .utf8),
                  ["\".config\", clientName", ".config/lyrimuse\"", "Library/Logs", "os.UserHomeDir()"]
                    .contains(where: { sourceBytes(goText, contain: $0) }) else { continue }
            let lines = codeLines(goDir + "/" + f)
            for (n, code) in lines {
                if code.contains("\".config\", clientName") || code.contains(".config/lyrimuse\"") { goOffenders.append("\(f):\(n) 配置目录") }
                if code.contains("Library/Logs") { goOffenders.append("\(f):\(n) 日志路径") }
                guard code.contains("os.UserHomeDir()") else { continue }
                // 这一行往下到本函数结束(最多 12 行)拼的是谁的目录。
                let body = lines
                    .filter { $0.0 > n && $0.0 <= n + 12 }
                    .prefix { !$0.1.hasPrefix("func ") }
                    .map(\.1).joined(separator: "\n").lowercased()
                if ownPathMarkers.contains(where: { body.contains($0) }) {
                    goOffenders.append("\(f):\(n) 自己拿家目录拼这个项目的目录(走 configDir())")
                } else {
                    externalHomeUses += 1
                }
            }
        }
        expectEqual(goOffenders, [], "身份收口(Go): 配置目录 / 日志路径只许在 paths.go 里拼,其余经 configDir() / logFilePath()")
        // 上面那条豁免必须**真的在用**:读外部 App 本地数据的那批源(applemusiclocal / kugoulocal /
        // neteaselocal / qqlocal / sodalocal / spotifyisrc)全靠 os.UserHomeDir() 拼别人家的容器目录。
        // 扫到 0 处 = 判据被改回"见到就红"、或者那批源没了 —— 两种都该有人看一眼,别让豁免变成空条款。
        expectEqual(externalHomeUses >= 4, true,
                    "身份收口(Go): 外部 App 路径这条豁免仍在真实使用中,实际 \(externalHomeUses) 处")
        let pathsGo = (try? String(contentsOfFile: goDir + "/paths.go", encoding: .utf8)) ?? ""
        expectEqual(pathsGo.contains("LYRIMUSE_CONFIG_DIR") && pathsGo.contains("LYRIMUSE_LOG_FILE") && pathsGo.contains("LYRIMUSE_APP_BUNDLE_ID"), true,
                    "身份收口(Go): paths.go 读的三个环境变量名与 Swift LyrimusePaths.engineEnvironment 一致")
        let companion = (try? String(contentsOfFile: goDir + "/companionlaunch.go", encoding: .utf8)) ?? ""
        expectEqual(companion.contains("\"-b\", appBundleID()"), true, "身份收口(Go): companion launch 用 appBundleID() 而不是写死 id(bundle id 由 App 经环境变量下发)")

        // App spawn 引擎子命令的每一处都带环境变量
        var spawnOffenders: [String] = []
        var spawnFiles = 0
        for path in swiftFiles(under: "lyrimuse/Sources/lyrimuse") {
            let src = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            guard sourceBytes(src, contain: "LyrimusePaths.bundledEnginePath") else { continue }
            spawnFiles += 1
            // spawn 有两种形状:自己 new Process 设 executableURL,以及走 ProcessRunner.run
            // (补上后一种 —— 「待补提交」清单的删除叉就是漏在那条路上:它是唯一
            // 一个用 ProcessRunner 的引擎子命令,而那个函数当时连环境参数都没有,于是
            // 这道守卫按 executableURL 数根本数不到它。配置目录一旦不是默认值,App 读的是一处、
            // delete-listen 删的却是默认目录,deleted:0,界面上就是"点了没反应")。
            // 两处都在收紧,起因是这道守卫**两次**都靠巧合成立:
            //
            // 一、匹配**不带**变量名前缀。原来数的是 `process.executableURL = …`,于是
            //    `EngineServiceManager.runCapturing` 里那句 `p.executableURL = …` 数不到 ——
            //    它是**真的在 spawn 引擎**(bundledEngineVersion → lyrimuse-engine version)、
            //    且当时不带环境,却因为 execs=0/envs=0 恰好"配平"蒙混过关:守卫当时成立靠的是
            //    "那个文件的变量恰好叫 p 不叫 process"。放宽后它红了,已给那处补上环境。
            //
            // 二、**只数代码、不数注释**。这段原来在原始文本上数,注释里但凡提到
            //    `.executableURL = …` 或 `engineProcessEnvironment()` 都会被算进去 ——
            //    修完第一条后,EngineServiceManager 那份解释性注释恰好把两个串各提了一次,
            //    计数变成 2=2 仍然"平",可那 2 里各有 1 个是注释。判据又一次靠巧合成立。
            //    用 codeLines 剥掉注释再数,计数只反映真实 spawn。
            let code = codeLines(path).map(\.1).joined(separator: "\n")
            let execs = code.components(separatedBy: ".executableURL = URL(fileURLWithPath:").count - 1
            // TranslationServiceTester.run、TranslationLLM.ModelLister.run 在 Core 里走 ProcessRunner,
            // 引擎路径和环境由调用处传。
            let runners = ["ProcessRunner.run(", "TranslationServiceTester.run(", "ModelLister.run("].reduce(0) { $0 + code.components(separatedBy: $1).count - 1 }
            let envs = code.components(separatedBy: "LyrimusePaths.engineProcessEnvironment()").count - 1
            if execs + runners != envs {
                spawnOffenders.append("\(path.split(separator: "/").last ?? ""): spawn \(execs + runners) 处(executableURL \(execs) + ProcessRunner \(runners)), environment \(envs) 处")
            }
        }
        expectEqual(spawnOffenders, [], "身份收口: App spawn 的引擎子命令每一处都传 engineProcessEnvironment()")
        expectEqual(spawnFiles >= 7, true,
                    "身份收口: 用 LyrimusePaths.bundledEnginePath 的文件至少 7 个(少了 = 有人绕开它自己拼路径,上面那条就数不到),实际 \(spawnFiles)")
        let csm = (try? String(contentsOfFile: repoRoot.appendingPathComponent("lyrimuse/Sources/lyrimuse/Settings/EngineServiceManager.swift").path, encoding: .utf8)) ?? ""
        expectEqual(csm.contains("\"EnvironmentVariables\": LyrimusePaths.engineEnvironment"), true, "身份收口: 引擎的 launchd plist 带 EnvironmentVariables")
    }

    // ---- 「主题」预览卡与主题里的未唱色----
    //
    // 主题打包文字色(已唱)/ 未唱色 / 背景色与毛玻璃 / 描边开关 / 描边色,套用时两处跟随封面一起关(04 章决策 33、34);
    // 设置页是预览卡网格,不再是 SwiftUI `Menu` 下拉;快捷菜单每项带四段色条(AppKit `NSMenuItem.image`);
    // 编辑台的浮层从舞台上沿往上弹、高度封顶在上方空间里,不盖住预览。
    do {
        let appDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func code(_ rel: String) -> String {
            (try? String(contentsOfFile: appDir.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
        }
        // 扫源码的守卫先剥注释行,免得注释里提到的写法把"不许出现 X"打红。
        func stripComments(_ src: String) -> String {
            strippingCommentLines(src)
        }
        let theme = stripComments(code("Settings/ColorTheme.swift"))
        expectEqual(theme.contains("public var karaokeUnsungColorHex: String"), true, "主题: 未唱色是主题的字段")
        expectEqual(sourceHas(theme, "decodeIfPresent(String.self, forKey: .karaokeUnsungColorHex)\n            ?? AppSettings.dimmedForegroundHex(foregroundColorHex)"), true,
                    "主题: 老 JSON 没有未唱色时按文字色淡化补上,不让整个数组解码失败")
        expectEqual(theme.contains("settings.karaokeUnsungColorHex = karaokeUnsungColorHex"), true, "主题: 套用时一并写未唱色")
        expectEqual(theme.contains("try? c.decodeIfPresent(String.self, forKey: .translationColorHex)")
                        && theme.contains("try c.encode(translationColorHex, forKey: .translationColorHex)")
                        && theme.contains("translationColorHex: settings.overlayTranslationColorHex")
                        && theme.contains("settings.overlayTranslationColorHex = translationColorHex")
                        && theme.contains("&& translationColorHex == other.translationColorHex"), true,
                    "主题: 旧主题不要求译文色,保存、套用和比较都带上译文色(包括彩虹)")
        expectEqual(theme.contains("settings.followsCoverArt = followsCoverArt"), true, "主题: 套用时按主题写文字色的跟随封面")
        expectEqual(theme.contains("settings.karaokeUnsungFollowsCoverArt = karaokeUnsungFollowsCoverArt"), true,
                    "主题: 套用时按主题写未唱色的跟随封面")
        expectEqual(theme.contains("&& (followsCoverArt || foregroundColorHex == other.foregroundColorHex)"), true,
                    "主题: 跟随封面时不比较那个看不见的备用色")
        expectEqual(theme.contains("&& (karaokeUnsungFollowsCoverArt || karaokeUnsungColorHex == other.karaokeUnsungColorHex)"), true, "主题: 判断当前是哪套时比较未唱色")
        expectEqual(theme.contains("settings.overlayBackgroundStyle = backgroundGlass ? .frostedGlass : .color")
                    && theme.contains("settings.overlayBackgroundStyle = .liquidGlass")
                    && theme.contains("settings.overlayGlassStyle = liquidGlassStyle"), true,
                    "主题切换同步纯色、毛玻璃和液态玻璃及原生档位")
        expectEqual(theme.contains("try c.encodeIfPresent(liquidGlassStyle, forKey: .liquidGlassStyle)")
                    && theme.contains("try? c.decodeIfPresent(LyricsGlassStyle.self, forKey: .liquidGlassStyle)")
                    && theme.contains("return liquidGlassStyle == other.liquidGlassStyle")
                    && theme.contains("liquidGlassStyle: settings.overlayBackgroundStyle == .liquidGlass ? settings.overlayGlassStyle : nil"), true,
                    "液态玻璃主题独立保存、兼容旧数据，按显示材质判等")
        expectEqual(theme.contains("try c.encode(glassAppearance, forKey: .glassTuning)")
                    && theme.contains("glassAppearance == other.glassAppearance")
                    && theme.contains("settings.overlayGlassTuning.adjusting(")
                    && theme.contains("transparency: glassTuning.transparency")
                    && !theme.contains("glassTuning.liveRefresh"), true,
                    "所有玻璃主题保留透明度，切换主题不会改动窗口的实时刷新选择")
        expectEqual(theme.contains("&& backgroundGlass == other.backgroundGlass"), true, "主题: 判断当前是哪套时比较毛玻璃")
        expectEqual(theme.contains("backgroundGlass = try c.decodeIfPresent(Bool.self, forKey: .backgroundGlass) ?? false"), true,
                    "主题: 老 JSON 没有毛玻璃字段时按关着算")
        expectEqual(theme.contains("public static var defaultTheme: ColorTheme { initialDefault }"), true,
                    "主题: 默认配色是内置预设里的一套,全新安装时预览卡里有一张是选中的")
        expectEqual(sourceHas(theme, "public static var builtInPresets: [ColorTheme] { [\n        initialDefault,"), true,
                    "主题: 「默认」排第一")
        expectEqual(theme.contains("static var legacyBuiltInPresets: [ColorTheme]"), true,
                    "主题: 上一轮六套内置主题的原始色值留着给升级迁移用")
        let appSettings = stripComments(code("Settings/AppSettings.swift"))
        expectEqual(appSettings.contains("migrateLegacyBuiltInTheme(hadPriorLaunch: storedKaraokeUnsungColorHex != nil)"), true,
                    "主题: 升级时把正在用的旧内置主题存进「我的配色主题」,全新安装不跑")
        expectEqual(theme.contains("karaokeUnsungFollowsCoverArt: AppSettings.defaultKaraokeUnsungFollowsCoverArt"), true,
                    "主题: 「默认」的未唱跟随封面跟全新安装的默认值是同一个常量")
        expectEqual(appSettings.contains("?? (defaults.string(forKey: Keys.karaokeUnsungColorHex) == nil ? Self.defaultKaraokeUnsungFollowsCoverArt : false)"), true,
                    "主题: 未唱跟随封面的新默认只给全新安装,升级用户没存过这个键时沿用旧缺省")
        expectEqual(theme.contains("followsCoverArt: AppSettings.defaultFollowsCoverArt"), true,
                    "主题: 「默认」的跟随封面跟全新安装的默认值是同一个常量")

        let swatch = code("Settings/ColorThemeSwatch.swift")
        expectEqual(swatch.contains("NSImage(size: size, flipped: false)"), true, "主题色条: 用 drawingHandler 画,动态色按绘制时外观解析")
        expectEqual(swatch.contains("NSColor.separatorColor"), true, "主题色条: 外框与段间用 separatorColor,深浅菜单都看得见")
        expectEqual(swatch.contains("if strokeEnabled {"), true, "主题色条: 描边开关决定最后一段是颜色还是斜线(经典白字 vs 白字描边靠它区分)")
        expectEqual(swatch.contains("private static let bandCount = 4"), true, "主题色条: 四段(已唱 / 未唱 / 背景 / 描边)")

        let rows = stripComments(code("UI/OverlayStyleSettingsRows.swift"))
        expectEqual(rows.contains("ThemePreviewCard(theme: theme, isCurrent: theme.hasSameColors(as: current))"), true,
                    "主题: 内置与自存主题都画成预览卡,选中判据是配色全等")
        expectEqual(rows.contains("Menu(Self.currentThemeLabel)"), false, "主题: 不再是下拉")
        expectEqual(rows.contains("let isUnsaved = !UnsavedColorThemeSnapshot.isKnown(current, settings: settings)"), true,
                    "主题: 当前配色跟哪套都对不上时才出「自定义」卡")
        let themeSrc = stripComments(code("Settings/ColorTheme.swift"))
        expectEqual(themeSrc.contains("(ColorTheme.builtInPresets + settings.customColorThemes).contains { $0.hasSameColors(as: theme) }"), true,
                    "主题: 「对得上某一套」的判据仍是内置 + 自存主题配色全等")
        // 套用主题前把手调没存的配色留一份(可恢复),三个入口都得走它,漏一个就又会丢配色。
        let quickMenu = stripComments(code("UI/OverlayQuickSettingsMenu.swift"))
        expectEqual(rows.components(separatedBy: "theme.applyKeepingUnsaved(to: settings)").count - 1, 2,
                    "主题: 设置页两处套用都先留存手调配色")
        expectEqual(quickMenu.contains("theme.applyKeepingUnsaved(to: AppSettings.shared)"), true,
                    "主题: 快捷菜单套用也先留存手调配色")
        expectEqual(rows.contains("theme.apply(to: settings)") || quickMenu.contains("theme.apply(to: AppSettings.shared)"), false,
                    "主题: 没有绕过留存直接套用的入口")
        let library = stripComments(code("UI/PresetLibrarySection.swift"))
        expectEqual(rows.contains("snapshot: { name in ColorTheme.current(settings, name: name) },")
                    && sourceHas(library, "card(snapshot(L10n.t(\"自定义\")), true, \"square.and.arrow.down\", texts.unsavedHelp)"), true,
                    "主题: 「自定义」卡用当前配色画、描选中框")
        expectEqual(rows.contains("Toggle(isOn: Binding("), false,
                    "主题: SwiftUI Menu 里的 Toggle 条目实测会让整份菜单画不出来(决策 21)")
        expectEqual(rows.contains("guard !settings.followsCoverArt"), false,
                    "配色主题: 当前是哪套不许被「跟随封面」短路")
        expectEqual(rows.contains(".alert(") || library.contains(".alert("), false, "主题: 命名 / 改名 / 删除确认都是内联,宿主之一是 transient 的 NSPopover")
        expectEqual(rows.contains("PresetLibrarySection(") && sourceHas(library, "Spacer(minLength: 12)\n                editorControls"), true,
                    "主题: 命名 / 改名 / 删除确认摆在「我的配色主题」标题行右侧,不另起一行(浮层高度封顶,多一行就得滚动)")
        let gallery = stripComments(code("UI/OverlayThemeGallery.swift"))
        expectEqual(gallery.contains(".lyricsTextStroke("), true, "主题预览卡: 描边跟悬浮窗同一个实现")
        expectEqual(sourceHas(gallery, ") {\nsilhouette(halves)\n}"), true, "主题预览卡: 描边剪影用实色分层画,不拿半透明的字")
        expectEqual(gallery.contains("theme.karaokeUnsungColorHex"), true, "主题预览卡: 示例歌词后半截用未唱色")
        expectEqual(gallery.contains("if theme.backgroundGlass { LyricsGlassBackground(shape: shape, intensity: theme.glassIntensity) }"), true,
                    "主题预览卡: 毛玻璃主题按主题的浓淡画出材质")
        expectEqual(theme.contains("if backgroundGlass { settings.overlayGlassIntensity = glassIntensity }"), true,
                    "主题: 浓淡只在主题开着毛玻璃时套用,不开毛玻璃的主题不改用户自己选的浓淡")
        expectEqual(theme.contains("&& (!backgroundGlass || glassIntensity == other.glassIntensity)"), true,
                    "主题: 浓淡只在毛玻璃开着时参与判等")
        let stage = stripComments(code("UI/OverlayEditorStage.swift"))
        expectEqual(stage.components(separatedBy: ".popover(").count - 1, 2,
                    "编辑台浮层: 只有工具栏按钮那一处和预览可点区域那一处挂 popover")
        expectEqual(stage.contains(".popover(isPresented: hotspotPopoverBinding, arrowEdge: .trailing)"), true,
                    "编辑台浮层: 从预览上点开的往被点那块右侧弹,不压在卡片上(04 章决策 43)")
        expectEqual(stage.contains(".popover(isPresented: popoverBinding(target), arrowEdge: .top)"), true,
                    "编辑台浮层: 挂在按钮上往上弹,箭头指着点的那颗,不往下压在预览上(04 章决策 61)")
        expectEqual(stage.contains("stageTopProbe.popoverHeightLimit(rowOffset: Self.rowOffsetAboveStage(target))"), true,
                    "编辑台浮层: 高度上限扣掉按钮那一行到舞台上沿的距离,不然空间不够时系统会翻下来盖住预览")
        expectEqual(stage.contains("maxHeight: popoverMaxHeight"), true,
                    "编辑台浮层: 高度封顶在舞台上方的剩余空间里,放不下时不让系统翻下来盖住预览")

        let quick = code("UI/OverlayQuickSettingsMenu.swift")
        // 快捷菜单「主题」子菜单跟设置页同一张清单:不放「跟随封面」,打勾只看配色字段。
        expectEqual(quick.contains("followsCoverArt"), false,
                    "配色主题: 快捷菜单子菜单里不再有「跟随封面」,打勾也不再被它短路")
        expectEqual(quick.contains("L10n.t(\"主题\"), symbol: \"paintpalette\""), true,
                    "配色主题: 快捷菜单子菜单标题跟设置页同名(「主题」)")
        expectEqual(quick.contains("item.image = theme.swatchImage()"), true, "配色主题: 快捷菜单每项带四段色条")
        expectEqual(quick.contains("let current = ColorTheme.current(settings)"), true, "配色主题: 快捷菜单与设置页共用同一份当前配色打包")

        // ⚙ 菜单排法(04 章决策 60):偏移、字号两行在最上面,菜单里原地调;控制条开关不进菜单。
        let quickCode = stripComments(quick)
        expectEqual(sourceHas(sourceBody("private func rebuild(_ menu: NSMenu) {", in: quickCode),
                              "in [stepperItem(offsetRow(column)), stepperItem(fontSizeRow(column)), .separator()].enumerated() { menu.insertItem(item, at: index) }"), true,
                    "⚙ 菜单: 歌词偏移、字号两行排在译文之前")
        expectEqual(quickCode.contains("overlayShowHoverControls"), false,
                    "⚙ 菜单: 不放「悬停时显示控制条」(菜单只能从控制条打开,关掉就回不来)")
        expectEqual(quickCode.contains("minus: (\"minus\", \"\\(L10n.t(\"延后\")) \\(seconds)\")")
                        && quickCode.contains("plus: (\"plus\", \"\\(L10n.t(\"提前\")) \\(seconds)\")")
                        && quickCode.contains("PlaybackCoordinator.shared.nudgeLyricsOffset(by: direction * AppSettings.shared.lyricsOffsetStepMs)")
                        && quickCode.contains("PlaybackCoordinator.shared.$trackLyricsOffsetMs")
                        && quickCode.contains("@objc private func stepDown() { onStep(-1) }")
                        && quickCode.contains("@objc private func stepUp() { onStep(1) }"), true,
                    "⚙ 菜单: 偏移 − 延后、+ 提前,按设置里的步长,显示这首歌那一部分(同灵动岛)")
        expectEqual(quickCode.contains("AppSettings.steppedOverlayFontSize(from: settings.fontSize, direction: direction)")
                        && quickCode.contains("let range = AppSettings.overlayFontSizeRange")
                        && code("Settings/AppSettings.swift").contains(
                            "min(max(size.rounded() + Double(direction * 2), overlayFontSizeRange.lowerBound), overlayFontSizeRange.upperBound)"), true,
                    "⚙ 菜单: 字号每下 ±2,夹在设置页滑杆同一个范围里")
        expectEqual(quickCode.contains("minusButton.action = #selector(stepDown)")
                        && quickCode.contains("plusButton.action = #selector(stepUp)")
                        && quickCode.contains("item.view = view"), true,
                    "⚙ 菜单: − / + 是菜单项视图里的按钮,点了菜单不关")
        expectEqual(quickCode.contains("minusButton = MenuStepButton(symbol: minus.symbol, help: minus.help, filled: true)")
                        && quickCode.contains("plusButton = MenuStepButton(symbol: plus.symbol, help: plus.help, filled: true)")
                        && quickCode.contains("options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]"), true,
                    "菜单偏移行: − / + 自己画悬停态(菜单开着时系统不画),两个菜单共用")
        expectEqual(quickCode.contains("override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }"), true,
                    "菜单偏移行: − / + 不吃符号自带的对齐边距,两颗一样大")

        // 菜单栏右键菜单(06 章决策 48):偏移跟 ⚙ 菜单同一行原地调,搜索歌词、译文 / 读音跟同名快捷键走同一个动作。
        let statusMenu = stripComments(code("MenuBar/MenuBarStatusMenu.swift"))
        expectEqual(statusMenu.contains("offset.view = MenuStepperRowView.lyricsOffset(column: .statusMenu)")
                        && quickCode.contains("private func offsetRow(_ column: MenuStepperRowView.IconColumn) -> MenuStepperRowView { .lyricsOffset(column: column) }")
                        && !statusMenu.contains("nudgeLyricsOffset"), true,
                    "右键菜单: 偏移跟 ⚙ 菜单共用同一行原地调的控件,不再是点一下就关的子菜单")
        expectEqual(statusMenu.contains("@objc private func searchLyrics() { AppActions.shared.openLyricsQuickSearch?() }")
                        && statusMenu.contains("LyrimuseActionRunner.perform(.toggleTranslationHotkey)")
                        && statusMenu.contains("LyrimuseActionRunner.perform(.toggleRomanizationHotkey)")
                        && statusMenu.contains("on: settings.overlayShowTranslation || settings.showTranslation,"), true,
                    "右键菜单: 搜索歌词、译文 / 读音跟同名快捷键同一个动作,两处有一处开着就打勾")
        expectEqual(statusMenu.contains("action: #selector(toggleTouchBarLyrics)))")
                        && statusMenu.contains("item.setShortcut(KeyboardShortcuts.getShortcut(for: KeyboardShortcuts.Name(shortcut)))"), true,
                    "右键菜单: 显示用户录的快捷键;触控栏那一项翻的是总开关,不挂展开 / 收起的快捷键")
        expectEqual(statusMenu.contains("if let update = SparkleUpdaterManager.shared.availableUpdate {")
                        && statusMenu.contains("selector: #selector(openSoftwareUpdate)")
                        && statusMenu.contains("AppMenuActions.openSoftwareUpdate()")
                        && stripComments(code("MenuBar/AppMainMenu.swift")).contains("AppActions.shared.requestSettings(.softwareUpdate)"), true,
                    "右键菜单: 有未装的新版本时「检查更新…」换成新版本提示,点了翻到「软件更新」页(同面板底栏)")

        // 「跟随当前窗口」认焦点屏(04 章决策 64):Lyrimuse 不在前台时 NSScreen.main 不跟别的 App 的焦点走。悬浮歌词和灵动岛
        // 共用 ActiveScreenFollower(05 章决策 86)。
        let follower = stripComments(code("UI/ActiveScreenFollower.swift"))
        let overlayController = stripComments(code("UI/LyricsOverlayWindowController.swift"))
        let notchController = stripComments(code("UI/NotchLyricsWindowController.swift"))
        expectEqual(sourceHas(follower, ".flatMap { OverlayPlacement.screenIndex(ofWindowBounds: $0, screens: screens.map(\\.frame)) }")
                        && sourceHas(follower, "guard let pid = app?.processIdentifier else { return nil }")
                        && !follower.contains("NSScreen.main")
                        && sourceHas(follower, "switch settle.observe(id, at: Date())")
                        && sourceHas(follower, "guard wanted else { return }\n settle.start()")
                        && sourceHas(follower, "self.appObserver = nil\n }\n settle.stop()"), true,
                    "跟随当前窗口: 焦点屏按前台 App 最前面那扇窗口认,不用 NSScreen.main;换屏判据走 Core")
        // 读前台进程号、列窗口清单要同步等别的进程回话(04 章决策 131):只在后台队列上的 `frontWindowBounds` 里做,
        // 主线程只拿 `frontmostApplication` 对象;问回来才判、才跟,关掉 / 重置后之前那一问作废。
        let followerAsk = sourceBody("private func ask(_ request: ActiveScreenAsk)", in: follower)
        let followerAnswered = sourceBody("private func answered(", in: follower)
        expectEqual(sourceCount(follower, ".processIdentifier") == 1
                        && sourceCount(follower, "CGWindowListCopyWindowInfo(") == 1
                        && sourceHas(sourceBody("private nonisolated static func frontWindowBounds(", in: follower), "CGWindowListCopyWindowInfo(")
                        && sourceHas(sourceBody("Self.queue.async", in: followerAsk), "let answer = Self.frontWindowBounds(of: app)")
                        && sourceHas(followerAsk, "let app = NSWorkspace.shared.frontmostApplication")
                        && sourceHas(sourceBody("func follow(force: Bool)", in: follower), "ask(.follow(force: force))")
                        && sourceHas(sourceBody("private func check()", in: follower), "guard canMove() else { return }\n ask(.check)")
                        && sourceHas(followerAnswered, "guard generation == self.generation, let screen, let id else { return }")
                        && sourceHas(followerAnswered, "case .follow:\n settle.followed(id)\n onFollow(screen, false)")
                        && sourceHas(sourceBody("private func dropPendingAsks()", in: follower), "generation += 1\n queued = nil")
                        && sourceHas(sourceBody("func reset()", in: follower), "dropPendingAsks()")
                        && sourceHas(sourceBody("private func stop()", in: follower), "dropPendingAsks()"), true,
                    "跟随当前窗口: 前台进程号和窗口清单在后台队列上读,主线程只拿对象;关掉、重置后之前那一问作废")
        expectEqual(overlayController.contains("private let activeScreen = ActiveScreenFollower()")
                        && overlayController.contains("activeScreen.canMove = { [weak self] in self.map { !$0.isDragArmed } ?? false }")
                        && !overlayController.contains("NSScreen.main"), true,
                    "跟随当前窗口: 悬浮歌词用共用部件,拖着窗口时不搬")
        expectEqual(notchController.contains("private let activeScreen = ActiveScreenFollower()")
                        && notchController.contains("activeScreen.update(wanted: followsActiveScreen && shownApartFromFullScreen)")
                        && notchController.contains(".map { follows, allScreens in follows && !allScreens }")
                        && notchController.contains("if AppSettings.shared.notchFollowsActiveScreen && !AppSettings.shared.notchAllScreens {")
                        && notchController.contains("self?.refreshFullScreenCover()\n                    self?.syncActiveScreenTracking()"), true,
                    "灵动岛跟随当前窗口: 主实例盯焦点屏(跟全部屏幕互斥、藏着时不盯),targetScreen 贴跟到的那块,插拔屏幕重判")
        expectEqual(stripComments(notchStageSource { code("UI/" + $0) }).contains("NotchFollowedScreen.shared.$id.removeDuplicates().map { _ in () }"),
                    true, "灵动岛跟随当前窗口: 跟到的屏换了,编辑台预览跟着重排")
        let notchStage = stripComments(notchStageSource { code("UI/" + $0) })
        expectEqual(notchStage.contains("(Self.followActiveTag, L10n.t(\"跟随当前窗口\"))")
                        && notchStage.contains("if settings.notchFollowsActiveScreen != follows {")
                        && notchStage.contains("settings.notchFollowsActiveScreen = AppSettings.defaultNotchFollowsActiveScreen"), true,
                    "灵动岛跟随当前窗口: 「显示在」下拉多一档,跟自动 / 全部屏幕 / 指定屏互斥,恢复默认关掉")
    }

    // ---- 关于页页头的漂浮符号走 Core Animation----
    //
    // 原来是 TimelineView(.animation) 30fps 按 sin(t) 算偏移,页面开着就每秒 30 次重排整个设置窗口,
    // 暂停播放时 App 仍占约 11% CPU(14 章决策 43)。
    do {
        let appDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        let raw = (try? String(contentsOfFile: appDir.appendingPathComponent("Settings/AboutHeroBackdrop.swift").path, encoding: .utf8)) ?? ""
        let code = strippingCommentLines(raw)
        expectEqual(code.isEmpty, false, "关于页页头: 读得到 AboutHeroBackdrop.swift")
        expectEqual(code.contains("TimelineView("), false, "关于页页头: 不许用 TimelineView 逐帧驱动漂浮")
        expectEqual(code.contains("LayerFloating("), true, "关于页页头: 漂浮交给 Core Animation(LayerFloating)")
        expectEqual(code.contains("animating: !reduceMotion && windowVisible"), true,
                    "关于页页头: 减弱动态效果或窗口看不见时摘掉动画")
    }

    // ---- 诊断导出的崩溃报告段----
    //
    // 解析在 Core(纯 Foundation、不碰文件系统,好测),App 侧只做目录扫描;这一段跟其它日志段一样必须过脱敏
    // (DiagnosticsExporter 头注的硬约束);归属靠正文的 bundle id / 包路径,不只看文件名。
    do {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func read(_ rel: String) -> String {
            (try? String(contentsOfFile: repoRoot.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
        }
        let exporter = read("lyrimuse/Sources/lyrimuse/Settings/DiagnosticsExporter.swift")
        expectEqual(exporter.contains("== Recent Crash Reports"), true, "崩溃报告段: 诊断导出有这一段")
        expectEqual(exporter.contains("recentCrashReportLines().map { LogRedactor.redactAll($0, secrets: secrets) }"), true,
                    "崩溃报告段: 这一段同样过脱敏")
        expectEqual(exporter.contains("CrashReportSummary.parse("), true, "崩溃报告段: 解析走 Core,不在 App 里另写一份")
        expectEqual(exporter.contains("CrashReportSummary.select("), true, "崩溃报告段: 每进程限量走 Core 的 select")
        expectEqual(exporter.contains("belongsToApp("), true, "崩溃报告段: 正文按 bundle id / 包路径确认归属")
        let core = read("lyrimuse/Sources/LyrimuseCore/Telemetry/CrashReportSummary.swift")
        expectEqual(core.isEmpty, false, "崩溃报告段: 读得到 CrashReportSummary.swift")
        expectEqual(core.contains("import AppKit"), false, "崩溃报告段: Core 侧纯 Foundation")
        expectEqual(core.contains("FileManager"), false, "崩溃报告段: Core 侧不碰文件系统(目录扫描在 App 侧)")
        expectEqual(read("lyrimuse/Sources/lyrimuse-selftest/OpsDiagnosticsTests.swift").contains("CrashReportSummary.parse("), true,
                    "崩溃报告段: selftest 覆盖解析")

        // ---- 产物形态:报告 + 两份**完整**日志,打成 zip ----
        //
        // 钉的是"完整"和"脱敏"必须同时成立。少了完整,要查的那一刻常落在窗口外(实测
        // first-resolve 决策年龄 p90 是 7.2 天,而原来的导出窗口只有 4 小时、还压着 5000 行
        // 上限,实测连 4 小时都给不全);少了脱敏,就等于让用户把未经处理的原始日志发出去,
        // 那正是 LogRedactor 当初要堵的事。
        expectEqual(exporter.contains(").zip\""), true, "诊断包: 产物是 zip,不是单个 txt")
        expectEqual(exporter.contains("writeDiagnosticsBundle("), true, "诊断包: 有打包入口")
        expectEqual(exporter.contains("(\"report.txt\", report)"), true, "诊断包: 报告单独成文件")
        expectEqual(exporter.contains("LogFiles.engine.lastPathComponent, fullEngineLogText(secrets: secrets)"),
                    true, "诊断包: 引擎完整日志单独成文件")
        // 刚轮转完就导出时历史全在 .old 里:最近一份归档也要进包,同样过脱敏。
        expectEqual(exporter.contains("files.append((LogFiles.engine.lastPathComponent + \".old\", archived))"),
                    true, "诊断包: 引擎最近一份轮转归档也进包")
        expectEqual(exporter.contains("(\"app-log.txt\", fullAppLogText(secrets: secrets))"),
                    true, "诊断包: App 完整日志单独成文件")
        // 这两个函数各自是完整日志的唯一出口,漏掉任何一处 redactAll 就是把原始日志发出去。
        expectEqual(exporter.contains("return LogRedactor.redactAll(content, secrets: secrets)"),
                    true, "诊断包: 引擎完整日志过脱敏")
        expectEqual(exporter.contains("LogRedactor.redactAll(recentAppLogLines()"),
                    true, "诊断包: App 完整日志过脱敏")
        // 按时间窗口 / 行数上限截引擎日志那条路已经废掉,别让它复活。
        expectEqual(exporter.contains("recentEngineLogLines"), false, "诊断包: 不再按时间窗口截断")
        expectEqual(exporter.contains("hardLineCap"), false, "诊断包: 不再有行数硬上限")
    }

    // ---- 补提交的反馈不许长在会消失的容器里----
    //
    // 现象是「补提交之后没有反馈」。根因不是忘了写文案,而是那句「已补 N 条」长在
    // 待补清单那一块里,而它的出现条件是 `eligible > 0` —— 补得越干净 eligible 越接近 0,
    // 整块连同结果一起从界面上消失。**补全成功 = 零反馈**,最该庆祝的那一次最安静。
    //
    // 钉三件事,任何一条被拆掉都会把「点完没动静」放回来:
    // ① 结果文案有独立产出点 backfillRunResultText(),经 backfillStatusLine() 进页头小字
    //    (lastfmHeaderNotes),而小字不在待补交胶囊的出现条件里面;
    // ② lastRunFailed 还在:它是「跑了但失败」跟「还没跑过」的唯一区分(两者的 lastRun 都是 nil),
    //    没它失败就是静默的;
    // ③ abortedReason 在界面层有消费点 —— 限流(29)/凭据失效/服务端拒收整批**只**经由它出声,
    //    而它从加进 Outcome 那天起到一直只被解码、从没有过任何显示面。
    do {
        let packageDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let repoRoot = packageDir.deletingLastPathComponent()
        func read(_ rel: String) -> String {
            (try? String(contentsOfFile: repoRoot.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
        }
        // 只数代码行:这两个文件的注释比代码长,注释里提到符号名不算数(同「身份与路径收口」
        // 那道守卫收紧时踩过的坑)。
        func codeHits(_ src: String, _ needle: String) -> Int {
            src.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { acc, line in
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { return acc }
                let code = String(line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
                return acc + (code.contains(needle) ? 1 : 0)
            }
        }
        let tab = read("lyrimuse/Sources/lyrimuse/AccountLinkingTab.swift")
        let svc = read("lyrimuse/Sources/lyrimuse/Settings/ScrobbleBackfillService.swift")
        if tab.isEmpty || svc.isEmpty {
            expectEqual(true, false, "补提交反馈: 读不到 AccountLinkingTab / ScrobbleBackfillService —— 守卫本身失效了")
        } else {
            expectEqual(sourceHas(sourceBody("private func backfillStatusLine() -> String?", in: tab),
                                  "if let result = backfillRunResultText() { return result }")
                        && sourceHas(sourceBody("private var lastfmHeaderNotes: [String]", in: tab), "[lastfmScrobbleNote, backfillStatusLine()].compactMap { $0 }")
                        && sourceHas(sourceBody("private var accountHeaderControls: some View", in: tab),
                                     "AccountHeaderControlsBlock(pending: pendingShown, notes: lastfmHeaderNotes) { lastfmPendingControls }")
                        && sourceHas(sourceBody("private struct AccountHeaderControlsBlock<Items: View>: View {", in: tab), "if pending || !notes.isEmpty {"), true,
                        "补提交反馈: 结果那句在页头小字里,不随待补交胶囊收起(补干净了胶囊没了,结果还在)")
            expectEqual(svc.contains("var lastRunFailed"), true,
                        "补提交反馈: lastRunFailed 还在 —— 没它「跑了但失败」跟「还没跑过」是同一个状态")
            expectEqual(codeHits(tab, "abortedReason") >= 1, true,
                        "补提交反馈: abortedReason 要有界面消费点(限流/凭据失效/整批被拒只经由它出声)")
            // 核对不了的隔离收听:引擎空跑报 unverifiable;连着账号且有这种收听时一行加「仍然补交」,按下走 -unverifiable。
            let cli = read("lyrimuse-engine/backfillcli.go")
            expectEqual(sourceHas(svc, "(unverifiable ? [\"-unverifiable\"] : [])")
                        && sourceHas(cli, "fs.Bool(\"unverifiable\"")
                        && sourceHas(tab, "if (backfill.pending?.unverifiable ?? 0) > 0 { lastfmUnverifiableControls }")
                        && sourceHas(sourceBody("private var lastfmUnverifiableControls: some View", in: tab),
                                     "Button(L10n.t(\"仍然补交\")) { backfill.runBackfill(unverifiable: true) }"), true,
                        "补提交反馈: 核对不了的隔离收听有一行和「仍然补交」(跟待补清单的「补交」分开叫),按下只交它们(backfill-lastfm -unverifiable)")
            // 「仍然补交」途中只读接口恢复、剩下的留给自动核对(引擎 leftToCheck):结果那句说清,不是只报「已补 0 条」。
            expectEqual(sourceHas(sourceBody("private func backfillRunResultText()", in: tab), "if last.leftToCheck > 0 {")
                        && sourceHas(sourceBody("private func backfillRunResultText()", in: tab), "L10n.t(\"已能与 Last.fm 核对，其余 %@ 条将自动核对\")")
                        && sourceHas(svc, "leftToCheck = try c.decodeIfPresent(Int.self, forKey: .leftToCheck) ?? 0"), true,
                        "补提交反馈: 「仍然补交」途中读接口恢复,结果那句说剩下的留给自动核对")
            // 结果那句的说法和次序同 ListenBrainz(按次收听、分单复数,中断时报还剩几次);done / aborted 预览盖在结果上。
            let resultText = sourceBody("private func backfillRunResultText()", in: tab)
            expectEqual(["let shown = backfill.shownLastRun",
                         "if shown.failed { return L10n.t(\"无法完成补交\") }",
                         "L10n.plural(\"已补交 %@ 次收听\", count: last.accepted)",
                         "L10n.plural(\"%@ 次被 Last.fm 拒收\", count: last.ignored)",
                         "L10n.plural(\"%@ 次收听待补交\", count: left)"].allSatisfy { sourceHas(resultText, $0) }
                        && !sourceHas(resultText, "条被 Last.fm 拒绝") && !sourceHas(resultText, "已补 %@ 条"), true,
                        "补提交反馈: 结果那句同 ListenBrainz 的说法(已补交 N 次收听 / N 次被拒收 / 中断时还剩 N 次)")
            expectEqual(sourceHas(sourceBody("func setDebugResult(aborted: Bool)", in: svc), "debugLastRun = run\napplyDebugPending(aborted ? 5 : 0)")
                        && sourceHas(sourceBody("func setDebugPending(count: Int?)", in: svc), "debugLastRun = nil")
                        && sourceHas(sourceBody("func setDebugProgress(lookingUp: Bool?)", in: svc), "debugLastRun = nil")
                        && sourceHas(svc, "if let debugLastRun { return (debugLastRun, false) }"), true,
                        "补提交反馈: debug/lastfm-backfill?state=done|aborted 盖结果、一次只造一档、state=auto 交还")
        }
    }

    // ---- Go 的 omitempty 撞 Swift 的合成解码器(同一个坑第二次)----
    //
    // Swift 自动合成的 init(from:) 对**非可选**属性一律走 decode(_:forKey:),缺 key 直接
    // throw ——「属性写了默认值、缺 key 就退回默认值」是错的(两次都是这么以为才写成那样)。
    // 而 Go 的 `omitempty` 恰恰让零值字段整个不出现。两边一撞,一行完全正常的输出会**整行**
    // 解不出来,调用方那句 try? 再把 DecodingError 吞成 nil —— 表现是功能静默失效、日志干净。
    //
    // 两次事故,同一条 Go→Swift 边界:
    //  ① 「重新自动匹配」的结论:decidable==false 这条完全正常的分支里引擎不写 decisionJSON,
    //     于是那一行解码失败、结论恒为 nil,好几种该有专属文案的正常结局被吞成兜底那一句;
    //  ② backfillOutcome → ScrobbleBackfillService.Outcome:Go 的 Items 只在
    //     dry-run 分支填,于是**每一次真跑**的输出都没有 items 键、都被读成失败。它从 da7d5d2
    //     功能上线那天起就这样(两侧一个字没改过),只是 lastRunFailed 那天才把它从"一声不吭"
    //     变成"界面报一句失败" —— 用户那趟 26 条全补进了 Last.fm、markBackfilled 的回执也落了
    //     盘,界面却说「补提交没能完成，请稍后再试」。
    //
    // 守卫从 **Go 的 struct tag** 反推要求,不是抄一份键名清单:谁哪天给别的字段加个 omitempty
    // 这里就会红。Swift 侧满足其一即可 —— 那个键用 decodeIfPresent 解,或者属性本身是可选。
    do {
        let packageDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let repoRoot = packageDir.deletingLastPathComponent()
        func read(_ rel: String) -> String {
            (try? String(contentsOfFile: repoRoot.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
        }
        /// Go 某个 struct 体内所有带 omitempty 的 json 键。
        func omitemptyKeys(_ go: String, _ name: String) -> [String] {
            guard let start = go.range(of: "\ntype \(name) struct {") else { return [] }
            let rest = go[start.upperBound...]
            guard let end = rest.range(of: "\n}") else { return [] }
            var keys: [String] = []
            for line in rest[..<end.lowerBound].split(separator: "\n") {
                guard let open = line.range(of: "json:\"") else { continue }
                let after = line[open.upperBound...]
                guard let close = after.range(of: "\"") else { continue }
                let parts = after[..<close.lowerBound].split(separator: ",").map(String.init)
                if parts.count > 1, parts.dropFirst().contains("omitempty"), let key = parts.first {
                    keys.append(key)
                }
            }
            return keys
        }
        /// Swift 侧对应结构体的源码块。按大括号配平截出来,免得命中同一文件里别的结构体的同名属性。
        func swiftStruct(_ swift: String, _ name: String) -> String? {
            guard let start = swift.range(of: "struct \(name):") else { return nil }
            var depth = 0
            var opened = false
            var out: [Substring] = []
            for line in swift[start.lowerBound...].split(separator: "\n", omittingEmptySubsequences: false) {
                out.append(line)
                depth += line.filter { $0 == "{" }.count
                depth -= line.filter { $0 == "}" }.count
                if line.contains("{") { opened = true }
                if opened, depth <= 0 { break }
            }
            return out.joined(separator: "\n")
        }
        /// 这个键缺了会不会炸:用 decodeIfPresent 解的、或者属性本身可选的,都不会。
        func tolerant(_ body: String, _ key: String) -> Bool {
            for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("//") { continue }
                // 收尾的右括号一起匹配,否则 `.winner` 会被 `.winnerScore` 那行顶掉。
                if line.contains("decodeIfPresent("), line.contains("forKey: .\(key))") { return true }
                let decl = line.hasPrefix("public ") ? String(line.dropFirst("public ".count)) : line
                if decl.hasPrefix("var \(key):") || decl.hasPrefix("let \(key):"), decl.contains("?") { return true }
            }
            return false
        }
        let boundaries: [(go: String, goStruct: String, swift: String, swiftStruct: String)] = [
            ("lyrimuse-engine/backfill.go", "backfillOutcome",
             "lyrimuse/Sources/lyrimuse/Settings/ScrobbleBackfillService.swift", "Outcome"),
            ("lyrimuse-engine/backfill.go", "backfillItem",
             "lyrimuse/Sources/lyrimuse/Settings/ScrobbleBackfillService.swift", "Item"),
            ("lyrimuse-engine/lyricsrematch.go", "lyricsRematchStatus",
             "lyrimuse/Sources/LyrimuseCore/Local/LyricsRematch.swift", "Status"),
            ("lyrimuse-engine/lyricsrematch.go", "lyricsRematchResult",
             "lyrimuse/Sources/LyrimuseCore/Local/LyricsRematch.swift", "Conclusion"),
        ]
        for b in boundaries {
            let go = read(b.go)
            guard !go.isEmpty, let body = swiftStruct(read(b.swift), b.swiftStruct) else {
                expectEqual(true, false,
                            "omitempty 边界: 读不到 \(b.go) 的 \(b.goStruct) 或 \(b.swift) 的 \(b.swiftStruct) —— 守卫本身失效了")
                continue
            }
            let keys = omitemptyKeys(go, b.goStruct)
            expectEqual(keys.isEmpty, false,
                        "omitempty 边界: \(b.goStruct) 里一个 omitempty 都没解出来(守卫自身跑空了)")
            expectEqual(keys.filter { !tolerant(body, $0) }, [],
                        "omitempty 边界: \(b.swiftStruct) 这些键缺了会让整行解不出来,要 decodeIfPresent 或把属性改成可选")
        }
    }

    // ---- 日志规范----
    //
    // 业界通用范式,规则写在 AGENTS.md「容易踩的具体坑 → 日志」:正文一律英文、`component: message key=value`;
    // App/Core 侧只用统一 subsystem 的 os.Logger,禁 NSLog / 裸 print(诊断导出按 subsystem 查 OSLogStore,
    // 绕开 Logger 的日志进不了导出);引擎走 stdlib log.Printf。这里只守机器能查的四件事:两侧日志
    // 字面量不含 CJK、App/Core 里没有 NSLog( / 裸 print(、App 的 Logger 字面量 subsystem 只有一个、
    // Core 的 Logger 一律用 LyrimuseIdentity.logSubsystem(selftest 和命令行工具里落到另一个 subsystem)。
    // 确需例外在那一行行尾写 `// log-style: allow`。只看字面量本身,不看行尾注释(注释可以是中文)。
    do {
        let packageDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let repoRoot = packageDir.deletingLastPathComponent()
        func hasCJK(_ s: Substring) -> Bool {
            s.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
        }
        /// 从 `("` 之后取到第一个未转义的 `"` 为止 —— Go 的格式串 / Swift 字面量的前半段都够用。
        func firstLiteral(_ line: String) -> Substring? {
            guard let open = line.range(of: "(\"") else { return nil }
            var i = open.upperBound
            var prev: Character = " "
            while i < line.endIndex {
                if line[i] == "\"" && prev != "\\" { return line[open.upperBound..<i] }
                prev = line[i]; i = line.index(after: i)
            }
            return nil
        }
        func files(under dir: URL, suffix: String) -> [(rel: String, text: String)] {
            var out: [(String, String)] = []
            if let walker = FileManager.default.enumerator(atPath: dir.path) {
                for case let rel as String in walker where rel.hasSuffix(suffix) {
                    if let text = try? String(contentsOfFile: dir.appendingPathComponent(rel).path, encoding: .utf8) {
                        out.append((rel, text))
                    }
                }
            }
            return out.sorted { $0.0 < $1.0 }
        }
        var offenders: [String] = []
        var subsystems: Set<String> = []
        let swiftLogCall = try? NSRegularExpression(pattern: #"logger\.(debug|info|notice|error|warning|fault|log)\(""#)
        for dir in ["Sources/lyrimuse", "Sources/LyrimuseCore"] {
            let needles = ["NSLog(", "print(", "Logger(subsystem:", "logger."]
            for (rel, text) in files(under: packageDir.appendingPathComponent(dir), suffix: ".swift")
            where needles.contains(where: { sourceBytes(text, contain: $0) }) {
                for (n, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                where needles.contains(where: { sourceBytes(raw, contain: $0) }) {
                    let line = String(raw)
                    let t = line.trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix("//") || line.contains("// log-style: allow") { continue }
                    if t.contains("NSLog(") || t.hasPrefix("print(") {
                        offenders.append("\(dir)/\(rel):\(n + 1) NSLog/print")
                    }
                    if let r = line.range(of: "Logger(subsystem: \"") {
                        let rest = line[r.upperBound...]
                        if let q = rest.firstIndex(of: "\"") { subsystems.insert(String(rest[..<q])) }
                    }
                    if dir == "Sources/LyrimuseCore", line.contains("Logger(subsystem:"),
                       !line.contains("Logger(subsystem: LyrimuseIdentity.logSubsystem,") {
                        offenders.append("\(dir)/\(rel):\(n + 1) Core Logger not on LyrimuseIdentity.logSubsystem")
                    }
                    if let re = swiftLogCall,
                       re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil,
                       let open = line.range(of: "(\""), let close = line.range(of: "\")", options: .backwards),
                       open.upperBound <= close.lowerBound, hasCJK(line[open.upperBound..<close.lowerBound]) {
                        offenders.append("\(dir)/\(rel):\(n + 1) CJK in log literal")
                    }
                }
            }
        }
        // 引擎新写的日志走 slog.Debug/Info/Warn/Error(logsink.go),一并扫。
        let goLogCall = try? NSRegularExpression(pattern: #"\b(?:log|slog)\.(Printf|Println|Print|Fatalf|Fatal|Debug|Info|Warn|Error)\(""#)
        for (rel, text) in files(under: repoRoot.appendingPathComponent("lyrimuse-engine"), suffix: ".go")
        where !rel.hasSuffix("_test.go") && !rel.contains("/") && sourceBytes(text, contain: "log.") {
            for (n, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where sourceBytes(raw, contain: "log.") {
                let line = String(raw)
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("//") || line.contains("// log-style: allow") { continue }
                if let re = goLogCall,
                   re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil,
                   let lit = firstLiteral(line), hasCJK(lit) {
                    offenders.append("lyrimuse-engine/\(rel):\(n + 1) CJK in log literal")
                }
            }
        }
        expectEqual(offenders, [], "日志规范: 以下位置违反(日志字面量含 CJK / NSLog / 裸 print / Core 的 Logger 没走 LyrimuseIdentity.logSubsystem),规则见 AGENTS.md「日志」")
        expectEqual(subsystems, ["me.yudaotor.lyrimuse"], "日志规范: Logger 的 subsystem 只允许 me.yudaotor.lyrimuse(诊断导出按它查 OSLogStore)")
        expectEqual(LyrimuseIdentity.resolvedLogSubsystem(mainBundleIdentifier: "me.yudaotor.lyrimuse"), "me.yudaotor.lyrimuse",
                    "日志规范: App 进程里 Core 的日志跟 App 同一个 subsystem")
        expectEqual(LyrimuseIdentity.resolvedLogSubsystem(mainBundleIdentifier: nil), "me.yudaotor.lyrimuse.tools",
                    "日志规范: 没有 bundle id 的命令行进程(selftest、临时工具)落到 tools")
        expectEqual(LyrimuseIdentity.resolvedLogSubsystem(mainBundleIdentifier: "com.example.other"), "me.yudaotor.lyrimuse.tools",
                    "日志规范: 别的 bundle 里也落到 tools")
        expectEqual(LyrimuseIdentity.logSubsystem, "me.yudaotor.lyrimuse.tools", "日志规范: selftest 自己的日志不进 App 那个 subsystem")
    }

    // ---- reload 合并:清 in-flight 必须条件置空----
    //
    // EnrichCacheStore.reload 靠「在飞的 Task」做合并 —— 设置页「歌词库统计」和「歌词管理」
    // 各有一条 2 秒轮询,扫库跑着的时候它们会在同一拍上各调一次 reload,同一份 86MB 文件
    // 解析两遍还互相抢内存带宽。
    //
    // 无条件 `inFlightReload = nil` 会抹掉**别人**在飞的 Task,下一个调用者又并发跑一遍,
    // 合并当场失效 —— 而且不报错、不崩溃,只表现为"怎么又慢了",查起来极贵。
    // 这一行就是这么埋过坑的(那次的合并判据还错在看"上次跑完时间戳"、挡不住同时起跑的
    // 两次)。所以把这一行钉死在这里。
    //
    // 另一头也埋过坑:等在飞的那次时写成 `while let t = inFlightReload { await t.value }`,醒来时起跑方
    // 还没轮到条件置空,引用仍指着已完成的 Task,await 已完成的 Task 立即返回、不让出主线程,于是主线程原地
    // 空转、整个 App 卡死(一打开歌词管理就卡)。所以每个这样的等待循环都要自己把已完成的那个清掉。
    do {
        let packageDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let path = packageDir
            .appendingPathComponent("Sources/lyrimuse/LyricsManager/EnrichCacheStore.swift").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        expectEqual(text.isEmpty, false, "reload 合并: 读不到 EnrichCacheStore.swift,这道守卫成了摆设")
        var bare: [Int] = []
        var guarded = 0
        var starterGuarded = 0
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        for (n, t) in lines.enumerated() {
            // 注释里会引用这段代码讲为什么,不算数。
            guard !t.hasPrefix("//"), t.contains("inFlightReload = nil") else { continue }
            if t.range(of: #"^if inFlightReload == [A-Za-z]+ \{ inFlightReload = nil \}$"#, options: .regularExpression) != nil {
                guarded += 1
                if t.hasPrefix("if inFlightReload == task ") { starterGuarded += 1 }
            } else {
                bare.append(n + 1)
            }
        }
        expectEqual(bare, [],
                    "reload 合并: 这些行是无条件的 inFlightReload = nil,会抹掉别人在飞的 Task(见 2026-09-04 教训)")
        expectEqual(starterGuarded, 1,
                    "reload 合并: 起跑方恰好一处 `if inFlightReload == task { inFlightReload = nil }`")
        // 每个 `while let x = inFlightReload {` 等待循环,体内都要有 `if inFlightReload == x { inFlightReload = nil }`。
        var waitLoops = 0
        for (n, t) in lines.enumerated() {
            // 不锚行尾:单行写法 `while let t = inFlightReload { await t.value }` 正是出过事的那种,也要扫到。
            guard let m = t.range(of: #"^while let [A-Za-z]+ = inFlightReload \{"#, options: .regularExpression) else { continue }
            waitLoops += 1
            let name = t[m].dropFirst("while let ".count).prefix { $0.isLetter }
            let body = [String(t[m.upperBound...])] + lines[(n + 1)..<min(lines.count, n + 4)]
            expectEqual(body.contains { $0.contains("if inFlightReload == \(name) { inFlightReload = nil }") }, true,
                        "reload 合并: 第 \(n + 1) 行的等待循环没清掉已完成的 Task —— 主线程会原地空转卡死")
        }
        expectEqual(waitLoops >= 1, true, "reload 合并: 扫到了等待在飞读盘的 while 循环(扫不到 = 写法变了,先修这条闸)")
        expectEqual(guarded, starterGuarded + waitLoops,
                    "reload 合并: 条件置空只出现在起跑方和等待循环里")
    }

    // ---- 设置页判定走 Core ----
    //
    // 导入净化 / 恢复落盘闸 / 热力图截断的判据在 Core 里测;这里钉住 App 侧真的调用它们,
    // 免得哪天有人在 App 里另写一份,Core 那边的测试就成了摆设。
    do {
        let appDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func code(_ rel: String) -> String {
            (try? String(contentsOfFile: appDir.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
        }
        let portability = code("Settings/ConfigPortability.swift")
        expectEqual(portability.contains("ImportPolicy.sanitizedConfig(configObj)"), true, "设置判定走 Core: 导入配置净化")
        expectEqual(portability.contains("sanitizeImportedConfig(configObj)"), true, "设置判定走 Core: importData 用了净化")
        let backup = code("Settings/LyricsBackupStore.swift")
        expectEqual(backup.contains("LyricsBackupArchive.restoreTarget(named: name, in: dir)"), true, "设置判定走 Core: 恢复落盘闸")
        expectEqual(backup.contains("appendingPathComponent(name).standardizedFileURL"), false, "设置判定走 Core: 恢复不许自己另写一份落盘闸")
        // 存量迁移只在引擎启动时跑:恢复交给常驻引擎采纳之后要当场重启它一次。
        if let adopt = backup.range(of: "EnrichEditChannel.send(\"adopt_restore\""),
           let restart = backup.range(of: "EngineRestartCoordinator.shared.requestRestart()") {
            expectEqual(adopt.upperBound < restart.lowerBound, true, "恢复: 采纳之后重启引擎")
        } else {
            expectEqual(false, true, "恢复: 找不到采纳请求或重启引擎")
        }
        let stats = code("Settings/LastfmStatsService.swift")
        expectEqual(stats.contains("LastfmHeatmapTruncation.looksTruncated("), true, "设置判定走 Core: 热力图截断")
        expectEqual(stats.contains("* 0.7"), false, "设置判定走 Core: 截断阈值不在 App 里另写一份")
        // 歌手榜头像:合并榜一次拉回四档、只补正在看的那一档,切到还新鲜的另一档时要在「新鲜就返回」之前补。
        if let fn = stats.range(of: "func refreshChart(kind: ChartKind, period: Period) {"),
           let avatars = stats.range(of: "resolveAvatars(names: entries.prefix(ChartVisibleRows.initial).map(\\.name))",
                                     range: fn.upperBound..<stats.endIndex),
           let freshGate = stats.range(of: "guard fresh(key) == false else { return }", range: fn.upperBound..<stats.endIndex) {
            expectEqual(avatars.lowerBound < freshGate.lowerBound, true,
                        "Last.fm 榜单: 切到还新鲜的歌手榜也补头像(在新鲜判断之前)")
        } else {
            expectEqual(false, true, "Last.fm 榜单: 找不到 refreshChart / 补头像 / 新鲜判断")
        }
        expectEqual(stats.contains("!avatarRequested.contains($0)"), true,
                    "Last.fm 榜单: 同一次运行里问过的歌手名不再起引擎查头像")
        // 显示更多:榜单露出 50 条(合并榜和直连同一个数);歌曲榜、专辑榜先取 ChartMerge.poolLimit 条合并,
        // 再取前 fetchLimit 条。头像一个进程最多查 10 个名字(看门狗按 10 个定的)。
        expectEqual(stats.contains("\"-limit\", String(ChartVisibleRows.fetchLimit)")
                    && stats.contains("let limit = kind == .artists ? ChartVisibleRows.fetchLimit : ChartMerge.poolLimit")
                    && stats.contains("\"limit\": String(limit)")
                    && stats.contains("ChartMerge.chart(current: pool.current, previous: pool.previous, limit: ChartVisibleRows.fetchLimit, key: key)"), true,
                    "Last.fm 榜单: 合并榜与直连都露出 fetchLimit 条,歌曲榜、专辑榜先取 poolLimit 条合并")
        expectEqual(stats.contains("let key: ChartMerge.KeyMemo = pool.kind == .albums ? .albums() : .songs()"), true,
                    "Last.fm 榜单: 专辑榜按同一张专辑、歌曲榜按同一首歌合并")
        // 歌曲榜跟「第 N 次听」用同一套别名表合并:本机别名表一变就按原始行重新合并。
        if case let fnBody = sourceBody("private func commitLocalAliases(", in: stats), !fnBody.isEmpty {
            expectEqual(fnBody.contains("remergeCharts()"), true,
                        "Last.fm 榜单: 本机别名表变了重新合并歌曲榜、专辑榜")
        } else {
            expectEqual(false, true, "Last.fm 榜单: 找不到 commitLocalAliases")
        }
        expectEqual(stats.contains("let merged = batch.mergingSameSong()"), true, "Last.fm 榜单: 歌手展开行按同一首歌合并")
        expectEqual(code("LastfmStatsSection.swift").contains("L10n.t(\"%@ 首歌\")")
                    || code("LastfmStatsSection.swift").contains("L10n.t(\"%@ 张专辑\")"), false,
                    "Last.fm 榜单: 歌曲榜、专辑榜合并之后卡底不写 Last.fm 的原始条目数")
        // 引擎给榜单右键菜单预取各平台页面(platformpages.go),要在 App 打开榜单之前就跑,「取几条、哪几档」两边
        // 各写一份,在这里对账。
        let platformPages = (try? String(contentsOf: appDir.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse-engine/platformpages.go"), encoding: .utf8)) ?? ""
        expectEqual(platformPages.contains("platformPagesChartLimit = \(ChartVisibleRows.fetchLimit)\n"), true,
                    "Last.fm 榜单: 引擎预取平台页面取的条数跟 App 榜单一样(ChartVisibleRows.fetchLimit)")
        expectEqual(platformPages.contains("platformPagesPeriods = []string{\"7day\", \"1month\", \"12month\", \"overall\"}")
                    && code("Settings/ListeningChartModels.swift").contains("case week = \"7day\", month = \"1month\", year = \"12month\", overall = \"overall\""), true,
                    "Last.fm 榜单: 引擎预取的时段跟 App 榜单的四档一样")
        // 合并后才进前 50 的行、并进来的其它写法,由 App 写进预取清单交给引擎(PlatformPagesWanted)。
        expectEqual(platformPages.contains("platformPagesWantedFileName = \"\(PlatformPagesWanted.fileName)\"\n")
                    && platformPages.contains("platformPagesWantedSchema = \(PlatformPagesWanted.currentSchema)\n"), true,
                    "Last.fm 榜单: 引擎读的预取清单文件名、版本跟 App 写的一样")
        if case let fnBody = sourceBody("private func scheduleSnapshotSave() {", in: stats), !fnBody.isEmpty {
            expectEqual(fnBody.contains("writePlatformPagesWanted()"), true,
                        "Last.fm 榜单: 榜单变了跟快照一起把合并后的行写给引擎预取")
        } else {
            expectEqual(false, true, "Last.fm 榜单: 找不到 scheduleSnapshotSave")
        }
        expectEqual(platformPages.contains("return readPlatformPagesWanted(configFilePath(platformPagesWantedFileName))"), true,
                    "Last.fm 榜单: 引擎每轮读 App 写的预取清单")
        // 网页推送:引擎把推送结果写进状态文件(relaystatus.go),设置页据此报红 / 橙;中继相关的请求先直连、不通再走系统代理。
        func relayEngineSource(_ name: String) -> String {
            (try? String(contentsOf: appDir.deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("lyrimuse-engine/" + name), encoding: .utf8)) ?? ""
        }
        let relayGo = relayEngineSource("relay.go"), artworkRelayGo = relayEngineSource("artworkrelay.go")
        expectEqual(!relayGo.isEmpty && !artworkRelayGo.isEmpty
                    && !relayGo.contains("http.DefaultClient") && !artworkRelayGo.contains("http.DefaultClient"), true,
                    "网页推送: 推送、封面托管、补「上次播放」都走先直连后代理的 client")
        expectEqual(relayEngineSource("main.go").contains("clientName+\"-relay-status.json\"")
                    && RelayPushStatus.fileName == "lyrimuse-relay-status.json"
                    && relayEngineSource("relaystatus.go").contains("const relayStatusSchema = \(RelayPushStatus.currentSchema)\n"), true,
                    "网页推送: 引擎写的状态文件名、版本跟 App 读的一样")
        // ListenBrainz 令牌被拒:引擎写状态文件(lbstatus.go),账号徽标报红、App 弹一次通知。
        expectEqual(relayEngineSource("main.go").contains("clientName+\"-lb-status.json\"")
                    && ListenBrainzSubmitStatus.fileName == "lyrimuse-lb-status.json"
                    && relayEngineSource("lbstatus.go").contains("const lbStatusSchema = \(ListenBrainzSubmitStatus.currentSchema)\n"), true,
                    "ListenBrainz 令牌状态: 引擎写的状态文件名、版本跟 App 读的一样")
        // 媒体信息通道:Perl 不在单独归因;坏了且勾了读不到的播放器时弹一次通知,点了去「播放器」页。
        expectEqual(code("AppDelegate.swift").contains("MediaChannelNotifier.shared.start()")
                    && code("Settings/UnknownPlayerNotifier.swift").contains("if category == MediaChannelNotifier.categoryID {")
                    && code("SettingsView.swift").contains("MediaControlClient.channelFallbackCandidates(selected: [.auto]).map(\\.displayName)"), true,
                    "媒体通道: 启动订阅通知、点通知去播放器页、设置页按替代名单列名字")
        // 播放器自己的开关让它不报 Now Playing:启动订阅提示信号,点通知把那个播放器叫到前台,文案只给有开关的那几个。
        let switchNotifier = code("Settings/ReportingSwitchNotifier.swift")
        expectEqual(code("AppDelegate.swift").contains("ReportingSwitchNotifier.shared.start()")
                    && code("Settings/UnknownPlayerNotifier.swift").contains("if category == ReportingSwitchNotifier.categoryID {")
                    && switchNotifier.contains("forName: PlayerReportingDiagnostics.reportingSwitchHintNotification")
                    && switchNotifier.contains("PlayerReportingDiagnostics.shouldHintReportingSwitch(bundleID: bundleID, version: version, hinted: hinted)"),
                    true, "播放器开关提示: 启动订阅、点通知分流、按版本去重")
        let openPlayer = sourceBody("static func openPlayer(bundleID: String) {", in: switchNotifier)
        expectEqual([sourceHas(openPlayer, "configuration.activates = true"),
                     sourceHas(openPlayer, "NSWorkspace.shared.openApplication(at: url, configuration: configuration)"),
                     sourceCount(openPlayer, "activate("), sourceCount(openPlayer, "applicationURL(forBundleID:")] as [AnyHashable],
                    [true, true, 0, 0], "播放器开关提示: 在不在跑都经 openApplication 唤起,只认传进来的那个版本")
        for id in PlayerReportingDiagnostics.reportingSwitchCauses.keys {
            let literal = id == QQIPadNowPlaying.bundleID ? "case QQIPadNowPlaying.bundleID:"
                : id == NetEaseIPadNowPlaying.bundleID ? "case NetEaseIPadNowPlaying.bundleID:" : "case \"\(id)\":"
            expectEqual(switchNotifier.contains(literal), true, "播放器开关提示: \(id) 有文案")
        }
        // 诊断导出带上本机播放器的版本号(按播放器实测的时间轴常数失准时,对得上是哪次更新)。
        expectEqual(sourceHas(code("Settings/DiagnosticsExporter.swift"), "lines.append(\"== Players ==\")\n        lines.append(contentsOf: installedPlayerVersionLines())"), true,
                    "诊断导出: 有「Players」一段,列本机播放器的版本号")
        let labsPage = code("Settings/LabsPage.swift")
        let accountTab = code("AccountLinkingTab.swift")
        let statusCall = "mirrorInfo: mirrorStatus.info, relayVerdict: relayStatus.verdict, lbInfo: lbStatus.info,"
        expectEqual(accountTab.components(separatedBy: statusCall).count - 1 == 2 && labsPage.components(separatedBy: statusCall).count - 1 == 2
                    && accountTab.contains("if config.isListenBrainzConfigured, lbInfo != nil { return .error(L10n.t(\"Token 已失效\")) }")
                    && code("AppDelegate.swift").contains("ListenBrainzAuthNotifier.shared.start()")
                    && code("Settings/UnknownPlayerNotifier.swift").contains("if category == ListenBrainzAuthNotifier.categoryID {"), true,
                    "ListenBrainz 令牌状态: 四处账号徽标都传引擎报的状态,被拒时报红;启动时订阅通知,点通知去 ListenBrainz 页")
        expectEqual(accountTab.contains(statusCall)
                    && accountTab.contains("guard let problem = relayPushProblem(relayVerdict) else { return .active() }")
                    && accountTab.contains("return problem.isError ? .error(problem.text) : .warning(problem.text)")
                    && accountTab.contains("return relayPushProblem(relayStatus.verdict)")
                    && accountTab.contains("if let note = relayPushNote {"), true,
                    "网页推送: 侧边栏徽标和「网页推送」页都看引擎报的推送结果")
        let notifyCall = "notifyLatest: notifyLog.latestByChannel)"
        expectEqual(accountTab.components(separatedBy: notifyCall).count - 1 == 2 && labsPage.components(separatedBy: notifyCall).count - 1 == 2
                    && accountTab.contains("let failing = config.activeNotificationChannels.filter { notifyLatest[$0.id]?.ok == false }"), true,
                    "推送提醒: 四处账号徽标都看引擎的推送记录,启用着的渠道上次没推成时报橙")
        expectEqual(sourceHas(code("Settings/ConfigStore.swift"),
                              "if saved.contains(where: { $0.enabled && $0.isComplete }) { return nil }\n"
                              + "        if saved.contains(where: { $0.enabled }) { return L10n.t(\"推送渠道信息不完整\") }\n"
                              + "        return L10n.t(\"推送渠道均已停用\")"), true,
                    "推送提醒: 有启用着的渠道但都没填齐时报「信息不完整」,一个都没启用才报「均已停用」")
        // 推送记录、测试请求的文件名跟引擎 setNotifyPaths 逐字一致。
        let notifyTestGo = relayEngineSource("notifytest.go")
        expectEqual(notifyTestGo.contains("clientName + \"-notify-log.json\"") && NotificationDeliveryLog.fileName == "lyrimuse-notify-log.json"
                    && notifyTestGo.contains("clientName + \"-notify-test-request.json\"") && NotificationTest.requestFileName == "lyrimuse-notify-test-request.json"
                    && notifyTestGo.contains("clientName + \"-notify-test-result.json\"") && NotificationTest.resultFileName == "lyrimuse-notify-test-result.json",
                    true, "推送提醒: 推送记录、测试请求 / 结果的文件名两边一致")
        expectEqual(accountTab.contains("case .misconfigured(let problem): return (relayPushProblemText(problem), true)")
                    && accountTab.contains("case .unreachable(let problem): return (relayPushProblemText(problem), false)"), true,
                    "网页推送: 配置错报红、一直连不上报橙")
        let pollerGo = relayEngineSource("poller.go")
        expectEqual(pollerGo.contains("startDirWatch(ctx, filepath.Dir(appState.path), appWrites)") && pollerGo.contains("case <-appWrites:")
                    && pollerGo.contains("case <-watchStopped:"), true,
                    "网页推送: 引擎盯着播放状态所在的目录,App 一写就跑一轮;盯不住了退回每秒看一次")
        if case let fnBody = sourceBody("func writePlatformPagesWanted() {", in: stats), !fnBody.isEmpty {
            let body = fnBody
            expectEqual(body.contains("for e in source(.albums, period) ?? [] { albums += e.spellings.map")
                        && body.contains("for e in source(.tracks, period) ?? [] { tracks += e.spellings.map"), true,
                        "Last.fm 榜单: 预取清单带上并进来的其它写法")
        } else {
            expectEqual(false, true, "Last.fm 榜单: 找不到 writePlatformPagesWanted")
        }
        // 只有歌手榜在引擎子命令失败时走不合并的原始行;专辑榜、歌曲榜都进 ChartPool 合并
        if case let fnBody = sourceBody("private func fetchChartDirect(", in: stats), !fnBody.isEmpty {
            let body = fnBody
            expectEqual(sourceHas(body, "        if kind == .artists {\n            var entries: [ChartEntry] = []")
                        && body.contains("let pool = ChartPool(kind: kind,"), true,
                        "Last.fm 榜单: 只有歌手榜兜底时走原始行,专辑榜、歌曲榜都合并")
        } else {
            expectEqual(false, true, "Last.fm 榜单: 找不到 fetchChartDirect")
        }
        expectEqual(stats.contains("k.hasPrefix(ChartKind.tracks.rawValue + \"|\") || k.hasPrefix(ChartKind.albums.rawValue + \"|\")")
                    && stats.contains("if merged, snap.mergedChartVersion != Self.mergedChartVersion { continue }"), true,
                    "Last.fm 榜单: 歌曲榜、专辑榜的合并口径版本不对时不带回新鲜戳(打开就按新口径重取)")
        // 逐行查链接那一段在两个服务共用的 ChartAppLinksResolver 里(12 章决策 130)。
        expectEqual(code("Settings/ChartAppLinksResolver.swift").components(
                        separatedBy: "links = ChartAppLinks.merged(artist: row.artist, name: row.name, variants: row.variants)").count - 1, 2,
                    "Last.fm 榜单: 专辑行、歌曲行的右键链接都按字段拼几种写法查到的(ChartAppLinks.merged)")
        // 取数一开始就盖新鲜戳:正在取的榜单存快照时不带戳,标「正在取」要跟盖戳同步(不能等后台任务开跑)
        expectEqual(stats.contains("fetchedAt: fetchedAt.filter { Self.persistedFetchedAtKeys.contains($0.key) && !chartLoadingKeys.contains($0.key) }"),
                    true, "Last.fm 榜单: 存快照时正在取的榜单不带新鲜戳(旧内容不会借着新戳被当成刚取的)")
        if let fn = stats.range(of: "func refreshChart(kind: ChartKind, period: Period) {"),
           let insert = stats.range(of: "        chartLoadingKeys.insert(key)\n        chartFailedKeys.remove(key)\n        Task {",
                                    range: fn.upperBound..<stats.endIndex),
           let stamp = stats.range(of: "fetchedAt[key] = Date()", range: fn.upperBound..<stats.endIndex) {
            expectEqual(stamp.lowerBound < insert.lowerBound, true, "Last.fm 榜单: 直连取数在开后台任务之前就标成正在取")
        } else {
            expectEqual(false, true, "Last.fm 榜单: 找不到 refreshChart 里的盖戳 / 标正在取")
        }
        // 封面、右键链接、预取清单都靠 spellings 拿到并进来的写法
        expectEqual(code("Settings/ListeningChartModels.swift").contains("[(detail, name)] + (variants ?? []).map { ($0.artist, $0.name) }")
                    && stats.contains("let image = spellings.lazy.compactMap { pool.images[ChartPool.imageKey(artist: $0.0, name: $0.1)] }.first"),
                    true, "Last.fm 榜单: 并成一行的其它写法参与查封面(专辑封面显示的写法没有就用它们的)")
        // 「听得最多」的环比:歌手榜的上一期由引擎算(topartistscli.go 的 topArtistsPeriodSpan,要合并同一歌手的不同写法),
        // 专辑 / 歌曲榜由 App 算(ChartComparison.span),窗口长度两边各写一份,在这里对账。
        let topArtistsCLI = (try? String(contentsOf: appDir.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse-engine/topartistscli.go"), encoding: .utf8)) ?? ""
        let spanTable = topArtistsCLI.range(of: "var topArtistsPeriodSpan = map\\[string\\]time\\.Duration\\{[^}]*\\}",
                                            options: .regularExpression).map { String(topArtistsCLI[$0]) } ?? ""
        for period in ["7day", "1month", "12month"] {
            let days = Int((ChartComparison.span(forPeriod: period) ?? 0) / 86_400)
            expectEqual(spanTable.range(of: "\"\(period)\":\\s+\(days) \\* 24 \\* time\\.Hour,",
                                        options: .regularExpression) != nil, true,
                        "Last.fm 榜单: 环比的上一期窗口 \(period) 两边都是 \(days) 天")
        }
        expectEqual(ChartComparison.span(forPeriod: "overall") == nil && !spanTable.isEmpty && !spanTable.contains("overall"),
                    true, "Last.fm 榜单: 全部时间没有上一期,两边都不算")
        expectEqual(stats.contains("stride(from: 0, to: missing.count, by: 10)")
                    && stats.contains("let map = await Self.lookupAvatars(batch, enginePath: enginePath)"), true,
                    "Last.fm 榜单: 头像按 10 个名字一批、几批依次交给引擎")
        expectEqual(stats.contains("resolveTrackCovers(visible, cred: cred, priority: .background)"), true,
                    "Last.fm 榜单: 显示更多补封面走后台档")
        // 榜单封面:Last.fm 没图时退到本机缓存;缓存变了、统计区在屏上时跟着重算,统计区露出来那一刻补算。
        expectEqual(stats.contains("if chartAppLinksOnScreen { refreshChartLocalCovers() }")
                    && sourceHas(stats, "refreshLocalCovers()\n            refreshChartLocalCovers()"), true,
                    "Last.fm 榜单封面: 本机缓存变了也重算榜单的本机封面(统计区在屏上时;露出来那一刻补算)")
        expectEqual(code("Settings/ListeningStatsHub.swift").contains("trackCovers[\"\\(e.detail)|\\(e.name)\"] ?? chartLocalCover(kind: kind, entry: e)"), true,
                    "Last.fm 榜单封面: 缩略图在 Last.fm 之后退到本机封面")
        let catalog = (try? String(contentsOfFile: appDir.deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local/MusicCatalogSearch.swift").path, encoding: .utf8)) ?? ""
        expectEqual(catalog.components(separatedBy: "for store in storefronts(primary: storefront) {").count - 1 == 1
                    && sourceHas(sourceBody("public static func resolveArtwork(", in: catalog), "var pending = storefronts(primary: storefront)")
                    && sourceHas(sourceBody("public static func resolveArtwork(", in: catalog),
                                 "if case .noMatch = result, let retry = storefrontAfterNoMatch(store, asked: asked) {\n                pending = [retry]"), true,
                    "Apple 目录搜索: 封面兜底和跳转两个入口都按店面依次问;封面挑不出时再问一次美区")
        expectEqual(stats.contains("chartLimit: ChartVisibleRows.fetchLimit,")
                    && stats.contains("snap.chartLimit != ChartVisibleRows.fetchLimit { continue }"), true,
                    "Last.fm 榜单: 快照记下条数,条数口径变了不带回新鲜戳(打开就按新条数重取)")
        let section = code("LastfmStatsSection.swift")
        // 歌手展开行:预取只取第 1 页,点开才取全部(先吐第 1 页再吐最终结果);"--" 之后是歌手名。
        expectEqual(stats.contains("+ (full ? [\"-progress\"] : [\"-max-pages\", \"1\"]) + [\"--\"] + names"), true,
                    "Last.fm 歌手展开: 预取只取第 1 页、点开取全部,名字在 -- 之后")
        expectEqual(stats.contains("let startNow = artistTracksQueue.submit(")
                    && stats.contains("let next = svc.artistTracksQueue.finish()"), true,
                    "Last.fm 歌手展开: 同一时间只跑一个 artist-tracks 进程,排队规则走 Core")
        expectEqual(section.contains("stats.loadArtistTracks(period: period, full: false, force: false)")
                    && section.contains("stats.loadArtistTracks(period: period, full: true, force: false)"), true,
                    "Last.fm 歌手展开: 看榜时预取第 1 页,点开一行才取全部")
        expectEqual(section.contains("chartList(Array(entries.prefix(chartVisibleRows))"), true,
                    "Last.fm 榜单: 只画露出的那几行")
        expectEqual(section.contains("period: \"np:lastfmChartPeriod\", rows: \"np:lastfmChartRows\")")
                    && section.contains("_chartRowsRaw = AppStorage(wrappedValue: ChartVisibleRows.initial, keys.rows)")
                    && section.contains("ChartVisibleRows.clamped(chartRowsRaw)"), true,
                    "Last.fm 榜单: 标题旁 Top N 的档位记住,读回时按档位收口")
        // 今天 / 近 7 天:feed 派生的「今天」只收精确值;日桶靠页面主刷新和过零点补增量,增量至少重扫 14 天。
        expectEqual(stats.contains("mergeOverview(total: feed.total, today: today.count, week: nil)"), false,
                    "Last.fm 今天: 不精确的下界不拿去盖界面上的数字")
        if let fn = stats.range(of: "func ensureFirstSyncBootstrap() {"),
           let done = stats.range(of: "bootstrapState = .done", range: fn.upperBound..<stats.endIndex),
           let ret = stats.range(of: "return\n", range: done.upperBound..<stats.endIndex) {
            expectEqual(stats[done.upperBound..<ret.lowerBound].contains("syncHistoryIfNeeded()"), true,
                        "Last.fm 日桶: 老账号的页面主刷新也补增量")
        } else {
            expectEqual(false, true, "Last.fm 日桶: 找不到 ensureFirstSyncBootstrap 的 .done 分支")
        }
        expectEqual(stats.contains("private static let dailyRescanDays: TimeInterval = 14"), true,
                    "Last.fm 日桶: 增量至少重扫 14 天(Last.fm 收补交的上限)")
        expectEqual(stats.contains("syncStartedAt - Self.dailyRescanDays * 86400"), true,
                    "Last.fm 日桶: 增量起点取水位那天和 14 天前里更早的")
        let icloud = code("Settings/ICloudConfigStore.swift")
        expectEqual(icloud.contains("ConfigExportMetadata.read(data)"), true, "设置判定走 Core: 配置包自报信息的读取")
        expectEqual(portability.contains("ConfigExportMetadata.exportedAtString("), true, "设置判定走 Core: 导出时间跟读取同一个格式")
        let fonts = code("Settings/CustomFontStore.swift")
        expectEqual(fonts.contains("CustomFontFile.isSupported(url)"), true, "设置判定走 Core: 导入字体的格式判断")
        expectEqual(fonts.contains("CTFontManagerCreateFontDescriptorsFromURL"), false, "设置判定走 Core: 族名读取不在 App 里另写一份")
        expectEqual(code("UI/FontFamilyPicker.swift").contains("CustomFontFile.importSummary("), true, "设置判定走 Core: 导入字体的失败提示")
    }

    // ---- 歌词排字语言:量宽度与画字同一口径(见 LyricTypesetting 头注)----
    //
    // 标了 `ja` 之后同一行的宽度会变,按宽度断句「放得下」靠量宽度 —— 量宽度的入口少标一处,就跟画出来的对不上。
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ rel: String) -> String {
            (try? String(contentsOfFile: sources.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
        }
        let renderer = src("lyrimuse/MenuBar/MenuBarMarqueeRenderer.swift")
        expectEqual(renderer.contains("let attrs = wordAttributes([.font: font], for: text, translation: translation, lineRightToLeft: lineRightToLeft)")
                    && renderer.contains("let attributes = drawingAttributes([.font: lineFont, .foregroundColor: color], for: text, translation: translation)")
                    && renderer.contains("var attributes = LyricTypesetting.attributes(base, for: text, translation: translation)"),
                    true, "排字语言(契约): 菜单栏量宽度与画字都标语言")
        expectEqual(sourceHas(renderer, "if rightToLeft || LyricTextDirection.startsRightToLeft(text) {")
                        && sourceHas(renderer, "style.baseWritingDirection = rightToLeft ? .rightToLeft : .leftToRight"),
                    true, "整行段落方向(契约): 菜单栏长图按整句的方向排,从左往右、以阿拉伯文开头的也定")
        expectEqual(src("lyrimuse/UI/OverlayNaturalWidth.swift").contains("LyricTypesetting.language(for: text, translation: translation)"),
                    true, "排字语言(契约): 悬浮歌词 / 灵动岛量宽度标语言")
        expectEqual(src("lyrimuse/UI/OverlayScrollingLyricRow.swift").contains("let attrs = MenuBarMarqueeRenderer.wordAttributes(mainAttrs, for: w.text, translation: spec.translation,"),
                    true, "排字语言(契约): 图层行逐词画字标语言")
        let source = sourceBody("private func reloadCurrentLyrics()", in: src("LyrimuseCore/Local/LocalPlaybackSource.swift"))
        let setAt = source.range(of: "LyricTypesetting.setJapaneseSong(japaneseSong)")?.lowerBound
        let loadAt = source.range(of: "syncEngine.load(")?.lowerBound
        expectEqual(setAt != nil && loadAt != nil && setAt! < loadAt!, true,
                    "排字语言(契约): 加载引擎之前设好日文歌标记(加载时就按宽度断句、量宽度)")
    }

    // 枚举造的开关 Binding(`item.binding` / `item.binding(for:)`,手搓的 `Binding(get:set:)`)只在造它的那段代码重跑时
    // 才拿到新值:所在视图要自己观察 `AppSettings`;包着它的闭包要引用这个视图的存储属性,不引用 `self` 的闭包 SwiftUI
    // 判等相等、不往里重算,开关画陈旧值(14 章决策 29)。先存进变量、带类型名、后面再接修饰的写法一样查;只读当前值
    // (`.binding.wrappedValue`)的不算。
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        let files = ((FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? [])
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.path < $1.path }
        let hitPattern = #/\.binding(?:\(for:[^)]*\)(?!\.wrappedValue)|(?![A-Za-z0-9_(.])|\.(?!wrappedValue)(?=[A-Za-z]))/#
        let commentPattern = #/(^|\s)\/\/.*$/#.anchorsMatchLineEndings()
        let structPattern = #/(?:^|\n)[ \t]*(?:@MainActor[ \t\n]+)?(?:(?:private|fileprivate|public|internal)[ \t]+)?struct[ \t]+\w+[^{\n]*\{/#
        let memberPattern = #/^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:private|fileprivate|public|internal)(?:\(set\))?\s+)*(?:let|var)\s+(\w+)/#
        let controlPattern = #/(?:^|[\s;{}])(?:if|else|switch|case|for|guard|while|default)\b[^{};]*$/#
        func matchingClose(_ chars: [Character], _ open: Int) -> Int {
            var depth = 0
            for i in open..<chars.count {
                if chars[i] == "{" { depth += 1 } else if chars[i] == "}" { depth -= 1; if depth == 0 { return i } }
            }
            return chars.count
        }
        var checked = 0
        var stale: [String] = []
        for file in files {
            guard let raw = try? String(contentsOf: file, encoding: .utf8), sourceBytes(raw, contain: ".binding") else { continue }
            let code = raw.replacing(commentPattern) { $0.output.1 }
            let chars = Array(code)
            let structOpens = code.matches(of: structPattern).map { code.distance(from: code.startIndex, to: $0.range.upperBound) - 1 }
            for hit in code.matches(of: hitPattern) {
                let at = code.distance(from: code.startIndex, to: hit.range.lowerBound)
                let line = code[..<hit.range.lowerBound].filter { $0 == "\n" }.count + 1
                let label = "\(file.lastPathComponent):\(line)"
                checked += 1
                guard let open = structOpens.last(where: { $0 < at && matchingClose(chars, $0) > at }) else {
                    stale.append("\(label) 不在 View 结构体里"); continue
                }
                let close = matchingClose(chars, open)
                // 结构体顶层(深度 1)那几行:存储属性与观察声明。
                var topLevel: [String] = []
                var depth = 0, lineStart = open + 1
                for i in (open + 1)..<close {
                    if chars[i] == "\n" {
                        if depth == 0 { topLevel.append(String(chars[lineStart..<i])) }
                        lineStart = i + 1
                    } else if chars[i] == "{" { depth += 1 } else if chars[i] == "}" { depth -= 1 }
                }
                let members = topLevel.compactMap { $0.firstMatch(of: memberPattern).map { String($0.output.1) } }
                    .filter { $0 != "body" }
                let observes = topLevel.contains { line in
                    line.contains("AppSettings")
                        && (line.contains("@ObservedObject") || line.contains("@StateObject") || line.contains("@EnvironmentObject"))
                }
                // 命中处外面套着的花括号:stack[0] 是结构体本身,stack[1] 是成员(body / 计算属性 / 方法),往里是闭包和 if 块。
                var stack: [Int] = []
                for i in open..<at {
                    if chars[i] == "{" { stack.append(i) } else if chars[i] == "}" { _ = stack.popLast() }
                }
                let closures = stack.dropFirst(2).filter { brace in
                    let before = String(chars[max(open, brace - 120)..<brace])
                    return before.firstMatch(of: controlPattern) == nil
                }
                var capturesSelf = true
                if let inner = closures.last {
                    let body = String(chars[inner..<matchingClose(chars, inner)])
                    capturesSelf = members.contains { name in
                        body.firstMatch(of: try! Regex("(?:^|[^A-Za-z0-9_.])\\$?\(name)(?![A-Za-z0-9_])")) != nil
                    }
                }
                if !observes { stale.append("\(label) 所在视图不观察 AppSettings") }
                if !capturesSelf { stale.append("\(label) 包着它的闭包不引用视图的存储属性") }
            }
        }
        expectEqual(checked >= 8, true, "枚举开关 Binding: 至少扫到 8 处用法(实际 \(checked)),少了说明扫描规则失效")
        expectEqual(stale, [], "枚举开关 Binding: 所在视图自己观察 AppSettings,包着它的闭包引用视图的存储属性(或拆成每格自己观察的小块)")
    }
}

/// 灵动岛卡片视图那一组文件(主视图 `NotchLyricsView.swift` 和按类型拆出去的几份,都在 `lyrimuse/UI/` 下)。源码契约查
/// 「整张卡片里有没有某种写法」时用 `notchCardSource` 拼起来读,不钉某段代码落在哪个文件里。
let notchCardViewFiles = ["NotchLyricsView.swift", "NotchLyricsView+TopRow.swift", "NotchLyricsView+LyricRow.swift",
                          "NotchLyricsView+Expanded.swift", "NotchPlayback.swift", "NotchModuleDisplay.swift", "NotchChromeSource.swift",
                          "NotchQuickActions.swift", "NotchButtons.swift", "NotchScrubber.swift", "NotchCardModifiers.swift"]

/// `read` 按文件名(`notchCardViewFiles` 里的一项)读一份源码。
func notchCardSource(_ read: (String) -> String) -> String {
    notchCardViewFiles.map(read).joined(separator: "\n")
}

/// 同上,读不到主视图那份时返回 nil(给 `if let` 式的读法用)。
func notchCardSourceIfReadable(_ read: (String) -> String?) -> String? {
    guard read(notchCardViewFiles[0]) != nil else { return nil }
    return notchCardViewFiles.compactMap(read).joined(separator: "\n")
}

/// 灵动岛设置页编辑台那一组文件(编辑台 `NotchEditorStage.swift`、预览替身、工具栏浮层与「全部设置」抽屉共用的设置行)。
/// 用法同 `notchCardSource`。
let notchStageViewFiles = ["NotchEditorStage.swift", "NotchPreviewChrome.swift", "NotchSettingsRows.swift", "NotchPresetSettingsRows.swift"]

func notchStageSource(_ read: (String) -> String) -> String {
    notchStageViewFiles.map(read).joined(separator: "\n")
}

func notchStageSourceIfReadable(_ read: (String) -> String?) -> String? {
    guard read(notchStageViewFiles[0]) != nil else { return nil }
    return notchStageViewFiles.compactMap(read).joined(separator: "\n")
}

/// 源文件(或切出来的一行)里有没有这段文字,按 UTF-8 字节找。拿来先筛掉不相干的文件、逐行找字面量:
/// `String.contains` 逐字符比,debug 构建下慢几十倍;按字节找得到的一定包含按字符找得到的,筛的时候不会漏。
/// 片段是 ASCII 时两种找法结果一样(源码里 ASCII 字符后面不跟组合附加符)。
func sourceBytes<S: StringProtocol>(_ text: S, contain needle: String) -> Bool {
    var pattern = needle
    return pattern.withUTF8 { p in
        func search(_ h: UnsafeBufferPointer<UInt8>) -> Bool {
            p.isEmpty || (h.count >= p.count && memmem(h.baseAddress, h.count, p.baseAddress, p.count) != nil)
        }
        if let hit = text.utf8.withContiguousStorageIfAvailable(search) { return hit }
        var hay = String(text)
        return hay.withUTF8(search)
    }
}
