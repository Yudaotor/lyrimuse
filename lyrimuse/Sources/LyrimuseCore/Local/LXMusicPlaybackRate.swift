import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 洛雪配置里的播放速度(`config_v2.json` 的 `setting["player.playbackRate"]`)和改它的时刻。洛雪播放中途改速度只改音频元素、
/// 不重报系统会话,只有这里读得到新速度。改完 `saveDelaySecs` 秒才整份写盘(先写临时文件再改名),改的时刻按文件修改时间往前推;
/// 别的设置(音量等)也会整份重写这个文件,速度没变时沿用上次记的时刻。文件修改时间没变不重读。见 02 章决策 130。
/// any-listen 同样(`anyListen`:`config.json` 的同一个键,中途改速度不重报系统会话,改完 0.5 秒存盘,见 02 章决策 327)。
public final class LXMusicPlaybackRate: @unchecked Sendable {
    public struct Setting: Equatable, Sendable {
        public let rate: Double
        public let changedAt: Date
        public init(rate: Double, changedAt: Date) {
            self.rate = rate
            self.changedAt = changedAt
        }
    }

    /// 洛雪渲染进程存速度那一步的防抖(`usePlaybackRate.ts` 的 `debounce(savePlaybackRate, 300)`)。
    public static let saveDelaySecs: TimeInterval = 0.3

    /// any-listen 存速度那一步的防抖(`playbackRate.ts` 的 `debounce(..., 500)`)。
    public static let anyListenSaveDelaySecs: TimeInterval = 0.5

    public static let shared = LXMusicPlaybackRate(
        configURL: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/lx-music-desktop/LxDatas/config_v2.json"))

    public static let anyListen = LXMusicPlaybackRate(configURL: AnyListenPlayerInfo.configURL, saveDelay: anyListenSaveDelaySecs)

    private let configURL: URL
    private let saveDelay: TimeInterval
    private let lock = NSLock()
    private var readModified: Date?
    private var setting: Setting?

    public init(configURL: URL, saveDelay: TimeInterval = LXMusicPlaybackRate.saveDelaySecs) {
        self.configURL = configURL
        self.saveDelay = saveDelay
    }

    /// 最近一次 `current()` 读到的,不读盘(主线程上的位置状态机用;读盘在读快照的后台线程上,见 `refresh(forBundleID:)`)。
    public func cached() -> Setting? {
        lock.lock()
        defer { lock.unlock() }
        return readModified == nil ? nil : setting
    }

    /// 在读快照的后台线程上每拍调:报的是洛雪 / any-listen 时按配置文件重读一次速度(修改时间没变不重读),主线程只取记下的
    /// (`cached()`)。见 02 章决策 333。
    public static func refresh(forBundleID bundleID: String?) {
        switch bundleID {
        case PlaybackPlayer.lxMusic.bundleIdentifier: _ = shared.current()
        case PlaybackPlayer.anyListen.bundleIdentifier: _ = anyListen.current()
        default: break
        }
    }

    /// 读盘(stat 配置文件,改过才整份读),别在主线程调。
    public func current() -> Setting? {
        guard let modified = (try? FileManager.default.attributesOfItem(atPath: configURL.path))?[.modificationDate] as? Date else {
            lock.lock()
            readModified = nil
            setting = nil
            lock.unlock()
            return nil
        }
        lock.lock()
        defer { lock.unlock() }
        if modified == readModified { return setting }
        readModified = modified
        guard let rate = Self.rate(in: FileIO.read(configURL)) else {
            setting = nil
            return nil
        }
        if setting?.rate != rate {
            setting = Setting(rate: rate, changedAt: modified.addingTimeInterval(-saveDelay))
        }
        return setting
    }

    /// 配置文件内容里的速度;没有这一项、不是正数时 nil。
    public static func rate(in data: Data?) -> Double? {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let setting = object["setting"] as? [String: Any],
              let rate = (setting["player.playbackRate"] as? NSNumber)?.doubleValue, rate > 0 else { return nil }
        return rate
    }
}
