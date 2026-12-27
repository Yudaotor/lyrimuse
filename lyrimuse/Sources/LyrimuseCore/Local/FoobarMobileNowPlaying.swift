import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// foobar2000 的 iPhone / iPad 版(iOS 应用跑在 Apple 芯片 Mac 上)。报给系统的会话字段、锚点跟 Mac 版一样,按 Mac 版认
/// (`PlayerBundleAliases`);它是另一个程序,Mac 版的菜单、窗口滑块、播放列表文件都跟它无关。跟 Mac 版不一样的几处:
/// - 出声前不用等输出设备转起来(`LocalPlaybackSource.waitsForOutputDeviceOnColdStart`),没有 DSP 变速(`FoobarStretch`);
/// - 恢复播放的锚点跟暂停那份进度逐毫秒相同、只换时刻,不能当成重发丢掉(`MediaControlClient.isStaleAnchorRepublish`);
/// - 放的文件在它自己的容器里,读内容会以 Lyrimuse 的名义弹「想访问其他 App 的数据」,所以只用进程开着的文件名,不读文件、
///   不把路径交给引擎(`PlayerOpenFile`)。没写标签的文件它报的歌名是不带扩展名的文件名,按那个文件名拆歌手和歌名。
///
/// 见 02 章决策 437。
public enum FoobarMobileNowPlaying {
    public static let bundleID = "com.foobar2000.mobile"

    /// `player` 是 foobar2000,眼下的会话由这个版本报。
    public static func isReporting(_ player: String?) -> Bool {
        player == PlaybackPlayer.foobar2000.bundleIdentifier && player.map(PlayerProcess.sessionIsOtherClient(bundleID:)) == true
    }

    /// 判锚点是不是重发时按谁算:原始读数带的是报会话的那个 bundle id,iPad 版换成 Mac 版的,不然 foobar2000 的几条判据
    /// (开播锚点随封面重报、恢复同值)都对不上;别的原样。纯函数,selftest 覆盖。
    public static func anchorPlayer(_ reported: String?) -> String? {
        reported == bundleID ? PlaybackPlayer.foobar2000.bundleIdentifier : reported
    }

    /// 没报歌手、歌名正好是开着的某个音频文件去掉扩展名的名字时,按文件名拆出的歌手和歌名;报了歌手、对不上的为 nil。纯函数,selftest 覆盖。
    public static func identity(artist: String?, title: String, openFileNames: [String]) -> PlayerTitleSplit.FileIdentity? {
        guard (artist ?? "").trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return openFileNames.lazy.compactMap {
            PlayerOpenFile.fileNameIdentity(reportedArtist: "", reportedTitle: title, fileName: $0, duration: nil, acceptsBaseName: true)
        }.first
    }

    /// 认出过的,按报的歌名记:暂停后它把文件关了,不记住的话歌手歌名会变回没拆的样子。
    private static let known = OSAllocatedUnfairLock<[String: PlayerTitleSplit.FileIdentity]>(initialState: [:])

    /// 记着的那份,不问进程。
    static func knownIdentity(artist: String?, title: String) -> PlayerTitleSplit.FileIdentity? {
        guard (artist ?? "").trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return known.withLock { $0[title] }
    }

    /// 这一拍的身份。没认出过、又在放时问一次进程开着哪些文件;不读文件内容。
    static func identity(artist: String?, title: String, playing: Bool?, openFileNames: () -> [String]) -> PlayerTitleSplit.FileIdentity? {
        if let hit = knownIdentity(artist: artist, title: title) { return hit }
        guard playing == true, (artist ?? "").trimmingCharacters(in: .whitespaces).isEmpty,
              let found = identity(artist: artist, title: title, openFileNames: openFileNames()) else { return nil }
        known.withLock { entries in
            if entries.count > 64 { entries.removeAll() }
            entries[title] = found
        }
        return found
    }
}
