import Foundation
import OSLog
import LyrimuseCoreBase
import LyrimuseCoreLyrics

// 常驻订阅 media-control 的 Now Playing 变化事件,让"歌换了/暂停了"这类状态不必等下一次
// 2 秒轮询才被发现。
//
// 跟 LocalPlaybackSource 的分布式通知订阅完全同一个设计取舍(见那边
// startObservingPlayerInfoNotification 上那段长注释,这里不重复论证):事件**只当作
// "提前触发一次 poll()"的信号**,一个字段的**数值**都不从 payload 里取来直接喂状态。这个类
// 因此只暴露一个"有动静了"的回调,payload 不往外传。
//
// 唯一的例外(刻意划得很窄):payload 会被解析,但只为回答"**哪个**锚点、**什么
// 时候**到的"—— 把 artist/title/elapsedTime/timestamp 拼成锚点身份(MediaControlClient.
// anchorKey,跟轮询路径同一个构造),连同这一行**到达的时刻**记进 MediaControlClient 的锚点
// 目击表。之后轮询路径查表拿到"这个锚点几十毫秒前刚打好",据此把整秒时间戳抹掉的小数补回来。
// 位置数值本身仍然全部来自轮询那份快照,状态机没有第二条喂数路径。为什么值得开这个口子:
// media-control 的 timestamp 恒无小数,Spotify 暂停后恢复播放又会让 elapsedTimeNow 不再外推,
// 只剩"elapsedTime + (now − 整秒 ts)"这条路,抹掉的小数(实测 .914/.724/.560)就是那首歌余下
// 部分整段偏快的量;stream 事件在锚点打好后 17~26ms 就到,是这台机器上唯一能把那个小数量出来
// 的东西(通知里 Spotify 自带的位置更直接,但那就真是"从 payload 取数值喂状态"了)。
//
// 为什么值得常驻一个子进程:实测(稳定播放 20 秒)stream 只在**状态变化**时
// 输出,稳定播放期间一行都不推 —— 也就是说它平时不消耗 CPU,却把 QQ 音乐/网易云的换歌
// 感知从最坏 2 秒降到亚秒。 它**没有**省掉轮询那边的 fork:事件只用来"提前触发一次
// poll()",轮询 Timer 每一拍照样 fork(这行注释原来声称"稳定播放期 fork 开销也省掉了",
// 性能审计核实与实现不符,已订正)——轮询的降频靠的是 LocalPlaybackSource
// 的按播放态分档(见 PollInterval),事件唤醒是分档敢降下去的安全网。
//
// 为什么不去掉 2 秒轮询:这个子进程可能因为任何原因死掉(私有框架被系统更新改动、被
// 用户 kill、沙盒策略变化)。留着轮询,最坏情况只是退化回改动前的行为,而不是歌词彻底
// 停住 —— 跟通知订阅那边"Timer 继续独立运行作兜底"是同一条原则。
/// `MediaControlStreamWatcher.digest` 的结果:更新后的合并状态,以及这一行若是一次锚点目击时
/// 的身份 / 是否 tight / 到达时锚点整秒时间戳的年龄(秒,解析不出时间戳为 nil)。
public struct MediaControlAnchorDigest {
    public let merged: [String: Any]
    public let anchorKey: String?
    public let tight: Bool
    public let anchorAge: Double?
    /// 这一行带着 `playing:false` —— 播放器在这一刻进入暂停(暂停分支要用这个时刻,见
    /// `MediaControlClient.pausedPositionSeconds(elapsedTime:anchorTimestamp:lastPlaying:pauseObservedAt:now:)`)。
    public let pausedAtArrival: Bool
    /// 这一行报了 `playing: true`。**只用来给"恢复发生在何时"定上界**,不参与冻结判定
    /// (冻结只认暂停,见 `LocalPlaybackSource.handlePlayerInfoChanged`)。
    public let resumedAtArrival: Bool
    /// 这一行把曲目换成了哪一首(`MediaControlSnapshot.trackKey` 那一套)。nil = 这一行没换曲目。
    /// 电台那块曲内表要靠它起表,见 `RadioTrackClock` 头注「起表时刻」一节。
    public let trackChangeKey: String?
    /// 换曲目发生在哪一刻。锚点是**刚打好的**(tight)就用锚点时刻(带亚秒估计),否则只能用这一行的
    /// 到达时刻 —— 陈旧锚点的时刻可能是几分钟前的,当成换歌时刻会把位置推走一大截。
    public let trackChangeAt: Date?

    public init(merged: [String: Any], anchorKey: String?, tight: Bool, anchorAge: Double?,
                pausedAtArrival: Bool = false, resumedAtArrival: Bool = false,
                trackChangeKey: String? = nil, trackChangeAt: Date? = nil) {
        self.merged = merged
        self.anchorKey = anchorKey
        self.tight = tight
        self.anchorAge = anchorAge
        self.pausedAtArrival = pausedAtArrival
        self.resumedAtArrival = resumedAtArrival
        self.trackChangeKey = trackChangeKey
        self.trackChangeAt = trackChangeAt
    }
}

@MainActor
public final class MediaControlStreamWatcher {
    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "mc-stream")

    /// 退避重启的上下限。首次失败等 1 秒,之后翻倍,封顶 30 秒 —— 私有框架整个失效时
    /// 不该每秒重启一个必然失败的子进程刷屏。
    private static let minRestartDelay: TimeInterval = 1
    private static let maxRestartDelay: TimeInterval = 30
    /// 进程活过这么久才算稳定、可以把退避复位(见 consume)。
    private static let stableRunSeconds: TimeInterval = 10
    /// 当前这个子进程什么时候起的。
    private var launchedAt: Date?

    /// 参数 = 这一批行里**有没有可能换了播放状态**(暂停/恢复/换歌)。纯粹的锚点刷新传
    /// false —— 下游据此决定要不要冻住外推,见 `LocalPlaybackSource.handlePlayerInfoChanged`。
    private let onEvent: (Bool, Bool) -> Void
    private var process: Process?
    private var restartWork: DispatchWorkItem?
    private var restartDelay: TimeInterval = MediaControlStreamWatcher.minRestartDelay
    private var stopped = true
    /// 按行切分用的残留缓冲:管道给的是任意大小的数据块,一行 JSON 完全可能跨两次回调。
    private var buffer = Data()

    public init(onEvent: @escaping (Bool, Bool) -> Void) {
        self.onEvent = onEvent
    }

    private var terminateObserver: NSObjectProtocol?

    public func start() {
        guard stopped else { return }
        stopped = false
        restartDelay = Self.minRestartDelay
        Self.reapOrphanedStreamsOnce()
        // 正常退出(⌘Q、更新重启)时把子进程一起带走。LyrimuseCore 不引 AppKit,按通知名字取。
        if terminateObserver == nil {
            terminateObserver = NotificationCenter.default.addObserver(
                forName: Notification.Name("NSApplicationWillTerminateNotification"), object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
        }
        launch()
    }

    // ---- 上一个实例留下的 stream 子进程 ----
    //
    // App 被直接 kill(build.sh 重装、崩溃)时退出回调不会跑,media-control 的 stream 子进程就被
    // launchd 收养、一直活着:它只在 Now Playing 变化时才往管道写,父进程没了也不会马上因为写管道失败
    // 而退出(实测一个活了 3 天多)。每重启一次多一个。所以每次启动先扫一遍,把父进程已经是 launchd、
    // 路径是**这个 App 包里**那份 adapter 的 stream 进程结束掉 —— 别的 App 包(别处装的副本)
    // 的不碰。

    private static var reapedOrphans = false

    private static func reapOrphanedStreamsOnce() {
        guard !reapedOrphans, let resourcePath = Bundle.main.resourcePath else { return }
        reapedOrphans = true
        let bundleMarker = resourcePath + "/media-control/"
        let ownPID = ProcessInfo.processInfo.processIdentifier
        Task.detached(priority: .utility) {
            guard let result = ProcessRunner.run("/bin/ps", ["-Ao", "pid=,ppid=,command="], timeout: 3),
                  result.succeeded else { return }
            let pids = orphanedStreamPIDs(psOutput: result.stdoutText, bundleMarker: bundleMarker)
                .filter { $0 != ownPID }
            for pid in pids { kill(pid, SIGTERM) }
            if !pids.isEmpty {
                logger.notice("reaped \(pids.count) orphaned media-control stream process(es)")
            }
        }
    }

    /// `ps -Ao pid=,ppid=,command=` 的输出里挑出孤儿 stream 进程:父进程是 1、命令行里有这个 App 包的
    /// media-control 目录和 `mediaremote-adapter.pl`、参数里有 `stream`。纯函数,selftest 直接覆盖。
    public nonisolated static func orphanedStreamPIDs(psOutput: String, bundleMarker: String) -> [Int32] {
        psOutput.split(whereSeparator: \.isNewline).compactMap { line -> Int32? in
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = Int32(fields[0]), fields[1] == "1" else { return nil }
            let command = fields[2]
            guard command.contains(bundleMarker), command.contains("mediaremote-adapter.pl"),
                  command.split(separator: " ").contains("stream") else { return nil }
            return pid
        }
    }

    public func stop() {
        stopped = true
        restartWork?.cancel()
        restartWork = nil
        teardownProcess()
        if let terminateObserver {
            NotificationCenter.default.removeObserver(terminateObserver)
            self.terminateObserver = nil
        }
    }

    private func teardownProcess() {
        guard let process else { return }
        self.process = nil
        // 先摘掉两个回调再终止:否则终止本身会触发 readabilityHandler(EOF)和
        // terminationHandler,而那两个闭包会把已经被我们主动停掉的进程当成"意外退出"
        // 重新拉起来,stop() 就变成了"重启"。
        (process.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        if process.isRunning { process.terminate() }
        buffer.removeAll()
    }

    private func launch() {
        guard !stopped, process == nil else { return }
        guard let binary = MediaControlClient.binaryPath() else {
            // 没走 build.sh 打包时(直接 swift build 跑)拿不到二进制。这不是错误,
            // 轮询兜底照常工作,只是没有事件加速。
            Self.logger.notice("media-control binary unavailable; staying on the 2s poll only")
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        // --no-artwork:封面数据在这条路上纯属浪费 —— 事件只当触发信号,payload 一概不读,
        // 而封面是几百 KB 的 base64,每次状态变化都白白经过管道。
        // --micros:锚点身份(anchorKey)里的时间戳要跟轮询路径同一种格式,两边必须同时带,
        // 否则 tight 目击永远查不中。换算见 digest 开头。
        proc.arguments = ["stream", "--no-artwork", "--micros"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        let fd = pipe.fileHandleForReading.fileDescriptor
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = PipeRead.chunk(fd: fd)
            // 到达时刻在这条读管道的线程上立刻取:hop 到主线程可能被 20Hz 渲染挡住几十毫秒,
            // 而锚点目击要的就是这几十毫秒的精度(见 MediaControlClient.streamAnchorLatency)。
            let arrivedAt = Date()
            // EOF:摘掉自己再交给 terminationHandler。留着的话 FileHandle 会拿空数据一直回调,空转一条线程。
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            Task { @MainActor [weak self] in self?.consume(chunk, arrivedAt: arrivedAt) }
        }
        proc.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleTermination() }
        }

        do {
            try proc.run()
            process = proc
            launchedAt = Date()
            Self.logger.notice("media-control stream started (pid \(proc.processIdentifier))")
        } catch {
            Self.logger.error("failed to start media-control stream: \(error.localizedDescription)")
            scheduleRestart()
        }
    }

    /// 最近一行带 playing 的状态(nil = 还没见过)。判"锚点是不是在暂停中发布的"要用。
    private var lastPlaying: Bool?
    /// 上一次换歌、暂停、恢复之后见过几个锚点,决定 `anchor sighting` 那行记什么级别(`logsAnchorSightingAsNotice`)。
    private var anchorSightingsSinceEvent = 0

    /// stream 输出里"当前 Now Playing"的合并状态:`diff:false` 的行整份替换,`diff:true` 的行
    /// 只带变化的字段。只留拼锚点身份要用的四个键(artist/title/elapsedTime/timestamp),外加判暂停
    /// 信号要用的 bundleIdentifier(见 `digest` 里的 `playingFromRate`)、认「这份锚点带着下一首时长」
    /// 要用的 duration(见 `lastAnchorTitle`)、还原 iPad 版网易云歌名要比的 album(见 `NetEaseIPadNowPlaying`),
    /// 酷狗两个版本另存速率和在放(见 `KugouIPadNowPlaying`),别的字段一概不存 —— 见文件头那段"唯一的例外"。
    private var mergedPayload: [String: Any] = [:]
    /// 上一份锚点的标题与时长:下一份锚点标题没变、时长变了,就是下一首的第一份
    /// (见 `MediaControlClient.nextTrackDurationUnderOldTitle`)。
    private var lastAnchorTitle: String?
    private var lastAnchorDuration: Double?

    private func consume(_ chunk: Data, arrivedAt: Date) {
        // 进程退了(`handleTermination` 已经清掉缓冲)之后才轮到的那块不要:半行会拼到重启后第一行前面,那一行(整份状态)解不开。
        guard !stopped, process != nil else { return }
        buffer.append(chunk)
        // 一次回调可能带回多行,也可能只带回半行。只对**完整的**行(以 \n 结尾)做处理,
        // 剩下的半行留在 buffer 里等下一块数据。
        var fired = false
        // 这一批里有没有**暂停**信号。冻结外推只为一件事:暂停那一刻播放器报的状态可能还是
        // 旧的"在播"(见 `LocalPlaybackSource.handlePlayerInfoChanged`)。换歌不需要它 ——
        // 换歌本来就会重建锚点;而 `changedTrackKey` 是拿原始署名算的,把当前歌词行塞进
        // 署名字段的播放器每唱一句都会让它变,按状态变化处理就是每句开头顿一下。
        var stateSignal = false
        var resumeSignal = false
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !line.isEmpty else { continue }
            fired = true
            let previous = mergedPayload
            let digest = Self.digest(line: Data(line), merged: mergedPayload, arrivedAt: arrivedAt)
            mergedPayload = digest.merged
            // 系统会话换了家或没了:网页宿主、换歌撤会话的原生播放器撤会话后轮询读到之前,播放控制靠它拦
            // (见 `MediaControlClient.webHostDropUnseen`、`nativeDropUnseen`)。
            let owner = digest.merged["bundleIdentifier"] as? String
            if owner != previous["bundleIdentifier"] as? String {
                MediaControlClient.noteStreamSessionOwner(bundleID: owner, at: arrivedAt)
            }
            if digest.resumedAtArrival { resumeSignal = true }
            let wasPlaying = lastPlaying
            if digest.pausedAtArrival { lastPlaying = false }
            if digest.resumedAtArrival { lastPlaying = true }
            YtmRsSessionAnchor.noteStreamLine(merged: digest.merged, wasPlaying: wasPlaying, playing: lastPlaying, arrivedAt: arrivedAt)
            ReampSessionAnchor.noteStreamLine(merged: digest.merged, wasPlaying: wasPlaying, playing: lastPlaying, arrivedAt: arrivedAt)
            ReampStreamSession.noteStreamLine(merged: digest.merged, playing: lastPlaying)
            SodaSessionAnchor.noteStreamLine(merged: digest.merged, arrivedAt: arrivedAt)
            CoverStartAnchor.noteStreamLine(merged: digest.merged)
            PlexampSkipStart.noteStreamLine(merged: digest.merged)
            if digest.pausedAtArrival {
                stateSignal = true
                MediaControlClient.notePauseObserved(at: arrivedAt)
            }
            if digest.resumedAtArrival, digest.anchorKey == nil {
                // 只翻 playing、不带锚点的那一行:暂停中发布的锚点从这一刻开始计时(见 notePlaybackStarted)。
                MediaControlClient.notePlaybackStarted(at: arrivedAt)
            }
            if digest.anchorKey != nil || digest.pausedAtArrival || digest.resumedAtArrival {
                VLCPlayhead.observe(merged: digest.merged, arrivedAt: arrivedAt, pausedAtArrival: digest.pausedAtArrival)
                BodianPlayhead.observe(merged: digest.merged, arrivedAt: arrivedAt, pausedAtArrival: digest.pausedAtArrival)
            }
            if let changed = digest.trackChangeKey, let at = digest.trackChangeAt {
                MediaControlClient.noteTrackChangeObserved(key: changed, at: at)
                MediaControlClient.noteTitleChangeObserved(
                    bundleID: digest.merged["bundleIdentifier"] as? String, fromTitle: previous["title"] as? String,
                    toTitle: digest.merged["title"] as? String, at: at)
            }
            if let key = digest.anchorKey {
                MediaControlClient.noteStreamAnchorSighting(anchorKey: key, at: arrivedAt, tight: digest.tight)
                // 同一行里 playing 与锚点一起到时,以这一行为准(上面已经更新过 lastPlaying)。
                MediaControlClient.noteAnchorPublished(anchorKey: key, whilePaused: lastPlaying == false, at: arrivedAt)
                if MediaControlClient.correctsFromResetAnchor(bundleID: digest.merged["bundleIdentifier"] as? String) {
                    let title = digest.merged["title"] as? String
                    let duration = (digest.merged["duration"] as? NSNumber)?.doubleValue
                    MediaControlClient.noteAnchorForReset(
                        title: title,
                        elapsed: (digest.merged["elapsedTime"] as? NSNumber)?.doubleValue,
                        timestamp: MediaControlClient.parseTimestamp(digest.merged["timestamp"] as? String),
                        nextTrackDuration: MediaControlClient.nextTrackDurationUnderOldTitle(
                            previousTitle: lastAnchorTitle, previousDuration: lastAnchorDuration,
                            title: title, duration: duration))
                    lastAnchorTitle = title
                    lastAnchorDuration = duration
                }
                // 每个新锚点一行,不是每拍都打。年龄是"到达时锚点整秒时间戳已经多老",tight 与否就看它。
                if digest.trackChangeKey != nil || digest.pausedAtArrival || digest.resumedAtArrival {
                    anchorSightingsSinceEvent = 0
                }
                let level: OSLogType = Self.logsAnchorSightingAsNotice(sinceEvent: anchorSightingsSinceEvent) ? .default : .debug
                anchorSightingsSinceEvent += 1
                Self.logger.log(level: level, "anchor sighting tight=\(digest.tight) ageAtArrival=\(digest.anchorAge ?? -1, format: .fixed(precision: 3)) key=\(key, privacy: .public)")
            }
        }
        // 一次回调里来了多行也只触发一次 —— 反正下游是"补查一次 poll()",行数没有意义。
        if fired {
            // 进程稳定跑了一阵才把退避计时器复位;否则一次成功启动之后的偶发退出会带着上一次积累的
            // 长延迟重启。不能「吐一行就复位」:stream 每次启动都先把当前状态整份吐一遍,通道坏掉时
            // 它吐完这一行就退,那样退避永远停在 1 秒、每秒重启一次。
            if let launchedAt, arrivedAt.timeIntervalSince(launchedAt) >= Self.stableRunSeconds {
                restartDelay = Self.minRestartDelay
            }
            onEvent(stateSignal, resumeSignal)
        }
    }

    /// 换歌、暂停、恢复之后的头几个锚点记 notice:开播连发的几个 0 锚点、恢复锚点是排查位置偏移的依据(02 章决策 41)。
    /// 之后同一首里的锚点多半是播放器自己的定时重发(KKBOX 约每秒一次、酷狗每句一次),记 debug,不进持久日志。
    /// 纯函数,selftest 覆盖。见 02 章决策 145。
    public static func logsAnchorSightingAsNotice(sinceEvent: Int) -> Bool {
        sinceEvent < noticeAnchorSightingsPerEvent
    }

    /// 见 `logsAnchorSightingAsNotice`。
    public static let noticeAnchorSightingsPerEvent = 4

    /// 合并状态里多存在放和速率的播放器(见 `digest`)。
    private nonisolated static let keepsPlayingState: Set<String> = CoverStartAnchor.players.union([
        VLCPlayhead.bundleID, BodianPlayhead.bundleID, PlaybackPlayer.soda.bundleIdentifier, PlaybackPlayer.plexamp.bundleIdentifier,
        NetEaseIPadNowPlaying.bundleID,
    ])

    /// 消化 stream 的一行:更新合并状态,并判断这一行是不是一次"锚点目击"。纯函数,selftest
    /// 直接覆盖。
    ///
    /// - 行的形状是 `{"type":"data","diff":Bool,"payload":{...}}`;`diff:false` 整份替换合并
    ///   状态(payload 为空 `{}` 时就是"没人在报 Now Playing"),`diff:true` 只合并出现的键,
    ///   值为 null 的键视作删除。
    /// - 只有 payload 里**带了** elapsedTime 或 timestamp 的行才算锚点有变(只翻 playing、只改
    ///   duration 的 diff 不算)。恢复播放的实测形态是 `{elapsedTime, timestamp, playbackRate:null}`,
    ///   曲目要从合并状态里拿。
    /// - tight 的前提是"刚打好被看到":到达时整秒时间戳的年龄 ≤ tightSightingMaxAge。watcher
    ///   (重)启时 media-control 会把当前状态整份吐一遍,里面的锚点可能已经几分钟老,那只能算
    ///   loose(交给中点法),否则会把一个几分钟前的锚点钉到"到达前 25ms"。
    public nonisolated static func digest(line: Data, merged: [String: Any], arrivedAt: Date) -> MediaControlAnchorDigest {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              object["type"] as? String == "data",
              let rawPayload = object["payload"] as? [String: Any]
        else { return MediaControlAnchorDigest(merged: merged, anchorKey: nil, tight: false, anchorAge: nil) }
        let payload = MediaControlMicros.normalized(rawPayload)
        let isDiff = object["diff"] as? Bool ?? false
        var next: [String: Any] = isDiff ? merged : [:]
        for key in ["artist", "title", "elapsedTime", "timestamp", "bundleIdentifier", "duration", "album"] where payload.keys.contains(key) {
            if payload[key] is NSNull {
                next.removeValue(forKey: key)
            } else {
                next[key] = payload[key]
            }
        }
        // 酷狗认恢复、认单曲循环回到开头要看速率(见 KugouIPadNowPlaying),合并状态只为它的两个版本多存速率和在放。
        // VLC、波点音乐的位置表、汽水音乐、foobar2000、MyGo 的开播锚点、Plexamp 的下一首、iPad 版网易云的跳转要分在放、暂停和速率(见 VLCPlayhead、BodianPlayhead、SodaSessionAnchor、CoverStartAnchor、PlexampSkipStart、NetEaseIPadNowPlaying),
        // 同样多存这两项(下面另一段)。
        if KugouIPadNowPlaying.normalizes(bundleID: next["bundleIdentifier"] as? String) {
            for key in ["playbackRate", "playing"] where payload.keys.contains(key) {
                if payload[key] is NSNull {
                    next.removeValue(forKey: key)
                } else {
                    next[key] = payload[key]
                }
            }
        }
        if keepsPlayingState.contains(next["bundleIdentifier"] as? String ?? "") {
            for key in ["playbackRate", "playing"] where payload.keys.contains(key) {
                if payload[key] is NSNull {
                    next.removeValue(forKey: key)
                } else {
                    next[key] = payload[key]
                }
            }
        }
        // 只看这一行**带不带** playing:false —— 取的是"暂停发生在这一刻"这个时刻,不是状态值本身
        // (状态仍由轮询快照决定,见文件头"唯一的例外")。
        //
        // `playingFromRate` 的播放器(酷狗)还要认 `playbackRate:0`:单曲循环回到开头后它一直报
        // `playing:false`、rate 1(见 `MediaControlClient.effectivePlaying`),这时真暂停只来一行
        // `{playbackRate:0, …}`,不会再报一次 `playing:false`。不认它就不冻结外推,暂停那一刻回跳 ~0.45s。
        let rateStopped = (payload["playbackRate"] as? NSNumber)?.doubleValue == 0
            && PlaybackPlayer.builtin(forBundleID: next["bundleIdentifier"] as? String)?.playingFromRate == true
        var paused = (payload["playing"] as? Bool) == false || rateStopped
        var resumed = (payload["playing"] as? Bool) == true
        // 曲目换没换,跟锚点判定完全无关:只带 title/artist 的 diff 行(实测电台换歌就有这种形态)会在
        // 下面那道"没有 elapsedTime/timestamp 就早退"的闸之前返回,所以这一步必须在闸之前算。
        // 合并状态里留原样(下一行只带 title 的 diff 才拼得回 iPad 版网易云的歌词模式),判换歌、算锚点身份用整理过的,
        // 跟轮询那一路逐字一致(见 NetEaseIPadNowPlaying、QQIPadNowPlaying、KugouIPadNowPlaying)。开播差量要在整理之前记下,这一行的锚点身份才带上提前量。
        // 上一行要先于这一行再整理一次:整理共用一份状态,反过来的话上一行(撕裂帧)会按这一行刚记下的真名认成新歌,换歌报不出来。
        if next["bundleIdentifier"] as? String == NetEaseIPadNowPlaying.bundleID {
            NetEaseIPadNowPlaying.noteReported(timestamp: next["timestamp"] as? String)
            NetEaseIPadNowPlaying.noteSeek(payload: payload, before: merged, merged: next)
        }
        if next["bundleIdentifier"] as? String == KugouIPadNowPlaying.bundleID {
            KugouIPadNowPlaying.noteReported(timestamp: MediaControlClient.parseTimestamp(next["timestamp"] as? String))
        }
        if next["bundleIdentifier"] as? String == KugouLiteNowPlaying.bundleID {
            KugouLiteNowPlaying.noteReported(timestamp: MediaControlClient.parseTimestamp(next["timestamp"] as? String))
        }
        if NetEaseIPadNowPlaying.isBareStart(payload: payload, merged: next), let timestamp = next["timestamp"] as? String {
            NetEaseIPadNowPlaying.noteBareStart(timestamp: timestamp, full: payload["elapsedTime"] != nil)
        }
        let before = BodianPlayerInfo.normalizedFields(KugouIPadNowPlaying.normalizedFields(
            QQIPadNowPlaying.normalizedFields(NetEaseIPadNowPlaying.normalizedFields(merged))))
        let identity = BodianPlayerInfo.normalizedFields(KugouIPadNowPlaying.normalizedFields(
            QQIPadNowPlaying.normalizedFields(NetEaseIPadNowPlaying.normalizedFields(next))))
        // iPad 版酷狗:只换时间戳的那一行就是它恢复播放的那一刻;补成在放之后,进度变了、速率还是 0 的那一行是暂停,
        // 它这时不再报 `playing:false`(见 KugouIPadNowPlaying)。按 Mac 版的 `playingFromRate` 认 `playbackRate:0`。
        if next["bundleIdentifier"] as? String == KugouIPadNowPlaying.bundleID {
            let was = before["playing"] as? Bool == true, now = identity["playing"] as? Bool == true
            if now, !was { resumed = true }
            if was, !now { paused = true }
            if (payload["playbackRate"] as? NSNumber)?.doubleValue == 0 { paused = true }
        }
        // 酷狗概念版:暂停帧带 `playbackRate:0`;认出恢复之后 Lyrimuse 发出的跳转那一行速率还是 0、整理过是在放,不算暂停
        // (见 KugouLiteNowPlaying)。
        if next["bundleIdentifier"] as? String == KugouLiteNowPlaying.bundleID {
            let was = before["playing"] as? Bool == true, now = identity["playing"] as? Bool == true
            if (payload["playbackRate"] as? NSNumber)?.doubleValue == 0 { paused = !now }
            if now, !was { resumed = true }
        }
        let changed = changedTrackKey(before: before, after: identity)
        guard payload.keys.contains("elapsedTime") || payload.keys.contains("timestamp") else {
            return MediaControlAnchorDigest(merged: next, anchorKey: nil, tight: false, anchorAge: nil,
                                            pausedAtArrival: paused, resumedAtArrival: resumed,
                                            trackChangeKey: changed, trackChangeAt: changed == nil ? nil : arrivedAt)
        }
        let elapsed = (identity["elapsedTime"] as? NSNumber)?.doubleValue
        let timestamp = identity["timestamp"] as? String
        guard elapsed != nil || timestamp != nil else {
            return MediaControlAnchorDigest(merged: next, anchorKey: nil, tight: false, anchorAge: nil,
                                            pausedAtArrival: paused, resumedAtArrival: resumed,
                                            trackChangeKey: changed, trackChangeAt: changed == nil ? nil : arrivedAt)
        }
        let key = MediaControlClient.anchorKey(
            artist: identity["artist"] as? String, title: identity["title"] as? String,
            elapsedTime: elapsed, timestamp: timestamp)
        let age = MediaControlClient.parseTimestamp(timestamp).map { arrivedAt.timeIntervalSince($0) }
        // 年龄略负(时钟毛刺)也放行;没有可解析的时间戳就没法判"刚打好",只能 loose。
        let tight = age.map { $0 >= -1 && $0 <= MediaControlClient.tightSightingMaxAge } ?? false
        return MediaControlAnchorDigest(merged: next, anchorKey: key, tight: tight, anchorAge: age,
                                        pausedAtArrival: paused, resumedAtArrival: resumed, trackChangeKey: changed,
                                        trackChangeAt: changed == nil ? nil
                                            : trackChangeInstant(anchorTimestamp: MediaControlClient.parseTimestamp(timestamp),
                                                                 tight: tight, arrivedAt: arrivedAt))
    }

    /// 合并状态里的曲目换了没有。纯函数,selftest 直接覆盖。
    ///
    /// 换到**空标题**不算换歌:电台切台/加载中实测会先吐几行 `title` 为空、只有 artist 的载荷
    /// (日志里 `|NCT 127|0.000` 那三行),把它当一首歌会白起一次表。
    public nonisolated static func changedTrackKey(before: [String: Any], after: [String: Any]) -> String? {
        let title = (after["title"] as? String) ?? ""
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let now = MediaControlSnapshot.trackKey(artist: after["artist"] as? String, title: title)
        let was = MediaControlSnapshot.trackKey(artist: before["artist"] as? String, title: before["title"] as? String)
        return now == was ? nil : now
    }

    /// 换歌发生在哪一刻。纯函数,selftest 直接覆盖。
    ///
    /// 锚点刚打好(tight)时它就是这次换歌的时刻,而且比"这一行到达"更早、更准 —— 整秒时间戳的亚秒
    /// 部分交给 `estimatedAnchorInstant` 估(那套已经在用了)。锚点陈旧(电台换歌常见:系统压根没重打
    /// 锚点,实测 age 236s / 487s)时只能退回到达时刻,绝不能拿几分钟前的锚点当换歌时刻。
    public nonisolated static func trackChangeInstant(anchorTimestamp: Date?, tight: Bool, arrivedAt: Date) -> Date {
        guard tight, let anchorTimestamp else { return arrivedAt }
        let instant = MediaControlClient.estimatedAnchorInstant(
            timestamp: anchorTimestamp,
            sighting: MediaControlClient.AnchorSighting(at: arrivedAt, tight: true))
        return min(instant, arrivedAt)
    }

    private func handleTermination() {
        guard !stopped else { return }
        Self.logger.notice("media-control stream exited; restarting in \(self.restartDelay, format: .fixed(precision: 1))s")
        (process?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process = nil
        launchedAt = nil
        buffer.removeAll()
        scheduleRestart()
    }

    private func scheduleRestart() {
        guard !stopped, restartWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restartWork = nil
            self.launch()
        }
        restartWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + restartDelay, execute: work)
        restartDelay = min(restartDelay * 2, Self.maxRestartDelay)
    }
}
