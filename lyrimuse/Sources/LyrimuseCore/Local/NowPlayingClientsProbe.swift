import AppKit
import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 按 bundle id **直接问系统**"那个播放器自己在报什么" —— 绕开「系统级 Now Playing 只有一个焦点」。
///
/// ## 它解决的是什么
///
/// MediaRemote 的「正在播放」是系统级单一焦点,浏览器里一个 `video` 元素就能占走。焦点一被占,
/// media-control 那条路读到的是**占用者**的东西,目标播放器整个读不到 —— 而它多半还在放。
/// 但系统其实**同时保留着每个注册过 now playing 的 App 各自的状态**,media-control 只取了当选
/// 的那一个(`MRMediaRemoteGetNowPlayingInfo`)。这条路取的是指定的那一个,所以**不受焦点影响**,
/// 而且对**没有 AppleScript 字典的播放器一样有效**(QQ 音乐 / 网易云 / 酷狗 / 汽水音乐)。
///
/// 别指望 `MRMediaRemoteGetActivePlayerPathsForOrigin`:那里的 "active" 就是"当选的那一个",
/// 焦点被占时它只返回占用者,目标播放器的 path 从列表里直接消失。能用的是
/// `MRMediaRemoteGetNowPlayingClients` + `MRMediaRemoteGetNowPlayingInfoForClient`,
/// 签名与"为什么必须让 /usr/bin/perl 加载"都写在 `native/nowplaying-clients/nowplaying-clients.m`。
///
/// ## 这条路是**附加**的,不是替换
///
/// 正常情况下(焦点在目标播放器手里)照旧走 media-control —— 那条有 stream 常驻、有电台判据、
/// 有各播放器的适配,不该为这条新路推翻。这里只在**焦点被别人占走、media-control 这一拍什么都
/// 拿不到**时用。 私有接口 + 逆向出来的调用约定,系统升级可能变,所以**任何失败都必须静默退回**,
/// 绝不能让它把主链路带崩。
public enum NowPlayingClientsProbe {
    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "nowplaying-clients")

    /// 一次查询的超时。正常 ~120ms;卡住就放弃这一拍,下一拍再试。
    public static let timeout: TimeInterval = 2.0

    /// `Contents/Resources/nowplaying-clients/` 下的两件套(perl 加载器 + dylib)。
    /// 少任何一件都返回 nil —— 调用方按"这条路不可用"处理,退回既有逻辑。
    public static func helperPaths() -> (script: String, library: String)? {
        guard let resourcePath = Bundle.main.resourcePath else { return nil }
        let dir = resourcePath + "/nowplaying-clients"
        let script = dir + "/nowplaying-clients.pl"
        let library = dir + "/libnowplaying-clients.dylib"
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: script), fm.isReadableFile(atPath: library) else { return nil }
        return (script, library)
    }

    /// 问某个 bundle id 此刻的封面。拿不到一律 nil。
    ///
    /// 单独一条路、**不跟状态查询合并**:带封面那一趟要把一张 JPEG 走 base64 过 JSON,明显更贵,
    /// 而状态是每拍都要问的。封面只在换歌时取一次(调用方按 trackKey 缓存)。
    ///
    /// **给不给取决于这一刻在放什么**:实测五家都给(汽水音乐 9KB、QQ音乐 113KB、Spotify 107KB、
    /// Apple Music 113KB),但 Spotify **放广告时不给**,浏览器里的视频也不给。拿不到就是拿不到,
    /// 调用方照旧退回既有来源(目录高清图等)。
    public static func artwork(forBundleID bundleID: String) -> (data: Data, mimeType: String, trackKey: String)? {
        artworkReport(forBundleID: bundleID).artwork
    }

    /// 同 `artwork`;没给封面时另外交回第一个有回音的版本原样报的歌名、歌手,调用方按它找正在放的文件
    /// (`MediaControlClient.localFileArtwork`)。
    public static func artworkReport(forBundleID bundleID: String)
        -> (artwork: (data: Data, mimeType: String, trackKey: String)?, rawTitle: String?, rawArtist: String?) {
        guard !bundleID.isEmpty, let paths = helperPaths() else { return (nil, nil, nil) }
        // 同一个播放器的别的版本(`PlayerBundleAliases`)逐个问,在跑的先问;曲目标识照本体的 bundle id 算。
        var found: (decoded: ArtworkPayload, data: Data, id: String)?
        var reported: ArtworkPayload?
        for id in PlayerBundleAliases.inProbeOrder(for: bundleID) {
            guard let r = ProcessRunner.run(
                "/usr/bin/perl", [paths.script, paths.library, id, "artwork"], timeout: artworkTimeout),
                r.succeeded,
                let decoded = try? JSONDecoder().decode(ArtworkPayload.self, from: r.stdout)
            else { continue }
            if reported == nil, decoded.title?.isEmpty == false { reported = decoded }
            guard let data = MediaControlClient.artworkImageData(base64: decoded.artworkData) else { continue }
            found = (decoded, data, id)
            break
        }
        guard let (decoded, data, foundID) = found else { return (nil, reported?.title, reported?.artist) }
        // iPad 版网易云的歌名按记住的真名还原(见 NetEaseIPadNowPlaying),iPad 版 QQ 音乐的去掉改写的那一截(见 QQIPadNowPlaying)。
        var (title, artist) = NetEaseIPadNowPlaying.names(title: decoded.title, artist: decoded.artist, bundleID: foundID)
        (title, artist) = QQIPadNowPlaying.names(title: title, artist: artist, bundleID: foundID)
        // 酷狗概念版的「歌手 - 歌名」拆开(见 KugouLiteNowPlaying)。
        (title, artist) = KugouLiteNowPlaying.names(title: title, artist: artist, bundleID: foundID)
        // 波点歌手里夹的零宽空格去掉(见 BodianPlayerInfo)。
        artist = BodianPlayerInfo.cleaned(artist, bundleID: foundID)
        if bundleID == VoxPlayerInfo.bundleID {
            (title, artist, _) = VoxPlayerInfo.artworkIdentity(title: title, artist: artist)
        } else if bundleID == PinePlayerInfo.bundleID {
            (title, artist, _) = PinePlayerInfo.artworkIdentity(title: title, artist: artist)
        }
        return ((data, decoded.artworkMimeType ?? "image/jpeg",
                 PlayerArtistFix.correctedTrackKey(bundle: bundleID, artist: artist, title: title)), decoded.title, decoded.artist)
    }

    /// 带封面那一趟的超时:比状态查询宽,一张图要过 base64。
    public static let artworkTimeout: TimeInterval = 4.0

    /// 只镜像封面这几个字段 —— 与 `MediaControlClient.ArtworkPayload` 同样的取舍:各自只解自己要的那部分。
    /// title / artist 不是多余的:它们标识这份封面属于哪首歌(返回值里的 trackKey)。
    private struct ArtworkPayload: Decodable {
        let artworkData: String?
        let artworkMimeType: String?
        let title: String?
        let artist: String?
    }

    /// 问某个 bundle id 的待播队列(当前这首 + 之后 `count` 首),原样返回加载器的输出:`{"items":[…]}`,那个 App
    /// 没在系统里注册时是 `null`。没装 helper、跑失败、超时返回 nil。解析在引擎(`parseAppleMusicSystemQueue`);
    /// 实测只有 Apple Music 在这个接口上给出真的待播队列,Spotify / 酷狗只给当前这一首。
    public static func queue(forBundleID bundleID: String, count: Int, timeout: TimeInterval) -> String? {
        guard !bundleID.isEmpty, count > 0, let paths = helperPaths() else { return nil }
        guard let r = ProcessRunner.run(
            "/usr/bin/perl", [paths.script, paths.library, bundleID, "queue=\(count)"], timeout: timeout),
            r.succeeded
        else { return nil }
        return r.stdoutText
    }

    /// 问某个 bundle id 当前这首在放的音频格式(helper 的 format 模式,队列里当前这条的 `metadata.activeFormat`),原样返回加载器的
    /// 输出,解析见 `NotchSoundQuality.decodeActiveFormat`。没装 helper、跑失败、超时返回 nil。会阻塞到 helper 退出,别在主线程上调。
    /// 只有 Apple 自己的播放器给这个字段,见 05 章决策 199。
    public static func activeFormat(forBundleID bundleID: String) -> Data? {
        guard !bundleID.isEmpty, let paths = helperPaths() else { return nil }
        guard let r = ProcessRunner.run(
            "/usr/bin/perl", [paths.script, paths.library, bundleID, "format"], timeout: timeout),
            r.succeeded
        else { return nil }
        return r.stdout
    }

    /// 定向给某个 App 发一次「跳到第几秒」(helper 的 seek 模式,`MRMediaRemoteSendCommandToApp`)。对方答了、没报错返回 true;
    /// 没装 helper、跑失败、超时、对方没答话或报错返回 false。目标不接这个命令时 MediaRemote 会落到系统焦点上,只在焦点就是
    /// 这个 App(或它内嵌网页那份会话)时调。会阻塞到 helper 退出,别在主线程上调。
    public static func sendSeek(toBundleID bundleID: String, seconds: Double) -> Bool {
        guard !bundleID.isEmpty, seconds.isFinite, seconds >= 0, let paths = helperPaths() else { return false }
        let value = MusicPlaybackController.seekArgument(forSeconds: seconds)
        guard let r = ProcessRunner.run(
            "/usr/bin/perl", [paths.script, paths.library, bundleID, "seek=\(value)"], timeout: timeout),
            r.succeeded
        else { return false }
        return seekAccepted(r.stdout)
    }

    /// helper seek 模式那一行输出:发出去了、对方答了、错误码是 0。纯函数,selftest 覆盖。
    public static func seekAccepted(_ output: Data) -> Bool {
        guard let reply = try? JSONDecoder().decode(SeekReply.self, from: output) else { return false }
        return reply.sent && reply.answered == true && reply.error == 0
    }

    private struct SeekReply: Decodable {
        let sent: Bool
        let answered: Bool?
        let error: Int?
    }

    /// 问某个 bundle id 的每份会话登记的上一首 / 下一首 / 跳转此刻可不可用(helper 的 commands 模式),原样返回加载器的输出,
    /// 解析见 `PlayerCommandAvailability.blocked`。先问常驻的 helper,用不上再起一个 perl。没装 helper、跑失败、超时返回 nil。
    /// 会阻塞,别在主线程上调。
    public static func commandSessions(forBundleID bundleID: String) -> Data? {
        guard let paths = helperPaths(), let request = commandSessionsRequest(bundleID: bundleID),
              let r = snapshotServer.request(request, timeout: timeout)
                ?? ProcessRunner.run("/usr/bin/perl", [paths.script, paths.library, bundleID, "commands"], timeout: timeout),
              r.succeeded
        else { return nil }
        return r.stdout
    }

    /// 上面那条发给常驻 helper 的请求行;bundle id 是空的或带空白(拆不开)时为 nil。
    public static func commandSessionsRequest(bundleID: String) -> String? {
        guard !bundleID.isEmpty, bundleID.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return bundleID + " commands"
    }

    /// 系统里每个注册过 now playing 的 App 各自报的一份里,认人用得上的几个字段。
    public struct ClientSession: Decodable, Equatable, Sendable {
        public let bundleIdentifier: String?
        /// 报这一份的进程;`responsibleProcessIdentifier` 是它替谁干活:WebKit 的媒体进程(`com.apple.WebKit.GPU`)替内嵌
        /// 网页的那个 App 干活,负责进程就是那个 App;普通 App 两者相同。
        public let processIdentifier: Int32?
        public let responsibleProcessIdentifier: Int32?
        public let duration: Double?
        /// 查询那一刻的进度(helper 已按锚点外推)。
        public let elapsedTime: Double?
        public let playing: Bool?
        /// 锚点:那份会话最近一次发布时的进度、发布时刻(1970 年起的秒数)、速率。按它能外推出任意时刻的位置
        /// (`KasetPlayerInfo.webClockPosition`)。
        public let anchorElapsedTime: Double?
        public let timestamp: Double?
        public let playbackRate: Double?

        func withBundleIdentifier(_ id: String) -> ClientSession {
            ClientSession(bundleIdentifier: id, processIdentifier: processIdentifier,
                          responsibleProcessIdentifier: responsibleProcessIdentifier, duration: duration,
                          elapsedTime: elapsedTime, playing: playing, anchorElapsedTime: anchorElapsedTime,
                          timestamp: timestamp, playbackRate: playbackRate)
        }
    }

    /// 系统里每个注册过 now playing 的 App 各自报的一份,不按 bundle id 挑(同一个 bundle id 可能有好几份,比如每个用到网页的
    /// App 各有一个 WebKit 媒体进程)。先问常驻的 helper(空的请求行 = 不按 bundle id 挑),用不上再起一个 perl。
    /// 没装 helper、跑失败、超时返回 nil。
    public static func allSessions() -> [ClientSession]? {
        guard let raw = allSessionsOutput(),
              let sessions = try? JSONDecoder().decode([ClientSession].self, from: raw) else { return nil }
        return resolvingGenericClients(sessions) { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
    }

    /// 全部会话的原始输出(JSON 数组)。
    private static func allSessionsOutput() -> Data? {
        guard let paths = helperPaths(),
              let r = snapshotServer.request("", timeout: timeout)
                ?? ProcessRunner.run("/usr/bin/perl", [paths.script, paths.library], timeout: timeout), r.succeeded
        else { return nil }
        return r.stdout
    }

    /// 不按自己的 bundle id 报会话的 App 报的那个通用名:Electron 打包的(Pear Desktop、any-listen)报成 `Electron`,按 bundle id
    /// 单问问不到它。见 02 章决策 234。
    public static let genericClientIDs: Set<String> = ["Electron"]

    /// 按 bundle id 问不到、要到全部会话里按进程认的 App(`snapshotWithAnchor`)。只列实测报通用名的,别家问不到时不多问一趟。
    public static let genericClientApps: Set<String> = [PlaybackPlayer.pearDesktop.bundleIdentifier,
                                                         PlaybackPlayer.anyListen.bundleIdentifier]

    /// 报通用名的会话换成发布它的进程(负责进程优先)所属 App 的 bundle id;认不出的原样交回。纯函数,selftest 覆盖。
    public static func resolvingGenericClients(_ sessions: [ClientSession],
                                               bundleIDForPID: (Int32) -> String?) -> [ClientSession] {
        sessions.map { session in
            guard let id = session.bundleIdentifier, genericClientIDs.contains(id),
                  let real = [session.responsibleProcessIdentifier, session.processIdentifier]
                    .compactMap({ $0 }).lazy.compactMap(bundleIDForPID).first
            else { return session }
            return session.withBundleIdentifier(real)
        }
    }

    /// 全部会话的原始输出里,报通用名、发布进程(或负责进程)在 `pids` 里的那一份,原样交回;没有为 nil。纯函数,selftest 覆盖。
    public static func genericClientPayload(in raw: Data, pids: Set<Int32>) -> Data? {
        guard !pids.isEmpty, let items = try? JSONSerialization.jsonObject(with: raw) as? [[String: Any]] else { return nil }
        let hit = items.first { item in
            guard let id = item["bundleIdentifier"] as? String, genericClientIDs.contains(id) else { return false }
            return [item["responsibleProcessIdentifier"], item["processIdentifier"]]
                .contains { ($0 as? NSNumber).map { pids.contains($0.int32Value) } ?? false }
        }
        return hit.flatMap { SafeSerialization.jsonData($0) }
    }

    /// `genericClientApps` 里的 App 在跑、按 bundle id 问不到时:全部会话里它的进程报的那一份,bundle id 换成它自己的。
    private static func genericClientSnapshot(forBundleID bundleID: String)
        -> (snapshot: MediaControlSnapshot, anchor: SessionAnchor)? {
        // 先问记下的进程号:没在跑时每拍都会走到这里,`PlayerProcess.pids` 一个都没找到就要翻一遍进程表。
        guard genericClientApps.contains(bundleID), MediaControlClient.runningPID(bundleID) != nil else { return nil }
        let pids = Set(PlayerProcess.pids(exactBundleID: bundleID))
        guard !pids.isEmpty, let raw = allSessionsOutput(), let payload = genericClientPayload(in: raw, pids: pids),
              var found = decodeSnapshot(payload) else { return nil }
        found.snapshot.bundleIdentifier = bundleID
        return found
    }

    /// 问某个 bundle id 此刻在报什么。拿不到(没装 helper / 超时 / 那个 App 没在报)一律 nil。
    ///
    /// 位置已经在 helper 里按锚点外推过,只外推在放的:那个 App 报了暂停 / 停止就停在锚点上,载荷里残留的
    /// PlaybackRate 不算数;播放状态读不到或说不准时按速率判(nowplaying-clients.m 的 `playingFor`,02 章决策 109)。
    /// 锚点原值经 `anchorElapsedTime` 带回。`playingFromRate` 的播放器(酷狗)另传 `rate-playing`,报暂停时也按速率判。
    public static func snapshot(forBundleID bundleID: String) -> MediaControlSnapshot? {
        snapshotWithAnchor(forBundleID: bundleID)?.snapshot
    }

    /// 那份会话的锚点时刻(1970 年起的秒数)与发布它的进程。Amazon Music 不报进度,位置按它的日志重放,
    /// 认日志里这首对不对得上靠这个时刻(`MediaControlClient.amazonMusicReading`)。
    public struct SessionAnchor: Decodable, Equatable, Sendable {
        public let timestamp: Double?
        public let processIdentifier: Int32?
    }

    /// 同 `snapshot(forBundleID:)`,另外带回锚点时刻与发布进程。先问常驻的 helper,用不上再起一个 perl。
    public static func snapshotWithAnchor(forBundleID bundleID: String)
        -> (snapshot: MediaControlSnapshot, anchor: SessionAnchor)? {
        guard !bundleID.isEmpty, let paths = helperPaths() else { return nil }
        let ratePlaying = PlaybackPlayer.builtin(forBundleID: bundleID)?.playingFromRate == true
        let main = PlayerBundleAliases.canonical(bundleID)
        // 同一个播放器的别的版本(`PlayerBundleAliases`)逐个问,在跑的先问。问到一份没在放、还有别的版本在跑时接着问:两个版本
        // 都开着(Mac 版和 iPad 版 QQ 音乐)时挑在放的那份(`preferredAnswer`)。问到的那份 bundle id 换成本体的。见 02 章决策 215。
        var answers: [(id: String, found: (snapshot: MediaControlSnapshot, anchor: SessionAnchor))] = []
        for id in PlayerBundleAliases.inProbeOrder(for: bundleID) {
            if !answers.isEmpty, !PlayerBundleAliases.isRunning(id) { break }
            var arguments = [paths.script, paths.library, id]
            if ratePlaying { arguments.append("rate-playing") }
            guard let r = snapshotServerRequest(bundleID: id, ratePlaying: ratePlaying)
                    .flatMap({ snapshotServer.request($0, timeout: timeout) })
                    ?? ProcessRunner.run("/usr/bin/perl", arguments, timeout: timeout),
                r.succeeded, let found = decodeSnapshot(r.stdout)
            else { continue }
            answers.append((id, found))
            if found.snapshot.playing == true { break }
        }
        if answers.isEmpty, !PlayerVariants.isExcluded(main), let found = genericClientSnapshot(forBundleID: main) {
            answers.append((main, found))
        }
        guard let index = preferredAnswer(answers.map { ($0.id, $0.found.snapshot.playing == true) },
                                          remembered: MediaControlClient.reportingClient(forBundleID: main))
        else { return nil }
        var (id, found) = answers[index]
        found.snapshot.bundleIdentifier = found.snapshot.bundleIdentifier.map(PlayerBundleAliases.canonical)
        MediaControlClient.noteReportingClient(id, forBundleID: main)
        return found
    }

    /// 诊断包里按 bundle id 单问一次的结果。
    public enum DiagnosticAnswer: Equatable, Sendable {
        case helperMissing
        /// helper 跑失败或超时。
        case failed
        /// 那个 App 没在系统里报会话(helper 输出 null)。
        case notReporting
        case reporting(playing: Bool?, hasTitle: Bool, duration: Double?, elapsed: Double?)
        /// 输出解不出来。
        case undecodable
    }

    /// 单问这一个 bundle id,诊断用:每次起一个新的 perl、不走常驻 helper,不改记下的报会话版本(`noteReportingClient`),
    /// 别名不展开,标题空的也照实交回。会阻塞到 helper 退出,别在主线程上调。
    public static func diagnosticAnswer(forBundleID bundleID: String, ratePlaying: Bool) -> DiagnosticAnswer {
        guard !bundleID.isEmpty, let paths = helperPaths() else { return .helperMissing }
        var arguments = [paths.script, paths.library, bundleID]
        if ratePlaying { arguments.append("rate-playing") }
        guard let r = ProcessRunner.run("/usr/bin/perl", arguments, timeout: timeout), r.succeeded else { return .failed }
        return decodeDiagnosticAnswer(r.stdout)
    }

    /// 解出诊断单问的输出。纯函数,selftest 覆盖。
    public static func decodeDiagnosticAnswer(_ raw: Data) -> DiagnosticAnswer {
        if String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "null" { return .notReporting }
        guard let d = try? JSONDecoder().decode(DiagnosticPayload.self, from: raw) else { return .undecodable }
        return .reporting(playing: d.playing, hasTitle: !(d.title ?? "").isEmpty, duration: d.duration, elapsed: d.elapsedTime)
    }

    private struct DiagnosticPayload: Decodable {
        let title: String?
        let playing: Bool?
        let duration: Double?
        let elapsedTime: Double?
    }

    /// 同一个播放器的几个版本都答上时用哪一份:在放的那份;都没在放时取最近一份会话实际报的那个版本(`remembered`);再不然第一份。
    /// 一份都没有为 nil。纯函数,selftest 覆盖。
    public static func preferredAnswer(_ answers: [(id: String, playing: Bool)], remembered: String?) -> Int? {
        answers.firstIndex { $0.playing } ?? answers.firstIndex { $0.id == remembered } ?? (answers.isEmpty ? nil : 0)
    }

    // MARK: - 常驻 helper(见 02 章决策 146)

    /// 焦点被别的 App 占走时每拍都要单问一份:helper 常驻在一个 perl 里,不再每拍起一个。每答一次进程涨约 2KB,
    /// 答满这么多次换一个。
    static let snapshotServerRecycleAfterRequests = 1000
    /// 这么久没被问就关掉:只有焦点被占、焦点那家暂停着(扫全部会话最慢 20 秒一次)或当前播放器要单问时才有人问它,
    /// 平时闲着。比最慢的那个节拍长,问着的时候不会反复关了又起。见 02 章决策 366。
    public static let snapshotServerIdleStop: TimeInterval = 60

    /// 常驻 helper 跑的 perl:加载 dylib 一次,每读到一行请求(`<bundle id> [rate-playing|commands]`)就先清掉 helper 认的全部开关、
    /// 再按请求设好(同 nowplaying-clients.pl 单问那条),调一次 `nowplaying_clients`(回答由它直接写 stdout 并刷出),
    /// 再写结束行。stdin 读到 EOF 就退出。
    public static let snapshotServerScript = #"""
    use strict; use warnings; use DynaLoader;
    $| = 1;
    my $lib = shift @ARGV;
    my $handle = DynaLoader::dl_load_file($lib, 0) or exit 3;
    my $symbol = DynaLoader::dl_find_symbol($handle, 'nowplaying_clients') or exit 4;
    DynaLoader::dl_install_xsub('main::nowplaying_clients', $symbol);
    while (my $line = <STDIN>) {
        my ($bundle, $mode) = split ' ', $line;
        delete @ENV{qw(LYRIMUSE_NOWPLAYING_BUNDLE LYRIMUSE_NOWPLAYING_ARTWORK LYRIMUSE_NOWPLAYING_QUEUE LYRIMUSE_NOWPLAYING_WATCH
                       LYRIMUSE_NOWPLAYING_SEEK LYRIMUSE_NOWPLAYING_RATE_PLAYING LYRIMUSE_NOWPLAYING_FORMAT
                       LYRIMUSE_NOWPLAYING_COMMANDS)};
        $ENV{LYRIMUSE_NOWPLAYING_BUNDLE} = $bundle if defined $bundle && length $bundle;
        $ENV{LYRIMUSE_NOWPLAYING_RATE_PLAYING} = 1 if defined $mode && $mode eq 'rate-playing';
        $ENV{LYRIMUSE_NOWPLAYING_COMMANDS} = 1 if defined $mode && $mode eq 'commands';
        main::nowplaying_clients();
        print "\n\#(MediaControlClient.scriptServerEndMarker) 0\n";
    }
    """#

    static let snapshotServer = PersistentScriptServer(
        label: "nowplaying-clients server", endMarker: MediaControlClient.scriptServerEndMarker,
        recycleAfterRequests: snapshotServerRecycleAfterRequests, idleStop: snapshotServerIdleStop,
        launch: { helperPaths().map { .init(executable: "/usr/bin/perl", arguments: ["-e", snapshotServerScript, $0.library]) } })

    /// 单问一份的请求行。bundle id 里带空白(拆不开)时为 nil,走起子进程那条。
    public static func snapshotServerRequest(bundleID: String, ratePlaying: Bool) -> String? {
        guard !bundleID.isEmpty, bundleID.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return ratePlaying ? bundleID + " rate-playing" : bundleID
    }

    /// 解出 helper 单问那一份的输出。纯函数,selftest 覆盖。
    public static func decodeSnapshot(_ raw: Data) -> (snapshot: MediaControlSnapshot, anchor: SessionAnchor)? {
        // iPad 版网易云、QQ 音乐的歌名先还原(见 NetEaseIPadNowPlaying、QQIPadNowPlaying),iPad 版酷狗漏报的恢复补上
        // (见 KugouIPadNowPlaying)、没报的新歌名认出来(见 KugouIPadTitleRepair),快照的字段解出来就不能改了。
        // reAMP 补报时位置没跟上的那份往前挪(见 ReampSessionAnchor),放电台时换成没有时长、按标题起算(见 ReampStreamSession,
        // 排在后面:前一步按原样的位置认锚点)。
        let data = ReampStreamSession.adaptedPayload(ReampSessionAnchor.shiftedPayload(KugouIPadTitleRepair.repairedPayload(KugouIPadNowPlaying.normalizedPayload(
            QQIPadNowPlaying.normalizedPayload(NetEaseIPadNowPlaying.normalizedPayload(raw))))))
        // helper 对"那个 App 现在没在报"输出字面量 null,解码失败即视为没有。
        guard let decoded = try? JSONDecoder().decode(MediaControlSnapshot.self, from: data),
              let anchor = try? JSONDecoder().decode(SessionAnchor.self, from: data) else {
            return nil
        }
        // 标题空的一律不算 —— 与 media-control 那条路的准入口径一致。
        guard let title = decoded.title, !title.isEmpty else { return nil }
        return (decoded, anchor)
    }
}
