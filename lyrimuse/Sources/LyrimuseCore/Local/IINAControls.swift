import AppKit
import ApplicationServices
import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// IINA 没有脚本接口(mpv 的 IPC 默认关),菜单栏里的播放项在它不在前台时都灰着、按不动。失焦时的三项播放控制和循环档都走
/// 音乐模式窗口里的键(不激活 IINA、不发按键),循环档和待播列表读菜单栏(灰着也读得到,内容是此刻的):
/// - 播放控制:音乐模式窗口的直接子元素里那三颗没有标签的键,同一行从左到右是上一首、播放 / 暂停、下一首(`transportIndex`)。
///   音乐模式窗口按「关闭音乐模式」那颗键的提示认;视频窗口不按(它播放条两侧的箭头默认是变速、不是换曲)。
/// - 循环:读「回放」菜单里「单文件循环」「播放列表循环」的勾(关掉那一档的勾要晚 0.3~0.6 秒才去掉);写按音乐模式窗口播放列表
///   那一栏的循环键(提示「重复」,播放列表那一栏收起时也在),一下进一档,不循环 → 单文件 → 播放列表 → 不循环,每按一下等勾变了
///   再按下一下。随机读不出(键上只有颜色、菜单里没有这一项),不接;随机是把列表本身打乱,菜单里的列表顺序就是之后放的顺序。
/// - 音量:菜单「音量: 70」读得出,写只有前台才能按的菜单项和要弹出浮层的滑块,不接。
/// 菜单项标题和键的提示按 IINA 包里各语言的 .strings 认(`IINALocalized`),不写死哪种语言。要辅助功能权限;会阻塞跨进程调用,
/// 别在主线程调。见 02 章决策 316。
public enum IINAControls {
    public typealias Mode = MusicPlaybackController.MusicPlaybackMode

    public static let bundleID = PlaybackPlayer.iina.bundleIdentifier
    public static let options: MusicPlaybackController.PlaybackModeOptions = [.repeatAll, .repeatOne]
    /// 按一下循环键进一档的顺序。
    public static let cycle: [Mode] = [.list, .repeatOne, .repeatAll]
    /// 每按一下等勾变:最多等这么久、隔这么久看一次。
    static let confirmWait: TimeInterval = 1.5
    static let confirmPollInterval: TimeInterval = 0.1
    /// 一次切换最多按几下:绕一圈两下就够,不重按(重按碰上勾晚到会多进一档)。
    static let maxPresses = 2
    static let axTimeout: Float = 0.25

    private static let writeLock = NSLock()

    // MARK: 播放控制

    /// 一行键的位置 → 这项控制按第几颗:正好三颗、竖直中线相差不超过 4 点,按横坐标从左到右是上一首、播放 / 暂停、下一首;
    /// 认不出为 nil。纯函数,selftest 覆盖。
    public static func transportIndex(_ command: PlaybackMenuControl.Command, frames: [CGRect]) -> Int? {
        guard frames.count == 3, let first = frames.first,
              frames.allSatisfy({ abs($0.midY - first.midY) <= 4 }) else { return nil }
        let order = frames.indices.sorted { frames[$0].minX < frames[$1].minX }
        guard Set(order.map { frames[$0].minX }).count == 3 else { return nil }
        switch command {
        case .previousTrack: return order[0]
        case .playPause: return order[1]
        case .nextTrack: return order[2]
        }
    }

    /// 按音乐模式窗口里的一项播放控制。只回报 AXPress 送没送出,播放状态由下一拍轮询读回。由 `PlaybackMenuControl.press` 转来,
    /// 排在播放控制的命令队列里。
    public static func press(_ command: PlaybackMenuControl.Command) -> PlaybackMenuControl.Outcome {
        guard AXIsProcessTrusted() else { return .notTrusted }
        if AccessibilityAccess.refuses(bundleID: bundleID) { return .notTrusted }
        guard let pid = PlayerProcess.pid(bundleID: bundleID) else { return .playerNotRunning }
        let found = musicWindow(pid: pid)
        noteMusicWindow(open: found != nil, at: Date())
        guard let window = found else { return .menuUnavailable }
        let buttons = MenuBarAX.children(window, timeout: axTimeout).filter {
            role($0) == kAXButtonRole && (attribute($0, kAXDescriptionAttribute) as? String ?? "").isEmpty
                && (attribute($0, kAXTitleAttribute) as? String ?? "").isEmpty
        }
        let frames = buttons.compactMap(frame)
        guard frames.count == buttons.count, let index = transportIndex(command, frames: frames) else { return .menuUnavailable }
        let result = AXUIElementPerformAction(buttons[index], kAXPressAction as CFString)
        return result == .success ? .pressed : .pressFailed(code: result.rawValue)
    }

    // MARK: 音乐模式窗口开没开着

    /// 最近一次看到的音乐模式窗口开没开着、什么时候看的。焦点被占、单问 IINA 那份时在后台每隔 `musicWindowRecheck` 看一次
    /// (`refreshMusicWindow`),按键时顺手记;播放控制判通路时只读这份(`musicWindowOpen`),主线程上不碰辅助功能。
    private static let musicWindowSeen = OSAllocatedUnfairLock<(open: Bool, at: Date)?>(initialState: nil)
    static let musicWindowRecheck: TimeInterval = 1

    static func noteMusicWindow(open: Bool, at: Date) {
        musicWindowSeen.withLock { $0 = (open, at) }
    }

    /// 离上次看过不到 `musicWindowRecheck` 就不再看。纯函数,selftest 覆盖。
    public static func shouldRecheckMusicWindow(lastCheckedAt: Date?, now: Date) -> Bool {
        guard let lastCheckedAt else { return true }
        return now.timeIntervalSince(lastCheckedAt) >= musicWindowRecheck || now < lastCheckedAt
    }

    /// 后台调:到点就看一次音乐模式窗口开没开着。没授权辅助功能时不看、不记(看不出来,按键那一下会报要授权)。
    public static func refreshMusicWindow(pid: pid_t?, now: Date = Date()) {
        guard let pid, pid > 0, AXIsProcessTrusted(),
              shouldRecheckMusicWindow(lastCheckedAt: musicWindowSeen.withLock({ $0?.at }), now: now) else { return }
        noteMusicWindow(open: musicWindow(pid: pid) != nil, at: now)
    }

    /// 音乐模式窗口开着没有;没看过为 nil(当开着,不把还没看过的画灰)。
    public static func musicWindowOpen() -> Bool? {
        musicWindowSeen.withLock { $0?.open }
    }

    // MARK: 循环

    /// 两项菜单的勾 → 档位:单文件循环勾着就是单曲循环(两项都勾时也是它先起作用),只勾播放列表循环是列表循环,都没勾是列表。
    /// 纯函数,selftest 覆盖。
    public static func mode(fileLoop: Bool, playlistLoop: Bool) -> Mode {
        fileLoop ? .repeatOne : (playlistLoop ? .repeatAll : .list)
    }

    /// 从 `from` 按到 `to` 要按几下;随机(不在 `cycle` 里)为 nil。纯函数,selftest 覆盖。
    public static func presses(from: Mode, to: Mode) -> Int? {
        guard let i = cycle.firstIndex(of: from), let j = cycle.firstIndex(of: to) else { return nil }
        return (j - i + cycle.count) % cycle.count
    }

    /// 当前循环档;IINA 没在跑、没授权、菜单里找不到这两项为 nil。
    public static func readMode() -> Mode? {
        guard let menu = readMenu(), let file = menu.fileLoop, let playlist = menu.playlistLoop else { return nil }
        return mode(fileLoop: file, playlistLoop: playlist)
    }

    /// 面板上那颗循环键用的:音乐模式窗口开着(写得进)才给当前档,不然 nil、不显示。
    public static func readSettableMode() -> Mode? {
        guard let pid = PlayerProcess.pid(bundleID: bundleID), musicWindow(pid: pid) != nil else { return nil }
        return readMode()
    }

    /// 切到某一档:按一下循环键、等勾变了再按下一下,读回到目标档才算成。随机写不了,为 false。
    public static func setMode(_ target: Mode) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let start = readMode(), presses(from: start, to: target) != nil else { return false }
        if start == target { return true }
        guard let pid = PlayerProcess.pid(bundleID: bundleID), let window = musicWindow(pid: pid),
              let key = loopKey(in: window) else { return false }
        return pressUntil(target, from: start, polls: Int(confirmWait / confirmPollInterval), pollInterval: confirmPollInterval,
                          read: readMode, press: { _ = AXUIElementPerformAction(key, kAXPressAction as CFString) }) == target
    }

    /// 从 `start` 一下一下按到 `target`:每按一下最多读 `polls` 次,读到变了才按下一下,一直没变就停(不重按),最多按 `maxPresses` 下;
    /// 返回最后读到的档。读不出的那一拍当没变。selftest 用桩测。
    public static func pressUntil(_ target: Mode, from start: Mode, polls: Int, pollInterval: TimeInterval,
                                  read: () -> Mode?, press: () -> Void) -> Mode {
        var current = start
        var pressed = 0
        while current != target, pressed < maxPresses {
            press()
            pressed += 1
            let before = current
            for _ in 0..<max(polls, 0) where current == before {
                if pollInterval > 0 { Thread.sleep(forTimeInterval: pollInterval) }
                if let now = read() { current = now }
            }
            if current == before { break }
        }
        return current
    }

    // MARK: 菜单

    /// 菜单栏里读到的:两项循环的勾、「播放列表」子菜单的各项(没放过的写文件名,放过的写它读到的标题)和打勾那一项(当前这首)的序号。
    /// 找不到的为 nil。
    public struct MenuState: Equatable, Sendable {
        public var fileLoop: Bool?
        public var playlistLoop: Bool?
        public var playlist: [String]?
        public var playlistCurrent: Int?
    }

    /// 读一次菜单栏:找到两项循环的那个菜单就停,不往后翻。
    public static func readMenu(includePlaylist: Bool = false) -> MenuState? {
        guard let bar = MenuBarAX.menuBar(bundleID: bundleID) else { return nil }
        return readMenu(in: bar, includePlaylist: includePlaylist).notingMenu(bundleID, .mode, in: bar)
    }

    private static func readMenu(in bar: AXUIElement, includePlaylist: Bool) -> MenuState? {
        let fileTitles = IINALocalized.values(table: "MainMenu", key: "D1y-kv-85s.title", fallback: ["File Loop"])
        let playlistLoopTitles = IINALocalized.values(table: "MainMenu", key: "aSc-P6-fiZ.title", fallback: ["Playlist Loop"])
        let playlistTitles = IINALocalized.values(table: "MainMenu", key: "aXa-aM-Jaq.title", fallback: ["Playlist"])
        var state = MenuState()
        for top in MenuBarAX.menuChildren(bar).prefix(20) {
            for item in MenuBarAX.menuChildren(top) {
                let title = MenuBarAX.string(item, kAXTitleAttribute) ?? ""
                if fileTitles.contains(title) {
                    state.fileLoop = marked(item)
                } else if playlistLoopTitles.contains(title) {
                    state.playlistLoop = marked(item)
                } else if includePlaylist, state.playlist == nil, playlistTitles.contains(title) {
                    let entries = MenuBarAX.menuChildren(item)
                    if !entries.isEmpty {
                        state.playlist = entries.map { MenuBarAX.string($0, kAXTitleAttribute) ?? "" }
                        state.playlistCurrent = entries.firstIndex(where: marked)
                    }
                }
            }
            if state.fileLoop != nil || state.playlistLoop != nil { break }
        }
        return state.fileLoop == nil && state.playlistLoop == nil && state.playlist == nil ? nil : state
    }

    private static func marked(_ item: AXUIElement) -> Bool {
        !(MenuBarAX.string(item, "AXMenuItemMarkChar") ?? "").isEmpty
    }

    // MARK: 继续播放

    /// 让 IINA 打开一个本机文件的地址(`iina://open?url=<文件地址>`):它在后台打开、不抢前台,有续播记录的从记下的位置接着放。
    /// 纯函数,selftest 覆盖。
    public static func openURL(path: String) -> URL? {
        var components = URLComponents()
        components.scheme = "iina"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "url", value: URL(fileURLWithPath: path).absoluteString)]
        return components.url
    }

    /// 它上次放的文件(偏好 `iinaLastPlayedFilePath`,关窗口时写下);没有、文件已经不在为 nil。
    public static func lastPlayedFile() -> String? {
        guard let raw = CFPreferencesCopyAppValue("iinaLastPlayedFilePath" as CFString, bundleID as CFString) as? String,
              !raw.isEmpty else { return nil }
        let path = (raw as NSString).expandingTildeInPath
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    /// 「继续播放」能给的那个文件:IINA 开着、上次放的文件还在。冷启动它会跳到前台,没开着不给。
    public static func resumableFile() -> String? {
        guard PlayerProcess.pid(bundleID: bundleID) != nil else { return nil }
        return lastPlayedFile()
    }

    /// 在后台让它重新打开上次放的文件。送出去了为 true。
    public static func resume() async -> Bool {
        guard let path = resumableFile(), let url = openURL(path: path) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        return (try? await NSWorkspace.shared.open(url, configuration: configuration)) != nil
    }

    // MARK: 窗口

    /// 音乐模式窗口:直接子元素里有提示是「关闭音乐模式」的键。
    static func musicWindow(pid: pid_t) -> AXUIElement? {
        let closeHelps = IINALocalized.values(table: "Localizable", key: "mini_player.close", fallback: ["Close music mode"])
        let app = MenuBarAX.timed(AXUIElementCreateApplication(pid), timeout: axTimeout)
        return MenuBarAX.children(app, attribute: kAXWindowsAttribute, timeout: axTimeout).first { window in
            MenuBarAX.children(window, timeout: axTimeout).contains {
                role($0) == kAXButtonRole && closeHelps.contains(attribute($0, kAXHelpAttribute) as? String ?? "")
            }
        }
    }

    /// 播放列表那一栏的循环键:窗口往下两层里提示是「重复」的键。
    static func loopKey(in window: AXUIElement) -> AXUIElement? {
        let loopHelps = IINALocalized.values(table: "Localizable", key: "mini_player.loop", fallback: ["Repeat"])
        for child in MenuBarAX.children(window, timeout: axTimeout) {
            for element in [child] + MenuBarAX.children(child, timeout: axTimeout)
            where role(element) == kAXButtonRole && loopHelps.contains(attribute(element, kAXHelpAttribute) as? String ?? "") {
                return element
            }
        }
        return nil
    }

    private static func role(_ element: AXUIElement) -> String? { attribute(element, kAXRoleAttribute) as? String }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let p = attribute(element, kAXPositionAttribute), let s = attribute(element, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}

/// IINA 界面文字的各语言写法:读它包里每个 `<语言>.lproj/<表>.strings` 里同一个键的值。xib 里的英文原文在 Base 里编进 nib、
/// 不在 .strings 里,由调用方给 `fallback`。读一次记住(按包路径、表、键)。
public enum IINALocalized {
    private static let cache = OSAllocatedUnfairLock<[String: Set<String>]>(initialState: [:])

    public static func values(table: String, key: String, fallback: [String]) -> Set<String> {
        guard let bundle = NSWorkspace.shared.urlForApplication(withBundleIdentifier: IINAControls.bundleID) else {
            return Set(fallback)
        }
        let cacheKey = bundle.path + "\u{1F}" + table + "\u{1F}" + key
        if let hit = cache.withLock({ $0[cacheKey] }) { return hit }
        let found = values(in: bundle.appendingPathComponent("Contents/Resources"), table: table, key: key)
        let out = found.union(fallback)
        cache.withLock { $0[cacheKey] = out }
        return out
    }

    /// `resources` 底下各 `.lproj/<table>.strings` 里 `key` 的值。读不出的文件跳过。selftest 用临时目录覆盖。
    public static func values(in resources: URL, table: String, key: String) -> Set<String> {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)) ?? []
        var out: Set<String> = []
        for dir in dirs where dir.pathExtension == "lproj" {
            let file = dir.appendingPathComponent(table + ".strings")
            if let dict = NSDictionary(contentsOf: file) as? [String: Any], let value = dict[key] as? String, !value.isEmpty {
                out.insert(value)
            }
        }
        return out
    }
}

/// IINA 的待播列表,给引擎预解析(`PlayerQueryServer` 的 `iina_queue`,引擎侧 `iinaqueue.go`)。列表只在它内存里,菜单栏「回放」里
/// 「播放列表」子菜单列着每一项(没放过的写文件名,放过的写它读到的标题,当前这首打勾);IINA 打开一个文件时把同一个文件夹里的
/// 都加进来,所以当前这首用它开着的文件,之后的按那个文件夹拼回完整路径,拼不出、拼出来不在的跳过(写成标题的、别处加进来的、网络地址)。每个文件的歌名歌手按认当前这首那一套换,循环档读菜单的勾
/// (`IINAControls`)。交出去的形状同 Pine 那份(`PinePlaylist.QueueReply`)。见 02 章决策 316。
public enum IINAPlaylist {
    /// 当前这首之后交几首。引擎一次最多要 5 首,多给的是给没标签、拆不出歌手被跳过的那些留余量。
    public static let ahead = 12

    /// 当前这首(菜单里打勾那一项,用它开着的文件)和它之后的各项:各项按 `directory` 拼成完整路径,拼不出的跳过(放过的条目
    /// 菜单里写成标题、带斜杠的、空的、`exists` 说不在的),连当前这首最多 `ahead + 1` 首;`wrap` 时放到最后接回开头,不绕回当前这首。
    /// 只给这一段读标签:整份列表几百首逐个读要十几秒,引擎等不到。纯函数,selftest 覆盖。
    public static func window(entries: [String], current: Int, currentFile: String, directory: String, wrap: Bool,
                              exists: (String) -> Bool) -> [String] {
        guard entries.indices.contains(current) else { return [] }
        let after = Array(entries.indices[(current + 1)...]) + (wrap ? Array(entries.indices[..<current]) : [])
        var out = [currentFile]
        for index in after where out.count < ahead + 1 {
            let entry = entries[index]
            guard !entry.isEmpty, !entry.contains("/") else { continue }
            let path = (directory as NSString).appendingPathComponent(entry)
            if exists(path) { out.append(path) }
        }
        return out
    }

    /// 一个文件 → 曲目:标签里有歌名的用标签(乱码还原,存了几份一样的值收成一份);没有的照 IINA 把带扩展名的文件名报成歌名的样子拆
    /// (`PlayerOpenFile.fileNameIdentity`,跟真放到时写进播放状态的是同一份)。`tags` 为 nil = 读不出。纯函数,selftest 覆盖。
    public static func track(path: String, tags: LocalAudioFileTags?) -> PinePlaylist.Track {
        let fileName = URL(fileURLWithPath: path).lastPathComponent
        if let tags, let id = PlayerTitleSplit.identity(from: tags).map(IINAPlayerInfo.collapsingDuplicateValues) {
            return PinePlaylist.Track(title: id.title, artist: id.artist, album: id.album, duration: id.duration ?? 0, file: path)
        }
        let id = PlayerOpenFile.fileNameIdentity(reportedArtist: "", reportedTitle: fileName, fileName: fileName,
                                                 duration: tags?.duration)
        return PinePlaylist.Track(title: id?.title ?? PlayerTitleSplit.strippingAudioExtension(fileName), artist: id?.artist ?? "",
                                  album: "", duration: tags?.duration ?? 0, file: path)
    }

    /// 循环档 → 交给引擎的写法:列表循环 `all`、单曲循环 `one`、不循环 `off`;读不出为 nil。没有随机这一档(打乱的是列表本身)。
    /// 纯函数,selftest 覆盖。
    public static func repeating(_ mode: MusicPlaybackController.MusicPlaybackMode?) -> String? {
        switch mode {
        case .repeatAll?: return "all"
        case .repeatOne?: return "one"
        case .list?: return "off"
        case .shuffle?, nil: return nil
        }
    }

    /// 读菜单里的列表与循环档,交当前这首起的一段(`window`);它没在开着本机音频文件、菜单里没有列表或没有打勾的那一项时为 nil。
    /// 会读盘、阻塞跨进程查询,别在主线程调。
    public static func queueReply() -> PinePlaylist.QueueReply? {
        guard let pid = PlayerProcess.pid(bundleID: IINAControls.bundleID),
              let current = ProcessOpenFiles.paths(pid: pid).first(where: {
                  PlayerTitleSplit.audioExtensions.contains(URL(fileURLWithPath: $0).pathExtension.lowercased())
              }),
              let menu = IINAControls.readMenu(includePlaylist: true), let entries = menu.playlist,
              let index = menu.playlistCurrent else { return nil }
        let mode = menu.fileLoop.flatMap { file in menu.playlistLoop.map { IINAControls.mode(fileLoop: file, playlistLoop: $0) } }
        let slice = window(entries: entries, current: index, currentFile: current,
                           directory: (current as NSString).deletingLastPathComponent, wrap: mode == .repeatAll,
                           exists: { FileManager.default.fileExists(atPath: $0) })
        let tracks = slice.map { track(path: $0, tags: LocalAudioFileTags.read(path: $0)) }
        return PinePlaylist.QueueReply(tracks: tracks, repeating: repeating(mode))
    }
}
