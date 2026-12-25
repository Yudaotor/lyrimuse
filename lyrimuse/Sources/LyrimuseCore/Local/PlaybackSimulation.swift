import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 本机验证用的模拟播放(`lyrimuse://debug/simulate`,见 14 章决策 98)。开着时 `LocalPlaybackSource` 不读播放器,
/// 每拍按这一份造快照,走跟真实播放同一条 apply 路径,界面拿到的就是一首「正在播放」的歌。
///
/// 对外的出口一律不动:不写给引擎的播放状态(引擎据此打卡 Last.fm / ListenBrainz、推送),Discord 状态、换歌通知、
/// 「上次在听」落盘、各播放器的校准表都不跟着变,播放控制不发给真实播放器(播放 / 暂停、跳转改的是这一份)。
/// 歌词只从本机缓存读,引擎不会去搜,所以要模拟缓存里已经有歌词的歌,或者自带一份(`lyrics`)。
///
/// 只在内存里,App 重启就没了。
public struct PlaybackSimulation: Equatable, Sendable {
    /// 快照里的播放器 bundle id。不是任何真实播放器,按播放器分的规则(广告、校准、跳转方式)都不认它。
    public static let bundleIdentifier = "me.yudaotor.lyrimuse.simulated"
    /// 收尾之后这么久里换回真实曲目,不算用户换了歌(换歌通知不发)。
    public static let endGrace: TimeInterval = 10

    public var title: String
    public var artist: String
    public var album: String
    /// 秒,快照报的时长(目录登记的那一份);nil = 不知道时长,位置一直往前走。
    public var duration: Double?
    /// 秒,在放那一版的时长;nil = 跟 `duration` 一样。位置走到它为止,快照里的时长仍报 `duration`(真实播放器放空间音频版那样)。
    public var playingDuration: Double?
    /// `anchoredAt` 那一刻的位置(秒)。
    public var position: Double
    public var playing: Bool
    public var anchoredAt: Date
    /// 这一首是广告:快照带 `isAd`,走播放器自己报广告的那一路判定。
    public var ad: Bool
    /// 什么都没在放:每拍交空快照,走播放器撤掉正在播放的那一路(停播页)。
    public var idle: Bool
    /// 这一首的封面(图片原始字节);nil = 没有封面。取封面时直接交这一份,不读播放器。
    public var artwork: Data?
    /// 播放器音量 0…100:有值时歌词窗口的音量胶囊照能调音量的播放器那样出现,拖它改的是这一份;nil = 不能调音量。
    public var volume: Int?
    /// 倍速,位置按它走,快照照报。
    public var rate: Double
    /// 这一首的歌词正文(LRC 行和 YRC 逐字行可以混在一起);nil = 从本机缓存找。
    public var lyrics: String?

    public init(title: String, artist: String, album: String, duration: Double?, position: Double, playing: Bool,
                ad: Bool = false, idle: Bool = false, artwork: Data? = nil, volume: Int? = nil, playingDuration: Double? = nil,
                rate: Double = 1, lyrics: String? = nil, anchoredAt: Date = Date()) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.playingDuration = playingDuration
        self.position = max(0, position)
        self.playing = playing
        self.ad = ad
        self.idle = idle
        self.artwork = artwork
        self.volume = volume.map { min(100, max(0, $0)) }
        self.rate = rate
        self.lyrics = lyrics
        self.anchoredAt = anchoredAt
    }

    /// 「什么都没在放」那一份。
    public static func nothingPlaying(anchoredAt: Date = Date()) -> PlaybackSimulation {
        PlaybackSimulation(title: "", artist: "", album: "", duration: nil, position: 0, playing: false, idle: true,
                           anchoredAt: anchoredAt)
    }

    /// 位置能走到的头:在放那一版的时长,没有就是 `duration`。
    public var end: Double? { playingDuration ?? duration }

    /// 此刻的位置(秒),放到头停在 `end` 上。
    public func elapsed(at now: Date) -> Double {
        let raw = playing ? position + now.timeIntervalSince(anchoredAt) * rate : position
        return min(max(0, raw), end ?? .infinity)
    }

    /// 放到头就算停了,跟播放器放完一首停住一样。
    public func isPlaying(at now: Date) -> Bool {
        guard playing else { return false }
        guard let end else { return true }
        return position + now.timeIntervalSince(anchoredAt) * rate < end
    }

    /// 自带的那份歌词,没带是 nil。行首是 `[起点毫秒,时长毫秒]` 的算逐字行,其余算 LRC。
    public var ownLyrics: EnrichCacheLyrics? {
        guard let lyrics else { return nil }
        let lines = lyrics.split(whereSeparator: \.isNewline)
        let isWordLine = { (line: Substring) in line.range(of: #"^\[\d+,\d+\]"#, options: .regularExpression) != nil }
        return EnrichCacheLyrics(
            lyrics: lines.filter { !isWordLine($0) }.joined(separator: "\n"), lyricsTr: "", lyricsRoma: "",
            lyricsYRC: lines.filter(isWordLine).joined(separator: "\n"), lyricsBG: "",
            songwriters: [], playerVersions: [:], kanaDonor: "",
            instrumental: false, resolved: true, isCantonese: false, isHokkien: false,
            plainLyrics: "", searchIncomplete: false, storedLyrics: "", lyricsSource: "",
            lyricsOrigin: "", plainLyricsSource: "")
    }

    /// `idle` 时是 nil(同播放器撤掉了正在播放)。
    public func snapshot(at now: Date) -> MediaControlSnapshot? {
        guard !idle else { return nil }
        var snapshot = MediaControlSnapshot.forReplay(
            title: title, artist: artist, album: album, duration: duration, elapsedTime: elapsed(at: now),
            playing: isPlaying(at: now), playbackRate: rate, bundleIdentifier: Self.bundleIdentifier,
            anchorElapsedTime: nil, capturedAt: now)
        if ad { snapshot.isAd = true }
        return snapshot
    }

    /// 从此刻的位置重新起算(暂停 / 继续、跳转都先落到这里,位置不跳)。
    func reanchored(at now: Date) -> PlaybackSimulation {
        var copy = self
        copy.position = elapsed(at: now)
        copy.anchoredAt = now
        return copy
    }

    // MARK: 全局状态

    private struct State: Sendable {
        var current: PlaybackSimulation?
        var endedAt: Date?
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    public static var current: PlaybackSimulation? { state.withLock { $0.current } }
    public static var isActive: Bool { current != nil }

    public static func begin(_ simulation: PlaybackSimulation) {
        state.withLock { $0 = State(current: simulation, endedAt: nil) }
    }

    public static func end(now: Date = Date()) {
        state.withLock { s in
            guard s.current != nil else { return }
            s = State(current: nil, endedAt: now)
        }
    }

    /// 屏上这首是已经收掉的模拟留下的(`shownBundleID` 是模拟的 bundle id、模拟已不在)。读回真实播放器拿到空快照时,
    /// 这种曲目不按真实播放器的宽限留着(焦点被占那一档要留 300 秒),当拍清掉。见 14 章决策 191。
    public static func isLeftover(shownBundleID: String?) -> Bool {
        shownBundleID == bundleIdentifier && !isActive
    }

    /// 模拟期间的播放 / 暂停。没在模拟返回 false。
    @discardableResult
    public static func togglePlaying(now: Date = Date()) -> Bool {
        state.withLock { s in
            guard let current = s.current else { return false }
            var next = current.reanchored(at: now)
            next.playing = !current.isPlaying(at: now)
            if next.playing, let end = next.end, next.position >= end { next.position = 0 }
            s.current = next
            return true
        }
    }

    /// 模拟期间的跳转。没在模拟返回 false。
    @discardableResult
    public static func seek(toSeconds seconds: Double, now: Date = Date()) -> Bool {
        state.withLock { s in
            guard let current = s.current else { return false }
            var next = current.reanchored(at: now)
            next.position = min(max(0, seconds), current.end ?? .infinity)
            s.current = next
            return true
        }
    }

    /// 模拟期间调音量(只在这一份带音量时收)。没在模拟或这一份不能调音量返回 false。
    @discardableResult
    public static func setVolume(_ value: Int) -> Bool {
        state.withLock { s in
            guard s.current?.volume != nil else { return false }
            s.current?.volume = min(100, max(0, value))
            return true
        }
    }

    /// 换歌引起的对外动作(换歌通知)此刻该不该做:模拟中不做,收尾后 `endGrace` 秒内换回真实曲目也不做。
    public static func suppressesTrackChange(now: Date = Date()) -> Bool {
        state.withLock { s in
            if s.current != nil { return true }
            guard let endedAt = s.endedAt else { return false }
            return now.timeIntervalSince(endedAt) < endGrace
        }
    }
}
