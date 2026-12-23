import AppKit
import ApplicationServices
import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics
import os

/// 波点音乐播放条上的键:焦点被别的 App 占着时的上一首 / 播放暂停 / 下一首,播放模式,喜欢。它没有脚本接口,菜单栏只有 App 菜单;
/// 是 Flutter 应用,界面树要对它设 `AXEnhancedUserInterface` 才建。开了就一直开着,**别关回去**:它这一代 Flutter 在界面树关掉之后
/// 又收到一份排着队的界面更新会断言失败、整个退出(02 章决策 388)。
///
/// 键上没有文字,只能按结构认:播放条 = 直接子元素里有进度滑块、且正好有八颗能按的图片键的那一组,从左到右依次是
/// 喜欢、上一首、播放 / 暂停、下一首、播放模式、音量、歌词、列表(`Key`)。数目对不上就不按。
/// 播放模式的当前档读它的偏好 `flutter.song_mode`,切换当场写;按完等偏好变了才算到,到不了的档按回原来那档。喜欢的状态读它的库(`BodianFavorite`)。
/// 窗口被整扇盖住、隐藏时它停画:树建好之后照样按得到,头一次打开却建不出来,要等窗口露出来;
/// 所以读模式时(换歌就读)就先打开,不等到按键那一刻。别靠改窗口大小催它画:最小化时它会卡死。
/// 停画时那颗心还绑在最后一次画出来的那首上,按下去改的是那一首,所以按喜欢前先核播放条上写的歌名(`paints`)。
/// 不激活它、不发按键。见 02 章决策 388。
public enum BodianControls {
    public typealias Mode = MusicPlaybackController.MusicPlaybackMode
    public static let bundleID = PlaybackPlayer.bodian.bundleIdentifier
    public static let options: MusicPlaybackController.PlaybackModeOptions = .all
    static let modeKey = "flutter.song_mode"

    /// 播放条上的键,按从左到右的顺序。
    public enum Key: Int, CaseIterable, Sendable {
        case like, previous, playPause, next, mode, volume, lyrics, queue
    }

    /// 打开界面树之后等播放条建好最多多久。
    static let treeWait: TimeInterval = 1.5
    /// 每按一下模式键等偏好变化:最多等这么久、隔这么久看一次。
    static let confirmWait: TimeInterval = 1.0
    static let confirmPollInterval: TimeInterval = 0.05
    /// 按完喜欢等「我喜欢」库变过来最多多久,隔这么久看一次(看一次要起一个 sqlite3)。
    static let favoriteConfirmWait: TimeInterval = 2.0
    static let favoritePollInterval: TimeInterval = 0.1
    static let axTimeout: Float = 0.5

    /// 读写都只走一个:按的都是开关,不能叠在一起。
    private static let lock = NSLock()
    /// 「喜欢」一次写完(含等库写好)才轮到下一次。
    private static let favoriteLock = NSLock()

    /// 播放控制 → 播放条上的键。
    public static func key(for command: PlaybackMenuControl.Command) -> Key {
        switch command {
        case .previousTrack: return .previous
        case .playPause: return .playPause
        case .nextTrack: return .next
        }
    }

    /// `flutter.song_mode` 的值 → 档位;认不出为 nil。纯函数,selftest 覆盖。
    public static func mode(raw: Int) -> Mode? {
        switch raw {
        case 0: return .repeatAll
        case 1: return .repeatOne
        case 2: return .shuffle
        default: return nil
        }
    }

    /// 一组兄弟元素是不是播放条:有一条滑块、正好八颗能按的图片键。是就交回八颗键各在第几个。纯函数,selftest 覆盖。
    public static func keyIndexes(roles: [String], pressable: [Bool]) -> [Int]? {
        guard roles.count == pressable.count, roles.contains(kAXSliderRole) else { return nil }
        let keys = roles.indices.filter { roles[$0] == kAXImageRole && pressable[$0] }
        return keys.count == Key.allCases.count ? keys : nil
    }

    /// 播放条上写着的歌名是不是眼下这首。不是就说明它停画了,键还是旧那首的。纯函数,selftest 覆盖。
    public static func paints(_ title: String?, texts: [String]) -> Bool {
        guard let title, !BodianFavorite.key(title).isEmpty else { return false }
        return texts.contains { BodianFavorite.key($0) == BodianFavorite.key(title) }
    }

    /// 播放条里的文字。歌名放不下要滚动显示时,它不跟键同一层,在往里三层的组里。纯函数,selftest 覆盖。
    public static func texts<Node>(_ nodes: [Node], depth: Int = 4, role: (Node) -> String, children: (Node) -> [Node],
                                   text: (Node) -> String?) -> [String] {
        nodes.flatMap { node -> [String] in
            switch role(node) {
            case kAXStaticTextRole: return text(node).map { [$0] } ?? []
            case kAXGroupRole where depth > 0:
                return texts(children(node), depth: depth - 1, role: role, children: children, text: text)
            default: return []
            }
        }
    }

    /// 当前播放模式;没在跑、没授权(按不了键)为 nil。没切换过的偏好里没有这个键,是列表循环。
    /// 顺带把界面树打开(见类型头注)。会跨进程,别在主线程调。
    public static func readMode() -> Mode? {
        guard AccessibilityAccess.allows(bundleID), let ax = MenuBarAX.application(bundleID: bundleID) else { return nil }
        openTree(ax)
        return storedMode()
    }

    static func storedMode() -> Mode? {
        CFPreferencesAppSynchronize(bundleID as CFString)
        guard let value = CFPreferencesCopyAppValue(modeKey as CFString, bundleID as CFString) else { return .repeatAll }
        return (value as? NSNumber).flatMap { mode(raw: $0.intValue) }
    }

    /// 按播放条上的一项播放控制。只回报 AXPress 送没送出,不等播放状态变(那由下一拍轮询读回)。
    /// 会阻塞跨进程调用,别在主线程调;由 `PlaybackMenuControl.press` 转来,排在播放控制的命令队列里。
    public static func press(_ command: PlaybackMenuControl.Command) -> PlaybackMenuControl.Outcome {
        guard AXIsProcessTrusted() else { return .notTrusted }
        if AccessibilityAccess.refuses(bundleID: bundleID) { return .notTrusted }
        lock.lock()
        defer { lock.unlock() }
        return withBar { bar in
            guard let bar else { return .menuUnavailable }
            let result = AXUIElementPerformAction(bar.keys[key(for: command).rawValue], kAXPressAction as CFString)
            return result == .success ? .pressed : .pressFailed(code: result.rawValue)
        } ?? .playerNotRunning
    }

    // MARK: 主窗口开没开着

    /// 最近一次看到的窗口开没开着、什么时候看的。隐藏、最小化时播放条照样按得动,关掉窗口就没有了。焦点被占、单问它那份时在后台
    /// 每隔 `windowRecheck` 看一次(`refreshWindow`);播放控制判通路时只读这份(`windowOpen`),主线程上不碰辅助功能。
    private static let windowSeen = OSAllocatedUnfairLock<(open: Bool, at: Date)?>(initialState: nil)
    static let windowRecheck: TimeInterval = 1

    /// 离上次看过不到 `windowRecheck` 就不再看。纯函数,selftest 覆盖。
    public static func shouldRecheckWindow(lastCheckedAt: Date?, now: Date) -> Bool {
        guard let lastCheckedAt else { return true }
        return now.timeIntervalSince(lastCheckedAt) >= windowRecheck || now < lastCheckedAt
    }

    /// 后台调:到点就看一次还有没有窗口。没授权、它没应答时不记(看不出来)。
    public static func refreshWindow(now: Date = Date()) {
        guard AccessibilityAccess.allows(bundleID), shouldRecheckWindow(lastCheckedAt: windowSeen.withLock({ $0?.at }), now: now),
              let ax = MenuBarAX.application(bundleID: bundleID) else { return }
        AXUIElementSetMessagingTimeout(ax, axTimeout)
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return }
        windowSeen.withLock { $0 = (!windows.isEmpty, now) }
    }

    /// 有没有窗口;没看过为 nil(当开着,不把还没看过的画灰)。
    public static func windowOpen() -> Bool? { windowSeen.withLock { $0?.open } }

    // MARK: 播放模式

    /// 它没有「顺序播放」:要列表时切到列表循环。纯函数,selftest 覆盖。
    public static func reachable(_ target: Mode) -> Mode { target == .list ? .repeatAll : target }

    /// 切到某一档,返回到没到要的那一档。已经是这一档不按。会阻塞,别在主线程调。
    /// 要的那一档没有、落到 `reachable` 给的那档时交回 false:调用方靠它回读,界面才显示真实的档。
    public static func setMode(_ requested: Mode) -> Bool {
        let target = reachable(requested)
        guard AXIsProcessTrusted() else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard let start = storedMode() else { return false }
        if start == target { return target == requested }
        return withBar { bar in
            guard let bar else { return false }
            let polls = Int(confirmWait / confirmPollInterval)
            func step(to goal: Mode, from: Mode) -> Mode {
                KuwoModeControl.pressUntil(goal, from: from, polls: polls, pollInterval: confirmPollInterval, read: storedMode) {
                    _ = AXUIElementPerformAction(bar.keys[Key.mode.rawValue], kAXPressAction as CFString)
                }
            }
            let reached = step(to: target, from: start)
            if reached == target { return target == requested }
            if reached != start { _ = step(to: start, from: reached) }
            return false
        } ?? false
    }

    // MARK: 喜欢

    /// 设成喜欢 / 不喜欢,返回到没到:已经是就不按,按完等「我喜欢」库里有(没)这一首才算。`shown` 是点的时候屏上那一首:屏上晚零点几秒
    /// 才换过来,排队等上一次写完也要时间,在放的已经不是它就不写,所以要拿到 `favoriteLock` 之后再核。认准的是开始时那一首:等播放条的工夫
    /// 换了歌就不按,播放条上写的不是这首也不按(见类型头注)。没登录不按(按了会弹登录窗口)。`lock` 只在按键那一下持着,等库写好时不挡
    /// 播放控制和播放模式;连着两次写由 `favoriteLock` 排队。会阻塞,别在主线程调。
    public static func setFavorited(_ value: Bool, shown: PlaybackStateFile.Tags?) -> Bool {
        guard AXIsProcessTrusted(), BodianFavorite.signedIn() else { return false }
        favoriteLock.lock()
        defer { favoriteLock.unlock() }
        guard BodianFavorite.isStillPlaying(shown), let id = BodianFavorite.currentTrackID() else { return false }
        return MenuTitleFavorite.write(value, read: { BodianFavorite.isFavorited(id: id, in: BodianFavorite.databaseDirectory) }, press: {
            lock.lock()
            defer { lock.unlock() }
            return withBar { bar in
                guard let bar, BodianFavorite.currentTrackID() == id, paints(BodianFavorite.playingTitle, texts: bar.texts) else { return false }
                return AXUIElementPerformAction(bar.keys[Key.like.rawValue], kAXPressAction as CFString) == .success
            } ?? false
        }, polls: Int(favoriteConfirmWait / favoritePollInterval), interval: favoritePollInterval)
    }

    /// 播放条:八颗键(按 `Key` 的顺序)和里面的文字(歌名)。
    private struct Bar {
        let keys: [AXUIElement]
        let texts: [String]
    }

    /// 播放条在手时跑 `body`(没找到播放条交 nil)。没开界面树就打开(不关,见类型头注)、等播放条出来。
    /// 波点没在跑为 nil。调用方持 `lock`。
    private static func withBar<T>(_ body: (Bar?) -> T) -> T? {
        guard let ax = MenuBarAX.application(bundleID: bundleID) else { return nil }
        openTree(ax)
        var bar = Self.bar(ax)
        let deadline = Date().addingTimeInterval(treeWait)
        while bar == nil, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.03)
            bar = Self.bar(ax)
        }
        return body(bar)
    }

    /// 没开界面树就打开,不等它建好、不关回去。
    private static func openTree(_ ax: AXUIElement) {
        AXUIElementSetMessagingTimeout(ax, axTimeout)
        var current: AnyObject?
        if AXUIElementCopyAttributeValue(ax, "AXEnhancedUserInterface" as CFString, &current) == .success, (current as? Bool) == true { return }
        AXUIElementSetAttributeValue(ax, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    /// 各窗口里的播放条。
    private static func bar(_ ax: AXUIElement) -> Bar? {
        for window in MenuBarAX.children(ax, attribute: kAXWindowsAttribute, timeout: axTimeout) {
            if let hit = bar(under: window, depth: 0) { return hit }
        }
        return nil
    }

    private static func bar(under e: AXUIElement, depth: Int) -> Bar? {
        guard depth < 16 else { return nil }
        let children = MenuBarAX.children(e, timeout: axTimeout)
        let roles = children.map { MenuBarAX.string($0, kAXRoleAttribute) ?? "" }
        if roles.contains(kAXSliderRole), let hit = keyIndexes(roles: roles, pressable: children.map(pressable)) {
            let shown = texts(children, role: { MenuBarAX.string($0, kAXRoleAttribute) ?? "" }, children: { MenuBarAX.children($0, timeout: axTimeout) }, text: text)
            return Bar(keys: hit.map { children[$0] }, texts: shown)
        }
        for (child, role) in zip(children, roles) where role == kAXGroupRole {
            if let hit = bar(under: child, depth: depth + 1) { return hit }
        }
        return nil
    }

    private static func text(_ e: AXUIElement) -> String? {
        [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute].lazy.compactMap { MenuBarAX.string(e, $0) }.first { !$0.isEmpty }
    }

    private static func pressable(_ e: AXUIElement) -> Bool {
        var actions: CFArray?
        return AXUIElementCopyActionNames(e, &actions) == .success && (actions as? [String])?.contains(kAXPressAction) == true
    }
}
