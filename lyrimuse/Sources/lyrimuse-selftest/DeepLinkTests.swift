import Foundation
import LyrimuseCore

private typealias C = NotchQuickEdit.Cell
private typealias Debug = LyrimuseDeepLink.DebugCommand
private typealias S = SettingsDeepLink

/// `lyrimuse://` 路由表(Core `LyrimuseDeepLink`):对外说过的老链接照旧认、认不出的不落进 Last.fm 授权回调、
/// 设置二级分段的取值跟 App 里各 Section 枚举对得上。见 docs/proposals/deep-links.md、14 章「深链」。
func runDeepLinkTests() {
    let scheme = "lyrimuse"
    func link(_ string: String) -> LyrimuseDeepLink? {
        URL(string: string).flatMap { LyrimuseDeepLink(url: $0, scheme: scheme) }
    }

    // ---- 老链接全兼容(CHANGELOG / 支持回复里可能给过) ----
    do {
        expectEqual(link("lyrimuse://settings/lyrics"), .settings(path: "/lyrics", checkForUpdates: false), "深链: settings/<分类>")
        expectEqual(link("lyrimuse://settings/software-update?check=1"), .settings(path: "/software-update", checkForUpdates: true),
                    "深链: 软件更新页带 check=1")
        expectEqual(link("lyrimuse://settings/software-update?check=0"), .settings(path: "/software-update", checkForUpdates: false),
                    "深链: check=0 不检查")
        expectEqual(link("lyrimuse://settings/software-update?check=false"), .settings(path: "/software-update", checkForUpdates: false),
                    "深链: check 跟 on 同一套写法,false 不检查")
        expectEqual(link("lyrimuse://lyrics-manager"), .lyricsManager, "深链: 歌词管理")
        expectEqual(link("lyrimuse://lyrics-manager/song-versions"), .lyricsManagerSongVersions(key: nil, showEvidence: false),
                    "深链: 歌词管理的同曲条目面板")
        expectEqual(link("lyrimuse://lyrics-manager/song-versions?key=a%20%26%20b%7Cx%7C"), .lyricsManagerSongVersions(key: "a & b|x|", showEvidence: false),
                    "深链: 同曲条目面板带写法键,值不转小写")
        expectEqual(link("lyrimuse://lyrics-manager/song-versions?key="), .lyricsManagerSongVersions(key: nil, showEvidence: false),
                    "深链: 空的 key 当没带")
        expectEqual(link("lyrimuse://lyrics-manager/song-versions?key=a%7Cb%7C&evidence=1"), .lyricsManagerSongVersions(key: "a|b|", showEvidence: true),
                    "深链: 同曲条目面板带 evidence=1 展开匹配依据")
        expectEqual(link("lyrimuse://lyrics-manager/song-versions?evidence=0"), .lyricsManagerSongVersions(key: nil, showEvidence: false),
                    "深链: evidence=0 不展开")
        expectEqual(link("lyrimuse://lyrics-manager/song-versions?key=a%7Cb%7C&compare=a%7Cb%7Cc"),
                    .lyricsManagerSongVersions(key: "a|b|", showEvidence: false, compare: "a|b|c"), "深链: 同曲条目面板带 compare 选中那一条的对照")
        expectEqual(link("lyrimuse://lyrics-manager/song-versions?compare="), .lyricsManagerSongVersions(key: nil, showEvidence: false),
                    "深链: 空的 compare 当没带")
        expectEqual(link("lyrimuse://lyrics-search"), .lyricsSearch, "深链: 搜索歌词小窗")
        expectEqual(link("lyrimuse://lyrics-share"), .lyricsShare, "深链: 分享歌词窗口")
        expectEqual(link("lyrimuse://whats-new"), .whatsNew, "深链: 本次更新卡片")
        expectEqual(link("lyrimuse://lyrics-window/search"), .lyricsWindowSearch, "深链: 歌词窗口搜索面板")
        expectEqual(link("lyrimuse://menubar-panel"), .menuBarPanel(quick: nil), "深链: 菜单栏面板")
        expectEqual(link("lyrimuse://menubar-panel?quick=Lyrics-Manager"), .menuBarPanel(quick: "lyrics-manager"),
                    "深链: 面板 quick 取值转小写")
        expectEqual(link("lyrimuse://menubar-menu"), .menuBarMenu, "深链: 菜单栏右键菜单")
        expectEqual(link("lyrimuse://lastfm-auth-callback?token=abc"), .lastfmAuthCallback, "深链: Last.fm 回跳带 token")
        expectEqual(link("LYRIMUSE://Lyrics-Manager/"), .lyricsManager, "深链: scheme / host 大小写、结尾斜杠不敏感")
    }

    // ---- 新增的打开类 ----
    do {
        expectEqual(link("lyrimuse://lyrics-window"), .lyricsWindow, "深链: 单独打开歌词窗口")
        expectEqual(link("lyrimuse://onboarding"), .onboarding, "深链: 欢迎引导")
    }

    // ---- 认不出的返回 nil(App 闪一句,不落进授权回调) ----
    do {
        for bad in ["lyrimuse://", "lyrimuse://nope", "lyrimuse://lyrics-window/nope", "lyrimuse://lyrics-manager/x",
                    "lyrimuse-dev://lyrics-manager", "https://lyrics-manager"] {
            expectEqual(link(bad) == nil, true, "深链: 认不出 \(bad)")
        }
        expectEqual(URL(string: "lyrimuse-dev://lyrics-manager").flatMap { LyrimuseDeepLink(url: $0, scheme: "lyrimuse-dev") },
                    .lyricsManager, "深链: 按传入的 scheme 认")
    }

    // ---- 动作(= 全局快捷键那一套) ----
    do {
        expectEqual(link("lyrimuse://action/toggle-overlay"), .action(.toggleOverlay, on: nil, stepSeconds: nil), "动作: 不带参数 = 翻转")
        expectEqual(link("lyrimuse://action/toggle-notch?on=1"), .action(.toggleNotchOverlayHotkey, on: true, stepSeconds: nil),
                    "动作: on=1 指定目标状态")
        expectEqual(link("lyrimuse://action/toggle-translation?on=OFF"), .action(.toggleTranslationHotkey, on: false, stepSeconds: nil),
                    "动作: on 认 off / 大小写不敏感")
        expectEqual(link("lyrimuse://action/toggle-touchbar?on=1"), .action(.toggleTouchBarLyricsHotkey, on: nil, stepSeconds: nil),
                    "动作: 触控栏没有目标状态,on 当没带")
        expectEqual(link("lyrimuse://action/play-pause?on=1"), .action(.playPauseHotkey, on: nil, stepSeconds: nil),
                    "动作: 非开关类带 on 当没带")
        expectEqual(link("lyrimuse://action/lyrics-advance?step=0.25"), .action(.lyricsAdvanceHotkey, on: nil, stepSeconds: 0.25),
                    "动作: 提前带步长")
        expectEqual(link("lyrimuse://action/lyrics-delay?step=50"), .action(.lyricsDelayHotkey, on: nil, stepSeconds: nil),
                    "动作: 步长超上限当没带")
        expectEqual(link("lyrimuse://action/lyrics-delay?step=-1"), .action(.lyricsDelayHotkey, on: nil, stepSeconds: nil),
                    "动作: 负步长当没带")
        expectEqual(link("lyrimuse://action/next-track?step=1"), .action(.nextTrackHotkey, on: nil, stepSeconds: nil),
                    "动作: 非微调类带 step 当没带")
        // 对播放器发控制的动作带 expect(14 章决策 312):只有 controlsPlayer 的几个和 play-mode 收,别的带了当没带;对上才发。
        expectEqual(LyrimuseAction.allCases.filter(\.controlsPlayer),
                    [.playPauseHotkey, .nextTrackHotkey, .previousTrackHotkey, .toggleFavoriteHotkey, .seekBackwardHotkey,
                     .seekForwardHotkey, .replayLineHotkey, .previousLineHotkey, .nextLineHotkey],
                    "动作 expect: 发控制的是播放 / 暂停、下一首、上一首、喜欢、快退快进、按句跳")
        expectEqual([link("lyrimuse://action/seek-backward"), link("lyrimuse://action/seek-forward?expect=vlc"),
                     link("lyrimuse://action/replay-line"), link("lyrimuse://action/previous-line?expect=spotify"),
                     link("lyrimuse://action/next-line?on=1&step=2")],
                    [.action(.seekBackwardHotkey, on: nil, stepSeconds: nil),
                     .action(.seekForwardHotkey, on: nil, stepSeconds: nil, expect: "vlc"),
                     .action(.replayLineHotkey, on: nil, stepSeconds: nil),
                     .action(.previousLineHotkey, on: nil, stepSeconds: nil, expect: "spotify"),
                     .action(.nextLineHotkey, on: nil, stepSeconds: nil)],
                    "动作: 快退快进、按句跳,收 expect,不收 on / step")
        expectEqual([link("lyrimuse://action/next-track?expect=vlc"), link("lyrimuse://action/play-pause?expect="),
                     link("lyrimuse://action/toggle-favorite?on=1&expect=apple_music"),
                     link("lyrimuse://action/open-player?expect=vlc"), link("lyrimuse://action/toggle-overlay?on=0&expect=vlc")],
                    [.action(.nextTrackHotkey, on: nil, stepSeconds: nil, expect: "vlc"), .action(.playPauseHotkey, on: nil, stepSeconds: nil),
                     .action(.toggleFavoriteHotkey, on: true, stepSeconds: nil, expect: "apple_music"),
                     .action(.openPlayerHotkey, on: nil, stepSeconds: nil), .action(.toggleOverlay, on: false, stepSeconds: nil)],
                    "动作 expect: 发控制的收,空值当没带;只动 Lyrimuse 自己的带了当没带")
        expectEqual([link("lyrimuse://action/play-mode?mode=shuffle&expect=vlc"), link("lyrimuse://action/play-mode?mode=list&expect=")],
                    [.setPlayMode(.shuffle, expect: "vlc"), .setPlayMode(.list)], "播放模式: 带 expect,空值当没带")
        var playerReads = 0
        func current(_ id: String?) -> String? { playerReads += 1; return id }
        let refusals = [link("lyrimuse://action/next-track?expect=vlc")?.playerControlRefusal(currentPlayerID: current("apple_music")),
                        link("lyrimuse://action/play-mode?mode=list&expect=vlc")?.playerControlRefusal(currentPlayerID: current(nil)),
                        link("lyrimuse://action/previous-track?expect=vlc")?.playerControlRefusal(currentPlayerID: current("vlc")),
                        link("lyrimuse://action/play-mode?mode=list&expect=vlc")?.playerControlRefusal(currentPlayerID: current("vlc"))]
        expectEqual(refusals, ["action next-track refused: the current player is apple_music, expect=vlc",
                               "action play-mode refused: the current player is none, expect=vlc", nil, nil],
                    "动作 expect: 对不上(含当前不是内置播放器)拒绝并给出日志那一行,对上放行")
        playerReads = 0
        let passed = [link("lyrimuse://action/next-track"), link("lyrimuse://action/play-pause?expect="),
                      link("lyrimuse://action/play-mode?mode=shuffle"), link("lyrimuse://action/open-settings?expect=vlc"),
                      link("lyrimuse://debug/volume?percent=50&expect=vlc"), link("lyrimuse://lyrics-window")]
            .map { $0?.playerControlRefusal(currentPlayerID: current("apple_music")) }
        expectEqual(passed.allSatisfy { $0 == nil } && playerReads == 0, true,
                    "动作 expect: 没带、不是发控制的 action、调试深链都放行,也不读当前播放器")
        let expectRouter = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/DeepLinkRouter.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(sourceBody("static func handle(_ url: URL) {", in: expectRouter),
                              "if let refusal = link.playerControlRefusal(currentPlayerID: PlaybackCoordinator.shared.currentPlayerID) {\nlogger.notice(\"\\(refusal, privacy: .public)\")\nreturn\n}"),
                    true, "动作 expect: 分派前先核当前播放器,对不上记一行、整条不做")
        expectEqual(link("lyrimuse://action/nope") == nil && link("lyrimuse://action") == nil
                    && link("lyrimuse://action/toggle-overlay/x") == nil, true, "动作: 认不出的名字返回 nil")
        expectEqual(Set(LyrimuseAction.allCases.map(\.linkName)).count, LyrimuseAction.allCases.count, "动作: 链接名不重复")
        expectEqual(LyrimuseAction.allCases.allSatisfy { LyrimuseAction(linkName: $0.linkName) == $0 }, true, "动作: 链接名往返")

        // rawValue 必须就是快捷键名:对不上的话快捷键注册到一个用户从没录过的名字上,按了没反应。
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let hotkeys = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/Settings/GlobalHotkeys.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(hotkeys, contain: "static let allLyrimuseNames: [Self] = LyrimuseAction.allCases.map { Self($0) }")
                    && sourceHas(hotkeys, "init(_ action: LyrimuseAction) {\n        self.init(action.rawValue)"), true,
                    "动作: 快捷键名单和名字从 LyrimuseAction 派生")
        expectEqual(hotkeys.contains("= Self(\""), false, "动作: App 里不再逐个声明快捷键名(名单只有 LyrimuseAction 一份)")
        // 快捷键页的格子、撞键提示、设置搜索都按 LyrimuseAction 的排布和名字来:漏摆一格就是录不了,名字重了撞键提示分不清。
        let laidOut = LyrimuseAction.shortcutLayout.flatMap(\.actions)
        expectEqual(laidOut.count == LyrimuseAction.allCases.count && Set(laidOut) == Set(LyrimuseAction.allCases), true,
                    "快捷键页: 每个动作正好摆一格")
        expectEqual(LyrimuseAction.shortcutLayout.map(\.group), LyrimuseAction.ShortcutGroup.allCases, "快捷键页: 四张卡各一次、顺序同枚举")
        expectEqual(Set(LyrimuseAction.allCases.map(\.titleKey)).count, LyrimuseAction.allCases.count, "快捷键页: 名字不重复")
        expectEqual(LyrimuseAction.allCases.filter { $0.iconName.isEmpty || $0.searchKeywords.isEmpty }, [],
                    "快捷键页: 每个动作都有图标和搜索关键词")
        expectEqual(LyrimuseAction.allCases.filter { action in
                        !SettingsSearchCatalog.entries.contains { $0.titleKey == action.titleKey && $0.destination == .tab("shortcuts") }
                    }, [], "快捷键页: 每个动作在设置搜索里都有一条,落在「快捷键」页")
        expectEqual(link("lyrimuse://action/toggle-all-lyrics?on=0"), .action(.toggleAllLyricsHotkey, on: false, stepSeconds: nil),
                    "动作: 隐藏 / 恢复全部歌词带目标状态")
        expectEqual(link("lyrimuse://action/toggle-favorite?on=1"), .action(.toggleFavoriteHotkey, on: true, stepSeconds: nil),
                    "动作: 喜欢带目标状态")
        expectEqual(sourceHas(hotkeys, "KeyboardShortcuts.onKeyUp(for: KeyboardShortcuts.Name(action.rawValue)) {\n                LyrimuseActionRunner.perform(action)")
                    && hotkeys.components(separatedBy: "KeyboardShortcuts.onKeyUp(for:").count - 1 == 1, true,
                    "动作: 快捷键只经 LyrimuseActionRunner 执行,跟深链同一份逻辑")
        expectEqual(link("lyrimuse://action/overlay-font-larger") == .action(.overlayFontLargerHotkey, on: nil, stepSeconds: nil)
                    && link("lyrimuse://action/overlay-font-smaller") == .action(.overlayFontSmallerHotkey, on: nil, stepSeconds: nil),
                    true, "动作: 悬浮歌词字号放大 / 缩小")
        let runner = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/Settings/LyrimuseActionRunner.swift"), encoding: .utf8)) ?? ""
        let gearMenu = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/OverlayQuickSettingsMenu.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(runner, contain: "AppSettings.steppedOverlayFontSize(from: settings.fontSize, direction: larger ? 1 : -1)")
                    && sourceBytes(gearMenu, contain: "AppSettings.steppedOverlayFontSize(from: settings.fontSize, direction: direction)"),
                    true, "动作: 字号快捷键跟 ⚙ 菜单「字号」同一个步长和范围")
        // 跳进度的五个动作只走一个入口:先查自动化权限,再经 LocalPlaybackSource 的 acceptsSeek 那道闸;灵动岛的按钮走同一条。
        let seekEntry = sourceBody("private static func performSeek(_ seek: @escaping @MainActor () -> LyricLineSeek.Outcome) {", in: runner)
        expectEqual(sourceHas(seekEntry, "guard await MusicAutomationPermission.checkForCurrentPlayerSafely(askIfNeeded: true) else {\n NSSound.beep()\n return\n }")
                    && runner.components(separatedBy: "PlaybackCoordinator.shared.seek").count - 1 == 2
                    && !runner.contains("PlaybackCoordinator.shared.seek(toMs"), true,
                    "动作: 快退快进、按句跳先查自动化权限,不自己发跳转")
        let playbackSource = (try? String(contentsOf: root.appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift"), encoding: .utf8)) ?? ""
        for signature in ["public func seekStep(forward: Bool, now: Date = Date()) -> LyricLineSeek.Outcome {",
                          "public func seekLyricLine(_ command: LyricLineSeek.Command, surface: LineBreakSurface?, revealsNextEarly: Bool,\n                              now: Date = Date()) -> LyricLineSeek.Outcome {"] {
            let body = sourceBody(signature, in: playbackSource)
            expectEqual(sourceHas(body, "guard let origin = hotkeySeekOrigin(now: now) else { return .notPlaying }\n guard acceptsSeek else { return isCurrentTrackAdBreak ? .adBreak : .unsupported }")
                        && body.contains("return seek(toMs:") , true, "动作: 跳进度前先核在不在放、播放器收不收跳转,发出走 seek(toMs:)")
        }
        let notchActions = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/NotchLyricsView+Expanded.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(notchActions, contain: "LyrimuseActionRunner.perform(action == .seekForward ? .seekForwardHotkey : .seekBackwardHotkey)")
                    && sourceBytes(notchActions, contain: "LyrimuseActionRunner.perform(.copyLyricHotkey)"), true,
                    "动作: 灵动岛的快退快进、拷贝当前歌词跟快捷键同一份逻辑")
    }

    // ---- action/ 下不对应快捷键的几个,x-callback 回传 ----
    do {
        expectEqual(link("lyrimuse://action/copy-lyric"), .action(.copyLyricHotkey, on: nil, stepSeconds: nil),
                    "拷贝歌词: 默认只拷原文,跟快捷键同一个动作")
        expectEqual(link("lyrimuse://action/copy-lyric?translation=0"), .action(.copyLyricHotkey, on: nil, stepSeconds: nil),
                    "拷贝歌词: translation=0 同不带")
        expectEqual(link("lyrimuse://action/copy-lyric?translation=1"), .copyLyricWithTranslation, "拷贝歌词: 连译文")
        expectEqual(link("lyrimuse://action/open-player"), .action(.openPlayerHotkey, on: nil, stepSeconds: nil),
                    "回到播放器: 链接写法不变,并进了快捷键动作")
        expectEqual(link("lyrimuse://action/surfaces?overlay=0&menubar=1"), .setSurfaces(overlay: false, notch: nil, menuBar: true),
                    "展示面: 只动带了的那几个")
        expectEqual(link("lyrimuse://action/surfaces") == nil && link("lyrimuse://action/surfaces?overlay=maybe") == nil, true,
                    "展示面: 一个都没带(或认不出)时整条认不出")
        expectEqual(link("lyrimuse://action/lyrics-offset?ms=-300"), .setLyricsOffset(ms: -300), "时间轴绝对值")
        expectEqual(link("lyrimuse://action/lyrics-offset?ms=10000"), .setLyricsOffset(ms: 10_000), "时间轴绝对值: 上限本身认")
        expectEqual(link("lyrimuse://action/lyrics-offset?ms=10001") == nil && link("lyrimuse://action/lyrics-offset") == nil
                    && link("lyrimuse://action/lyrics-offset?ms=0.5") == nil, true, "时间轴绝对值: 超界、没带、不是整数都认不出")
        expectEqual(Set(LyrimuseDeepLink.extraActionNames).isDisjoint(with: LyrimuseAction.allCases.map(\.linkName)), true,
                    "action/ 下的额外名字跟快捷键动作不重名")

        // x-callback:网页 / 文件 / 脚本的回传地址解析时就不收;别的 scheme 回传前看本机由谁来开,浏览器开的不回。
        let local = URL(string: "shortcuts://x-callback-url/ic-success?id=abc")!
        expectEqual(link("lyrimuse://x-callback-url/now-playing?x-success=\(local.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"),
                    .nowPlayingCallback(success: local), "回传: 本机 App 的地址收")
        for bad in ["https://evil.example/steal", "HTTP://x", "file:///tmp/x", "javascript:alert(1)", "data:text/html,x",
                    "lyrimuse://x-callback-url/now-playing"] {
            let encoded = bad.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
            expectEqual(link("lyrimuse://x-callback-url/now-playing?x-success=\(encoded)"), .nowPlayingCallback(success: nil),
                        "回传: 解析时不收 \(bad)")
        }
        let shortcutsApp = URL(fileURLWithPath: "/System/Applications/Shortcuts.app")
        let safari = URL(fileURLWithPath: "/Applications/Safari.app")
        let browsers: Set<URL> = [safari, URL(fileURLWithPath: "/Applications/Google Chrome.app")]
        expectEqual(LyrimuseDeepLink.isCallbackTarget(local, handler: shortcutsApp, browsers: browsers), true,
                    "回传: 本机非浏览器 App 开的地址回传(不用登记名单)")
        expectEqual(LyrimuseDeepLink.isCallbackTarget(URL(string: "x-safari-https://evil.example")!, handler: safari,
                                                      browsers: browsers), false,
                    "回传: 浏览器自己的 scheme 不回(会被转成网页打开)")
        expectEqual(LyrimuseDeepLink.isCallbackTarget(URL(string: "someapp://forward?u=x")!, handler: nil, browsers: browsers),
                    false, "回传: 本机没有 App 开得了的不回")
        expectEqual(LyrimuseDeepLink.isCallbackTarget(URL(string: "https://evil.example")!, handler: shortcutsApp,
                                                      browsers: []), false, "回传: 网页地址就算有人开也不回")
        let reply = LyrimuseDeepLink.callbackURL(local, title: "爱爱爱", artist: "方大同", album: "", lyric: "I watched Godfather",
                                                 player: "Apple Music", playing: true)
        let items = reply.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        expectEqual(items.first { $0.name == "id" }?.value, "abc", "回传: 保留 x-success 自带的参数")
        expectEqual(items.first { $0.name == "title" }?.value, "爱爱爱", "回传: 歌名")
        expectEqual(items.first { $0.name == "playing" }?.value, "1", "回传: 在不在放")
        expectEqual(items.first { $0.name == "lyric" }?.value, "I watched Godfather", "回传: 当前这句")
    }

    // ---- 本机验证用的 debug/ 与 background=1 ----
    do {
        expectEqual(link("lyrimuse://debug/state"), .debug(.state), "debug: 状态快照")
        expectEqual([link("lyrimuse://debug/translation-llm?preset=deepseek"), link("lyrimuse://debug/translation-llm?key="),
                     link("lyrimuse://debug/translation-llm?preset=nope"), link("lyrimuse://debug/translation-llm"),
                     link("lyrimuse://debug/translation-llm?preset=openai&endpoint=https://x.example/v1")],
                    [.debug(.translationLLM(.init(endpoint: "https://api.deepseek.com/v1"))), .debug(.translationLLM(.init(key: ""))), nil, nil, nil],
                    "debug: 大模型那一级换预设 / 清当前主机的密钥;未知预设、什么都没带、预设和地址同时带都不收")
        expectEqual([link("lyrimuse://debug/screen-geometry"), link("lyrimuse://DEBUG/Screen-Geometry"), link("lyrimuse://debug/screen-geometry/x")],
                    [.debug(.screenGeometry), .debug(.screenGeometry), nil], "debug: 屏幕几何诊断,大小写不敏感,多出来的段不认")
        expectEqual(link("lyrimuse://debug/telemetry-preview"), .debug(.telemetryPreview()), "debug: 遥测心跳预览")
        expectEqual([link("lyrimuse://debug/telemetry-preview?today=1"), link("lyrimuse://debug/telemetry-preview?today=0"),
                     link("lyrimuse://debug/telemetry-preview?today=maybe")],
                    [.debug(.telemetryPreview(today: true)), .debug(.telemetryPreview()), nil], "debug: 遥测心跳预览可带上今天的活动,认不出的不认")
        expectEqual([link("lyrimuse://debug/telemetry-first-day"), link("lyrimuse://debug/telemetry-first-day?begin=1"),
                     link("lyrimuse://debug/telemetry-first-day?off=1")],
                    [.debug(.telemetryFirstDay(rehearsal: nil)), .debug(.telemetryFirstDay(rehearsal: true)),
                     .debug(.telemetryFirstDay(rehearsal: false))], "debug: 装机当天小结预览、开 / 去演练记账")
        expectEqual([link("lyrimuse://debug/window-time"), link("lyrimuse://debug/window-time?hidden=1"),
                     link("lyrimuse://debug/window-time?hidden=0"), link("lyrimuse://debug/window-time?hidden=maybe")],
                    [.debug(.windowTime(countHidden: nil)), .debug(.windowTime(countHidden: true)), .debug(.windowTime(countHidden: false)), nil],
                    "debug: 当场结算窗口可见时长,可让隐身窗口也计时,认不出的不认")
        expectEqual(link("lyrimuse://debug/crash"), .debug(.crash), "debug: 故意崩一次")
        expectEqual(link("lyrimuse://debug/app-move"), .debug(.appMove(source: nil, destination: nil, answer: nil)), "debug: 移到应用程序文件夹那一问")
        expectEqual(link("lyrimuse://debug/app-move?source=/Volumes/Lyrimuse/Lyrimuse.app&dest=/tmp/a%20b&answer=move"),
                    .debug(.appMove(source: "/Volumes/Lyrimuse/Lyrimuse.app", destination: "/tmp/a b", answer: true)), "debug: app-move 带来源、目标、直接移动")
        expectEqual(link("lyrimuse://debug/app-move?answer=decline"), .debug(.appMove(source: nil, destination: nil, answer: false)), "debug: app-move 直接选不了")
        expectEqual(link("lyrimuse://debug/app-move?answer=maybe"), nil, "debug: app-move 认不出的 answer 整条不认")
        expectEqual(link("lyrimuse://debug/diagnostics"), .debug(.diagnostics), "debug: 不弹面板导出诊断包")
        expectEqual(link("lyrimuse://debug/playcount-family?artist=%E5%91%A8%E6%9D%B0%E5%80%AB&title=%E5%A6%B3%E8%81%BD%E5%BE%97%E5%88%B0"),
                    .debug(.playCountFamily(artist: "周杰倫", title: "妳聽得到", counts: false)), "debug: 「第 N 次听」写法族,默认不联网")
        expectEqual(link("lyrimuse://debug/playcount-family?artist=Tank&title=Love%20(Live)&counts=1"),
                    .debug(.playCountFamily(artist: "Tank", title: "Love (Live)", counts: true)), "debug: playcount-family 带 counts=1 问各写法次数,歌名原样")
        expectEqual([link("lyrimuse://debug/playcount-family?artist=Tank"), link("lyrimuse://debug/playcount-family?title=x&artist=")],
                    [nil, nil], "debug: playcount-family 缺歌手或歌名整条不认")
        expectEqual(link("lyrimuse://debug/drag-region?window=Lyrics-Window"), .debug(.dragRegion(window: "lyrics-window")),
                    "debug: 拖窗区")
        expectEqual(link("lyrimuse://debug/drag-region"), nil, "debug: 拖窗区不带窗口名认不出")
        expectEqual(link("lyrimuse://debug/snapshot?window=Lyrics-Manager"), .debug(.snapshot(window: "lyrics-manager")),
                    "debug: 窗口快照,名字转小写")
        expectEqual(link("lyrimuse://debug/snapshot") == nil && link("lyrimuse://debug/nope") == nil, true,
                    "debug: 快照没给窗口名、认不出的命令返回 nil")
        expectEqual(link("lyrimuse://debug/checkpoint"), .debug(.checkpoint), "debug: 记下")
        expectEqual(link("lyrimuse://debug/restore"), .debug(.restore), "debug: 恢复")
        expectEqual(link("lyrimuse://debug/config-save"), .debug(.saveConfig), "debug: 账号配置原样保存一次")
        expectEqual(link("lyrimuse://debug/release-closed-windows"), .debug(.releaseClosedWindows), "debug: 当作锁屏,拆掉关着的窗口内容")
        expectEqual([link("lyrimuse://debug/menubar-occupancy?on=1"), link("lyrimuse://debug/menubar-occupancy?on=0"),
                     link("lyrimuse://debug/menubar-occupancy"), link("lyrimuse://debug/menubar-occupancy?on=1&front=self"),
                     link("lyrimuse://debug/menubar-occupancy?on=1&front=cmux"), link("lyrimuse://debug/menubar-occupancy?on=0&front=self")],
                    [.debug(.menuBarOccupancy(on: true)), .debug(.menuBarOccupancy(on: false)), nil,
                     .debug(.menuBarOccupancy(on: true, frontIsSelf: true)), nil, nil],
                    "debug: 菜单栏两侧占用当作有人要读、撤掉、当作前台是自己;没带 on、front 写别的不认")
        expectEqual(link("lyrimuse://debug/panel-layout"), .debug(.panelLayout(json: nil)), "debug: 面板布局不带 json 恢复默认")
        expectEqual(link("lyrimuse://debug/panel-pin?on=1"), .debug(.panelPin(on: true)), "debug: 面板不自动收起")
        expectEqual(link("lyrimuse://debug/panel-pin") == nil, true, "debug: 面板钉住没给 on 不认")
        expectEqual([link("lyrimuse://debug/panel-look?unavailable=1&appearance=Dark"), link("lyrimuse://debug/panel-look?appearance=auto"),
                     link("lyrimuse://debug/panel-look?unavailable=0")],
                    [.debug(.panelLook(unavailable: true, appearance: "dark")), .debug(.panelLook(unavailable: nil, appearance: "auto")),
                     .debug(.panelLook(unavailable: false, appearance: nil))], "debug: 面板画法(用不了 / 外观)")
        expectEqual([link("lyrimuse://debug/panel-look"), link("lyrimuse://debug/panel-look?appearance=sepia"),
                     link("lyrimuse://debug/panel-look?unavailable=maybe")].map { $0 == nil }, [true, true, true],
                    "debug: 面板画法一项都没带、外观认不出、unavailable 写坏都不认")
        expectEqual([link("lyrimuse://debug/star-prompt?state=due"), link("lyrimuse://debug/star-prompt?state=with-update"),
                     link("lyrimuse://debug/star-prompt?state=auto")],
                    [.debug(.starPrompt(.due)), .debug(.starPrompt(.withUpdate)), .debug(.starPrompt(nil))], "debug: 面板「点个 star」当作该出 / 交还")
        expectEqual([link("lyrimuse://debug/star-prompt"), link("lyrimuse://debug/star-prompt?state=maybe")].map { $0 == nil }, [true, true],
                    "debug: 面板「点个 star」没给 state、认不出都不认")
        expectEqual(["paused", "running", "finished", "auto"].map { link("lyrimuse://debug/fill-sweep?state=\($0)") },
                    [.debug(.fillSweep(.paused)), .debug(.fillSweep(.running)), .debug(.fillSweep(.finished)), .debug(.fillSweep(nil))],
                    "debug: 自动匹配的进度当作在这一步 / 交还")
        expectEqual([link("lyrimuse://debug/fill-sweep"), link("lyrimuse://debug/fill-sweep?state=stuck")].map { $0 == nil }, [true, true],
                    "debug: 自动匹配的进度没给 state、认不出都不认")
        expectEqual(link("lyrimuse://debug/hold-opens?on=1"), .debug(.holdOpens(on: true)), "debug: 外部链接只记下不打开")
        expectEqual(link("lyrimuse://debug/hold-opens") == nil, true, "debug: 外部链接只记下没给 on 不认")
        expectEqual(link("lyrimuse://debug/panel-drag?from=205,436&to=350.5,436"),
                    .debug(.panelDrag(from: CGPoint(x: 205, y: 436), to: CGPoint(x: 350.5, y: 436))), "debug: 面板里拖一下")
        expectEqual(link("lyrimuse://debug/panel-drag?from=1,2&to=3,4&via=5,6;7,8"),
                    .debug(.panelDrag(from: CGPoint(x: 1, y: 2), to: CGPoint(x: 3, y: 4), via: [CGPoint(x: 5, y: 6), CGPoint(x: 7, y: 8)])),
                    "debug: 按住先经过几个点再到终点")
        expectEqual(link("lyrimuse://debug/panel-drag?from=1,2&to=3,4&via=5,6;7"), nil, "debug: 途经点写错整条不认")
        expectEqual(link("lyrimuse://debug/panel-drag?from=1,2&to=3,4&in=gallery"),
                    .debug(.panelDrag(from: CGPoint(x: 1, y: 2), to: CGPoint(x: 3, y: 4), inGallery: true)), "debug: 按在「可添加」面板上拖")
        expectEqual(link("lyrimuse://debug/panel-click?at=60,208.5"), .debug(.panelClick(at: CGPoint(x: 60, y: 208.5))),
                    "debug: 面板里点一下")
        expectEqual(link("lyrimuse://debug/panel-click?at=1,2&in=gallery"), .debug(.panelClick(at: CGPoint(x: 1, y: 2), inGallery: true)),
                    "debug: 在「可添加」面板上点一下")
        expectEqual(link("lyrimuse://debug/panel-scroll?at=60,208&dy=1"),
                    .debug(.panelScroll(at: CGPoint(x: 60, y: 208), dy: 1)), "debug: 面板里滚轮往上一格")
        expectEqual(link("lyrimuse://debug/panel-scroll?at=60,208&dy=-4.5&kind=trackpad&steps=12"),
                    .debug(.panelScroll(at: CGPoint(x: 60, y: 208), dy: -4.5, trackpad: true, steps: 12)), "debug: 面板里触控板往下滑")
        expectEqual(link("lyrimuse://debug/panel-scroll?at=1,2&dy=1&kind=wheel&steps=3"),
                    .debug(.panelScroll(at: CGPoint(x: 1, y: 2), dy: 1, steps: 3)), "debug: kind=wheel 同不带")
        expectEqual(["lyrimuse://debug/panel-scroll?dy=1", "lyrimuse://debug/panel-scroll?at=1,2", "lyrimuse://debug/panel-scroll?at=1,2&dy=0",
                     "lyrimuse://debug/panel-scroll?at=1,2&dy=abc", "lyrimuse://debug/panel-scroll?at=1,2&dy=201",
                     "lyrimuse://debug/panel-scroll?at=1,2&dy=1&kind=pinch", "lyrimuse://debug/panel-scroll?at=1,2&dy=1&steps=0",
                     "lyrimuse://debug/panel-scroll?at=1,2&dy=1&steps=61", "lyrimuse://debug/panel-scroll?at=1,2&dy=1&steps=x"]
                        .allSatisfy { link($0) == nil }, true,
                    "debug: 面板滚动缺位置或位移、位移为 0 或超上限、kind 不认得、步数越界都不认")
        expectEqual(link("lyrimuse://debug/panel-click") == nil && link("lyrimuse://debug/panel-click?at=1") == nil, true,
                    "debug: 点的位置缺了或写错不认")
        expectEqual(link("lyrimuse://debug/window-click?window=lyrics-window&at=210,640.5"),
                    .debug(.windowClick(window: "lyrics-window", at: CGPoint(x: 210, y: 640.5))), "debug: 在某扇窗里点一下")
        expectEqual(["lyrimuse://debug/window-click?at=1,2", "lyrimuse://debug/window-click?window=&at=1,2",
                     "lyrimuse://debug/window-click?window=lyrics-window", "lyrimuse://debug/window-click?window=lyrics-window&at=1"]
                        .allSatisfy { link($0) == nil }, true,
                    "debug: 窗口点按缺窗口名、缺位置或位置写错不认")
        expectEqual([link("lyrimuse://debug/window-key?window=lyrics-search&key=down"),
                     link("lyrimuse://debug/window-key?window=lyrics-search&key=r&cmd=1")],
                    [.debug(.windowKey(window: "lyrics-search", key: "down", command: false)),
                     .debug(.windowKey(window: "lyrics-search", key: "r", command: true))], "debug: 往某扇窗送一次按键,cmd=1 按住 ⌘")
        expectEqual(["lyrimuse://debug/window-key?key=down", "lyrimuse://debug/window-key?window=&key=down",
                     "lyrimuse://debug/window-key?window=lyrics-search", "lyrimuse://debug/window-key?window=lyrics-search&key=R",
                     "lyrimuse://debug/window-key?window=lyrics-search&key=pageup", "lyrimuse://debug/window-key?window=lyrics-search&key=ab"]
                        .allSatisfy { link($0) == nil }, true,
                    "debug: 窗口按键缺窗口名、缺键、键不认得(大写、没有的键名、两个字母)不认")
        expectEqual(link("lyrimuse://debug/panel-drag?from=1,2") == nil && link("lyrimuse://debug/panel-drag?from=1&to=3,4") == nil, true,
                    "debug: 面板拖动缺终点或坐标不全不认")
        expectEqual(link("lyrimuse://debug/panel-layout?json=%7B%22tiles%22%3A%5B%5D%7D"), .debug(.panelLayout(json: "{\"tiles\":[]}")),
                    "debug: 面板布局带 json")
        expectEqual(link("lyrimuse://debug/stall?ms=120"), .debug(.stall(ms: 120)), "debug: 主线程睡一段")
        expectEqual(link("lyrimuse://debug/stall") == nil && link("lyrimuse://debug/stall?ms=0") == nil
                    && link("lyrimuse://debug/stall?ms=2001") == nil, true, "debug: 睡多久没给、0、超上限都不认")
        expectEqual(link("lyrimuse://debug/knockout?leg=vox-script&on=0"), .debug(.knockout(leg: .voxScript, on: false)),
                    "debug: 关掉一条来源")
        expectEqual(link("lyrimuse://debug/knockout?leg=Stream-Events&on=1"), .debug(.knockout(leg: .streamEvents, on: true)),
                    "debug: 接回一条来源,名字大小写不敏感")
        expectEqual(link("lyrimuse://debug/knockout?leg=nope&on=0") == nil && link("lyrimuse://debug/knockout?leg=vox-script") == nil,
                    true, "debug: 认不出的来源、没带 on 都不认")
        expectEqual([link("lyrimuse://debug/scrobble-hold?minutes=45&id=pe-1&player=com.apple.Music"),
                     link("lyrimuse://debug/scrobble-hold?minutes=120&player=com.apple.Music"),
                     link("lyrimuse://debug/scrobble-hold?minutes=121&player=com.apple.Music"),
                     link("lyrimuse://debug/scrobble-hold?player=com.apple.Music")],
                    [.debug(.scrobbleHold(minutes: 45, id: "pe-1", player: "com.apple.Music")),
                     .debug(.scrobbleHold(minutes: 120, id: nil, player: "com.apple.Music")), nil,
                     .debug(.scrobbleHold(minutes: 30, id: nil, player: "com.apple.Music"))],
                    "debug: 带播放器的测试期开关封顶 120 分钟,不带分钟按默认 30")
        expectEqual([link("lyrimuse://debug/scrobble-hold?minutes=10&id=pe-1"), link("lyrimuse://debug/scrobble-hold?minutes=11"),
                     link("lyrimuse://debug/scrobble-hold")],
                    [.debug(.scrobbleHold(minutes: 10, id: "pe-1", player: nil)), nil,
                     .debug(.scrobbleHold(minutes: 10, id: nil, player: nil))],
                    "debug: 不带播放器的测试期开关封顶 10 分钟,超了不认,不带分钟按默认收到 10")
        expectEqual([link("lyrimuse://debug/scrobble-hold-parked"), link("lyrimuse://debug/scrobble-hold-parked?drop=com.apple.Music"),
                     link("lyrimuse://debug/scrobble-hold-parked?drop=")],
                    [.debug(.scrobbleHoldParked(drop: nil)), .debug(.scrobbleHoldParked(drop: "com.apple.Music")),
                     .debug(.scrobbleHoldParked(drop: nil))],
                    "debug: 停着的测试曲只写回执 / 放掉一个播放器的,drop 空串当没带")
        expectEqual([link("lyrimuse://debug/push-hold?minutes=60&id=b1"), link("lyrimuse://debug/push-hold"),
                     link("lyrimuse://debug/push-hold?off=1&id=b1"), link("lyrimuse://debug/push-hold?off=1"),
                     link("lyrimuse://debug/push-hold?minutes=121"), link("lyrimuse://debug/push-hold?minutes=0")],
                    [.debug(.pushHold(minutes: 60, id: "b1")), .debug(.pushHold(minutes: 30, id: nil)),
                     .debug(.pushHold(minutes: 0, id: "b1")), .debug(.pushHold(minutes: 0, id: nil)), nil, nil],
                    "debug: 推送暂停的分钟、默认、收掉、上限同测试期开关")
        expectEqual([link("lyrimuse://debug/accessibility-access?scope=partial&allowed=com.soda.music,com.amazon.music"),
                     link("lyrimuse://debug/accessibility-access?scope=Full&allowed=com.soda.music"),
                     link("lyrimuse://debug/accessibility-access?scope=none"), link("lyrimuse://debug/accessibility-access?off=1&scope=full"),
                     link("lyrimuse://debug/accessibility-access"), link("lyrimuse://debug/accessibility-access?scope=some")],
                    [.debug(.accessibilityAccess(.init(scope: .partial, allowed: ["com.amazon.music", "com.soda.music"]))),
                     .debug(.accessibilityAccess(.init(scope: .full))), .debug(.accessibilityAccess(.init(scope: .none))),
                     .debug(.accessibilityAccess(nil)), nil, nil],
                    "debug: 辅助功能放行范围,名单只在部分放行时要,off=1 撤掉,没带或认不出的范围不认")
        expectEqual([link("lyrimuse://debug/fullscreen-game?layer=26"), link("lyrimuse://debug/fullscreen-game?off=1"),
                     link("lyrimuse://debug/fullscreen-game?layer=26&off=1"), link("lyrimuse://debug/fullscreen-game?layer=2147483628"),
                     link("lyrimuse://debug/fullscreen-game"), link("lyrimuse://debug/fullscreen-game?layer=-1"),
                     link("lyrimuse://debug/fullscreen-game?layer=x"), link("lyrimuse://debug/fullscreen-game?layer=26&quiet=1"),
                     link("lyrimuse://debug/fullscreen-game?off=1&quiet=1"), link("lyrimuse://debug/fullscreen-game?layer=26&quiet=0")],
                    [.debug(.fullScreenGame(layer: 26, quiet: false)), .debug(.fullScreenGame(layer: nil, quiet: false)),
                     .debug(.fullScreenGame(layer: nil, quiet: false)), .debug(.fullScreenGame(layer: 2147483628, quiet: false)), nil, nil, nil,
                     .debug(.fullScreenGame(layer: 26, quiet: true)), .debug(.fullScreenGame(layer: nil, quiet: true)),
                     .debug(.fullScreenGame(layer: 26, quiet: false))],
                    "debug: 假无边框全屏窗口认层级和 off=1、quiet=1,没带层级、负数、不是数都不认")
        expectEqual([link("lyrimuse://debug/lyrics-mini?on=1"), link("lyrimuse://debug/lyrics-mini?on=0"),
                     link("lyrimuse://debug/lyrics-mini?on=1&invisible=1"), link("lyrimuse://debug/lyrics-mini"),
                     link("lyrimuse://debug/lyrics-mini?on=maybe")],
                    [.debug(.lyricsMiniPanel(on: true)), .debug(.lyricsMiniPanel(on: false)), .debug(.lyricsMiniPanel(on: true)), nil, nil],
                    "debug: 另开迷你面板认 on=1 / 0,带 invisible 照认,没带 on、认不出的值不认")
        expectEqual([link("lyrimuse://debug/position-hint"), link("lyrimuse://debug/position-hint?invisible=1"),
                     link("lyrimuse://debug/position-hint?off=1"), link("lyrimuse://debug/position-hint?off=0")],
                    [.debug(.positionHint(on: true)), .debug(.positionHint(on: true)),
                     .debug(.positionHint(on: false)), .debug(.positionHint(on: true))],
                    "debug: 菜单栏图标位置提示不带参数就弹,off=1 收起,带 invisible 照认")
        expectEqual([link("lyrimuse://debug/idle-preview?on=1"), link("lyrimuse://debug/idle-preview?on=0"),
                     link("lyrimuse://debug/idle-preview?on=1&w=860&h=600&appearance=dark&recent=list&artists=0&invisible=1"),
                     link("lyrimuse://debug/idle-preview"), link("lyrimuse://debug/idle-preview?on=1&w=200"),
                     link("lyrimuse://debug/idle-preview?on=1&appearance=dim"), link("lyrimuse://debug/idle-preview?on=1&recent=grid"),
                     link("lyrimuse://debug/idle-preview?on=1&artists=maybe")],
                    [.debug(.idlePreview(LyrimuseDeepLink.IdlePreview())), .debug(.idlePreview(nil)),
                     .debug(.idlePreview(LyrimuseDeepLink.IdlePreview(width: 860, height: 600, appearance: "dark", recent: "list", artists: false))),
                     nil, nil, nil, nil, nil],
                    "debug: 停播页预览认 on、尺寸、深浅色、右列样式、「你的常听」开关,越界和认不出的值不认")
        expectEqual([link("lyrimuse://debug/idle-preview?on=1&title=Sister&artist=%E6%96%B9%E5%A4%A7%E5%90%8C&album=X&played=1765958640"),
                     link("lyrimuse://debug/idle-preview?on=1&title=Only"),
                     link("lyrimuse://debug/idle-preview?on=1&artist=A"), link("lyrimuse://debug/idle-preview?on=1&title=T&played=-5"),
                     link("lyrimuse://debug/idle-preview?on=1&title=T&played=soon")],
                    [.debug(.idlePreview(LyrimuseDeepLink.IdlePreview(title: "Sister", artist: "方大同", album: "X", playedAt: 1_765_958_640))),
                     .debug(.idlePreview(LyrimuseDeepLink.IdlePreview(title: "Only"))), nil, nil, nil],
                    "debug: 停播页预览换唱片卡那首歌:认歌名、歌手、专辑、上次播放时刻;没歌名却带其余几项、时刻认不出的不认")
        expectEqual([link("lyrimuse://debug/fullscreen-hide?overlay=1&notch=0&mini=1"), link("lyrimuse://debug/fullscreen-hide?mini=0"),
                     link("lyrimuse://debug/fullscreen-hide"), link("lyrimuse://debug/fullscreen-hide?overlay=maybe")],
                    [.debug(.fullScreenHide(overlay: true, notch: false, mini: true)), .debug(.fullScreenHide(overlay: nil, notch: nil, mini: false)),
                     nil, nil],
                    "debug: 三处全屏时隐藏一起设或只设一处,一个都没带、取值认不出都不认")
        expectEqual([link("lyrimuse://debug/scrobble-hold?off=1&id=pe-1"), link("lyrimuse://debug/scrobble-hold?off=1&id=pe-1&player=com.apple.Music"),
                     link("lyrimuse://debug/scrobble-hold?off=1")],
                    [.debug(.scrobbleHold(minutes: 0, id: "pe-1", player: nil)),
                     .debug(.scrobbleHold(minutes: 0, id: "pe-1", player: "com.apple.Music")),
                     .debug(.scrobbleHold(minutes: 0, id: nil, player: nil))],
                    "debug: 收掉一条 / 带播放器那条 / 全部测试期开关")
        expectEqual(link("lyrimuse://debug/update-autoinstall?simulate=wake"), .debug(.updateAutoInstall(.simulate(.wake))),
                    "debug: 已下好的更新模拟刚唤醒")
        expectEqual(link("lyrimuse://debug/update-autoinstall?simulate=OFF"), .debug(.updateAutoInstall(.simulate(nil))),
                    "debug: 收掉模拟,大小写不敏感")
        expectEqual(link("lyrimuse://debug/update-autoinstall?pending-hours=25"), .debug(.updateAutoInstall(.pendingHours(25))),
                    "debug: 待装时刻往前拨 25 小时")
        expectEqual(link("lyrimuse://debug/update-autoinstall?install=1"), .debug(.updateAutoInstall(.install)), "debug: 立即更新")
        expectEqual([link("lyrimuse://debug/update-autoinstall?cancel=1"), link("lyrimuse://debug/update-autoinstall?cancel=0")],
                    [.debug(.updateAutoInstall(.cancel)), nil], "debug: 软件更新页的「取消」,cancel=0 不认")
        expectEqual([link("lyrimuse://debug/update-source?beta=1"), link("lyrimuse://debug/update-source?beta=0"),
                     link("lyrimuse://debug/update-source?stall=Mirror"), link("lyrimuse://debug/update-source?stall=both"),
                     link("lyrimuse://debug/update-source?stall=off"), link("lyrimuse://debug/update-source?pretend-background=1"),
                     link("lyrimuse://debug/update-source?pretend-background=0"), link("lyrimuse://debug/update-source?beta=maybe"),
                     link("lyrimuse://debug/update-source?stall=r2"), link("lyrimuse://debug/update-source?pretend-background=x")],
                    [.debug(.updateSource(.beta(true))), .debug(.updateSource(.beta(false))), .debug(.updateSource(.stall([.mirror]))),
                     .debug(.updateSource(.stall([.mirror, .github]))), .debug(.updateSource(.stall([]))),
                     .debug(.updateSource(.pretendBackground(true))), .debug(.updateSource(.pretendBackground(false))), nil, nil, nil],
                    "debug: 测试版开关 / appcast 一直连不上 / 当成旧版时放行后台检查,认不出的开关和源名不认")
        expectEqual([link("lyrimuse://debug/update-source?fail-list=1"), link("lyrimuse://debug/update-source?fail-list=0"),
                     link("lyrimuse://debug/update-source?fail-list=x")],
                    [.debug(.updateSource(.failList(true))), .debug(.updateSource(.failList(false))), nil],
                    "深链: update-source 查不到 Release 列表")
        expectEqual([link("lyrimuse://debug/update-source?decline-takeover=1"), link("lyrimuse://debug/update-source?decline-takeover=0"),
                     link("lyrimuse://debug/update-source?decline-takeover=x")],
                    [.debug(.updateSource(.declineTakeover(true))), .debug(.updateSource(.declineTakeover(false))), nil],
                    "debug: 后台下好时不接管安装,认不出的取值不认")
        expectEqual([link("lyrimuse://debug/update-autoinstall?fake-install=reply"), link("lyrimuse://debug/update-autoinstall?fake-install=Fail"),
                     link("lyrimuse://debug/update-autoinstall?fake-install=off"), link("lyrimuse://debug/update-autoinstall?fake-install=now")],
                    [.debug(.updateAutoInstall(.fakeInstall(.reply))), .debug(.updateAutoInstall(.fakeInstall(.fail))),
                     .debug(.updateAutoInstall(.fakeInstall(.off))), nil],
                    "debug: 假把手装一次的几种,大小写不敏感,认不出的不认")
        expectEqual([link("lyrimuse://debug/update-autoinstall?notify-available=1.0.0"),
                     link("lyrimuse://debug/update-autoinstall?notify-available=1.2.0-beta.1"),
                     link("lyrimuse://debug/update-autoinstall?notify-available="),
                     link("lyrimuse://debug/update-autoinstall?notify-available=1.0%20x"),
                     link("lyrimuse://debug/update-autoinstall?notify-available=" + String(repeating: "1", count: 41))],
                    [.debug(.updateAutoInstall(.notifyAvailable(version: "1.0.0"))),
                     .debug(.updateAutoInstall(.notifyAvailable(version: "1.2.0-beta.1"))), nil, nil, nil],
                    "debug: 发一条「有新版本」通知,版本只认字母数字点和连字符、不空、不超 40 个字符")
        expectEqual([link("lyrimuse://debug/update-notes?scroll=bottom"), link("lyrimuse://debug/update-notes?scroll=top"),
                     link("lyrimuse://debug/update-notes?scroll=middle"), link("lyrimuse://debug/update-notes")],
                    [.debug(.updateNotes(.scroll(toBottom: true))), .debug(.updateNotes(.scroll(toBottom: false))), nil, nil],
                    "debug: 发版说明滚到底 / 回到顶,别的值和不带参数都不认")
        expectEqual([link("lyrimuse://debug/update-notes?changelog=1"), link("lyrimuse://debug/update-notes?changelog=1&lang=en"),
                     link("lyrimuse://debug/update-notes?changelog=1&lang=%20")],
                    [.debug(.updateNotes(.changelog(language: nil))), .debug(.updateNotes(.changelog(language: "en"))),
                     .debug(.updateNotes(.changelog(language: nil)))],
                    "debug: 算「更新日志」地址,lang 可省,空白算没给")
        expectEqual([link("lyrimuse://debug/update-source?set=Mirror"), link("lyrimuse://debug/update-source?fail=github"),
                     link("lyrimuse://debug/update-source?fail=OFF"), link("lyrimuse://debug/update-source?region=cn"),
                     link("lyrimuse://debug/update-source?region=off"), link("lyrimuse://debug/update-source?fail=Both"),
                     link("lyrimuse://debug/update-source?fail-download=mirror"), link("lyrimuse://debug/update-source?fail-download=off"),
                     link("lyrimuse://debug/update-source?retry-after=60"), link("lyrimuse://debug/update-source?retry-after=OFF"),
                     link("lyrimuse://debug/update-source?pretend-older=1"), link("lyrimuse://debug/update-source?pretend-older=0")],
                    [.debug(.updateSource(.set(.mirror))), .debug(.updateSource(.fail([.github]))), .debug(.updateSource(.fail([]))),
                     .debug(.updateSource(.region("CN"))), .debug(.updateSource(.region(nil))), .debug(.updateSource(.fail([.mirror, .github]))),
                     .debug(.updateSource(.failDownload([.mirror]))), .debug(.updateSource(.failDownload([]))),
                     .debug(.updateSource(.retryAfter(60))), .debug(.updateSource(.retryAfter(nil))),
                     .debug(.updateSource(.pretendOlder(true))), .debug(.updateSource(.pretendOlder(false)))],
                    "debug: 更新源改一档 / 让某个源的 appcast 或更新包取不到(both 两个源)/ 当作在某个地区 / 补查间隔 / 当成旧版,大小写不敏感,地区码转大写")
        expectEqual([link("lyrimuse://debug/update-source"), link("lyrimuse://debug/update-source?set=gitee"),
                     link("lyrimuse://debug/update-source?fail=r2"), link("lyrimuse://debug/update-source?region=CHN"),
                     link("lyrimuse://debug/update-source?region=c1"), link("lyrimuse://debug/update-source?fail-download=r2"),
                     link("lyrimuse://debug/update-source?retry-after=0"), link("lyrimuse://debug/update-source?retry-after=86401"),
                     link("lyrimuse://debug/update-source?retry-after=1.5"), link("lyrimuse://debug/update-source?pretend-older=maybe")],
                    [nil, nil, nil, nil, nil, nil, nil, nil, nil, nil],
                    "debug: 更新源不带参数、档名 / 源名认不出、地区码不是两位字母、补查间隔不是 1～86400 的整数、开关认不出都不认")
        expectEqual([link("lyrimuse://debug/update-autoinstall"), link("lyrimuse://debug/update-autoinstall?simulate=sleep"),
                     link("lyrimuse://debug/update-autoinstall?pending-hours=-1"), link("lyrimuse://debug/update-autoinstall?pending-hours=x"),
                     link("lyrimuse://debug/update-autoinstall?check=0")], [nil, nil, nil, nil, nil],
                    "debug: 已下好的更新不带动作、认不出的时机、负数或不是数的小时、check=0 都不认")
        expectEqual([link("lyrimuse://debug/scrobble-hold?minutes=0"), link("lyrimuse://debug/scrobble-hold?minutes=121"),
                     link("lyrimuse://debug/scrobble-hold?minutes=x")], [nil, nil, nil], "debug: 测试期开关分钟数 0、超上限、不是数都不认")
        do {
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let t = Int64(1_800_000_000)
            let one = ScrobbleHold.updated([], minutes: 30, id: "a", now: now)
            expectEqual(one, [ScrobbleHold.Lease(id: "a", since: t, until: t + 1800)], "测试期开关: 加一条,从现在起算")
            let two = ScrobbleHold.updated(one + [ScrobbleHold.Lease(id: "old", since: t - 7200, until: t - 1)], minutes: 10, id: nil, now: now)
            expectEqual(two, [ScrobbleHold.Lease(id: "a", since: t, until: t + 1800), ScrobbleHold.Lease(id: "manual", since: t, until: t + 600)],
                        "测试期开关: 不带 id 记在 manual 名下,顺带丢掉到期的")
            expectEqual(ScrobbleHold.updated(one, minutes: 60, id: "a", now: now), [ScrobbleHold.Lease(id: "a", since: t, until: t + 3600)],
                        "测试期开关: 同一个 id 换掉原来那条")
            expectEqual(ScrobbleHold.updated(two, minutes: 0, id: "a", now: now), [ScrobbleHold.Lease(id: "manual", since: t, until: t + 600)],
                        "测试期开关: 收掉只收这个 id")
            expectEqual(ScrobbleHold.updated(two, minutes: 0, id: nil, now: now), [], "测试期开关: 不带 id 收掉全部")
            expectEqual(ScrobbleHold.updated([], minutes: 999, id: "a", now: now).first?.until, t + 7200, "测试期开关: 最多两小时")
            expectEqual(ScrobbleHold.leases(from: ScrobbleHold.encode(two)), two, "测试期开关: 写出去读回来一样")
            expectEqual(ScrobbleHold.leases(from: Data("{bad".utf8)), [], "测试期开关: 坏文件当没有")
            expectEqual(ScrobbleHold.encode(one).flatMap { String(data: $0, encoding: .utf8) },
                        #"{"holds":[{"id":"a","since":1800000000,"until":1800001800}]}"#, "测试期开关: 字段名跟引擎 scrobblehold.go 一致")
        }
        expectEqual(link("lyrimuse://debug/menubar-center?center=1&ignore-notch=1"),
                    .debug(.menuBarCenter(center: true, ignoreNotch: true)), "debug: 菜单栏歌词放正中并忽略刘海")
        expectEqual(link("lyrimuse://debug/menubar-center?ignore-notch=0"), .debug(.menuBarCenter(center: nil, ignoreNotch: false)),
                    "debug: 只改忽略刘海")
        expectEqual(link("lyrimuse://debug/menubar-center"), nil, "debug: 菜单栏正中什么都没带不认")
        expectEqual(link("lyrimuse://debug/menubar-center?hover=1&click=Right"),
                    .debug(.menuBarCenter(center: nil, ignoreNotch: nil, hover: true, click: "right")),
                    "debug: 当作指针停在正中、右键点一下")
        expectEqual(link("lyrimuse://debug/menubar-center?click=middle"), nil, "debug: 认不出的点法不认")
        expectEqual(link("lyrimuse://debug/menubar-popover?open=layout"), .debug(.menuBarPopover(open: "layout")),
                    "debug: 打开菜单栏编辑台的「布局」浮层")
        expectEqual([link("lyrimuse://debug/menubar-popover?off=1"), link("lyrimuse://debug/menubar-popover")],
                    [.debug(.menuBarPopover(open: nil)), nil], "debug: 收起菜单栏编辑台浮层,什么都没带不认")
        expectEqual([link("lyrimuse://debug/player-variants?open=kugou_music"), link("lyrimuse://debug/player-variants?off=1"),
                     link("lyrimuse://debug/player-variants")],
                    [.debug(.playerVariants(open: "kugou_music")), .debug(.playerVariants(open: nil)), nil],
                    "debug: 打开 / 收起某款播放器的版本浮层,什么都没带不认")
        expectEqual([link("lyrimuse://debug/player-variant?id=com.kugou.kgyouth&on=0"),
                     link("lyrimuse://debug/player-variant?id=com.kugou.kgyouth"), link("lyrimuse://debug/player-variant?on=1")],
                    [.debug(.playerVariant(bundleID: "com.kugou.kgyouth", on: false)), nil, nil],
                    "debug: 拨一个版本的开关,id 和 on 缺一个都不认")
        expectEqual([link("lyrimuse://debug/player-version?id=ru.alexfreud.ReAmp&version=2.1.0"),
                     link("lyrimuse://debug/player-version?off=1"), link("lyrimuse://debug/player-version"),
                     link("lyrimuse://debug/player-version?id=ru.alexfreud.ReAmp")],
                    [.debug(.playerVersionOverride(id: "ru.alexfreud.ReAmp", version: "2.1.0")),
                     .debug(.playerVersionOverride(id: nil, version: nil)), nil, nil],
                    "debug: 给版本落后判断塞假版本,off 清空,id 和 version 缺一个都不认")
        expectEqual([link("lyrimuse://debug/player-version-popover?id=ru.alexfreud.ReAmp"),
                     link("lyrimuse://debug/player-version-popover?id=ru.alexfreud.ReAmp&do=feedback"),
                     link("lyrimuse://debug/player-version-popover?off=1"), link("lyrimuse://debug/player-version-popover"),
                     link("lyrimuse://debug/player-version-popover?id=ru.alexfreud.ReAmp&do=close")],
                    [.debug(.playerVersionPopover(id: "ru.alexfreud.ReAmp", action: .open)),
                     .debug(.playerVersionPopover(id: "ru.alexfreud.ReAmp", action: .feedback)),
                     .debug(.playerVersionPopover(id: nil, action: .open)), nil, nil],
                    "debug: 打开版本落后标记的浮层、翻到反馈页、收起,没带 id 或动作认不出都不认")
        expectEqual([link("lyrimuse://debug/browser-pair?id=org.mozilla.firefox&platform=youtubeMusic"),
                     link("lyrimuse://debug/browser-pair?id=org.mozilla.firefox&platform=youtubeMusic&off=1"),
                     link("lyrimuse://debug/browser-pair?id=org.mozilla.firefox"), link("lyrimuse://debug/browser-pair?platform=youtubeMusic"),
                     link("lyrimuse://debug/browser-pair?id=org.mozilla.firefox&platform=youtubeMusic&off=1&untrust=1"),
                     link("lyrimuse://debug/browser-pair?id=org.mozilla.firefox&platform=youtubeMusic&untrust=1")],
                    [.debug(.browserPair(bundleID: "org.mozilla.firefox", platformID: "youtubeMusic", on: true)),
                     .debug(.browserPair(bundleID: "org.mozilla.firefox", platformID: "youtubeMusic", on: false)), nil, nil,
                     .debug(.browserPair(bundleID: "org.mozilla.firefox", platformID: "youtubeMusic", on: false, untrust: true)),
                     .debug(.browserPair(bundleID: "org.mozilla.firefox", platformID: "youtubeMusic", on: true))],
                    "debug: 配对 / 取消配对浏览器(取消时带 untrust=1 连信任一起撤),id 和 platform 缺一个都不认")
        expectEqual([link("lyrimuse://debug/browser-popover?id=com.apple.Safari&platform=youtubeMusic"),
                     link("lyrimuse://debug/browser-popover?id=com.apple.Safari"), link("lyrimuse://debug/browser-popover?off=1"),
                     link("lyrimuse://debug/browser-popover?platform=youtubeMusic")],
                    [.debug(.browserPopover(bundleID: "com.apple.Safari", platformID: "youtubeMusic")),
                     .debug(.browserPopover(bundleID: "com.apple.Safari")), .debug(.browserPopover(bundleID: nil)), nil],
                    "debug: 打开 / 收起浏览器的气泡,没带 id 不认")
        expectEqual(link("lyrimuse://debug/menubar-slot?min-width=900"), .debug(.menuBarSlot(minWidth: 900, room: nil, reset: false)),
                    "debug: 状态栏那一格撑宽")
        expectEqual(link("lyrimuse://debug/menubar-slot?room=600&reset=1"), .debug(.menuBarSlot(minWidth: nil, room: 600, reset: true)),
                    "debug: 当作还能放多长并撤掉收窄")
        expectEqual(link("lyrimuse://debug/menubar-slot?off=1"), .debug(.menuBarSlot(minWidth: 0, room: 0, reset: true, taller: 0, raise: 0)),
                    "debug: off=1 全部撤掉")
        expectEqual(link("lyrimuse://debug/menubar-slot?taller=13"), .debug(.menuBarSlot(minWidth: nil, room: nil, reset: false, taller: 13)),
                    "debug: 判位置时当作按钮窗口高出 13pt")
        expectEqual(link("lyrimuse://debug/menubar-slot?raise=50"), .debug(.menuBarSlot(minWidth: nil, room: nil, reset: false, raise: 50)),
                    "debug: 判位置时当作按钮窗口往上挪 50pt")
        expectEqual([link("lyrimuse://debug/menubar-slot"), link("lyrimuse://debug/menubar-slot?min-width=-1"),
                     link("lyrimuse://debug/menubar-slot?room=wide"), link("lyrimuse://debug/menubar-slot?min-width=5000"),
                     link("lyrimuse://debug/menubar-slot?taller=101"), link("lyrimuse://debug/menubar-slot?taller=-1"),
                     link("lyrimuse://debug/menubar-slot?raise=101"), link("lyrimuse://debug/menubar-slot?raise=-1")],
                    [nil, nil, nil, nil, nil, nil, nil, nil], "debug: 状态栏那一格什么都没带、负数、不是数、超出范围都不认")
        expectEqual(link("lyrimuse://debug/menubar-display?artwork=1"),
                    .debug(.menuBarDisplay(artwork: true, content: nil)), "debug: 菜单栏图标用封面")
        expectEqual(link("lyrimuse://debug/menubar-display?content=titleArtist&artwork=0"),
                    .debug(.menuBarDisplay(artwork: false, content: "titleArtist")), "debug: 菜单栏显示歌名和歌手、图标不用封面")
        expectEqual(link("lyrimuse://debug/menubar-display?icon-size=large"),
                    .debug(.menuBarDisplay(artwork: nil, content: nil, iconSize: "large")), "debug: 只改菜单栏图标大小")
        expectEqual(link("lyrimuse://debug/menubar-display?icon-style=vinyl"),
                    .debug(.menuBarDisplay(artwork: nil, content: nil, iconStyle: "vinyl")), "debug: 只改菜单栏图标款式")
        expectEqual(link("lyrimuse://debug/menubar-display?hover-controls=1"),
                    .debug(.menuBarDisplay(artwork: nil, content: nil, hoverControls: true)), "debug: 只开悬停时显示播放控制")
        expectEqual(link("lyrimuse://debug/menubar-display?secondary=translationInline"),
                    .debug(.menuBarDisplay(artwork: nil, content: nil, secondary: "translationInline")),
                    "debug: 只改菜单栏副行")
        expectEqual(link("lyrimuse://debug/menubar-display?alignment=trailing"),
                    .debug(.menuBarDisplay(artwork: nil, content: nil, alignment: "trailing")), "debug: 只改菜单栏对齐方式")
        expectEqual(link("lyrimuse://debug/menubar-display?width-mode=fixed"),
                    .debug(.menuBarDisplay(artwork: nil, content: nil, widthMode: "fixed")), "debug: 只改菜单栏宽度模式")
        expectEqual(link("lyrimuse://debug/menubar-display?icon-animates=0"),
                    .debug(.menuBarDisplay(artwork: nil, content: nil, iconAnimates: false)), "debug: 只关图标动画")
        expectEqual(link("lyrimuse://debug/menubar-display?keep-paused=1"),
                    .debug(.menuBarDisplay(artwork: nil, content: nil, keepsLyricsWhenPaused: true)),
                    "debug: 只开暂停时保留歌词")
        expectEqual(link("lyrimuse://debug/menubar-display?icon-position=off"),
                    .debug(.menuBarDisplay(artwork: nil, content: nil, iconPosition: "off")), "debug: 只关歌词旁的图标")
        expectEqual(link("lyrimuse://debug/menubar-display?text-color=ff6a00"),
                    .debug(.menuBarDisplay(artwork: nil, content: nil, textColorHex: "#FF6A00FF")),
                    "debug: 菜单栏文字颜色六位补成带透明度的八位")
        expectEqual(link("lyrimuse://debug/menubar-display?text-color="),
                    .debug(.menuBarDisplay(artwork: nil, content: nil, textColorHex: "")), "debug: 菜单栏文字颜色留空 = 跟随系统")
        expectEqual(link("lyrimuse://debug/menubar-display?text-color=red"), nil, "debug: 菜单栏文字颜色不是十六进制不认")
        expectEqual(link("lyrimuse://debug/menubar-display"), nil, "debug: 菜单栏显示什么都没带不认")
        expectEqual(link("lyrimuse://debug/notch-behavior?hide-when-not-playing=1"),
                    .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: true)), "debug: 只开灵动岛暂停时隐藏")
        expectEqual(link("lyrimuse://debug/notch-behavior"), nil, "debug: 灵动岛行为什么都没带不认")
        expectEqual(link("lyrimuse://debug/notch-pass-through?x=200&y=50.5"), .debug(.notchPassThrough(x: 200, y: 50.5)),
                    "debug: 灵动岛模拟指针停在卡片一点上")
        expectEqual(link("lyrimuse://debug/notch-behavior?show-lyrics=0"),
                    .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, showLyrics: false)),
                    "debug: 只关灵动岛显示歌词")
        expectEqual(link("lyrimuse://debug/notch-behavior?lyrics=topRow&ignore-notch=1"),
                    .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, lyricsPlacement: .topRow, ignoreNotch: true)),
                    "debug: 灵动岛歌词放顶行并当作没有刘海")
        expectEqual([link("lyrimuse://debug/notch-behavior?lyrics=below"), link("lyrimuse://debug/notch-behavior?ignore-notch=0")],
                    [nil, .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, ignoreNotch: false))],
                    "debug: 歌词三档只认 rawValue;单带 ignore-notch 也认")
        expectEqual([link("lyrimuse://debug/notch-behavior?lyrics-at=ears"), link("lyrimuse://debug/notch-behavior?lyrics-at=lyricRow"),
                     link("lyrimuse://debug/notch-behavior?lyrics-at=ear")],
                    [.debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, lyricsLocation: .ears)),
                     .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, lyricsLocation: .lyricRow)), nil],
                    "debug: 「歌词放在」四档只认 rawValue,单带也认(05 章决策 172)")
        expectEqual(link("lyrimuse://debug/notch-behavior?expanded-width=468"),
                    .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, expandedWidth: 468)),
                    "debug: 单带展开宽也认(05 章决策 159)")
        expectEqual([link("lyrimuse://debug/notch-behavior?left-ear=currentLine&right-ear=nextLine&width=322"),
                     link("lyrimuse://debug/notch-behavior?width=abc"), link("lyrimuse://debug/notch-behavior?left-ear=")],
                    [.debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, leftEar: "currentLine",
                                           rightEar: "nextLine", width: 322)), nil, nil],
                    "debug: 灵动岛左右耳与稳态宽(05 章决策 159);宽度不是数、耳朵空着不认")
        expectEqual(link("lyrimuse://debug/notch-behavior?lyric-row-fade=1"),
                    .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, lyricRowFade: true)),
                    "debug: 只开灵动岛悬浮淡化")
        expectEqual([link("lyrimuse://debug/notch-behavior?equalizer=0"), link("lyrimuse://debug/notch-behavior?equalizer-ear=left"),
                     link("lyrimuse://debug/notch-behavior?equalizer=maybe"), link("lyrimuse://debug/notch-behavior?equalizer-ear=")],
                    [.debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, showsEqualizer: false)),
                     .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, equalizerEar: "left")), nil, nil],
                    "debug: 音浪开关与贴哪只耳朵单带也认;开关不是布尔、耳朵空着不认")
        expectEqual([link("lyrimuse://debug/notch-behavior?lyrics-align=center"), link("lyrimuse://debug/notch-behavior?lyrics-align=")],
                    [.debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, lyricsAlignment: "center")), nil],
                    "debug: 灵动岛对齐方式单带也认,空着不认(认不认得这个值由 App 判)")
        expectEqual([link("lyrimuse://debug/notch-behavior?quick-actions=0"), link("lyrimuse://debug/notch-behavior?quick-actions=1"),
                     link("lyrimuse://debug/notch-behavior?quick-actions=maybe")],
                    [.debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, quickActions: false)),
                     .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, quickActions: true)), nil],
                    "debug: 「快捷操作」开关单带也认,不是布尔不认")
        expectEqual(link("lyrimuse://debug/notch-pass-through?off=1"), .debug(.notchPassThroughOff), "debug: 灵动岛结束模拟指针")
        expectEqual([link("lyrimuse://debug/notch-island?width=59&height=40&menubar=45"),
                     link("lyrimuse://debug/notch-island?width=44.25&height=30&menubar=35&screen=abc"),
                     link("lyrimuse://debug/notch-island?width=59&height=40&menubar=45&float=0"),
                     link("lyrimuse://debug/notch-island?off=1")],
                    [.debug(.notchIsland(NotchIslandSimulation(width: 59, height: 40, menuBarHeight: 45))),
                     .debug(.notchIsland(NotchIslandSimulation(width: 44.25, height: 30, menuBarHeight: 35, screenID: "abc"))),
                     .debug(.notchIsland(NotchIslandSimulation(width: 59, height: 40, menuBarHeight: 45, floats: false))),
                     .debug(.notchIsland(nil))], "debug: 灵动岛假装岛屏,可指定屏幕、可还原")
        expectEqual([link("lyrimuse://debug/notch-island"), link("lyrimuse://debug/notch-island?width=59&height=40"),
                     link("lyrimuse://debug/notch-island?width=0&height=40&menubar=45")], [nil, nil, nil],
                    "debug: 灵动岛假装岛屏缺项、不是正数不认")
        expectEqual([link("lyrimuse://debug/notch-island?width=59&height=40&menubar=45&drop=39"),
                     link("lyrimuse://debug/notch-island?width=59&height=40&menubar=45&drop=0"),
                     link("lyrimuse://debug/notch-island?width=59&height=40&menubar=45&drop=x")],
                    [.debug(.notchIsland(NotchIslandSimulation(width: 59, height: 40, menuBarHeight: 45, drop: 39))),
                     .debug(.notchIsland(NotchIslandSimulation(width: 59, height: 40, menuBarHeight: 45))),
                     .debug(.notchIsland(NotchIslandSimulation(width: 59, height: 40, menuBarHeight: 45)))],
                    "debug: 灵动岛假装岛屏带 drop 往下挪,不带、0、不是数字都不挪")
        expectEqual([link("lyrimuse://debug/notch-look?show=saved"), link("lyrimuse://debug/notch-look?show=builtin-default&lyrics=topRow&width=480"),
                     link("lyrimuse://debug/notch-look"), link("lyrimuse://debug/notch-look?show=saved&lyrics=middle"),
                     link("lyrimuse://debug/notch-look?show=saved&width=0")],
                    [.debug(.notchLook(show: "saved", lyrics: nil, width: nil)),
                     .debug(.notchLook(show: "builtin-default", lyrics: .topRow, width: 480)), nil, nil, nil],
                    "debug: 灵动岛临时换布局,缺 show、认不出的位置、不是正数的宽度不认")
        expectEqual(link("lyrimuse://debug/notch-pass-through?x=200"), nil, "debug: 灵动岛模拟指针缺 y 不认")
        expectEqual([link("lyrimuse://debug/notch-occlusion?state=hidden"), link("lyrimuse://debug/notch-occlusion?state=Visible"),
                     link("lyrimuse://debug/notch-occlusion?state=auto"), link("lyrimuse://debug/notch-occlusion?state=on"),
                     link("lyrimuse://debug/notch-occlusion")],
                    [.debug(.notchOcclusion(visible: false)), .debug(.notchOcclusion(visible: true)),
                     .debug(.notchOcclusion(visible: nil)), nil, nil],
                    "debug: 灵动岛当作挡住 / 露出来 / 交还;认不出的、没带都不认")
        expectEqual([link("lyrimuse://debug/space-recover"), link("lyrimuse://debug/space-recover?force=1"),
                     link("lyrimuse://debug/space-recover?force=0"), link("lyrimuse://debug/space-recover?force=maybe")],
                    [.debug(.spaceRecover(force: false)), .debug(.spaceRecover(force: true)),
                     .debug(.spaceRecover(force: false)), nil],
                    "debug: 切桌面后的恢复当场查一次 / 强制走恢复那条;force 不是布尔不认(05 章决策 188)")
        expectEqual(link("lyrimuse://debug/notch-pointer?x=200&y=20"), .debug(.notchPointer(x: 200, y: 20)),
                    "debug: 灵动岛一直当作指针停在卡片一点上")
        expectEqual(link("lyrimuse://debug/notch-pointer?y=20"), nil, "debug: 灵动岛常驻模拟指针缺 x 不认")
        expectEqual(link("lyrimuse://debug/notch-tap?x=20&y=12"), .debug(.notchTap(x: 20, y: 12)), "debug: 灵动岛卡片上点一下")
        expectEqual(link("lyrimuse://debug/notch-tap?x=20"), nil, "debug: 灵动岛点一下缺 y 不认")
        expectEqual(link("lyrimuse://debug/notch-hover?path=-150,10;40.5,12"),
                    .debug(.notchHover(path: [CGPoint(x: -150, y: 10), CGPoint(x: 40.5, y: 12)], stepSecs: 0.03)),
                    "debug: 灵动岛模拟指针走一串点,步长缺省")
        expectEqual(link("lyrimuse://debug/notch-hover?path=0,10&step=0.1"),
                    .debug(.notchHover(path: [CGPoint(x: 0, y: 10)], stepSecs: 0.1)), "debug: 灵动岛模拟指针带步长")
        expectEqual(link("lyrimuse://debug/notch-hover?off=1"), .debug(.notchHoverOff), "debug: 灵动岛结束模拟悬停")
        expectEqual(link("lyrimuse://debug/notch-hover?path=0,10;5"), nil, "debug: 灵动岛模拟悬停有一点缺 y 不认")
        expectEqual(link("lyrimuse://debug/notch-hover?path=0,nan"), nil, "debug: 灵动岛模拟悬停不是有限数不认")
        expectEqual(link("lyrimuse://debug/notch-hover?path=0,10&step=5"), nil, "debug: 灵动岛模拟悬停步长超范围不认")
        expectEqual(link("lyrimuse://debug/notch-hover"), nil, "debug: 灵动岛模拟悬停没有路径不认")
        expectEqual(link("lyrimuse://debug/notch-hint?key=gearshape.fill"), .debug(.notchHint(key: "gearshape.fill")),
                    "debug: 灵动岛当作指针停在这颗快捷键上")
        expectEqual(link("lyrimuse://debug/notch-hint"), .debug(.notchHint(key: nil)), "debug: 灵动岛收起快捷键说明")
        expectEqual(link("lyrimuse://debug/notch-behavior?progress-line=Ears"),
                    .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, progressLine: .ears)),
                    "debug: 灵动岛进度线只带样式")
        expectEqual(link("lyrimuse://debug/notch-behavior?progress-line=side"), nil, "debug: 灵动岛进度线认不出的档不认")
        expectEqual(link("lyrimuse://debug/notch-behavior?all-screens=1"),
                    .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, allScreens: true)),
                    "debug: 灵动岛只开所有屏幕")
        expectEqual(link("lyrimuse://debug/menubar-center?screen=auto"),
                    .debug(.menuBarCenter(center: nil, ignoreNotch: nil, screen: "auto")), "debug: 只改正中放哪几块屏")
        expectEqual(link("lyrimuse://debug/notch-style?expanded=solidBlack"),
                    .debug(.notchStyle(style: nil, expanded: "solidBlack")), "debug: 只改灵动岛展开背景")
        expectEqual(link("lyrimuse://debug/notch-style?style=coverArt&expanded=same"),
                    .debug(.notchStyle(style: "coverArt", expanded: "same")), "debug: 背景、展开背景一起设")
        expectEqual(link("lyrimuse://debug/notch-style"), nil, "debug: 灵动岛风格什么都没带不认")
        expectEqual(link("lyrimuse://debug/notch-lyric-list?on=1&lines=7&secondary=translation"),
                    .debug(.notchLyricList(on: true, lines: 7, secondary: .translation)), "debug: 多行歌词开关、行数、副行一起设")
        expectEqual(link("lyrimuse://debug/notch-lyric-list?secondary=off"),
                    .debug(.notchLyricList(on: nil, lines: nil, secondary: .off)), "debug: 只改灵动岛副行")
        expectEqual(link("lyrimuse://debug/notch-lyric-list?secondary=bilingual"), nil, "debug: 认不出的副行不认")
        expectEqual(link("lyrimuse://debug/notch-lyric-list"), nil, "debug: 多行歌词什么都没带不认")
        expectEqual(link("lyrimuse://debug/notch-quick-actions?layout=close,,settings%7Cfavorite"),
                    .debug(.notchQuickActions(layout: "close,,settings|favorite")), "debug: 灵动岛快捷操作格子")
        expectEqual(link("lyrimuse://debug/notch-quick-actions"), nil, "debug: 快捷操作排法没带 layout 不认")
        expectEqual(link("lyrimuse://debug/notch-header?artist=0&album=0"),
                    .debug(.notchHeader(artwork: nil, title: nil, artist: false, album: false)), "debug: 灵动岛头部只留歌名")
        expectEqual(link("lyrimuse://debug/notch-header"), nil, "debug: 灵动岛头部什么都没带不认")
        expectEqual(["never", "no-quote", "auto", "x", ""].map { link("lyrimuse://debug/notch-idle-last?state=\($0)") },
                    [.debug(.notchIdleLast(state: "never")), .debug(.notchIdleLast(state: "no-quote")), .debug(.notchIdleLast(state: "auto")), nil, nil],
                    "debug: 空闲卡片当作从没放过歌 / 没有歌词句 / 交还")
        do {
            expectEqual(link("lyrimuse://debug/notch-quick-edit?enter=1"), .debug(.notchQuickEdit(.enter)), "debug: 快捷操作进编辑")
            expectEqual(link("lyrimuse://debug/notch-quick-edit?exit=1"), .debug(.notchQuickEdit(.exit)), "debug: 快捷操作退出编辑")
            expectEqual(link("lyrimuse://debug/notch-quick-edit?remove=3"), .debug(.notchQuickEdit(.remove(C(row: 0, slot: 3)))),
                        "debug: 移除第一行一格,只写格号")
            expectEqual(link("lyrimuse://debug/notch-quick-edit?remove=1:2"), .debug(.notchQuickEdit(.remove(C(row: 1, slot: 2)))),
                        "debug: 移除第二行一格")
            expectEqual(link("lyrimuse://debug/notch-quick-edit?add=lyrics-window"), .debug(.notchQuickEdit(.add(.lyricsWindow, nil))),
                        "debug: 添加到第一个空格")
            expectEqual(link("lyrimuse://debug/notch-quick-edit?add=divider&slot=1:0"), .debug(.notchQuickEdit(.add(.divider, C(row: 1, slot: 0)))),
                        "debug: 添加到指定格")
            expectEqual(link("lyrimuse://debug/notch-quick-edit?move=0&to=1:4"), .debug(.notchQuickEdit(.move(C(row: 0, slot: 0), to: C(row: 1, slot: 4)))),
                        "debug: 拖一格到另一格")
            expectEqual(link("lyrimuse://debug/notch-quick-edit?add-panel=1"), .debug(.notchQuickEdit(.addPanel(open: true))), "debug: 开「+」列表")
            expectEqual(link("lyrimuse://debug/notch-quick-edit?add-panel=0"), .debug(.notchQuickEdit(.addPanel(open: false))), "debug: 关「+」列表")
            expectEqual(link("lyrimuse://debug/notch-quick-edit?drag-preview=1"), .debug(.notchQuickEdit(.dragPreview(on: true))),
                        "debug: 拖动中的样子")
            expectEqual(link("lyrimuse://debug/notch-quick-edit?drag-preview=0"), .debug(.notchQuickEdit(.dragPreview(on: false))),
                        "debug: 收起拖动中的样子")
            for bad in ["", "?enter=0", "?enter=1&exit=1", "?remove=2:0", "?remove=16", "?remove=a", "?remove=0:1:2", "?add=nope",
                        "?add=close&slot=x", "?move=0", "?move=0&to=99", "?remove=1&slot=2", "?enter=1&to=1", "?add-panel=maybe",
                        "?drag-preview=maybe", "?drag-preview=1&enter=1", "?drag-preview=1&to=1"] {
                expectEqual(link("lyrimuse://debug/notch-quick-edit\(bad)"), nil, "debug: 快捷操作编辑不认 \(bad.isEmpty ? "空" : bad)")
            }
        }
        expectEqual(link("lyrimuse://debug/notch-sound-panel?open=1"), .debug(.notchSoundPanel(.open)), "debug: 开声音面板")
        expectEqual(link("lyrimuse://debug/notch-sound-panel?close=1"), .debug(.notchSoundPanel(.close)), "debug: 关声音面板")
        expectEqual(link("lyrimuse://debug/notch-sound-panel?select=1"), .debug(.notchSoundPanel(.select(1))), "debug: 声音面板点第 2 台设备")
        for bad in ["", "?open=0", "?open=1&close=1", "?select=-1", "?select=x", "?open=1&select=0"] {
            expectEqual(link("lyrimuse://debug/notch-sound-panel\(bad)"), nil, "debug: 声音面板不认 \(bad.isEmpty ? "空" : bad)")
        }
        expectEqual(link("lyrimuse://debug/notch-toggle-lyrics"), .debug(.notchToggleLyrics), "debug: 按一下灵动岛「显示 / 隐藏歌词」")
        expectEqual(link("lyrimuse://debug/notch-popover?open=preset"), .debug(.notchPopover(open: "preset")),
                    "debug: 从工具栏打开灵动岛「预设」浮层")
        expectEqual(link("lyrimuse://debug/notch-popover?off=1"), .debug(.notchPopover(open: nil)), "debug: 收起灵动岛编辑台浮层")
        expectEqual(link("lyrimuse://debug/notch-popover"), nil, "debug: 灵动岛浮层什么都没带不认")
        expectEqual(link("lyrimuse://debug/notch-preset?apply=builtin-flush"),
                    .debug(.notchPreset(apply: "builtin-flush", save: nil, delete: nil, restore: false)), "debug: 套用灵动岛预设")
        expectEqual(link("lyrimuse://debug/notch-preset?save=%E6%88%91%E7%9A%84"),
                    .debug(.notchPreset(apply: nil, save: "我的", delete: nil, restore: false)), "debug: 当前设置存为我的预设")
        expectEqual(link("lyrimuse://debug/notch-preset?restore=1"),
                    .debug(.notchPreset(apply: nil, save: nil, delete: nil, restore: true)), "debug: 套回之前的自定义")
        expectEqual(link("lyrimuse://debug/notch-preset?apply=a&save=b"), nil, "debug: 灵动岛预设一次只认一个动作")
        expectEqual(link("lyrimuse://debug/notch-preset"), nil, "debug: 灵动岛预设什么都没带不认")
        expectEqual(link("lyrimuse://debug/notch-preset?hover=builtin-minimal"),
                    .debug(.notchPresetHover(target: "builtin-minimal")), "debug: 编辑台预览悬停在某一套")
        expectEqual(link("lyrimuse://debug/notch-preset?hover=restore"),
                    .debug(.notchPresetHover(target: "restore")), "debug: 编辑台预览悬停在之前的自定义")
        expectEqual(link("lyrimuse://debug/notch-preset?hover=off"), .debug(.notchPresetHover(target: nil)), "debug: 编辑台预览回到当前设置")
        expectEqual(link("lyrimuse://debug/notch-preset?hover="), nil, "debug: 悬停没给是哪套不认")
        expectEqual(link("lyrimuse://debug/notch-preset?hover=builtin-full&apply=builtin-full"), nil, "debug: 悬停不跟套用一起带")
        expectEqual(link("lyrimuse://debug/notch-preset?hover=builtin-full&restore=1"), nil, "debug: 悬停不跟恢复一起带")
        expectEqual(link("lyrimuse://debug/notch-preset?pointer-enter=builtin-minimal"),
                    .debug(.notchPresetPointer(target: "builtin-minimal", inside: true)), "debug: 指针进某张预设卡")
        expectEqual(link("lyrimuse://debug/notch-preset?pointer-exit=restore"),
                    .debug(.notchPresetPointer(target: "restore", inside: false)), "debug: 指针离开之前的自定义那张")
        expectEqual(link("lyrimuse://debug/notch-preset?pointer-enter="), nil, "debug: 指针进卡没给是哪张不认")
        expectEqual(link("lyrimuse://debug/notch-preset?pointer-enter=a&pointer-exit=b"), nil, "debug: 进和出一次只认一个")
        expectEqual(link("lyrimuse://debug/notch-preset?pointer-enter=a&hover=a"), nil, "debug: 指针进卡不跟直接悬停一起带")
        expectEqual(link("lyrimuse://debug/notch-preset?pointer-exit=a&apply=a"), nil, "debug: 指针离开不跟套用一起带")
        expectEqual([link("lyrimuse://debug/translation-models?expand=1&all=1"), link("lyrimuse://debug/translation-models?download=zh-Hans")],
                    [.debug(.translationModels(.expand(true, all: true))), .debug(.translationModels(.download("zh-Hans")))],
                    "debug: 翻译模型那一行摊开、下载一种语言")
        expectEqual(["", "?download=../x", "?expand=1&remove=ja", "?download=ja&cancel=ja", "?all=1"].compactMap { link("lyrimuse://debug/translation-models\($0)") }.count,
                    0, "debug: 翻译模型一次一个动作,语言代码不认路径")
        expectEqual(link("lyrimuse://debug/notch-preview?state=expanded"),
                    .debug(.notchPreview(state: "expanded")), "debug: 设置页灵动岛预览钉在展开态")
        expectEqual(link("lyrimuse://debug/notch-preview?state=open"), nil, "debug: 预览状态只认 expanded / collapsed / auto")
        expectEqual(link("lyrimuse://debug/labs-writeback?auto=1&overwrite=0"),
                    .debug(.labsWriteback(auto: true, overwrite: false)), "debug: 实验室自动写入和覆盖子开关一起设")
        expectEqual(link("lyrimuse://debug/labs-writeback?overwrite=on"),
                    .debug(.labsWriteback(auto: nil, overwrite: true)), "debug: 只设覆盖子开关")
        expectEqual(link("lyrimuse://debug/labs-writeback?auto=maybe"), nil, "debug: 实验室写回开关什么都没认出来不认")
        expectEqual(link("lyrimuse://debug/lyric-plugins?enabled=1"), .debug(.lyricPlugins(enabled: true)), "debug: 以前翻总开关的那条照样解析")
        expectEqual(link("lyrimuse://debug/lyric-plugins?enabled=0"), .debug(.lyricPlugins(enabled: false)), "debug: 以前翻总开关的那条带 0 也解析")
        expectEqual(link("lyrimuse://debug/lyric-plugins"), nil, "debug: 以前翻总开关的那条不带值不认")
        let pluginsNoOp = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/DebugDeepLinks.swift"), encoding: .utf8)) ?? ""
        let pluginsHandler = pluginsNoOp.components(separatedBy: "case let .lyricPlugins(enabled):").dropFirst().first?
            .components(separatedBy: "case let .lyricPluginsStatus").first ?? "lyricPlugins = "
        expectEqual(pluginsHandler.contains("logger.notice(") && !pluginsHandler.contains("lyricPlugins = ") && !pluginsHandler.contains(".save()")
                        && !pluginsHandler.contains("LyricPluginStore"), true,
                    "debug: 以前翻总开关的那条执行时只记一行日志,不改设置")
        expectEqual(link("lyrimuse://debug/lyric-plugins-status?file=/tmp/s.json&engine=0"),
                    .debug(.lyricPluginsStatus(file: "/tmp/s.json", engineRunning: false, off: false)), "debug: 自定义来源状态换成给定文件、引擎不在")
        expectEqual(link("lyrimuse://debug/lyric-plugins-status?off=1&file=/tmp/s.json"),
                    .debug(.lyricPluginsStatus(file: nil, engineRunning: nil, off: true)), "debug: off=1 交还真实状态,别的参数不看")
        expectEqual(link("lyrimuse://debug/lyric-plugins-status"), nil, "debug: 自定义来源状态什么都没带不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-add?file=/tmp/a.js"), .debug(.lyricPluginAdd(file: "/tmp/a.js", result: nil)),
                    "debug: 添加面板直接用给定文件")
        expectEqual(link("lyrimuse://debug/lyric-plugin-add?result=/tmp/v.json"), nil, "debug: 添加面板没给文件不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-test?id=com.example.lyrics&result=/tmp/t.json"),
                    .debug(.lyricPluginTest(id: "com.example.lyrics", result: "/tmp/t.json")), "debug: 给来源备好测试结果")
        expectEqual(link("lyrimuse://debug/lyric-plugin-test?id=Not%20An%20Id&result=/tmp/t.json"), nil, "debug: 测试结果的插件 id 不合规不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-delete?id=com.example.lyrics&count=128"),
                    .debug(.lyricPluginDelete(id: "com.example.lyrics", count: 128)), "debug: 删除确认带首数")
        expectEqual(link("lyrimuse://debug/lyric-plugin-delete?id=com.example.lyrics&count=-1"), nil, "debug: 删除确认首数为负不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-install?file=/tmp/a.js"), nil, "debug: 没有不经添加面板确认就装上的深链")
        expectEqual(link("lyrimuse://debug/lyric-plugin-install?url=https://example.com/source.js"), nil, "debug: 没有按地址装脚本的深链")
        expectEqual(link("lyrimuse://debug/lyric-plugin-add-url?url=https://example.com/source.js"), nil, "debug: 没有带地址开添加面板的深链")
        expectEqual(link("lyrimuse://debug/lyric-plugin-add?url=https://example.com/source.js"), nil, "debug: 添加面板只认本机文件,给地址不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-check-update?id=com.example.lyrics"),
                    .debug(.lyricPluginCheckUpdate(id: "com.example.lyrics", file: nil)), "debug: 对装着的来源开检查更新面板")
        expectEqual(link("lyrimuse://debug/lyric-plugin-check-update?id=com.example.lyrics&file=/tmp/new.js"),
                    .debug(.lyricPluginCheckUpdate(id: "com.example.lyrics", file: "/tmp/new.js")), "debug: 检查更新拿本机文件当新内容")
        expectEqual(link("lyrimuse://debug/lyric-plugin-check-update?id=com.example.lyrics&url=https://example.com/source.js"),
                    .debug(.lyricPluginCheckUpdate(id: "com.example.lyrics", file: nil)), "debug: 检查更新不认地址参数")
        expectEqual(link("lyrimuse://debug/lyric-plugin-check-update?file=/tmp/new.js"), nil, "debug: 检查更新不说是哪个来源不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-check-update?id=Not%20An%20Id"), nil, "debug: 检查更新的插件 id 不合规不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-remove?id=com.example.lyrics&purge=0"),
                    .debug(.lyricPluginRemove(id: "com.example.lyrics", purge: false)), "debug: 不弹确认直接删、歌词留着")
        expectEqual(link("lyrimuse://debug/lyric-plugin-remove?id=com.example.lyrics&purge=1"),
                    .debug(.lyricPluginRemove(id: "com.example.lyrics", purge: true)), "debug: 不弹确认直接删、同时清歌词")
        expectEqual(link("lyrimuse://debug/lyric-plugin-remove?id=com.example.lyrics"), nil, "debug: 直接删不说清不清歌词不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-remove?id=Not%20An%20Id&purge=1"), nil, "debug: 直接删的插件 id 不合规不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-switch?id=com.example.lyrics&on=0"),
                    .debug(.lyricPluginSwitch(id: "com.example.lyrics", on: false)), "debug: 停用某个来源")
        expectEqual(link("lyrimuse://debug/lyric-plugin-switch?id=com.example.lyrics"), nil, "debug: 来源开关不带值不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-switch?id=Not%20An%20Id&on=1"), nil, "debug: 来源开关的插件 id 不合规不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-independent?id=com.example.lyrics&on=1"),
                    .debug(.lyricPluginIndependent(id: "com.example.lyrics", on: true)), "debug: 把某个来源声明成独立来源")
        expectEqual(link("lyrimuse://debug/lyric-plugin-independent?id=com.example.lyrics"), nil, "debug: 独立来源开关不带值不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-independent?id=Not%20An%20Id&on=0"), nil, "debug: 独立来源开关的插件 id 不合规不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-auto-update?on=0"), .debug(.lyricPluginAutoUpdate(on: false)), "debug: 关掉自动检查更新")
        expectEqual(link("lyrimuse://debug/lyric-plugin-auto-update?on=1"), .debug(.lyricPluginAutoUpdate(on: true)), "debug: 打开自动检查更新")
        expectEqual(link("lyrimuse://debug/lyric-plugin-auto-update"), nil, "debug: 自动检查更新的开关不带值不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-auto-check?id=com.example.lyrics"),
                    .debug(.lyricPluginAutoCheck(id: "com.example.lyrics", file: nil)), "debug: 让一个来源现在走一遍自动检查")
        expectEqual(link("lyrimuse://debug/lyric-plugin-auto-check?id=com.example.lyrics&file=/tmp/new.js"),
                    .debug(.lyricPluginAutoCheck(id: "com.example.lyrics", file: "/tmp/new.js")), "debug: 自动检查拿本机文件当新内容")
        expectEqual(link("lyrimuse://debug/lyric-plugin-auto-check?id=com.example.lyrics&url=https://example.com/source.js"),
                    .debug(.lyricPluginAutoCheck(id: "com.example.lyrics", file: nil)), "debug: 自动检查不认地址参数")
        expectEqual(link("lyrimuse://debug/lyric-plugin-auto-check?file=/tmp/new.js"), nil, "debug: 自动检查不说是哪个来源不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-auto-check?id=Not%20An%20Id"), nil, "debug: 自动检查的插件 id 不合规不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-update-age?id=com.example.lyrics&seconds=90000"),
                    .debug(.lyricPluginUpdateAge(id: "com.example.lyrics", seconds: 90000)), "debug: 把上次检查的时刻往回拨")
        expectEqual(link("lyrimuse://debug/lyric-plugin-update-age?id=com.example.lyrics&seconds=0"),
                    .debug(.lyricPluginUpdateAge(id: "com.example.lyrics", seconds: 0)), "debug: 拨到此刻")
        for bad in ["id=com.example.lyrics", "id=com.example.lyrics&seconds=-5", "id=com.example.lyrics&seconds=soon", "seconds=60", "id=Not%20An%20Id&seconds=60"] {
            expectEqual(link("lyrimuse://debug/lyric-plugin-update-age?" + bad), nil, "debug: 拨时刻的参数不对不认(\(bad))")
        }
        expectEqual(link("lyrimuse://debug/lyric-plugin-loopback?on=1"), .debug(.lyricPluginLoopback(on: true)), "debug: 许下载本机假服务器上的脚本")
        expectEqual(link("lyrimuse://debug/lyric-plugin-loopback?on=0"), .debug(.lyricPluginLoopback(on: false)), "debug: 收回本机地址的口子")
        expectEqual(link("lyrimuse://debug/lyric-plugin-loopback"), nil, "debug: 本机地址的口子不带值不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-update-spacing?seconds=20"), .debug(.lyricPluginUpdateSpacing(seconds: 20)),
                    "debug: 自动检查的间隔临时调短")
        expectEqual(link("lyrimuse://debug/lyric-plugin-update-spacing?seconds=5"), .debug(.lyricPluginUpdateSpacing(seconds: 5)), "debug: 间隔最短 5 秒")
        expectEqual(link("lyrimuse://debug/lyric-plugin-update-spacing?seconds=3600"), .debug(.lyricPluginUpdateSpacing(seconds: 3600)), "debug: 间隔最长一小时")
        expectEqual(link("lyrimuse://debug/lyric-plugin-update-spacing?off=1&seconds=20"), .debug(.lyricPluginUpdateSpacing(seconds: nil)),
                    "debug: off=1 交还间隔,别的参数不看")
        for bad in ["", "?seconds=4", "?seconds=3601", "?seconds=0", "?seconds=-20", "?seconds=soon", "?off=0", "?url=https://lyrics.example.com/a.js"] {
            expectEqual(link("lyrimuse://debug/lyric-plugin-update-spacing" + bad), nil, "debug: 间隔的参数不对不认(\(bad))")
        }
        expectEqual(link("lyrimuse://debug/lyric-plugin-loopback?url=http://127.0.0.1:8765/source.js"), nil, "debug: 本机地址的口子不带地址")
        expectEqual(link("lyrimuse://debug/lyric-plugin-setting?id=com.example.lyrics&name=server&value=http%3A%2F%2F127.0.0.1%3A8765"),
                    .debug(.lyricPluginSetting(id: "com.example.lyrics", name: "server", value: "http://127.0.0.1:8765")), "debug: 填某个来源的一个设置项")
        expectEqual(link("lyrimuse://debug/lyric-plugin-setting?id=com.example.lyrics&name=token&clear=1"),
                    .debug(.lyricPluginSetting(id: "com.example.lyrics", name: "token", value: nil)), "debug: 清掉某个来源的一个设置项")
        expectEqual(link("lyrimuse://debug/lyric-plugin-setting?id=com.example.lyrics&name=token"), nil, "debug: 设置项不带内容也不带 clear 不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-setting?id=com.example.lyrics&name=token&value=x&clear=1"), nil, "debug: 设置项的内容和 clear 一起给不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-setting?id=com.example.lyrics&value=x"), nil, "debug: 设置项不带名字不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-setting?id=Not%20An%20Id&name=token&value=x"), nil, "debug: 设置项的插件 id 不合规不认")
        expectEqual(link("lyrimuse://debug/lyric-plugin-folder?id=com.example.lyrics&path=/Users/someone/Lyrics"),
                    .debug(.lyricPluginFolder(id: "com.example.lyrics", path: "/Users/someone/Lyrics")), "debug: 给某个来源选文件夹")
        expectEqual(link("lyrimuse://debug/lyric-plugin-folder?id=com.example.lyrics&clear=1"),
                    .debug(.lyricPluginFolder(id: "com.example.lyrics", path: nil)), "debug: 清掉某个来源选的文件夹")
        for bad in ["id=com.example.lyrics", "id=com.example.lyrics&path=relative/dir", "id=com.example.lyrics&path=/a&clear=1", "path=/a", "id=Not%20An%20Id&path=/a"] {
            expectEqual(link("lyrimuse://debug/lyric-plugin-folder?" + bad), nil, "debug: 选文件夹的参数不对不认(\(bad))")
        }
        expectEqual(link("lyrimuse://debug/lyric-plugin-add?file=/tmp/a.js&folder=/Users/someone/Lyrics"),
                    .debug(.lyricPluginAdd(file: "/tmp/a.js", result: nil, folder: "/Users/someone/Lyrics")), "debug: 添加面板带着选好的文件夹开")
        expectEqual(link("lyrimuse://debug/lyric-plugin-add?file=/tmp/a.js&folder=relative"),
                    .debug(.lyricPluginAdd(file: "/tmp/a.js", result: nil, folder: nil)), "debug: 添加面板的文件夹不是绝对路径当没给")
        expectEqual(link("lyrimuse://debug/lyrics-source-order?mode=priority"),
                    .debug(.lyricsSourceOrder(mode: "priority", move: nil, to: nil)), "debug: 匹配算法切到顺序优先")
        expectEqual(link("lyrimuse://debug/lyrics-source-order?move=plugin:com.example.lyrics&to=1"),
                    .debug(.lyricsSourceOrder(mode: nil, move: "plugin:com.example.lyrics", to: 1)), "debug: 把一个自定义歌词来源挪到顺序列表第一位")
        expectEqual(link("lyrimuse://debug/lyrics-source-order?mode=smart&move=player_local&to=3"),
                    .debug(.lyricsSourceOrder(mode: "smart", move: "player_local", to: 3)), "debug: 匹配算法和顺序一起给")
        expectEqual(link("lyrimuse://debug/lyrics-source-order"), nil, "debug: 顺序列表什么都不带不认")
        expectEqual(link("lyrimuse://debug/lyrics-source-order?mode=fastest"), nil, "debug: 匹配算法不认识的值不认")
        expectEqual(link("lyrimuse://debug/lyrics-source-order?move=qq"), nil, "debug: 挪动不带位置不认")
        expectEqual(link("lyrimuse://debug/lyrics-source-order?to=2"), nil, "debug: 只带位置不认")
        expectEqual(link("lyrimuse://debug/lyrics-source-order?move=qq&to=0"), nil, "debug: 位置从 1 起")
        expectEqual(link("lyrimuse://debug/word-format-switch?state=converting&format=qrc&done=30&total=100"),
                    .debug(.wordFormatSwitch(state: "converting", format: "qrc", done: 30, total: 100)), "debug: 逐字格式切换摆到改存中")
        expectEqual(link("lyrimuse://debug/word-format-switch?state=backup&done=-3"),
                    .debug(.wordFormatSwitch(state: "backup", format: nil, done: nil, total: nil)), "debug: 负数、缺的参数按没带")
        expectEqual(link("lyrimuse://debug/word-format-switch?state=finished&remove=yrc,qrc"),
                    .debug(.wordFormatSwitch(state: "finished", format: nil, done: nil, total: nil, removing: ["yrc", "qrc"])),
                    "debug: 逐字格式切换摆成删副本那一趟")
        expectEqual(link("lyrimuse://debug/word-format-switch"), nil, "debug: 逐字格式切换不带 state 不认")
        expectEqual(link("lyrimuse://debug/move-window?title=%E6%90%9C%E7%B4%A2&x=-200&y=-1200.5"),
                    .debug(.moveWindow(title: "搜索", x: -200, y: -1200.5)), "debug: 按标题挪窗口")
        expectEqual(link("lyrimuse://debug/move-window?title=a&x=1") == nil
                    && link("lyrimuse://debug/move-window?x=1&y=2") == nil, true, "debug: 挪窗口缺标题或坐标不认")
        expectEqual(link("lyrimuse://debug/move-window?title=a&x=1&y=2&w=520&h=600.5"),
                    .debug(.moveWindow(title: "a", x: 1, y: 2, width: 520, height: 600.5)), "debug: 挪窗口连大小一起改")
        expectEqual(link("lyrimuse://debug/move-window?title=a&x=1&y=2&w=0&h=nan"),
                    .debug(.moveWindow(title: "a", x: 1, y: 2)), "debug: 挪窗口的宽高不是正数当没带")
        expectEqual(link("lyrimuse://debug/window-appearance?title=%E8%AE%BE%E7%BD%AE&mode=dark"),
                    .debug(.windowAppearance(title: "设置", mode: "dark")), "debug: 按标题换一扇窗口的外观")
        expectEqual(link("lyrimuse://debug/window-appearance?title=a&mode=sepia") == nil
                    && link("lyrimuse://debug/window-appearance?mode=dark") == nil, true, "debug: 换外观缺标题或模式不认")
        expectEqual(link("lyrimuse://debug/window-scroll?title=%E8%AE%BE%E7%BD%AE&to=1"),
                    .debug(.windowScroll(title: "设置", to: 1)), "debug: 按标题把一扇窗口滚到底")
        expectEqual(link("lyrimuse://debug/window-scroll?title=a&to=0.25"),
                    .debug(.windowScroll(title: "a", to: 0.25)), "debug: 滚到中间按比例")
        expectEqual(link("lyrimuse://debug/window-scroll?title=a") == nil && link("lyrimuse://debug/window-scroll?to=1") == nil
                    && link("lyrimuse://debug/window-scroll?title=a&to=1.5") == nil && link("lyrimuse://debug/window-scroll?title=a&to=-0.1") == nil
                    && link("lyrimuse://debug/window-scroll?title=a&to=nan") == nil, true, "debug: 滚动缺标题、缺位置或位置不在 0…1 不认")
        expectEqual(link("lyrimuse://debug/overlay-layout?width=1270&line-change=0"),
                    .debug(.overlayLayout(width: 1270, lineChange: false)), "debug: 悬浮歌词宽度、换句动画一起设")
        expectEqual(link("lyrimuse://debug/overlay-layout?next-line=0.7"),
                    .debug(.overlayLayout(width: nil, lineChange: nil, nextLine: 0.7)), "debug: 只设下一句字号比例")
        expectEqual(link("lyrimuse://debug/overlay-layout?next-line=-1"), nil, "debug: 下一句字号比例不是正数不认")
        expectEqual(link("lyrimuse://debug/overlay-layout?overflow=scroll"),
                    .debug(.overlayLayout(width: nil, lineChange: nil, overflow: .scroll)), "debug: 只设长句换行 / 滚动")
        expectEqual(link("lyrimuse://debug/overlay-layout?overflow=marquee"), nil, "debug: 长句处理不认的值不认")
        expectEqual(link("lyrimuse://debug/overlay-layout?next-arrangement=alternate"),
                    .debug(.overlayLayout(width: nil, lineChange: nil, nextArrangement: .alternate)), "debug: 只设下一句排法")
        expectEqual(link("lyrimuse://debug/overlay-layout?next-arrangement=zigzag"), nil, "debug: 下一句排法不认的值不认")
        expectEqual([link("lyrimuse://debug/overlay-layout?show-next=0"), link("lyrimuse://debug/overlay-layout?show-next=1")],
                    [.debug(.overlayLayout(width: nil, lineChange: nil, showNext: false)),
                     .debug(.overlayLayout(width: nil, lineChange: nil, showNext: true))], "debug: 只开 / 关「下一句」")
        expectEqual(link("lyrimuse://debug/overlay-layout?show-next=maybe"), nil, "debug: 「下一句」开关认不出的值不认")
        expectEqual([link("lyrimuse://debug/overlay-layout?next-gap=-8"),
                     link("lyrimuse://debug/overlay-layout?romanization-gap=-4&translation-gap=-8&next-gap=20")],
                    [.debug(.overlayLayout(width: nil, lineChange: nil, nextGap: -8)),
                     .debug(.overlayLayout(width: nil, lineChange: nil, romanizationGap: -4, translationGap: -8, nextGap: 20))],
                    "debug: 「排版」三项间距可以单设、可以是负的")
        expectEqual(link("lyrimuse://debug/overlay-layout?next-gap=abc") == nil && link("lyrimuse://debug/overlay-layout?translation-gap=nan") == nil,
                    true, "debug: 间距不是有限数不认")
        expectEqual(link("lyrimuse://debug/overlay-layout?width=abc") == nil
                    && link("lyrimuse://debug/overlay-layout?width=-5") == nil
                    && link("lyrimuse://debug/overlay-layout") == nil, true, "debug: 宽度不是正数、什么都没带不认")
        expectEqual(link("lyrimuse://debug/japanese-reading?style=Kana"), .debug(.japaneseReading(.kana)),
                    "debug: 日语读音切到假名,大小写不敏感")
        expectEqual(link("lyrimuse://debug/japanese-reading?style=furigana") == nil
                    && link("lyrimuse://debug/japanese-reading") == nil, true, "debug: 认不出的样式、没带都不认")
        expectEqual(link("lyrimuse://debug/reading-position?position=Above"), .debug(.readingPosition(.above)),
                    "debug: 注音位置切到上方,大小写不敏感")
        expectEqual(link("lyrimuse://debug/reading-position?position=over") == nil
                    && link("lyrimuse://debug/reading-position") == nil, true, "debug: 注音位置认不出的值、没带都不认")
        expectEqual([link("lyrimuse://debug/overlay-karaoke?on=0"), link("lyrimuse://debug/overlay-karaoke?on=1")],
                    [.debug(.overlayKaraoke(false)), .debug(.overlayKaraoke(true))], "debug: 悬浮歌词卡拉OK效果开关")
        expectEqual(link("lyrimuse://debug/overlay-karaoke?on=maybe") == nil
                    && link("lyrimuse://debug/overlay-karaoke") == nil, true, "debug: 卡拉OK开关认不出的值、没带都不认")
        expectEqual(link("lyrimuse://debug/lyrics-window-controls?percent=135"), .debug(.lyricsWindowControls(percent: 135)),
                    "debug: 歌词窗口控件大小设成 135%")
        expectEqual(link("lyrimuse://debug/lyrics-window-controls?percent=150&draft=1"),
                    .debug(.lyricsWindowControls(percent: 150, draft: true)), "debug: 控件大小只给预览(同拖动途中)")
        expectEqual(link("lyrimuse://debug/lyrics-window-controls?percent=90") == nil
                    && link("lyrimuse://debug/lyrics-window-controls?percent=abc") == nil
                    && link("lyrimuse://debug/lyrics-window-controls") == nil, true, "debug: 控件大小越界、不是数、没带都不认")
        expectEqual([link("lyrimuse://debug/lyrics-window-title-size?percent=135"),
                     link("lyrimuse://debug/lyrics-window-title-size?percent=150&draft=1")],
                    [.debug(.lyricsWindowTitleSize(percent: 135)), .debug(.lyricsWindowTitleSize(percent: 150, draft: true))],
                    "debug: 歌词窗口歌名大小设成 135%;带 draft 只给预览(同拖动途中)")
        expectEqual(link("lyrimuse://debug/lyrics-window-title-size?percent=90") == nil
                    && link("lyrimuse://debug/lyrics-window-title-size?percent=205") == nil
                    && link("lyrimuse://debug/lyrics-window-title-size?percent=abc") == nil
                    && link("lyrimuse://debug/lyrics-window-title-size") == nil, true, "debug: 歌名大小越界、不是数、没带都不认")
        expectEqual(link("lyrimuse://debug/lyrics-window-typesetting?font-scale=120&line-spacing=-20&blur=0"),
                    .debug(.lyricsWindowTypesetting(values: [.fontScale: 120, .lineSpacing: -20, .blur: 0])),
                    "debug: 歌词窗口排版 / 景深按参数名设对应几项")
        expectEqual(link("lyrimuse://debug/lyrics-window-typesetting?romanization-size=60&translation-size=45&romanization-gap=5"
                         + "&translation-gap=-10&upcoming-dim=50&past-dim=150&draft=1"),
                    .debug(.lyricsWindowTypesetting(values: [.romanizationSize: 60, .translationSize: 45, .romanizationGap: 5,
                                                             .translationGap: -10, .upcomingDim: 50, .pastDim: 150], draft: true)),
                    "debug: 排版 / 景深带 draft 只给预览(同拖动途中)")
        expectEqual(link("lyrimuse://debug/lyrics-window-typesetting?font-scale=200") == nil
                    && link("lyrimuse://debug/lyrics-window-typesetting?blur=abc") == nil
                    && link("lyrimuse://debug/lyrics-window-typesetting?draft=1") == nil
                    && link("lyrimuse://debug/lyrics-window-typesetting") == nil, true, "debug: 排版 / 景深越界、不是数、一项都没带都不认")
        expectEqual(link("lyrimuse://debug/lyrics-window-sublines?romanization-font=PingFang%20SC&romanization-weight=light"
                         + "&romanization-color=ff6a00&translation-font=system&translation-weight=follow&translation-color=follow"),
                    .debug(.lyricsWindowSubLines(values: [.romanizationFont: "PingFang SC", .romanizationWeight: "light",
                                                          .romanizationColor: "#FF6A00FF",
                                                          .translationFont: LyricsWindowSubLineStyle.systemFontFamily,
                                                          .translationWeight: "", .translationColor: ""])),
                    "debug: 读音 / 译文的字体、粗细、颜色按参数名设对应几项,follow 是跟随正文")
        expectEqual(link("lyrimuse://debug/lyrics-window-sublines?translation-font=follow"),
                    .debug(.lyricsWindowSubLines(values: [.translationFont: ""])), "debug: 读音 / 译文只带一项")
        expectEqual(link("lyrimuse://debug/lyrics-window-sublines?romanization-weight=thin") == nil
                    && link("lyrimuse://debug/lyrics-window-sublines?translation-color=red") == nil
                    && link("lyrimuse://debug/lyrics-window-sublines?romanization-font=") == nil
                    && link("lyrimuse://debug/lyrics-window-sublines") == nil, true,
                    "debug: 读音 / 译文认不出来的粗细、颜色,空字体名,一项都没带都不认")
        expectEqual(link("lyrimuse://debug/lyrics-window-style?text-color=dark&mini-layout=list"),
                    .debug(.lyricsWindowStyle(textColor: .dark, miniLayout: .list)), "debug: 歌词窗口文字颜色档位、迷你歌词布局")
        expectEqual(link("lyrimuse://debug/lyrics-window-style?mini-layout=compact"),
                    .debug(.lyricsWindowStyle(textColor: nil, miniLayout: .twoLines)), "debug: 歌词窗口样式只带一项")
        expectEqual(link("lyrimuse://debug/lyrics-window-style?text-color=pink") == nil
                    && link("lyrimuse://debug/lyrics-window-style?text-color=light&mini-layout=grid") == nil
                    && link("lyrimuse://debug/lyrics-window-style") == nil, true, "debug: 歌词窗口样式认不出来、一项都没带都不认")
        expectEqual(link("lyrimuse://debug/lyrics-window-background?mode=solid&color=ffffff33"),
                    .debug(.lyricsWindowBackground(mode: .solid, color: "#FFFFFF33")), "debug: 歌词窗口背景档位和颜色")
        expectEqual(link("lyrimuse://debug/lyrics-window-background?color=7E5353"),
                    .debug(.lyricsWindowBackground(mode: nil, color: "#7E5353FF")), "debug: 歌词窗口背景只带颜色,不带不透明度按不透明")
        expectEqual(link("lyrimuse://debug/lyrics-window-background?mode=photo") == nil
                    && link("lyrimuse://debug/lyrics-window-background?mode=solid&color=red") == nil
                    && link("lyrimuse://debug/lyrics-window-background?color=follow") == nil
                    && link("lyrimuse://debug/lyrics-window-background") == nil, true, "debug: 歌词窗口背景认不出来、一项都没带都不认")
        expectEqual([link("lyrimuse://debug/wallpaper-luma?path=/tmp/a%20b.png&delay-ms=3000"),
                     link("lyrimuse://debug/wallpaper-luma?path=/tmp/a.png"), link("lyrimuse://debug/wallpaper-luma?off=1")],
                    [.debug(.wallpaperLuma(path: "/tmp/a b.png", delayMs: 3000)), .debug(.wallpaperLuma(path: "/tmp/a.png")),
                     .debug(.wallpaperLuma(path: nil))], "debug: 壁纸亮度换读测试图、可带延迟,off 换回真壁纸")
        expectEqual(link("lyrimuse://debug/wallpaper-luma?path=a.png") == nil
                    && link("lyrimuse://debug/wallpaper-luma?path=/tmp/a.png&delay-ms=-1") == nil
                    && link("lyrimuse://debug/wallpaper-luma?path=/tmp/a.png&delay-ms=60001") == nil
                    && link("lyrimuse://debug/wallpaper-luma?path=/tmp/a.png&delay-ms=x") == nil
                    && link("lyrimuse://debug/wallpaper-luma") == nil, true, "debug: 壁纸亮度相对路径、延迟越界或不是数、什么都没带都不认")
        expectEqual(link("lyrimuse://debug/lyrics-window-pointer?inside=1"), .debug(.lyricsWindowPointer(inside: true)),
                    "debug: 当作指针进了歌词窗口")
        expectEqual(link("lyrimuse://debug/lyrics-window-pointer?inside=0"), .debug(.lyricsWindowPointer(inside: false)),
                    "debug: 当作指针出了歌词窗口")
        expectEqual(link("lyrimuse://debug/lyrics-window-pointer?inside=maybe") == nil
                    && link("lyrimuse://debug/lyrics-window-pointer") == nil, true, "debug: 指针进出认不出、没带都不认")
        expectEqual(link("lyrimuse://debug/motion-cover"), .debug(.motionCover(on: nil)), "debug: 拨一下动态封面开关(同点控制条那一格)")
        expectEqual(link("lyrimuse://debug/motion-cover?on=0"), .debug(.motionCover(on: false)), "debug: 动态封面直接设成关")
        expectEqual(link("lyrimuse://debug/motion-cover?on=maybe"), nil, "debug: 动态封面开关认不出的取值不认")
        expectEqual(link("lyrimuse://debug/lyrics-window-action-menu?open=1"), .debug(.lyricsWindowActionMenu(open: true)),
                    "debug: 展开歌词窗口右下箭头菜单")
        expectEqual(link("lyrimuse://debug/lyrics-window-action-menu") == nil
                    && link("lyrimuse://debug/lyrics-window-action-menu?open=maybe") == nil, true, "debug: 箭头菜单开收没带、认不出都不认")
        expectEqual(link("lyrimuse://debug/lyrics-window-history?open=1"), .debug(.lyricsWindowHistory(open: true)),
                    "debug: 歌词窗口右栏切到播放记录")
        expectEqual(link("lyrimuse://debug/lyrics-window-history?open=0"), .debug(.lyricsWindowHistory(open: false)),
                    "debug: 歌词窗口右栏切回歌词")
        expectEqual(link("lyrimuse://debug/lyrics-window-history") == nil
                    && link("lyrimuse://debug/lyrics-window-history?open=maybe") == nil, true, "debug: 播放记录切换没带、认不出都不认")
        expectEqual(link("lyrimuse://debug/lyrics-window-charts?open=1&kind=artists&period=1month"),
                    .debug(.lyricsWindowCharts(open: true, kind: "artists", period: "1month")), "debug: 「你的常听」面板开到歌手榜近 30 天")
        expectEqual(link("lyrimuse://debug/lyrics-window-charts?open=0"), .debug(.lyricsWindowCharts(open: false, kind: nil, period: nil)),
                    "debug: 「你的常听」面板收起")
        expectEqual(link("lyrimuse://debug/lyrics-window-charts") == nil
                    && link("lyrimuse://debug/lyrics-window-charts?open=1&kind=songs") == nil
                    && link("lyrimuse://debug/lyrics-window-charts?open=1&period=week") == nil, true,
                    "debug: 「你的常听」没带 open、种类或时段认不出都不认")
        expectEqual(link("lyrimuse://debug/play-count-breakdown?uts=1796278608"), .debug(.playCountBreakdown(uts: 1_796_278_608)),
                    "debug: 按收听时刻弹出合并明细")
        expectEqual(link("lyrimuse://debug/play-count-breakdown?off=1"), .debug(.playCountBreakdown(uts: nil)),
                    "debug: 收起合并明细")
        expectEqual(link("lyrimuse://debug/play-count-breakdown") == nil
                    && link("lyrimuse://debug/play-count-breakdown?uts=abc") == nil
                    && link("lyrimuse://debug/play-count-breakdown?uts=0") == nil, true, "debug: 合并明细没带、认不出、非正数的时刻都不认")
        expectEqual(link("lyrimuse://debug/lyrics-window-traffic-hover?x=26&y=19.5"),
                    .debug(.lyricsWindowTrafficHover(x: 26, y: 19.5)), "debug: 当作指针停在红绿灯附近一点")
        expectEqual([link("lyrimuse://debug/lyrics-window-traffic-hover?off=1"),
                     link("lyrimuse://debug/lyrics-window-traffic-hover?legacy=1"),
                     link("lyrimuse://debug/lyrics-window-traffic-hover?legacy=0")],
                    [.debug(.lyricsWindowTrafficHoverOff), .debug(.lyricsWindowTrafficHoverLegacy(true)),
                     .debug(.lyricsWindowTrafficHoverLegacy(false))], "debug: 红绿灯模拟悬停离开、按默认位 / 当前位重挂")
        expectEqual(link("lyrimuse://debug/lyrics-window-traffic-hover?x=26") == nil
                    && link("lyrimuse://debug/lyrics-window-traffic-hover?x=nan&y=3") == nil
                    && link("lyrimuse://debug/lyrics-window-traffic-hover") == nil, true,
                    "debug: 红绿灯模拟悬停缺坐标、坐标不是有限数、什么都没带不认")
        expectEqual([link("lyrimuse://debug/lyrics-window-key?state=on"), link("lyrimuse://debug/lyrics-window-key?state=OFF"),
                     link("lyrimuse://debug/lyrics-window-key?state=auto")],
                    [.debug(.lyricsWindowKey(override: true)), .debug(.lyricsWindowKey(override: false)),
                     .debug(.lyricsWindowKey(override: nil))], "debug: 歌词窗口红绿灯当作是 / 不是 key、交还")
        expectEqual(link("lyrimuse://debug/lyrics-window-key?state=maybe") == nil
                    && link("lyrimuse://debug/lyrics-window-key") == nil, true, "debug: 歌词窗口 key 覆盖认不出的、没带都不认")
        expectEqual([link("lyrimuse://debug/lyrics-window-fullscreen?state=on"), link("lyrimuse://debug/lyrics-window-fullscreen?state=OFF")],
                    [.debug(.lyricsWindowFullScreen(on: true)), .debug(.lyricsWindowFullScreen(on: false))],
                    "debug: 歌词窗口进 / 出全屏")
        expectEqual(link("lyrimuse://debug/lyrics-window-fullscreen?state=auto") == nil
                    && link("lyrimuse://debug/lyrics-window-fullscreen") == nil, true, "debug: 歌词窗口全屏认不出的、没带都不认")
        expectEqual([link("lyrimuse://debug/lyrics-window-resize?width=900&height=640.5"), link("lyrimuse://debug/lyrics-window-resize?width=720"),
                     link("lyrimuse://debug/lyrics-window-resize")],
                    [.debug(.lyricsWindowResize(width: 900, height: 640.5)), .debug(.lyricsWindowResize(width: 720, height: nil)),
                     .debug(.lyricsWindowResize(width: nil, height: nil))],
                    "debug: 歌词窗口改尺寸 + 补发松手,没带的那一边不变、都不带只发松手")
        expectEqual(link("lyrimuse://debug/lyrics-window-resize?width=0") == nil && link("lyrimuse://debug/lyrics-window-resize?height=abc") == nil
                        && link("lyrimuse://debug/lyrics-window-resize?width=inf") == nil, true,
                    "debug: 歌词窗口改尺寸不认 0、负数、非数字")
        expectEqual([link("lyrimuse://debug/lyrics-window-preview?size=mini"), link("lyrimuse://debug/lyrics-window-preview?size=FULL")],
                    [.debug(.lyricsWindowPreview(mini: true)), .debug(.lyricsWindowPreview(mini: false))],
                    "debug: 设置页歌词窗口预览切迷你 / 完整尺寸")
        expectEqual(link("lyrimuse://debug/lyrics-window-preview?size=small") == nil
                    && link("lyrimuse://debug/lyrics-window-preview") == nil, true, "debug: 歌词窗口预览尺寸认不出的、没带都不认")
        expectEqual(link("lyrimuse://debug/rainbow?overlay=1"), .debug(.rainbow(overlay: true, notch: nil)), "debug: 只开悬浮歌词彩虹")
        expectEqual(link("lyrimuse://debug/rainbow?overlay=0&notch=1"), .debug(.rainbow(overlay: false, notch: true)),
                    "debug: 悬浮歌词、灵动岛彩虹一起设")
        expectEqual(link("lyrimuse://debug/rainbow?menubar=1"), .debug(.rainbow(overlay: nil, notch: nil, menuBar: true)),
                    "debug: 只开菜单栏彩虹")
        expectEqual(link("lyrimuse://debug/rainbow"), nil, "debug: 彩虹什么都没带不认")
        expectEqual(link("lyrimuse://debug/capture-hide?mini=1"), .debug(.captureHide(overlay: nil, notch: nil, mini: true)),
                    "debug: 只开迷你截屏时隐藏")
        expectEqual(link("lyrimuse://debug/capture-hide?overlay=0&notch=1&mini=0"),
                    .debug(.captureHide(overlay: false, notch: true, mini: false)), "debug: 三处截屏时隐藏一起设")
        expectEqual(link("lyrimuse://debug/capture-hide") == nil && link("lyrimuse://debug/capture-hide?mini=maybe") == nil, true,
                    "debug: 截屏时隐藏什么都没带、值认不出都不认")
        expectEqual(link("lyrimuse://debug/ad-hide?mini=1&notch=0"), .debug(.adHide(overlay: nil, notch: false, mini: true)),
                    "debug: 迷你广告时隐藏、灵动岛广告时收起一起设")
        expectEqual(link("lyrimuse://debug/ad-hide"), nil, "debug: 广告时隐藏什么都没带不认")
        expectEqual(link("lyrimuse://debug/no-lyrics-hide?overlay=0"), .debug(.noLyricsHide(overlay: false, notch: nil, mini: nil)),
                    "debug: 只关悬浮歌词纯音乐/无歌词时隐藏")
        expectEqual(link("lyrimuse://debug/no-lyrics-hide"), nil, "debug: 纯音乐/无歌词时隐藏什么都没带不认")
        expectEqual(link("lyrimuse://debug/no-lyrics-title?overlay=0"), .debug(.noLyricsTitle(overlay: false, menuBar: nil)),
                    "debug: 只关悬浮歌词无歌词时显示歌名")
        expectEqual(link("lyrimuse://debug/no-lyrics-title?overlay=1&menubar=0"), .debug(.noLyricsTitle(overlay: true, menuBar: false)),
                    "debug: 悬浮歌词、菜单栏无歌词时显示歌名一起设")
        expectEqual(link("lyrimuse://debug/no-lyrics-title"), nil, "debug: 无歌词时显示歌名什么都没带不认")
        expectEqual(link("lyrimuse://debug/overlay-text?opacity=0.4&color=Cover"),
                    .debug(.overlayText(opacity: 0.4, color: "cover")), "debug: 悬浮歌词文字不透明度和颜色来源一起设")
        expectEqual(link("lyrimuse://debug/overlay-text?color=custom"), .debug(.overlayText(opacity: nil, color: "custom")),
                    "debug: 只设文字颜色来源")
        expectEqual(link("lyrimuse://debug/overlay-text?color=accent"), nil, "debug: 文字颜色来源不认的值不认")
        expectEqual(link("lyrimuse://debug/overlay-text?opacity=0"), nil, "debug: 不透明度不是正数不认")
        expectEqual(link("lyrimuse://debug/overlay-text"), nil, "debug: 文字设置什么都没带不认")
        expectEqual(link("lyrimuse://debug/overlay-text?stroke=1&stroke-width=Thin"),
                    .debug(.overlayText(opacity: nil, color: nil, stroke: true, strokeWidth: .thin)), "debug: 开描边并设粗细")
        expectEqual(link("lyrimuse://debug/overlay-text?stroke-width=thick"),
                    .debug(.overlayText(opacity: nil, color: nil, stroke: nil, strokeWidth: .thick)), "debug: 只设描边粗细")
        expectEqual(link("lyrimuse://debug/overlay-text?stroke-width=bold"), nil, "debug: 描边粗细不认的值不认")
        // 描边开关不认的值静默丢掉、不让整条失效,跟别的布尔参数(如 no-lyrics-title 的 overlay)同一个口径。
        let badStroke = link("lyrimuse://debug/overlay-text?stroke=abc&stroke-width=thin")
        expectEqual([badStroke, link("lyrimuse://debug/no-lyrics-title?overlay=abc&menubar=0")],
                    [.debug(.overlayText(opacity: nil, color: nil, stroke: nil, strokeWidth: .thin)),
                     .debug(.noLyricsTitle(overlay: nil, menuBar: false))],
                    "debug: 描边开关不认的值静默忽略,别的参数照常生效")
        expectEqual(badStroke?.url(scheme: scheme)?.absoluteString, "\(scheme)://debug/overlay-text?stroke-width=thin",
                    "debug: 忽略掉的描边开关往返时不再出现")
        expectEqual(link("lyrimuse://debug/overlay-text?stroke=abc"), nil, "debug: 只带一个不认的描边开关,等于什么都没带")
        expectEqual([link("lyrimuse://debug/overlay-controls?show=1"), link("lyrimuse://debug/overlay-controls?hover=playPause&adjust=0"),
                     link("lyrimuse://debug/overlay-controls?favorite=On&notice=1"), link("lyrimuse://debug/overlay-controls?follow=1&theme=Paper-Card"),
                     link("lyrimuse://debug/overlay-controls?backdrop=Dark")],
                    [.debug(.overlayControls(.init(show: true))), .debug(.overlayControls(.init(hover: .playPause, adjust: false))),
                     .debug(.overlayControls(.init(favorite: .on, notice: true))), .debug(.overlayControls(.init(follow: true, theme: "paper-card"))),
                     .debug(.overlayControls(.init(backdrop: .dark)))],
                    "debug: 播放控制排当作悬停、点亮、弹提示,切跟随主题和内置主题")
        expectEqual([link("lyrimuse://debug/overlay-controls"), link("lyrimuse://debug/overlay-controls?hover=nope&show=1"),
                     link("lyrimuse://debug/overlay-controls?favorite=red"), link("lyrimuse://debug/overlay-controls?notice=0"),
                     link("lyrimuse://debug/overlay-controls?backdrop=blue&show=1")],
                    [nil, nil, nil, nil, nil], "debug: 播放控制排什么都没带、按钮或喜欢状态不认的不认")
        expectEqual([link("lyrimuse://debug/overlay-hover?at=Left"), link("lyrimuse://debug/overlay-hover?at=off&fade=1"),
                     link("lyrimuse://debug/overlay-hover?opacity=0")],
                    [.debug(.overlayHover(at: .left)), .debug(.overlayHover(at: .off, fade: true)), .debug(.overlayHover(at: nil, opacity: 0))],
                    "debug: 当作指针停在悬浮歌词的留白上、开悬停淡化;不透明度 0 有效")
        expectEqual([link("lyrimuse://debug/overlay-hover"), link("lyrimuse://debug/overlay-hover?at=middle&fade=1"),
                     link("lyrimuse://debug/overlay-hover?opacity=-1"), link("lyrimuse://debug/overlay-hover?opacity=nan")],
                    [nil, nil, nil, nil], "debug: 悬停淡化什么都没带、位置不认、不透明度是负数或不是数的不认")
        expectEqual([link("lyrimuse://debug/overlay-hover?at=controlsGap&keep=1"), link("lyrimuse://debug/overlay-hover?trigger=controlsonly"),
                     link("lyrimuse://debug/overlay-hover?at=text&trigger=lyricsAndControls")],
                    [.debug(.overlayHover(at: .controlsgap, keep: true)), .debug(.overlayHover(at: nil, trigger: .controlsOnly)),
                     .debug(.overlayHover(at: .text, trigger: .lyricsAndControls))],
                    "debug: 指针从上一个点移到两颗按钮之间、换播放控制触发区域")
        expectEqual([link("lyrimuse://debug/overlay-hover?keep=1"), link("lyrimuse://debug/overlay-hover?at=text&trigger=buttons")],
                    [nil, nil], "debug: 只带 keep、触发区域不认的不认")
        expectEqual([link("lyrimuse://debug/overlay-place?mode=bottomcenter"), link("lyrimuse://debug/overlay-place?screen=Next"),
                     link("lyrimuse://debug/overlay-place?mode=free&screen=next")],
                    [.debug(.overlayPlace(mode: .bottomCenter)), .debug(.overlayPlace(mode: nil, nextScreen: true)),
                     .debug(.overlayPlace(mode: .free, nextScreen: true))], "debug: 悬浮歌词换位置模式、搬到另一块屏")
        expectEqual([link("lyrimuse://debug/overlay-place"), link("lyrimuse://debug/overlay-place?mode=left"),
                     link("lyrimuse://debug/overlay-place?mode=free&screen=2")],
                    [nil, nil, nil], "debug: 换位置什么都没带、模式或屏幕不认的不认")
        expectEqual([link("lyrimuse://debug/overlay-drag?state=Begin"), link("lyrimuse://debug/overlay-drag?state=move&dx=12&dy=-40.5"),
                     link("lyrimuse://debug/overlay-drag?state=drop&dy=-90&pointer=0")],
                    [.debug(.overlayDrag(.begin)), .debug(.overlayDrag(.move, dx: 12, dy: -40.5)),
                     .debug(.overlayDrag(.drop, dy: -90, movesPointer: false))], "debug: 悬浮歌词当作正被拖着:开始、挪、松手")
        expectEqual([link("lyrimuse://debug/overlay-drag"), link("lyrimuse://debug/overlay-drag?state=hold"),
                     link("lyrimuse://debug/overlay-drag?state=move&dx=nan"), link("lyrimuse://debug/overlay-drag?state=move&dy=a")],
                    [nil, nil, nil, nil], "debug: 拖动没带哪一步、步子不认、位移不是数的不认")
        expectEqual(link("lyrimuse://debug/touchbar-display?color=Rainbow"), .debug(.touchBarDisplay(color: .rainbow)),
                    "debug: 触控栏歌词颜色切彩虹(大小写不敏感)")
        expectEqual(link("lyrimuse://debug/notch-lyrics-color?color=Custom&hex=ff8000"),
                    .debug(.notchLyricsColor(color: .custom, hex: "#FF8000FF")), "debug: 灵动岛歌词切自定义色,hex 补成 #RRGGBBAA")
        expectEqual(link("lyrimuse://debug/notch-lyrics-color?color=accent"), .debug(.notchLyricsColor(color: .accent, hex: nil)),
                    "debug: 灵动岛歌词只切档、不带颜色")
        expectEqual(link("lyrimuse://debug/notch-lyrics-color?color=accent&hex="), .debug(.notchLyricsColor(color: .accent, hex: "")),
                    "debug: hex 带空值 = 自定义色清回没选过")
        expectEqual([link("lyrimuse://debug/notch-lyrics-color?color=pink"), link("lyrimuse://debug/notch-lyrics-color"),
                     link("lyrimuse://debug/notch-lyrics-color?color=custom&hex=orange")], [nil, nil, nil],
                    "debug: 灵动岛歌词颜色认不出的档、没带档、hex 不对都不认")
        expectEqual([link("lyrimuse://debug/touchbar-typing?state=on"), link("lyrimuse://debug/touchbar-typing?state=OFF"),
                     link("lyrimuse://debug/touchbar-typing?state=auto")],
                    [.debug(.touchBarTyping(override: true)), .debug(.touchBarTyping(override: false)),
                     .debug(.touchBarTyping(override: nil))], "debug: 触控栏当作在 / 不在输入框里、交还")
        expectEqual([link("lyrimuse://debug/touchbar-front-app?bundle=com.colliderli.iina"), link("lyrimuse://debug/touchbar-front-app?bundle=AUTO"),
                     link("lyrimuse://debug/touchbar-front-app"), link("lyrimuse://debug/touchbar-front-app?bundle=")],
                    [.debug(.touchBarFrontApp(override: "com.colliderli.iina")), .debug(.touchBarFrontApp(override: nil)), nil, nil],
                    "debug: 触控栏把前台当作某个 App、交还,没带不认")
        expectEqual([link("lyrimuse://debug/touchbar-collapse-apps?bundles=a.b,c.d"), link("lyrimuse://debug/touchbar-collapse-apps?bundles="),
                     link("lyrimuse://debug/touchbar-collapse-apps"), link("lyrimuse://debug/touchbar-collapse-apps?bundles=a.b,")],
                    [.debug(.touchBarCollapseApps(bundles: ["a.b", "c.d"])), .debug(.touchBarCollapseApps(bundles: [])), nil, nil],
                    "debug: 触控栏指定 App 名单整份换掉、清空,没带和带空项不认")
        expectEqual([link("lyrimuse://debug/touchbar-pause-collapse?delay=20"), link("lyrimuse://debug/touchbar-pause-collapse?delay=60&on=1"),
                     link("lyrimuse://debug/touchbar-pause-collapse?on=0")],
                    [.debug(.touchBarPauseCollapse(on: nil, delaySecs: 20)), .debug(.touchBarPauseCollapse(on: true, delaySecs: 60)),
                     .debug(.touchBarPauseCollapse(on: false, delaySecs: nil))], "debug: 触控栏暂停多久收起、暂停收起开关")
        expectEqual([link("lyrimuse://debug/touchbar-hide-collapse?on=1"), link("lyrimuse://debug/touchbar-hide-collapse?on=0")],
                    [.debug(.touchBarHideCollapseKey(on: true)), .debug(.touchBarHideCollapseKey(on: false))],
                    "debug: 触控栏隐藏收起键开关")
        expectEqual([link("lyrimuse://debug/touchbar-hide-collapse"), link("lyrimuse://debug/touchbar-hide-collapse?on=maybe")],
                    [nil, nil], "debug: 触控栏隐藏收起键缺 on 或 on 认不出时不认")
        expectEqual([link("lyrimuse://debug/touchbar-pause-collapse"), link("lyrimuse://debug/touchbar-pause-collapse?delay=15"),
                     link("lyrimuse://debug/touchbar-pause-collapse?delay=abc&on=1"), link("lyrimuse://debug/touchbar-pause-collapse?on=maybe")],
                    [nil, nil, nil, nil], "debug: 暂停多久收起两项都没带、秒数不在档里或认不出都不认")
        expectEqual(["offer=on", "offer=OFF", "offer=auto", "on=1", "on=0", "act=dismiss", "act=again", "notice=system-off",
                     "notice=dismissed", "notice=needs-window", "notice=overlap", "notice=auto"]
                        .map { link("lyrimuse://debug/live-activity?" + $0) },
                    [.debug(.liveActivity(.offer(true))), .debug(.liveActivity(.offer(false))), .debug(.liveActivity(.offer(nil))),
                     .debug(.liveActivity(.enabled(true))), .debug(.liveActivity(.enabled(false))), .debug(.liveActivity(.dismiss)),
                     .debug(.liveActivity(.showAgain)), .debug(.liveActivity(.notice(.systemOff))), .debug(.liveActivity(.notice(.dismissed))),
                     .debug(.liveActivity(.notice(.needsWindow))), .debug(.liveActivity(.notice(.overlap))),
                     .debug(.liveActivity(.notice(nil)))], "debug: 实时活动给不给用、开关、手动关掉、重新显示、固定提示")
        expectEqual(["card=list", "lines=7", "pill=wide", "pill-width=80"].map { link("lyrimuse://debug/live-activity?" + $0) },
                    [.debug(.liveActivity(.card(.list))), .debug(.liveActivity(.lines(7))), .debug(.liveActivity(.pill(.init(style: .wide)))),
                     .debug(.liveActivity(.pillWidth(80)))],
                    "debug: 实时活动换样式、行数、胶囊、胶囊宽度")
        expectEqual(["pill=cover-wave", "wave=0", "wave=3", "wave=auto"].map { link("lyrimuse://debug/live-activity?" + $0) },
                    [.debug(.liveActivity(.pill(LiveActivityPillPreset.native.sides))), .debug(.liveActivity(.wave(0))), .debug(.liveActivity(.wave(3))), .debug(.liveActivity(.wave(nil)))],
                    "debug: 实时活动胶囊自选左右、音浪层数")
        expectEqual(["", "?offer=maybe", "?on=yes", "?act=start", "?notice=none", "?offer=on&on=1", "?card=x", "?lines=4", "?pill=x", "?pill-width=0", "?pill-width=119", "?pill-width=a", "?pill=cover-cover", "?wave=4", "?wave=x",
                     "?pill=wide&pill-width=80", "?card=list&lines=3"]
                        .map { link("lyrimuse://debug/live-activity" + $0) }.allSatisfy { $0 == nil }, true,
                    "debug: 实时活动没带、认不出、一次带两项都不认")
        expectEqual(["on=1", "on=0", "dock=1", "dock=0", "low-power=on", "low-power=OFF", "low-power=auto", "render=1"]
                        .map { link("lyrimuse://debug/dock-progress?" + $0) },
                    [.debug(.dockProgress(.enabled(true))), .debug(.dockProgress(.enabled(false))), .debug(.dockProgress(.showInDock(true))),
                     .debug(.dockProgress(.showInDock(false))), .debug(.dockProgress(.lowPower(true))), .debug(.dockProgress(.lowPower(false))),
                     .debug(.dockProgress(.lowPower(nil))), .debug(.dockProgress(.render))], "debug: Dock 图标播放进度的开关、Dock 显示、低电量、画成图")
        expectEqual(["", "?on=yes", "?dock=2", "?low-power=maybe", "?render=0", "?on=1&dock=1"]
                        .map { link("lyrimuse://debug/dock-progress" + $0) }.allSatisfy { $0 == nil }, true,
                    "debug: Dock 图标播放进度没带、认不出、一次带两项都不认")
        expectEqual([link("lyrimuse://debug/touchbar-playing?state=on"), link("lyrimuse://debug/touchbar-playing?state=OFF"),
                     link("lyrimuse://debug/touchbar-playing?state=auto"), link("lyrimuse://debug/touchbar-playing"),
                     link("lyrimuse://debug/touchbar-playing?state=paused")],
                    [.debug(.touchBarPlaying(override: true)), .debug(.touchBarPlaying(override: false)),
                     .debug(.touchBarPlaying(override: nil)), nil, nil], "debug: 触控栏自动展开 / 收起当作在放 / 停了、交还;认不出的不认")
        expectEqual([link("lyrimuse://debug/touchbar-more?page=more"), link("lyrimuse://debug/touchbar-more?page=More&items=all"),
                     link("lyrimuse://debug/touchbar-more?page=lyrics"), link("lyrimuse://debug/touchbar-more?page=lyrics&items=all")],
                    [.debug(.touchBarMorePage(open: true, allItems: false)), .debug(.touchBarMorePage(open: true, allItems: true)),
                     .debug(.touchBarMorePage(open: false, allItems: false)), .debug(.touchBarMorePage(open: false, allItems: false))],
                    "debug: 触控栏换到「更多」页(可七项全放)/ 回到歌词页")
        expectEqual([link("lyrimuse://debug/touchbar-more"), link("lyrimuse://debug/touchbar-more?page=settings"),
                     link("lyrimuse://debug/touchbar-more?page=more&items=some")], [nil, nil, nil],
                    "debug: 触控栏换页没带页、认不出的页或 items 都不认")
        expectEqual([link("lyrimuse://debug/touchbar-more-layout?width=621"), link("lyrimuse://debug/touchbar-more-layout?width=621,%20940.5")],
                    [.debug(.touchBarMoreLayout(widths: [621])), .debug(.touchBarMoreLayout(widths: [621, 940.5]))],
                    "debug: 「更多」页离屏排版,一个或几个宽")
        expectEqual([link("lyrimuse://debug/touchbar-more-layout"), link("lyrimuse://debug/touchbar-more-layout?width=abc"),
                     link("lyrimuse://debug/touchbar-more-layout?width=50"), link("lyrimuse://debug/touchbar-more-layout?width=600,700,800,900,1000"),
                     link("lyrimuse://debug/touchbar-more-layout?width=621,")], [nil, nil, nil, nil, nil],
                    "debug: 「更多」页离屏排版没带宽、认不出、超出范围、多于 4 个、带空项都不认")
        expectEqual(link("lyrimuse://debug/touchbar-typing?state=maybe") == nil
                    && link("lyrimuse://debug/touchbar-typing") == nil, true, "debug: 触控栏输入状态认不出的、没带都不认")
        expectEqual([link("lyrimuse://debug/manager-visibility?state=hidden"), link("lyrimuse://debug/manager-visibility?state=Visible"),
                     link("lyrimuse://debug/manager-visibility?state=auto")],
                    [.debug(.managerVisibility(override: false)), .debug(.managerVisibility(override: true)),
                     .debug(.managerVisibility(override: nil))], "debug: 歌词管理当作挡住 / 露出来 / 交还")
        expectEqual([link("lyrimuse://debug/screen-lock?state=locked"), link("lyrimuse://debug/screen-lock?state=Unlocked")],
                    [.debug(.screenLock(locked: true)), .debug(.screenLock(locked: false))], "debug: 验证窗口当作锁屏 / 解锁")
        expectEqual([link("lyrimuse://debug/screen-lock?state=auto"), link("lyrimuse://debug/screen-lock")], [nil, nil],
                    "debug: 锁屏模拟认不出的、没带都不认")
        expectEqual(["on=1", "on=0", "download=1", "reveal=1", "", "on=x", "reveal=0"].map { link("lyrimuse://debug/transcript-follow?" + $0) },
                    [.debug(.transcriptFollow(on: true, download: false)), .debug(.transcriptFollow(on: false, download: false)),
                     .debug(.transcriptFollow(on: nil, download: true)), .debug(.transcriptFollowReveal), nil, nil, nil], "debug: 文字稿跟随声音")
        expectEqual(["act=listen", "act=Undo", "act=auto-on", "act=auto-off", "act=auto", ""].map { link("lyrimuse://debug/song-align?" + $0) },
                    [.debug(.songAlign(.listen)), .debug(.songAlign(.undo)), .debug(.songAlign(.auto(true))), .debug(.songAlign(.auto(false))), nil, nil],
                    "debug: 听声音对齐歌词")
        expectEqual(["state=locked", "state=Locked&seconds=5", "state=unlocked", "state=auto"].map { link("lyrimuse://debug/lock-veil?" + $0) },
                    [.debug(.lockVeil(.locked, seconds: nil)), .debug(.lockVeil(.locked, seconds: 5)), .debug(.lockVeil(.unlocked, seconds: nil)),
                     .debug(.lockVeil(.system, seconds: nil))], "debug: 悬浮歌词、灵动岛当作锁屏盖住 / 掀开、交还")
        expectEqual(["", "state=real", "state=locked&seconds=0", "state=locked&seconds=121", "state=locked&seconds=x", "state=unlocked&seconds=5",
                     "state=auto&seconds=5"].map { link("lyrimuse://debug/lock-veil?" + $0) }.allSatisfy { $0 == nil }, true,
                    "debug: 锁屏盖住没带状态、认不出、秒数越界、掀开和交还还带秒数都不认")
        expectEqual([link("lyrimuse://debug/screen-hidden?state=hidden&seconds=20"), link("lyrimuse://debug/screen-hidden?state=Hidden"),
                     link("lyrimuse://debug/screen-hidden?state=auto")],
                    [.debug(.screenHidden(seconds: 20)), .debug(.screenHidden(seconds: 60)), .debug(.screenHidden(seconds: nil))],
                    "debug: 整个 App 当作屏幕看不见,不带秒数是 60 秒;交还")
        expectEqual([link("lyrimuse://debug/screen-hidden?state=visible&seconds=20"), link("lyrimuse://debug/screen-hidden?state=Visible"),
                     link("lyrimuse://debug/screen-hidden?state=visible&seconds=601"), link("lyrimuse://debug/screen-hidden?state=visible&seconds=x")],
                    [.debug(.screenVisible(seconds: 20)), .debug(.screenVisible(seconds: 60)), nil, nil],
                    "debug: 锁着屏当作看得见,秒数规则跟当作看不见一样,一定会到点")
        expectEqual(["state=hidden&seconds=0", "state=hidden&seconds=601", "state=hidden&seconds=x", "state=auto&seconds=5", "state=locked", "seconds=5"]
                        .map { link("lyrimuse://debug/screen-hidden?" + $0) }.allSatisfy { $0 == nil }, true,
                    "debug: 当作看不见:秒数越界 / 不是整数、交还还带秒数、状态认不出或没带都不认")
        expectEqual([link("lyrimuse://debug/notch-lock-screen?state=locked&session=Locked"),
                     link("lyrimuse://debug/notch-lock-screen?session=unlocked"),
                     link("lyrimuse://debug/notch-lock-screen?state=AUTO&session=real"),
                     link("lyrimuse://debug/notch-lock-screen?state=unlocked")],
                    [.debug(.notchLockScreen(state: .locked, session: .locked)), .debug(.notchLockScreen(state: nil, session: .unlocked)),
                     .debug(.notchLockScreen(state: .system, session: .system)), .debug(.notchLockScreen(state: .unlocked, session: nil))],
                    "debug: 灵动岛锁屏那份当作锁屏 / 解锁、会话读数换掉、交还,没带的那项不动")
        expectEqual([link("lyrimuse://debug/notch-lock-screen"), link("lyrimuse://debug/notch-lock-screen?state=real"),
                     link("lyrimuse://debug/notch-lock-screen?session=auto"), link("lyrimuse://debug/notch-lock-screen?state=locked&session=maybe")],
                    [nil, nil, nil, nil], "debug: 灵动岛锁屏模拟一项都没带、取值认不出(state 交还写 auto、session 交还写 real)都不认")
        let presenterSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/NotchLockScreenPresenter.swift"), encoding: .utf8)) ?? ""
        let debugLinks = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/DebugDeepLinks.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(debugLinks, "WindowSurfaceState.setDebugScreenLocked(locked)")
                    && sourceHas(sourceBody("private static func restore()", in: debugLinks), "ScreenLockVeil.shared.setDebug(locked: nil)\nWindowSurfaceState.setDebugScreenLocked(false)\nScreenVisibility.shared.setDebugHidden(seconds: nil)")
                    && sourceHas(sourceBody("private static func restore()", in: debugLinks),
                                 "if NotchLyricsWindowController.debugSurfaceVisible != nil { NotchLyricsWindowController.setDebugSurfaceVisible(nil) }")
                    && sourceHas(debugLinks, "\"previews\": LyricsPreviewDebugState.snapshot,"), true,
                    "debug: 锁屏模拟走 WindowSurfaceState、restore 解掉;debug/state 带各份预览的当前句和跟随(11 章决策 188)")
        expectEqual(sourceHas(debugLinks, "case let .notchLockScreen(state, session):\n NotchLockScreenPresenter.setDebug(state: state, session: session)")
                    && sourceHas(sourceBody("private static func restore()", in: debugLinks),
                                 "if NotchLockScreenPresenter.hasDebugOverride { NotchLockScreenPresenter.setDebug(state: .system, session: .system) }")
                    && sourceHas(debugLinks, "\"notchLockScreen\": NotchLockScreenPresenter.debugState,")
                    && sourceHas(presenterSource, "static var hasDebugOverride: Bool { debugLocked != nil || debugSession != nil }")
                    && sourceHas(sourceBody("static var debugState: [String: Any] {", in: presenterSource),
                                 "[\"presenting\": isPresenting, \"shownScreenID\": shownScreenID ?? NSNull(), \"unlockPolling\": unlockPoll != nil,\n \"readInFlight\": sessionReads.isInFlight,"),
                    true, "debug: 灵动岛锁屏模拟交给 presenter、restore 交还;debug/state 带 notchLockScreen(露没露、轮询、后台读在不在飞)")
        expectEqual(sourceHas(debugLinks, "PlayerInstalledVersions.shared.applyOverride(id: id, version: version)")
                    && !debugLinks.contains("playerVersionOverrideNotification"), true,
                    "debug: player-version 直接调单例,页面没开过也生效(不再靠通知)")
        expectEqual(link("lyrimuse://debug/manager-instrumental?key=a%7Cb%7Cc&on=1"), .debug(.managerInstrumental(key: "a|b|c", on: true)),
                    "debug: 歌词管理把一条标成纯音乐")
        expectEqual(link("lyrimuse://debug/manager-instrumental?on=1") == nil && link("lyrimuse://debug/manager-instrumental?key=a%7Cb%7Cc") == nil,
                    true, "debug: 歌词管理标纯音乐没带 key 或 on 不认")
        expectEqual(link("lyrimuse://debug/external-edit?key=a%7Cb%7Cc"), .debug(.externalEdit(key: "a|b|c")),
                    "debug: 给一条开外部编辑、不启动编辑器")
        expectEqual(link("lyrimuse://debug/external-edit") == nil && link("lyrimuse://debug/external-edit?key=") == nil,
                    true, "debug: 外部编辑没带 key 不认")
        expectEqual([link("lyrimuse://debug/manager-list?op=search%3Ajay"), link("lyrimuse://debug/main-thread-gaps?on=1"),
                     link("lyrimuse://debug/main-thread-gaps?on=0"), link("lyrimuse://debug/main-thread-gaps?on=1&min=30"),
                     link("lyrimuse://debug/main-thread-gaps?on=1&min=0")],
                    [.debug(.managerList(op: "search:jay")), .debug(.mainThreadGaps(on: true)), .debug(.mainThreadGaps(on: false)),
                     .debug(.mainThreadGaps(on: true, minMs: 30)), .debug(.mainThreadGaps(on: true))],
                    "debug: 歌词管理列表动作、主线程心跳")
        expectEqual([link("lyrimuse://debug/preview-click"), link("lyrimuse://debug/preview-click?delay=200&dy=-30"),
                     link("lyrimuse://debug/preview-click?dy=40")],
                    [.debug(.previewClick(delayMs: 150, dy: 0)), .debug(.previewClick(delayMs: 200, dy: -30)),
                     .debug(.previewClick(delayMs: 150, dy: 40))], "debug: 预览换句滑动途中点一下时间按钮,默认 150 毫秒、正中")
        expectEqual([link("lyrimuse://debug/preview-click?delay=2001"), link("lyrimuse://debug/preview-click?delay=-1"),
                     link("lyrimuse://debug/preview-click?delay=x"), link("lyrimuse://debug/preview-click?dy=1.5")],
                    [nil, nil, nil, nil], "debug: 预览点击的延时超出 0~2000、不是整数,纵向偏移不是整数都不认")
        expectEqual(link("lyrimuse://debug/manager-list") == nil && link("lyrimuse://debug/manager-list?op=") == nil
                    && link("lyrimuse://debug/main-thread-gaps") == nil, true, "debug: 列表动作没带 op、心跳没带 on 不认")
        expectEqual([link("lyrimuse://debug/main-thread-stall?seconds=7"), link("lyrimuse://debug/main-thread-stall?seconds=6.5&throttle=locked"),
                     link("lyrimuse://debug/main-thread-stall?seconds=12&throttle=low_priority"),
                     link("lyrimuse://debug/main-thread-stall?seconds=8&throttle=none")],
                    [.debug(.mainThreadStall(seconds: 7, throttle: nil)), .debug(.mainThreadStall(seconds: 6.5, throttle: "locked")),
                     .debug(.mainThreadStall(seconds: 12, throttle: "low_priority")), .debug(.mainThreadStall(seconds: 8, throttle: "none"))],
                    "debug: 让主线程停几秒,可带节流读数(none 当作没被压着)")
        expectEqual([link("lyrimuse://debug/main-thread-stall"), link("lyrimuse://debug/main-thread-stall?seconds=0"),
                     link("lyrimuse://debug/main-thread-stall?seconds=13"), link("lyrimuse://debug/main-thread-stall?seconds=5&throttle=asleep")],
                    [nil, nil, nil, nil], "debug: 主线程停顿没带秒数、超过上限、节流读数认不出都不认")
        expectEqual([link("lyrimuse://debug/main-thread-stall?seconds=7&busy=1"), link("lyrimuse://debug/main-thread-stall?seconds=7&busy=0"),
                     link("lyrimuse://debug/main-thread-stall?seconds=7&busy=maybe")],
                    [.debug(.mainThreadStall(seconds: 7, throttle: nil, busy: true)), .debug(.mainThreadStall(seconds: 7, throttle: nil)), nil],
                    "debug: 主线程停顿可选空转着停(busy=1),认不出的不认")
        expectEqual([link("lyrimuse://debug/main-thread-stall?seconds=12&lock=1&unrecovered=1"),
                     link("lyrimuse://debug/main-thread-stall?seconds=7&lock=1"), link("lyrimuse://debug/main-thread-stall?seconds=7&unrecovered=x")],
                    [.debug(.mainThreadStall(seconds: 12, throttle: nil, lock: true, unrecovered: true)),
                     .debug(.mainThreadStall(seconds: 7, throttle: nil, lock: true)), nil],
                    "debug: 主线程停顿可选等锁停(lock=1)、停完概况留成没恢复(unrecovered=1),认不出的不认")
        expectEqual(link("lyrimuse://debug/manager-visibility?state=on") == nil
                    && link("lyrimuse://debug/manager-visibility") == nil, true, "debug: 歌词管理可见性认不出的、没带都不认")
        expectEqual([link("lyrimuse://debug/settings-visibility?state=hidden"), link("lyrimuse://debug/settings-visibility?state=Visible"),
                     link("lyrimuse://debug/settings-visibility?state=auto")],
                    [.debug(.settingsVisibility(override: false)), .debug(.settingsVisibility(override: true)),
                     .debug(.settingsVisibility(override: nil))], "debug: 设置窗口当作挡住 / 露出来 / 交还")
        expectEqual([link("lyrimuse://debug/seasonal?christmas=on"), link("lyrimuse://debug/seasonal?christmas=Off"),
                     link("lyrimuse://debug/seasonal?christmas=1"), link("lyrimuse://debug/seasonal?christmas=0"),
                     link("lyrimuse://debug/seasonal?christmas=auto"), link("lyrimuse://debug/seasonal?burst=1")],
                    [.debug(.seasonalChristmas(override: true)), .debug(.seasonalChristmas(override: false)),
                     .debug(.seasonalChristmas(override: true)), .debug(.seasonalChristmas(override: false)),
                     .debug(.seasonalChristmas(override: nil)), .debug(.seasonalBurst)],
                    "debug: 圣诞彩蛋强制开 / 关 / 交还日期,来一阵")
        expectEqual([link("lyrimuse://debug/seasonal"), link("lyrimuse://debug/seasonal?christmas=maybe"),
                     link("lyrimuse://debug/seasonal?burst=0")],
                    [nil, nil, nil], "debug: 圣诞彩蛋没带、认不出的不认")
        expectEqual([link("lyrimuse://debug/seasonal?festival=christmas"), link("lyrimuse://debug/seasonal?festival=NewYear"),
                     link("lyrimuse://debug/seasonal?festival=springfestival"), link("lyrimuse://debug/seasonal?festival=none"),
                     link("lyrimuse://debug/seasonal?festival=auto"), link("lyrimuse://debug/seasonal?festival=valentine"),
                     link("lyrimuse://debug/seasonal?festival=Halloween"), link("lyrimuse://debug/seasonal?festival=aprilfools"),
                     link("lyrimuse://debug/seasonal?festival=AprilFools")],
                    [.debug(.seasonalFestival(override: .festival(.christmas))), .debug(.seasonalFestival(override: .festival(.newYear))),
                     .debug(.seasonalFestival(override: .festival(.springFestival))), .debug(.seasonalFestival(override: .off)),
                     .debug(.seasonalFestival(override: nil)), .debug(.seasonalFestival(override: .festival(.valentine))),
                     .debug(.seasonalFestival(override: .festival(.halloween))),
                     .debug(.seasonalFestival(override: .festival(.aprilFools))), .debug(.seasonalFestival(override: .festival(.aprilFools)))],
                    "debug: 节日彩蛋强制圣诞 / 元旦 / 春节 / 哪个都不是 / 交还日期 / 情人节 / 万圣节 / 愚人节(大小写不敏感)")
        expectEqual([link("lyrimuse://debug/seasonal?festival=easter"), link("lyrimuse://debug/seasonal?festival="),
                     link("lyrimuse://debug/seasonal?festival=maybe&christmas=on")],
                    [nil, nil, nil], "debug: 节日彩蛋认不出的节日不认,带了 festival 就不再看 christmas")
        expectEqual([link("lyrimuse://debug/seasonal?festival=midautumn"), link("lyrimuse://debug/seasonal?festival=WorldMusicDay"),
                     link("lyrimuse://debug/seasonal?burst=gold"), link("lyrimuse://debug/seasonal?burst=Gold")],
                    [.debug(.seasonalFestival(override: .festival(.midAutumn))),
                     .debug(.seasonalFestival(override: .festival(.worldMusicDay))),
                     .debug(.seasonalGoldenBurst), .debug(.seasonalGoldenBurst)],
                    "debug: 节日彩蛋强制中秋 / 世界音乐日,直接来一阵金色版(大小写不敏感)")
        expectEqual([link("lyrimuse://debug/seasonal?ornament=click"), link("lyrimuse://debug/seasonal?ornament=Reduced"),
                     link("lyrimuse://debug/seasonal?ornament=hover"), link("lyrimuse://debug/seasonal?ornament=leave"),
                     link("lyrimuse://debug/seasonal?ornament=compact"), link("lyrimuse://debug/seasonal?ornament=hidden"),
                     link("lyrimuse://debug/seasonal?ornament=auto"), link("lyrimuse://debug/seasonal?ornament=drag"), link("lyrimuse://debug/seasonal?ornament=")],
                    [.debug(.seasonalOrnament(.click)), .debug(.seasonalOrnament(.reduced)), .debug(.seasonalOrnament(.hover)),
                     .debug(.seasonalOrnament(.leave)), .debug(.seasonalOrnament(.compact)), .debug(.seasonalOrnament(.hidden)),
                     .debug(.seasonalOrnament(.auto)), nil, nil],
                    "debug: 侧栏摆件当作点一下 / 按减弱动态效果点 / 指针移上去 / 移开 / 强制哪一档 / 交还,认不出的不认")
        expectEqual([link("lyrimuse://debug/seasonal?pile=100"), link("lyrimuse://debug/seasonal?pile=0"), link("lyrimuse://debug/seasonal?pile=Auto"),
                     link("lyrimuse://debug/seasonal?pile=shake"), link("lyrimuse://debug/seasonal?pile=101"), link("lyrimuse://debug/seasonal?pile=-1"),
                     link("lyrimuse://debug/seasonal?pile=full"), link("lyrimuse://debug/seasonal?pile=")],
                    [.debug(.seasonalPile(.thickness(100))), .debug(.seasonalPile(.thickness(0))), .debug(.seasonalPile(.auto)), .debug(.seasonalPile(.shake)),
                     nil, nil, nil, nil],
                    "debug: 卡片堆积定死在百分之几 / 从头自己长 / 抖落一遍,超出 0～100 和认不出的不认")
        expectEqual([link("lyrimuse://confetti"), link("lyrimuse://confetti/"), link("lyrimuse://Confetti"),
                     link("lyrimuse://confetti/more")],
                    [.confetti, .confetti, .confetti, nil], "灵动岛彩蛋: confetti 不带路径才认")
        expectEqual(LyrimuseDeepLink.easterEggHosts, ["confetti"], "灵动岛彩蛋: 彩蛋链接只有 confetti,不写进对外文档")
        expectEqual([link("lyrimuse://debug/engine-alive?state=absent"), link("lyrimuse://debug/engine-alive?state=Present"),
                     link("lyrimuse://debug/engine-alive?state=auto")],
                    [.debug(.engineAlive(override: false)), .debug(.engineAlive(override: true)),
                     .debug(.engineAlive(override: nil))], "debug: 歌词引擎常驻进程当作不在 / 在 / 交还")
        expectEqual([link("lyrimuse://debug/discord-desktop?as=not-installed&delay-ms=3000&presence=1"),
                     link("lyrimuse://debug/discord-desktop?as=Not-Running"), link("lyrimuse://debug/discord-desktop?off=1&presence=0")],
                    [.debug(.discordDesktop(as: .notInstalled, delayMs: 3000, presence: true)), .debug(.discordDesktop(as: .notRunning)),
                     .debug(.discordDesktop(as: nil, presence: false))], "debug: Discord 桌面版当作没装 / 没开,可带延迟和开关,off 交还")
        expectEqual(link("lyrimuse://debug/discord-desktop?as=connecting") == nil
                    && link("lyrimuse://debug/discord-desktop?as=not-running&delay-ms=10001") == nil
                    && link("lyrimuse://debug/discord-desktop?as=not-running&presence=maybe") == nil
                    && link("lyrimuse://debug/discord-desktop") == nil, true, "debug: Discord 桌面版认不出的档、延迟越界、开关认不出、什么都没带都不认")
        expectEqual(link("lyrimuse://debug/engine-restart"), .debug(.engineRestart), "debug: 重启歌词引擎")
        expectEqual([link("lyrimuse://debug/apply-status?do=retry"), link("lyrimuse://debug/apply-status?do=Dismiss"), link("lyrimuse://debug/apply-status")],
                    [.debug(.applyStatus(retry: true)), .debug(.applyStatus(retry: false)), nil], "debug: 保存失败提示的重试 / 关闭,没带动作不认")
        expectEqual(link("lyrimuse://debug/engine-alive?state=down") == nil
                    && link("lyrimuse://debug/engine-alive") == nil, true, "debug: 引擎在不在认不出的、没带都不认")
        expectEqual([link("lyrimuse://debug/controls-withheld?state=on"), link("lyrimuse://debug/controls-withheld?state=OFF"),
                     link("lyrimuse://debug/controls-withheld?state=auto"), link("lyrimuse://debug/controls-withheld?state=1"),
                     link("lyrimuse://debug/controls-withheld")],
                    [.debug(.controlsWithheld(override: true)), .debug(.controlsWithheld(override: false)),
                     .debug(.controlsWithheld(override: nil)), nil, nil],
                    "debug: 播放控制当作被拦下 / 没拦下 / 交还;认不出的、没带都不认(05 章决策 186)")
        expectEqual([link("lyrimuse://debug/player-commands?blocked=next,previous,seek"), link("lyrimuse://debug/player-commands?blocked=Seek"),
                     link("lyrimuse://debug/player-commands?blocked=none"), link("lyrimuse://debug/player-commands?blocked=auto"),
                     link("lyrimuse://debug/player-commands?blocked=next,play"), link("lyrimuse://debug/player-commands?blocked="),
                     link("lyrimuse://debug/player-commands")],
                    [.debug(.playerCommands(blocked: [.next, .previous, .seek])), .debug(.playerCommands(blocked: [.seek])),
                     .debug(.playerCommands(blocked: [])), .debug(.playerCommands(blocked: nil)), nil, nil, nil],
                    "debug: 当作播放器把哪几条标成了不可用 / 一条都没有 / 交还;认不出的、空的、没带都不认(02 章决策 395)")
        let debugLinksSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/DebugDeepLinks.swift"), encoding: .utf8)) ?? ""
        let playbackSourceText = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(debugLinksSource, "case let .controlsWithheld(override):\nLocalPlaybackSource.shared.setPlaybackControlsWithheldOverride(override)")
                    && sourceHas(sourceBody("private static func restore()", in: debugLinksSource),
                                 "if LocalPlaybackSource.shared.hasPlaybackControlsWithheldOverride { LocalPlaybackSource.shared.setPlaybackControlsWithheldOverride(nil) }")
                    && sourceHas(sourceBody("private func refreshPlaybackControlsWithheld()", in: playbackSourceText),
                                 "(playbackControlsWithheldOverride ?? MusicPlaybackController.controlsWithheld())")
                    && sourceHas(sourceBody("public func setPlaybackControlsWithheldOverride(", in: playbackSourceText),
                                 "playbackControlsWithheldOverride = withheld\nrefreshPlaybackControlsWithheld()"), true,
                    "debug/controls-withheld: 只替换展示用的判定、当场刷新,debug/restore 交还")
        expectEqual([link("lyrimuse://debug/engine-background-item?state=disabled"),
                     link("lyrimuse://debug/engine-background-item?state=Enabled"),
                     link("lyrimuse://debug/engine-background-item?state=auto")],
                    [.debug(.engineBackgroundItem(disabled: true)), .debug(.engineBackgroundItem(disabled: false)),
                     .debug(.engineBackgroundItem(disabled: nil))], "debug: 引擎后台项目当作被关 / 没关 / 交还")
        expectEqual(link("lyrimuse://debug/engine-background-item?state=off") == nil
                    && link("lyrimuse://debug/engine-background-item") == nil, true, "debug: 引擎后台项目认不出的、没带都不认")
        expectEqual([link("lyrimuse://debug/lastfm-status?state=key-rejected"), link("lyrimuse://debug/lastfm-status?state=Revoked"),
                     link("lyrimuse://debug/lastfm-status?state=off")],
                    [.debug(.lastfmStatus(keyRejected: true)), .debug(.lastfmStatus(keyRejected: false)),
                     .debug(.lastfmStatus(keyRejected: nil))], "debug: Last.fm 当作 key 被拒 / 授权失效 / 交还")
        expectEqual(link("lyrimuse://debug/lastfm-status?state=pro") == nil
                    && link("lyrimuse://debug/lastfm-status") == nil, true, "debug: Last.fm 状态认不出的、没带都不认")
        expectEqual([link("lyrimuse://debug/lastfm-retry?count=12&minutes=45"), link("lyrimuse://debug/lastfm-retry?count=1&minutes=0"),
                     link("lyrimuse://debug/lastfm-retry?off=1")],
                    [.debug(.lastfmRetry(count: 12, minutes: 45)), .debug(.lastfmRetry(count: 1, minutes: 0)),
                     .debug(.lastfmRetry(count: nil))], "debug: Last.fm 待重发队列当作有几首、排了多久 / 交还")
        expectEqual(link("lyrimuse://debug/lastfm-retry") == nil && link("lyrimuse://debug/lastfm-retry?count=0&minutes=5") == nil
                    && link("lyrimuse://debug/lastfm-retry?count=3") == nil && link("lyrimuse://debug/lastfm-retry?count=3&minutes=-1") == nil
                    && link("lyrimuse://debug/lastfm-retry?count=1001&minutes=5") == nil
                    && link("lyrimuse://debug/lastfm-retry?count=3&minutes=\(LyrimuseDeepLink.maxLastfmRetryDebugMinutes + 1)") == nil, true,
                    "debug: 待重发队列没带、条数为 0、缺分钟数、超出范围都不认")
        expectEqual([link("lyrimuse://debug/lastfm-local-recent?state=empty"), link("lyrimuse://debug/lastfm-local-recent?state=Pending&count=2"),
                     link("lyrimuse://debug/lastfm-local-recent?state=auto")],
                    [.debug(.lastfmLocalRecent(.empty)), .debug(.lastfmLocalRecent(.pending(2))), .debug(.lastfmLocalRecent(nil))],
                    "debug: 最近记录的本机记录当作空 / 最新几行待重发 / 交还")
        expectEqual(link("lyrimuse://debug/lastfm-local-recent") == nil && link("lyrimuse://debug/lastfm-local-recent?state=pending") == nil
                    && link("lyrimuse://debug/lastfm-local-recent?state=pending&count=0") == nil
                    && link("lyrimuse://debug/lastfm-local-recent?state=pending&count=\(LastfmLocalRecent.perUserLimit + 1)") == nil
                    && link("lyrimuse://debug/lastfm-local-recent?state=full") == nil, true,
                    "debug: 本机记录没带状态、待重发缺条数或超出范围、认不出的状态都不认")
        expectEqual([link("lyrimuse://debug/listenbrainz-link?state=disconnected"), link("lyrimuse://debug/listenbrainz-link?state=Invalid"),
                     link("lyrimuse://debug/listenbrainz-link?state=rejected"), link("lyrimuse://debug/listenbrainz-link?state=validated"),
                     link("lyrimuse://debug/listenbrainz-link?state=off")],
                    [.debug(.listenBrainzLink(.disconnected)), .debug(.listenBrainzLink(.invalid)), .debug(.listenBrainzLink(.rejected)),
                     .debug(.listenBrainzLink(.validated)), .debug(.listenBrainzLink(nil))],
                    "debug: ListenBrainz 页当作没连接 / Token 无效 / 被拒 / 校验通过 / 交还")
        expectEqual([link("lyrimuse://debug/listenbrainz-link?state=saved-invalid"), link("lyrimuse://debug/listenbrainz-link?state=Saved-Unreachable"),
                     link("lyrimuse://debug/listenbrainz-link?state=change")],
                    [.debug(.listenBrainzLink(.savedInvalid)), .debug(.listenBrainzLink(.savedUnreachable)), .debug(.listenBrainzLink(.change))],
                    "debug: ListenBrainz 页当作已存的 Token 判无效 / 连不上 / 点了「更改 Token…」")
        expectEqual(link("lyrimuse://debug/listenbrainz-link?state=connected") == nil
                    && link("lyrimuse://debug/listenbrainz-link") == nil, true, "debug: ListenBrainz 页状态认不出的、没带都不认")
        expectEqual([link("lyrimuse://debug/account-save?state=saving"), link("lyrimuse://debug/account-save?state=Failed"),
                     link("lyrimuse://debug/account-save?state=saved"), link("lyrimuse://debug/account-save?state=off")],
                    [.debug(.accountSave(.saving)), .debug(.accountSave(.failed)), .debug(.accountSave(.saved)), .debug(.accountSave(nil))],
                    "debug: 账号页底部保存状态当作正在保存 / 失败 / 刚保存完 / 交还")
        expectEqual(link("lyrimuse://debug/account-save") == nil && link("lyrimuse://debug/account-save?state=done") == nil, true,
                    "debug: 保存状态没带、认不出的都不认")
        expectEqual([link("lyrimuse://debug/listenbrainz-stats?state=empty"), link("lyrimuse://debug/listenbrainz-stats?state=Stale"),
                     link("lyrimuse://debug/listenbrainz-stats?state=failed"), link("lyrimuse://debug/listenbrainz-stats?state=ratelimited"),
                     link("lyrimuse://debug/listenbrainz-stats?state=computing"), link("lyrimuse://debug/listenbrainz-stats?state=auto")],
                    [.debug(.listenBrainzStats(.empty)), .debug(.listenBrainzStats(.stale)), .debug(.listenBrainzStats(.failed)),
                     .debug(.listenBrainzStats(.rateLimited)), .debug(.listenBrainzStats(.computing)), .debug(.listenBrainzStats(nil))],
                    "debug: ListenBrainz 收听统计当作没有收听 / 旧数据 / 取不到 / 限速 / 榜单和地区还在算 / 交还")
        expectEqual(link("lyrimuse://debug/listenbrainz-stats?state=ok") == nil && link("lyrimuse://debug/listenbrainz-stats") == nil, true,
                    "debug: ListenBrainz 收听统计认不出的状态、没带都不认")
        expectEqual([link("lyrimuse://debug/listenbrainz-love?state=loved"), link("lyrimuse://debug/listenbrainz-love?state=Unloved"),
                     link("lyrimuse://debug/listenbrainz-love?state=failed"), link("lyrimuse://debug/listenbrainz-love?state=auto")],
                    [.debug(.listenBrainzLove(.loved)), .debug(.listenBrainzLove(.unloved)), .debug(.listenBrainzLove(.failed)),
                     .debug(.listenBrainzLove(nil))],
                    "debug: ListenBrainz 喜欢当作已喜欢 / 没喜欢 / 写失败 / 交还")
        expectEqual(link("lyrimuse://debug/listenbrainz-love?state=hated") == nil && link("lyrimuse://debug/listenbrainz-love") == nil, true,
                    "debug: ListenBrainz 喜欢不认讨厌、没带状态不认")
        expectEqual([link("lyrimuse://debug/listenbrainz-delete?index=2"), link("lyrimuse://debug/listenbrainz-delete?index=0&confirm=1")],
                    [.debug(.listenBrainzDelete(index: 2, confirm: false)), .debug(.listenBrainzDelete(index: 0, confirm: true))],
                    "debug: ListenBrainz 删除收听按行号弹确认 / 直接确认")
        expectEqual(link("lyrimuse://debug/listenbrainz-delete") == nil && link("lyrimuse://debug/listenbrainz-delete?index=-1") == nil, true,
                    "debug: ListenBrainz 删除收听没带行号、负数不认")
        expectEqual([link("lyrimuse://debug/listenbrainz-history?state=exporting"),
                     link("lyrimuse://debug/listenbrainz-history?state=paging&progress=0.25"),
                     link("lyrimuse://debug/listenbrainz-history?state=paging"),
                     link("lyrimuse://debug/listenbrainz-history?state=ExportFailed"),
                     link("lyrimuse://debug/listenbrainz-history?state=ratelimited"), link("lyrimuse://debug/listenbrainz-history?state=failed"),
                     link("lyrimuse://debug/listenbrainz-history?state=done"), link("lyrimuse://debug/listenbrainz-history?state=auto"),
                     link("lyrimuse://debug/listenbrainz-history?state=rebuilding")],
                    [.debug(.listenBrainzHistory(.init(state: .exporting))), .debug(.listenBrainzHistory(.init(state: .paging, progress: 0.25))),
                     .debug(.listenBrainzHistory(.init(state: .paging, progress: 0.4))), .debug(.listenBrainzHistory(.init(state: .exportFailed))),
                     .debug(.listenBrainzHistory(.init(state: .rateLimited))), .debug(.listenBrainzHistory(.init(state: .failed))),
                     .debug(.listenBrainzHistory(.init(state: .done))), .debug(.listenBrainzHistory(nil)),
                     .debug(.listenBrainzHistory(.init(state: .rebuilding)))],
                    "debug: ListenBrainz 收听历史当作导出中 / 翻页中(带进度)/ 导出失败改翻页 / 限速 / 失败 / 已同步 / 交还 / 重建中")
        expectEqual(link("lyrimuse://debug/listenbrainz-history?state=paging&progress=1.5") == nil
                    && link("lyrimuse://debug/listenbrainz-history?state=syncing") == nil, true,
                    "debug: ListenBrainz 收听历史进度越界、状态认不出不认")
        expectEqual([link("lyrimuse://debug/listenbrainz-server?root=http://127.0.0.1:8765&user=fake&token=t"),
                     link("lyrimuse://debug/listenbrainz-server?root=http://localhost:9/&user=u&token=t"),
                     link("lyrimuse://debug/listenbrainz-server?off=1")],
                    [.debug(.listenBrainzServer(root: "http://127.0.0.1:8765", user: "fake", token: "t")),
                     .debug(.listenBrainzServer(root: "http://localhost:9/", user: "u", token: "t")),
                     .debug(.listenBrainzServer(root: nil))],
                    "debug: ListenBrainz 请求改发本机假服务器 / 交还")
        expectEqual([link("lyrimuse://debug/lastfm-server?root=http://127.0.0.1:8766/2.0/&user=fake"), link("lyrimuse://debug/lastfm-server?off=1")],
                    [.debug(.lastfmServer(root: "http://127.0.0.1:8766/2.0/", user: "fake")), .debug(.lastfmServer(root: nil))],
                    "debug: 假 Last.fm 只认本机回环地址,off=1 交还")
        expectEqual(link("lyrimuse://debug/lastfm-server?root=https://ws.audioscrobbler.com/2.0/&user=u") == nil
                    && link("lyrimuse://debug/lastfm-server?root=http://127.0.0.1:1/") == nil, true,
                    "debug: 假 Last.fm 不认真地址、要用户名")
        expectEqual([link("lyrimuse://debug/listen-sync?dir=lfm2lb&action=count"), link("lyrimuse://debug/listen-sync?dir=lb2lfm&action=list"),
                     link("lyrimuse://debug/listen-sync?dir=lb2lfm&action=close"), link("lyrimuse://debug/listen-sync?dir=lb2lfm&action=sync"),
                     link("lyrimuse://debug/listen-sync?dir=lb2lfm&action=Confirm"), link("lyrimuse://debug/listen-sync?dir=lb2lfm&action=cancel"),
                     link("lyrimuse://debug/listen-sync?dir=lb2lfm&action=select&source=spotify&on=1")],
                    [.debug(.listenSync(direction: .lastfmToListenBrainz, action: .count)),
                     .debug(.listenSync(direction: .listenBrainzToLastfm, action: .list(true))),
                     .debug(.listenSync(direction: .listenBrainzToLastfm, action: .list(false))),
                     .debug(.listenSync(direction: .listenBrainzToLastfm, action: .sync)),
                     .debug(.listenSync(direction: .listenBrainzToLastfm, action: .confirm(true))),
                     .debug(.listenSync(direction: .listenBrainzToLastfm, action: .confirm(false))),
                     .debug(.listenSync(direction: .listenBrainzToLastfm, action: .select(source: "spotify", on: true)))],
                    "debug: 收听同步那一行的重数、浮层、同步、确认、勾来源")
        expectEqual([link("lyrimuse://debug/listen-sync?dir=lb2lfm&action=auto&on=1"), link("lyrimuse://debug/listen-sync?dir=lfm2lb&action=auto&on=0"),
                     link("lyrimuse://debug/listen-sync?dir=lb2lfm&action=auto-confirm"), link("lyrimuse://debug/listen-sync?dir=lb2lfm&action=auto-cancel"),
                     link("lyrimuse://debug/listen-sync?dir=lfm2lb&action=auto-interval&secs=60"),
                     link("lyrimuse://debug/listen-sync?dir=lfm2lb&action=auto-interval"), link("lyrimuse://debug/listen-sync?dir=lb2lfm&action=auto-check")],
                    [.debug(.listenSync(direction: .listenBrainzToLastfm, action: .auto(true))),
                     .debug(.listenSync(direction: .lastfmToListenBrainz, action: .auto(false))),
                     .debug(.listenSync(direction: .listenBrainzToLastfm, action: .confirmAuto(true))),
                     .debug(.listenSync(direction: .listenBrainzToLastfm, action: .confirmAuto(false))),
                     .debug(.listenSync(direction: .lastfmToListenBrainz, action: .autoInterval(60))),
                     .debug(.listenSync(direction: .lastfmToListenBrainz, action: .autoInterval(nil))),
                     .debug(.listenSync(direction: .listenBrainzToLastfm, action: .autoCheck))],
                    "debug: 自动同步的开关、确认、间隔、马上看一次")
        expectEqual(link("lyrimuse://debug/listen-sync?dir=lfm2lb&action=auto") == nil
                    && link("lyrimuse://debug/listen-sync?dir=lfm2lb&action=auto-interval&secs=0") == nil
                    && link("lyrimuse://debug/listen-sync?dir=lfm2lb&action=auto-interval&secs=x") == nil, true,
                    "debug: 自动同步的开关要带 on,间隔要是正整数")
        expectEqual(link("lyrimuse://debug/listen-sync?dir=both&action=count") == nil
                    && link("lyrimuse://debug/listen-sync?dir=lfm2lb&action=run") == nil
                    && link("lyrimuse://debug/listen-sync?dir=lfm2lb&action=select&on=1") == nil
                    && link("lyrimuse://debug/listen-sync?dir=lfm2lb&action=select&source=x&on=maybe") == nil, true,
                    "debug: 收听同步认不出方向、动作、来源时不认")
        expectEqual([link("lyrimuse://debug/listen-import?file=/tmp/a%20b/recenttracks.json"), link("lyrimuse://debug/listen-import?action=list"),
                     link("lyrimuse://debug/listen-import?action=close"), link("lyrimuse://debug/listen-import?action=Import"),
                     link("lyrimuse://debug/listen-import?action=stop"), link("lyrimuse://debug/listen-import?action=reset")],
                    [.debug(.listenImport(.open(path: "/tmp/a b/recenttracks.json"))), .debug(.listenImport(.list(true))),
                     .debug(.listenImport(.list(false))), .debug(.listenImport(.start)), .debug(.listenImport(.stop)),
                     .debug(.listenImport(.reset))],
                    "debug: 从文件导入那一行的选文件、浮层、补交、停止、回到没选文件")
        expectEqual(link("lyrimuse://debug/listen-import?file=recenttracks.json") == nil
                    && link("lyrimuse://debug/listen-import") == nil
                    && link("lyrimuse://debug/listen-import?action=sync") == nil, true,
                    "debug: 从文件导入只认绝对路径和认得出的动作")
        expectEqual(link("lyrimuse://debug/listenbrainz-server?root=https://api.listenbrainz.org&user=u&token=t") == nil
                    && link("lyrimuse://debug/listenbrainz-server?root=http://127.0.0.1:1&user=&token=t") == nil
                    && link("lyrimuse://debug/listenbrainz-server?root=http://127.0.0.1:1&user=u") == nil, true,
                    "debug: ListenBrainz 假服务器只认本机回环地址,用户名、令牌都要带")
        expectEqual([link("lyrimuse://debug/stats-view?service=listenbrainz&kind=tracks&period=7day"),
                     link("lyrimuse://debug/stats-view?service=LastFM&span=year&detail=none"),
                     link("lyrimuse://debug/stats-view?service=listenbrainz&expand=Bj%C3%B6rk%20%26%20Co"),
                     link("lyrimuse://debug/stats-view?service=lastfm&expand=")],
                    [.debug(.statsView(service: "listenbrainz", kind: "tracks", period: "7day", span: nil, detail: nil)),
                     .debug(.statsView(service: "lastfm", kind: nil, period: nil, span: "year", detail: "none")),
                     .debug(.statsView(service: "listenbrainz", kind: nil, period: nil, span: nil, detail: nil, expand: "Björk & Co")),
                     .debug(.statsView(service: "lastfm", kind: nil, period: nil, span: nil, detail: nil, expand: ""))],
                    "debug: 收听统计详情页榜单的种类 / 档、足迹的范围 / 点开哪块、展开 / 收起哪位歌手")
        expectEqual(link("lyrimuse://debug/stats-view?service=listenbrainz") == nil
                    && link("lyrimuse://debug/stats-view?kind=tracks") == nil
                    && link("lyrimuse://debug/stats-view?service=spotify&kind=tracks") == nil
                    && link("lyrimuse://debug/stats-view?service=lastfm&period=week") == nil
                    && link("lyrimuse://debug/stats-view?service=lastfm&detail=all") == nil, true,
                    "debug: 统计视图不带服务、一项都没带、服务或取值认不出都不认")
        expectEqual([link("lyrimuse://debug/failure-beep?mute=1"), link("lyrimuse://debug/failure-beep?mute=0")],
                    [.debug(.failureBeep(muted: true)), .debug(.failureBeep(muted: false))], "debug: 喜欢写失败的提示音压住 / 放开")
        expectEqual(link("lyrimuse://debug/failure-beep") == nil && link("lyrimuse://debug/failure-beep?mute=yes") == nil, true,
                    "debug: 提示音开关没带、认不出的取值不认")
        for l in [LyrimuseDeepLink.debug(.failureBeep(muted: true)), .debug(.failureBeep(muted: false)), .debug(.listenBrainzStats(.computing)),
                  .debug(.statsView(service: "listenbrainz", kind: "albums", period: "overall", span: "month", detail: "regions")),
                  .debug(.statsView(service: "lastfm", kind: "artists", period: nil, span: nil, detail: nil, expand: "Sigur Rós"))] {
            expectEqual(l.url(scheme: "lyrimuse").flatMap { link($0.absoluteString) }, l, "debug: \(l) 往返")
        }
        expectEqual([link("lyrimuse://debug/listening-love?toggle=current"), link("lyrimuse://debug/listening-love?toggle=row&index=3")],
                    [.debug(.listeningLoveToggle(row: nil)), .debug(.listeningLoveToggle(row: 3))], "debug: 点一下当前这一首 / 最近记录某一行的喜欢")
        expectEqual(link("lyrimuse://debug/listening-love?toggle=row") == nil && link("lyrimuse://debug/listening-love") == nil
                    && link("lyrimuse://debug/listening-love?toggle=row&index=100") == nil, true, "debug: 点喜欢不带目标、行号越界不认")
        expectEqual([link("lyrimuse://debug/listening-source?source=listenbrainz"),
                     link("lyrimuse://debug/listening-source?source=Auto&lastfm=1&listenbrainz=0"),
                     link("lyrimuse://debug/listening-source?lastfm=off"), link("lyrimuse://debug/listening-source?off=1")],
                    [.debug(.listeningSource(source: "listenbrainz", lastfm: nil, listenBrainz: nil)),
                     .debug(.listeningSource(source: "auto", lastfm: "1", listenBrainz: "0")),
                     .debug(.listeningSource(source: nil, lastfm: "off", listenBrainz: nil)),
                     .debug(.listeningSource(source: "off", lastfm: "off", listenBrainz: "off"))],
                    "debug: 共用展示面的数据源只带要改的那几项,off=1 全部交还")
        expectEqual(link("lyrimuse://debug/listening-source") == nil && link("lyrimuse://debug/listening-source?source=spotify") == nil
                    && link("lyrimuse://debug/listening-source?lastfm=yes") == nil, true,
                    "debug: 数据源一项都没带、取值认不出都不认")
        expectEqual([link("lyrimuse://debug/lastfm-backfill?state=pending&count=12"), link("lyrimuse://debug/lastfm-backfill?state=auto")],
                    [.debug(.lastfmBackfill(count: 12)), .debug(.lastfmBackfill(count: nil))],
                    "debug: Last.fm 待补交当作几次收听 / 交还空跑结果")
        expectEqual([link("lyrimuse://debug/lastfm-backfill?state=running"), link("lyrimuse://debug/lastfm-backfill?state=lookup")],
                    [.debug(.lastfmBackfillProgress(lookingUp: false)), .debug(.lastfmBackfillProgress(lookingUp: true))],
                    "debug: Last.fm 待补交当作正在补交 / 在查匹配条目")
        expectEqual([link("lyrimuse://debug/lastfm-backfill?state=done"), link("lyrimuse://debug/lastfm-backfill?state=aborted")],
                    [.debug(.lastfmBackfillResult(aborted: false)), .debug(.lastfmBackfillResult(aborted: true))],
                    "debug: Last.fm 页头当作刚补交完 / 中途中断(同 ListenBrainz 那两档)")
        expectEqual(link("lyrimuse://debug/lastfm-backfill?state=pending") == nil && link("lyrimuse://debug/lastfm-backfill?state=pending&count=0") == nil
                    && link("lyrimuse://debug/lastfm-backfill?state=pending&count=1001") == nil && link("lyrimuse://debug/lastfm-backfill") == nil,
                    true, "debug: Last.fm 待补交缺条数、越界、没带状态都不认")
        expectEqual([link("lyrimuse://debug/lastfm-backfill?list=1"), link("lyrimuse://debug/lastfm-backfill?list=0")],
                    [.debug(.lastfmBackfillList(true)), .debug(.lastfmBackfillList(false))],
                    "debug: Last.fm 页头待补交的清单浮层开 / 关")
        expectEqual(link("lyrimuse://debug/lastfm-backfill?list=maybe") == nil, true, "debug: Last.fm 清单浮层开关认不出不认")
        expectEqual([link("lyrimuse://debug/listenbrainz-retry?count=5&minutes=45"), link("lyrimuse://debug/listenbrainz-retry?off=1")],
                    [.debug(.listenBrainzRetry(count: 5, minutes: 45)), .debug(.listenBrainzRetry(count: nil))],
                    "debug: ListenBrainz 待重发积压当作几首、几分钟前入队 / 交还")
        expectEqual(link("lyrimuse://debug/listenbrainz-retry?count=0&minutes=1") == nil && link("lyrimuse://debug/listenbrainz-retry?count=3") == nil,
                    true, "debug: ListenBrainz 积压条数越界、缺分钟数都不认")
        expectEqual([link("lyrimuse://debug/listenbrainz-backfill?state=pending&count=12"), link("lyrimuse://debug/listenbrainz-backfill?state=Running"),
                     link("lyrimuse://debug/listenbrainz-backfill?state=done"), link("lyrimuse://debug/listenbrainz-backfill?state=auto"),
                     link("lyrimuse://debug/listenbrainz-backfill?action=run"), link("lyrimuse://debug/listenbrainz-backfill?state=aborted"),
                     link("lyrimuse://debug/listenbrainz-backfill?state=reading"), link("lyrimuse://debug/listenbrainz-backfill?state=lookup")],
                    [.debug(.listenBrainzBackfill(.pending(count: 12))), .debug(.listenBrainzBackfill(.running)),
                     .debug(.listenBrainzBackfill(.done)), .debug(.listenBrainzBackfill(nil)), .debug(.listenBrainzBackfillRun),
                     .debug(.listenBrainzBackfill(.aborted)), .debug(.listenBrainzBackfill(.reading)), .debug(.listenBrainzBackfill(.lookingUp))],
                    "debug: 补交本机记录当作待补几条 / 正在补交 / 在读 ListenBrainz / 在查匹配条目 / 补交完 / 中断 / 交还,action=run 真跑")
        expectEqual([link("lyrimuse://debug/listenbrainz-rebuild?confirm=60&interval=0"), link("lyrimuse://debug/listenbrainz-rebuild?off=1"),
                     link("lyrimuse://debug/listenbrainz-rebuild?from=1700000000&to=1700086400")],
                    [.debug(.listenBrainzRebuildTiming(confirm: 60, interval: 0)), .debug(.listenBrainzRebuildTiming(confirm: nil, interval: nil)),
                     .debug(.listenBrainzRescan(from: 1_700_000_000, to: 1_700_086_400))],
                    "debug: 收听历史自动重建的间隔改成几秒 / 交还,区间重扫")
        expectEqual([link("lyrimuse://debug/listenbrainz-rebuild?confirm=60"), link("lyrimuse://debug/listenbrainz-rebuild?confirm=-1&interval=0"),
                     link("lyrimuse://debug/listenbrainz-rebuild?off=0"), link("lyrimuse://debug/listenbrainz-rebuild?from=20&to=10")].allSatisfy { $0 == nil },
                    true, "debug: 自动重建间隔缺一个、负数、off=0、区间倒着都不认")
        expectEqual([link("lyrimuse://debug/listenbrainz-backfill?list=1"), link("lyrimuse://debug/listenbrainz-backfill?list=0")],
                    [.debug(.listenBrainzBackfillList(true)), .debug(.listenBrainzBackfillList(false))],
                    "debug: ListenBrainz 页头待补交的清单浮层开 / 关")
        expectEqual(link("lyrimuse://debug/listenbrainz-backfill?list=maybe") == nil, true, "debug: 浮层开关认不出不认")
        expectEqual([link("lyrimuse://debug/pending-listen?reveal=1"), link("lyrimuse://debug/pending-listen?reveal=0"),
                     link("lyrimuse://debug/pending-listen?page=lastfm&delete=0"), link("lyrimuse://debug/pending-listen?page=ListenBrainz&delete=3")],
                    [.debug(.pendingListenReveal(true)), .debug(.pendingListenReveal(false)),
                     .debug(.pendingListenDelete(page: .lastfm, index: 0)), .debug(.pendingListenDelete(page: .listenbrainz, index: 3))],
                    "debug: 待补交清单删除按钮常亮 / 交还,按页、行号删")
        expectEqual([link("lyrimuse://debug/pending-listen"), link("lyrimuse://debug/pending-listen?reveal=maybe"),
                     link("lyrimuse://debug/pending-listen?page=spotify&delete=0"), link("lyrimuse://debug/pending-listen?page=lastfm"),
                     link("lyrimuse://debug/pending-listen?page=lastfm&delete=-1")].allSatisfy { $0 == nil },
                    true, "debug: 待补交清单删除不带参数、开关认不出、页名不认、没行号、负数都不认")
        expectEqual(link("lyrimuse://debug/listenbrainz-backfill?state=pending") == nil
                    && link("lyrimuse://debug/listenbrainz-backfill?state=pending&count=-1") == nil
                    && link("lyrimuse://debug/listenbrainz-backfill?state=pending&count=100001") == nil
                    && link("lyrimuse://debug/listenbrainz-backfill?state=paused") == nil
                    && link("lyrimuse://debug/listenbrainz-backfill") == nil, true,
                    "debug: 补交待补条数缺了、越界,状态认不出都不认")
        expectEqual([link("lyrimuse://debug/listenbrainz-services?spotify=1"), link("lyrimuse://debug/listenbrainz-services?spotify=0"),
                     link("lyrimuse://debug/listenbrainz-services?spotify=AUTO")],
                    [.debug(.listenBrainzServices(.linked)), .debug(.listenBrainzServices(.unlinked)), .debug(.listenBrainzServices(nil))],
                    "debug: ListenBrainz 网站上当作连着 / 没连 Spotify / 交还")
        expectEqual(link("lyrimuse://debug/listenbrainz-services?spotify=yes") == nil && link("lyrimuse://debug/listenbrainz-services") == nil,
                    true, "debug: services 取值认不出、没带都不认")
        expectEqual([link("lyrimuse://debug/listenbrainz-web-import?state=offered"),
                     link("lyrimuse://debug/listenbrainz-web-import?state=Importing"),
                     link("lyrimuse://debug/listenbrainz-web-import?state=auto")],
                    [.debug(.listenBrainzWebImport(.offered)), .debug(.listenBrainzWebImport(.importing)),
                     .debug(.listenBrainzWebImport(nil))],
                    "debug: ListenBrainz 网站导入当作某个状态 / 交还")
        expectEqual(link("lyrimuse://debug/listenbrainz-web-import?state=done") == nil
                    && link("lyrimuse://debug/listenbrainz-web-import") == nil, true, "debug: 网站导入状态认不出、没带都不认")
        expectEqual([link("lyrimuse://debug/listenbrainz-lastfm-history?state=fresh"),
                     link("lyrimuse://debug/listenbrainz-lastfm-history?state=Dismissed"),
                     link("lyrimuse://debug/listenbrainz-lastfm-history?state=imported"),
                     link("lyrimuse://debug/listenbrainz-lastfm-history?state=auto")],
                    [.debug(.listenBrainzLastfmHistory(.fresh)), .debug(.listenBrainzLastfmHistory(.dismissed)),
                     .debug(.listenBrainzLastfmHistory(.imported)), .debug(.listenBrainzLastfmHistory(nil))],
                    "debug: Last.fm 历史那一条当作没隐藏没导入 / 隐藏过 / 导入过 / 交还")
        expectEqual(link("lyrimuse://debug/listenbrainz-lastfm-history?state=gone") == nil
                    && link("lyrimuse://debug/listenbrainz-lastfm-history") == nil, true,
                    "debug: Last.fm 历史取值认不出、没带都不认")
        expectEqual([link("lyrimuse://debug/lastfm-status?state=key-rejected&key=Builtin"),
                     link("lyrimuse://debug/lastfm-builtin?state=rejected"), link("lyrimuse://debug/lastfm-builtin?state=auto")],
                    [.debug(.lastfmStatus(keyRejected: true, key: "builtin")), .debug(.lastfmBuiltin(rejected: true)),
                     .debug(.lastfmBuiltin(rejected: nil))], "debug: Last.fm 被拒的是哪把 key / 内置 key 状态")
        expectEqual(link("lyrimuse://debug/lastfm-status?state=key-rejected&key=other") == nil
                    && link("lyrimuse://debug/lastfm-builtin?state=pro") == nil, true, "debug: key / 内置状态认不出的不认")
        expectEqual([link("lyrimuse://debug/lastfm-reads?state=Rejected"), link("lyrimuse://debug/lastfm-reads?state=rejected&key=own"),
                     link("lyrimuse://debug/lastfm-reads?state=Fallback"),
                     link("lyrimuse://debug/lastfm-reads?state=ok"), link("lyrimuse://debug/lastfm-reads?state=auto")],
                    [.debug(.lastfmReads(rejected: true)), .debug(.lastfmReads(rejected: true, key: "own")),
                     .debug(.lastfmReads(rejected: false, fallback: true)),
                     .debug(.lastfmReads(rejected: false)), .debug(.lastfmReads(rejected: nil))],
                    "debug: Last.fm 只读请求当作被拒(哪一把)/ 个人 key 被拒改用内置的 / 能用 / 交还")
        expectEqual([link("lyrimuse://debug/lastfm-credentials?state=None"), link("lyrimuse://debug/lastfm-credentials?state=auto")],
                    [.debug(.lastfmCredentials(hidden: true)), .debug(.lastfmCredentials(hidden: false))],
                    "debug: Last.fm 凭据当作没有 / 交还")
        expectEqual(link("lyrimuse://debug/lastfm-credentials?state=off") == nil && link("lyrimuse://debug/lastfm-credentials") == nil, true,
                    "debug: Last.fm 凭据认不出的、没带都不认")
        expectEqual(link("lyrimuse://debug/lastfm-reads?state=pro") == nil && link("lyrimuse://debug/lastfm-reads") == nil
                    && link("lyrimuse://debug/lastfm-reads?state=rejected&key=other") == nil, true,
                    "debug: 只读请求状态 / key 认不出的、没带都不认")
        expectEqual([link("lyrimuse://debug/lastfm-builtin-pro?state=Pro"), link("lyrimuse://debug/lastfm-builtin-pro?state=free"),
                     link("lyrimuse://debug/lastfm-builtin-pro?state=auto")],
                    [.debug(.lastfmBuiltinPro(pro: true)), .debug(.lastfmBuiltinPro(pro: false)), .debug(.lastfmBuiltinPro(pro: nil))],
                    "debug: 内置 key 当作已开通 / 未开通 Pro / 交还")
        expectEqual([link("lyrimuse://debug/lastfm-builtin-pro?state=pro&until=2027-01-18"),
                     link("lyrimuse://debug/lastfm-builtin-pro?state=pro&until=2026-12-25&checked-days-ago=8")],
                    [.debug(.lastfmBuiltinPro(pro: true, until: "2027-01-18")),
                     .debug(.lastfmBuiltinPro(pro: true, until: "2026-12-25", checkedDaysAgo: 8))],
                    "debug: 内置 key 当作已开通,带 Pro 到期日和几天前核对的")
        expectEqual([link("lyrimuse://debug/lastfm-builtin-pro?state=free&until=2027-01-18"),
                     link("lyrimuse://debug/lastfm-builtin-pro?state=auto&until=2027-01-18"),
                     link("lyrimuse://debug/lastfm-builtin-pro?state=pro&until=2027-02-30"),
                     link("lyrimuse://debug/lastfm-builtin-pro?state=pro&until=20270118"),
                     link("lyrimuse://debug/lastfm-builtin-pro?state=pro&checked-days-ago=3"),
                     link("lyrimuse://debug/lastfm-builtin-pro?state=pro&until=2027-01-18&checked-days-ago=-1")].allSatisfy { $0 == nil }, true,
                    "debug: 到期日只跟 state=pro 一起认;日子不存在、写法不对、只带核对天数、天数为负都不认")
        expectEqual([link("lyrimuse://debug/lastfm-own-pro?state=PRO"), link("lyrimuse://debug/lastfm-own-pro?state=free"),
                     link("lyrimuse://debug/lastfm-own-pro?state=auto")],
                    [.debug(.lastfmOwnPro(pro: true)), .debug(.lastfmOwnPro(pro: false)), .debug(.lastfmOwnPro(pro: nil))],
                    "debug: 个人 key 的账号当作已开通 / 未开通 Pro / 交还")
        expectEqual([link("lyrimuse://debug/lastfm-unverifiable?action=Submit"), link("lyrimuse://debug/lastfm-unverifiable?action=dry-run"),
                     link("lyrimuse://debug/lastfm-unverifiable?action=refresh"), link("lyrimuse://debug/lastfm-unverifiable?action=Preview-Left")],
                    [.debug(.lastfmUnverifiable(action: "submit")), .debug(.lastfmUnverifiable(action: "dry-run")),
                     .debug(.lastfmUnverifiable(action: "refresh")), .debug(.lastfmUnverifiable(action: "preview-left"))],
                    "debug: 核对不了的隔离收听补交 / 空跑 / 重读 / 预览留给自动核对的结果")
        expectEqual(link("lyrimuse://debug/lastfm-unverifiable?action=all") == nil && link("lyrimuse://debug/lastfm-unverifiable") == nil, true,
                    "debug: 核对不了的隔离收听认不出的动作、没带都不认")
        expectEqual(link("lyrimuse://debug/lastfm-own-pro?state=rejected") == nil && link("lyrimuse://debug/lastfm-own-pro") == nil, true,
                    "debug: 个人 key 的 Pro 状态认不出的、没带都不认")
        expectEqual(link("lyrimuse://debug/lastfm-sponsor-note?state=dismissed") == nil && link("lyrimuse://debug/lastfm-sponsor-note") == nil, true,
                    "debug: 赞助横幅撤掉了,它的调试深链不再认")
        expectEqual([link("lyrimuse://debug/lastfm-recent-page?page=2"), link("lyrimuse://debug/lastfm-recent-page?page=1")],
                    [.debug(.lastfmRecentPage(page: 2)), .debug(.lastfmRecentPage(page: 1))], "debug: 最近记录翻到第几页")
        expectEqual(link("lyrimuse://debug/lastfm-recent-page?page=0") == nil && link("lyrimuse://debug/lastfm-recent-page?page=x") == nil
                    && link("lyrimuse://debug/lastfm-recent-page") == nil, true, "debug: 最近记录页码不是正整数、没带都不认")
        expectEqual(link("lyrimuse://debug/listenbrainz-recent-page?page=4"), .debug(.listenBrainzRecentPage(page: 4)),
                    "debug: ListenBrainz 最近记录翻到第几页")
        expectEqual(link("lyrimuse://debug/listenbrainz-recent-page?page=0") == nil && link("lyrimuse://debug/listenbrainz-recent-page") == nil,
                    true, "debug: ListenBrainz 最近记录页码不是正整数、没带都不认")
        expectEqual([link("lyrimuse://debug/feature?key=listenbrainz_submit&value=false"),
                     link("lyrimuse://debug/feature?key=network_proxy_server&value=%22127.0.0.1:7890%22"),
                     link("lyrimuse://debug/feature?key=lyrics_sweep_gap_secs&value=null")],
                    [.debug(.feature(key: "listenbrainz_submit", value: "false")),
                     .debug(.feature(key: "network_proxy_server", value: "\"127.0.0.1:7890\"")),
                     .debug(.feature(key: "lyrics_sweep_gap_secs", value: "null"))], "debug: 改 features.json 的一项")
        expectEqual(link("lyrimuse://debug/feature?key=ListenBrainz&value=true") == nil && link("lyrimuse://debug/feature?key=a.b&value=1") == nil
                    && link("lyrimuse://debug/feature?key=listenbrainz_submit") == nil && link("lyrimuse://debug/feature?value=true") == nil,
                    true, "debug: features 键名只认小写下划线,键和值都要带")
        expectEqual([link("lyrimuse://debug/lastfm-key-source?state=builtin"), link("lyrimuse://debug/lastfm-key-source?state=OWN"),
                     link("lyrimuse://debug/lastfm-key-source?state=auto")],
                    [.debug(.lastfmKeySource(builtin: true)), .debug(.lastfmKeySource(builtin: false)), .debug(.lastfmKeySource(builtin: nil))],
                    "debug: 账号卡当作内置 key / 自己的 key / 交还")
        expectEqual(link("lyrimuse://debug/lastfm-builtin-pro?state=rejected") == nil && link("lyrimuse://debug/lastfm-builtin-pro") == nil
                    && link("lyrimuse://debug/lastfm-key-source?state=other") == nil, true,
                    "debug: Pro 状态 / key 来源认不出的、没带都不认")
        expectEqual([link("lyrimuse://debug/lastfm-link?state=disconnected"), link("lyrimuse://debug/lastfm-link?state=AUTO")],
                    [.debug(.lastfmLink(disconnected: true)), .debug(.lastfmLink(disconnected: false))],
                    "debug: Last.fm 页当作没连接 / 交还")
        expectEqual(link("lyrimuse://debug/lastfm-link?state=connected") == nil && link("lyrimuse://debug/lastfm-link") == nil, true,
                    "debug: Last.fm 页连接预览认不出的、没带都不认")
        expectEqual([link("lyrimuse://debug/lastfm-wizard"), link("lyrimuse://debug/lastfm-wizard?keys=1"),
                     link("lyrimuse://debug/lastfm-wizard?keys=0"), link("lyrimuse://debug/Lastfm-Wizard?off=1&keys=1")],
                    [.debug(.lastfmWizard(editingKeys: false)), .debug(.lastfmWizard(editingKeys: true)),
                     .debug(.lastfmWizard(editingKeys: false)), .debug(.lastfmWizardClose)],
                    "debug: Last.fm 连接向导打开 / 展开密钥 / 关掉(off 压过 keys)")
        expectEqual(link("lyrimuse://debug/settings-visibility?state=on") == nil
                    && link("lyrimuse://debug/settings-visibility") == nil, true, "debug: 设置窗口可见性认不出的、没带都不认")
        expectEqual([link("lyrimuse://debug/onboarding-step?step=done"), link("lyrimuse://debug/onboarding-step?step=Background"),
                     link("lyrimuse://debug/onboarding-step?step=players"), link("lyrimuse://debug/onboarding-step?step=notch-style")],
                    [.debug(.onboardingStep(.done)), .debug(.onboardingStep(.background)), .debug(.onboardingStep(.playerChoice)),
                     .debug(.onboardingStep(.notchStyle))],
                    "debug: 引导翻到某一步")
        expectEqual(link("lyrimuse://debug/onboarding-step?step=finish") == nil
                    && link("lyrimuse://debug/onboarding-step") == nil, true, "debug: 引导步骤认不出的、没带都不认")
        expectEqual(link("lyrimuse://debug/touchbar-display?color=pink") == nil
                    && link("lyrimuse://debug/touchbar-display") == nil, true, "debug: 触控栏颜色认不出的、没带都不认")
        expectEqual(LyrimuseDeepLink.wantsBackground(URL(string: "lyrimuse://lyrics-manager?background=1")!), true, "后台开窗: 带了")
        expectEqual(LyrimuseDeepLink.wantsBackground(URL(string: "lyrimuse://lyrics-manager")!), false, "后台开窗: 没带")
        expectEqual(link("lyrimuse://lyrics-manager?background=1"), .lyricsManager, "后台开窗: 不影响认哪条链接")
        expectEqual(["lyrimuse://lyrics-manager?invisible=1", "lyrimuse://settings/general?INVISIBLE=true",
                     "lyrimuse://lyrics-window?invisible=0", "lyrimuse://lyrics-window?invisible=maybe", "lyrimuse://lyrics-window"]
                        .map { LyrimuseDeepLink.wantsInvisible(URL(string: $0)!) },
                    [true, true, false, false, false], "隐身开窗: 认法同 on=,写坏、没带都不算")
        expectEqual([link("lyrimuse://lyrics-manager?invisible=1"), link("lyrimuse://lyrics-window?invisible=1&background=1"),
                     link("lyrimuse://settings/general?invisible=1")],
                    [.lyricsManager, .lyricsWindow, .settings(path: "/general", checkForUpdates: false)],
                    "隐身开窗: 不影响认哪条链接")
        expectEqual([LyrimuseDeepLink.lyricsManager, .lyricsWindow, .settings(path: "/general", checkForUpdates: false)]
                        .compactMap { $0.url(scheme: "lyrimuse") }.map { URL(string: $0.absoluteString + "?invisible=1")! }
                        .map { LyrimuseDeepLink(url: $0, scheme: "lyrimuse") },
                    [.lyricsManager, .lyricsWindow, .settings(path: "/general", checkForUpdates: false)],
                    "隐身开窗: 歌词管理 / 歌词窗口 / 设置往返后带上 invisible=1 仍认回同一条")
        expectEqual(link("lyrimuse://debug/simulate?title=Orange%20Moon&artist=Khalil&album=Orange&duration=280&position=12.5"),
                    .debug(.simulate(title: "Orange Moon", artist: "Khalil", album: "Orange", duration: 280, position: 12.5,
                                     playing: true)), "模拟播放: 带全了")
        expectEqual(link("lyrimuse://debug/simulate?title=x&position=nan&duration=-3&playing=0"),
                    .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: false)),
                    "模拟播放: 位置、时长写坏了按没给")
        expectEqual(link("lyrimuse://debug/simulate?off=1"), .debug(.simulateOff), "模拟播放: 结束")
        expectEqual(link("lyrimuse://debug/simulate?idle=1"), .debug(.simulateIdle), "模拟播放: 什么都没在放(不用带歌名)")
        expectEqual(link("lyrimuse://debug/simulate?title=x&ad=1"),
                    .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true, ad: true)),
                    "模拟播放: 这一首按广告报")
        expectEqual(link("lyrimuse://debug/simulate?title=x&artwork=%2FUsers%2Fme%2Fcover.jpg"),
                    .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true,
                                     artworkPath: "/Users/me/cover.jpg")), "模拟播放: 带封面路径")
        expectEqual(link("lyrimuse://debug/simulate?title=x&artwork=cover.jpg"),
                    .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true)),
                    "模拟播放: 封面路径不是绝对路径不认")
        expectEqual(link("lyrimuse://action/play-mode?mode=Repeat-All"), .setPlayMode(.repeatAll), "播放模式: 取值不分大小写")
        expectEqual(link("lyrimuse://action/play-mode?mode=loop") == nil && link("lyrimuse://action/play-mode") == nil, true,
                    "播放模式: 认不出的取值、没带取值都认不出")
        expectEqual(link("lyrimuse://debug/simulate?artist=x"), nil, "模拟播放: 没给歌名认不出")
        expectEqual(link("lyrimuse://debug/simulate?title=x&volume=40"),
                    .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true, volume: 40)),
                    "模拟播放: 带音量当成能调音量的播放器")
        expectEqual([link("lyrimuse://debug/simulate?title=x&duration=420&playing-duration=430.853"),
                     link("lyrimuse://debug/simulate?title=x&playing-duration=0"),
                     link("lyrimuse://debug/simulate?title=x&rate=1.5"), link("lyrimuse://debug/simulate?title=x&rate=9")],
                    [.debug(.simulate(title: "x", artist: "", album: "", duration: 420, position: 0, playing: true, playingDuration: 430.853)),
                     .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true)),
                     .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true, rate: 1.5)),
                     .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true))],
                    "模拟播放: 带在放那一版的时长、倍速,0 和离谱的倍速当没带")
        expectEqual(link("lyrimuse://debug/simulate?title=x&volume=101"),
                    .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true)),
                    "模拟播放: 音量出了 0…100 当没带")
        expectEqual(link("lyrimuse://debug/favorite"), .debug(.toggleFavorite()), "debug: 翻转喜欢")
        expectEqual(link("lyrimuse://debug/open-player"), .debug(.openPlayer), "debug: 把正在放的播放器带到台前")
        expectEqual([link("lyrimuse://debug/reveal-tab?id=com.google.Chrome&platform=youtubeMusic"), link("lyrimuse://debug/reveal-tab?id=com.google.Chrome"),
                     link("lyrimuse://debug/reveal-tab?platform=youtubeMusic")],
                    [.debug(.revealTab(bundleID: "com.google.Chrome", platformID: "youtubeMusic")), nil, nil], "debug: 翻指定浏览器的标签页,缺一样就不认")
        expectEqual([link("lyrimuse://debug/favorite?expect=vlc"), link("lyrimuse://debug/favorite?expect=")],
                    [.debug(.toggleFavorite(expect: "vlc")), .debug(.toggleFavorite())], "debug: 翻转喜欢带 expect,空值当没带")
        expectEqual([link("lyrimuse://debug/seek?seconds=12&expect=vlc"), link("lyrimuse://debug/volume?percent=100&expect=apple_music")],
                    [.debug(.seek(seconds: 12, expect: "vlc")), .debug(.volume(percent: 100, expect: "apple_music"))],
                    "debug: 跳转、音量带 expect")
        expectEqual([Debug.expectAllows("vlc", currentPlayerID: "vlc"), Debug.expectAllows("vlc", currentPlayerID: "apple_music"),
                     Debug.expectAllows("vlc", currentPlayerID: nil), Debug.expectAllows(nil, currentPlayerID: "apple_music"),
                     Debug.expectAllows(nil, currentPlayerID: nil)],
                    [true, false, false, true, true], "debug 控制 expect: 对上才发,对不上(含当前不是内置播放器)不发,没带照发")
        expectEqual(link("lyrimuse://debug/idle-resume?expect=vlc"), .debug(.idleResume(expect: "vlc")), "debug: 停播页继续播放")
        expectEqual(link("lyrimuse://debug/idle-resume"), .debug(.idleResume(expect: nil)), "debug: 停播页继续播放没带 expect 照样解析,由处理那头拒绝")
        let idleResumeHandler = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/DebugDeepLinks.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(sourceBody("case let .idleResume(expect):", in: idleResumeHandler), "guard player.rawValue == expect else {"),
                    true, "debug/idle-resume: 停播页指的不是 expect 那家就不发")
        expectEqual([sourceHas(idleResumeHandler, "case let .toggleFavorite(expect):\nguard controlAllowed(\"favorite\", expect: expect) else { return }\nPlaybackCoordinator.shared.toggleFavorited()"),
                     sourceHas(idleResumeHandler, "case let .seek(seconds, expect):\nguard controlAllowed(\"seek\", expect: expect) else { return }\nPlaybackCoordinator.shared.seek("),
                     sourceHas(idleResumeHandler, "case let .volume(percent, expect):\nguard controlAllowed(\"volume\", expect: expect) else { return }\nPlaybackCoordinator.shared.setVolume(percent)"),
                     sourceHas(sourceBody("private static func controlAllowed(", in: idleResumeHandler),
                               "let current = PlaybackCoordinator.shared.currentPlayerID\nguard LyrimuseDeepLink.DebugCommand.expectAllows(expect, currentPlayerID: current) else {"),
                     sourceHas(idleResumeHandler, "\"playerID\": p.currentPlayerID ?? \"\",")],
                    [true, true, true, true, true], "debug 控制 expect: 喜欢、跳转、音量发之前先核当前播放器,debug/state 报同一个 id")
        expectEqual(link("lyrimuse://debug/seek?seconds=99.7"), .debug(.seek(seconds: 99.7)), "debug: 跳转")
        expectEqual([link("lyrimuse://debug/seek?seconds=-1"), link("lyrimuse://debug/seek"), link("lyrimuse://debug/seek?seconds=nan"),
                     link("lyrimuse://debug/seek?seconds=1e20"), link("lyrimuse://debug/seek?seconds=86401")]
                        .allSatisfy { $0 == nil }, true, "debug: 跳转负数、没带、不是数、超过一天都认不出")
        expectEqual(link("lyrimuse://debug/seek?seconds=86400"), .debug(.seek(seconds: 86_400)), "debug: 跳转最多一天")
        expectEqual(link("lyrimuse://debug/simulate?title=T&duration=1e20&position=1e20&playing-duration=1e20"),
                    link("lyrimuse://debug/simulate?title=T"), "debug: 模拟的时长、位置离谱的当没带,不进换算")
        for leg in ["apple-music-script", "spotify-script", "kaset-script", "player-file", "foobar-slider", "cog-slider", "cog-playlist"] {
            expectEqual(link("lyrimuse://debug/knockout?leg=\(leg)&on=0").map { "\($0)" }?.contains("knockout") ?? false, true,
                        "debug: 拔腿开关认得 \(leg)")
        }
        expectEqual(link("lyrimuse://debug/reporting-switch-hint?bundle=com.tencent.QQMusicMac"),
                    .debug(.reportingSwitchHint(bundleID: "com.tencent.QQMusicMac")), "debug: 播放器开关提示")
        expectEqual(link("lyrimuse://debug/reporting-switch-hint") == nil && link("lyrimuse://debug/reporting-switch-hint?bundle=") == nil,
                    true, "debug: 播放器开关提示没带 bundle 认不出")
        expectEqual(link("lyrimuse://debug/volume?percent=35"), .debug(.volume(percent: 35)), "debug: 音量")
        expectEqual(link("lyrimuse://debug/volume?percent=101") == nil && link("lyrimuse://debug/volume") == nil, true,
                    "debug: 音量超出 0…100、没带取值都认不出")
        expectEqual([link("lyrimuse://debug/notch-volume?step=up"), link("lyrimuse://debug/notch-volume?step=Down"),
                     link("lyrimuse://debug/notch-volume"), link("lyrimuse://debug/notch-volume?step=left")],
                    [.debug(.notchVolume(up: true)), .debug(.notchVolume(up: false)), nil, nil],
                    "debug: 灵动岛调系统音量认 up / down,别的不认")
        expectEqual(link("lyrimuse://debug/notch-behavior?volume-key-banner=0"),
                    .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, volumeKeyBanner: false)),
                    "debug: 只关灵动岛按音量键时提示")
        expectEqual([link("lyrimuse://debug/notify-channel"), link("lyrimuse://debug/notify-channel?id="),
                     link("lyrimuse://debug/notify-channel?id=Legacy")],
                    [.debug(.editNotifyChannel(id: nil)), .debug(.editNotifyChannel(id: nil)), .debug(.editNotifyChannel(id: "Legacy"))],
                    "debug: 打开渠道编辑弹窗,没带 id 或空的是第一个,id 原样")
        expectEqual([link("lyrimuse://debug/notify-preview"), link("lyrimuse://debug/notify-preview?id=legacy&kind=Weekly"),
                     link("lyrimuse://debug/notify-preview?off=1"), link("lyrimuse://debug/notify-preview?kind=monthly")],
                    [.debug(.notifyPreview(id: "", kind: .daily)), .debug(.notifyPreview(id: "legacy", kind: .weekly)),
                     .debug(.notifyPreview(id: nil, kind: nil)), nil],
                    "debug: 打开渠道预览浮层,kind 默认每日、不分大小写,认不出的档不认,off=1 收起")
        expectEqual([link("lyrimuse://debug/notify-test-result?id=t1"), link("lyrimuse://debug/notify-test-result?off=1"),
                     link("lyrimuse://debug/notify-test-result"), link("lyrimuse://debug/notify-test-result?id=")],
                    [.debug(.notifyTestResult(id: "t1")), .debug(.notifyTestResult(id: nil)), nil, nil],
                    "debug: 渠道编辑弹窗显示某次测一下的结论,要带 id,off=1 清掉")
        expectEqual([link("lyrimuse://debug/hover-note?q=%E8%B6%8A%E5%8D%97"), link("lyrimuse://debug/hover-note?q=Zing%20"),
                     link("lyrimuse://debug/hover-note"), link("lyrimuse://debug/hover-note?q="),
                     link("lyrimuse://debug/hover-note?off=1"), link("lyrimuse://debug/hover-note?q=abc&off=1")],
                    [.debug(.hoverNote(query: "越南")), .debug(.hoverNote(query: "Zing")),
                     .debug(.hoverNote(query: nil)), .debug(.hoverNote(query: nil)),
                     .debug(.hoverNote(query: nil)), .debug(.hoverNote(query: nil))],
                    "debug: 悬停气泡,匹配文字去首尾空白、原样不转小写;没带、空、off=1 都是收回")
        expectEqual([link("lyrimuse://debug/force-hover?style=glass-row"), link("lyrimuse://debug/force-hover?style=Glass-List-Row"),
                     link("lyrimuse://debug/force-hover?style=glass-icon"), link("lyrimuse://debug/force-hover?style=glass-row&off=1"),
                     link("lyrimuse://debug/force-hover?off=1"), link("lyrimuse://debug/force-hover"),
                     link("lyrimuse://debug/force-hover?style=glass"), link("lyrimuse://debug/force-hover?style=glass-row&off=0")],
                    [.debug(.forceHover(style: .glassRow)), .debug(.forceHover(style: .glassListRow)),
                     .debug(.forceHover(style: .glassIcon)), .debug(.forceHover(style: nil)),
                     .debug(.forceHover(style: nil)), nil, nil, .debug(.forceHover(style: .glassRow))],
                    "debug: 强制悬停淡底,样式名不分大小写,off=1 收回,没带或认不出的样式不认")
        expectEqual(link("lyrimuse://debug/settings-search?q=%E7%BD%91%E9%A1%B5%E6%AD%8C%E8%AF%8D"),
                    .debug(.settingsSearch(query: "网页歌词")), "debug: 设置搜索,搜索词原样(不转小写)")
        expectEqual([link("lyrimuse://debug/settings-search?q=a&hold=20"), link("lyrimuse://debug/settings-search?q=a&hold=0"), link("lyrimuse://debug/settings-search?q=a&hold=x")],
                    [.debug(.settingsSearch(query: "a", hold: 20)), nil, nil], "debug: 设置搜索,高亮留几秒")
        expectEqual(link("lyrimuse://debug/settings-search") == nil && link("lyrimuse://debug/settings-search?q=%20") == nil, true,
                    "debug: 设置搜索没带词、只有空白都认不出")
        expectEqual(link("lyrimuse://debug/import-lyrics?path=/tmp/a%20b.lrc&path=rel.lrc&PATH=/tmp/a.tr.lrc"),
                    .debug(.importLyrics(paths: ["/tmp/a b.lrc", "/tmp/a.tr.lrc"])), "debug: 导入歌词文件,只认绝对路径、按顺序")
        expectEqual([link("lyrimuse://debug/lyrics-search-mute?source=qq"), link("lyrimuse://debug/lyrics-search-mute?source=qq&source=lrclib"),
                     link("lyrimuse://debug/lyrics-search-mute?source=qq&stored=0"), link("lyrimuse://debug/lyrics-search-mute?stored=0"),
                     link("lyrimuse://debug/lyrics-search-mute?off=1")],
                    [.debug(.lyricsSearchMute(sources: ["qq"], hidesStored: false)),
                     .debug(.lyricsSearchMute(sources: ["qq", "lrclib"], hidesStored: false)),
                     .debug(.lyricsSearchMute(sources: ["qq"], hidesStored: true)), .debug(.lyricsSearchMute(sources: [], hidesStored: true)),
                     .debug(.lyricsSearchMute(sources: [], hidesStored: false))],
                    "debug: 搜索歌词拿掉某几个源的候选、stored=0 当作存着的那一版读不到,off=1 收掉")
        expectEqual([link("lyrimuse://debug/lyrics-search-mute"), link("lyrimuse://debug/lyrics-search-mute?source="),
                     link("lyrimuse://debug/lyrics-search-mute?stored=1")],
                    [nil, nil, nil], "debug: 搜索歌词拿掉候选,不带源也不带 stored=0、源为空不认")
        expectEqual([link("lyrimuse://debug/lyrics-search-pad?count=30"), link("lyrimuse://debug/lyrics-search-pad?count=30&row-diff=0"),
                     link("lyrimuse://debug/lyrics-search-pad?off=1"), link("lyrimuse://debug/lyrics-search-pad"),
                     link("lyrimuse://debug/lyrics-search-pad?count=0"), link("lyrimuse://debug/lyrics-search-pad?count=61"),
                     link("lyrimuse://debug/lyrics-search-pad?count=x")],
                    [.debug(.lyricsSearchPad(count: 30, rowDiff: true)), .debug(.lyricsSearchPad(count: 30, rowDiff: false)),
                     .debug(.lyricsSearchPad(count: 0, rowDiff: true)), nil, nil, nil, nil],
                    "debug: 搜索歌词候选补满到 count 条、row-diff=0 关行上对照,off=1 收掉;没带、0、超过 60、不是数不认")
        let padLRC = "[ti:歌名]\n[00:01.00]第一句\n[00:05.00][00:20.00]第二句\n[00:09.00]第三句"
        let reversedPad = "[ti:歌名]\n[00:01.00]第三句\n[00:05.00][00:20.00]第二句\n[00:09.00]第一句"
        expectEqual([LyricsSearchDebugPadding.variant(padLRC, round: 2), LyricsSearchDebugPadding.variant(padLRC, round: 4),
                     LyricsSearchDebugPadding.variant(padLRC, round: 1), LyricsSearchDebugPadding.variant(padLRC, round: 3)],
                    ["[offset:400]\n" + padLRC, "[offset:500]\n" + padLRC,
                     "[re:lyrimuse-pad-1]\n" + reversedPad, "[re:lyrimuse-pad-3]\n" + reversedPad],
                    "debug/lyrics-search-pad: 双数加 [offset:] 整体错开,单数各句的字倒过来排、时间戳和 [ti:] 不动,各轮不重样")
        let muteDebugLinks = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/Settings/DebugDeepLinks.swift"), encoding: .utf8)) ?? ""
        let muteService = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/LyricsManager/LyricsSearchService.swift"), encoding: .utf8)) ?? ""
        let setMute = sourceBody("@MainActor static func setDebugMute(sources: [String], hidesStored: Bool)", in: muteService)
        expectEqual([sourceHas(sourceBody("private static func restore()", in: muteDebugLinks),
                               "LyricsSearchService.setDebugPad(count: 0, rowDiff: true)")
                         && sourceHas(muteDebugLinks, "case let .lyricsSearchPad(count, rowDiff):\nLyricsSearchService.setDebugPad(count: count, rowDiff: rowDiff)")
                         && sourceHas(sourceBody("@MainActor static func setDebugPad(count: Int, rowDiff: Bool)", in: muteService),
                                      "debugPadCount.withLock { $0 = count }\ndebugRowDiffOff = !rowDiff"),
                     sourceHas(sourceBody("private static func restore()", in: muteDebugLinks),
                               "LyricsSearchService.setDebugMute(sources: [], hidesStored: false)"),
                     sourceHas(muteDebugLinks, "case let .lyricsSearchMute(sources, hidesStored):\nLyricsSearchService.setDebugMute(sources: sources, hidesStored: hidesStored)"),
                     sourceHas(setMute, "debugMutedSources.withLock { $0 = Set(sources) }\ndebugHidesStored = hidesStored"),
                     sourceCount(muteService, "debugMutedSources.withLock { $0 = ") + sourceCount(muteDebugLinks, "debugMutedSources.withLock { $0 = ") == 1,
                     sourceCount(muteService, "debugHidesStored = hidesStored") == 1 && !sourceHas(muteDebugLinks, "debugHidesStored =")],
                    [true, true, true, true, true, true],
                    "debug/restore: 跟 ?off=1 一样经 setDebugPad / setDebugMute 清掉补满和关对照、拿掉的源和 stored=0,两组状态各只在一处写(11 章决策 193、194)")
        let padVariant = sourceBody("nonisolated private static func debugVariant(_ c: Candidate, round: Int) -> Candidate", in: muteService)
        expectEqual(["lyricsRomaGenerated", "songLanguage", "lyricsKana", "sourceURL", "onDevice"]
                        .filter { !sourceHas(padVariant, "v.\($0) = c.\($0)") },
                    [], "debug/lyrics-search-pad: 变体照抄构造参数之外的内容字段(台语候选的引擎台罗、语种等),预览跟原候选一样")
        expectEqual(link("lyrimuse://debug/import-lyrics"), .debug(.importLyrics(paths: [])),
                    "debug: 导入歌词文件不带 path 是空列表(窗口弹选文件框)")
        expectEqual(link("lyrimuse://debug/import-lyrics?path=x.lrc") == nil, true,
                    "debug: 导入歌词文件带了 path 却没有绝对路径认不出")
        expectEqual(link("lyrimuse://debug/import-lyrics-folder?path=/Users/a/%E6%AD%8C%E8%AF%8D"),
                    .debug(.importLyricsFolder(path: "/Users/a/歌词")), "debug: 导入歌词文件夹,路径原样")
        expectEqual(link("lyrimuse://debug/import-lyrics-folder") == nil && link("lyrimuse://debug/import-lyrics-folder?path=rel") == nil, true,
                    "debug: 导入歌词文件夹没带绝对路径认不出")
        expectEqual(link("lyrimuse://debug/font-import?path=/Users/a/%E5%AD%97%20%E4%BD%93.ttf"),
                    .debug(.fontImport(path: "/Users/a/字 体.ttf")), "debug: 导入字体,路径原样")
        expectEqual(link("lyrimuse://debug/font-import") == nil && link("lyrimuse://debug/font-import?path=rel.ttf") == nil, true,
                    "debug: 导入字体没带绝对路径认不出")
        expectEqual(link("lyrimuse://debug/font-remove?family=Lyrimuse%20Test%20Font"), .debug(.fontRemove(family: "Lyrimuse Test Font")),
                    "debug: 删除导入字体,族名原样(不转小写)")
        expectEqual(link("lyrimuse://debug/font-remove") == nil && link("lyrimuse://debug/font-remove?family=") == nil, true,
                    "debug: 删除导入字体没带族名认不出")
        expectEqual([link("lyrimuse://debug/font-family?surface=Mini&family=Lyrimuse%20Test%20Font"),
                     link("lyrimuse://debug/font-family?surface=overlay&family="), link("lyrimuse://debug/font-family?surface=notch")],
                    [.debug(.fontFamily(surface: "mini", family: "Lyrimuse Test Font")),
                     .debug(.fontFamily(surface: "overlay", family: "")), .debug(.fontFamily(surface: "notch", family: ""))],
                    "debug: 设某处字体,surface 不分大小写,family 空或不带是系统字体")
        expectEqual(link("lyrimuse://debug/font-family?surface=dock&family=X") == nil && link("lyrimuse://debug/font-family?family=X") == nil,
                    true, "debug: 设某处字体,surface 不在名单里认不出")
        expectEqual([link("lyrimuse://debug/import-library"), link("lyrimuse://debug/import-watch?path=/Users/a/x"),
                     link("lyrimuse://debug/import-watch?off=1")],
                    [.debug(.importLibrary), .debug(.importWatch(path: "/Users/a/x")), .debug(.importWatch(path: nil))],
                    "debug: 导入库面板、设监视文件夹、停止监视")
        expectEqual([link("lyrimuse://debug/manager-decision"), link("lyrimuse://debug/manager-decision?key="),
                     link("lyrimuse://debug/manager-decision?key=A%7CB%7CC")],
                    [.debug(.managerDecision(key: nil)), .debug(.managerDecision(key: nil)), .debug(.managerDecision(key: "A|B|C"))],
                    "debug: 歌词管理解析决策面板,没带 key / 空 key 是详情页那条,键原样")
        expectEqual(link("lyrimuse://debug/lyrics-search?key=A%7CB%7CC"), .debug(.lyricsSearch(key: "A|B|C")),
                    "debug: 按写法键开搜索歌词窗口,键原样")
        let searchInBackground = URL(string: "lyrimuse://debug/lyrics-search?key=A%7CB%7CC&background=1")!
        expectEqual(link(searchInBackground.absoluteString) == .debug(.lyricsSearch(key: "A|B|C"))
                    && LyrimuseDeepLink.wantsBackground(searchInBackground), true,
                    "debug: 按写法键开搜索歌词窗口可带 background=1,不影响认哪条链接")
        expectEqual([link("lyrimuse://debug/lyrics-writeback?step=open"), link("lyrimuse://debug/lyrics-writeback?step=confirm"),
                     link("lyrimuse://debug/lyrics-writeback?step=cancel")],
                    [.debug(.lyricsWriteback(step: "open")), .debug(.lyricsWriteback(step: "confirm")),
                     .debug(.lyricsWriteback(step: "cancel"))], "debug: 写入歌曲文件的三步")
        expectEqual(link("lyrimuse://debug/lyrics-writeback") == nil && link("lyrimuse://debug/lyrics-writeback?step=write") == nil, true,
                    "debug: 写入歌曲文件认不出的步骤不收")
        expectEqual(link("lyrimuse://debug/simulate?title=x&file=/Users/a/b%20c.mp3&file_player=com.apple.Music"),
                    .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true,
                                     localFile: "/Users/a/b c.mp3", localFilePlayer: "com.apple.Music")),
                    "debug: 模拟播放带本地文件和它的播放器")
        expectEqual(link("lyrimuse://debug/simulate?title=x&file=rel.mp3"),
                    .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true)),
                    "debug: 模拟播放的本地文件不是绝对路径就不认")
        expectEqual([link("lyrimuse://debug/simulate?title=x&lyrics=/tmp/a%20b.lrc"), link("lyrimuse://debug/simulate?title=x&lyrics=a.lrc")],
                    [.debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true, lyricsPath: "/tmp/a b.lrc")),
                     .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true))],
                    "debug: 模拟播放自带歌词文件,不是绝对路径就不认")
        expectEqual(link("lyrimuse://debug/lyrics-search") == nil && link("lyrimuse://debug/lyrics-search?key=") == nil, true,
                    "debug: 搜索歌词窗口没带写法键认不出")
        expectEqual(link("lyrimuse://debug/import-watch") == nil && link("lyrimuse://debug/import-watch?path=rel") == nil, true,
                    "debug: 监视文件夹没带绝对路径也没说停止,认不出")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ rel: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let debug = source("lyrimuse/Settings/DebugDeepLinks.swift")
        expectEqual(debug.contains("static let enabledKey = \"debug:deepLinks\"")
                    && debug.contains("guard isEnabled else {"), true,
                    "debug: 只在本机偏好 debug:deepLinks 打开时执行(网页改不了本机偏好)")
        expectEqual(debug.contains("enabledKey = \"np:"), false, "debug: 开关键不带 np: 前缀,导出配置不带走")
        let fontSetter = sourceBody("private static func setFontFamily(", in: debug)
        for surface in LyrimuseDeepLink.fontFamilySurfaces {
            expectEqual(sourceHas(fontSetter, "case \"\(surface)\": s."), true, "debug: font-family 的 \(surface) 在 App 侧有对应的设置")
        }
        let lyricsWindowLookup = sourceBody("private static var visibleLyricsWindow: NSWindow? {", in: debug)
        expectEqual(sourceHas(lyricsWindowLookup, "$0.identifier?.rawValue.hasPrefix(\"lyrics-window\") == true")
                    && !lyricsWindowLookup.contains("== \"lyrics-window\""), true,
                    "debug: 兜底找完整歌词窗口按场景 id 前缀认(标识可能是 lyrics-window-AppWindow-N)")
        // 开窗入口一律走 WindowActivation,background=1 时才能不抢焦点;漏一处那一处就照样抢。
        let scene = source("lyrimuse/MenuBar/MenuBarSceneActions.swift")
        expectEqual(scene.contains("NSApp.activate(ignoringOtherApps: true)"), false,
                    "后台开窗: 开窗入口不直接激活 App,走 WindowActivation.activateApp()")
        // 已开着的场景窗再 openWindow 会 makeKeyAndOrderFront,处理深链时窗口服务器借这一下把 App 切到前台(14 章决策 197)。
        let sceneOpens = scene.components(separatedBy: "openWindowAction(id:").count - 1
        let viaOpenScene = scene.components(separatedBy: "WindowActivation.openScene(").count - 1
        expectEqual(viaOpenScene >= 7 && sceneOpens - viaOpenScene == 1, true,
                    "后台开窗: 歌词管理 / 歌词窗口两处 / 搜索小窗 / 分享 / 本次更新 / 引导都走 openScene,只有启动重开直接 openWindow")
        expectEqual(sourceHas(sourceBody("static func presentSettings(", in: scene),
                              #"if WindowActivation.surfaceIfOnScreen("settings") { return } WindowActivation.activateApp()"#),
                    true, "后台开窗: 设置窗口开着时只摆到最前,不再走菜单项(那条路 makeKeyAndOrderFront)")
        // 迷你是面板、没有场景 id:按 "lyrics-window" 找到的是交接时关掉、SwiftUI 留着的完整那扇,摆上来就是两扇同在。
        let surfaceRouter = source("lyrimuse/Settings/DeepLinkRouter.swift")
        let surfaced = sourceBody("private static func sceneToSurface(", in: surfaceRouter)
        expectEqual(sourceHas(sourceBody("static func handle(", in: surfaceRouter),
                              "if background, let scene = sceneToSurface(for: link) { WindowActivation.surface(identifier: scene) }")
                    && sourceHas(surfaced, "guard let scene = sceneID(for: link) else { return nil }")
                    && sourceHas(surfaced, "if scene == \"lyrics-window\", UserDefaults.standard.bool(forKey: LyricsWindowSession.miniModeKey) { return nil }")
                    && !sourceHas(surfaceRouter, "if background, let scene = sceneID(for: link)"), true,
                    "后台开窗: 歌词窗口这一下之后是迷你就不摆完整那扇(切回迷你、开成迷你时不会冒出两扇)")
        // debug/restore 把存着的值放回原样:改过的写回,原来没存过的删掉,没动过的不写。
        do {
            let d = InMemoryUserDefaults.make()!
            d.set(true, forKey: "follows"); d.set("#FFFFFFFF", forKey: "stroke"); d.set(1270.0, forKey: "width")
            let snapshot = StoredKeySnapshot(keys: ["follows", "stroke", "width", "rainbow", "opacity"], in: d)
            d.set(false, forKey: "follows"); d.set("#000000A6", forKey: "stroke"); d.set(false, forKey: "rainbow")
            d.set(0.0, forKey: "opacity"); d.set(1, forKey: "other")
            expectEqual(snapshot.restore(in: d), ["follows", "stroke", "rainbow", "opacity"], "debug/restore: 只动变了的键")
            expectEqual([d.object(forKey: "follows") as? Bool == true, d.string(forKey: "stroke") == "#FFFFFFFF", d.double(forKey: "width") == 1270,
                         d.object(forKey: "rainbow") == nil, d.object(forKey: "opacity") == nil, d.integer(forKey: "other") == 1],
                        [true, true, true, true, true, true], "debug/restore: 改过的写回原值,原来没存过的变回没存过,别的键不碰")
            expectEqual(snapshot.restore(in: d), [], "debug/restore: 已经是原样就什么都不写")
        }
        // 记点忘了还原就退出:只退回深链写过、此刻还是那个值的(14 章决策 378)。
        do {
            let d = InMemoryUserDefaults.make()!, keys = ["theme", "width", "opacity", "notch", "fade", "line"]
            func shot() -> StoredKeySnapshot { StoredKeySnapshot(keys: keys, in: d) }
            var writes = StoredKeyWrites()
            func link(_ change: () -> Void) { let before = shot(); change(); writes.note(from: before, to: shot()) }
            d.set("red", forKey: "theme"); d.set(1270.0, forKey: "width"); d.set(true, forKey: "notch"); d.set(1.0, forKey: "line")
            link { d.set("blue", forKey: "theme"); d.set(800.0, forKey: "width"); d.set(0.5, forKey: "opacity"); d.set(true, forKey: "fade") }
            link { d.set("green", forKey: "theme") }
            // 用户自己:改宽度(深链写过)、关灵动岛(深链没碰过)、改行距,之后深链又写了一次行距。
            d.set(1000.0, forKey: "width"); d.set(false, forKey: "notch"); d.set(2.0, forKey: "line")
            link { d.set(3.0, forKey: "line") }
            link { d.removeObject(forKey: "fade") }
            expectEqual(writes.undo(in: d), ["line", "opacity", "theme"], "debug/restore(退出): 只动深链写过、没再被改的键")
            expectEqual([d.string(forKey: "theme") == "red", d.double(forKey: "width") == 1000, d.object(forKey: "opacity") == nil,
                         d.object(forKey: "notch") as? Bool == false, d.object(forKey: "fade") == nil, d.double(forKey: "line") == 2],
                        [true, true, true, true, true, true], "debug/restore(退出): 深链连写两次回到头一次之前,用户改过的留着,原来没存过的删掉")
            expectEqual(writes.undo(in: d), [], "debug/restore(退出): 退回过一次就不再动")
        }
        do {
            let settings = source("lyrimuse/Settings/AppSettings.swift"), links = source("lyrimuse/Settings/DebugDeepLinks.swift")
            let keys = sourceBody("static let debugCheckpointKeys = [", in: settings)
            let theme = sourceBody("func apply(to settings: AppSettings) {", in: source("lyrimuse/Settings/ColorTheme.swift"))
                .components(separatedBy: "settings.").dropFirst().map { String($0.prefix { $0.isLetter }) }
            let layout = sourceBody("@MainActor init(_ s: AppSettings) {", in: links)
                .components(separatedBy: "= s.").dropFirst().map { String($0.prefix { $0.isLetter }) }
            expectEqual([theme.count >= 11, layout.count >= 8], [true, true], "debug/restore: 读得到主题和排版各写哪些设置")
            // 退出时只认这份键单,`restoreSettings` 单独设回去的开关也要在里面。
            let typed = sourceBody("private static func restoreSettings(_ saved: Checkpoint) {", in: links)
                .components(separatedBy: "if s.").dropFirst().map { String($0.prefix { $0.isLetter }) }
            expectEqual([typed.count >= 15, typed.filter { !keys.contains("Keys.\($0),") } == []], [true, true],
                        "debug/restore: 还原时设回去的每个开关,退出时那份键单里都有")
            // 背景是计算属性，调试快照按它实际写入的两个键还原。
            let themeKeys = theme.flatMap { $0 == "overlayBackgroundStyle" ? ["overlayBackgroundGlass", "overlayUsesLiquidGlass"] : [$0] }
            expectEqual((themeKeys + layout + ["overlayFadeOnHover", "overlayHoverOpacity", "overlayHoverControlsTrigger", "classicOverlayEnabled"])
                            .filter { !keys.contains("Keys.\($0),") }, [],
                        "debug/restore: 换主题、改排版、开淡化写的每个键都连存没存过一起记下")
            let quit = sourceBody("func applicationShouldTerminate(_ sender: NSApplication)", in: source("lyrimuse/AppDelegate.swift"))
            let put = quit.range(of: "DebugDeepLinks.restoreSettingsBeforeQuit()"), mirror = quit.range(of: "AppSettingsMirror.write()")
            expectEqual(put != nil && mirror != nil && put!.lowerBound < mirror!.lowerBound, true,
                        "debug/restore: 记过点、没还原就退出(别的会话装机重启 App)时先把设置放回去,赶在写镜像之前")
            expectEqual(sourceHas(sourceBody("private static func restoreSettings(_ saved: Checkpoint) {", in: links),
                                  "saved.overlayLayout.apply(to: s)")
                        && sourceHas(sourceBody("private static func restoreSettings(_ saved: Checkpoint) {", in: links),
                                     "let keys = saved.stored.restore(in: .standard)"), true,
                        "debug/restore: 排版那几项跟着还原,最后把存着的值放回原样")
            let router = source("lyrimuse/Settings/DeepLinkRouter.swift")
            let beforeQuit = sourceBody("static func restoreSettingsBeforeQuit() {", in: links)
            expectEqual([sourceHas(router, "DebugDeepLinks.linkWillRun()\ndefer { DebugDeepLinks.linkDidRun() }"),
                         sourceHas(beforeQuit, "let keys = linkWrites.undo(in: .standard)"), sourceBytes(beforeQuit, contain: "restoreSettings(saved)"),
                         sourceHas(sourceBody("private static func noteLinkWrites() {", in: links), "linkWrites.note(from: before, to: now)\nlinkBaseline = now")],
                        [true, true, false, true], "debug/restore(退出): 每条深链前后各拍一份,退出时只退深链写的,不整份还原")
        }
        // debug/restore 对歌词窗口:按记下时的形态回去,迷你面板也算开着;切回、开回都不关窗(关窗把「开着」记成没开)。
        let plan = DebugLyricsWindowRestore.plan
        expectEqual([plan(.mini, .full), plan(.full, .mini), plan(.mini, nil), plan(.full, nil)],
                    [.show(mini: true), .show(mini: false), .show(mini: true), .show(mini: false)],
                    "debug/restore: 记下时开着,形态变了或被关了就按记下的形态切回 / 开回")
        expectEqual([plan(nil, .mini), plan(nil, .full), plan(nil, nil), plan(.mini, .mini), plan(.full, .full)],
                    [.close, .close, .keep, .keep, .keep],
                    "debug/restore: 记下时没开就关掉此刻那扇(迷你面板也关),形态没变不动")
        let restoreWindows = sourceBody("private static func restoreLyricsWindow(", in: debug)
        expectEqual([sourceHas(sourceBody("private static func lyricsWindowForm(", in: debug),
                               "if LyricsMiniPanelHost.panel != nil { return .mini }"),
                     sourceHas(debug, "lyricsWindow: lyricsWindowForm(),"),
                     sourceHas(sourceBody("private static func restore()", in: debug), "restoreLyricsWindow(saved)"),
                     !debug.contains("\"lyrics-manager\", \"lyrics-window\""),
                     sourceHas(restoreWindows, "switch DebugLyricsWindowRestore.plan(saved: saved.lyricsWindow, now: now) {"),
                     sourceHas(restoreWindows, "WindowActivation.beginBackground() LyrimuseActionRunner.perform(.toggleLyricsWindowMiniHotkey, on: mini)")],
                    [true, true, true, true, true, true],
                    "debug/restore: 记下迷你面板,歌词窗口不按场景 id 关,按形态走切换动作、不激活 App")
        // debug/restore 关隐身开的场景窗(含「搜索歌词…」小窗):没记下、记下时就开着也关;还在等列表的 debug/lyrics-search 作废(14 章决策 227)。
        let restoreBody = sourceBody("private static func restore()", in: debug)
        let openSearch = sourceBody("private static func openLyricsSearch(", in: debug)
        expectEqual([sourceHas(debug, "private static let sceneIDs = [\"settings\", \"lyrics-manager\", \"lyrics-quick-search\","),
                     sourceHas(restoreBody, "for (id, window) in openSceneWindows() where WindowActivation.isHidden(window) || saved?.sceneWindows.contains(id) == false {"),
                     (restoreBody.range(of: "openSceneWindows()")?.lowerBound ?? restoreBody.endIndex)
                        < (restoreBody.range(of: "guard let saved else {")?.lowerBound ?? restoreBody.startIndex),
                     sourceHas(restoreBody, "lyricsSearchGeneration += 1"),
                     sourceHas(openSearch, "guard generation == lyricsSearchGeneration else { return }")],
                    [true, true, true, true, true],
                    "debug/restore: 隐身开的场景窗(含搜索歌词小窗)不管有没有记下一律关,晚开的 debug/lyrics-search 作废")
        let closeHidden = sourceBody("private static func closeHidden(", in: source("lyrimuse/Settings/WindowActivation.swift"))
        expectEqual(sourceHas(source("lyrimuse/Settings/WindowActivation.swift"),
                              "NSWindow.willCloseNotification, object: window, queue: .main) { _ in MainActor.assumeIsolated { closeHidden(window, key: key) } }")
                    && sourceHas(closeHidden, "window.animationBehavior = .none DispatchQueue.main.async { window.animationBehavior = behavior restore(key) }"), true,
                    "隐身开窗: 压着的窗口关掉时不放关窗动画,收下去之后才还回原层级(不在用户屏幕上闪、锁屏时不卡在屏上)")
        expectEqual(sourceHas(sourceBody("static func window(named name: String) -> NSWindow? {", in: debug),
                              "case \"lyrics-window\": return visibleLyricsWindow"), true,
                    "debug: snapshot / window-click / window-key / drag-region 的 lyrics-window 也认迷你面板")
        let activation = source("lyrimuse/Settings/WindowActivation.swift")
        expectEqual(sourceHas(sourceBody("static func openScene(", in: activation),
                              "if surfaceIfOnScreen(identifier) { return } activateApp() open()"),
                    true, "后台开窗: openScene 先看窗口在不在屏上,在就不再 open;不带 background 时照旧激活再开")
        expectEqual(sourceHas(sourceBody("static func surfaceIfOnScreen(", in: activation),
                              "guard isBackground, let window = window(matching: identifier, visibleOnly: true) else { return false } if isInvisible, !isHidden(window) { return true } window.orderFrontRegardless()"),
                    true, "后台开窗: 只在 background=1 那一段、窗口可见时跳过 openWindow,摆到最前不当 key;隐身开窗不动用户屏上那扇")
        // 隐身开窗(invisible=1):开窗入口先 prepareOpen(复用的那扇先压下去 / 正常打开时还回原层级),开完当场压新窗口。
        expectEqual([sourceHas(sourceBody("static func openScene(", in: activation),
                               "prepareOpen(identifier) if surfaceIfOnScreen(identifier) { return } activateApp() open() hideNewWindows()"),
                     sourceHas(sourceBody("static func presentSettings(", in: scene),
                               #"WindowActivation.prepareOpen("settings") if WindowActivation.surfaceIfOnScreen("settings")"#),
                     sourceHas(source("lyrimuse/UI/LyricsWindowView.swift"),
                               #"static func open(scene openScene: () -> Void) {"#)
                        && sourceHas(sourceBody("static func open(scene openScene: () -> Void) {", in: source("lyrimuse/UI/LyricsWindowView.swift")),
                                     #"WindowActivation.prepareOpen("lyrics-window")"#),
                     sourceHas(source("lyrimuse/Settings/DeepLinkRouter.swift"), "if invisible { WindowActivation.beginInvisible(scenes: invisibleScenes(for: link)) }"),
                     sourceHas(activation, "static let invisibleLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 2)"),
                     sourceHas(sourceBody("private static func hide(", in: activation), "NSWindow.willCloseNotification")],
                    [true, true, true, true, true, true],
                    "隐身开窗: 设置 / 场景窗 / 歌词窗口入口都先 prepareOpen,压到墙纸后面(桌面层减二),关窗还原层级")
        // 要开的那扇已经在用户屏幕上:隐身深链整条不做(不替用户翻页、不在用户那扇上弹面板),记一行原因;判断在 beginInvisible 之前(14 章决策 306)。
        let skipHandle = sourceBody("static func handle(", in: source("lyrimuse/Settings/DeepLinkRouter.swift"))
        let skipAt = skipHandle.range(of: "WindowActivation.isShownToUser(scene)")?.lowerBound ?? skipHandle.endIndex
        let beginAt = skipHandle.range(of: "WindowActivation.beginInvisible(")?.lowerBound ?? skipHandle.startIndex
        expectEqual([sourceHas(skipHandle, "if invisible, let scene = sceneID(for: link), WindowActivation.isShownToUser(scene) {"),
                     sourceHas(skipHandle, #"window is on screen") return } let background = invisible || LyrimuseDeepLink.wantsBackground(url)"#),
                     skipAt < beginAt,
                     sourceHas(sourceBody("static func isShownToUser(", in: activation),
                               "guard let window = window(matching: identifier, visibleOnly: true) else { return false } return !isHidden(window)")],
                    [true, true, true, true],
                    "隐身开窗: 那扇窗用户开着、在屏上时整条跳过并记日志,不动用户的窗口")
        // 验证时按窗口列表找隐身窗口:check-windows 不能滤掉桌面层以下的窗口,隐身开的标 hidden(14 章决策 306)。
        let checkWindows = (try? String(contentsOf: root.deletingLastPathComponent().appendingPathComponent("scripts/check-windows.swift"),
                                        encoding: .utf8)) ?? ""
        let windowListCalls = checkWindows.components(separatedBy: "CGWindowListCopyWindowInfo(").dropFirst()
        expectEqual([!windowListCalls.isEmpty,
                     windowListCalls.allSatisfy { !$0.prefix(while: { $0 != ")" }).contains("excludeDesktopElements") },
                     sourceHas(checkWindows, "let desktopLevel = Int(CGWindowLevelForKey(.desktopWindow))"),
                     sourceHas(sourceBody("func kind(of w: WindowInfo) -> String {", in: checkWindows),
                               #"if w.layer < desktopLevel { return "hidden " }"#)],
                    [true, true, true, true],
                    "check-windows: 列出隐身开窗压在墙纸后面的窗口、标 hidden,不按桌面元素滤掉")
        // 隐身开窗的几处漏口(14 章决策 221):切迷你当场建的面板、「歌词窗口 › 搜索」连带开的歌词窗口、不经 prepareOpen 摆出来的压着的窗口。
        let invisibleRouter = source("lyrimuse/Settings/DeepLinkRouter.swift")
        expectEqual([sourceHas(invisibleRouter, "defer { if invisible { WindowActivation.hideNewWindows() WindowActivation.endInvisible(scene: MenuBarPanelController.invisibleScene) } if background, let scene = sceneToSurface(for: link)"),
                     sourceHas(sourceBody("private static func invisibleScenes(", in: invisibleRouter),
                               #"if case .lyricsWindowSearch = link { scenes.insert("lyrics-window") }"#),
                     sourceHas(sourceBody("static func make(frame: NSRect) -> LyricsMiniPanel {", in: source("lyrimuse/UI/LyricsMiniPanel.swift")),
                               #"self.panel = panel WindowActivation.hideBeforeShowing(panel, scene: "lyrics-window")"#),
                     sourceHas(sourceBody("private static func hide(", in: activation),
                               "NSWindow.didBecomeKeyNotification, object: window, queue: .main) { _ in MainActor.assumeIsolated { guard !isInvisible, !isActivating else { return } restore(key) } }"),
                     sourceHas(sourceBody("private static func invisibleScene(of window: NSWindow) -> String? {", in: activation),
                               #"if window is LyricsMiniPanel { return invisibleScenes.contains("lyrics-window") ? "lyrics-window" : nil }"#),
                     sourceHas(sourceBody("static func open(scene openScene: () -> Void) {", in: source("lyrimuse/UI/LyricsWindowView.swift")),
                               #"if !(WindowActivation.isInvisible && LyricsMiniPanelHost.panel?.isVisible == true) { WindowActivation.prepareOpen("lyrics-window") }"#)],
                    [true, true, true, true, true, true],
                    "隐身开窗: 深链处理完都扫一次、搜索连带歌词窗口、新面板上屏前就压下、压着的窗口当 key 时还原、面板开着时不预压完整那扇")
        // `debug/lyrics-mini` 另开的面板:隐身时压下,收掉后还原开之前记下的键、登记的那扇和遥控绑定,`debug/restore` 一并收掉。
        let miniDebug = source("lyrimuse/UI/LyricsMiniPanel.swift")
        expectEqual([sourceHas(sourceBody("private static func invisibleScenes(", in: invisibleRouter),
                               #"if case .debug(.lyricsMiniPanel(on: true)) = link { scenes.insert("lyrics-window") }"#),
                     sourceHas(sourceBody("private static func open() {", in: miniDebug), "guard LyricsMiniPanelHost.panel == nil else {"),
                     sourceHas(sourceBody("private static func close() {", in: miniDebug),
                               "for key in LyricsWindowSession.debugMiniPanelKeys { if let value = opened.defaults[key] { store.set(value, forKey: key) } else { store.removeObject(forKey: key) } } LyricsWindowSession.window = opened.sessionWindow LyricsWindowRemote.shared.rebind(opened.remote)"),
                     sourceHas(sourceBody("private static func restore() {", in: source("lyrimuse/Settings/DebugDeepLinks.swift")),
                               "endSimulation() LyricsMiniPanelDebug.set(false)")],
                    [true, true, true, true],
                    "debug/lyrics-mini: 隐身时压下、已有面板不开、收掉后还原键和绑定、debug/restore 一并收掉")
        // `debug/position-hint`:隐身时压下、收起时放掉,不碰「已经看过」的记录。
        let hint = source("lyrimuse/MenuBar/MenuBarPositionHint.swift")
        let hintDebug = sourceBody("func setDebugPositionHint(_ on: Bool) {", in: source("lyrimuse/MenuBar/MenuBarStatusItem.swift"))
        expectEqual([sourceHas(sourceBody("private static func invisibleScenes(", in: invisibleRouter),
                               "if case .debug(.positionHint(on: true)) = link { scenes.insert(MenuBarPositionHintController.invisibleScene) }"),
                     sourceHas(sourceBody("func show(relativeTo button: NSStatusBarButton) {", in: hint), "WindowActivation.hideOwned(window)"),
                     sourceHas(sourceBody("private func teardown() {", in: hint), "WindowActivation.releaseOwned(hiddenWindow)"),
                     hintDebug.contains("positionHintController.show(") && !hintDebug.contains("hasShownMenuBarPositionHint")],
                    [true, true, true, true],
                    "debug/position-hint: 隐身时压下、收起时放掉,不改「已经看过」的记录")
        // `debug/idle-preview`:隐身时上屏前压下,窗口 identifier 跟场景同名;外观只设在这扇窗、摆法走 environment 不写偏好,
        // `debug/restore` 一并收掉。
        let idlePreview = source("lyrimuse/UI/IdleStandbyPreview.swift")
        expectEqual([sourceHas(sourceBody("private static func invisibleScenes(", in: invisibleRouter),
                               "if case .debug(.idlePreview(.some)) = link { scenes.insert(IdlePreviewDebug.scene) }"),
                     sourceHas(idlePreview, "w.identifier = NSUserInterfaceItemIdentifier(scene)"),
                     sourceHas(idlePreview, "WindowActivation.hideBeforeShowing(target, scene: scene)\ntarget.orderFront(nil)"),
                     sourceHas(idlePreview, ".environment(\\.idlePreviewOverride, override)"),
                     !sourceBytes(idlePreview, contain: "UserDefaults"),
                     sourceHas(sourceBody("private static func restore() {", in: source("lyrimuse/Settings/DebugDeepLinks.swift")),
                               "LyricsMiniPanelDebug.set(false) IdlePreviewDebug.set(nil)")],
                    [true, true, true, true, true, true],
                    "debug/idle-preview: 隐身时上屏前压下、不写偏好、debug/restore 一并收掉")
        // App 切到前台时 AppKit 把隐身开窗时记下的 key 窗口重新当 key:这一下不还原层级,切完 key 交给看得见的窗口;
        // 点 Dock 不把压着的窗口摆出来(14 章决策 313)。
        let watch = sourceBody("private static func watchActivation() {", in: activation)
        expectEqual([sourceHas(sourceBody("private static func hide(", in: activation),
                               "window.level = invisibleLevel watchActivation()"),
                     sourceHas(watch, "NSApplication.willBecomeActiveNotification, object: nil, queue: nil) { _ in MainActor.assumeIsolated { isActivating = true } }"),
                     sourceHas(watch, "NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in DispatchQueue.main.async { MainActor.assumeIsolated { isActivating = false handKeyAwayFromHidden() } } }"),
                     sourceHas(sourceBody("private static func handKeyAwayFromHidden() {", in: activation),
                               "guard let keyWindow = NSApp.keyWindow, isHidden(keyWindow) else { return } NSApp.orderedWindows.first { $0.isVisible && !isHidden($0) && $0.canBecomeMain }?.makeKey()"),
                     sourceHas(sourceBody("static func bringOpenWindowsForward() -> BringForwardResult {",
                                          in: source("lyrimuse/Settings/AuxiliaryWindowActivation.swift")),
                               "let open = openAuxiliaryWindows().filter { !WindowActivation.isHidden($0) }")],
                    [true, true, true, true, true],
                    "隐身开窗: App 切到前台那一下当 key 不还原,切完 key 交给看得见的窗口,点 Dock 不摆出压着的窗口")
        // 切前台后压着的那扇仍是 key 时,主菜单「设置…」/「窗口」菜单再摆它不发 didBecomeKey:菜单发 action 之前就还原(14 章决策 314)。
        let menuWatch = sourceBody("private static func watchMenuActions() {", in: activation)
        expectEqual([sourceHas(sourceBody("private static func hide(", in: activation),
                               "watchActivation() watchMenuActions() }"),
                     sourceHas(menuWatch, "NSMenu.willSendActionNotification, object: nil, queue: nil)"),
                     sourceHas(menuWatch, "guard !isInvisible, let item = note.userInfo?[\"MenuItem\"] as? NSMenuItem else { return }"),
                     sourceHas(menuWatch, "if MenuBarSceneActions.isSettingsItem(item) { reveal(scene: \"settings\") }"),
                     sourceHas(menuWatch, "if let window = item.target as? NSWindow { restore(ObjectIdentifier(window)) }"),
                     sourceHas(sourceBody("private static func mainMenuSettingsItem() -> NSMenuItem? {",
                                          in: source("lyrimuse/MenuBar/MenuBarSceneActions.swift")),
                               "submenu.items.first(where: isSettingsItem)"),
                     sourceHas(sourceBody("static func isSettingsItem(_ item: NSMenuItem) -> Bool {",
                                          in: source("lyrimuse/MenuBar/MenuBarSceneActions.swift")),
                               "item.keyEquivalent == \",\" && item.keyEquivalentModifierMask == .command")],
                    [true, true, true, true, true, true, true],
                    "隐身开窗: 主菜单「设置…」和「窗口」菜单发 action 之前还原压着的窗口,不靠 didBecomeKey")
        // 菜单栏面板隐身打开(14 章决策 262):面板不是场景窗,由面板自己认场景名、上屏前压下;不装「点到外面就收」那几样;
        // 状态栏不反白、不挡重建和悬停三键;用户自己开着的面板不动;隐身那扇被正常请求收掉后照常打开;debug/restore 收掉。
        let panelSource = source("lyrimuse/MenuBar/MenuBarPanel.swift")
        let panelOpen = sourceBody("private func open(quick: PanelQuickTarget?, editing: Bool, anchorWindow: NSWindow?) {", in: panelSource)
        let statusItem = source("lyrimuse/MenuBar/MenuBarStatusItem.swift")
        expectEqual([sourceHas(sourceBody("private static func invisibleScenes(", in: invisibleRouter),
                               "if opensMenuBarPanel(link) { scenes.insert(MenuBarPanelController.invisibleScene) }"),
                     sourceHas(sourceBody("private static func opensMenuBarPanel(", in: invisibleRouter),
                               "case .menuBarPanel, .action(.toggleMenuBarPanelHotkey, _, _, _): return true"),
                     sourceHas(panelOpen, "isInvisible = invisibleRequest"),
                     sourceHas(panelOpen, "if !isInvisible { installDismissWatchers(for: window) }"),
                     sourceHas(panelOpen, "if isInvisible { WindowActivation.hideOwned(window) } window.orderFrontRegardless()"),
                     sourceHas(sourceBody("private func setGalleryVisible(", in: panelSource),
                               "if isInvisible { WindowActivation.hideOwned(window) } window.orderFrontRegardless()"),
                     sourceHas(sourceBody("func close() {", in: panelSource), "window.orderOut(nil) WindowActivation.releaseOwned(window)"),
                     sourceHas(sourceBody("private func closeForToggle() -> Bool {", in: panelSource),
                               "if yieldsToShownPanel { return true } let wasInvisible = isInvisible close() return !wasInvisible || invisibleRequest"),
                     panelSource.components(separatedBy: "if closeForToggle() { return }").count - 1 == 2,
                     sourceHas(sourceBody("static func isHidden(", in: activation), "|| ownedHidden.contains(ObjectIdentifier(window))"),
                     sourceHas(statusItem, "let highlighted = on && !self.panelController.isInvisible && self.panelController.isAnchored(to: self.statusItem?.button)"),
                     sourceHas(statusItem, "private var anchorIsBusy: Bool { panelShown || statusMenuIsOpen || positionHintIsOpen }"),
                     sourceHas(statusItem, "guard let button = statusItem?.button, !panelController.yieldsToShownPanel else { return }"),
                     sourceHas(sourceBody("private static func restore() {", in: debug), "MenuBarStatusItem.shared.closeInvisiblePanel()"),
                     sourceHas(sourceBody("static func endInvisible(scene: String) {", in: activation), "invisibleScenes.remove(scene)"),
                     sourceHas(panelSource, "private var invisibleRequest: Bool { WindowActivation.isInvisible(scene: Self.invisibleScene) }")],
                    Array(repeating: true, count: 16),
                    "隐身开窗: 菜单栏面板压到墙纸后面、不装收起监视、不反白不挡重建、不动用户开着的那扇、restore 收掉")
        // 形态切换管着的窗口(07 章决策 215):setLevel、隐身窗口还原都只记下想要的层级;后台开窗收尾头一次找到的还没上屏就不摆,
        // 等开窗入口自己摆(出迷你的变形动画先把复用的完整那扇压到墙纸后面),抢在前面摆会在原层级露一下。
        expectEqual([sourceHas(sourceBody("static func setLevel(", in: activation),
                               "} else if transitionHolds[key] != nil { transitionHolds[key]?.wanted = level } else { window.level = level }"),
                     sourceHas(sourceBody("private static func restore(", in: activation),
                               "if transitionHolds[key] != nil { transitionHolds[key]?.wanted = entry.level } else { window.level = entry.level }"),
                     sourceHas(sourceBody("static func surface(identifier: String, attempt: Int = 0) {", in: activation),
                               "if let match = window(matching: identifier, visibleOnly: false), match.isVisible || attempt > 0 { if !match.isVisible { hideBeforeShowing(match, scene: identifier) }")],
                    [true, true, true],
                    "形态切换: 管着的窗口不被 setLevel / 隐身还原抬上来;后台开窗收尾不抢先摆还没上屏的窗口")
        // debug/lyrics-search 开的也是搜索小窗:background=1 时由路由摆到最前;列表没读完、晚开的那一次自己补上后台那一段。
        let router = source("lyrimuse/Settings/DeepLinkRouter.swift")
        let lateSearch = sourceBody("private static func openLyricsSearch(", in: debug)
        expectEqual([sourceHas(router, ".debug(.lyricsSearch): return \"lyrics-quick-search\""),
                     sourceHas(debug, "openLyricsSearch(key: key, background: WindowActivation.isBackground, invisible: WindowActivation.isInvisible, generation: lyricsSearchGeneration, attempt: 0)"),
                     sourceHas(lateSearch, "if late { WindowActivation.beginBackground() } AppActions.shared.openLyricsSearch(for:")
                         && sourceHas(lateSearch, "if late { WindowActivation.surface(identifier: \"lyrics-quick-search\") }")],
                    [true, true, true],
                    "后台开窗: debug/lyrics-search 认 background=1,歌词管理列表晚读完时补开的那一次也不激活 App")
        let windowKey = sourceBody("static func windowKey(", in: debug)
        expectEqual(sourceHas(windowKey, "equivalent = command && window.performKeyEquivalent(with: down) if !equivalent { window.sendEvent(down) }")
                    && !windowKey.contains("NSApp.activate") && !windowKey.contains("makeKey"), true,
                    "debug: 窗口按键带 ⌘ 先走快捷键那条路,其余经 sendEvent 送进窗口,不激活 App、不抢 key")

        // 模拟播放:位置怎么走,以及对外的出口都挡住(引擎读播放状态打卡 Last.fm,控制会发给真实播放器)。
        let t0 = Date(timeIntervalSince1970: 1_000)
        let sim = PlaybackSimulation(title: "a", artist: "b", album: "", duration: 10, position: 8, playing: true, anchoredAt: t0)
        expectEqual(sim.elapsed(at: t0.addingTimeInterval(1)), 9, "模拟播放: 位置随时间走")
        expectEqual(sim.elapsed(at: t0.addingTimeInterval(5)), 10, "模拟播放: 放到头停在时长上")
        expectEqual(sim.isPlaying(at: t0.addingTimeInterval(5)), false, "模拟播放: 放到头算停了")
        expectEqual(sim.snapshot(at: t0)?.bundleIdentifier, PlaybackSimulation.bundleIdentifier, "模拟播放: 快照带模拟的 bundle id")
        let longer = PlaybackSimulation(title: "a", artist: "b", album: "", duration: 10, position: 8, playing: true,
                                        playingDuration: 12.5, anchoredAt: t0)
        expectEqual([longer.elapsed(at: t0.addingTimeInterval(3)), longer.elapsed(at: t0.addingTimeInterval(9)),
                     longer.snapshot(at: t0.addingTimeInterval(3))?.duration, longer.isPlaying(at: t0.addingTimeInterval(3)) ? 1 : 0,
                     longer.isPlaying(at: t0.addingTimeInterval(5)) ? 1 : 0],
                    [11, 12.5, 10, 1, 0],
                    "模拟播放: 带在放那一版的时长时位置走过快照时长、停在在放那一版的头上,快照照报 duration")
        let doubled = PlaybackSimulation(title: "a", artist: "b", album: "", duration: 10, position: 2, playing: true, rate: 2, anchoredAt: t0)
        expectEqual([doubled.elapsed(at: t0.addingTimeInterval(3)), doubled.snapshot(at: t0)?.playbackRate,
                     doubled.isPlaying(at: t0.addingTimeInterval(4)) ? 1 : 0], [8, 2, 0], "模拟播放: 倍速时位置按倍速走,快照照报倍速")
        let own = PlaybackSimulation(title: "a", artist: "b", album: "", duration: 10, position: 2, playing: true,
                                     lyrics: "[00:02.00]مرحبا\n[2000,1000](2000,1000,0)مرحبا", anchoredAt: t0).ownLyrics
        expectEqual([own?.lyrics, own?.lyricsYRC, sim.ownLyrics?.lyrics], ["[00:02.00]مرحبا", "[2000,1000](2000,1000,0)مرحبا", nil],
                    "模拟播放: 自带的歌词分成 LRC 和逐字两份,没带就去缓存找")
        expectEqual(sim.snapshot(at: t0)?.isAd == nil
                        && PlaybackSimulation(title: "a", artist: "", album: "", duration: 30, position: 0, playing: true, ad: true)
                            .snapshot(at: t0)?.isAd == true, true,
                    "模拟播放: ad=1 时快照带 isAd(走播放器报广告那一路),平时不带")
        expectEqual(PlaybackSimulation.nothingPlaying(anchoredAt: t0).snapshot(at: t0) == nil, true,
                    "模拟播放: 什么都没在放时交空快照(同播放器撤掉正在播放)")
        expectEqual(PlaybackPlayer.builtin(forBundleID: PlaybackSimulation.bundleIdentifier) == nil, true,
                    "模拟播放: bundle id 不是任何内置播放器,按播放器分的规则不认它")
        expectEqual(PlaybackSimulation.togglePlaying(now: t0), false, "模拟播放: 没在模拟时不接管播放 / 暂停")
        PlaybackSimulation.begin(sim)
        PlaybackSimulation.togglePlaying(now: t0.addingTimeInterval(1))
        expectEqual(PlaybackSimulation.current?.playing == false && PlaybackSimulation.current?.position == 9, true,
                    "模拟播放: 暂停停在此刻的位置")
        PlaybackSimulation.seek(toSeconds: 3, now: t0.addingTimeInterval(2))
        expectEqual(PlaybackSimulation.current?.elapsed(at: t0.addingTimeInterval(9)), 3, "模拟播放: 暂停中跳转")
        expectEqual(PlaybackSimulation.suppressesTrackChange(now: t0), true, "模拟播放: 模拟中不发换歌通知")
        PlaybackSimulation.end(now: t0.addingTimeInterval(2))
        expectEqual(PlaybackSimulation.isActive, false, "模拟播放: 结束")
        expectEqual(PlaybackSimulation.suppressesTrackChange(now: t0.addingTimeInterval(5)), true,
                    "模拟播放: 刚结束换回真实曲目不算换歌")
        expectEqual(PlaybackSimulation.suppressesTrackChange(now: t0.addingTimeInterval(2 + PlaybackSimulation.endGrace + 1)), false,
                    "模拟播放: 过了收尾那一段照常")
        expectEqual(PlaybackSimulation.isLeftover(shownBundleID: PlaybackSimulation.bundleIdentifier), true,
                    "模拟播放: 收尾后屏上还是模拟那首,算留下的")
        expectEqual(PlaybackSimulation.isLeftover(shownBundleID: PlaybackPlayer.appleMusic.bundleIdentifier)
                        || PlaybackSimulation.isLeftover(shownBundleID: nil), false,
                    "模拟播放: 屏上是真实播放器的歌或什么都没有,不算留下的")
        PlaybackSimulation.begin(.nothingPlaying(anchoredAt: t0))
        expectEqual(PlaybackSimulation.isLeftover(shownBundleID: PlaybackSimulation.bundleIdentifier), false,
                    "模拟播放: idle=1 模拟中不算留下的(照播放器撤掉正在播放那一路的宽限清)")
        PlaybackSimulation.end(now: t0.addingTimeInterval(2))
        let lps = source("LyrimuseCore/Local/LocalPlaybackSource.swift")
        expectEqual(sourceHas(lps, """
            if PlaybackSimulation.isLeftover(shownBundleID: self.lastSnapshot?.bundleIdentifier)
                || MediaControlClient.nilSnapshotClearsState(
            """), true,
                    "模拟播放: off=1 后读回空快照,屏上模拟那首当拍清掉,不按焦点被占留 300 秒")
        let publish = lps.components(separatedBy: "private func publishPlaybackState(").dropFirst().first ?? ""
        expectEqual(publish.prefix(400).contains("guard !PlaybackSimulation.isActive else { return }"), true,
                    "模拟播放: 不写给引擎的播放状态(引擎据此打卡 Last.fm)")
        expectEqual(lps.contains("bid != lastPersistedPlayerBundleID, !PlaybackSimulation.isActive")
                    && sourceHas(lps, "newTitle != lastPersistedTrackTitle || (!bid.isEmpty && bid != lastPersistedTrackPlayerBundleID),\n           !PlaybackSimulation.isActive"), true,
                    "模拟播放: 不落「上次在听」")
        expectEqual(lps.contains("if let simulated = PlaybackSimulation.current {")
                    && lps.contains("if PlaybackSimulation.seek(toSeconds: seconds) {"), true,
                    "模拟播放: 轮询不读播放器、跳转不发给播放器")
        let control = source("LyrimuseCore/Local/MusicPlaybackController.swift")
        expectEqual(control.contains("if PlaybackSimulation.togglePlaying() {")
                    && control.components(separatedBy: "guard !PlaybackSimulation.isActive else {").count - 1 >= 3, true,
                    "模拟播放: 播放 / 暂停、上一首、下一首、跳转都不发给真实播放器")
        expectEqual(source("lyrimuse/Settings/DiscordPresenceController.swift")
                        .contains("guard !PlaybackSimulation.isActive else { return }"), true, "模拟播放: Discord 状态不变")
        expectEqual(source("lyrimuse/Settings/NowPlayingNotifier.swift")
                        .contains("guard !PlaybackSimulation.suppressesTrackChange() else { return }"), true, "模拟播放: 不发换歌通知")
    }

    // ---- 往返:生成的链接再解析回来是同一个值 ----
    do {
        let all: [LyrimuseDeepLink] = [
            .settings(path: "/lyrics/manage", checkForUpdates: false), .settings(path: "/software-update", checkForUpdates: true),
            .settings(path: "/linked-platforms", checkForUpdates: false),
            .lyricsManager, .lyricsManagerSongVersions(key: nil, showEvidence: false),
            .lyricsManagerSongVersions(key: "方大同|为妳写的歌|橙月", showEvidence: false),
            .lyricsManagerSongVersions(key: "daniel caesar & mustafa|never enough|toronto 2014", showEvidence: false),
            .lyricsManagerSongVersions(key: "方大同|为妳写的歌|橙月", showEvidence: true), .lyricsManagerSongVersions(key: nil, showEvidence: true),
            .lyricsManagerSongVersions(key: "周杰伦|那天下雨了|太阳之子", showEvidence: false, compare: "周杰倫|那天下雨了|"),
            .lyricsWindow, .lyricsWindowSearch, .lyricsSearch, .lyricsShare, .whatsNew,
            .menuBarPanel(quick: nil), .menuBarPanel(quick: "overlay"), .menuBarMenu, .onboarding, .lastfmAuthCallback, .confetti,
            .action(.toggleOverlay, on: true, stepSeconds: nil), .action(.lyricsAdvanceHotkey, on: nil, stepSeconds: 0.5),
            .copyLyricWithTranslation, .action(.copyLyricHotkey, on: nil, stepSeconds: nil),
            .action(.previousLineHotkey, on: nil, stepSeconds: nil, expect: "vlc"),
            .setSurfaces(overlay: true, notch: false, menuBar: nil), .setLyricsOffset(ms: -300),
            .nowPlayingCallback(success: URL(string: "shortcuts://x-callback-url/ic-success")),
            .debug(.state), .debug(.screenGeometry), .debug(.telemetryPreview()), .debug(.telemetryPreview(today: true)), .debug(.telemetryFirstDay(rehearsal: nil)),
            .debug(.telemetryFirstDay(rehearsal: true)), .debug(.telemetryFirstDay(rehearsal: false)),
            .debug(.windowTime(countHidden: nil)), .debug(.windowTime(countHidden: true)), .debug(.windowTime(countHidden: false)), .debug(.crash), .debug(.appMove(source: nil, destination: nil, answer: nil)),
            .debug(.playCountFamily(artist: "張震嶽", title: "愛我別走", counts: false)),
            .debug(.playCountFamily(artist: "陶喆", title: "今天妳要嫁給我 & more", counts: true)),
            .debug(.appMove(source: "/Volumes/X Y/Lyrimuse.app", destination: "/tmp/t", answer: false)), .debug(.diagnostics), .debug(.checkpoint), .debug(.restore), .debug(.snapshot(window: "panel")),
            .debug(.dragRegion(window: "lyrics-window")),
            .debug(.simulate(title: "Orange Moon", artist: "Khalil", album: "", duration: 280, position: 12.5, playing: false)),
            .debug(.simulate(title: "x", artist: "y", album: "z", duration: nil, position: 0, playing: true)), .debug(.simulateOff),
            .debug(.simulate(title: "x", artist: "", album: "", duration: 30, position: 0, playing: true, ad: true)),
            .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true,
                             artworkPath: "/tmp/cover 1.jpg")),
            .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true,
                             localFile: "/tmp/a b.flac", localFilePlayer: "com.apple.Music")),
            .debug(.lyricsWriteback(step: "open")), .debug(.lyricsWriteback(step: "confirm")),
            .debug(.simulateIdle),
            .debug(.openPlayer), .debug(.toggleFavorite()), .debug(.toggleFavorite(expect: "vlc")), .debug(.idleResume(expect: "vlc")), .debug(.idleResume(expect: nil)), .debug(.seek(seconds: 99.7)), .debug(.seek(seconds: 0)),
            .debug(.seek(seconds: 61.4, expect: "vlc")), .debug(.volume(percent: 50, expect: "apple_music")),
            .debug(.knockout(leg: .appleMusicScript, on: false)), .debug(.knockout(leg: .spotifyScript, on: true)),
            .debug(.knockout(leg: .kasetScript, on: false)), .debug(.saveConfig), .debug(.releaseClosedWindows), .debug(.menuBarOccupancy(on: true)), .debug(.menuBarOccupancy(on: true, frontIsSelf: true)), .debug(.menuBarOccupancy(on: false)), .debug(.panelLayout(json: nil)), .debug(.panelPin(on: true)), .debug(.panelPin(on: false)), .debug(.panelLook(unavailable: true, appearance: "dark")), .debug(.panelLook(unavailable: false, appearance: nil)), .debug(.panelLook(unavailable: nil, appearance: "auto")), .debug(.holdOpens(on: true)), .debug(.holdOpens(on: false)), .debug(.starPrompt(.due)), .debug(.starPrompt(.withUpdate)), .debug(.starPrompt(nil)), .debug(.fillSweep(.paused)), .debug(.fillSweep(.running)), .debug(.fillSweep(.finished)), .debug(.fillSweep(nil)), .debug(.panelDrag(from: CGPoint(x: 1.5, y: 2), to: CGPoint(x: 300, y: 400))), .debug(.panelDrag(from: CGPoint(x: 1, y: 2), to: CGPoint(x: 3, y: 4), via: [CGPoint(x: 5, y: 6)])), .debug(.panelDrag(from: CGPoint(x: 1, y: 2), to: CGPoint(x: 3, y: 4), inGallery: true)), .debug(.panelClick(at: CGPoint(x: 1, y: 2))), .debug(.panelClick(at: CGPoint(x: 1, y: 2), inGallery: true)), .debug(.windowClick(window: "lyrics-window", at: CGPoint(x: 1.5, y: 2))), .debug(.windowKey(window: "lyrics-search", key: "down", command: false)), .debug(.windowKey(window: "lyrics-search", key: "r", command: true)), .debug(.panelScroll(at: CGPoint(x: 1.5, y: 2), dy: 1)), .debug(.panelScroll(at: CGPoint(x: 1, y: 2), dy: -2.5, trackpad: true, steps: 20)),
            .debug(.panelLayout(json: MenuBarPanelLayout(placements: [.init(tile: .translation, size: .large, column: 0, row: 0)], footer: [.version]).encoded())), .debug(.volume(percent: 0)), .debug(.volume(percent: 100)),
            .debug(.stall(ms: 1)), .debug(.stall(ms: 2000)), .debug(.milestonePreview),
            .debug(.notchBehavior(collapseWhenPaused: true, hideWhenNotPlaying: nil)),
            .debug(.notchBehavior(collapseWhenPaused: false, hideWhenNotPlaying: true)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, progressLine: .off)),
            .debug(.notchBehavior(collapseWhenPaused: true, hideWhenNotPlaying: nil, progressLine: .bottom)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, allScreens: false)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, volumeKeyBanner: true)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, quickActions: false)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, quickActions: true)),
            .debug(.notchVolume(up: true)), .debug(.notchVolume(up: false)),
            .debug(.notchStyle(style: "solidBlack", expanded: "coverArt")),
            .debug(.notchStyle(style: nil, expanded: "same")),
            .debug(.notchQuickActions(layout: "close,,settings|favorite")),
            .debug(.notchQuickActions(layout: "")),
            .debug(.notchHeader(artwork: true, title: true, artist: false, album: false)), .debug(.notchHeader(artwork: nil, title: nil, artist: true, album: nil)),
            .debug(.notchIdleLast(state: "never")), .debug(.notchIdleLast(state: "no-quote")), .debug(.notchIdleLast(state: "auto")),
            .debug(.notchQuickEdit(.enter)), .debug(.notchQuickEdit(.exit)),
            .debug(.notchQuickEdit(.remove(NotchQuickEdit.Cell(row: 1, slot: 15)))),
            .debug(.notchQuickEdit(.add(.lyricsWindow, nil))), .debug(.notchQuickEdit(.add(.divider, NotchQuickEdit.Cell(row: 0, slot: 2)))),
            .debug(.notchQuickEdit(.move(NotchQuickEdit.Cell(row: 0, slot: 0), to: NotchQuickEdit.Cell(row: 1, slot: 3)))),
            .debug(.notchQuickEdit(.addPanel(open: true))), .debug(.notchQuickEdit(.addPanel(open: false))),
            .debug(.notchToggleLyrics),
            .debug(.notchPopover(open: "behavior")), .debug(.notchPopover(open: nil)),
            .debug(.notchPreset(apply: "builtin-minimal", save: nil, delete: nil, restore: false)),
            .debug(.notchPreset(apply: nil, save: "夜 & 日", delete: nil, restore: false)),
            .debug(.notchPreset(apply: nil, save: nil, delete: "x-1", restore: false)),
            .debug(.notchPreset(apply: nil, save: nil, delete: nil, restore: true)),
            .debug(.notchPresetHover(target: "builtin-flush")), .debug(.notchPresetHover(target: "我的 & 预设")),
            .debug(.notchPresetHover(target: nil)),
            .debug(.notchPresetPointer(target: "builtin-minimal", inside: true)),
            .debug(.notchPresetPointer(target: "我的 & 预设", inside: false)),
            .debug(.translationModels(.expand(false, all: nil))), .debug(.translationModels(.expand(true, all: false))),
            .debug(.translationModels(.download("ja"))), .debug(.translationModels(.cancel("ja"))), .debug(.translationModels(.remove("zh-Hant"))),
            .debug(.notchPreview(state: "auto")), .debug(.notchPreview(state: "collapsed")),
            .debug(.notchLyricList(on: false, lines: 3, secondary: .romanization)),
            .debug(.notchLyricList(on: nil, lines: 5, secondary: nil)),
            .debug(.labsWriteback(auto: true, overwrite: nil)), .debug(.labsWriteback(auto: false, overwrite: true)),
            .debug(.lyricPlugins(enabled: true)), .debug(.lyricPlugins(enabled: false)),
            .debug(.lyricPluginsStatus(file: "/tmp/a b/s.json", engineRunning: true, off: false)),
            .debug(.lyricPluginsStatus(file: nil, engineRunning: false, off: false)),
            .debug(.lyricPluginsStatus(file: nil, engineRunning: nil, off: true)),
            .debug(.lyricPluginAdd(file: "/tmp/插件 a.js", result: "/tmp/v.json")), .debug(.lyricPluginAdd(file: "/tmp/a.js", result: nil)),
            .debug(.lyricPluginCheckUpdate(id: "com.example.lyrics", file: nil)),
            .debug(.lyricPluginCheckUpdate(id: "com.example.lyrics", file: "/tmp/新 内容.js")),
            .debug(.lyricPluginTest(id: "com.example.lyrics", result: "/tmp/t&1.json")),
            .debug(.lyricPluginDelete(id: "com.example.lyrics", count: 0)), .debug(.lyricPluginDelete(id: "com.example.lyrics", count: nil)),
            .debug(.lyricPluginRemove(id: "com.example.lyrics", purge: false)), .debug(.lyricPluginRemove(id: "com.example.lyrics", purge: true)),
            .debug(.lyricPluginSwitch(id: "com.example.lyrics", on: true)), .debug(.lyricPluginSwitch(id: "com.example.lyrics", on: false)),
            .debug(.lyricPluginIndependent(id: "com.example.lyrics", on: true)), .debug(.lyricPluginIndependent(id: "com.example.lyrics", on: false)),
            .debug(.lyricPluginAutoUpdate(on: true)), .debug(.lyricPluginAutoUpdate(on: false)),
            .debug(.lyricPluginAutoCheck(id: "com.example.lyrics", file: nil)), .debug(.lyricPluginAutoCheck(id: "com.example.lyrics", file: "/tmp/新 内容.js")),
            .debug(.lyricPluginUpdateAge(id: "com.example.lyrics", seconds: 0)), .debug(.lyricPluginUpdateAge(id: "com.example.lyrics", seconds: 86400)),
            .debug(.lyricPluginLoopback(on: true)), .debug(.lyricPluginLoopback(on: false)),
            .debug(.lyricPluginUpdateSpacing(seconds: 20)), .debug(.lyricPluginUpdateSpacing(seconds: nil)),
            .debug(.lyricPluginSetting(id: "com.example.lyrics", name: "server", value: "http://127.0.0.1:8765/a b?c=d&e")),
            .debug(.lyricPluginSetting(id: "com.example.lyrics", name: "token", value: nil)),
            .debug(.lyricPluginFolder(id: "com.example.lyrics", path: "/Users/someone/歌词 文件夹")), .debug(.lyricPluginFolder(id: "com.example.lyrics", path: nil)),
            .debug(.lyricPluginAdd(file: "/tmp/a.js", result: nil, folder: "/Users/someone/歌词 文件夹")),
            .debug(.lyricsSourceOrder(mode: "priority", move: nil, to: nil)),
            .debug(.lyricsSourceOrder(mode: nil, move: "plugin:com.example.lyrics", to: 2)),
            .debug(.lyricsSourceOrder(mode: "smart", move: "player_local", to: 1)),
            .debug(.wordFormatSwitch(state: "finished", format: "ttml", done: nil, total: 17564)),
            .debug(.wordFormatSwitch(state: "queued", format: nil, done: nil, total: nil)),
            .debug(.overlayLayout(width: 640, lineChange: true)),
            .debug(.moveWindow(title: "搜索歌词…", x: 7, y: 33)),
            .debug(.moveWindow(title: "歌词窗口", x: 7, y: 33, width: 520, height: 480)),
            .debug(.moveWindow(title: "歌词窗口", x: 7, y: 33, height: 480)),
            .debug(.windowAppearance(title: "设置", mode: "system")),
            .debug(.windowScroll(title: "设置", to: 1)),
            .debug(.windowScroll(title: "歌词管理", to: 0.5)),
            .debug(.simulate(title: "x", artist: "", album: "", duration: nil, position: 0, playing: true, volume: 0)),
            .debug(.overlayLayout(width: nil, lineChange: false)),
            .debug(.overlayLayout(width: nil, lineChange: nil, nextLine: 0.75)),
            .debug(.overlayLayout(width: nil, lineChange: nil, overflow: .wrap)),
            .debug(.overlayLayout(width: nil, lineChange: nil, nextArrangement: .below)),
            .debug(.overlayLayout(width: nil, lineChange: nil, showNext: false)),
            .debug(.overlayLayout(width: nil, lineChange: nil, romanizationGap: -4, translationGap: -8, nextGap: 6.5)),
            .debug(.notchIsland(NotchIslandSimulation(width: 59, height: 40, menuBarHeight: 45))), .debug(.notchIsland(nil)),
            .debug(.notchIsland(NotchIslandSimulation(width: 44.25, height: 30, menuBarHeight: 35.5, screenID: "abc", floats: false))),
            .debug(.notchIsland(NotchIslandSimulation(width: 59, height: 40, menuBarHeight: 45, drop: 38.5))),
            .debug(.notchLook(show: "saved", lyrics: nil, width: nil)), .debug(.notchLook(show: "我的 & 预设", lyrics: .topRow, width: 480)),
            .debug(.notchPassThrough(x: 120.5, y: 48)), .debug(.notchPassThroughOff), .debug(.notchPointer(x: 30, y: 12.5)),
            .debug(.notchTap(x: 20.5, y: 12)),
            .debug(.notchOcclusion(visible: false)), .debug(.notchOcclusion(visible: true)), .debug(.notchOcclusion(visible: nil)),
            .debug(.spaceRecover(force: false)), .debug(.spaceRecover(force: true)),
            .debug(.notchHover(path: [CGPoint(x: -150, y: 10), CGPoint(x: 220.25, y: 0)], stepSecs: 0.05)), .debug(.notchHoverOff),
            .debug(.notchHint(key: "heart")), .debug(.notchHint(key: nil)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, showLyrics: true)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, lyricRowFade: false)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, lyricsPlacement: .hidden)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, lyricsPlacement: .belowRow, ignoreNotch: false)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, lyricsPlacement: .topRow, ignoreNotch: true)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, leftEar: "currentLine", rightEar: "nextLine")),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, width: 320.5)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, width: 256, expandedWidth: 468)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, lyricsLocation: .ears)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, lyricsLocation: .hidden)),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, showsEqualizer: true, equalizerEar: "right")),
            .debug(.notchBehavior(collapseWhenPaused: nil, hideWhenNotPlaying: nil, lyricsAlignment: "trailing")),
            .debug(.knockout(leg: .voxScript, on: false)), .debug(.knockout(leg: .systemArtwork, on: true)),
            .debug(.reportingSwitchHint(bundleID: "com.tencent.QQMusic")),
            .debug(.menuBarCenter(center: true, ignoreNotch: true)), .debug(.menuBarCenter(center: false, ignoreNotch: nil)),
            .debug(.menuBarCenter(center: nil, ignoreNotch: false)),
            .debug(.menuBarCenter(center: true, ignoreNotch: nil, screen: "37D8832A-2D66-02CA-B9F7-8F30A301B230")),
            .debug(.menuBarCenter(center: nil, ignoreNotch: nil, hover: false, click: "left")),
            .debug(.menuBarSlot(minWidth: 900, room: nil, reset: false)), .debug(.menuBarSlot(minWidth: nil, room: 352.5, reset: true)),
            .debug(.menuBarSlot(minWidth: 0, room: 0, reset: true)), .debug(.menuBarSlot(minWidth: 0, room: 0, reset: true, taller: 0)),
            .debug(.menuBarSlot(minWidth: nil, room: nil, reset: false, taller: 7.5)),
            .debug(.menuBarSlot(minWidth: 0, room: 0, reset: true, taller: 0, raise: 0)),
            .debug(.menuBarSlot(minWidth: nil, room: nil, reset: false, raise: 50)),
            .debug(.menuBarPopover(open: "behavior")), .debug(.menuBarPopover(open: nil)),
            .debug(.playerVariants(open: "kugou_music")), .debug(.playerVariants(open: nil)),
            .debug(.playerVariant(bundleID: "com.kugou.kgyouth", on: false)),
            .debug(.playerVariant(bundleID: "com.kugou.kgyouth", on: true)),
            .debug(.playerVersionOverride(id: "ru.alexfreud.ReAmp", version: "2.1.0")),
            .debug(.playerVersionOverride(id: nil, version: nil)),
            .debug(.playerVersionPopover(id: nil, action: .open)),
            .debug(.playerVersionPopover(id: "com.foobar2000.mac", action: .open)),
            .debug(.playerVersionPopover(id: "com.foobar2000.mac", action: .feedback)),
            .debug(.playerVersionPopover(id: "com.foobar2000.mac", action: .ignore)),
            .debug(.playerVersionPopover(id: "com.foobar2000.mac", action: .email)),
            .debug(.playerVersionPopover(id: "com.foobar2000.mac", action: .github)),
            .debug(.playerVersionPopover(id: "com.foobar2000.mac", action: .unignore)),
            .debug(.browserPair(bundleID: "org.mozilla.firefox", platformID: "youtubeMusic", on: true)),
            .debug(.browserPair(bundleID: "app.zen-browser.zen", platformID: "youtubeMusic", on: false)),
            .debug(.browserPair(bundleID: "app.zen-browser.zen", platformID: "youtubeMusic", on: false, untrust: true)),
            .debug(.browserExtensionCommand(bundleID: "org.mozilla.firefox", host: "music.youtube.com", action: "ytmRead",
                                            args: #"{"title":"A & B"}"#)),
            .debug(.browserExtensionCommand(bundleID: "app.zen-browser.zen", host: "open.spotify.com", action: "spotifyAd", args: "")),
            .debug(.browserSelfTest(bundleID: "com.apple.Safari")),
            .debug(.revealTab(bundleID: "com.google.Chrome", platformID: "youtubeMusic")),
            .debug(.browserPopover(bundleID: "com.apple.Safari", platformID: "spotifyWeb")),
            .debug(.browserPopover(bundleID: "com.apple.Safari")), .debug(.browserPopover(bundleID: nil)),
            .debug(.japaneseReading(.kana)), .debug(.japaneseReading(.romaji)),
            .debug(.readingPosition(.above)), .debug(.readingPosition(.below)),
            .debug(.overlayKaraoke(false)), .debug(.overlayKaraoke(true)),
            .debug(.lyricsWindowControls(percent: 100)), .debug(.lyricsWindowControls(percent: 162.5)),
            .debug(.lyricsWindowControls(percent: 140, draft: true)),
            .debug(.lyricsWindowTitleSize(percent: 100)), .debug(.lyricsWindowTitleSize(percent: 162.5)),
            .debug(.lyricsWindowTitleSize(percent: 140, draft: true)),
            .debug(.lyricsWindowTypesetting(values: [.fontScale: 100])),
            .debug(.lyricsWindowTypesetting(values: [.lineSpacing: -12.5, .romanizationGap: 3, .blur: 0, .pastDim: 150], draft: true)),
            .debug(.lyricsWindowTypesetting(values: Dictionary(uniqueKeysWithValues: LyricsWindowListTuning.Item.allCases.map { ($0, $0.defaultPercent) }))),
            .debug(.lyricsWindowSubLines(values: [.romanizationFont: "PingFang SC", .translationColor: "#FF6A0080"])),
            .debug(.lyricsWindowStyle(textColor: .light, miniLayout: nil)),
            .debug(.lyricsWindowStyle(textColor: .custom, miniLayout: .oneLine)),
            .debug(.lyricsWindowBackground(mode: .gradient, color: "#12131A00")), .debug(.lyricsWindowBackground(mode: .artwork, color: nil)),
            .debug(.lyricsWindowBackground(mode: nil, color: "#7E5353FF")),
            .debug(.wallpaperLuma(path: "/tmp/壁 纸.heic", delayMs: 2500)), .debug(.wallpaperLuma(path: "/tmp/a.png")),
            .debug(.wallpaperLuma(path: nil)),
            .debug(.lyricsWindowSubLines(values: [.romanizationFont: LyricsWindowSubLineStyle.systemFontFamily, .romanizationWeight: "heavy",
                                                  .romanizationColor: "", .translationFont: "", .translationWeight: "",
                                                  .translationColor: "#FFFFFFBA"])),
            .debug(.lyricsWindowPointer(inside: true)), .debug(.lyricsWindowPointer(inside: false)),
            .debug(.motionCover(on: nil)), .debug(.motionCover(on: true)), .debug(.motionCover(on: false)),
            .debug(.lyricsWindowActionMenu(open: true)), .debug(.lyricsWindowActionMenu(open: false)),
            .debug(.lyricsWindowHistory(open: true)), .debug(.lyricsWindowHistory(open: false)),
            .debug(.lyricsWindowCharts(open: true, kind: "artists", period: "12month")),
            .debug(.lyricsWindowCharts(open: true, kind: nil, period: "overall")), .debug(.lyricsWindowCharts(open: false, kind: nil, period: nil)),
            .debug(.playCountBreakdown(uts: 1_796_278_608)), .debug(.playCountBreakdown(uts: nil)),
            .debug(.lyricsWindowTrafficHover(x: 26, y: 19.5)), .debug(.lyricsWindowTrafficHoverOff),
            .debug(.lyricsWindowTrafficHoverLegacy(true)), .debug(.lyricsWindowTrafficHoverLegacy(false)),
            .debug(.lyricsWindowKey(override: true)), .debug(.lyricsWindowKey(override: false)), .debug(.lyricsWindowKey(override: nil)),
            .debug(.lyricsWindowFullScreen(on: true)), .debug(.lyricsWindowFullScreen(on: false)),
            .debug(.lyricsWindowPreview(mini: true)), .debug(.lyricsWindowPreview(mini: false)),
            .debug(.lyricsWindowResize(width: 900, height: 640.5)), .debug(.lyricsWindowResize(width: nil, height: 700)),
            .debug(.lyricsWindowResize(width: nil, height: nil)),
            .debug(.touchBarDisplay(color: .rainbow)), .debug(.touchBarDisplay(color: .cover)),
            .debug(.notchLyricsColor(color: .custom, hex: "#FF8000FF")), .debug(.notchLyricsColor(color: .rainbow, hex: nil)),
            .debug(.notchLyricsColor(color: .accent, hex: "")),
            .debug(.touchBarTyping(override: true)), .debug(.touchBarTyping(override: false)), .debug(.touchBarTyping(override: nil)),
            .debug(.touchBarFrontApp(override: "com.colliderli.iina")), .debug(.touchBarFrontApp(override: nil)),
            .debug(.touchBarCollapseApps(bundles: ["a.b", "c.d"])), .debug(.touchBarCollapseApps(bundles: [])),
            .debug(.touchBarPauseCollapse(on: nil, delaySecs: 30)), .debug(.touchBarPauseCollapse(on: true, delaySecs: 60)),
            .debug(.touchBarPauseCollapse(on: false, delaySecs: nil)),
            .debug(.touchBarHideCollapseKey(on: true)), .debug(.touchBarHideCollapseKey(on: false)),
            .debug(.touchBarPlaying(override: true)), .debug(.touchBarPlaying(override: false)), .debug(.touchBarPlaying(override: nil)),
            .debug(.liveActivity(.offer(true))), .debug(.liveActivity(.offer(false))), .debug(.liveActivity(.offer(nil))),
            .debug(.liveActivity(.enabled(true))), .debug(.liveActivity(.enabled(false))), .debug(.liveActivity(.dismiss)),
            .debug(.liveActivity(.showAgain)), .debug(.liveActivity(.notice(.systemOff))), .debug(.liveActivity(.notice(nil))),
            .debug(.liveActivity(.card(.focus))), .debug(.liveActivity(.lines(3))), .debug(.liveActivity(.pill(.init(style: .lyricsAndSecondary)))), .debug(.liveActivity(.pill(LiveActivityPillPreset.waveAndLyrics.sides))),
            .debug(.liveActivity(.wave(1))), .debug(.liveActivity(.wave(nil))),
            .debug(.dockProgress(.enabled(true))), .debug(.dockProgress(.enabled(false))), .debug(.dockProgress(.showInDock(true))),
            .debug(.dockProgress(.showInDock(false))), .debug(.dockProgress(.lowPower(true))), .debug(.dockProgress(.lowPower(false))),
            .debug(.dockProgress(.lowPower(nil))), .debug(.dockProgress(.render)),
            .debug(.touchBarMorePage(open: true, allItems: true)), .debug(.touchBarMorePage(open: true, allItems: false)),
            .debug(.touchBarMorePage(open: false, allItems: false)),
            .debug(.touchBarMoreLayout(widths: [621])), .debug(.touchBarMoreLayout(widths: [621, 940.5])),
            .debug(.managerVisibility(override: true)), .debug(.managerVisibility(override: false)), .debug(.managerVisibility(override: nil)),
            .debug(.settingsVisibility(override: true)), .debug(.settingsVisibility(override: false)), .debug(.settingsVisibility(override: nil)),
            .debug(.seasonalChristmas(override: true)), .debug(.seasonalChristmas(override: false)),
            .debug(.seasonalChristmas(override: nil)), .debug(.seasonalBurst), .debug(.seasonalGoldenBurst),
            .debug(.seasonalFestival(override: .festival(.midAutumn))), .debug(.seasonalFestival(override: .festival(.worldMusicDay))),
            .debug(.seasonalFestival(override: .festival(.christmas))), .debug(.seasonalFestival(override: .festival(.newYear))),
            .debug(.seasonalFestival(override: .festival(.springFestival))), .debug(.seasonalFestival(override: .off)),
            .debug(.seasonalFestival(override: nil)),
            .debug(.seasonalOrnament(.click)), .debug(.seasonalOrnament(.reduced)), .debug(.seasonalOrnament(.hover)),
            .debug(.seasonalOrnament(.leave)), .debug(.seasonalOrnament(.compact)), .debug(.seasonalOrnament(.hidden)), .debug(.seasonalOrnament(.auto)),
            .debug(.seasonalPile(.thickness(0))), .debug(.seasonalPile(.thickness(100))), .debug(.seasonalPile(.auto)), .debug(.seasonalPile(.shake)),
            .debug(.seasonalFestival(override: .festival(.valentine))), .debug(.seasonalFestival(override: .festival(.halloween))),
            .debug(.seasonalFestival(override: .festival(.aprilFools))),
            .debug(.screenLock(locked: true)), .debug(.screenLock(locked: false)),
            .debug(.transcriptFollow(on: true, download: false)), .debug(.transcriptFollow(on: nil, download: true)),
            .debug(.lockVeil(.locked, seconds: nil)), .debug(.lockVeil(.locked, seconds: 120)), .debug(.lockVeil(.unlocked, seconds: nil)),
            .debug(.lockVeil(.system, seconds: nil)),
            .debug(.screenHidden(seconds: 60)), .debug(.screenHidden(seconds: 1)), .debug(.screenHidden(seconds: nil)),
            .debug(.screenVisible(seconds: 300)), .debug(.transcriptFollowReveal),
            .debug(.songAlign(.auto(true))), .debug(.songAlign(.auto(false))), .debug(.songAlign(.listen)), .debug(.songAlign(.cancel)),
            .debug(.songAlign(.undo)), .debug(.songAlign(.clear)), .debug(.songAlign(.download)),
            .debug(.notchLockScreen(state: .locked, session: .locked)), .debug(.notchLockScreen(state: nil, session: .unlocked)),
            .debug(.notchLockScreen(state: .system, session: .system)), .debug(.notchLockScreen(state: .unlocked, session: nil)),
            .debug(.engineAlive(override: true)), .debug(.engineAlive(override: false)), .debug(.engineAlive(override: nil)), .debug(.engineRestart),
            .debug(.discordDesktop(as: .notInstalled, delayMs: 3000, presence: true)), .debug(.discordDesktop(as: .notRunning)),
            .debug(.discordDesktop(as: nil, presence: false)), .debug(.discordDesktop(as: nil)),
            .debug(.controlsWithheld(override: true)), .debug(.controlsWithheld(override: false)),
            .debug(.controlsWithheld(override: nil)),
            .debug(.playerCommands(blocked: [.next, .previous, .seek])), .debug(.playerCommands(blocked: [])),
            .debug(.playerCommands(blocked: nil)),
            .debug(.engineBackgroundItem(disabled: true)), .debug(.engineBackgroundItem(disabled: false)),
            .debug(.engineBackgroundItem(disabled: nil)),
            .debug(.lastfmStatus(keyRejected: true)), .debug(.lastfmStatus(keyRejected: false)), .debug(.lastfmStatus(keyRejected: nil)),
            .debug(.lastfmStatus(keyRejected: true, key: "own")), .debug(.lastfmStatus(keyRejected: true, key: "builtin")),
            .debug(.lastfmRetry(count: 12, minutes: 45)), .debug(.lastfmRetry(count: 1, minutes: 0)), .debug(.lastfmRetry(count: nil)),
            .debug(.lastfmLocalRecent(.empty)), .debug(.lastfmLocalRecent(.pending(3))), .debug(.lastfmLocalRecent(nil)),
            .debug(.lastfmBackfill(count: 12)), .debug(.lastfmBackfill(count: nil)),
            .debug(.lastfmBackfillProgress(lookingUp: false)), .debug(.lastfmBackfillProgress(lookingUp: true)),
            .debug(.lastfmBackfillResult(aborted: false)), .debug(.lastfmBackfillResult(aborted: true)),
            .debug(.lastfmBackfillList(true)), .debug(.lastfmBackfillList(false)),
            .debug(.listenBrainzLink(nil)), .debug(.listenBrainzLink(.disconnected)), .debug(.listenBrainzLink(.checking)),
            .debug(.listenBrainzLink(.invalid)), .debug(.listenBrainzLink(.unreachable)), .debug(.listenBrainzLink(.rejected)),
            .debug(.listenBrainzLink(.validated)), .debug(.listenBrainzLink(.savedInvalid)), .debug(.listenBrainzLink(.savedUnreachable)),
            .debug(.listenBrainzLink(.change)),
            .debug(.applyStatus(retry: true)), .debug(.applyStatus(retry: false)), .debug(.accountSave(nil)), .debug(.accountSave(.saving)), .debug(.accountSave(.failed)), .debug(.accountSave(.saved)),
            .debug(.translationService(nil)), .debug(.translationService(.init(service: .deepl, state: .empty))),
            .debug(.translationService(.init(service: .microsoft, state: .failed(.auth)))),
            .debug(.translationService(.init(service: .niutrans, state: .failed(.authOrQuota), endpoint: "http://127.0.0.1:8899/x"))),
            .debug(.translationService(.init(service: .deepl, state: .live, endpoint: "http://127.0.0.1:8899"))),
            .debug(.translationService(.init(service: .google, state: .failed(.auth)))),
            .debug(.translationService(.init(service: .llm, state: .failed(.model)))),
            .debug(.translationLLM(.init(endpoint: "https://api.openai.com/v1"))), .debug(.translationLLM(.init(model: "gpt-4o-mini", key: "sk-test"))),
            .debug(.translationLLM(.init(key: ""))),
            .debug(.translationService(.init(service: .llm, state: .failed(.format), endpoint: "http://127.0.0.1:8899/v1"))),
            .debug(.listenBrainzStats(.empty)), .debug(.listenBrainzStats(.stale)), .debug(.listenBrainzStats(.failed)),
            .debug(.listenBrainzStats(.rateLimited)), .debug(.listenBrainzStats(nil)),
            .debug(.listeningSource(source: "lastfm", lastfm: nil, listenBrainz: nil)),
            .debug(.listeningSource(source: nil, lastfm: "0", listenBrainz: "1")),
            .debug(.listeningSource(source: "auto", lastfm: "off", listenBrainz: "off")),
            .debug(.listeningSource(source: "off", lastfm: "off", listenBrainz: "off")),
            .debug(.listenBrainzRetry(count: 5, minutes: 45)), .debug(.listenBrainzRetry(count: nil)),
            .debug(.listenBrainzBackfill(.pending(count: 12))), .debug(.listenBrainzBackfill(.pending(count: 0))),
            .debug(.listenBrainzBackfill(.running)), .debug(.listenBrainzBackfill(.reading)), .debug(.listenBrainzBackfill(.lookingUp)),
            .debug(.listenBrainzBackfill(.done)),
            .debug(.listenBrainzBackfill(.aborted)),
            .debug(.listenBrainzBackfill(nil)), .debug(.listenBrainzBackfillRun),
            .debug(.listenBrainzBackfillList(true)), .debug(.listenBrainzBackfillList(false)),
            .debug(.pendingListenReveal(true)), .debug(.pendingListenReveal(false)),
            .debug(.pendingListenDelete(page: .lastfm, index: 0)), .debug(.pendingListenDelete(page: .listenbrainz, index: 2)),
            .debug(.listenBrainzRebuildTiming(confirm: 60, interval: 0)), .debug(.listenBrainzRebuildTiming(confirm: nil, interval: nil)),
            .debug(.listenBrainzRescan(from: 1_700_000_000, to: 1_700_086_400)),
            .debug(.listenBrainzServices(.linked)), .debug(.listenBrainzServices(.unlinked)), .debug(.listenBrainzServices(nil)),
            .debug(.listenBrainzWebImport(.offered)),
            .debug(.listenBrainzWebImport(.crowded)),
            .debug(.listenBrainzWebImport(.pause)),
            .debug(.listenBrainzWebImport(.connect)),
            .debug(.listenBrainzWebImport(.queued)),
            .debug(.listenBrainzWebImport(.importing)),
            .debug(.listenBrainzWebImport(.synced)),
            .debug(.listenBrainzWebImport(.error)),
            .debug(.listenBrainzWebImport(.resume)),
            .debug(.listenBrainzWebImport(.backfill)),
            .debug(.listenBrainzWebImport(.twice)),
            .debug(.listenBrainzWebImport(nil)),
            .debug(.listenBrainzLastfmHistory(.fresh)), .debug(.listenBrainzLastfmHistory(.dismissed)),
            .debug(.listenBrainzLastfmHistory(.imported)), .debug(.listenBrainzLastfmHistory(nil)),
            .debug(.listenBrainzLove(.loved)), .debug(.listenBrainzLove(.unloved)), .debug(.listenBrainzLove(.failed)), .debug(.listenBrainzLove(nil)),
            .debug(.listenBrainzDelete(index: 3, confirm: false)), .debug(.listenBrainzDelete(index: 0, confirm: true)),
            .debug(.listenBrainzHistory(.init(state: .paging, progress: 0.25))), .debug(.listenBrainzHistory(.init(state: .exportFailed))),
            .debug(.listenBrainzHistory(.init(state: .done))), .debug(.listenBrainzHistory(nil)),
            .debug(.listenBrainzHistory(.init(state: .rebuilding))),
            .debug(.listenBrainzServer(root: "http://127.0.0.1:8765", user: "fake", token: "t")), .debug(.listenBrainzServer(root: nil)),
            .debug(.lastfmServer(root: "http://127.0.0.1:8766/2.0/", user: "fake")), .debug(.lastfmServer(root: nil)),
            .debug(.listenSync(direction: .lastfmToListenBrainz, action: .count)), .debug(.listenSync(direction: .listenBrainzToLastfm, action: .list(true))),
            .debug(.listenSync(direction: .listenBrainzToLastfm, action: .list(false))), .debug(.listenSync(direction: .lastfmToListenBrainz, action: .sync)),
            .debug(.listenSync(direction: .listenBrainzToLastfm, action: .confirm(true))), .debug(.listenSync(direction: .listenBrainzToLastfm, action: .confirm(false))),
            .debug(.listenSync(direction: .listenBrainzToLastfm, action: .select(source: "pano scrobbler", on: false))),
            .debug(.listenSync(direction: .listenBrainzToLastfm, action: .auto(true))), .debug(.listenSync(direction: .lastfmToListenBrainz, action: .confirmAuto(false))),
            .debug(.listenSync(direction: .lastfmToListenBrainz, action: .autoInterval(90))), .debug(.listenSync(direction: .lastfmToListenBrainz, action: .autoInterval(nil))),
            .debug(.listenSync(direction: .listenBrainzToLastfm, action: .autoCheck)),
            .debug(.listenImport(.open(path: "/Users/x/Downloads/recenttracks-x 1.csv"))), .debug(.listenImport(.list(true))),
            .debug(.listenImport(.list(false))), .debug(.listenImport(.start)), .debug(.listenImport(.stop)), .debug(.listenImport(.reset)),
            .debug(.listeningLoveToggle(row: nil)), .debug(.listeningLoveToggle(row: 2)),
            .debug(.lastfmBuiltin(rejected: true)), .debug(.lastfmBuiltin(rejected: false)), .debug(.lastfmBuiltin(rejected: nil)),
            .debug(.lastfmReads(rejected: true)), .debug(.lastfmReads(rejected: true, key: "own")),
            .debug(.lastfmReads(rejected: true, key: "builtin")), .debug(.lastfmReads(rejected: false)), .debug(.lastfmReads(rejected: nil)),
            .debug(.lastfmReads(rejected: false, fallback: true)),
            .debug(.lastfmBuiltinPro(pro: true)), .debug(.lastfmBuiltinPro(pro: false)), .debug(.lastfmBuiltinPro(pro: nil)),
            .debug(.lastfmBuiltinPro(pro: true, until: "2027-01-18")), .debug(.lastfmBuiltinPro(pro: true, until: "2026-12-25", checkedDaysAgo: 8)),
            .debug(.lastfmCredentials(hidden: true)), .debug(.lastfmCredentials(hidden: false)),
            .debug(.lastfmOwnPro(pro: true)), .debug(.lastfmOwnPro(pro: false)), .debug(.lastfmOwnPro(pro: nil)),
            .debug(.lastfmUnverifiable(action: "submit")), .debug(.lastfmUnverifiable(action: "dry-run")),
            .debug(.lastfmUnverifiable(action: "refresh")), .debug(.lastfmUnverifiable(action: "preview-left")),
            .debug(.lastfmRecentPage(page: 1)), .debug(.lastfmRecentPage(page: 37)),
            .debug(.listenBrainzRecentPage(page: 1)), .debug(.listenBrainzRecentPage(page: 812)),
            .debug(.feature(key: "listenbrainz_submit", value: "false")), .debug(.feature(key: "players", value: "[\"music\", \"auto\"]")),
            .debug(.feature(key: "lyrics_translation_engines", value: #"[{"id":"google","on":true},{"id":"apple","on":false}]"#)),
            .debug(.lastfmKeySource(builtin: true)), .debug(.lastfmKeySource(builtin: false)), .debug(.lastfmKeySource(builtin: nil)),
            .debug(.lastfmLink(disconnected: true)), .debug(.lastfmLink(disconnected: false)),
            .debug(.lastfmWizard(editingKeys: false)), .debug(.lastfmWizard(editingKeys: true)), .debug(.lastfmWizardClose),
            .debug(.onboardingStep(.welcome)), .debug(.onboardingStep(.playerChoice)), .debug(.onboardingStep(.browserPairing)),
            .debug(.onboardingStep(.background)), .debug(.onboardingStep(.displayMode)), .debug(.onboardingStep(.notchStyle)),
            .debug(.onboardingStep(.done)),
            .debug(.managerInstrumental(key: "歌手|歌 & 名|专辑", on: true)), .debug(.managerInstrumental(key: "a|b|", on: false)),
            .debug(.externalEdit(key: "歌手|歌 & 名|专辑")),
            .debug(.managerList(op: "search:歌 & 名")), .debug(.managerList(op: "key:down")),
            .debug(.managerList(op: "rightclick:3")), .debug(.managerList(op: "instrumental:on")),
            .debug(.managerList(op: "selectrows:0,1,2")), .debug(.managerList(op: "batch:instrumental")),
            .debug(.managerList(op: "text:[00:01.00]一 & 二\n[00:02.00]三")),
            .debug(.previewClick(delayMs: 150, dy: 0)), .debug(.previewClick(delayMs: 0, dy: -24)),
            .debug(.mainThreadGaps(on: true)), .debug(.mainThreadGaps(on: false)), .debug(.mainThreadGaps(on: true, minMs: 20)),
            .debug(.mainThreadStall(seconds: 7, throttle: nil)), .debug(.mainThreadStall(seconds: 6.5, throttle: "low_priority")),
            .debug(.mainThreadStall(seconds: 8, throttle: nil, busy: true)),
            .debug(.mainThreadStall(seconds: 12, throttle: "locked", lock: true, unrecovered: true)),
            .debug(.rainbow(overlay: true, notch: nil)), .debug(.rainbow(overlay: false, notch: true)),
            .debug(.rainbow(overlay: nil, notch: nil, menuBar: false)),
            .debug(.captureHide(overlay: true, notch: nil, mini: nil)), .debug(.captureHide(overlay: false, notch: true, mini: false)),
            .debug(.captureHide(overlay: nil, notch: nil, mini: true)),
            .debug(.adHide(overlay: nil, notch: false, mini: true)), .debug(.adHide(overlay: true, notch: nil, mini: nil)),
            .debug(.noLyricsTitle(overlay: true, menuBar: nil)), .debug(.noLyricsTitle(overlay: false, menuBar: true)),
            .debug(.noLyricsHide(overlay: false, notch: nil, mini: nil)), .debug(.noLyricsHide(overlay: true, notch: false, mini: true)),
            .debug(.overlayText(opacity: 0.4, color: "cover")), .debug(.overlayText(opacity: 1, color: nil)),
            .debug(.overlayText(opacity: nil, color: "rainbow")),
            .debug(.overlayText(opacity: nil, color: nil, stroke: false, strokeWidth: nil)),
            .debug(.overlayText(opacity: 0.5, color: "custom", stroke: true, strokeWidth: .standard)),
            .debug(.overlayControls(.init(show: false, adjust: true))),
            .debug(.overlayHover(at: .controls)), .debug(.overlayHover(at: .outside, fade: false, opacity: 0)),
            .debug(.overlayHover(at: .controlsseam, keep: true)), .debug(.overlayHover(at: nil, trigger: .controlsOnly)),
            .debug(.overlayHover(at: .controlsedge, fade: true, opacity: 0.2, keep: true, trigger: .lyricsAndControls)),
            .debug(.overlayPlace(mode: .topCenter)), .debug(.overlayPlace(mode: nil, nextScreen: true)),
            .debug(.overlayDrag(.begin)), .debug(.overlayDrag(.move, dx: -3.5, dy: 20)),
            .debug(.overlayDrag(.drop, dx: 1, movesPointer: false)),
            .debug(.overlayControls(.init(hover: .unlockPill, favorite: .auto, notice: true, follow: false, theme: "karaoke", backdrop: .off))),
            .debug(.menuBarDisplay(artwork: true, content: nil)), .debug(.menuBarDisplay(artwork: nil, content: "title")),
            .debug(.menuBarDisplay(artwork: false, content: "lyrics")),
            .debug(.menuBarDisplay(artwork: nil, content: nil, iconSize: "small")),
            .debug(.menuBarDisplay(artwork: nil, content: nil, iconSize: "large", iconStyle: "classic")),
            .debug(.menuBarDisplay(artwork: nil, content: nil, hoverControls: false)),
            .debug(.menuBarDisplay(artwork: nil, content: "translation", secondary: "off")),
            .debug(.menuBarDisplay(artwork: nil, content: nil, alignment: "center")),
            .debug(.menuBarDisplay(artwork: nil, content: nil, widthMode: "adaptive")),
            .debug(.menuBarDisplay(artwork: nil, content: nil, iconAnimates: true)),
            .debug(.menuBarDisplay(artwork: nil, content: nil, iconPosition: "trailing", textColorHex: "#FF6A0080")),
            .debug(.menuBarDisplay(artwork: nil, content: nil, textColorHex: "")),
            .debug(.menuBarDisplay(artwork: nil, content: nil, keepsLyricsWhenPaused: false)),
            .debug(.settingsSearch(query: "OBS 输出")), .debug(.settingsSearch(query: "OBS 输出", hold: 20)),
            .debug(.hoverNote(query: "越南 VNG")), .debug(.hoverNote(query: nil)),
            .debug(.forceHover(style: .glassRow)), .debug(.forceHover(style: .glassListRow)),
            .debug(.forceHover(style: .glassIcon)), .debug(.forceHover(style: nil)),
            .debug(.importLyrics(paths: ["/tmp/歌 词.lrc", "/tmp/歌 词.tr.lrc"])),
            .debug(.importLyrics(paths: [])),
            .debug(.importLyricsFolder(path: "/tmp/歌 词")),
            .debug(.importLibrary), .debug(.importWatch(path: "/tmp/歌 词")), .debug(.importWatch(path: nil)),
            .debug(.fontImport(path: "/tmp/字 体/Test Font.ttf")), .debug(.fontRemove(family: "Lyrimuse Test Font")),
            .debug(.fontFamily(surface: "window", family: "PingFang SC")), .debug(.fontFamily(surface: "menubar", family: "")),
            .debug(.managerDecision(key: nil)), .debug(.managerDecision(key: "Michael Jackson|Billie Jean|Thriller")),
            .debug(.lyricsSearch(key: "Michael Jackson|Blood on the Dance Floor|HIStory ~dur254")),
            .debug(.lyricsSearchMute(sources: ["qq", "lrclib"], hidesStored: false)),
            .debug(.lyricsSearchMute(sources: ["qq"], hidesStored: true)), .debug(.lyricsSearchMute(sources: [], hidesStored: true)),
            .debug(.lyricsSearchMute(sources: [], hidesStored: false)),
            .debug(.lyricsSearchPad(count: 30, rowDiff: true)), .debug(.lyricsSearchPad(count: 25, rowDiff: false)),
            .debug(.lyricsSearchPad(count: 0, rowDiff: true)),
            .debug(.editNotifyChannel(id: nil)), .debug(.editNotifyChannel(id: "Legacy-1")),
            .debug(.notifyPreview(id: "", kind: .daily)), .debug(.notifyPreview(id: "Legacy-1", kind: .weekly)),
            .debug(.notifyPreview(id: nil, kind: nil)),
            .debug(.notifyTestResult(id: "t 1")), .debug(.notifyTestResult(id: nil)),
            .debug(.scrobbleHold(minutes: 45, id: "pe 1", player: "com.apple.Music")), .debug(.scrobbleHold(minutes: 9, id: nil, player: nil)),
            .debug(.scrobbleHold(minutes: 0, id: "pe-1", player: "com.apple.Music")), .debug(.scrobbleHold(minutes: 0, id: nil, player: nil)),
            .debug(.pushHold(minutes: 60, id: "b1")), .debug(.pushHold(minutes: 0, id: nil)),
            .debug(.scrobbleHoldParked(drop: nil)), .debug(.scrobbleHoldParked(drop: "io.github.grapedjuice.ytm-rs")),
            .debug(.updateAutoInstall(.simulate(.locked))), .debug(.updateAutoInstall(.simulate(.idle))),
            .debug(.updateAutoInstall(.simulate(nil))), .debug(.updateAutoInstall(.pendingHours(25))),
            .debug(.updateAutoInstall(.pendingHours(0.5))), .debug(.updateAutoInstall(.check)), .debug(.updateAutoInstall(.install)),
            .debug(.updateAutoInstall(.cancel)),
            .debug(.updateAutoInstall(.fakeInstall(.reply))), .debug(.updateAutoInstall(.fakeInstall(.immediate))),
            .debug(.updateAutoInstall(.fakeInstall(.fail))), .debug(.updateAutoInstall(.fakeInstall(.off))),
            .debug(.updateAutoInstall(.notifyAvailable(version: "1.0.0"))),
            .debug(.updateNotes(.scroll(toBottom: true))), .debug(.updateNotes(.scroll(toBottom: false))),
            .debug(.updateNotes(.changelog(language: nil))), .debug(.updateNotes(.changelog(language: "en"))),
            .debug(.updateSource(.set(.auto))), .debug(.updateSource(.set(.github))), .debug(.updateSource(.fail([.mirror]))),
            .debug(.updateSource(.fail([]))), .debug(.updateSource(.region("CN"))), .debug(.updateSource(.region(nil))),
            .debug(.updateSource(.fail([.mirror, .github]))), .debug(.updateSource(.failDownload([.github]))),
            .debug(.updateSource(.failDownload([.mirror, .github]))), .debug(.updateSource(.failDownload([]))),
            .debug(.updateSource(.retryAfter(90))), .debug(.updateSource(.retryAfter(nil))),
            .debug(.updateSource(.pretendOlder(true))), .debug(.updateSource(.pretendOlder(false))),
            .debug(.updateSource(.pretendBackground(true))), .debug(.updateSource(.pretendBackground(false))),
            .debug(.updateSource(.beta(true))), .debug(.updateSource(.beta(false))),
            .debug(.updateSource(.stall([.github]))), .debug(.updateSource(.stall([.mirror, .github]))), .debug(.updateSource(.stall([]))),
            .debug(.updateSource(.declineTakeover(true))), .debug(.updateSource(.declineTakeover(false))),
            .debug(.updateSource(.failList(true))), .debug(.updateSource(.failList(false))),
            .debug(.simulate(title: "长 版", artist: "Lyrimuse测试", album: "", duration: 420, position: 410, playing: true,
                             playingDuration: 430.853, rate: 1.5, lyricsPath: "/tmp/a b.lrc")),
            .debug(.fullScreenGame(layer: 26, quiet: false)), .debug(.fullScreenGame(layer: nil, quiet: false)),
            .debug(.fullScreenGame(layer: 26, quiet: true)), .debug(.fullScreenGame(layer: nil, quiet: true)),
            .debug(.accessibilityAccess(nil)), .debug(.accessibilityAccess(.init(scope: .none))),
            .debug(.accessibilityAccess(.init(scope: .partial))), .debug(.accessibilityAccess(.init(scope: .full))),
            .debug(.accessibilityAccess(.init(scope: .partial, allowed: ["com.amazon.music", "com.soda.music"]))),
            .debug(.lyricsMiniPanel(on: true)), .debug(.lyricsMiniPanel(on: false)),
            .debug(.positionHint(on: true)), .debug(.positionHint(on: false)),
            .debug(.idlePreview(nil)), .debug(.idlePreview(LyrimuseDeepLink.IdlePreview())),
            .debug(.idlePreview(LyrimuseDeepLink.IdlePreview(width: 1288, height: 740, appearance: "light", recent: "albums", artists: false))),
            .debug(.idlePreview(LyrimuseDeepLink.IdlePreview(title: "They Don't Care About Us", artist: "Michael Jackson",
                                                             album: "HIStory & 歌 词", playedAt: 1_765_958_640))),
            .debug(.fullScreenHide(overlay: true, notch: false, mini: nil)), .debug(.fullScreenHide(overlay: nil, notch: nil, mini: true)),
            .setPlayMode(.list), .setPlayMode(.shuffle), .setPlayMode(.repeatAll), .setPlayMode(.repeatOne),
            .setPlayMode(.repeatOne, expect: "vlc"), .action(.nextTrackHotkey, on: nil, stepSeconds: nil, expect: "apple_music"),
            .action(.toggleFavoriteHotkey, on: false, stepSeconds: nil, expect: "vlc"),
            .debug(.notchSoundPanel(.open)), .debug(.notchSoundPanel(.close)), .debug(.notchSoundPanel(.select(3))),
            .debug(.notchQuickEdit(.enter)), .debug(.notchQuickEdit(.exit)), .debug(.notchQuickEdit(.remove(.init(row: 1, slot: 2)))),
            .debug(.notchQuickEdit(.add(.divider, .init(row: 1, slot: 0)))), .debug(.notchQuickEdit(.add(.lyricsWindow, nil))),
            .debug(.notchQuickEdit(.move(.init(row: 0, slot: 0), to: .init(row: 1, slot: 4)))),
            .debug(.notchQuickEdit(.addPanel(open: true))), .debug(.notchQuickEdit(.dragPreview(on: true))),
            .debug(.notchQuickEdit(.dragPreview(on: false))),
        ] + LyrimuseAction.allCases.map { .action($0, on: nil, stepSeconds: nil) }
        for value in all {
            let url = value.url(scheme: scheme)
            expectEqual(url.flatMap { LyrimuseDeepLink(url: $0, scheme: scheme) }, value,
                        "深链往返: \(url?.absoluteString ?? "nil")")
        }
    }

    // ---- 设置二级分段 ----
    do {
        expectEqual(S.section(in: "/lyrics/manage"), .init(storageKey: SettingsSearchCatalog.lyricsSectionKey, value: "manage"),
                    "设置分段: 歌词 › 歌词库")
        for (alias, value) in [("sources", "fetch"), ("language", "translation"), ("timing", "display"), ("library", "manage")] {
            expectEqual(S.section(in: "/lyrics/\(alias)"), .init(storageKey: SettingsSearchCatalog.lyricsSectionKey, value: value),
                        "设置分段: 歌词页按显示名的别名 \(alias) 落到 \(value)")
        }
        expectEqual(S.section(in: "/appearance/menu-bar"), .init(storageKey: LyricsSurface.appearanceSectionStorageKey, value: "menuBar"),
                    "设置分段: 连字符写法换成 rawValue")
        expectEqual(S.section(in: "/account/lastfm/on-this-day"), .init(storageKey: SettingsSearchCatalog.lastfmSectionKey, value: "onThisDay"),
                    "设置分段: 账号页分段")
        expectEqual(S.section(in: "/lyrics"), nil, "设置分段: 没带分段")
        expectEqual(S.section(in: "/lyrics/nope"), nil, "设置分段: 认不出的分段")
        expectEqual(S.pagePath(of: "/lyrics/manage"), "/lyrics", "设置分段: 去掉分段剩下那一页")
        expectEqual(S.pagePath(of: "/account/discord/privacy"), "/account/discord", "设置分段: 账号页去掉分段")
        expectEqual(S.pagePath(of: "/lyrics/nope"), "/lyrics", "设置分段: 认不出的分段也去掉,翻到那一页")
        expectEqual(S.pagePath(of: "/shortcuts/nope"), "/shortcuts", "设置分段: 没有分段的页带了一段也翻到那一页")
        expectEqual(S.pagePath(of: "/account/lastfm"), "/account/lastfm", "设置分段: 两段的账号页本身原样")
        expectEqual(S.pagePath(of: "/account/nope"), "/account/nope", "设置分段: 去掉一段也不是一页时原样(只叫出设置窗口)")
        expectEqual(S(path: S.pagePath(of: "/appearance/notch")), .tab("appearance"), "设置分段: 去掉分段后认得出那一页")

        // 表里存的值必须是 App 里各 Section 枚举真有的 rawValue:对不上的话链接翻过去落在一个不存在的分段上。
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ rel: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let settingsView = source("lyrimuse/SettingsView.swift")
        let accounts = source("lyrimuse/AccountLinkingTab.swift")
        let declared: [String: Bool] = [
            "lyrics": settingsView.contains("case fetch, translation, display, manage"),
            "player": settingsView.contains("case players, linkage, permissions"),
            "appearance": settingsView.contains("case overlay, notch, liveActivity, menuBar, touchBar, lyricsWindow\n"),
            "account/lastfm": accounts.contains("case stats, chart, onThisDay") && accounts.contains("        case settings\n"),
            "account/discord": accounts.contains("case display, buttons, privacy"),
            "account/listenbrainz": accounts.contains("case stats, chart, footprint, settings\n"),
        ]
        expectEqual(Set(S.sectionTable.keys), Set(declared.keys), "设置分段: 有分段的就这六页")
        for (page, ok) in declared.sorted(by: { $0.key < $1.key }) {
            expectEqual(ok, true, "设置分段: \(page) 的取值跟 App 枚举对得上(枚举改了这张表要跟着改)")
        }
    }

    // ---- 对外文档 docs/url-scheme(.<语言>).md:每一份都写到每个动作、播放模式、设置页和分段 ----
    do {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let names = LyrimuseAction.allCases.map(\.linkName) + LyrimuseDeepLink.extraActionNames
        let modes = LyrimuseDeepLink.playModeNames.keys.sorted()
        let pages = SettingsDeepLink.tabNames.map { "/" + $0 } + SettingsDeepLink.Account.allCases.map { "/account/" + $0.rawValue }
            + ["/software-update", "/lastfm-suggestions", "/linked-platforms", "/labs"]
        // 分段别名(web-lyrics、obs 跳到同页的另一个分段)不写进对外文档。
        let sections = SettingsDeepLink.sectionTable.values.flatMap { $0.values.keys }
            .filter { !["web-lyrics", "obs"].contains($0) }.map { "/" + $0 }
        // 不带路径就能开的链接(lyrics-share、whats-new 这类),从解析的 switch 里 `case ("<host>", "")` 那几行取。
        let parser = (try? String(contentsOf: repo.appendingPathComponent("lyrimuse/Sources/LyrimuseCore/Integrations/LyrimuseDeepLink.swift"),
                                  encoding: .utf8)) ?? ""
        let hostPattern = try! NSRegularExpression(pattern: #"case \("([a-z-]+)", ""\)"#)
        // 彩蛋链接(`easterEggHosts`)不对外,不要求文档写到。
        let hosts = hostPattern.matches(in: parser, range: NSRange(parser.startIndex..., in: parser)).compactMap {
            Range($0.range(at: 1), in: parser).map { String(parser[$0]) }
        }.filter { !LyrimuseDeepLink.easterEggHosts.contains($0) }.map { "lyrimuse://" + $0 }
        expectEqual(hosts.count >= 8, true, "对外文档: 从 LyrimuseDeepLink 的解析里认出不带路径的链接(写法改了就改这里的正则)")
        for file in ["docs/url-scheme.md", "docs/url-scheme.zh-CN.md"] + LyrimuseDeepLink.docsLanguages.map({ "docs/url-scheme.\(UILanguage.localeIdentifier(for: $0)).md" }) {
            let doc = (try? String(contentsOf: repo.appendingPathComponent(file), encoding: .utf8)) ?? ""
            expectEqual(doc.isEmpty, false, "对外文档: \(file) 在")
            let missing = names.filter { !doc.contains("`\($0)`") && !doc.contains("action/\($0)") }
                + (modes + pages + Set(sections).sorted()).filter { !doc.contains("`\($0)`") }
                + hosts.filter { !doc.contains("`\($0)`") && !doc.contains("`\($0)?") }
            expectEqual(missing, [], "对外文档: \(file) 写到了每个动作、播放模式、设置页、分段和开窗链接")
        }
        expectEqual(LyrimuseDeepLink.referenceURL(language: "zh-hant").lastPathComponent, "url-scheme.zh-CN.md",
                    "对外文档: 中文界面开中文那份")
        expectEqual(LyrimuseDeepLink.referenceURL(language: "en").lastPathComponent, "url-scheme.md", "对外文档: 英文界面开英文那份")
        expectEqual(["ja", "ko", "es", "fr", "de", "it", "pt-br", "vi", "ru", "uk", "th", "tr", "hi", "pl"].map { LyrimuseDeepLink.referenceURL(language: $0).lastPathComponent },
                    ["url-scheme.ja.md", "url-scheme.ko.md", "url-scheme.es.md", "url-scheme.fr.md", "url-scheme.de.md", "url-scheme.it.md", "url-scheme.pt-BR.md", "url-scheme.vi.md", "url-scheme.ru.md", "url-scheme.uk.md", "url-scheme.th.md", "url-scheme.tr.md", "url-scheme.hi.md", "url-scheme.md"],
                    "对外文档: 日韩西法德意葡越俄乌泰土印地界面开各自那份,认不出的语言开英文")
    }

    // ---- App 侧接线:只有一处分派,认不出的不落进授权回调 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ rel: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let delegate = source("lyrimuse/AppDelegate.swift")
        let router = source("lyrimuse/Settings/DeepLinkRouter.swift")
        let statusItem = source("lyrimuse/MenuBar/MenuBarStatusItem.swift")
        let manager = source("lyrimuse/LyricsManager/LyricsManagerView.swift")
        expectEqual(sourceHas(router, "case let .lyricsManagerSongVersions(key, showEvidence, compare):\n            AppActions.shared.openLyricsManager?()\n            AppActions.shared.requestSongVersions(key: key, showEvidence: showEvidence, compare: compare)")
                    && manager.contains(".onReceive(AppActions.shared.songVersionsRequests) { if !pendingAutoFocus { consumeSongVersionsRequest() } }")
                    && sourceHas(manager, "guard pendingAutoFocus else {\n                    consumeSongVersionsRequest()")
                    && sourceHas(manager, "DispatchQueue.main.async { windowFrame.focusList() }\n                // 链接带的条目排在自动定位之后")
                    && manager.contains("guard showSongVersions || !windowFrame.hasAttachedSheet,")
                    && manager.contains("Date().timeIntervalSince(request.at) < 60, let key = request.key ?? singleSelectedKey,")
                    && manager.contains("store.songMembership(forKey: key) != nil, select(key) else { return }"), true,
                    "深链接线: 同曲条目面板在开窗那一轮读完缓存、自动定位之后才取,条件同「⋯」里那一项,有没保存的修改先问,开着别的面板不动,信箱只认 60 秒内的请求")
        let sheet = source("lyrimuse/LyricsManager/SongVersionsSheet.swift")
        expectEqual(sourceHas(manager, "songVersionsShowEvidence = request.showEvidence\n        songVersionsCompare = request.compare\n        showSongVersions = true")
                    && manager.contains(".sheet(isPresented: $showSongVersions, onDismiss: { songVersionsShowEvidence = false; songVersionsCompare = nil }) {")
                    && sourceHas(manager, "onOpen: { other in revealInList(other) }, showEvidence: songVersionsShowEvidence,\n                                  compareKey: songVersionsCompare)")
                    && sheet.contains(".onChange(of: \"\\(summary.key)#\\(showEvidence)\", initial: true) { _, _ in if showEvidence { evidenceExpanded = true } }")
                    && sheet.contains(".onChange(of: \"\\(summary.key)#\\(compareKey ?? \"\")\", initial: true) { _, _ in if let compareKey { selected = compareKey } }"), true,
                    "深链接线: evidence=1 打开同曲条目就展开匹配依据、compare 选中那一条的对照,开着时换一首也照办;面板关掉后手点打开照旧")
        expectEqual(statusItem.contains("if quick != nil || editing, panelIsOpen { panelController.close() }"), true,
                    "深链接线: 面板带 quick(含 quick=edit)时开着也不关,翻到那一页")
        expectEqual(router.contains("guard let success else {") && router.contains("ExternalOpener.open(url)"), true,
                    "深链接线: x-callback 只往解析层放行的地址回传")
        expectEqual(router.contains("playing: hasTrack && p.isPlayingSmoothed"), true,
                    "深链接线: x-callback 的 playing 按在不在放算,暂停时为 0(曲目各项照样带上)")
        expectEqual(delegate.contains("DeepLinkRouter.handle(url)") && !delegate.contains("handleAuthCallback()"), true,
                    "深链接线: AppDelegate 只交给 DeepLinkRouter,不再兜底调授权回调")
        expectEqual(router.contains("let logged = (url.host ?? \"\") + url.path") && !router.contains("url.absoluteString"), true,
                    "深链接线: 日志不记查询参数(Last.fm 回跳带 token,导出诊断会带走 App 日志)")
        expectEqual(sourceHas(router, "case .lastfmAuthCallback:\n            LastfmConnectController.shared.handleAuthCallback()")
                    && router.contains("GlobalHotkeys.flashHint(icon: \"link\", text: L10n.t(\"无法识别的链接\"))"), true,
                    "深链接线: 授权回调只认自己那个 host,认不出的闪一句")
    }
}
