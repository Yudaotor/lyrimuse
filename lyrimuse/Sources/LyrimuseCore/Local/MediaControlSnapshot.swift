import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

// 镜像 `media-control get` 的 JSON 输出,只取本地播放数据源需要的那几个字段。
public struct MediaControlSnapshot: Decodable {
    public let title: String?
    public let artist: String?
    public let album: String?
    public let duration: Double?

    /// 报的时长是一首歌的真实长度时的它(有限、大于 0、不过 `endlessDurationSecs`),否则 nil。有的播放器给网络流报 Int64
    /// 最大值那么长(Pine Player 放电台,9.22e18 秒),当成没有时长;换成毫秒整数时也不会溢出。
    public var trackDuration: Double? {
        guard let duration, duration.isFinite, duration > 0, duration < Self.endlessDurationSecs else { return nil }
        return duration
    }

    /// 报的时长到这么多秒就不是一首歌的长度(约 115 天)。
    public static let endlessDurationSecs: Double = 1e7
    public let elapsedTime: Double?
    public let playing: Bool?
    public let playbackRate: Double?
    // media-control 自己算好的"这个 Now Playing 会话是不是 Apple Music"标记——系统级
    // Now Playing 是任何注册了 MPNowPlayingInfoCenter 的 App 都能占用的(网页视频、
    // Safari/Chrome 里的播放器等),只有 Apple Music 才该算,不能把当前系统里随便谁在放
    // 的东西当成这个 App 的"正在播放"。
    public let isMusicApp: Bool?
    // 这次快照实际匹配到的播放器 bundle id——Apple Music 走 AppleScript 时 JS 脚本自己
    // 字面量给"com.apple.Music";QQ音乐/网易云音乐/Spotify/.auto 走 media-control 时是
    // 它自己报的 bundleIdentifier(见 fetchRawMediaControlSnapshot)。补上——
    // 供 LocalPlaybackSource 判断"这次是不是 Spotify 在报告"(用于 Spotify 广告插播
    // 检测),不参与 trackKey/既有逻辑,纯附加信息。
    public var bundleIdentifier: String?
    // media-control 原始的锚点 elapsedTime(未经 livePositionSeconds 派生;AppleScript 路径为 nil)。
    // 只用来判"这个锚点是不是开播那个":0 = 开播锚点;>0 = 播放器后来重新发布的锚点(暂停冻结 /
    // 恢复 / 拖动)。Spotify 自然切歌偏置只属于开播锚点,见 LocalPlaybackSource.biasSurvivesAnchor
    //。纯附加信息,不参与 trackKey/既有逻辑。
    public let anchorElapsedTime: Double?
    /// 这是电台 / 直播流吗。判据是 media-control 载荷里的 `radioStationHash` 非空 ——
    /// 一个确定的字段,不用靠"歌手为空""时长特别长"这类启发式猜。
    ///
    /// 为真时 `duration` 与 `elapsedTime` **都已经被换掉**:系统那两个值报的是整档节目而不是当前
    /// 这首歌(实测见 `RadioTrackClock` 头注),所以 duration 置 nil(未知),elapsedTime 换成
    /// `RadioTrackClock` 自己按曲目边界起的表。下游拿到的因此是一份正常的单曲快照,不需要各自再判一次。
    ///
    /// 纯 JXA 路(fetchAppleMusicSnapshot)拿不到这个字段 —— AppleScript 问 Music.app 要不到
    /// MediaRemote 独有的键。设置里**只**选了 Apple Music 时走的正是那条路,之前
    /// 电台在这一种配置下完全不生效;现在那条路按曲目探一次 media-control 把判据补回来
    /// (见 `MediaControlClient.radioAwareAppleMusicSnapshot`),见 02 章「电台」一节。
    public let isRadio: Bool?
    /// 这份读数是什么时候读到的(Spotify 的 AppleScript 那份与酷狗 / Safari 的 media-control 那份填,见 `MediaControlClient.fetchSpotifySnapshot` / `stampsCaptureTime`)。
    /// 读数在后台读到、`LocalPlaybackSource.apply` 在主线程处理,主线程卡半秒多时读数会被记成"半秒前的位置",
    /// 精确档伺服一拍就往回拽。apply 按它把读数补到处理那一刻。nil = 按处理时刻算(其它来源)。
    public var capturedAt: Date? = nil
    /// 这一条是 MV。Apple Music 的 JXA 快照按 Music.app 的 `media kind` == "music video" 填,Kaset 的快照按它报的封面与
    /// 两份时长填(`KasetPlayerInfo.isMusicVideo`);Apple Music 的 MV 在 media-control 的 `mediaType` 里也报 Music,认不出来
    /// (见 02 章决策 33)。Spotify 的按系统会话类型填,false = 明说是音频(`MediaControlClient.spotifyMusicVideoMark`,见 02 章决策 216);
    /// Pear Desktop 的按它本机接口报的类型填,false 同样是明说歌曲版(`MediaControlClient.pearDesktopReading`)。
    /// 用法见 `LocalPlaybackSource.isMusicVideo`。只换名字 / 时长的 `with…` 副本带它(`carryingExtras`);
    /// Spotify 那份被整份顶替后由 `MediaControlClient.carryingSpotifyMusicVideoMark` 补回;换位置的那几个(电台 /
    /// 空档保持)不带,丢了按 `LocalPlaybackSource.musicVideoTrackKey` 按曲目记住的那份算。
    public var isMusicVideo: Bool? = nil
    /// 播放器说在放(或正要放),声音却还没走起来:加载、广告、缓冲卡住。这时 `playing` 是 false、位置停着,
    /// `LocalPlaybackSource` 据此把轮询留在播放中的节拍,声音一走起来就接上(这几种时候播放器不一定发系统通知,
    /// 按暂停档等 6 秒才看得到)。Kaset 的快照(`KasetPlayerInfo.snapshot`)、KKBOX 重发断档时(`MediaControlClient.republishHold`)、
    /// 洛雪开放 API 报在放而进度没走时(`withLXMusicClock`)
    /// 填。只换名字 / 时长的 `with…` 副本带它(`carryingExtras`),换位置的那几个不带;KKBOX 停住的那份经空档保持时
    /// 只少这个标记,位置照旧停着。
    public var isWaitingToPlay: Bool? = nil
    /// 正在换到下一首、新歌还没出声。这时 `playing` 是 true、位置停着:屏上照旧算在放,不闪一下「没在放」,也不往前走
    /// (`LocalPlaybackSource.holdPositionWhileChangingTrack`)。只有波点音乐填(`BodianTrackChange`)。哪些 `with…` 副本带它,同 `isWaitingToPlay`。
    public var isChangingTrack: Bool? = nil
    /// 跟随重发锚点的播放器(KKBOX)在放时,下一份锚点最晚该到的时刻(`MediaControlClient.republishHold`);`LocalPlaybackSource`
    /// 到点补查一次。哪些 `with…` 副本带它,同 `isWaitingToPlay`。
    public var republishDueBy: Date? = nil
    /// 播放器自己给的广告结论:true = 在放广告,false = 在放正片,nil = 说不上来(或者这个播放器不给)。
    /// Kaset 的快照(`KasetPlayerInfo.snapshot`)、Pear Desktop 的、Spotify 自己脚本那份(按 URI 类型,
    /// `MediaControlClient.fetchSpotifySnapshot`)填,喂给 `LocalPlaybackSource` 的「广告中」状态机。哪些 `with…` 副本带它,
    /// 同 `isWaitingToPlay`。
    public var isAd: Bool? = nil
    /// 在放的广告自己的时长与这一拍的进度(秒)。只有 Kaset 的快照在看内嵌网页判成广告时填(`KasetPlayerInfo.snapshot`):
    /// 它的广告跟接下来那首歌共用身份,`duration` 是那首歌的,倒计时要用这一份(`AdCountdown`)。哪些 `with…` 副本带它,
    /// 同 `isWaitingToPlay`。
    public var adDuration: Double? = nil
    public var adElapsed: Double? = nil
    /// 这一拍的位置来自精确的播放时钟:`LocalPlaybackSource` 把它跟网页探针的精确读数一样当真值,差过门槛就重锚。
    /// Kaset 的快照在用内嵌网页那份会话的时钟时填(`KasetPlayerInfo.snapshot`),洛雪开放 API 推的进度在走时填(`withLXMusicClock`)。哪些 `with…` 副本带它,同 `isWaitingToPlay`。
    public var positionIsPrecise: Bool? = nil
    /// 发布这份会话的进程号(media-control 的 `processIdentifier`)。只有 media-control 那条路在构造时填;哪些 `with…` 副本
    /// 带它,同 `isWaitingToPlay`。reAMP 按它找正在放的文件读标签(`PlayerTitleSplit`),放本机文件的流媒体客户端按它找开着的文件
    /// (`PlayerOpenFile`,没带时按 bundle id 找主进程)。
    public var processIdentifier: Int? = nil
    /// 系统会话这一条的标识(media-control 的 `contentItemIdentifier`):播放器每发布一次就换一个(MyGo 换歌、暂停、继续、
    /// 跳转都会换),同一次发布期间不变。media-control 主路在构造时填,按 bundle id 单问的那份由 helper 交回(键名就是这个);
    /// 哪些 `with…` 副本带它,同 `isWaitingToPlay`。
    /// MyGo 按它判要不要重找开着的文件(`PlayerOpenFile.mygoLookUpKey`)。
    public var nowPlayingItemID: String? = nil
    /// 系统会话报的媒体类型(media-control 的 `mediaType`,如 `kMRMediaRemoteNowPlayingInfoTypeVideo`)。media-control 主路在构造时填,
    /// 按 bundle id 单问的那份由 helper 交回(键名就是这个);哪些 `with…` 副本带它,同 `isWaitingToPlay`。IINA 按它分视频(`IINAPlayerInfo`)。
    public var mediaType: String? = nil

    public var trackKey: String { Self.trackKey(artist: artist, title: title) }

    /// 曲目身份——判「换歌了没有」和「这份封面属于哪一首」都用它，两处必须同一把尺子。
    ///
    /// 通常就等于 `trackKey`。但**署名不可信的播放器**（酷狗 3.3.2 拿当前这句歌词冒充
    /// artist）要把署名整个剔出去：真署名由引擎单向发布，而它 5 秒一拍、还要读
    /// 播放器自己的 plist 才出得来，比 App 的轮询慢一截 —— 换歌头几秒 App 只拿得到脏署名。
    /// 让它参与身份，一首歌里身份就会抖三四次（实测「锁 (R&B版)」一首歌内
    /// `track changed` 触发 4 次：正确 → 版权声明行 → 歌词行 → 正确），而封面取图的完成
    /// 回调正是拿身份核对的（`guard expectedKey == self.lastKey`），每次都被丢掉 ——
    /// 表现就是这个播放器**永远没有封面**，而且日志里一个字都没有。
    ///
    /// **不要拿时长补进来**当区分度：换歌那一拍载荷里常常还没有 duration（实测
    /// `dur=None` 能持续好几拍），补上它等于又引入一次身份变化，白费。代价是同名不同歌
    /// 会撞（张学友和李佳薇都有《甲乙丙丁》）——要连着播两首同名的才撞得上，撞上的后果是
    /// 歌词没跟着刷新，比没有封面轻。
    /// 委托给封面核对用的**同一个**函数，两边是同一把尺子这件事因此是结构上的，
    /// 不是靠两处各写一遍、指望它们保持一致。
    public var identityKey: String {
        PlayerArtistFix.correctedTrackKey(bundle: bundleIdentifier, artist: artist, title: title)
    }

    // 抽成静态函数是给封面取图那条路复用的:fetchArtwork() 的返回里要带上"这份封面
    // 属于哪首歌"(用 get --now 载荷里自己的 artist/title 算),LocalPlaybackSource
    // 拿它跟当前曲目的 trackKey 比对,推导方式必须跟这里逐字符一致,不能各写一份。
    public static func trackKey(artist: String?, title: String?) -> String {
        "\(artist ?? "")|\(title ?? "")"
    }

    /// 回放测试造快照用(逐字段的 memberwise init 是 internal 的)。
    public static func forReplay(
        title: String?, artist: String?, album: String? = nil, duration: Double?, elapsedTime: Double?,
        playing: Bool?, playbackRate: Double? = 1, bundleIdentifier: String?, anchorElapsedTime: Double?,
        isRadio: Bool? = nil, capturedAt: Date? = nil, positionIsPrecise: Bool? = nil
    ) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: duration,
            elapsedTime: elapsedTime, playing: playing, playbackRate: playbackRate,
            isMusicApp: true, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: anchorElapsedTime, isRadio: isRadio, capturedAt: capturedAt,
            positionIsPrecise: positionIsPrecise)
    }

    /// 换掉位置和读数时刻的副本。唯一的用处是切歌间隙保持(`PlayerGapHold`):那几秒交回的是上一首的最后一份快照,
    /// 位置要外推到此刻。写成显式方法而不是就地用合成的 memberwise init,理由同 `withAlbum`。
    public func withElapsed(_ newElapsed: Double?, capturedAt newCapturedAt: Date) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: duration,
            elapsedTime: newElapsed, playing: playing, playbackRate: playbackRate,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: anchorElapsedTime, isRadio: isRadio, capturedAt: newCapturedAt)
    }

    /// 位置和锚点各换成给定值的副本。用处是焦点回退问到的 Cog 放网络流(`MediaControlClient.cogProbedSnapshot`):两者都按
    /// 这一首的标题换上来时起算,跟主路径就地构造出的形状一致。写成显式方法,理由同 `withAlbum`。
    public func withElapsed(_ newElapsed: Double?, anchor newAnchor: Double?, capturedAt newCapturedAt: Date) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: duration,
            elapsedTime: newElapsed, playing: playing, playbackRate: playbackRate,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: newAnchor, isRadio: isRadio, capturedAt: newCapturedAt)
    }

    /// 换成网络电台里这一首的副本:歌名换成电台流里的标题,歌手、专辑、时长清空,位置是这个标题换上来之后过了多久。
    /// 用处是 VOX 放网络电台(`VoxPlayerInfo.radioSnapshot`),之后由 `PlayerTitleSplit` 拆歌手、排延迟线。写成显式方法,
    /// 理由同 `withAlbum`。
    public func withStreamTrack(title newTitle: String, elapsed: Double?, capturedAt newCapturedAt: Date) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: newTitle, artist: "", album: "", duration: nil,
            elapsedTime: elapsed, playing: playing, playbackRate: playbackRate,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: nil, isRadio: isRadio, capturedAt: newCapturedAt)
    }

    /// 换掉速度和位置的副本(读数时刻不变)。唯一的用处是洛雪、any-listen 播放中途改速度(`LocalPlaybackSource.configRateCorrected`)。
    /// 写成显式方法,理由同 `withAlbum`。
    public func withPlaybackRate(_ newRate: Double, elapsed newElapsed: Double) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: duration,
            elapsedTime: newElapsed, playing: playing, playbackRate: newRate,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: anchorElapsedTime, isRadio: isRadio, capturedAt: capturedAt)
    }

    /// 位置、速度换成洛雪开放 API 推来的那份的副本(`LocalPlaybackSource.lxMusicOpenAPISnapshot`;Pine Player 焦点回退那份停在开播
    /// 第一份锚点上时也用它报在加载,`MediaControlClient.pineProbedSnapshot`):没有锚点,在放时标精确;
    /// `playing` 是这一拍算不算在放;`waiting` 为真时(报在放、声音还没走起来)按没在放、等着出声处理。写成显式方法,理由同 `withAlbum`。
    public func withLXMusicClock(position: Double, playing: Bool, rate: Double, waiting: Bool) -> MediaControlSnapshot {
        let advancing = playing && !waiting
        return MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: duration,
            elapsedTime: position, playing: advancing, playbackRate: advancing ? rate : 0,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: nil, isRadio: isRadio, capturedAt: capturedAt,
            isWaitingToPlay: playing && waiting ? true : nil, positionIsPrecise: advancing ? true : nil)
    }

    /// 停在 `position` 的副本。唯一的用处是播放器暂停中收到跳转、自己放起来又被停回去的那一截(`LocalPlaybackSource.holdingPausedSeek`)。
    /// 写成显式方法,理由同 `withAlbum`。
    public func paused(at position: Double) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: duration,
            elapsedTime: position, playing: false, playbackRate: 0,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: anchorElapsedTime, isRadio: isRadio, capturedAt: capturedAt)
            .carryingExtras(from: self)
    }

    /// 正在换歌的副本:算在放、位置停在原处(见 `isChangingTrack`)。写成显式方法,理由同 `withAlbum`。
    public func changingTrack() -> MediaControlSnapshot {
        var out = MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: duration,
            elapsedTime: elapsedTime, playing: true, playbackRate: 0,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: anchorElapsedTime, isRadio: isRadio, capturedAt: capturedAt)
            .carryingExtras(from: self)
        out.isWaitingToPlay = nil
        out.isChangingTrack = true
        return out
    }

    /// 当成在放、换掉位置和读数时刻的副本。唯一的用处是会话在放时被撤掉的那段保持(`PlayerGapHold.shouldHoldWhileOutputting`):
    /// 上一份快照可能还是开播前暂停着登记的那一份,而它这时已经在出声。写成显式方法,理由同 `withAlbum`。
    public func playing(atElapsed newElapsed: Double?, capturedAt newCapturedAt: Date) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: duration,
            elapsedTime: newElapsed, playing: true, playbackRate: (playbackRate ?? 0) > 0 ? playbackRate : 1,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: anchorElapsedTime, isRadio: isRadio, capturedAt: newCapturedAt)
    }

    /// 位置与锚点都换成播放器自己那块表的副本。用处是焦点回退问到的 Amazon Music(它不报进度,位置按日志重放,
    /// 见 `MediaControlClient.amazonMusicReading`)和 VOX(播放中不报位置,按开播时刻起算,见 `VoxPlayerInfo.probedSnapshot`),
    /// 跟主路径就地构造出的形状一致。`rate` 不给就沿用原来的速率(foobar2000 变速时给量出来的速度);`keepsAnchor` 为真时锚点留原值、只换
    /// 位置(foobar2000 只变速、没取余时,同主路径)。写成显式方法,理由同 `withAlbum`。
    public func withPlayerClock(_ position: Double, capturedAt newCapturedAt: Date, rate: Double? = nil,
                                keepsAnchor: Bool = false) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: duration,
            elapsedTime: position, playing: playing, playbackRate: rate ?? playbackRate,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: keepsAnchor ? anchorElapsedTime : position, isRadio: isRadio, capturedAt: newCapturedAt)
    }

    /// 换掉专辑名的副本。唯一的用处是给 YouTube Music **每条队列第一首**
    /// 补上专辑名 —— 那些歌 MediaSession 里的 album 是空的,但页面上有,见
    /// `YouTubeMusicAdProbe.albumPatch`。
    ///
    /// 写成显式方法而不是就地用合成的 memberwise init:字段有十个,memberwise 调用点
    /// 长得看不出"只改了一个字段",而且以后加字段时那种调用点会静默漏改。
    public func withAlbum(_ newAlbum: String) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: title, artist: artist, album: newAlbum, duration: duration,
            elapsedTime: elapsedTime, playing: playing, playbackRate: playbackRate,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: anchorElapsedTime, isRadio: isRadio, capturedAt: capturedAt)
            .carryingExtras(from: self)
    }

    /// 换掉署名的副本。唯一的用处是酷狗 3.3.2 把**当前这一句歌词**发布成 artist —— 真署名
    /// 由引擎从播放器自己的容器里读出来发布,App 读那条通道换回去,见 `PlayerArtistFix`。
    /// 两边必须换成同一个值,否则歌词缓存的 key 对不上。
    /// 写成显式方法而不是就地用合成的 memberwise init,理由同 `withAlbum`。
    public func withArtist(_ newArtist: String) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: title, artist: newArtist, album: album, duration: duration,
            elapsedTime: elapsedTime, playing: playing, playbackRate: playbackRate,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: anchorElapsedTime, isRadio: isRadio, capturedAt: capturedAt)
            .carryingExtras(from: self)
    }

    /// 换掉曲名的副本。唯一的用处是信任进来的其他播放器把歌词写进 artist、把「歌名 - 歌手」
    /// 整串写进 title —— 引擎拆出真曲名发布,App 读 `PlayerArtistFix` 换成同一个。
    /// 写成显式方法而不是就地用合成的 memberwise init,理由同 `withAlbum`。
    public func withTitle(_ newTitle: String) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: newTitle, artist: artist, album: album, duration: duration,
            elapsedTime: elapsedTime, playing: playing, playbackRate: playbackRate,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: anchorElapsedTime, isRadio: isRadio, capturedAt: capturedAt)
            .carryingExtras(from: self)
    }

    /// 换掉时长的副本。两处用:
    /// - 电台:系统报的 `duration` 是**整档节目**的(实测 3390.122s),而位置已经换成单曲口径,分母不跟着换就会
    ///   显示成「2:29 / 56:30」。真曲长由引擎从 Apple 目录查到、写进歌词缓存,App 在 `LocalPlaybackSource.apply`
    ///   里读出来替换。
    /// - Apple Music 的 AppleScript 快照没有时长时,补上 media-control 报的同一首的时长(`MediaControlClient.fillingMissingAppleDuration`)。
    ///   那份快照带着 `isMusicVideo`,丢了 MV 会被当成音轨。
    /// 写成显式方法而不是就地用合成的 memberwise init,理由同 `withAlbum`。
    public func withDuration(_ newDuration: Double) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: newDuration,
            elapsedTime: elapsedTime, playing: playing, playbackRate: playbackRate,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: anchorElapsedTime, isRadio: isRadio, capturedAt: capturedAt)
            .carryingExtras(from: self)
    }

    public func withSingleFileAlbumTrack(
        title: String, artist: String, album: String, durationMs: Int64, startMs: Int64
    ) -> MediaControlSnapshot {
        let start = Double(startMs) / 1000
        return MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: Double(durationMs) / 1000,
            elapsedTime: elapsedTime.map { max(0, $0 - start) }, playing: playing, playbackRate: playbackRate,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: anchorElapsedTime.map { max(0, $0 - start) },
            isRadio: isRadio, capturedAt: capturedAt)
            .carryingExtras(from: self)
    }

    public func withSingleFileAlbumParentElapsed(_ position: Double, capturedAt: Date) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: duration,
            elapsedTime: position, playing: playing, playbackRate: playbackRate,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: position, isRadio: isRadio, capturedAt: capturedAt)
            .carryingExtras(from: self)
    }

    /// 汽水非会员试听换回原曲口径的副本:时长换成整首,位置与原始锚点都加上试听段起点。
    /// 唯一的用处是 `PlayerPreviewFix`。写成显式方法而不是就地用合成的 memberwise init,理由同 `withAlbum`。
    public func withPreviewOffset(start: Double, fullDuration: Double) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: fullDuration,
            elapsedTime: elapsedTime.map { $0 + start }, playing: playing, playbackRate: playbackRate,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: anchorElapsedTime.map { $0 + start }, isRadio: isRadio, capturedAt: capturedAt)
            .carryingExtras(from: self)
    }

    /// 标成电台、位置和锚点原样保留。给「系统报单曲位置」的那种台用(RadioTrackClock.State.perTrack),
    /// 那种台的位置以系统 / AppleScript 读数为准,不换成单曲表。
    public func markedRadio() -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: duration,
            elapsedTime: elapsedTime, playing: playing, playbackRate: playbackRate,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: anchorElapsedTime, isRadio: true, capturedAt: capturedAt)
    }

    /// 换成电台口径的副本。位置**和锚点**都换成 `RadioTrackClock` 那块按曲目边界
    /// 起的单曲表,并置上 `isRadio` —— 走 media-control 的路径在
    /// `MediaControlClient.fetchRawMediaControlSnapshot` 里就地构造出同样的形状,这个方法是给
    /// 「只勾了 Apple Music」那条纯 AppleScript 路径补的(见
    /// `MediaControlClient.radioAwareAppleMusicSnapshot`)。锚点跟着换的理由与那边逐字相同:
    /// 留着原始值会让下游"锚点是不是开播那个"的判定按整档节目的钟去解读,自相矛盾。
    ///
    /// `duration` **原样不动**:系统那份报的是整档节目(实测 3390.122s),但置 nil 会让
    /// `LocalPlaybackSource.apply` 建不起进度锚点、整档节目都没有歌词(真踩过)。
    /// 真曲长由引擎从 Apple 目录查到写进歌词缓存,App 在 apply 里读出来替换。
    /// 写成显式方法而不是就地用合成的 memberwise init,理由同 `withAlbum`。
    public func withRadio(position: Double) -> MediaControlSnapshot {
        MediaControlSnapshot(
            title: title, artist: artist, album: album, duration: duration,
            elapsedTime: position, playing: playing, playbackRate: playbackRate,
            isMusicApp: isMusicApp, bundleIdentifier: bundleIdentifier,
            anchorElapsedTime: position, isRadio: true, capturedAt: capturedAt)
    }

    /// 把 `capturedAt` 之后那些附加字段从 `source` 原样带过来。只换歌名 / 歌手 / 专辑 / 时长 / 试听段的副本都经过它:
    /// 构造器不收这些字段,漏带一个就在下游静默丢掉(进程号、媒体类型、等出声、广告状态)。加附加字段时这里同步加,
    /// selftest 按字段总数守着(`PlayerIdentityTests` 的「名字副本带全附加字段」)。见 02 章决策 321。
    private func carryingExtras(from source: MediaControlSnapshot) -> MediaControlSnapshot {
        var out = self
        out.isMusicVideo = source.isMusicVideo
        out.isWaitingToPlay = source.isWaitingToPlay
        out.isChangingTrack = source.isChangingTrack
        out.republishDueBy = source.republishDueBy
        out.isAd = source.isAd
        out.adDuration = source.adDuration
        out.adElapsed = source.adElapsed
        out.positionIsPrecise = source.positionIsPrecise
        out.processIdentifier = source.processIdentifier
        out.nowPlayingItemID = source.nowPlayingItemID
        out.mediaType = source.mediaType
        return out
    }
}
