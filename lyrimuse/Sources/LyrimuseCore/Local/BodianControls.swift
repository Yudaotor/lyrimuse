import AppKit
import ApplicationServices
import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 波点音乐播放条上的键:焦点被别的 App 占着时的上一首 / 播放暂停 / 下一首,以及播放模式。它没有脚本接口,菜单栏只有 App 菜单;
/// 是 Flutter 应用,界面树要对它设 `AXEnhancedUserInterface` 才建。原来没开的读写时临时打开、用完关回去,开着的不动。
///
/// 键上没有文字,只能按结构认:播放条 = 直接子元素里有进度滑块、且正好有八颗能按的图片键的那一组,从左到右依次是
/// 喜欢、上一首、播放 / 暂停、下一首、播放模式、音量、歌词、列表(`Key`)。数目对不上就不按。
/// 播放模式的当前档读它的偏好 `flutter.song_mode`,切换当场写;按完等偏好变了才算到,到不了的档按回原来那档。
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
    static let axTimeout: Float = 0.5

    /// 读写都只走一个:临时打开、关回去那一段不能叠在一起,按的是开关。
    private static let lock = NSLock()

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

    /// 当前播放模式;没在跑、没授权(按不了键)为 nil。没切换过的偏好里没有这个键,是列表循环。
    public static func readMode() -> Mode? {
        guard AccessibilityAccess.allows(bundleID), PlayerProcess.pid(bundleID: bundleID) != nil else { return nil }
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
        return withBar { keys in
            guard let keys else { return .menuUnavailable }
            let result = AXUIElementPerformAction(keys[key(for: command).rawValue], kAXPressAction as CFString)
            return result == .success ? .pressed : .pressFailed(code: result.rawValue)
        } ?? .playerNotRunning
    }

    /// 它没有「顺序播放」:要列表时切到列表循环。纯函数,selftest 覆盖。
    public static func reachable(_ target: Mode) -> Mode { target == .list ? .repeatAll : target }

    /// 切到某一档,返回到没到。已经是这一档不按。会阻塞,别在主线程调。
    public static func setMode(_ requested: Mode) -> Bool {
        let target = reachable(requested)
        guard AXIsProcessTrusted() else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard let start = storedMode() else { return false }
        if start == target { return true }
        return withBar { keys in
            guard let keys else { return false }
            let polls = Int(confirmWait / confirmPollInterval)
            func step(to goal: Mode, from: Mode) -> Mode {
                KuwoModeControl.pressUntil(goal, from: from, polls: polls, pollInterval: confirmPollInterval, read: storedMode) {
                    _ = AXUIElementPerformAction(keys[Key.mode.rawValue], kAXPressAction as CFString)
                }
            }
            let reached = step(to: target, from: start)
            if reached == target { return true }
            if reached != start { _ = step(to: start, from: reached) }
            return false
        } ?? false
    }

    /// 播放条的八颗键在手时跑 `body`(没找到播放条交 nil)。原来没开界面树就临时打开、等播放条出来、跑完关回去。
    /// 波点没在跑为 nil。调用方持 `lock`。
    private static func withBar<T>(_ body: ([AXUIElement]?) -> T) -> T? {
        guard let ax = MenuBarAX.application(bundleID: bundleID) else { return nil }
        var current: AnyObject?
        let wasOn = AXUIElementCopyAttributeValue(ax, "AXEnhancedUserInterface" as CFString, &current) == .success
            && (current as? Bool) == true
        if !wasOn { AXUIElementSetAttributeValue(ax, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
        defer {
            if !wasOn { AXUIElementSetAttributeValue(ax, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        }
        var keys = barKeys(ax)
        let deadline = Date().addingTimeInterval(treeWait)
        while keys == nil, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.03)
            keys = barKeys(ax)
        }
        return body(keys)
    }

    /// 各窗口里播放条的八颗键(按 `Key` 的顺序)。
    private static func barKeys(_ ax: AXUIElement) -> [AXUIElement]? {
        for window in MenuBarAX.children(ax, attribute: kAXWindowsAttribute, timeout: axTimeout) {
            if let keys = barKeys(under: window, depth: 0) { return keys }
        }
        return nil
    }

    private static func barKeys(under e: AXUIElement, depth: Int) -> [AXUIElement]? {
        guard depth < 16 else { return nil }
        let children = MenuBarAX.children(e, timeout: axTimeout)
        let roles = children.map { MenuBarAX.string($0, kAXRoleAttribute) ?? "" }
        if roles.contains(kAXSliderRole), let hit = keyIndexes(roles: roles, pressable: children.map(pressable)) {
            return hit.map { children[$0] }
        }
        for (child, role) in zip(children, roles) where role == kAXGroupRole {
            if let hit = barKeys(under: child, depth: depth + 1) { return hit }
        }
        return nil
    }

    private static func pressable(_ e: AXUIElement) -> Bool {
        var actions: CFArray?
        return AXUIElementCopyActionNames(e, &actions) == .success && (actions as? [String])?.contains(kAXPressAction) == true
    }
}
