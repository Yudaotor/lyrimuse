import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

// 读引擎自己维护的那份磁盘缓存(lyrimuse-engine/enrich.go 的 enrichEntry,路径由 lyrimuse-engine/main.go 拼出来)。
// key 是"歌手|歌名|专辑"(跟引擎 enrichKey 的拼法一致),value 里已经有解析好的歌词 —— 本地数据源靠这个拿歌词,
// 不用在 Swift 里重新实现一遍各歌词源的匹配逻辑。
/// 条目里 `lyrics_decision` 只解这几个字段,见 `EnrichCacheEntry.decisionSongDurationSecs`、`missReason`。
private struct EnrichDecisionFields: Decodable {
    let songDurationSecs: Double?
    let sourcesReached: Bool?
    /// `sources_responded` 里有没有源。只看空不空,不把源名解出来:几万条条目每条都要过一遍。
    let anyResponded: Bool

    enum CodingKeys: String, CodingKey {
        case songDurationSecs = "song_duration_secs", sourcesReached = "sources_reached", sourcesResponded = "sources_responded"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        songDurationSecs = try c.decodeIfPresent(Double.self, forKey: .songDurationSecs)
        sourcesReached = try? c.decodeIfPresent(Bool.self, forKey: .sourcesReached)
        anyResponded = (try? c.nestedUnkeyedContainer(forKey: .sourcesResponded))?.isAtEnd == false
    }
}

/// 是类不是结构体:字典槽位里只放指针,不按每条近 800 字节给空槽占位(见 15 章决策 24)。
public final class EnrichCacheEntry: Decodable, Sendable {
    /// 主歌词。精简条目(带 `body_crc`)不解它,正文小文件里有同一份,用到时去读;不带 `body_crc` 的完整条目
    /// (老格式、正在播放快照)照旧解。见 15 章决策 24。
    let lyrics: String?
    /// 有没有主歌词。精简条目按 `lyrics` 这个键在不在判:引擎写它是 omitempty,在就非空(selftest 钉着)。
    public let hasLyrics: Bool
    var lyricsTr: String? { rare?.lyricsTr }
    var lyricsRoma: String? { rare?.lyricsRoma }
    var lyricsYRC: String? { rare?.lyricsYRC }
    /// 背景人声轨(引擎 enrichEntry.LyricsBG,YRC 语法,每行行头是所属主句的起止)。
    var lyricsBG: String? { rare?.lyricsBG }
    /// Apple 给的词曲作者名单(引擎 enrichEntry.LyricsSongwriters),不在正文小文件里。
    let lyricsSongwriters: [String]?
    /// 按播放器(bundle id)记的它自家平台那份(引擎 enrichEntry.PlayerLyrics),见 PlayerLyricsVersion。不在正文小文件里。
    var playerLyrics: [String: PlayerLyricsVersion]? { rare?.playerLyrics }
    /// 从别的源借来的假名标注(引擎 enrichEntry.LyricsKana,一行 `[kana:]` 加借到的那些正文行),正文自己不带
    /// `[kana:]` 时读音按它标,见 KanaAnnotation.parse(lrc:donor:)。不在正文小文件里。
    var lyricsKana: String? { rare?.lyricsKana }
    /// 用户在歌词管理里手改的假名标注(引擎 enrichEntry.LyricsKanaUser),逐行盖在 lyricsKana / 正文自带的上面。不在正文小文件里。
    var lyricsKanaUser: String? { rare?.lyricsKanaUser }
    /// 用户手改过的那几句罗马音的指纹(引擎 enrichEntry.LyricsRomaUser),见 `UserReading.userLines`。
    var lyricsRomaUser: String? { rare?.lyricsRomaUser }
    let lyricsSource: String?
    /// 这份歌词在源网站上的页面(引擎 `lyrics_source_url`,只有 `LyricsSourceLink.pageHosts` 里的源给),来源处的链接用。
    var lyricsSourceURL: String? { rare?.lyricsSourceURL }
    /// 主歌词、纯文本兜底要跟着显示的出处(引擎 `lyrics_credit`、`plain_lyrics_credit`),见 `LyricsCredit`。
    var lyricsCredit: LyricsCredit? { rare?.lyricsCredit }
    var plainLyricsCredit: LyricsCredit? { rare?.plainLyricsCredit }
    /// 主歌词那份的正文从哪来(引擎 `lyrics_origin`):`local` 读自本机、`net` 联网取的,没有 = 不知道。只给遥测用。
    let lyricsOrigin: String?
    let coverSource: String?
    // 引擎解析出的封面地址(网易云/QQ/Apple)。桌面这边原来只读歌词字段,封面一直
    // 没人用 —— 直到「最近播放」列表需要一个 Last.fm 之外的兜底,见 coverURL(artist:...)。
    public let coverURL: String?
    /// 这张**专辑**的 Apple Music 动态封面(motion artwork)master m3u8,由引擎的
    /// motioncover.go 查出来、并且已经过图像校验(首帧比对或专辑身份核验,见 `decideMotionCover`)。
    /// 空 = 没有 / 核对没过。选档、下载、播放在 `MotionCoverManifest` / `MotionCoverStore` /
    /// `MotionCoverLayer`。
    let motionCoverURL: String?
    // Spotify Canvas 短片地址(引擎从 Spotify 本机缓存读的,lyrimuse-engine/spotifycanvas.go)。只喂 `spotifyCanvas(artist:title:album:)`。
    var spotifyCanvasURL: String? { rare?.spotifyCanvasURL }
    /// 同一份资源的静态首帧模板(尾部 `{w}x{h}bb.{f}`)。动态封面还没下好时先铺它;它本身也是
    /// 一张按专辑 ID 精确定位的高清静态图(实测 3840²),比按歌名匹配来的更权威。
    let motionPreviewURL: String?
    /// 引擎是靠**专辑身份核验**放行这段动画的(这条的封面就是 Apple 那张专辑的官方封面,
    /// 只是动画首帧长得不一样)。App 侧据此跳过中段帧终审,理由见 `PlaybackCoordinator.refreshMotionCover`。
    var motionCoverIdentityVerified: Bool? { rare?.motionCoverIdentityVerified }
    /// 引擎核上面这组动态封面结论时对照的那张封面(引擎 enrichEntry.MotionCoverFor)。跟这一条现在的 `coverURL` 不一样就是
    /// 封面后来换过,结论不用,见 `EnrichCacheReader.motionCoverCurrent`。
    public let motionCoverFor: String?
    // 这张封面在**来源平台上属于哪张专辑**(lyrimuse-engine/enrich.go 的 e.CoverAlbum,
    // 落盘)。Swift 侧解码——「最近记录」需要区分"缓存里有图"
    // 和"缓存里这张图确实属于这行的专辑":后者才有资格纠正 Last.fm 自带图,见
    // albumVerifiedCoverURL。
    let coverAlbum: String?
    // 联网查过了、至少一个源(目前是 lrclib)明确说这首歌是纯音乐——跟"lyrics 是空的"
    // 要分开看,后者也可能是"还没解析完"或者"所有源都没查到"这类更含糊的情况。见
    // lyrimuse-engine/enrich.go 的 enrichEntry.Instrumental 定义处的注释。
    let instrumental: Bool?
    // 这条记录的**解析时刻**(Unix 秒)。>0 就代表"联网解析已经完整跑完一轮"——
    // 引擎一轮搜索结束时才写它,而且找不到歌词时**同样会写**一条只有 ts、
    // 没有 lyrics 的记录(在真实缓存里核实过确有这种条目)。
    //
    // 为什么不能用"查得到这个 key"当判据:外围字段补全那条路径(封面/各平台链接)也会
    // 写这个 key,但它刻意不动 ts(见 lyrimuse-engine/enrich.go 里 e.PeripheralTS 那段注释),
    // 于是"条目存在"可能只代表封面补好了、歌词还在查 —— 拿它当"搜完了"会让 UI 提前
    // 认输。ts 是那一轮搜索真正结束的凭据。
    let ts: Int64?
    // 各平台跳转目标。引擎早就把这几个落进缓存了,Swift 侧此前一个
    // 都没解码 —— 见 PlatformLinks 的头注。
    let appleMusicURL: String?
    let qqMusicURL: String?
    let neteaseURL: String?
    let qqAlbumMid: String?
    let qqSingerMid: String?
    // 汽水音乐歌曲页(引擎的 enrichEntry.SodaURL,用汽水放这首时按它本机数据里的曲目 id 拼的)。只喂 PlatformLinks.sodaSong。
    public var sodaURL: String? { rare?.sodaURL }
    // 酷狗网页歌曲页(引擎的 enrichEntry.KugouURL,用酷狗放这首时按它报的 mixId 找的)。只喂 PlatformLinks.kugouSong。
    var kugouURL: String? { rare?.kugouURL }
    // 酷我网页歌曲页(引擎的 enrichEntry.KuwoURL,用酷我放这首时按它记下的曲目 id 拼的)。只喂 PlatformLinks.kuwoSong。
    var kuwoURL: String? { rare?.kuwoURL }
    // 街声网页歌曲页(引擎的 enrichEntry.StreetVoiceURL,用街声放这首时从它的歌曲缓存里认出来的)。只喂 PlatformLinks.streetVoiceSong。
    var streetVoiceURL: String? { rare?.streetVoiceURL }
    // 各播放器报的这一首的曲目 id(引擎的 enrichEntry.PlayerSongIDs,键是 bundle id)。只用洛雪那一项,喂
    // PlatformLinks.lxMusicPlatform。
    var playerSongIDs: [String: String]? { rare?.playerSongIDs }
    /// 跟 `playerSongIDs` 成对:那一首所在的专辑 id,键同样是 bundle id(引擎 `enrichEntry.PlayerAlbumIDs`)。
    var playerAlbumIDs: [String: String]? { rare?.playerAlbumIDs }
    // 各播放器自己给这首记下的专辑 id、第一位歌手的 id(引擎的 enrichEntry.SodaAlbumID 那一组,见
    // lyrimuse-engine/playercatalog.go;YouTube Music 的跟专辑一起判,见 kasetalbum.go)。只喂 PlatformLinks 的专辑页、歌手页。
    var sodaAlbumID: String? { rare?.sodaAlbumID }
    var sodaArtistID: String? { rare?.sodaArtistID }
    var kkboxAlbumID: String? { rare?.kkboxAlbumID }
    var kkboxArtistID: String? { rare?.kkboxArtistID }
    var amazonAlbumASIN: String? { rare?.amazonAlbumASIN }
    var amazonArtistASIN: String? { rare?.amazonArtistASIN }
    var spotifyAlbumID: String? { rare?.spotifyAlbumID }
    var spotifyArtistID: String? { rare?.spotifyArtistID }
    var youtubeMusicAlbumID: String? { rare?.youtubeMusicAlbumID }
    var youtubeMusicArtistID: String? { rare?.youtubeMusicArtistID }
    // Spotify 真曲目 ID(lyrimuse-engine/spotifytrack.go,Spotify 原生播放换曲那一拍从 `spotify url` 留下的
    // 22 位 base62)。解码,只喂 PlatformLinks.spotifySong;缓存里另一个 spotify_url 是
    // 本地拼的搜索页兜底,刻意不读。
    var spotifyTrackID: String? { rare?.spotifyTrackID }
    // 这条录音的 ISRC(引擎的 enrichEntry.ISRCs,见 lyrimuse-engine/recordingisrc.go)。喂歌名别名推断(EnrichTitleAliases)
    // 和收听行点开 MusicBrainz 录音页(confidentISRC)。
    let isrcs: [String]?
    // 每个号的证据级别(引擎的 enrichEntry.ISRCLevels:player / verified / searched)。只喂 confidentISRC。
    let isrcLevels: [String: String]?
    // 所在歌曲实体的 id(引擎的 enrichEntry.Song,实体表全量重建时写)。喂实体别名表(SongEntityFamilies)和链接借用。
    let song: String?
    // 在实体里所在共享组的编号(引擎的 enrichEntry.SongShare,只比相等,0 号不写)。只喂链接借用(platformLinks(for:siblings:))。
    var songShare: Int? { rare?.songShare }
    // 这条写法的歌词是同一首歌哪条写法的手改同步来的(引擎的 enrichEntry.LyricsEntityOrigin)。只喂单曲偏移读穿的顺序
    // (offsetSiblings)。
    var lyricsEntityOrigin: String? { rare?.lyricsEntityOrigin }
    // KKBOX 歌曲页(引擎的 enrichEntry.KKBOXURL,用 KKBOX 放这首时从它缓存的单曲详情取的)。只喂 PlatformLinks.kkboxSong。
    public var kkboxURL: String? { rare?.kkboxURL }
    // Amazon Music 曲目页(引擎的 enrichEntry.AmazonURL,用 Amazon Music 放这首时从它日志里的 ASIN 拼的)。
    // 只喂 PlatformLinks.amazonSong。
    var amazonURL: String? { rare?.amazonURL }
    // YouTube Music 歌曲页(引擎的 enrichEntry.YouTubeMusicURL,用 Kaset、Pear Desktop、ytm-rs 放这首时按它报的 videoId 拼的)。
    // 只喂 PlatformLinks.youtubeMusicSong。
    var youtubeMusicURL: String? { rare?.youtubeMusicURL }
    // 各播放器自己给这首记下的封面地址(引擎的 enrichEntry.PlayerCovers,键是播放器 bundle id)。只喂 playerCoverURLs。
    var playerCovers: [String: String]? { rare?.playerCovers }
    // 设备封面在网上的同一张图(引擎的 enrichEntry.PublicCoverURL / PublicCoverFor):引擎换上设备封面时核对过跟远程那张是
    // 同一张图,记下远程地址和当时那张设备封面的地址。只喂 validPublicCover。
    var publicCoverURL: String? { rare?.publicCoverURL }
    var publicCoverFor: String? { rare?.publicCoverFor }
    // YouTube Music 给这首的音轨版本登记的专辑(引擎的 enrichEntry.YouTubeMusicAlbum,用 Kaset 放这首时存的)。
    // 只喂界面专辑位(LocalPlaybackSource.youtubeMusicAlbum)。
    var youtubeMusicAlbum: String? { rare?.youtubeMusicAlbum }
    // 用 Kaset 放的这一版是 MV 版本(引擎的 enrichEntry.YouTubeMusicMV),界面专辑位写「MV」。
    var youtubeMusicMV: Bool? { rare?.youtubeMusicMV }
    // 播放器把这一首记成有声内容(引擎的 enrichEntry.PlayerSpoken,酷狗听书、酷我和波点的说话类内容)。只喂 kugouSpokenVerdict、kuwoSpokenVerdict、bodianSpokenVerdict。
    var playerSpoken: Bool? { rare?.playerSpoken }
    // 这首歌的语种真值(lyrimuse-engine/enrich.go 的 enrichEntry.SongLanguage,取值
    // "yue"=粤语/"cmn"=普通话/空=没判出来),给粤拼罗马音开关用——光看歌词文字认不出
    // 粤语和普通话(汉字一样),得靠引擎那边已经判出来的这个字段。
    // 才第一次被 Swift 侧读取,此前完全没人解码它。
    let songLanguage: String?
    /// 播放器没报歌手时,引擎按「歌名 + 时长」认出来的歌手和专辑(lyrimuse-engine/inferredidentity.go)。只给界面显示用。
    var inferredArtist: String? { rare?.inferredArtist }
    var inferredAlbum: String? { rare?.inferredAlbum }
    // plainLyrics:才被读取——"搜索候选歌词"弹窗采纳一条"仅纯文本"候选时
    // (见 lyrimuse target 的 EnrichCacheStore.savePlainTextEdit)写的独立字段,跟 lyrics
    // 不是一回事:这个没有时间戳,只给"歌词窗口"当静态兜底用。引擎侧
    // enrichEntry.PlainLyrics 头注解释了为什么必须分开存。
    var plainLyrics: String? { rare?.plainLyrics }
    /// `plainLyrics` 来自哪个源(引擎 enrichEntry.PlainLyricsSource),不在正文小文件里。
    var plainLyricsSource: String? { rare?.plainLyricsSource }
    // 播放器报的时长(秒,lyrimuse-engine/enrich.go 的 DurationSecs)。电台条目由引擎换成 Apple 目录查到的真实曲长
    // (radioduration.go,电台进度条的分母读它,见 trackDurationSecs)。也给「英文歌名 → 中文歌名」的本机别名推断当
    // 第二道闸(见 EnrichTitleAliases)。
    let durationSecs: Double?
    // 所配歌词候选在来源上的时长(秒,引擎的 ResolvedDurationSecs)。跟 durationSecs 差得远说明这条配到了别的歌的词,
    // 别名推断的 E2 路径据此判歌词可不可信。
    let resolvedDurationSecs: Double?
    // 歌词判决记下的歌曲时长(引擎 lyrics_decision.song_duration_secs,胜出那份歌词在来源上对应的那首歌)。只给没有任何
    // 时长的电台流当进度条分母的退路(trackDurationSecs 的 `allowsLyricsMatch`)。
    let decisionSongDurationSecs: Double?
    // 没有主歌词时,最近一轮没找到的原因(EnrichSourcePresence.missReason);有歌词、判不出为 nil。只喂遥测。
    let missReason: TelemetryLyricsMiss?
    // 这一轮解析里因为源级熔断被跳过的歌词源(引擎的 LyricsSourcesSkipped),以及
    // "一条歌词都没有"这条自愈路径已经补搜过几次(LyricsFillCount)。解码,
    // 只服务 EnrichCacheLyrics.searchIncomplete 一件事,见那个字段的头注。
    let lyricsSourcesSkipped: [String]?
    let lyricsFillCount: Int?
    // 只出现在引擎给 App 的精简索引里:五个正文字段的校验值(引擎 enrichindex.go)。索引条目
    // 没有逐字 / 罗马音 / 译文 / 纯文本采纳,`lookup` 按这个值去读这首的正文小文件、对上了才用。
    let bodyCRC: UInt32?
    // 宽松匹配挑胜者用的三样(跟引擎 `betterEnrichEntry` 同一套排序):人工修正过没有、歌词打分、
    // 精简条目的正文位图(看有没有逐字)。
    var manualLyrics: Bool? { rare?.manualLyrics }
    let lyricsScore: Int?
    let bodyFields: Int?
    // 手动采纳时写下的正文指纹(引擎 manual_pick_sha),「当前使用」挂手动选定标记用(ManualPickLock.mark)。
    var manualPickSHA: String? { rare?.manualPickSHA }

    /// 只有少数条目才有的字段放在这里,一个都没有的条目不建(整库几万条常驻,每个空的可选字符串也占 16 字节)。
    /// 往这里加字段时 `keys` 要一起加,漏了的字段在没有别的稀有字段时读出来是 nil。见 15 章决策 222。
    private final class Rare: Sendable {
        let lyricsTr: String?
        let lyricsRoma: String?
        let lyricsYRC: String?
        let lyricsBG: String?
        let playerLyrics: [String: PlayerLyricsVersion]?
        let lyricsKana: String?
        let lyricsKanaUser: String?
        let lyricsRomaUser: String?
        let lyricsSourceURL: String?
        let lyricsCredit: LyricsCredit?
        let plainLyricsCredit: LyricsCredit?
        let spotifyCanvasURL: String?
        let motionCoverIdentityVerified: Bool?
        let sodaURL: String?
        let kugouURL: String?
        let kuwoURL: String?
        let streetVoiceURL: String?
        let playerSongIDs: [String: String]?
        let playerAlbumIDs: [String: String]?
        let sodaAlbumID: String?
        let sodaArtistID: String?
        let kkboxAlbumID: String?
        let kkboxArtistID: String?
        let amazonAlbumASIN: String?
        let amazonArtistASIN: String?
        let spotifyAlbumID: String?
        let spotifyArtistID: String?
        let youtubeMusicAlbumID: String?
        let youtubeMusicArtistID: String?
        let spotifyTrackID: String?
        let songShare: Int?
        let lyricsEntityOrigin: String?
        let kkboxURL: String?
        let amazonURL: String?
        let youtubeMusicURL: String?
        let playerCovers: [String: String]?
        let publicCoverURL: String?
        let publicCoverFor: String?
        let youtubeMusicAlbum: String?
        let youtubeMusicMV: Bool?
        let playerSpoken: Bool?
        let inferredArtist: String?
        let inferredAlbum: String?
        let plainLyrics: String?
        let plainLyricsSource: String?
        let manualLyrics: Bool?
        let manualPickSHA: String?

        /// 记录里的顺序就是字段声明的顺序,跟 `init(record:)` 一处改两处都要改。
        func write(_ w: inout RecordWriter) {
            w.put(lyricsTr)
            w.put(lyricsRoma)
            w.put(lyricsYRC)
            w.put(lyricsBG)
            PlayerLyricsVersion.write(playerLyrics, &w)
            w.put(lyricsKana)
            w.put(lyricsKanaUser)
            w.put(lyricsRomaUser)
            w.put(lyricsSourceURL)
            LyricsCredit.write(lyricsCredit, &w)
            LyricsCredit.write(plainLyricsCredit, &w)
            w.put(spotifyCanvasURL)
            w.put(motionCoverIdentityVerified)
            w.put(sodaURL)
            w.put(kugouURL)
            w.put(kuwoURL)
            w.put(streetVoiceURL)
            w.put(playerSongIDs)
            w.put(playerAlbumIDs)
            w.put(sodaAlbumID)
            w.put(sodaArtistID)
            w.put(kkboxAlbumID)
            w.put(kkboxArtistID)
            w.put(amazonAlbumASIN)
            w.put(amazonArtistASIN)
            w.put(spotifyAlbumID)
            w.put(spotifyArtistID)
            w.put(youtubeMusicAlbumID)
            w.put(youtubeMusicArtistID)
            w.put(spotifyTrackID)
            w.put(songShare)
            w.put(lyricsEntityOrigin)
            w.put(kkboxURL)
            w.put(amazonURL)
            w.put(youtubeMusicURL)
            w.put(playerCovers)
            w.put(publicCoverURL)
            w.put(publicCoverFor)
            w.put(youtubeMusicAlbum)
            w.put(youtubeMusicMV)
            w.put(playerSpoken)
            w.put(inferredArtist)
            w.put(inferredAlbum)
            w.put(plainLyrics)
            w.put(plainLyricsSource)
            w.put(manualLyrics)
            w.put(manualPickSHA)
        }

        init(record r: inout RecordReader) {
            lyricsTr = r.optionalString()
            lyricsRoma = r.optionalString()
            lyricsYRC = r.optionalString()
            lyricsBG = r.optionalString()
            playerLyrics = PlayerLyricsVersion.read(&r)
            lyricsKana = r.optionalString()
            lyricsKanaUser = r.optionalString()
            lyricsRomaUser = r.optionalString()
            lyricsSourceURL = r.optionalString()
            lyricsCredit = LyricsCredit.read(&r)
            plainLyricsCredit = LyricsCredit.read(&r)
            spotifyCanvasURL = r.optionalString()
            motionCoverIdentityVerified = r.optionalBool()
            sodaURL = r.optionalString()
            kugouURL = r.optionalString()
            kuwoURL = r.optionalString()
            streetVoiceURL = r.optionalString()
            playerSongIDs = r.pairs()
            playerAlbumIDs = r.pairs()
            sodaAlbumID = r.optionalString()
            sodaArtistID = r.optionalString()
            kkboxAlbumID = r.optionalString()
            kkboxArtistID = r.optionalString()
            amazonAlbumASIN = r.optionalString()
            amazonArtistASIN = r.optionalString()
            spotifyAlbumID = r.optionalString()
            spotifyArtistID = r.optionalString()
            youtubeMusicAlbumID = r.optionalString()
            youtubeMusicArtistID = r.optionalString()
            spotifyTrackID = r.optionalString()
            songShare = r.int()
            lyricsEntityOrigin = r.optionalString()
            kkboxURL = r.optionalString()
            amazonURL = r.optionalString()
            youtubeMusicURL = r.optionalString()
            playerCovers = r.pairs()
            publicCoverURL = r.optionalString()
            publicCoverFor = r.optionalString()
            youtubeMusicAlbum = r.optionalString()
            youtubeMusicMV = r.optionalBool()
            playerSpoken = r.optionalBool()
            inferredArtist = r.optionalString()
            inferredAlbum = r.optionalString()
            plainLyrics = r.optionalString()
            plainLyricsSource = r.optionalString()
            manualLyrics = r.optionalBool()
            manualPickSHA = r.optionalString()
        }

        static let keys: [CodingKeys] = [
            .lyricsTr, .lyricsRoma, .lyricsYRC, .lyricsBG, .playerLyrics, .lyricsKana, .lyricsKanaUser, .lyricsRomaUser,
            .lyricsSourceURL, .lyricsCredit, .plainLyricsCredit, .spotifyCanvasURL, .motionCoverIdentityVerified, .sodaURL,
            .kugouURL, .kuwoURL, .streetVoiceURL, .playerSongIDs, .playerAlbumIDs, .sodaAlbumID, .sodaArtistID, .kkboxAlbumID,
            .kkboxArtistID, .amazonAlbumASIN, .amazonArtistASIN, .spotifyAlbumID, .spotifyArtistID, .youtubeMusicAlbumID,
            .youtubeMusicArtistID, .spotifyTrackID, .songShare, .lyricsEntityOrigin, .kkboxURL, .amazonURL, .youtubeMusicURL,
            .playerCovers, .publicCoverURL, .publicCoverFor, .youtubeMusicAlbum, .youtubeMusicMV, .playerSpoken, .inferredArtist,
            .inferredAlbum, .plainLyrics, .plainLyricsSource, .manualLyrics, .manualPickSHA
        ]

        init(_ c: KeyedDecodingContainer<CodingKeys>) throws {
            lyricsTr = try c.decodeIfPresent(String.self, forKey: .lyricsTr)
            lyricsRoma = try c.decodeIfPresent(String.self, forKey: .lyricsRoma)
            lyricsYRC = try c.decodeIfPresent(String.self, forKey: .lyricsYRC)
            lyricsBG = try c.decodeIfPresent(String.self, forKey: .lyricsBG)
            playerLyrics = try? c.decodeIfPresent([String: PlayerLyricsVersion].self, forKey: .playerLyrics)
            lyricsKana = try c.decodeIfPresent(String.self, forKey: .lyricsKana)
            lyricsKanaUser = try? c.decodeIfPresent(String.self, forKey: .lyricsKanaUser)
            lyricsRomaUser = try? c.decodeIfPresent(String.self, forKey: .lyricsRomaUser)
            lyricsSourceURL = try? c.decodeIfPresent(String.self, forKey: .lyricsSourceURL)
            lyricsCredit = try? c.decodeIfPresent(LyricsCredit.self, forKey: .lyricsCredit)
            plainLyricsCredit = try? c.decodeIfPresent(LyricsCredit.self, forKey: .plainLyricsCredit)
            spotifyCanvasURL = try? c.decodeIfPresent(String.self, forKey: .spotifyCanvasURL)
            motionCoverIdentityVerified = try c.decodeIfPresent(Bool.self, forKey: .motionCoverIdentityVerified)
            sodaURL = try c.decodeIfPresent(String.self, forKey: .sodaURL)
            kugouURL = try? c.decodeIfPresent(String.self, forKey: .kugouURL)
            kuwoURL = try? c.decodeIfPresent(String.self, forKey: .kuwoURL)
            streetVoiceURL = try? c.decodeIfPresent(String.self, forKey: .streetVoiceURL)
            playerSongIDs = try? c.decodeIfPresent([String: String].self, forKey: .playerSongIDs)
            playerAlbumIDs = try? c.decodeIfPresent([String: String].self, forKey: .playerAlbumIDs)
            sodaAlbumID = try c.decodeIfPresent(String.self, forKey: .sodaAlbumID)
            sodaArtistID = try c.decodeIfPresent(String.self, forKey: .sodaArtistID)
            kkboxAlbumID = try c.decodeIfPresent(String.self, forKey: .kkboxAlbumID)
            kkboxArtistID = try c.decodeIfPresent(String.self, forKey: .kkboxArtistID)
            amazonAlbumASIN = try c.decodeIfPresent(String.self, forKey: .amazonAlbumASIN)
            amazonArtistASIN = try c.decodeIfPresent(String.self, forKey: .amazonArtistASIN)
            spotifyAlbumID = try c.decodeIfPresent(String.self, forKey: .spotifyAlbumID)
            spotifyArtistID = try c.decodeIfPresent(String.self, forKey: .spotifyArtistID)
            youtubeMusicAlbumID = try c.decodeIfPresent(String.self, forKey: .youtubeMusicAlbumID)
            youtubeMusicArtistID = try c.decodeIfPresent(String.self, forKey: .youtubeMusicArtistID)
            spotifyTrackID = try c.decodeIfPresent(String.self, forKey: .spotifyTrackID)
            songShare = try c.decodeIfPresent(Int.self, forKey: .songShare)
            lyricsEntityOrigin = try c.decodeIfPresent(String.self, forKey: .lyricsEntityOrigin)
            kkboxURL = try c.decodeIfPresent(String.self, forKey: .kkboxURL)
            amazonURL = try c.decodeIfPresent(String.self, forKey: .amazonURL)
            youtubeMusicURL = try c.decodeIfPresent(String.self, forKey: .youtubeMusicURL)
            playerCovers = try c.decodeIfPresent([String: String].self, forKey: .playerCovers)
            publicCoverURL = try c.decodeIfPresent(String.self, forKey: .publicCoverURL)
            publicCoverFor = try c.decodeIfPresent(String.self, forKey: .publicCoverFor)
            youtubeMusicAlbum = try c.decodeIfPresent(String.self, forKey: .youtubeMusicAlbum)
            youtubeMusicMV = try c.decodeIfPresent(Bool.self, forKey: .youtubeMusicMV)
            playerSpoken = try? c.decodeIfPresent(Bool.self, forKey: .playerSpoken)
            inferredArtist = try c.decodeIfPresent(String.self, forKey: .inferredArtist)
            inferredAlbum = try c.decodeIfPresent(String.self, forKey: .inferredAlbum)
            plainLyrics = try c.decodeIfPresent(String.self, forKey: .plainLyrics)
            plainLyricsSource = try c.decodeIfPresent(String.self, forKey: .plainLyricsSource)
            manualLyrics = try c.decodeIfPresent(Bool.self, forKey: .manualLyrics)
            manualPickSHA = try? c.decodeIfPresent(String.self, forKey: .manualPickSHA)
        }
    }

    private let rare: Rare?

    enum CodingKeys: String, CodingKey {
        case lyrics
        case lyricsTr = "lyrics_tr"
        case lyricsRoma = "lyrics_roma"
        case lyricsYRC = "lyrics_yrc"
        case lyricsBG = "lyrics_bg"
        case lyricsSongwriters = "lyrics_songwriters"
        case playerLyrics = "player_lyrics"
        case lyricsKana = "lyrics_kana"
        case lyricsKanaUser = "lyrics_kana_user"
        case lyricsRomaUser = "lyrics_roma_user"
        case lyricsSource = "lyrics_source"
        case lyricsSourceURL = "lyrics_source_url"
        case lyricsCredit = "lyrics_credit"
        case plainLyricsCredit = "plain_lyrics_credit"
        case lyricsOrigin = "lyrics_origin"
        case coverSource = "cover_source"
        case coverURL = "cover_url"
        case motionCoverURL = "motion_cover_url"
        case spotifyCanvasURL = "spotify_canvas_url"
        case motionPreviewURL = "motion_preview_url"
        case motionCoverIdentityVerified = "motion_cover_identity_verified"
        case motionCoverFor = "motion_cover_for"
        case coverAlbum = "cover_album"
        case instrumental
        case ts
        case appleMusicURL = "apple_music_url"
        case qqMusicURL = "qq_music_url"
        case neteaseURL = "netease_url"
        case qqAlbumMid = "qq_album_mid"
        case qqSingerMid = "qq_singer_mid"
        case sodaURL = "soda_url"
        case kugouURL = "kugou_url"
        case kuwoURL = "kuwo_url"
        case streetVoiceURL = "streetvoice_url"
        case playerSongIDs = "player_song_ids"
        case playerAlbumIDs = "player_album_ids"
        case sodaAlbumID = "soda_album_id"
        case sodaArtistID = "soda_artist_id"
        case kkboxAlbumID = "kkbox_album_id"
        case kkboxArtistID = "kkbox_artist_id"
        case amazonAlbumASIN = "amazon_album_asin"
        case amazonArtistASIN = "amazon_artist_asin"
        case spotifyAlbumID = "spotify_album_id"
        case spotifyArtistID = "spotify_artist_id"
        case youtubeMusicAlbumID = "youtube_music_album_id"
        case youtubeMusicArtistID = "youtube_music_artist_id"
        case spotifyTrackID = "spotify_track_id"
        case isrcs
        case isrcLevels = "isrc_levels"
        case song
        case songShare = "song_share"
        case lyricsEntityOrigin = "lyrics_entity_origin"
        case kkboxURL = "kkbox_url"
        case amazonURL = "amazon_url"
        case youtubeMusicURL = "youtube_music_url"
        case playerCovers = "player_covers"
        case publicCoverURL = "public_cover_url"
        case publicCoverFor = "public_cover_for"
        case youtubeMusicAlbum = "youtube_music_album"
        case youtubeMusicMV = "youtube_music_mv"
        case playerSpoken = "player_spoken"
        case songLanguage = "song_language"
        case inferredArtist = "inferred_artist"
        case inferredAlbum = "inferred_album"
        case plainLyrics = "plain_lyrics"
        case plainLyricsSource = "plain_lyrics_source"
        case durationSecs = "duration_secs"
        case resolvedDurationSecs = "resolved_duration_secs"
        case lyricsDecision = "lyrics_decision"
        case lyricsSourcesSkipped = "lyrics_sources_skipped"
        case lyricsFillCount = "lyrics_fill_count"
        case bodyCRC = "body_crc"
        case manualLyrics = "manual_lyrics"
        case lyricsScore = "lyrics_score"
        case bodyFields = "body_fields"
        case manualPickSHA = "manual_pick_sha"
        case reported
    }

    /// 各播放器原样报的歌名(引擎 enrichEntry.Reported,跟写法键不一样时才记)。查找兜底判旧条目是不是另一种写法的用
    /// (EnrichCacheKeys.legacyClaimedByOther)。
    let reportedTitles: [String]

    private struct ReportedName: Decodable { let title: String? }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rare = Rare.keys.contains(where: c.contains) ? try Rare(c) : nil
        bodyCRC = try c.decodeIfPresent(UInt32.self, forKey: .bodyCRC)
        if bodyCRC == nil {
            lyrics = try c.decodeIfPresent(String.self, forKey: .lyrics)
            hasLyrics = !(lyrics ?? "").isEmpty
        } else {
            lyrics = nil
            // 老索引的精简条目带着主歌词(按键在不在判);新的只在正文小文件里,看位图的主歌词位。
            let fields = try c.decodeIfPresent(Int.self, forKey: .bodyFields)
            hasLyrics = c.contains(.lyrics) || fields.map { EnrichCacheSlim.Fields(rawValue: $0).contains(.lyrics) } == true
        }
        lyricsSongwriters = try c.decodeIfPresent([String].self, forKey: .lyricsSongwriters)
        lyricsSource = try c.decodeIfPresent(String.self, forKey: .lyricsSource)
        lyricsOrigin = try? c.decodeIfPresent(String.self, forKey: .lyricsOrigin)
        coverSource = try c.decodeIfPresent(String.self, forKey: .coverSource)
        coverURL = try c.decodeIfPresent(String.self, forKey: .coverURL)
        PluginCoverOrigins.shared.note(coverURL, source: coverSource)
        motionCoverURL = try c.decodeIfPresent(String.self, forKey: .motionCoverURL)
        motionPreviewURL = try c.decodeIfPresent(String.self, forKey: .motionPreviewURL)
        let pinnedCover = try c.decodeIfPresent(String.self, forKey: .motionCoverFor)
        // 多数条目这两个是同一个地址,共用一份字符串
        motionCoverFor = pinnedCover == coverURL ? coverURL : pinnedCover
        coverAlbum = try c.decodeIfPresent(String.self, forKey: .coverAlbum)
        instrumental = try c.decodeIfPresent(Bool.self, forKey: .instrumental)
        ts = try c.decodeIfPresent(Int64.self, forKey: .ts)
        appleMusicURL = try c.decodeIfPresent(String.self, forKey: .appleMusicURL)
        qqMusicURL = try c.decodeIfPresent(String.self, forKey: .qqMusicURL)
        neteaseURL = try c.decodeIfPresent(String.self, forKey: .neteaseURL)
        qqAlbumMid = try c.decodeIfPresent(String.self, forKey: .qqAlbumMid)
        qqSingerMid = try c.decodeIfPresent(String.self, forKey: .qqSingerMid)
        isrcs = try c.decodeIfPresent([String].self, forKey: .isrcs)
        isrcLevels = try c.decodeIfPresent([String: String].self, forKey: .isrcLevels)
        song = try c.decodeIfPresent(String.self, forKey: .song)
        songLanguage = try c.decodeIfPresent(String.self, forKey: .songLanguage)
        durationSecs = try c.decodeIfPresent(Double.self, forKey: .durationSecs)
        resolvedDurationSecs = try c.decodeIfPresent(Double.self, forKey: .resolvedDurationSecs)
        let decision = try? c.decodeIfPresent(EnrichDecisionFields.self, forKey: .lyricsDecision)
        decisionSongDurationSecs = decision?.songDurationSecs
        if !hasLyrics, let decision {
            missReason = EnrichSourcePresence.missReason(
                sourcesReached: decision.sourcesReached, anyResponded: decision.anyResponded,
                knownOnSources: EnrichSourcePresence.knownOnSources(neteaseURL: neteaseURL, qqMusicURL: qqMusicURL))
        } else {
            missReason = nil
        }
        lyricsSourcesSkipped = try c.decodeIfPresent([String].self, forKey: .lyricsSourcesSkipped)
        lyricsFillCount = try c.decodeIfPresent(Int.self, forKey: .lyricsFillCount)
        lyricsScore = try c.decodeIfPresent(Int.self, forKey: .lyricsScore)
        bodyFields = try c.decodeIfPresent(Int.self, forKey: .bodyFields)
        reportedTitles = ((try? c.decodeIfPresent([String: ReportedName].self, forKey: .reported)) ?? [:])
            .values.compactMap(\.title)
    }

    // MARK: 紧凑记录(见 EnrichEntries)

    /// 编成一段字节。`init(record:)` 按同样的顺序读:加字段时两处一起加。
    func write(_ w: inout RecordWriter) {
        EnrichHead.write(self, &w)
        w.put(motionCoverFor != nil && motionCoverFor == coverURL)
        w.put(motionCoverFor == coverURL ? nil : motionCoverFor)
        w.put(UInt64(missReason.flatMap(TelemetryLyricsMiss.allCases.firstIndex(of:)).map { $0 + 1 } ?? 0))
        w.put(reportedTitles as [String]?)
        w.put(lyrics)
        w.put(lyricsSongwriters)
        w.put(lyricsSource)
        w.put(lyricsOrigin)
        w.put(coverSource)
        w.put(motionCoverURL)
        w.put(motionPreviewURL)
        w.put(instrumental)
        w.put(ts)
        w.put(appleMusicURL)
        w.put(qqMusicURL)
        w.put(neteaseURL)
        w.put(qqAlbumMid)
        w.put(qqSingerMid)
        w.put(isrcs)
        w.put(isrcLevels)
        w.put(songLanguage)
        w.put(durationSecs)
        w.put(resolvedDurationSecs)
        w.put(decisionSongDurationSecs)
        w.put(lyricsSourcesSkipped)
        w.put(lyricsFillCount)
        w.put(bodyCRC)
        w.put(lyricsScore)
        w.put(bodyFields)
        w.put(rare != nil)
        rare?.write(&w)
    }

    init(record: UnsafeRawBufferPointer) {
        var r = RecordReader(record)
        let head = EnrichHead(&r)
        hasLyrics = head.rank.hasLyrics
        coverURL = head.coverURL
        coverAlbum = head.coverAlbum
        song = head.song
        let sameCover = r.bool(), pinnedCover = r.optionalString()
        motionCoverFor = sameCover ? head.coverURL : pinnedCover
        let miss = Int(r.number())
        missReason = miss > 0 && miss <= TelemetryLyricsMiss.allCases.count ? TelemetryLyricsMiss.allCases[miss - 1] : nil
        reportedTitles = r.strings() ?? []
        lyrics = r.optionalString()
        lyricsSongwriters = r.strings()
        lyricsSource = r.optionalString()
        lyricsOrigin = r.optionalString()
        coverSource = r.optionalString()
        motionCoverURL = r.optionalString()
        motionPreviewURL = r.optionalString()
        instrumental = r.optionalBool()
        ts = r.int64()
        appleMusicURL = r.optionalString()
        qqMusicURL = r.optionalString()
        neteaseURL = r.optionalString()
        qqAlbumMid = r.optionalString()
        qqSingerMid = r.optionalString()
        isrcs = r.strings()
        isrcLevels = r.pairs()
        songLanguage = r.optionalString()
        durationSecs = r.double()
        resolvedDurationSecs = r.double()
        decisionSongDurationSecs = r.double()
        lyricsSourcesSkipped = r.strings()
        lyricsFillCount = r.int()
        bodyCRC = r.uint32()
        lyricsScore = r.int()
        bodyFields = r.int()
        rare = r.bool() ? Rare(record: &r) : nil
    }

    /// 有没有逐字:完整条目看字段本身,精简条目看位图(位图带 known 位才可信,见 EnrichCacheSlim.Fields)。
    var hasWordTiming: Bool {
        if let yrc = lyricsYRC, !yrc.isEmpty { return true }
        guard let raw = bodyFields else { return false }
        let fields = EnrichCacheSlim.Fields(rawValue: raw)
        return fields.contains(.known) && fields.contains(.yrc)
    }
}

/// 一首歌的正文小文件(引擎 `enrichBody`,`lyrimuse-lyrics-bodies/<sha256(key) 前 32 位>.json`)。
public struct EnrichCacheBody: Decodable, Sendable {
    public let crc: UInt32
    public let lyrics: String?
    public let lyricsTr: String?
    public let lyricsRoma: String?
    public let lyricsYRC: String?
    public let plainLyrics: String?
    public let lyricsBG: String?

    enum CodingKeys: String, CodingKey {
        case crc
        case lyrics
        case lyricsTr = "lyrics_tr"
        case lyricsRoma = "lyrics_roma"
        case lyricsYRC = "lyrics_yrc"
        case plainLyrics = "plain_lyrics"
        case lyricsBG = "lyrics_bg"
    }
}

/// EnrichCacheLyrics.searchIncomplete 的判据本体。
///
/// 抽成自由函数只为可测:EnrichCacheReader 整体是 @MainActor、而且读的是固定路径上的那份
/// 真缓存文件,selftest 没法喂输入进去跑真值表。判据本身要跟引擎侧
/// needsLyricsFirstFill 那道"快速补搜"闸口逐条对上,见 searchIncomplete 的头注。
public func enrichLyricsSearchIncomplete(lyrics: String, sourcesSkipped: [String], fillCount: Int) -> Bool {
    lyrics.isEmpty && !sourcesSkipped.isEmpty && fillCount == 0
}

// 引擎那边 songLanguageCantonese 的取值("yue"),两边必须完全一致——match.go/enrich.go
// 那份常量的注释就说了它是 lyricCandidate.language 与 enrichEntry.SongLanguage 共用的取值。
private let songLanguageCantonese = "yue"
// lyrimuse-engine/hokkien.go 的 songLanguageHokkien("nan",台语 / 闽南语),两边必须完全一致(hokkien_test.go 钉着)。
private let songLanguageHokkien = "nan"

public struct EnrichCacheLyrics {
    public let lyrics: String
    public let lyricsTr: String
    public let lyricsRoma: String
    public let lyricsYRC: String
    /// 背景人声轨(见 EnrichCacheEntry.lyricsBG),没有时为空串。
    public let lyricsBG: String
    /// Apple 给的词曲作者名单(见 EnrichCacheEntry.lyricsSongwriters),没有时为空。
    public let songwriters: [String]
    /// 按播放器的那几份(见 EnrichCacheEntry.playerLyrics),挑哪份用 PlayerLyricsVersion.chosen。
    public let playerVersions: [String: PlayerLyricsVersion]
    /// 借来的假名标注(见 EnrichCacheEntry.lyricsKana),没有时为空串。
    public let kanaDonor: String
    /// 用户手改的假名标注(见 EnrichCacheEntry.lyricsKanaUser),没有时为空串。
    public var kanaUser: String = ""
    /// 用户手改过的那几句罗马音的指纹(见 EnrichCacheEntry.lyricsRomaUser),没有时为空串。
    public var romaUser: String = ""
    public let instrumental: Bool
    /// 这首歌已经被完整解析过一轮了吗(见 EnrichCacheEntry.ts)。
    /// 它为 true 而 lyrics 为空,就是"搜过了,确实没有"——UI 靠这个区别把
    /// "搜索歌词中…"换成"暂无歌词",而不是无限期转圈。
    public let resolved: Bool
    /// 这首歌是不是粤语——给"标注的语言"里粤语那个开关用(见 Romanizer.LyricScript.cantonese)。
    /// 判据是引擎判定的 SongLanguage 真值,不是看歌词文字(汉字认不出粤语/普通话)。
    public let isCantonese: Bool
    /// 这首歌是不是台语(闽南语)——台语歌的汉字行不标罗马音(见 LyricsSyncEngine.songIsHokkien)。
    /// 判据同 isCantonese:引擎判定的 SongLanguage 真值。
    public let isHokkien: Bool
    /// 没有时间戳的纯文本兜底——只在 lyrics 为空、这首歌又确实采纳过一条"仅纯文本"候选时
    /// 才非空(见 EnrichCacheEntry.plainLyrics 头注)。「歌词窗口」用它决定要不要走静态
    /// 展示;桌面悬浮歌词/灵动岛这些依赖时间戳的展示面不读这个字段,继续如实显示"无歌词"。
    public let plainLyrics: String
    /// 这一轮搜索**没跑完整**:一条歌词都没搜到,而且有源是因为熔断冷却被整个跳过的
    /// (引擎的 lyrics_sources_skipped),引擎那边还欠这条一次快速补搜。引擎只记剩余冷却不超过 10 分钟的源,
    /// 反爬停用一两小时的不记,这时照常落「暂无歌词」(09 章决策 204)。
    ///
    /// 为什么要单独有它(现象是《One Last Kiss》"这里可以搜到,但是首次播放的
    /// 时候显示无歌词"):resolved 回答的是"这一轮跑完了吗",而那一轮确实跑完了 —— 只是
    /// 九个源里七个压根没被问过(那 36 秒直连 DNS 全挂,见引擎的 sourcebreaker.go)。
    /// 拿 resolved 直接当"查过了,这首歌没有"就是把一次网络事故说成了结论。所以这里如实
    /// 多传一位:currentTrackHasNoLyrics 见到它就不下"暂无歌词"这个结论。
    ///
    /// 它**不会**让界面无限转圈——这正是 《1999 (Edit)》那一版要避免的
    /// 事情。判据里的 lyrics_fill_count == 0 就是"快速补搜还没跑过";补搜一跑(引擎侧
    /// needsLyricsFirstFill,跳过的源不冷却了 30 秒后就跑)这个字段立刻变成 false,不管补
    /// 搜有没有找到歌词,界面都会落定。
    public let searchIncomplete: Bool
    /// 条目里存着的主歌词正文,标了纯音乐也照给(那时 `lyrics` 是空的)。只给搜索候选歌词面板「当前使用」的
    /// 正文判据用,显示一律读 `lyrics`。
    public let storedLyrics: String
    /// 主歌词来自哪个源(条目的 `lyrics_source`;听书字幕为 `TelemetryLyricSource.subtitles`),没记为空串。
    public let lyricsSource: String
    /// 主歌词那份的正文从哪来(条目的 `lyrics_origin`,取值见 `TelemetryLyricSource.origins`;听书字幕是 `local`),不知道为空串。
    public let lyricsOrigin: String
    /// 纯文本兜底来自哪个源(条目的 `plain_lyrics_source`),没有为空串。
    public let plainLyricsSource: String
    /// 主歌词、纯文本兜底各自要跟着显示的出处,没有为 nil。
    public var lyricsCredit: LyricsCredit? = nil
    public var plainLyricsCredit: LyricsCredit? = nil
    /// 没找到歌词的原因(见 EnrichCacheEntry.missReason),只喂遥测;有歌词、判不出为 nil。
    public var missReason: TelemetryLyricsMiss? = nil
}

@MainActor
public enum EnrichCacheReader {
    private nonisolated static let cacheURL = LyrimusePaths.configFile("lyrimuse-enrich-cache.json")
    /// 引擎给 App 的精简索引(去掉逐字 / 罗马音 / 译文 / 纯文本采纳四块正文,约为主缓存的三分之一),
    /// 引擎每次存盘最后写它。
    public nonisolated static let indexFileName = "lyrimuse-enrich-index.json"
    private nonisolated static let indexURL = LyrimusePaths.configFile(indexFileName)
    private static let bodiesDir = LyrimusePaths.configFile("lyrimuse-lyrics-bodies")
    /// 已解码的那一份是不是精简索引(是 = 条目里没有四块大正文,`lookup` 要去读正文小文件)。
    private static var cachedFromIndex = false
    /// 读正文小文件对不上(文件缺了 / 校验值不符)时,记下当时索引的 mtime:这一版索引作废、改读主缓存,
    /// 直到引擎写出更新的索引。
    private static var indexRejectedAt: Date?
    /// 最近读过的一份正文(当前这首,轮询每拍都会问,别每拍都读盘)。
    private static var cachedBody: (key: String, crc: UInt32, body: EnrichCacheBody)?

    /// 正在播的那首的单条快照(引擎 playingentry.go):整份缓存写一遍要好几秒,引擎在那之前先写
    /// 这一份。比已解码的内容新、key 对得上当前这首时 `lookup` 优先用它;整份写完、这边解码完之后它就比
    /// 缓存旧,自然不再生效 ——「歌词管理」改过的内容、后来的重评结果都不会被它盖住。
    private nonisolated static let playingEntryURL = LyrimusePaths.configFile("lyrimuse-playing-entry.json")
    fileprivate struct PlayingEntryFile: Decodable, Sendable {
        let key: String
        let entry: EnrichCacheEntry
    }
    /// 按 mtime 缓存解出来的那一份(轮询每拍都会问)。
    private static var cachedPlayingEntry: (mtime: Date, key: String, entry: EnrichCacheEntry)?
    /// 引擎整份落盘攒着时改过的条目(`EnrichPendingEntries`),按 mtime 缓存解出来的那一份。
    fileprivate struct PendingEntriesFile: Decodable, Sendable {
        let entries: [String: EnrichCacheEntry]
    }
    private static var cachedPendingEntries: (mtime: Date, entries: [String: EnrichCacheEntry])?

    // 缓存文件设计上永久不清理,会攒到几百条、几 MB——如果每次 lookup() 都全量读+解析,
    // 而当前播放的歌还没解析出歌词(新歌/纯音乐/查无此歌)时每 2 秒轮询都会触发一次,
    // 代价可观。这里按文件 mtime 加一层缓存:文件没变就直接用上次解析好的结果,只有
    // 引擎真的写过新内容(mtime 变了)才重新读+解析。这个 enum 加 @MainActor 是
    // 因为两个调用方(LocalPlaybackSource 取歌词、LastfmStatsService 取封面兜底)本来
    // 就都是 @MainActor,静态缓存状态不需要额外加锁,让编译器保证单线程访问即可。
    private static var cachedMTime: Date?
    private static var cachedEntries: EnrichEntries?
    // 忽略专辑的封面索引,跟 cachedEntries 同寿命 —— 见 coverByArtistTitle()。
    private static var cachedCoverIndex: StringTable?
    // 「歌手 + 专辑」的封面索引,跟 cachedCoverIndex 同寿命、在同样的地方作废 —— 见 albumCoverURL。
    private static var cachedAlbumCoverIndex: StringTable?
    // 宽松匹配索引(looseKey → 组内代表 key,挑法见 betterEntry),跟 cachedEntries 同寿命,只在后台建(见 buildMissingIndexes)。
    private static var cachedLooseIndex: StringTable?
    // 按旧规则形态的宽松索引(looseKey(legacyKey(ofKey:)) → 组内代表 key),跟 cachedLooseIndex 一起建、一起换 ——
    // 见 fallbackKey。
    private static var cachedLegacyLooseIndex: StringTable?
    /// 已解码内容的代号:每采纳一版、每清空一次都加一。增量结果是按某一代算的,回主线程时换过代就作废。
    private static var contentGeneration = 0
    /// 派生索引的输入换了几代:沿用索引的那种采纳(`DerivedUpdate.keep`)不算。后台建好的索引按它认还作不作数。
    private static var indexInputsGeneration = 0
    // 后台解码的世代号:kick 时占位,完成回主线程时对得上才采纳(reloadSoon 与内存压力让出
    // 会推进世代号,把在飞的旧结果作废)。inFlightGeneration nil = 没有在飞的后台解码。
    private static var decodeGeneration = 0
    private static var inFlightGeneration: Int?
    /// 上一次起整份重解的时刻(`systemUptime`),两次之间至少隔 `EnrichIndexRefreshPolicy.minimumInterval`。
    private static var lastDecodeKick: TimeInterval?
    /// 当前这首查不到时为哪一版文件提前重解过,同一版不再提前。
    private static var missForcedMTime: Date?
    private static var memoryPressureSource: DispatchSourceMemoryPressure?

    public struct SourceInfo: Sendable {
        public let lyricsSource: String?
        public let coverSource: String?
        /// 来源处的链接(`LyricsSourceLink`),只有要链回的源、存了歌词页时才有。
        public var lyricsSourceLink: URL? = nil
    }

    /// 当前曲目的歌词/封面来源(歌词窗口「显示简介」面板)。entry 里这两个
    /// 字段一直解码着但没往外传,这里补一个只读口;沿用 lookup 同款的 精确 key → 宽松
    /// key 两级匹配。首次调用要解析整份缓存 JSON,别在主线程调。
    public static func sourceInfo(artist: String, title: String, album: String) -> SourceInfo? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        guard let entry = currentEntry(key) else { return nil }
        return SourceInfo(lyricsSource: entry.lyricsSource, coverSource: entry.coverSource,
                          lyricsSourceLink: LyricsSourceLink.url(source: entry.lyricsSource, stored: entry.lyricsSourceURL))
    }

    /// 这首歌所属的 Apple Music 专辑(专辑简介用),取自 `apple_music_url`:专辑 ID + 链接里的店面。**零网络**,
    /// 匹配方式与 `platformLinks` 相同;缓存首次加载要解析整份 JSON,别在主线程调冷路径。
    public static func appleAlbumRef(artist: String, title: String, album: String) -> AlbumEditorialNotes.AlbumRef? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        guard let entry = currentEntry(key) else { return nil }
        return AlbumEditorialNotes.albumRef(fromAppleMusicURL: entry.appleMusicURL)
    }

    /// 同一位歌手(key 的歌手段 = `cleanTag(artist)`)在缓存里带 Apple 链接的专辑,按专辑 ID 去重、升序取前 `limit` 个
    /// (字典遍历顺序不定,排序后每次挑中的是同一批)。当前这首没有 `apple_music_url` 时,歌手简介靠它从同歌手的
    /// 别的专辑页拿到歌手 ID。整表扫一遍(几千次字符串前缀比较,毫秒级),调用方按歌手记住结果;缓存首次加载要
    /// 解析整份 JSON,别在主线程调冷路径。
    /// nil = 缓存此刻还没加载好(不是「没有」,调用方别把它记成找不到);`[]` = 加载好了,确实没有。
    public static func appleAlbumRefs(forArtist artist: String, limit: Int = 3) -> [AlbumEditorialNotes.AlbumRef]? {
        let artistKey = EnrichCacheKeys.cleanTag(artist)
        guard !artistKey.isEmpty else { return [] }
        guard let all = loadEntries() else { return nil }
        let prefix = artistKey + "|"
        var refs: [Int64: AlbumEditorialNotes.AlbumRef] = [:]
        for key in all.keys where key.hasPrefix(prefix) {
            guard let entry = all[key], let ref = AlbumEditorialNotes.albumRef(fromAppleMusicURL: entry.appleMusicURL), refs[ref.id] == nil else { continue }
            refs[ref.id] = ref
        }
        return refs.keys.sorted().prefix(limit).compactMap { refs[$0] }
    }

    /// 这首歌在各平台的跳转目标。**零网络** —— 全是引擎早就存好的字段,
    /// 首次调用要解析整份缓存 JSON(之后靠 mtime 缓存是 µs 级),别在主线程调。
    /// 沿用 lookup/sourceInfo 同款的 精确 key → 宽松 key 两级匹配。
    public static func platformLinks(artist: String, title: String, album: String) -> PlatformLinks? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        guard let entry = currentEntry(key) else { return nil }
        return platformLinks(for: entry, siblings: entitySiblings(of: entry))
    }

    /// 播放器给的那几家链接能不能向同一首歌的其它写法借(features.json 的 song_entity_phase1,App 启动读到后设)。
    public static var borrowsEntityLinks = true

    /// 同一首歌(缓存条目的 `song` 相同)的全部写法,按键排序,含 entry 自己;没有实体 id、开关关着、缓存没加载好时是空的。
    private static func entitySiblings(of entry: EnrichCacheEntry) -> [EnrichCacheEntry] {
        guard borrowsEntityLinks, let song = entry.song, !song.isEmpty, let all = loadEntries() else { return [] }
        return (songIndex(in: all)[song] ?? []).compactMap { all[$0] }
    }

    /// 实体 id(`song`)→ 同曲各写法的 key(按键排序),按 contentGeneration 记住、换一版内容再建:QQ 有声节目判定没结论前
    /// 每拍轮询都要取一次平台链接,每次整表筛同曲条目太重。
    private static var cachedSongIndex: (generation: Int, index: SongIndex)?

    private static func songIndex(in all: EnrichEntries) -> SongIndex {
        if let cachedSongIndex, cachedSongIndex.generation == contentGeneration { return cachedSongIndex.index }
        let index = SongIndex(buildSongIndex(all))
        cachedSongIndex = (contentGeneration, index)
        return index
    }

    public nonisolated static func buildSongIndex(_ all: EnrichEntries) -> [String: [String]] {
        var index: [String: [String]] = [:]
        all.forEachHead { k, e in
            guard let song = e.song, !song.isEmpty else { return }
            index[song, default: []].append(k)
        }
        for song in index.keys { index[song]?.sort() }
        return index
    }

    /// 单曲偏移能不能按同一首歌的其它写法读穿(features.json 的 song_entity_phase1,App 启动读到后设)。
    public static var inheritsEntityOffsets = true

    /// 同曲条目里其他条目的歌名、歌手(写法键前两段),给认歌词开头的抬头用(LRCParser.HeaderTags.aliases);没有实体 id 时是空的。
    /// 最多取 maxHeaderAliases 组。
    public static func headerAliases(artist: String, title: String, album: String) -> [LRCParser.HeaderIdentity] {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        guard let song = currentEntry(key)?.song, !song.isEmpty, let all = loadEntries() else { return [] }
        // 每次重载歌词都要取:按 songIndex 取同曲写法,别整本缓存逐条比 song(主线程上随条数涨,见 18 章决策 87)。
        return headerAliases(ownKey: key, sortedSongKeys: songIndex(in: all)[song] ?? [])
    }

    static let maxHeaderAliases = 12

    public nonisolated static func headerAliases(song: String, ownKey: String, in all: EnrichEntries) -> [LRCParser.HeaderIdentity] {
        headerAliases(ownKey: ownKey, sortedSongKeys: all.compactMap { $0.value.song == song ? $0.key : nil }.sorted())
    }

    /// `sortedSongKeys`:同曲各写法的 key,按键排序(`songIndex` 的一格)。
    public nonisolated static func headerAliases(ownKey: String, sortedSongKeys: [String]) -> [LRCParser.HeaderIdentity] {
        var out: [LRCParser.HeaderIdentity] = []
        for k in sortedSongKeys where k != ownKey {
            let parts = k.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { continue }
            let identity = LRCParser.HeaderIdentity(title: parts[1], artist: parts[0])
            if !identity.title.isEmpty, !identity.artist.isEmpty, !out.contains(identity) { out.append(identity) }
            if out.count == maxHeaderAliases { break }
        }
        return out
    }

    /// 按播放器报的三段取这首歌在单曲偏移上的其它写法(见 LyricsOffsetSiblings),匹配同 `lookup`。没有实体 id、开关关着、
    /// 缓存没加载好时是空的。
    public static func offsetSiblings(artist: String, title: String, album: String) -> LyricsOffsetSiblings {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        guard inheritsEntityOffsets, let entry = currentEntry(key), let all = loadEntries() else { return .none }
        return offsetSiblings(ownKey: key, entry: entry, sortedSongKeys: entry.song.flatMap { songIndex(in: all)[$0] } ?? [])
    }

    /// 歌词同步开没开(features.json 的 song_entity_share_lyrics,缺失 = 开;App 启动读到后设)。两份手改的提示只在开着时有意义
    /// (关着时各写法各用各的)。
    public static var sharesEntityLyrics = true

    /// 歌词管理「同一首歌的其他写法」:每条有实体 id 的写法在哪个实体、哪个共享组。缓存没加载好时是空的。不看开关:
    /// 拆开入口跟实体表走。
    public static func songMemberships() -> [String: SongVersions.Membership] {
        guard let all = loadEntries() else { return [:] }
        var out: [String: SongVersions.Membership] = [:]
        all.forEachHead { key, entry in
            if let song = entry.song, !song.isEmpty {
                out[key] = SongVersions.Membership(song: song, share: entry.songShare ?? 0)
            }
        }
        return out
    }

    /// 同一个实体 id 的全部写法,按键排序;跟 `songMemberships()` 里筛出 `.song == song` 的那几条是同一批。走 `songIndex`,
    /// 不整表建一遍:歌词管理换歌时要问。缓存没加载好时是空的。
    public static func songWritings(of song: String) -> [String] {
        guard let all = loadEntries() else { return [] }
        return songIndex(in: all)[song] ?? []
    }

    /// 跟这一组(实体 id + 共享组)一样的写法,按键排序;跟 `songMemberships()` 里筛出 `== membership` 的那几条是同一批。
    /// 走按实体 id 记住的索引(`songIndex`),不整表建一遍:歌词管理每换一首歌都要问。缓存没加载好时是空的。
    public static func songShareMembers(of membership: SongVersions.Membership) -> [String] {
        guard let all = loadEntries() else { return [] }
        return shareMembers(of: membership, in: all, keys: songIndex(in: all)[membership.song] ?? [])
    }

    /// `index` 是按实体 id 分好的写法(`buildSongIndex`)。
    public nonisolated static func shareMembers(of membership: SongVersions.Membership, in all: EnrichEntries,
                                         index: [String: [String]]) -> [String] {
        shareMembers(of: membership, in: all, keys: index[membership.song] ?? [])
    }

    private nonisolated static func shareMembers(of membership: SongVersions.Membership, in all: EnrichEntries, keys: [String]) -> [String] {
        keys.filter { (all.head($0)?.songShare ?? 0) == membership.share }
    }

    /// 同上,按缓存里的 key 原样取(歌词管理、外部编辑)。
    public static func offsetSiblings(forKey key: String) -> LyricsOffsetSiblings {
        guard inheritsEntityOffsets, let all = loadEntries(), let entry = all[key] else { return .none }
        return offsetSiblings(ownKey: key, entry: entry, sortedSongKeys: entry.song.flatMap { songIndex(in: all)[$0] } ?? [])
    }

    /// 跟 entry 同一个实体(`song` 相同)的写法:entry 的歌词是手改副本时原件排最前,其余按写法键排;按单曲偏移键的前两段
    /// 去重,跟 ownKey 一样的不列(只差专辑的写法本来就是同一个偏移键)。
    public nonisolated static func offsetSiblings(ownKey: String, entry: EnrichCacheEntry,
                                                 in all: EnrichEntries) -> LyricsOffsetSiblings {
        guard let song = entry.song, !song.isEmpty else { return .none }
        return offsetSiblings(ownKey: ownKey, entry: entry, sortedSongKeys: all.compactMap { $0.value.song == song ? $0.key : nil }.sorted())
    }

    /// 同上,`sortedSongKeys` 是跟 entry 同一个实体的全部写法、按键排好(`songIndex` 里取的那一组)。
    public nonisolated static func offsetSiblings(ownKey: String, entry: EnrichCacheEntry, sortedSongKeys: [String]) -> LyricsOffsetSiblings {
        guard let song = entry.song, !song.isEmpty else { return .none }
        var keys = sortedSongKeys
        if let origin = entry.lyricsEntityOrigin, let i = keys.firstIndex(of: origin) {
            keys.remove(at: i)
            keys.insert(origin, at: 0)
        }
        var seen: Set<String> = [LyricsOffsetSiblings.name(ofWritingKey: ownKey)]
        var names: [String] = []
        for k in keys {
            let name = LyricsOffsetSiblings.name(ofWritingKey: k)
            if seen.insert(name).inserted { names.append(name) }
        }
        return LyricsOffsetSiblings(names: names)
    }

    /// 拼这首歌在各平台的跳转目标。siblings 是同一首歌的其它写法:当前这条缺某一家的歌曲页时,从第一条有的写法借,
    /// 同一家的专辑页、歌手页自己没有的跟着从那条借。播放器给的那几家(Spotify、Amazon Music、KKBOX、YouTube Music、汽水、酷狗,
    /// id 只在用那个播放器放时写进来)整个实体里借,YouTube Music 不借 MV 那一版(18 章决策 10);检索配的 Apple、网易云、QQ
    /// 只在同一个共享组(`song_share` 相同)里借(决策 12)。
    public nonisolated static func platformLinks(for entry: EnrichCacheEntry, siblings: [EnrichCacheEntry]) -> PlatformLinks? {
        func lender(_ has: (EnrichCacheEntry) -> Bool, borrowable: (EnrichCacheEntry) -> Bool = { _ in true }) -> EnrichCacheEntry {
            if has(entry) { return entry }
            return siblings.first { has($0) && borrowable($0) } ?? entry
        }
        let sameShare = { (e: EnrichCacheEntry) in (e.songShare ?? 0) == (entry.songShare ?? 0) }
        let ap = lender({ MusicCatalogSearch.musicSchemeURL($0.appleMusicURL) != nil }, borrowable: sameShare)
        let ne = lender({ $0.neteaseURL.flatMap { $0.isEmpty ? nil : URL(string: $0) } != nil }, borrowable: sameShare)
        let qq = lender({ e in
            let raw = e.qqMusicURL ?? ""
            return !raw.isEmpty && !PlatformLinks.isQQSearchFallback(raw) && URL(string: raw) != nil
        }, borrowable: sameShare)
        func own(_ mine: String?, _ lent: String?) -> String { (mine?.isEmpty == false ? mine : lent) ?? "" }
        let sp = lender { PlatformLinks.spotifyTrackURL(id: $0.spotifyTrackID ?? "") != nil }
        let kk = lender { PlatformLinks.kkboxAppURL(songPage: $0.kkboxURL ?? "") != nil }
        let am = lender { PlatformLinks.amazonTrackURL($0.amazonURL ?? "") != nil }
        let yt = lender({ PlatformLinks.youtubeMusicWatchURL($0.youtubeMusicURL ?? "") != nil }, borrowable: { $0.youtubeMusicMV != true })
        let so = lender { PlatformLinks.sodaTrackURL($0.sodaURL ?? "") != nil }
        let kg = lender { PlatformLinks.kugouSongURL($0.kugouURL ?? "") != nil }
        let kw = lender { PlatformLinks.kuwoSongURL($0.kuwoURL ?? "") != nil }
        let sv = lender { PlatformLinks.streetVoiceSongURL($0.streetVoiceURL ?? "") != nil }
        let rawQQ = qq.qqMusicURL ?? ""
        // 搜索兜底链接不当"歌曲页"给出去,理由见 PlatformLinks.isQQSearchFallback
        let qqSong = (!rawQQ.isEmpty && !PlatformLinks.isQQSearchFallback(rawQQ))
            ? URL(string: rawQQ) : nil
        let links = PlatformLinks(
            // https://music.apple.com/… → music://(进 App)。非 AM 链接会被这个函数拒掉。
            appleMusic: MusicCatalogSearch.musicSchemeURL(ap.appleMusicURL),
            qqSong: qqSong,
            qqAlbum: PlatformLinks.qqAlbumURL(mid: own(entry.qqAlbumMid, qq.qqAlbumMid)),
            qqArtist: PlatformLinks.qqArtistURL(mid: own(entry.qqSingerMid, qq.qqSingerMid)),
            neteaseSong: (ne.neteaseURL?.isEmpty == false) ? URL(string: ne.neteaseURL!) : nil,
            // 只认真曲目 ID;spotify_url 那个搜索页兜底不进来(理由见 PlatformLinks.spotifySong)。
            spotifySong: PlatformLinks.spotifyTrackURL(id: sp.spotifyTrackID ?? ""),
            kkboxSong: PlatformLinks.kkboxAppURL(songPage: kk.kkboxURL ?? ""),
            amazonSong: PlatformLinks.amazonTrackURL(am.amazonURL ?? ""),
            youtubeMusicSong: PlatformLinks.youtubeMusicWatchURL(yt.youtubeMusicURL ?? ""),
            sodaSong: PlatformLinks.sodaTrackURL(so.sodaURL ?? ""),
            sodaAlbum: PlatformLinks.sodaAlbumURL(id: own(entry.sodaAlbumID, so.sodaAlbumID)),
            sodaArtist: PlatformLinks.sodaArtistURL(id: own(entry.sodaArtistID, so.sodaArtistID)),
            kkboxAlbum: PlatformLinks.kkboxAlbumAppURL(id: own(entry.kkboxAlbumID, kk.kkboxAlbumID)),
            kkboxArtist: PlatformLinks.kkboxArtistAppURL(id: own(entry.kkboxArtistID, kk.kkboxArtistID)),
            amazonAlbum: PlatformLinks.amazonAlbumURL(asin: own(entry.amazonAlbumASIN, am.amazonAlbumASIN)),
            amazonArtist: PlatformLinks.amazonArtistURL(asin: own(entry.amazonArtistASIN, am.amazonArtistASIN)),
            spotifyAlbum: PlatformLinks.spotifyAlbumURL(id: own(entry.spotifyAlbumID, sp.spotifyAlbumID)),
            spotifyArtist: PlatformLinks.spotifyArtistURL(id: own(entry.spotifyArtistID, sp.spotifyArtistID)),
            youtubeMusicAlbum: PlatformLinks.youtubeMusicAlbumURL(browseID: own(entry.youtubeMusicAlbumID, yt.youtubeMusicAlbumID)),
            youtubeMusicArtist: PlatformLinks.youtubeMusicArtistURL(channelID: own(entry.youtubeMusicArtistID, yt.youtubeMusicArtistID)),
            appleMusicWeb: MusicCatalogSearch.musicSchemeURL(ap.appleMusicURL) == nil
                ? nil : ap.appleMusicURL.flatMap { URL(string: $0) },
            kkboxWeb: PlatformLinks.kkboxAppURL(songPage: kk.kkboxURL ?? "") == nil
                ? nil : kk.kkboxURL.flatMap { URL(string: $0) },
            kkboxArtistWeb: PlatformLinks.kkboxArtistWebURL(songPage: kk.kkboxURL ?? "", artistID: own(entry.kkboxArtistID, kk.kkboxArtistID)),
            lxMusicPlatform: PlatformLinks.lxMusicPlatform(songID: entry.playerSongIDs?[PlaybackPlayer.lxMusic.bundleIdentifier]),
            // 本条自己的(引擎存的、酷我和波点音乐记下的曲目 id、洛雪 kw_ id)都没有,才借同一首别的写法存的。波点的曲目 id 就是酷我的。
            kuwoSong: PlatformLinks.kuwoSongURL(entry.kuwoURL ?? "")
                ?? PlatformLinks.kuwoSongURL(kuwoSongID: entry.playerSongIDs?[PlaybackPlayer.kuwo.bundleIdentifier])
                ?? PlatformLinks.kuwoSongURL(kuwoSongID: entry.playerSongIDs?[PlaybackPlayer.bodian.bundleIdentifier])
                ?? PlatformLinks.kuwoSongURL(lxSongID: entry.playerSongIDs?[PlaybackPlayer.lxMusic.bundleIdentifier])
                ?? PlatformLinks.kuwoSongURL(kw.kuwoURL ?? ""),
            kugouSong: PlatformLinks.kugouSongURL(kg.kugouURL ?? ""),
            kugouAlbum: PlatformLinks.kugouAlbumURL(id: entry.playerAlbumIDs?[PlaybackPlayer.kugou.bundleIdentifier]),
            streetVoiceSong: PlatformLinks.streetVoiceSongURL(sv.streetVoiceURL ?? ""))
        return links.isEmpty ? nil : links
    }

    /// 这首在 YouTube Music 上登记的专辑(用 Kaset 放时引擎存的)。零网络,精确 key → 宽松 key 两级匹配;
    /// 查不到或是空的返回 nil。只给界面专辑位用,播放器自己报了专辑时不看它。
    public static func youtubeMusicAlbum(artist: String, title: String, album: String) -> String? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        guard let listed = currentEntry(key)?.youtubeMusicAlbum?.trimmingCharacters(in: .whitespaces),
              !listed.isEmpty else { return nil }
        return listed
    }

    /// 用 Kaset 放的这一版是不是 MV 版本(引擎按 YouTube Music 的登记判的)。零网络,两级匹配同上;查不到是 false。
    public static func youtubeMusicIsMV(artist: String, title: String, album: String) -> Bool {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        return currentEntry(key)?.youtubeMusicMV == true
    }

    /// 用酷狗放的这一首是不是听书里的有声内容(引擎读酷狗的队列判的,见 lyrimuse-engine/kugouqueue.go 的
    /// kugouPlayingSongInfo)。零网络,两级匹配同上;条目还没有、引擎还没读到它的队列为 nil。
    public static func kugouSpokenVerdict(artist: String, title: String, album: String) -> Bool? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        guard let entry = currentEntry(key) else { return nil }
        return spokenVerdict(playerSpoken: entry.playerSpoken,
                             playerSongID: entry.playerSongIDs?[PlaybackPlayer.kugou.bundleIdentifier])
    }

    /// 用酷我放的这一首是不是说话类内容(故事、有声书这类)。会话报了专辑的引擎不问,直接是 false;没报专辑的看引擎记在条目里的
    /// 有声标记(lyrimuse-engine/kuwospoken.go 的 kuwoSpokenVerdict),没记、但条目里有酷我歌曲 id 是 false,都没有为 nil。零网络。
    public static func kuwoSpokenVerdict(artist: String, title: String, album: String) -> Bool? {
        if !album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        guard let entry = currentEntry(key) else { return nil }
        return spokenVerdict(playerSpoken: entry.playerSpoken,
                             playerSongID: entry.playerSongIDs?[PlaybackPlayer.kuwo.bundleIdentifier])
    }

    /// 波点放的这一首是不是说话类内容。它的会话从不报专辑,引擎按它本机记的专辑 id 问酷我(kuwospoken.go 的
    /// kuwoAlbumSpokenVerdict),结论到了才记曲目 id,所以有 id、没标记就是歌。零网络。
    public static func bodianSpokenVerdict(artist: String, title: String, album: String) -> Bool? {
        guard let entry = currentEntry(EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)) else { return nil }
        return spokenVerdict(playerSpoken: entry.playerSpoken,
                             playerSongID: entry.playerSongIDs?[PlaybackPlayer.bodian.bundleIdentifier])
    }

    /// 条目里的有声标记 → 结论:记了有声是 true;没记、但引擎已经按这家播放器的本机数据记下了歌曲 id(同一次读出来的)是 false;
    /// 都没有为 nil。纯函数,selftest 覆盖。
    public nonisolated static func spokenVerdict(playerSpoken: Bool?, playerSongID: String?) -> Bool? {
        if playerSpoken == true { return true }
        return (playerSongID?.isEmpty == false) ? false : nil
    }

    /// 这首歌的**真实曲长**(秒),来自引擎写进缓存的那份。零网络,沿用 lookup/sourceInfo
    /// 同款的 精确 key → 宽松 key 两级匹配;查不到或值非正返回 nil。
    ///
    /// 唯一的用处是电台:Apple Music 电台的系统快照里 `duration` 报的是**整档节目**
    /// (实测 3390.122s = 56 分半),拿它当分母,进度条和时间读数就永远是「2:29 / 56:30」这种自相
    /// 矛盾的样子。引擎那边能从 Apple 目录查到这首歌的权威时长(实测把 3390.122 纠成
    /// 226.283)并写进这份缓存,App 在电台下改读它。缓存里还没有这首歌时(刚换曲、歌词还在解析)
    /// 返回 nil,调用方退回快照自己那份 —— **绝不能因此让时长变成 0**:进度锚点按 durationMs
    /// 夹位置(ProgressClock),0 会把位置钉死在开头,表现成整档没有歌词(真踩过)。
    /// `allowsLyricsMatch`:前面都没有时,退到歌词判决记下的歌曲时长(`decisionSongDurationSecs`)。只给 Reamp 的电台流:
    /// 它什么时长都不报、引擎也不给它回填,不退到这里就建不起进度;Apple Music 电台照旧不用(理由同 entryDuration)。
    public static func trackDurationSecs(artist: String, title: String, album: String,
                                         allowsLyricsMatch: Bool = false) -> Double? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        let entry = currentEntry(key)
        if let entry, let duration = entryDuration(entry) { return duration }
        if album.isEmpty, let duration = albumlessDuration(albumlessKey: key) { return duration }
        guard allowsLyricsMatch, let matched = entry?.decisionSongDurationSecs, matched > 0 else { return nil }
        return matched
    }

    /// 见 albumlessDuration(durations:):`albumlessKey` 是空专辑的归一化 key(`歌手|歌名|`),按它开头扫整份缓存。
    private static func albumlessDuration(albumlessKey: String) -> Double? {
        guard let all = loadEntries() else { return nil }
        return albumlessDuration(durations: all.keys.compactMap { k in k.hasPrefix(albumlessKey) ? all[k].flatMap(entryDuration) : nil })
    }

    /// durationSecs 在前:引擎的 radioduration.go 只把真实曲长写进它、刻意不碰 resolvedDurationSecs ——
    /// 后者是配到的那份歌词在来源上的时长,专辑预取时可能是网易云另一个版本的,拿它当分母进度会提前顶满。
    private static func entryDuration(_ entry: EnrichCacheEntry) -> Double? {
        for candidate in [entry.durationSecs, entry.resolvedDurationSecs] {
            if let candidate, candidate > 0 { return candidate }
        }
        return nil
    }

    /// 电台不报专辑、缓存里这一首没有带曲长的空专辑条目(引擎给电台建的那条常常没有曲长)时,看同歌手同歌名的条目
    /// (key 以 `歌手|歌名|` 开头):这几条的曲长都在
    /// 最长那条的 3% 以内才用(取最长那条),对不上(多半是不同录音)或一条都没有为 nil。纯函数,selftest 覆盖。
    public static func albumlessDuration(durations: [Double]) -> Double? {
        guard let longest = durations.max(), longest > 0,
              durations.allSatisfy({ abs($0 - longest) <= longest * 0.03 }) else { return nil }
        return longest
    }

    /// 当前曲目在缓存里的**实际条目 key**(歌词窗口「搜索歌词」写回用):
    /// 精确命中用精确 key;宽松命中返回缓存里真实存在的那条 key —— 播放器报法与缓存
    /// 写法有 空格/大小写/繁简 出入时(见 looseMatch 注释),写回必须落在读取路径命中的
    /// 同一条上,否则读写分家、改了不生效。两级都没有返回 nil,调用方退回 normalizedKey
    /// 新建条目。正在播的那首整份存盘可能还攒着,先看单条快照(判据同 storedEntry)。首次调用要解析整份缓存 JSON,
    /// 别在主线程调。
    public static func resolvedKey(artist: String, title: String, album: String) -> String? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        if let p = freshPlayingEntry(),
           playingSnapshotMatches(p.key, key) {
            return p.key
        }
        guard let all = loadEntries() else { return nil }
        return matchedKey(key, in: all)
    }

    /// 缓存文件当前的 mtime,拿不到就是 nil。
    ///
    /// 给调用方判断"引擎是不是又写过了"。同一首歌播放中途补出来的译文/换上来的更好
    /// 的歌词,在这一侧唯一的外部体现就是这个文件被重写 —— 引擎那边的重推通知只走
    /// relay,本地模式压根不看。一次 stat,比重新解析几 MB 的 JSON 便宜得多。
    public static var fileModificationDate: Date? { currentSource().mtime }

    /// 这几份缓存文件的 mtime 都从这里取(段内段外、前台后台比的是同一种值)。别换回 `attributesOfItem`:它每次都按属主、
    /// 属组查一遍用户名和组名(getpwuid_r / getgrgid_r),主线程上段外当场 stat 时跟着等目录服务(见 14 章决策 327)。
    private nonisolated static func mtime(of url: URL) -> Date? {
        FileIO.modificationDate(url)
    }

    private nonisolated static func inode(of url: URL) -> UInt64? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? UInt64(info.st_ino) : nil
    }

    /// 此刻该读哪一份:精简索引存在、不比主缓存旧(容 5 秒 —— 引擎先写主缓存、最后写索引,中间有
    /// 一小段)、且这一版没被判过作废,就读索引;否则读主缓存(老版本引擎没写过索引 / 正文小文件对不上)。
    private static func currentSource() -> (url: URL, mtime: Date?, isIndex: Bool) {
        let main = diskMTime(cacheURL)
        if let idx = diskMTime(indexURL), let main, idx >= main.addingTimeInterval(-5), idx != indexRejectedAt {
            return (indexURL, idx, true)
        }
        return (cacheURL, main, false)
    }

    /// 读一首的正文小文件,记住最近读过的那一份(见 `cachedBody`)。
    private static func body(forKey key: String, crc: UInt32) -> EnrichCacheBody? {
        if let c = cachedBody, c.key == key, c.crc == crc { return c.body }
        guard let body = readBody(forKey: key, crc: crc, in: bodiesDir) else { return nil }
        cachedBody = (key, crc, body)
        return body
    }

    /// 读一首的正文小文件,不记缓存、哪个线程都能调。校验值对得上才用;对不上但文件自洽,说明手上这一版比小文件旧
    /// (引擎先写小文件、再写主缓存),小文件是新的那份,也用(见 `EnrichCacheSlim.adoptNewerBody`)。
    nonisolated static func readBody(forKey key: String, crc: UInt32, in dir: URL) -> EnrichCacheBody? {
        let url = dir.appendingPathComponent(DecisionSidecar.fileName(forKey: key))
        guard let data = FileIO.read(url),
              let body = FileIO.decodeJSON(EnrichCacheBody.self, from: data, source: url),
              body.crc == crc || EnrichCacheSlim.isSelfConsistent(body) else { return nil }
        return body
    }

    /// 这一版索引的正文对不上:作废它、后台改读主缓存(解完经 onContentAdopted 捅一次 poll,
    /// `decodedContentVersion` 推进,歌词自然换成完整的那份)。
    ///
    /// 索引跟主缓存是同一个文件(引擎现在把索引写成主缓存的硬链接,本机两者 inode 相同)时不作废:
    /// 「改读主缓存」读到的还是这份内容,只会白做一次整份后台解码,正文照样缺。
    private static func rejectCurrentIndex() {
        guard cachedFromIndex, let idx = diskMTime(indexURL), !indexIsMainCache() else { return }
        indexRejectedAt = idx
        kickBackgroundDecode()
    }

    private static func indexIsMainCache() -> Bool {
        let inodes = scopedDisk.map { ($0.index.inode, $0.cache.inode) } ?? (inode(of: indexURL), inode(of: cacheURL))
        guard let a = inodes.0, let b = inodes.1 else { return false }
        return a == b
    }

    // 文件不存在/解析失败/key 查不到都返回 nil,上层据此显示"还没有内容"而不是崩溃。
    public static func lookup(artist: String, title: String, album: String) -> EnrichCacheLyrics? {
        // 必须跟引擎用同一套归一化(见 EnrichCacheKeys.normalizedKey)。引擎
        // 按归一化 key 写盘,这边要是还按播放器报的原样拼,Spotify 那种带译名的歌名
        // (`不散的筵席（I Miss You）`)就会**查不到任何歌词**——不是显示旧内容,是整首歌
        // 没词,而且只在部分播放器上复现。
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        // 引擎刚写的「正在放的这一条」:它是按真实时长挑过变体的(见 matchedKey),所以按去掉
        // `~durN` 之后的 key 认 —— 正在放的是变体时,播放器报的三段拼出来的永远是基条目的 key。
        if let p = freshPlayingEntry(),
           playingSnapshotMatches(p.key, key) {
            let e = p.entry
            return makeLyrics(e, lyrics: e.lyrics ?? "", tr: e.lyricsTr ?? "", roma: e.lyricsRoma ?? "",
                              yrc: e.lyricsYRC ?? "", plain: e.plainLyrics ?? "", bg: e.lyricsBG ?? "")
        }
        guard let all = loadEntries() else { return nil }
        guard let matchedKey = matchedKey(key, in: all), let entry = all[matchedKey] else {
            // 宽松索引还在后台建时查不到不说明这一版没有,别为它提前重解
            if !lookupsDeferred { redecodeSoonIfNewer() }
            return nil
        }
        // 精简条目(索引,以及新版引擎写的主缓存都是)的正文全在这首的正文小文件里。读不到时,正在播放快照恰好是
        // 这一条就整条用它,否则正文全空;读的是索引时同时作废这一版索引、后台改读主缓存 —— 绝不拿不自洽的正文拼进来。
        var lyrics = entry.lyrics ?? "", tr = entry.lyricsTr ?? "", roma = entry.lyricsRoma ?? ""
        var yrc = entry.lyricsYRC ?? "", plain = entry.plainLyrics ?? "", bg = entry.lyricsBG ?? ""
        if let crc = entry.bodyCRC, crc != 0 {
            if let b = body(forKey: matchedKey, crc: crc) {
                lyrics = b.lyrics ?? ""; tr = b.lyricsTr ?? ""; roma = b.lyricsRoma ?? ""
                yrc = b.lyricsYRC ?? ""; plain = b.plainLyrics ?? ""; bg = b.lyricsBG ?? ""
            } else {
                rejectCurrentIndex()
                if let s = playingSnapshot(forExactKey: matchedKey) {
                    return makeLyrics(s, lyrics: s.lyrics ?? "", tr: s.lyricsTr ?? "", roma: s.lyricsRoma ?? "",
                                      yrc: s.lyricsYRC ?? "", plain: s.plainLyrics ?? "", bg: s.lyricsBG ?? "")
                }
            }
        }
        return makeLyrics(entry, lyrics: lyrics, tr: tr, roma: roma, yrc: yrc, plain: plain, bg: bg)
    }

    /// 条目 + 取出来的歌词正文 → 交给显示层的那一份。标了纯音乐就按没有歌词交出去,各处显示成纯音乐;
    /// 歌词还在缓存里,撤掉标记就回来。引擎导出给网页 / ListenBrainz 的字段同一口径(enrichEntry.fields)。
    public static func makeLyrics(_ entry: EnrichCacheEntry, lyrics: String, tr: String, roma: String,
                                  yrc: String, plain: String, bg: String) -> EnrichCacheLyrics {
        let instrumental = entry.instrumental ?? false
        func shown(_ text: String) -> String { instrumental ? "" : text }
        return EnrichCacheLyrics(
            lyrics: shown(lyrics),
            lyricsTr: shown(tr),
            lyricsRoma: shown(roma),
            lyricsYRC: shown(yrc),
            lyricsBG: shown(bg),
            songwriters: entry.lyricsSongwriters ?? [],
            playerVersions: instrumental ? [:] : entry.playerLyrics ?? [:],
            kanaDonor: shown(entry.lyricsKana ?? ""),
            kanaUser: shown(entry.lyricsKanaUser ?? ""),
            romaUser: shown(entry.lyricsRomaUser ?? ""),
            instrumental: instrumental,
            resolved: (entry.ts ?? 0) > 0,
            isCantonese: entry.songLanguage == songLanguageCantonese,
            isHokkien: entry.songLanguage == songLanguageHokkien,
            plainLyrics: shown(plain),
            searchIncomplete: !instrumental && enrichLyricsSearchIncomplete(
                lyrics: lyrics,
                sourcesSkipped: entry.lyricsSourcesSkipped ?? [],
                fillCount: entry.lyricsFillCount ?? 0),
            storedLyrics: lyrics,
            lyricsSource: entry.lyricsSource ?? "",
            lyricsOrigin: entry.lyricsOrigin ?? "",
            plainLyricsSource: entry.plainLyricsSource ?? "",
            lyricsCredit: entry.lyricsCredit,
            plainLyricsCredit: entry.plainLyricsCredit,
            missReason: entry.missReason
        )
    }

    /// 条目里原样存着的内容:标了纯音乐也照给(那时 `lookup` 交出去的歌词是空的)。歌词窗口「重新自动匹配」的确认、
    /// 「用外部编辑器改歌词」摊开工作副本和保存时补齐没改的几块读它(07 章决策 112);显示一律走 `lookup`。
    public struct StoredEntry: Equatable, Sendable {
        /// 缓存里实际那条 key(宽松命中、按时长挑了变体时是缓存里那一条),写回落在同一条上。
        public let key: String
        public let lyrics: String
        public let lyricsTr: String
        public let lyricsRoma: String
        public let lyricsYRC: String
        public let plainLyrics: String
        /// 借来的假名标注(`lyrics_kana`),判引擎预生成的读音时要带上。
        public let lyricsKana: String
        public let instrumental: Bool
        public let manualLyrics: Bool
        /// 歌词是哪个源给的(条目的 `lyrics_source`)。
        public let lyricsSource: String?
        /// false = 正文小文件读不回来,上面几块正文不全,别拿去存回去。
        public let complete: Bool
        /// 手动采纳留下的正文指纹(`manual_pick_sha`),没有时为空。
        public var manualPickSHA: String = ""
        /// 这份歌词在源网站上的页面(`lyrics_source_url`),搜索候选歌词面板「当前使用」那条的来源链接用。
        public var lyricsSourceURL: String = ""
        /// 这份歌词要跟着显示的出处(`lyrics_credit`),「当前使用」那条的署名、导出和重新采纳用。
        public var lyricsCredit: LyricsCredit? = nil
        /// 纯文本兜底那份的出处(`plain_lyrics_credit`)。
        public var plainLyricsCredit: LyricsCredit? = nil
        /// 引擎记的语种(`song_language`:"yue" 粤语 / "nan" 台语 / "cmn" 普通话 / 空)。
        public var songLanguage: String = ""

        /// 当前这份是不是用户手动选定的、锁没锁。正文没读全时不标。
        public var manualPickMark: ManualPickLock.Mark {
            complete ? ManualPickLock.mark(sha: manualPickSHA, lyrics: lyrics, manualLyrics: manualLyrics) : .none
        }
    }

    /// 按播放器报的三段取(匹配同 `lookup`);缓存里没有,或者缓存此刻没加载(见 `isCurrent`)返回 nil。
    public static func storedEntry(artist: String, title: String, album: String) -> StoredEntry? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        if let p = freshPlayingEntry(),
           playingSnapshotMatches(p.key, key) {
            return storedEntry(p.entry, key: p.key)
        }
        // 待落盘条目比主缓存新(同 storedEntry(forKey:));只在待落盘里、主缓存还没有的新条目按 key 原样认。
        let pending = freshPendingEntries()
        guard let all = loadEntries(), let matched = matchedKey(key, in: all), let entry = all[matched] else {
            return pending?[key].map { storedEntry($0, key: key) }
        }
        return storedEntry(pending?[matched] ?? entry, key: matched)
    }

    /// 按缓存里的 key 原样取(外部编辑套回去之前核对用:一次编辑绑在打开时那一条上)。待落盘条目(整份最多攒 10 分钟
    /// 才落盘)比主缓存新,先看它:不看的话换了歌之后拿到的是旧版本,外部编辑会误报「已发生变化」,或拿旧的译文交回去。
    public static func storedEntry(forKey key: String) -> StoredEntry? {
        if let p = freshPlayingEntry(), p.key == key { return storedEntry(p.entry, key: key) }
        if let pending = freshPendingEntries()?[key] { return storedEntry(pending, key: key) }
        guard let entry = loadEntries()?[key] else { return nil }
        return storedEntry(entry, key: key)
    }

    private static func storedEntry(_ entry: EnrichCacheEntry, key: String) -> StoredEntry {
        var lyrics = entry.lyrics ?? "", tr = entry.lyricsTr ?? "", roma = entry.lyricsRoma ?? ""
        var yrc = entry.lyricsYRC ?? "", plain = entry.plainLyrics ?? ""
        var complete = true
        if let crc = entry.bodyCRC, crc != 0 {
            if let b = body(forKey: key, crc: crc) {
                lyrics = b.lyrics ?? ""; tr = b.lyricsTr ?? ""; roma = b.lyricsRoma ?? ""
                yrc = b.lyricsYRC ?? ""; plain = b.plainLyrics ?? ""
            } else {
                complete = false
                rejectCurrentIndex()
            }
        }
        return StoredEntry(key: key, lyrics: lyrics, lyricsTr: tr, lyricsRoma: roma, lyricsYRC: yrc, plainLyrics: plain,
                           lyricsKana: entry.lyricsKana ?? "", instrumental: entry.instrumental ?? false, manualLyrics: entry.manualLyrics ?? false,
                           lyricsSource: entry.lyricsSource, complete: complete, manualPickSHA: entry.manualPickSHA ?? "",
                           lyricsSourceURL: entry.lyricsSourceURL ?? "", lyricsCredit: entry.lyricsCredit,
                           plainLyricsCredit: entry.plainLyricsCredit, songLanguage: entry.songLanguage ?? "")
    }

    /// 精确 key 没命中时,再按"忽略空格/大小写/繁简"找一次。
    ///
    /// 为什么必须有这一层:引擎那边把"其实是同一首歌"的重复条目合并成了一条,保留的是
    /// **最适合显示**的那个写法(简体、中英文之间带空格)。但播放器报的不一定是那个写法 ——
    /// QQ 音乐报 `Susan说`、网易云报 `Susan 说`,缓存里现在只剩后者。没有这层兜底,前者就
    /// 精确 miss,用户看到的是「这首歌整首没有歌词」,而不是「歌词不太对」,更难归因。
    ///
    /// 多条候选时必须挑**确定的**那一条,而且要跟引擎挑的是同一条(`canonicalEnrichKey` →
    /// `betterEnrichEntry`:人工修正 > 有词 > 分数高 > 有逐字 > 解析得晚 > key 字典序)。原来按 key 字典序
    /// 取最小,本机 55 个多条组里 47 组跟引擎选的不是同一条:引擎往 A 里补译文、重选歌词,
    /// App 显示的却是 B,「搜索歌词」写回也落到 B 上。
    ///
    /// 成本:只在精确 miss 时才扫,而 miss 只发生在合并过的那些歌上,量级是几百条字符串。
    ///
    /// 命中之后再按时长挑变体,见 `durationVariantKey(for:in:)`。
    private static func matchedKey(_ key: String, in all: EnrichEntries) -> String? {
        guard let base = all.contains(key) ? key : fallbackKey(key, in: all) else {
            return nil
        }
        return durationVariantKey(for: base, in: all)
    }

    /// 精确 key 没有条目时的兜底(用缓存着的两份宽松索引),见下面那个纯函数。索引还没建好时返回 nil,建好会推进内容版本再来。
    private static func fallbackKey(_ key: String, in all: EnrichEntries) -> String? {
        guard lookupIndexesReady(), let loose = cachedLooseIndex, let legacyLoose = cachedLegacyLooseIndex else { return nil }
        return fallbackKey(key, in: all, loose: { loose[memoizedLooseKey($0)] },
                           legacyLoose: { legacyLoose[memoizedLooseKey($0)] },
                           looseKeyOf: { memoizedLooseKey($0) })
    }

    /// 精确 key 没有条目时的兜底,跟引擎 canonicalEnrichKey 同一个口径:歌名带说明括号的 key 先用旧规则那条(没被另一种写法
    /// 占着,EnrichCacheKeys.legacyClaimedByOther);再按宽松 key 找;不带括号的 key 还认去括号后相同的条目,带括号的只认旧规则
    /// 形态、没被占着的那条,不认括号里写的不一样的另一条。几条候选按 betterEntry 挑。loose / legacyLoose 是两份宽松索引的
    /// 查法(参数是 key,返回组内代表 key,见 groupIndex);looseKeyOf 是算宽松 key 的那份(主线程传带记忆的)。纯函数。
    ///
    /// 带括号时旧规则那一组跟引擎一样先筛(旧规则形态、没被占着)再挑:组内代表不合格时把这一组里合格的挑出来,
    /// 不然引擎用了组里另一条变体、这边却找不到歌词。
    public nonisolated static func fallbackKey(_ key: String, in all: EnrichEntries,
                                               loose: (String) -> String?, legacyLoose: (String) -> String?,
                                               looseKeyOf: (String) -> String = { EnrichCacheKeys.looseKey($0) }) -> String? {
        let legacy = EnrichCacheKeys.legacyKey(ofKey: key)
        let bracketed = legacy != key
        let title = EnrichCacheKeys.titleSegment(key)
        func unclaimed(_ k: String) -> Bool {
            guard let e = all[k] else { return false }
            return !EnrichCacheKeys.legacyClaimedByOther(reportedTitles: e.reportedTitles, title: title)
        }
        if bracketed, unclaimed(legacy) { return legacy }
        var candidates: [String] = []
        if let k = loose(key) { candidates.append(k) }
        if bracketed {
            if let k = loose(legacy) {
                if EnrichCacheKeys.legacyKey(ofKey: k) == k, unclaimed(k) {
                    candidates.append(k)
                } else {
                    let group = looseKeyOf(legacy)
                    var pick: String?
                    for k in all.keys where k != key && looseKeyOf(k) == group && EnrichCacheKeys.legacyKey(ofKey: k) == k && unclaimed(k) {
                        if let p = pick, let e = all.rank(k), let current = all.rank(p), !betterRank(e, current, k, p) { continue }
                        pick = k
                    }
                    if let pick { candidates.append(pick) }
                }
            }
        } else if let k = legacyLoose(legacy) {
            candidates.append(k)
        }
        var best: String?
        for k in candidates where k != key {
            guard let e = all.rank(k) else { continue }
            if let b = best, let current = all.rank(b), !betterRank(e, current, k, b) { continue }
            best = k
        }
        return best
    }

    /// 按 group 把条目分组,每组挑 betterEntry 最好的那条当代表:group 是 looseKey 时就是宽松索引,是 looseKey(legacyKey(ofKey:))
    /// 时是旧规则形态的宽松索引。纯函数。
    public nonisolated static func groupIndex(_ all: EnrichEntries, group: (String) -> String) -> [String: String] {
        var index: [String: String] = [:]
        index.reserveCapacity(all.count)
        all.forEachRank { k, e in
            let g = group(k)
            if let existing = index[g], let current = all.rank(existing) {
                if betterRank(e, current, k, existing) { index[g] = k }
            } else {
                index[g] = k
            }
        }
        return index
    }

    /// 每条 key 的 looseKey(legacyKey(ofKey:)),跨缓存版本记住(同引擎 loosenEnrichKey 的记忆):旧规则宽松索引每采纳一版
    /// 缓存就重建,每条都重算旧规则形态和繁简转换太重。修剪口径同 looseKeyMemo。
    private static var legacyLooseKeyMemo = MemoTable()

    private static func memoizedLegacyLooseKey(_ key: String) -> String {
        if let v = legacyLooseKeyMemo[key] { return v }
        let v = memoizedLooseKey(EnrichCacheKeys.legacyKey(ofKey: key))
        legacyLooseKeyMemo[key] = v
        return v
    }

    /// 正在播放快照(引擎写的是它解析时用的那条,可能是旧规则那条)对不对得上这次查的 key:宽松 key 相同,或者按旧规则相同
    /// 且(这次查的 key 不带括号,或者快照那条是旧规则形态)。时长变体位不算。
    public nonisolated static func playingSnapshotMatches(_ snapshotKey: String, _ key: String) -> Bool {
        let pk = EnrichCacheKeys.strippingDurationVariant(snapshotKey)
        if EnrichCacheKeys.looseKey(pk) == EnrichCacheKeys.looseKey(key) { return true }
        let pl = EnrichCacheKeys.legacyKey(ofKey: pk), ql = EnrichCacheKeys.legacyKey(ofKey: key)
        guard EnrichCacheKeys.looseKey(pl) == EnrichCacheKeys.looseKey(ql) else { return false }
        return ql == key || pl == pk
    }

    private static func matchedEntry(_ key: String, in all: EnrichEntries) -> EnrichCacheEntry? {
        matchedKey(key, in: all).flatMap { all[$0] }
    }

    /// 正在播的那首先看单条快照(整份索引可能还没重解到,见 15 章决策 23),再看解出来的整份(精确 key → 宽松 key)。
    private static func currentEntry(_ key: String) -> EnrichCacheEntry? {
        if let fresh = freshPlayingEntry(forKey: key) { return fresh }
        guard let all = loadEntries() else { return nil }
        return matchedEntry(key, in: all)
    }

    /// 正在放的这首的时长(秒),连同按播放器报的三段算出的归一化 key。只对这一个 key 生效:
    /// 别的查询(歌词管理列表、统计页)不知道放的是哪一份录音,照旧取基条目。
    private static var playingDuration: (key: String, secs: Double)?

    /// 每拍 poll 报一次当前曲目和它的时长(电台、没报时长时给 nil)。
    public static func notePlayingDuration(artist: String, title: String, album: String, secs: Double?) {
        guard let secs, secs > 0, !title.isEmpty else { playingDuration = nil; return }
        playingDuration = (EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album), secs)
    }

    /// 正在放的这首挑录音变体用的那份时长(秒),即 `notePlayingDuration` 记下的;指定的三段对不上正在放的那首、
    /// 或电台 / MV / 没报时长时是 nil。
    public static func playingLookupDurationSecs(artist: String, title: String, album: String) -> Double? {
        guard let playing = playingDuration, !title.isEmpty else { return nil }
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        return memoizedLegacyLooseKey(playing.key) == memoizedLegacyLooseKey(key) ? playing.secs : nil
    }

    /// 按正在放的那首搜候选歌词(「搜索歌词…」跟随播放、歌词管理占位行)交给各源的时长,挑法见 `searchDuration`。
    /// 条目按 key 原样取,正在播的单条快照、待落盘条目比主缓存新,先看它们(同 `storedEntry(forKey:)`)。
    public static func nowPlayingSearchDurationSecs(key: String, artist: String, title: String, album: String) -> Double {
        let entry: EnrichCacheEntry?
        if let p = freshPlayingEntry(), p.key == key {
            entry = p.entry
        } else if let pending = freshPendingEntries()?[key] {
            entry = pending
        } else {
            entry = loadEntries()?[key]
        }
        return searchDuration(resolved: entry?.resolvedDurationSecs, stored: entry?.durationSecs,
                              playing: playingLookupDurationSecs(artist: artist, title: title, album: album))
    }

    /// 搜候选歌词交给各源的时长:写回那条的 `resolved_duration_secs`(当前这份歌词按它校验选出),缺了退 `duration_secs`,
    /// 跟歌词管理列表的 `Summary.durationSecs`、引擎重新匹配(lyricsrematch.go)同一口径;条目还没建好时退到挑录音变体
    /// 那份(`playingLookupDurationSecs`),都没有是 0(时长未知)。不读 `currentDurationMs`:那是界面进度条用的在放那一版
    /// 的时长,空间音频版比目录长十几秒,各源按它比对会漏。条目时长跟挑录音变体那份差到算另一份录音
    /// (`EnrichCacheKeys.durationMismatch`)时用后者:时长变体位还空着时,按 key 取到的是基条目,记的是另一份录音的时长。
    /// 纯函数,selftest 覆盖。见 11 章决策 198、201。
    public nonisolated static func searchDuration(resolved: Double?, stored: Double?, playing: Double?) -> Double {
        let playing = playing.flatMap { $0 > 0 ? $0 : nil }
        for candidate in [resolved, stored] {
            guard let candidate, candidate > 0 else { continue }
            if let playing, EnrichCacheKeys.durationMismatch(candidate, playing) { return playing }
            return candidate
        }
        return playing ?? 0
    }

    /// 引擎的 `resolveEnrichKeyForDuration`:同一个 key 下两份录音时长差超过 12% 时,另一份存在
    /// `歌名~dur2`…`~dur8` 里。命中的条目时长对不上正在放的这首,就依次找变体:时长兼容的用它,
    /// 空位说明引擎还没给这份录音建条目(下一拍它会建),返回 nil —— 拿另一份录音的歌词顶着,
    /// 时间轴整首都是错的;8 个位都冲突才退回基条目,跟引擎一样。
    private static func durationVariantKey(for base: String, in all: EnrichEntries) -> String? {
        guard let playing = playingDuration,
              memoizedLegacyLooseKey(playing.key) == memoizedLegacyLooseKey(base),
              EnrichCacheKeys.durationMismatch(all[base]?.durationSecs, playing.secs) else { return base }
        for n in 2...EnrichCacheKeys.maxDurationVariants {
            let vk = EnrichCacheKeys.durationVariant(base, n: n)
            guard let e = all[vk] else { return nil }
            if !EnrichCacheKeys.durationMismatch(e.durationSecs, playing.secs) { return vk }
        }
        return base
    }

    /// looseKey 跨缓存版本记住(同引擎的 looseKeyMemo)。每算一次要做一遍繁简转换,而宽松索引在每一版缓存
    /// (引擎每写一次盘)之后都要重建。
    private static var looseKeyMemo = MemoTable()

    /// 歌手 / 专辑名 / 歌名这类片段的 looseKey 记忆(榜单链接索引用,见 ChartLinkIndex.build)。跟整条 key 的那份分开:
    /// 那份按「缓存里还有没有这条 key」修剪,名字片段不是 key。只增不删,涨过上限整份清掉重来。
    private static var nameLooseKeyMemo = MemoTable()

    private static func memoizedNameLooseKey(_ name: String) -> String {
        if let v = nameLooseKeyMemo[name] { return v }
        if nameLooseKeyMemo.count > 50_000 { nameLooseKeyMemo = MemoTable() }
        let v = EnrichCacheKeys.looseKey(name)
        nameLooseKeyMemo[name] = v
        return v
    }

    private static func memoizedLooseKey(_ key: String) -> String {
        if let v = looseKeyMemo[key] { return v }
        let v = EnrichCacheKeys.looseKey(key)
        looseKeyMemo[key] = v
        return v
    }

    /// 两份封面索引(coverByArtistTitle / albumCoverURL)里每条缓存 key 派生的查找键,跨缓存版本记住:派生要做
    /// 繁简转换和合唱 credit 归并,而缓存每写一次盘两份索引就整份重建一次。修剪口径同 looseKeyMemo。
    private static var titleCoverKeyMemo = MemoTable()
    private static var albumCoverKeyMemo = MemoTable()

    /// 引擎 `betterEnrichEntry` 的镜像,两边必须同序:a 是否比 b 更该当这一组的代表。
    public nonisolated static func betterEntry(_ a: EnrichCacheEntry, _ b: EnrichCacheEntry, _ aKey: String, _ bKey: String) -> Bool {
        betterRank(EnrichRank(a), EnrichRank(b), aKey, bKey)
    }

    nonisolated static func betterRank(_ a: EnrichRank, _ b: EnrichRank, _ aKey: String, _ bKey: String) -> Bool {
        if a.manual != b.manual { return a.manual }
        if a.hasLyrics != b.hasLyrics { return a.hasLyrics }
        if a.score != b.score { return a.score > b.score }
        if a.hasWordTiming != b.hasWordTiming { return a.hasWordTiming }
        if a.ts != b.ts { return a.ts > b.ts }
        return aKey < bKey
    }

    /// 这首歌在本机缓存里有没有封面(引擎从网易云/QQ/Apple 解析出来的那张),
    /// 只走**认专辑**的两级查找,不退到忽略专辑的兜底。
    ///
    /// 给"当前正在播的这首歌"用(PlaybackCoordinator.refreshHighResCover):同一首歌在
    /// 不同专辑版本下封面经常是真的不一样(现象是「方大同 - 放不过自己」
    /// 就是坐实 —— `JTW 西游记 (Gold) [Explicit]` 是金底半脸特写,更早听过的
    /// `JTW西游记` 是黑底站姿,两张图完全不同)。这个调用点手里的专辑名来自系统 Now
    /// Playing、跟当前真正在播的这一版**必然对得上**,不像「最近播放」列表那边的 scrobble
    /// 专辑名可能跟本机播放器不一致——换句话说,这里没有"忽略专辑退一步"的必要性,
    /// 退了反而是拿错版本的风险。
    ///
    /// 两级查找同 coverURL:精确 key 命中,或退到"忽略空格/大小写/繁简"但**仍然认专辑**
    /// 的 looseMatch。
    ///
    /// 不要在这里加回 coverByArtistTitle() 那级兜底:换新专辑名的歌,引擎解析
    /// 完精确条目前的那几秒查空是**预期行为**,交给 refreshHighResCover 的
    /// enrichContentVersion 补查路在解析完后自动纠正 —— 那条路径的
    /// `onlyIfMissing: true` 只在"已经拿到精确匹配的图"时才安全跳过;一旦这里退到
    /// 忽略专辑的兜底给出一张**可能是别的版本**的图,onlyIfMissing 会把这张错图焊死到
    /// 换歌之前,后面精确条目写好了也不会被拿去纠正(这正是那次误封面的
    /// 根因)。
    ///
    /// 引擎单独写的「正在放的这一条」比已解码的缓存新时先看它,判据跟 `lookup` 逐字一致:主缓存还没解码完
    /// (App 刚启动)或落后于它时,`lookup` 从这份拿得到歌词,封面也得从这份拿,不然是有词没图。
    public static func albumMatchedCoverURL(artist: String, title: String, album: String) -> URL? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        if let url = freshPlayingEntry(forKey: key).flatMap({ usableCoverURL($0, album: album) }) { return url }
        guard let all = loadEntries() else { return nil }
        return matchedEntry(key, in: all).flatMap { usableCoverURL($0, album: album) }
    }

    /// 条目记的封面地址。占位专辑名(`PlaceholderAlbum`)下来源是播放器自己给的那张(歌手照片)不给:引擎启动时把它换掉,App 先于
    /// 引擎读到旧缓存时别铺上它,铺上了正在放的这首就一直是它(高清替代只在没铺图时补查)。纯函数,selftest 覆盖。
    public nonisolated static func usableCoverURL(_ entry: EnrichCacheEntry, album: String) -> URL? {
        guard let s = entry.coverURL, !(PlaceholderAlbum.contains(album) && entry.coverSource == "player") else { return nil }
        return URL(string: s)
    }

    /// 这一首本机记下、能当证据的 ISRC(级别 player 或 verified,同引擎 enrichEntry.confidentISRC);查法同 `albumMatchedCoverURL`。
    public static func confidentISRC(artist: String, title: String, album: String) -> String? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        if let fresh = freshPlayingEntry(forKey: key) { return confidentISRC(in: fresh) }
        guard let all = loadEntries(), let entry = matchedEntry(key, in: all) else { return nil }
        return confidentISRC(in: entry)
    }

    /// 条目里能当证据的号:player 级优先,同级取字典序最小的(跟引擎同一个号)。纯函数,selftest 覆盖。
    public nonisolated static func confidentISRC(in entry: EnrichCacheEntry) -> String? {
        var best: String?
        var bestRank = 0
        for raw in entry.isrcs ?? [] {
            let code = raw.uppercased()
            let rank = switch entry.isrcLevels?[code] {
            case "player": 2
            case "verified": 1
            default: 0
            }
            if rank > bestRank || (rank == bestRank && rank > 0 && code < (best ?? "")) {
                best = code
                bestRank = rank
            }
        }
        return best
    }

    /// 播放器没报歌手时引擎认出来的歌手 / 专辑(见 03 章决策 32)。查法同 `albumMatchedCoverURL`;条目里没有为 nil。
    public static func inferredIdentity(artist: String, title: String, album: String) -> InferredTrackIdentity? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        if let fresh = freshPlayingEntry(forKey: key) { return inferredIdentity(in: fresh) }
        guard let all = loadEntries(), let entry = matchedEntry(key, in: all) else { return nil }
        return inferredIdentity(in: entry)
    }

    /// 一条缓存条目里引擎认出来的歌手 / 专辑;没认出歌手为 nil。纯函数,selftest 覆盖。
    public static func inferredIdentity(in entry: EnrichCacheEntry) -> InferredTrackIdentity? {
        guard let artist = entry.inferredArtist, !artist.isEmpty else { return nil }
        return InferredTrackIdentity(artist: artist, album: entry.inferredAlbum ?? "")
    }

    /// 各播放器自己给这首记下的封面地址(引擎从播放器本机数据里读的,见 lyrimuse-engine/playercover.go),键是播放器
    /// bundle id。查法同 `albumMatchedCoverURL`;只收 https。没有返回空表。
    public static func playerCoverURLs(artist: String, title: String, album: String) -> [String: URL] {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        let entry: EnrichCacheEntry?
        if let fresh = freshPlayingEntry(forKey: key) {
            entry = fresh
        } else {
            guard let all = loadEntries() else { return [:] }
            entry = matchedEntry(key, in: all)
        }
        return playerCovers(in: entry, album: album)
    }

    /// 一条条目记下的播放器自带封面(只收 https)。占位专辑名(`PlaceholderAlbum`)下记的是歌手照片,不给。纯函数,selftest 覆盖。
    public nonisolated static func playerCovers(in entry: EnrichCacheEntry?, album: String) -> [String: URL] {
        guard !PlaceholderAlbum.contains(album) else { return [:] }
        var out: [String: URL] = [:]
        for (bundleID, raw) in entry?.playerCovers ?? [:] {
            if let url = URL(string: raw), url.scheme?.lowercased() == "https" { out[bundleID] = url }
        }
        return out
    }

    /// 这首的设备封面在网上的同一张图(公网 https),给 Discord 状态这类 App 外面的地方用:设备封面存在本机,离开这台机器打不开,
    /// 没配网页中继的用户靠这张。引擎换上设备封面时核对过是同一张图才记(lyrimuse-engine 的 devicePublicCover)。查法同
    /// `playerCoverURLs`;没有、或已经不作数(`validPublicCover`)为 nil。
    public static func publicCoverURL(artist: String, title: String, album: String) -> URL? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        let entry: EnrichCacheEntry?
        if let fresh = freshPlayingEntry(forKey: key) {
            entry = fresh
        } else {
            guard let all = loadEntries() else { return nil }
            entry = matchedEntry(key, in: all)
        }
        return entry.flatMap(validPublicCover)
    }

    /// 条目里记的「设备封面在网上的同一张图」还作不作数:记下时核对的那张设备封面就是这一条现在的封面(换过封面的,旧记录
    /// 自动作废,不用每处改封面的地方都去清它),地址是 https。纯函数,selftest 覆盖。
    public nonisolated static func validPublicCover(_ entry: EnrichCacheEntry) -> URL? {
        guard let raw = entry.publicCoverURL, let pinned = entry.publicCoverFor, !pinned.isEmpty, pinned == entry.coverURL,
              let url = URL(string: raw), url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    /// 这一行的**动态封面**:master m3u8 + 静态首帧模板,两个都可能为空。
    ///
    /// 查法跟 `albumMatchedCoverURL` 逐字一致(精确 key → 仍然认专辑的 looseMatch),连
    /// "不要退到忽略专辑那一级"这条也一样,而且在这里更严重:退一步拿到的会是**另一张专辑的
    /// 动态画面**,而动态的东西比一张静态错图扎眼得多。引擎侧那一串图像校验也是同一个
    /// 立场 —— 两侧一致地宁缺毋滥。
    ///
    /// `identityVerified`:引擎靠专辑身份核验放行的(见 `motionCoverIdentityVerified`);`cover` 是这一条现在的封面。引擎核的
    /// 不是这张封面(`motionCoverCurrent`)时不给。
    public static func albumMatchedMotionCover(
        artist: String, title: String, album: String
    ) -> (master: URL, preview: String?, identityVerified: Bool, cover: URL?)? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        // 「正在放的这一条」比已解码缓存新时先看它,同 albumMatchedCoverURL。
        let entry: EnrichCacheEntry?
        if let fresh = freshPlayingEntry(forKey: key) {
            entry = fresh
        } else {
            guard let all = loadEntries() else { return nil }
            entry = matchedEntry(key, in: all)
        }
        guard let entry, motionCoverCurrent(entry), let s = entry.motionCoverURL, let url = URL(string: s) else { return nil }
        return (url, entry.motionPreviewURL, entry.motionCoverIdentityVerified ?? false, entry.coverURL.flatMap(URL.init(string:)))
    }

    /// 这一行的 Spotify Canvas 短片地址(过 `SpotifyCanvas` 的形状闸)。查法同 `albumMatchedMotionCover`:不退到忽略专辑那一级。
    public static func spotifyCanvas(artist: String, title: String, album: String) -> URL? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        let entry: EnrichCacheEntry?
        if let fresh = freshPlayingEntry(forKey: key) {
            entry = fresh
        } else {
            guard let all = loadEntries() else { return nil }
            entry = matchedEntry(key, in: all)
        }
        return entry.flatMap(spotifyCanvasURL)
    }

    /// 条目里的 Canvas 短片地址,过 `SpotifyCanvas` 的形状闸。纯函数,selftest 覆盖。
    public nonisolated static func spotifyCanvasURL(_ entry: EnrichCacheEntry) -> URL? {
        SpotifyCanvas.videoURL(entry.spotifyCanvasURL)
    }

    /// 条目上的动态封面结论还作不作数:引擎记下的对照封面(`motion_cover_for`)就是这一条现在的封面。封面后来换过的不用,等引擎
    /// 按新封面重核;早先没记对照封面的照旧用,播之前 App 自己再跟显示的封面比一次(`PlaybackCoordinator.refreshMotionCover`)。
    /// 见 03 章决策 53。纯函数,selftest 覆盖。
    public nonisolated static func motionCoverCurrent(_ entry: EnrichCacheEntry) -> Bool {
        guard let pinned = entry.motionCoverFor, !pinned.isEmpty else { return true }
        return pinned == (entry.coverURL ?? "")
    }

    /// 比 albumMatchedCoverURL 再严一档:不光条目按专辑键命中,**这张封面自己**(cover_album,
    /// 即它在来源平台上属于哪张专辑)也得对得上请求的专辑。区别在哪:条目键对上只说明"这行
    /// 歌+专辑有一条缓存",而缓存里那张图可能是引擎当年从错误版本解析来的(实测
    /// 陈奕迅《孤独探戈 (Live)》的旧条目键是 The Easy Ride,封面却是网易云错场次 Get A Life
    /// 的黑图)——只有 cover_album 也对上,这张图才有资格去**纠正**别的来源(Last.fm 自带图)。
    ///
    /// 给「最近记录」第①级纠错用,见 LastfmStatsService.coverURL(for:)。
    public static func albumVerifiedCoverURL(artist: String, title: String, album: String) -> URL? {
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        // 「正在放的这一条」比已解码缓存新时先看它,同 albumMatchedCoverURL。
        let entry: EnrichCacheEntry?
        if let fresh = freshPlayingEntry(forKey: key) {
            entry = fresh
        } else {
            guard let all = loadEntries() else { return nil }
            entry = matchedEntry(key, in: all)
        }
        guard let entry, coverAlbumVerified(coverAlbum: entry.coverAlbum, requestedAlbum: album),
              let s = entry.coverURL, let url = URL(string: s) else { return nil }
        return url
    }

    /// cover_album 与请求的专辑是否算同一张。宽松口径与 looseKey 同源(忽略空格/大小写/
    /// 繁简/合credit分隔符)——两侧字符串一个来自引擎落盘、一个来自 Last.fm 行数据,
    /// 繁简/空格写法系统性不一致(实测行侧「陳奕迅」缓存侧「陈奕迅」)。纯函数,selftest 覆盖。
    /// `looseKey` 默认就是 EnrichCacheKeys.looseKey;建专辑封面索引时传带记忆的那份(见 albumCoverURL)。
    public nonisolated static func coverAlbumVerified(coverAlbum: String?, requestedAlbum: String,
                                                     looseKey: (String) -> String = { EnrichCacheKeys.looseKey($0) }) -> Bool {
        guard let ca = coverAlbum?.trimmingCharacters(in: .whitespaces), !ca.isEmpty else { return false }
        let ra = requestedAlbum.trimmingCharacters(in: .whitespaces)
        guard !ra.isEmpty else { return false }
        return looseKey(ca) == looseKey(ra)
    }

    /// 这首歌在本机缓存里有没有封面(引擎从网易云/QQ/Apple 解析出来的那张)。
    ///
    /// 给「最近播放」列表当 Last.fm 之外的兜底用:那个列表的封面本来**全部**来自 Last.fm
    /// (scrobble 自带图 → track.getInfo → 同专辑兄弟),而 Last.fm 对中文曲库缺图非常
    /// 常见 —— 现象是「陶喆 - 聖誕之吻」就是三级全空(Last.fm 只给它那张所有
    /// 缺图实体共用的白星占位图,被 imageURL() 正确滤掉),而同一张专辑网易云是有图的。
    ///
    /// 三级查找(比 albumMatchedCoverURL 多退一步):
    ///  1. 归一化 key 精确命中 —— scrobble 本来就是本机引擎上报的,三段字符串跟缓存
    ///     key 同源,这一级就能中。
    ///  2. 退到"歌手+歌名"(忽略专辑、忽略大小写)—— 手机端桥接过来的 scrobble 专辑名可能
    ///     跟本机播放器报的不一样。
    ///
    /// 刻意不做繁简折叠:本机播放写进缓存的和上报给 Last.fm 的是**同一批字符串**,折了也
    /// 不多命中一条,反而可能把两首真的不同名的歌并到一起。
    ///
    /// 这一级"忽略专辑"的兜底只适合"专辑名本来就不可信/拿不到精确对照"的消费方
    /// (这里,以及 IdleStandbyView 的"上一首"占位图)。当前正在播的这首歌请用
    /// albumMatchedCoverURL——原因见它的注释。
    public static func coverURL(artist: String, title: String, album: String) -> URL? {
        if let url = albumMatchedCoverURL(artist: artist, title: title, album: album) {
            return url
        }
        guard let all = loadEntries() else { return nil }
        if let s = Self.coverURLString(in: coverByArtistTitle(), artist: artist, title: title),
           let url = URL(string: s) {
            return url
        }
        return nil
    }

    /// 在"忽略专辑"的封面索引里查一行:先精确歌手写法,再退到**合唱 credit 归并**写法。
    /// 纯函数,selftest 直接覆盖。
    ///
    /// 为什么要退这一步(现象是「最近记录里这几首没封面」):同一次收听会以两种
    /// 歌手写法存在 —— 本机缓存 key 用的是播放器逐曲 credit(`英雄联盟/Sara Skinner`、
    /// `Edouard Brenneisen & 英雄联盟`),而 Last.fm 那一行记的是主歌手(`英雄联盟`、
    /// `Edouard Brenneisen`)。前两级(归一化 key 精确 / looseKey)都救不了:looseKey 只把
    /// 分隔符变体折成 `&`、不会把合唱者**去掉**。实测那一屏 6 首缺封面的行在这一级下全部
    /// 命中,而两首本来就有封面的对照行在这一级前就已经命中(所以加这级不会改变它们)。
    public nonisolated static func coverURLString(in index: StringTable,
                                                  artist: String, title: String) -> String? {
        if let s = index[artistTitleKey(artist: artist, title: title)] { return s }
        let merged = ArtistCredit.mergeArtist(artist)
        guard merged != artist else { return nil }
        return index[artistTitleKey(artist: merged, title: title)]
    }

    /// 把封面 URL 换成"能拿到最大那一档"的形态。
    ///
    /// 三个图源三套机制,都是实测量出来的,不是照文档猜的:
    ///
    /// ① **网易云**:引擎存进缓存的 URL 尾巴上带着 `?param=600y600`(给列表里 26pt
    /// 的小图用,省流量)。那个 param **只降不升** —— 实测:一张原生 800×800
    /// 的封面带 `param=600y600` 拿回来就是 600×600(`param=1200y1200` 也还是 800,它不
    /// 上采样);另一张原生 495×495 的,带不带 param 都是 495。所以对"要大图"的消费方,
    /// 那个 param 是在白扔分辨率,去掉才拿得到原图。
    ///
    /// ② **QQ 音乐**:尺寸档写在**路径**里(`T002R300x300M000<mid>.jpg`),换个数字就换
    /// 一档。实测两个不同的 album mid:300/500/800 都 200,1000 与 2000 都
    /// **404** —— 所以 `qqCoverMaxEdge = 800` 是这个图床的天花板,不是随手挑的数。不带
    /// Referer 也照给(实测 200),而 App 这边发图片请求没有 Referer,所以能直接用。
    ///
    /// ③ **Apple**:thumb 管线要多大给多大(实测同一张图 600/1000/1200/2000/
    /// 3000 全 200,999999 才 400)。取 1200 而不是更大:歌词窗口那张卡最大 460pt =
    /// 920px,1200 够用还有余量,2000 那一档一张就 1MB。
    ///
    /// ④ **KKBOX**:尺寸档也在**路径**里(`…/fit/600x600.jpg`),要多大给多大,超过原图是放大的(实测 600/1000/1500/2000 都给,
    /// 那张专辑原图 1417);取 1000,引擎当封面用时存的也是这一档(lyrimuse-engine 的 playerCoverDisplayURL)。
    ///
    /// 为什么开始要动 QQ/Apple(原来这两个源写的是"一个字都不许改"):用户
    /// 报 QQ 音乐的封面很模糊。QQ 音乐客户端往系统 Now Playing 报的封面就是 **300×300**
    /// (实测,见 PlaybackCoordinator.lowResArtworkThreshold),而缓存里那张高清替代图
    /// 当时也只有 300(QQ 源)/600(Apple 源)—— 顶到 820px 的封面卡上分别是 2.73× 和
    /// 1.37× 放大。光把替代路径打通不够,替代图本身也得先真的变大。
    ///
    /// 自定义歌词来源交的封面(`PluginCoverOrigins`)原样交回:换了档的地址不是它交的那个,引擎不代取。
    ///
    /// nonisolated:纯 URL 换算,除了带锁的 `PluginCoverOrigins` 不碰任何静态缓存,selftest 要在非主线程上下文里断言它。
    public nonisolated static func nativeSizedCoverURL(_ url: URL) -> URL {
        if PluginCoverOrigins.shared.source(for: url) != nil { return url }
        if let u = neteaseNativeCoverURL(url) { return u }
        if let u = qqUpscaledCoverURL(url) { return u }
        if let u = appleUpscaledCoverURL(url) { return u }
        if let u = kkboxUpscaledCoverURL(url) { return u }
        return url
    }

    /// KKBOX 图床取的那一档,见 nativeSizedCoverURL 的④。
    private static let kkboxCoverTargetEdge = 1000

    /// 把 KKBOX 图床末段的 `fit/<N>x<N>.jpg` 提到 1000。nil = 不是 KKBOX 图床 / 末段不是那个形状 / 已经不小于目标档。
    private nonisolated static func kkboxUpscaledCoverURL(_ url: URL) -> URL? {
        guard url.host == "i.kfs.io" else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count >= 2, parts[parts.count - 2] == "fit",
              parts[parts.count - 1].range(of: "^[0-9]+x[0-9]+\\.jpg$", options: .regularExpression) != nil
        else { return nil }
        let edge = Int(parts[parts.count - 1].prefix { $0.isNumber }) ?? 0
        guard edge > 0, edge < kkboxCoverTargetEdge else { return nil }
        let s = url.absoluteString
        guard let r = s.range(of: "/fit/" + parts[parts.count - 1], options: .backwards) else { return nil }
        return URL(string: s.replacingCharacters(in: r, with: "/fit/\(kkboxCoverTargetEdge)x\(kkboxCoverTargetEdge).jpg"))
    }

    /// QQ 音乐图床的最大边长 —— 再往上是 404,见 nativeSizedCoverURL 的注释。
    private static let qqCoverMaxEdge = 800
    /// Apple 图床取的那一档。它要多大给多大,所以这是"够用",不是"上限"。
    private static let appleCoverTargetEdge = 1200

    /// 摘掉网易云的 `?param=WxH`。nil = 不是网易云,或本来就没有那个参数。
    private nonisolated static func neteaseNativeCoverURL(_ url: URL) -> URL? {
        // 真实主机是 p1/p2/p4.music.126.net。判据写成"等于或以 . 分隔的子域",而不是光
        // hasSuffix("music.126.net") —— 后者连 evilmusic.126.net 都会当成网易云。
        guard let host = url.host,
              host == "music.126.net" || host.hasSuffix(".music.126.net")
        else { return nil }
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = comps.queryItems, !items.isEmpty
        else { return nil }
        let kept = items.filter { $0.name != "param" }
        guard kept.count != items.count else { return nil } // 没有 param 可摘,原样返回
        // 只剩空数组时把整个 query 去掉,而不是留一个尾巴上的 "?" ——
        // 后者虽然多数服务器也认,但拼出来的字符串跟"没有查询串"不是同一个,
        // 会让 URLCache/内存缓存把它当成另一个 key。
        comps.queryItems = kept.isEmpty ? nil : kept
        return comps.url
    }

    /// 把 QQ 图床路径里的尺寸档提到 800。nil = 不是 QQ 图床,或已经到顶。
    private nonisolated static func qqUpscaledCoverURL(_ url: URL) -> URL? {
        // 专辑封面在 y.qq.com、歌手头像在 y.gtimg.cn,两个域名同一套路径规则(都实测过
        // 800 给图)。判据用"等于"而不是 hasSuffix,理由同网易云那条。
        guard let host = url.host, host == "y.qq.com" || host == "y.gtimg.cn" else { return nil }
        guard url.path.hasPrefix("/music/photo_new/") else { return nil }
        let s = url.absoluteString
        // 尺寸段形如 T002R300x300M —— 只换这一段的数字,mid/扩展名/查询串一律照原样。
        guard let seg = s.range(of: "T[0-9]+R[0-9]+x[0-9]+M", options: .regularExpression),
              let size = s[seg].range(of: "[0-9]+x[0-9]+", options: .regularExpression)
        else { return nil }
        let edge = Int(s[size].prefix { $0.isNumber }) ?? 0
        guard edge > 0, edge < qqCoverMaxEdge else { return nil }
        return URL(string: s.replacingCharacters(in: size,
                                                 with: "\(qqCoverMaxEdge)x\(qqCoverMaxEdge)"))
    }

    /// 把 Apple 图床末段的 `600x600bb.jpg` 提到 1200。nil = 不是 Apple 图床 / 末段不是
    /// 那个形状 / 已经不小于目标档(2000 那种更大的档**不降**回来)。
    private nonisolated static func appleUpscaledCoverURL(_ url: URL) -> URL? {
        guard let host = url.host,
              host == "mzstatic.com" || host.hasSuffix(".mzstatic.com")
        else { return nil }
        // 只认 `<W>x<H>bb.<jpg|png>` 这一种末段 —— 本机缓存里 82 条 Apple 封面清一色是
        // `600x600bb.jpg`(清点)。别的变体(`-999`、`sr`、裁切后缀)没实测过,
        // 一律不动:改错了是直接 404、整张封面消失,比"稍微软一点"糟得多。
        let last = url.lastPathComponent
        guard last.range(of: "^[0-9]+x[0-9]+bb\\.(jpg|png)$", options: .regularExpression) != nil
        else { return nil }
        let edge = Int(last.prefix { $0.isNumber }) ?? 0
        guard edge > 0, edge < appleCoverTargetEdge else { return nil }
        let ext = last.hasSuffix(".png") ? "png" : "jpg"
        let bumped = "\(appleCoverTargetEdge)x\(appleCoverTargetEdge)bb.\(ext)"
        // 用字面量倒查末段再替换,而不是 deletingLastPathComponent()+append ——
        // 后者对带查询串的 URL 行为没实测过。提醒 .backwards 不能跟 .regularExpression
        // 同用(会被静默忽略),这里是纯字面量查找,所以是对的。
        let s = url.absoluteString
        guard let r = s.range(of: last, options: .backwards) else { return nil }
        return URL(string: s.replacingCharacters(in: r, with: bumped))
    }

    /// "歌手|歌名"(小写、去首尾空白)。跟 LastfmStatsService.playCountKey 同一套口径。
    /// nonisolated:纯字符串换算,不碰任何静态缓存,selftest 要在非主线程上下文里断言它。
    public nonisolated static func artistTitleKey(artist: String, title: String) -> String {
        artist.trimmingCharacters(in: .whitespaces).lowercased()
            + "|" + EnrichCacheKeys.normalizedTitle(title).trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// 查歌词条目用的两份宽松索引(looseKey 分组、looseKey(legacyKey(ofKey:)) 分组),连同建的时候用到的记忆表。
    public struct LookupIndexes: Sendable {
        public let loose: StringTable
        public let legacyLoose: StringTable
        public let looseKeyMemo: MemoTable
        public let legacyLooseKeyMemo: MemoTable
    }

    /// 从一份条目建出两份宽松索引,跟 `groupIndex` 按两种 key 各建一遍逐条相同。纯函数,在后台跑;记忆表带进来、连同新算的
    /// 一起带回去。没记过的 key 分几段并行算:繁简转换占了几乎全部时间,冷启动时三万条都没记过,主线程可能正等着它。
    public nonisolated static func buildLookupIndexes(_ all: EnrichEntries, looseKeyMemo: MemoTable = MemoTable(),
                                                      legacyLooseKeyMemo: MemoTable = MemoTable()) -> LookupIndexes {
        var looseMemo = looseKeyMemo
        var legacyMemo = legacyLooseKeyMemo
        let missing = all.keys.filter { looseMemo[$0] == nil || legacyMemo[$0] == nil }
        let computed = LookupKeyChunks(keys: missing).run()
        for (i, key) in missing.enumerated() {
            looseMemo[key] = computed[i].loose
            legacyMemo[key] = computed[i].legacy
        }
        let loose = groupIndex(all) { looseMemo[$0] ?? EnrichCacheKeys.looseKey($0) }
        let legacyLoose = groupIndex(all) { legacyMemo[$0] ?? EnrichCacheKeys.looseKey(EnrichCacheKeys.legacyKey(ofKey: $0)) }
        let cap = all.count * 2 + 64
        return LookupIndexes(loose: StringTable(loose), legacyLoose: StringTable(legacyLoose),
                             looseKeyMemo: looseMemo.settled(keep: looseMemo.count > cap ? all.contains : nil),
                             legacyLooseKeyMemo: legacyMemo.settled(keep: legacyMemo.count > cap ? all.contains : nil))
    }

    /// 一批 key 的两种宽松 key,按段并行算,每段写自己那一格。
    private final class LookupKeyChunks: @unchecked Sendable {
        private let keys: [String]
        private let lock = NSLock()
        private var parts: [[(loose: String, legacy: String)]]

        init(keys: [String]) {
            self.keys = keys
            let wanted = keys.count < 512 ? 1 : min(4, max(1, ProcessInfo.processInfo.activeProcessorCount))
            parts = Array(repeating: [], count: wanted)
        }

        func run() -> [(loose: String, legacy: String)] {
            let count = parts.count
            DispatchQueue.concurrentPerform(iterations: count) { [self] part in
                let range = (keys.count * part / count)..<(keys.count * (part + 1) / count)
                let done = keys[range].map { key -> (loose: String, legacy: String) in
                    let loose = EnrichCacheKeys.looseKey(key)
                    let legacy = EnrichCacheKeys.legacyKey(ofKey: key)
                    return (loose, legacy == key ? loose : EnrichCacheKeys.looseKey(legacy))
                }
                lock.withLock { parts[part] = done }
            }
            return parts.flatMap { $0 }
        }
    }

    /// 两份封面索引(按歌名查、按专辑查),连同建的时候用到的记忆表。
    public struct CoverIndexes: Sendable {
        public let covers: StringTable
        public let albumCovers: StringTable
        public let titleCoverKeyMemo: MemoTable
        public let albumCoverKeyMemo: MemoTable
        public let nameLooseKeyMemo: MemoTable
    }

    /// 从一份条目建出两份封面索引。纯函数,在后台跑;记忆表带进来、连同新算的一起带回去。
    public nonisolated static func buildCoverIndexes(_ all: EnrichEntries,
                                                     titleCoverKeyMemo: MemoTable = MemoTable(),
                                                     albumCoverKeyMemo: MemoTable = MemoTable(),
                                                     nameLooseKeyMemo: MemoTable = MemoTable()) -> CoverIndexes {
        var titleMemo = titleCoverKeyMemo
        var albumMemo = albumCoverKeyMemo
        var nameMemo = nameLooseKeyMemo
        func titleKeysOf(_ key: String) -> CoverIndexKeys? {
            if let v = titleMemo[key] { return CoverIndexKeys(joined: v) }
            guard let v = titleCoverKeys(key) else { return nil }
            titleMemo[key] = v.joined
            return v
        }
        func albumKeysOf(_ key: String) -> CoverIndexKeys? {
            if let v = albumMemo[key] { return CoverIndexKeys(joined: v) }
            guard let v = albumCoverKeys(key) else { return nil }
            albumMemo[key] = v.joined
            return v
        }
        func nameLooseKeyOf(_ name: String) -> String {
            if let v = nameMemo[name] { return v }
            if nameMemo.count > 50_000 { nameMemo = MemoTable() }
            let v = EnrichCacheKeys.looseKey(name)
            nameMemo[name] = v
            return v
        }
        var covers: [String: String] = [:]
        var rows: [(key: String, cover: String, coverAlbum: String?)] = []
        all.forEachHead { key, entry in
            guard let cover = entry.coverURL, !cover.isEmpty else { return }
            covers[key] = cover
            rows.append((key, cover, entry.coverAlbum))
        }
        let coverIndex = coverIndexByArtistTitle(covers, keys: titleKeysOf)
        let albumIndex = albumCoverIndex(rows, keys: albumKeysOf, looseKey: nameLooseKeyOf)
        let cap = all.count * 2 + 64
        return CoverIndexes(covers: StringTable(coverIndex), albumCovers: StringTable(albumIndex),
                            titleCoverKeyMemo: titleMemo.settled(keep: titleMemo.count > cap ? all.contains : nil),
                            albumCoverKeyMemo: albumMemo.settled(keep: albumMemo.count > cap ? all.contains : nil),
                            nameLooseKeyMemo: nameMemo.settled())
    }

    /// 忽略专辑的封面索引。跟 cachedEntries 同寿命(mtime 一变就一起作废),不是每次查询
    /// 都重建 —— 「最近播放」一页 100 行,每行都重扫几百条缓存就白烧一遍 CPU。
    /// 还没建好时返回空表,建好会推进内容版本再来。
    private static func coverByArtistTitle() -> StringTable {
        coverIndexesReady() ? cachedCoverIndex ?? [:] : [:]
    }

    /// 按「歌手 + 专辑」找一张本机缓存的封面:Last.fm 统计页专辑榜在 Last.fm 那边缺图时的兜底。
    /// 专辑榜的专辑名来自本机上报的 scrobble,跟缓存 key 里的专辑同源,所以按宽松口径(looseKey)比就够。
    public static func albumCoverURL(artist: String, album: String) -> URL? {
        guard !album.trimmingCharacters(in: .whitespaces).isEmpty, loadEntries() != nil,
              coverIndexesReady(), let index = cachedAlbumCoverIndex else { return nil }
        let hit = index[albumCoverKey(artist: artist, album: album)]
            ?? index[albumCoverKey(artist: ArtistCredit.mergeArtist(artist), album: album)]
        return hit.flatMap(URL.init(string:))
    }

    /// 「听得最多」榜单一行能直接进 App 打开的目标(见 ChartAppLinks)。零网络;索引跟着已解码的缓存版本走,
    /// 版本变了下次调用时重建。歌曲在主缓存里查不到时再看比它新的单条快照(正在放、还没并进主缓存的那首)。
    /// 歌手写法对不上时按本机推断的歌手别名再查一次(`PlayCountFold.canonicalArtist`,别名表由 App 算好后灌进去,
    /// 还没灌时它原样返回主歌手,等于不查)。都没有返回 nil。
    public static func chartAppLinks(kind: ChartLinkKind, artist: String, name: String) -> ChartAppLinks? {
        if let hit = indexedChartAppLinks(kind: kind, artist: artist, name: name) { return hit }
        guard kind == .track, let p = freshPlayingEntry() else { return nil }
        return ChartLinkIndex.build([
            ChartLinkIndex.Row(key: EnrichCacheKeys.strippingDurationVariant(p.key), appleMusicURL: p.entry.appleMusicURL,
                               spotifyTrackID: p.entry.spotifyTrackID, kkboxURL: p.entry.kkboxURL,
                               youtubeMusicURL: p.entry.youtubeMusicURL, qqMusicURL: p.entry.qqMusicURL),
        ]).links(kind: .track, artist: artist, name: name, aliasArtist: PlayCountFold.canonicalArtist)
    }

    private static func indexedChartAppLinks(kind: ChartLinkKind, artist: String, name: String) -> ChartAppLinks? {
        guard let all = loadEntries() else { return nil }
        let index: ChartLinkIndex
        if let cached = cachedChartLinkIndex, cached.mtime == cachedMTime, cached.fromIndex == cachedFromIndex {
            index = cached.index
        } else {
            index = ChartLinkIndex.build(all.map { key, entry in
                ChartLinkIndex.Row(key: key, appleMusicURL: entry.appleMusicURL,
                                   spotifyTrackID: entry.spotifyTrackID, kkboxURL: entry.kkboxURL,
                                   youtubeMusicURL: entry.youtubeMusicURL, qqMusicURL: entry.qqMusicURL)
            }, looseKey: memoizedNameLooseKey)
            cachedChartLinkIndex = (cachedMTime, cachedFromIndex, index)
        }
        return index.links(kind: kind, artist: artist, name: name, aliasArtist: PlayCountFold.canonicalArtist)
    }

    private static var cachedChartLinkIndex: (mtime: Date?, fromIndex: Bool, index: ChartLinkIndex)?

    /// 放掉榜单链接索引(三万条缓存约 20 MB)。只有 Last.fm 统计区用它,统计区不在屏上时调;下次要查时按当时的缓存版本重建。
    public static func releaseChartLinkIndex() {
        let old = BackgroundRelease(cachedChartLinkIndex)
        cachedChartLinkIndex = nil
        old.inBackground()
    }

    public nonisolated static func albumCoverKey(artist: String, album: String) -> String {
        EnrichCacheKeys.looseKey(artist) + "|" + EnrichCacheKeys.looseKey(album)
    }

    /// 从缓存条目建「歌手 + 专辑 → 封面」索引。纯函数,selftest 直接覆盖。
    ///
    /// 同一张专辑有好几首歌时,优先 cover_album 也对得上这张专辑的那条(引擎核实过这张图就是这张专辑的,
    /// 见 albumVerifiedCoverURL);都没核实过才取 key 排序最前的那条,不随字典遍历顺序变。合唱 credit 另外
    /// 按主歌手进一个别名键,只填精确键没占的位置。
    ///
    /// `keys` / `looseKey` 默认现算;App 里传带记忆的那两份(见 albumCoverURL),结果一样。
    public nonisolated static func albumCoverIndex(_ rows: [(key: String, cover: String, coverAlbum: String?)],
                                                   keys: (String) -> CoverIndexKeys? = { albumCoverKeys($0) },
                                                   looseKey: (String) -> String = { EnrichCacheKeys.looseKey($0) }) -> [String: String] {
        var verified: [String: String] = [:]
        var loose: [String: String] = [:]
        var aliases: [String: String] = [:]
        for row in rows.sorted(by: { $0.key < $1.key }) {
            let parts = row.key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, !parts[2].isEmpty, let k = keys(row.key) else { continue }
            if coverAlbumVerified(coverAlbum: row.coverAlbum, requestedAlbum: String(parts[2]), looseKey: looseKey) {
                if verified[k.exact] == nil { verified[k.exact] = row.cover }
            } else if loose[k.exact] == nil {
                loose[k.exact] = row.cover
            }
            if let alias = k.alias, aliases[alias] == nil { aliases[alias] = row.cover }
        }
        var index = loose.merging(verified) { _, v in v }
        for (key, cover) in aliases where index[key] == nil { index[key] = cover }
        return index
    }

    /// 从「缓存 key → 封面 URL」建出忽略专辑的封面索引。纯函数,selftest 直接覆盖。
    ///
    /// 每个条目进**两个**键:歌手写法原样的精确键,以及合唱 credit 归并到主歌手之后的别名键
    /// (见 coverURLString 里为什么需要它)。别名只填精确键没占的位置 —— 精确写法永远优先,
    /// 别让一条合唱条目的封面盖掉同名单人条目自己的封面。
    ///
    /// 按 key 排序遍历:同一首歌出现在多张专辑里时"先到先得"(都是这首歌的封面,选哪张都不
    /// 算错),但 Dictionary 的遍历顺序每次进程启动都不一样 —— 不定序的话同一份缓存在两次
    /// 启动里可能给出不同的图,是个查起来很费劲的"偶发不一致"。
    ///
    /// `keys` 默认现算;App 里传带记忆的那份(见 coverByArtistTitle),结果一样。
    public nonisolated static func coverIndexByArtistTitle(_ covers: [String: String],
                                                          keys: (String) -> CoverIndexKeys? = { titleCoverKeys($0) }) -> [String: String] {
        var index: [String: String] = [:]
        var aliases: [String: String] = [:]
        for key in covers.keys.sorted() {
            guard let cover = covers[key], !cover.isEmpty, let k = keys(key) else { continue }
            if index[k.exact] == nil { index[k.exact] = cover }
            if let alias = k.alias, aliases[alias] == nil { aliases[alias] = cover }
        }
        for (key, cover) in aliases where index[key] == nil { index[key] = cover }
        return index
    }

    /// 一条缓存 key 在封面索引里的查找键:歌手原样写法的精确键,以及合唱 credit 归并到主歌手之后的别名键
    /// (跟精确键相同时为 nil)。只跟 key 本身有关。
    public struct CoverIndexKeys: Equatable, Sendable {
        public let exact: String
        public let alias: String?

        public init(exact: String, alias: String?) {
            self.exact = exact
            self.alias = alias
        }

        /// 拼成一个字符串放进记忆表:精确键的字节数、精确键、别名键。
        var joined: String { "\(exact.utf8.count)|\(exact)\(alias.map { "|" + $0 } ?? "")" }

        init?(joined s: String) {
            guard let bar = s.firstIndex(of: "|"), let n = Int(s[..<bar]) else { return nil }
            let from = s.utf8.index(after: bar)
            guard let to = s.utf8.index(from, offsetBy: n, limitedBy: s.utf8.endIndex) else { return nil }
            exact = String(s[from..<to])
            alias = to == s.utf8.endIndex ? nil : String(s[s.utf8.index(after: to)...])
        }
    }

    /// 「歌手 + 歌名」封面索引里一条缓存 key 的查找键;key 不是三段时为 nil。纯函数,selftest 覆盖。
    public nonisolated static func titleCoverKeys(_ cacheKey: String) -> CoverIndexKeys? {
        let parts = cacheKey.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let artist = String(parts[0]), title = String(parts[1])
        let exact = artistTitleKey(artist: artist, title: title)
        let alias = artistTitleKey(artist: ArtistCredit.mergeArtist(artist), title: title)
        return CoverIndexKeys(exact: exact, alias: alias == exact ? nil : alias)
    }

    /// 「歌手 + 专辑」封面索引里一条缓存 key 的查找键;key 不是三段、或专辑为空时为 nil。纯函数,selftest 覆盖。
    public nonisolated static func albumCoverKeys(_ cacheKey: String) -> CoverIndexKeys? {
        let parts = cacheKey.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[2].isEmpty else { return nil }
        let artist = String(parts[0]), album = String(parts[2])
        let exact = albumCoverKey(artist: artist, album: album)
        let alias = albumCoverKey(artist: ArtistCredit.mergeArtist(artist), album: album)
        return CoverIndexKeys(exact: exact, alias: alias == exact ? nil : alias)
    }

    /// 本机推断的两张别名表:歌手写法归并(LocalArtistAliases.derive,证据 = 引擎的
    /// MusicBrainz 缓存 + 共享歌曲 id)与「英文歌名 → 中文歌名」(EnrichTitleAliases.derive,证据 = 同歌曲
    /// id / 时长 + 歌词)。歌手表先推、歌名表按新歌手表分桶 —— 两张表之间有依赖,必须一起算。
    public struct LocalAliasTables: Equatable, Codable {
        public var artists: [String: String]
        public var titles: [String: [String: String]]
        /// 实体别名:族键 → 代表族键(SongEntityFamilies.derive,18 章决策 9)。
        public var entities: [String: String] = [:]
        /// 旧别名表并起来、录音对不上而撤出来的写法块:原始族键 → 撤出记录(SongEntityFamilies.withdrawals,18 章决策 19)。
        public var withdrawals: [String: SongEntityFamilies.AliasWithdrawal] = [:]
        /// 上送写法别名:到实体那一层为止的族键 → 代表族键(ScrobbleRewriteFamilies.derive,12 章决策 73)。
        public var rewrites: [String: String] = [:]
        /// 最近记录按上送写法记下的行怎么显示、去哪找本机封面(ScrobbleRewriteDisplay.derive)。不跟实体开关走。
        public var rewriteDisplay: [String: ScrobbleRewriteDisplay.Entry] = [:]
        public static let empty = LocalAliasTables(artists: [:], titles: [:])

        /// 实体那一层和上送写法那一层合起来:族键(baseFamilyKey)→ 最终的族键,不在表里的键代表它自己。标过期、里程碑换键
        /// 按它比新旧。
        public var familyAliases: [String: String] {
            var out: [String: String] = [:]
            for key in Set(entities.keys).union(rewrites.keys) {
                let entity = entities[key] ?? key
                let final = rewrites[entity] ?? entity
                if final != key { out[key] = final }
            }
            return out
        }
    }

    /// 按一份别名表算族键:跟这份表灌进 PlayCountFold 全局之后的 `familyKey` / `baseFamilyKey` / `canonicalArtistKey` 同一把尺子,
    /// 只是表由这里给,不读也不改全局。别名表换代时在后台按新表把写法索引的族键全部重算一遍用(12 章决策 94);selftest 拿同一份表核对两边。
    public struct AliasFamilyKeys: Sendable {
        private let artists: [String: String]
        private let titles: [String: [String: String]]
        private let withdrawals: [String: String]
        private let entities: [String: String]
        private let rewrites: [String: String]

        public init(_ tables: LocalAliasTables) {
            artists = tables.artists
            titles = tables.titles
            withdrawals = tables.withdrawals.mapValues(\.key)
            entities = tables.entities
            rewrites = tables.rewrites
        }

        public func baseFamilyKey(artist: String, title: String) -> String {
            PlayCountFold.baseFamilyKey(artist: artist, title: title, artists: artists, titles: titles, withdrawals: withdrawals)
        }

        public func familyKey(artist: String, title: String) -> String {
            familyKey(base: baseFamilyKey(artist: artist, title: title))
        }

        /// 已经有 `baseFamilyKey` 时接着查实体那一层和上送写法那一层,省得再折一遍。
        public func familyKey(base: String) -> String {
            let entity = entities[base] ?? base
            return rewrites[entity] ?? entity
        }

        public func canonicalArtistKey(_ artist: String) -> String {
            LocalArtistAliases.canonicalArtistKey(artist, table: artists)
        }
    }

    /// 已算好的那份(没算过给 nil)。主线程同步读,不触发计算 —— 计算走 `computeLocalAliasTables`。
    public static var localAliasTablesIfComputed: LocalAliasTables? { cachedAliasTables }

    /// 旧别名表并着、实体判成不同歌的写法族(SongEntityFamilies.aliasOnlyMerges),写成文本给诊断包。别名表还没算好、
    /// 缓存读不到时返回 nil。在后台算。
    public static func songEntityAliasGapsText() async -> String? {
        guard let tables = cachedAliasTables, let all = loadEntries() else { return nil }
        let entries = all
        return await Task.detached(priority: .utility) {
            let inputs = entries.compactMap { key, entry -> EnrichTitleAliases.Entry? in
                guard EnrichCacheKeys.strippingDurationVariant(key) == key else { return nil }
                let parts = key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3 else { return nil }
                return .init(artist: String(parts[0]), title: String(parts[1]), neteaseURL: nil, qqMusicURL: nil,
                             durationSecs: nil, song: entry.song)
            }
            let merges = SongEntityFamilies.aliasOnlyMerges(inputs, artists: tables.artists, titles: tables.titles,
                                                            withdrawals: tables.withdrawals)
            return SongEntityFamilies.aliasOnlyMergesText(merges, withdrawals: tables.withdrawals)
        }.value
    }
    private static var cachedAliasTables: LocalAliasTables?
    private static var aliasTablesGeneration = 0
    /// 算 `cachedAliasTables` 那一刻引擎三份 MusicBrainz 缓存的样子;采纳新一版缓存时它们变了,别名表也作废(见 adopt)。
    private static var aliasCachesStamp: ArtistIdentityCaches.Stamp?
    /// 算 `cachedAliasTables` 那一刻引擎编目结论文件的样子,同上(上送写法那一层读它)。
    private static var rewriteCatalogStamp: ScrobbleRewriteFamilies.Stamp?
    /// 上一轮 E2 比对用到的、剥好的正文(按 key + body_crc 记),下一轮只剥新的(见 `EnrichTitleAliases.StoredBodies`)。
    private static var aliasLyricsBodies: [EnrichTitleAliases.LyricsRef: String] = [:]

    /// 在后台算两张表,算完缓存并返回。跟 cachedEntries 同寿命(采纳新一版时别名输入变了、或者引擎那三份 MusicBrainz
    /// 缓存变了就作废,见 adopt)。
    ///
    /// 为什么必须后台:E2 要对同一歌手名下英文/中文两侧的歌词正文做二元组比对,几百条条目一轮几十
    /// 毫秒,而 enrich 缓存在播放中每隔几秒就会变一次(引擎落歌词/译文/封面),放主线程就撞
    /// 20Hz 歌词节拍。条目字典是值类型,拷一份给后台线程即可;算完回主线程时缓存已换代就丢弃
    /// (下一拍会再算)。
    ///
    /// 缓存读不到(内存压力让出后正在后台重建)时返回 nil,调用方别套用:给空表的话,两张表会被当成
    /// 「真的没有别名」整个清掉,受影响行的播放次数全标过期重取,重建完再来一遍。
    ///
    /// 启动时几处会接连来要、缓存又一直在变:同一时刻只算一份(`SharedRecompute`,12 章决策 219)。
    public static func computeLocalAliasTables() async -> LocalAliasTables? {
        await aliasRecompute.value(ready: { cachedAliasTables }, generation: { aliasTablesGeneration }, compute: deriveAliasTables)
    }

    private static let aliasRecompute = SharedRecompute<LocalAliasTables>()

    private static func deriveAliasTables() async -> LocalAliasTables? {
        guard let all = loadEntries() else { return nil }
        let gen = aliasTablesGeneration
        let entries = all
        // 先看再读:看完、读之前它们又变了的话,记下的是旧样子,下一次采纳时照样会重算。三份缓存随歌手数增长,在后台那一段里读。
        let cachesStamp = ArtistIdentityCaches.stamp()
        let rewriteStamp = ScrobbleRewriteFamilies.stamp()
        let remembered = aliasLyricsBodies
        let dir = bodiesDir
        let (tables, used) = await Task.detached(priority: .utility) {
            () -> (LocalAliasTables, [EnrichTitleAliases.LyricsRef: String]) in
            var inputs: [EnrichTitleAliases.Entry] = []
            inputs.reserveCapacity(entries.count)
            for (key, entry) in entries {
                // 同名不同录音的变体(`歌名~dur2`)不进推断:它跟基条目常常落到同一个平台曲目 id,会触发「一个 id 对多个
                // 写法」那道闸,把整组本来成立的别名一起否决;标题里带着 `~durN` 本身也不是一种写法。
                guard EnrichCacheKeys.strippingDurationVariant(key) == key else { continue }
                let parts = key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3 else { continue }
                // 精简条目没解主歌词,给正文引用,真要比对时才读正文小文件
                var ref: EnrichTitleAliases.LyricsRef?
                if entry.lyrics == nil, entry.hasLyrics, let crc = entry.bodyCRC, crc != 0 { ref = .init(key: key, crc: crc) }
                inputs.append(.init(artist: String(parts[0]), title: String(parts[1]),
                                    neteaseURL: entry.neteaseURL, qqMusicURL: entry.qqMusicURL,
                                    durationSecs: entry.durationSecs,
                                    resolvedDurationSecs: entry.resolvedDurationSecs,
                                    lyrics: entry.lyrics, lyricsRef: ref,
                                    appleMusicURL: entry.appleMusicURL, isrcs: entry.isrcs ?? [], song: entry.song))
            }
            var bodies = EnrichTitleAliases.StoredBodies(remembered: remembered) { ref in
                readBody(forKey: ref.key, crc: ref.crc, in: dir)?.lyrics
            }
            let tables = deriveLocalAliasTables(entries: inputs, caches: ArtistIdentityCaches.load(), rewrites: ScrobbleRewriteFamilies.load(),
                                                cataloguedArtists: ScrobbleRewriteDisplay.loadCataloguedArtists(),
                                                storedBody: { bodies.body(for: $0) })
            return (tables, bodies.used)
        }.value
        aliasLyricsBodies = used
        if gen == aliasTablesGeneration, cachedEntries != nil {
            cachedAliasTables = tables
            aliasCachesStamp = cachesStamp
            rewriteCatalogStamp = rewriteStamp
        }
        return tables
    }

    /// 两张别名表的推导本体(纯函数,selftest 覆盖):歌手表先推,歌名表按新推出的歌手表分桶。`rewrites` 是引擎的编目结论里
    /// 改写过的那些(上送写法那一层)。
    public nonisolated static func deriveLocalAliasTables(entries: [EnrichTitleAliases.Entry],
                                                         caches: LocalArtistAliases.MusicBrainzCaches,
                                                         rewrites: [ScrobbleRewriteFamilies.Rewrite] = [],
                                                         cataloguedArtists: Set<String> = [],
                                                         storedBody: (EnrichTitleAliases.LyricsRef) -> String? = { _ in nil })
        -> LocalAliasTables {
        let artists = LocalArtistAliases.derive(caches: caches, entries: entries)
        // derive 有好几个函数参数:必须写 `artistKey:` 标签,别写成尾随闭包。见 12 章决策 27。
        let titles = EnrichTitleAliases.derive(entries, artistKey: { LocalArtistAliases.canonicalArtistKey($0, table: artists) },
                                               storedBody: storedBody)
        // 撤出表、实体别名表在两张表之上算:族键用刚推出的两张表和撤出表折,跟灌进全局之后 familyKey 算的一样。
        let withdrawals = SongEntityFamilies.withdrawals(entries, artists: artists, titles: titles)
        let regroup = withdrawals.mapValues(\.key)
        let members = entries.compactMap { e -> SongEntityFamilies.Member? in
            guard let song = e.song, !song.isEmpty else { return nil }
            return .init(song: song, familyKey: PlayCountFold.baseFamilyKey(artist: e.artist, title: e.title,
                                                                            artists: artists, titles: titles, withdrawals: regroup))
        }
        let entities = SongEntityFamilies.derive(members)
        // 上送写法那一层在实体那一层之上算:族键到实体那一层为止,跟灌进全局之后 familyKey 去掉这一层算的一样。
        let entityKey = { (artist: String, title: String) -> String in
            let base = PlayCountFold.baseFamilyKey(artist: artist, title: title, artists: artists, titles: titles, withdrawals: regroup)
            return entities[base] ?? base
        }
        var songs: [String: Set<String>] = [:]
        for m in members {
            songs[entities[m.familyKey] ?? m.familyKey, default: []].insert(m.song)
        }
        return LocalAliasTables(artists: artists, titles: titles, entities: entities, withdrawals: withdrawals,
                                rewrites: ScrobbleRewriteFamilies.derive(rewrites, familyKey: entityKey, songs: songs),
                                rewriteDisplay: ScrobbleRewriteDisplay.derive(rewrites, catalogued: cataloguedArtists))
    }

    /// 缓存文件的 mtime。给"要不要重算派生表"这类判断用 —— 调用方自己存一份上次的值,
    /// 变了才重算(见 LastfmStatsService.refreshLocalCoversIfCacheChanged)。
    public static func cacheModifiedAt() -> Date? {
        mtime(of: cacheURL)
    }

    // ---- 解码调度(性能审计重构) --------------------------------------
    //
    // 问题形状:缓存是全库单文件(现 ~11.6MB/900+ 条,设计上永不清理、单调增长),引擎
    // 给**任何一首歌**写盘(新歌解析/译文回填/重打分/专辑预取最多 30 首逐个落盘)都 bump
    // mtime——原来 mtime 一变就在 @MainActor 上同步整读+decode,release 实测 32-47ms/次,
    // 专辑预取期约每 2s 一停,正撞 20Hz tick 和 30Hz 逐字填色,是播放中肉眼可见卡顿的最大
    // 单一来源。
    //
    // 现在:mtime 变化时**立即返回旧缓存**(与歌词本来就异步到达的语义一致),同时起一个
    // 带世代号的后台解码,完成后回主线程原子替换并经 onContentAdopted 回捅一次 poll ——
    // 陈旧窗口 ≈ 解码时长(几十 ms)+一次 poll 往返,不是被动等下一拍。调用方
    // (LocalPlaybackSource.apply)据 decodedContentVersion(**已解码代**的 mtime,不是
    // 文件即时 mtime)判断"要不要重灌引擎"——后台解码完成让版本推进,下一拍自然触发
    // reload 并命中新缓存。 不能拿文件 mtime 当触发键:stale 返回窗口里 mtime 已变而
    // 内容未换,拿它触发会把 lastEnrichMTime 提前推进,后台解码完成后再没有任何东西触发
    // reload,新歌词永远不上屏。
    //
    // 冷启动(cachedEntries == nil 且不是内存压力让出的)那一次也在后台解(decodeColdStart):主线程第一次要条目时
    // 最多等 coldDecodeFirstWait,平常早已解完,首帧照旧有词;等不到就先当「重建中」。
    // 其余一律后台:包括「歌词管理」改完之后的重读(reloadSoon)—— 精简索引已经 32MB,release 构建
    // 实测同步解一次 125~200ms,四个展示面一起卡;以及内存压力让出之后的重建(见 isRebuilding)。
    // 解码失败(文件损坏/半写状态)保留旧缓存不清空——下一拍 mtime 仍不等,自然重试。
    // 后台那一步手上有已解码那一版的校验值表时只解码变了的那几条(EnrichIndexDiff),派生索引和别名表只在各自的输入变了时
    // 重建,见 15 章决策 25。

    /// 「当前已解码内容」的版本。给 apply() 当重灌触发键(见上面那段注释),也是各处「缓存换了内容就重算」的触发键
    /// (`LocalPlaybackSource.enrichContentVersion`)。只拿来判相等。
    public struct ContentVersion: Equatable, Sendable, CustomStringConvertible {
        /// 整份缓存已解码那一代的 mtime。
        public let decoded: Date?
        /// 比已解码内容新的单条快照的 mtime;没有为 nil。
        public let playing: Date?
        /// 索引还没建好时查不到的,建好后要重来一次:每补这样一次加一(见 `EnrichCacheReader.settleDeferredLookups`)。
        public var indexed = 0

        public var description: String {
            "\(decoded.map { String($0.timeIntervalSince1970) } ?? "-")/\(playing.map { String($0.timeIntervalSince1970) } ?? "-")"
                + (indexed == 0 ? "" : "/\(indexed)")
        }
    }

    /// 两样一起进版本:单条快照一落盘就推进(不等整份写完);快照比整份新时后台解码采纳了新的一版也推进。
    /// 解完的那一版常常比快照旧(整份写盘期间正在播的那首又改过,引擎写完补写一次快照),这时只看快照的 mtime,版本不动,
    /// 按版本重算的消费方停在解码之前读到的旧内容上(见 08 章决策 71)。纯函数,selftest 覆盖。
    public nonisolated static func contentVersion(decodedMTime: Date?, freshPlayingMTime: Date?) -> ContentVersion {
        ContentVersion(decoded: decodedMTime, playing: freshPlayingMTime)
    }

    public static var decodedContentVersion: ContentVersion {
        var version = contentVersion(decodedMTime: cachedMTime, freshPlayingMTime: freshPlayingEntry()?.mtime)
        version.indexed = indexedRevision
        return version
    }

    /// `lyrimuse://debug/state` 的 `enrichCache`:已解码那一代、盘上那一版的 mtime,解没解到盘上那一版,内容版本。
    public static var debugState: [String: Any] {
        ["decodedMTime": cachedMTime.map { $0.timeIntervalSince1970 as Any } ?? NSNull(),
         "fileMTime": fileModificationDate.map { $0.timeIntervalSince1970 as Any } ?? NSNull(),
         "isCurrent": isCurrent,
         "contentVersion": decodedContentVersion.description,
         "diskReads": ["background": diskReadsInBackground, "main": diskReadsOnMain],
         "coldDecode": ["waited": coldDecodeAdopted.waited, "later": coldDecodeAdopted.later],
         "lookupIndexes": ["ready": cachedLooseIndex != nil && cachedLegacyLooseIndex != nil, "waited": lookupIndexesAdopted.waited,
                           "later": lookupIndexesAdopted.later, "deferredRetries": indexedRevision],
         "coverIndexesReady": coverLookupsReady]
    }

    /// 已解码的就是盘上此刻那一版(引擎刚写过、还没解完,或者内存压力让出之后还没重建时是 false)。读原样内容去改、
    /// 再交回去之前等它为真,别拿旧的一版去比对、去补没改的几块。
    public static var isCurrent: Bool {
        guard cachedEntries != nil, let decoded = cachedMTime else { return false }
        return decoded == fileModificationDate
    }

    /// 比已解码内容新、而且就是 key 这一首的单条快照(判据同 lookup:去掉 `~durN` 之后按 looseKey 认)。
    /// 查封面的几个函数用它,主缓存还没解码完时封面跟歌词一样拿得到。
    /// 单条快照对不上时再看待落盘条目(上一首、预取过的歌,整份最多攒 10 分钟才落盘),按 key 原样查。
    private static func freshPlayingEntry(forKey key: String) -> EnrichCacheEntry? {
        if let p = freshPlayingEntry(),
           playingSnapshotMatches(p.key, key) {
            return p.entry
        }
        return freshPendingEntries()?[key]
    }

    /// 比已解码内容新的待落盘条目;没有、比缓存旧、或解不开都是 nil。
    private static func freshPendingEntries() -> [String: EnrichCacheEntry]? {
        let url = EnrichPendingEntries.url
        guard let mtime = diskMTime(url) else { return nil }
        if let decoded = cachedMTime, mtime <= decoded { return nil }
        if let c = cachedPendingEntries, c.mtime == mtime { return c.entries }
        guard scopedDisk == nil, let file = readPendingEntries() else { return nil }
        diskReadsOnMain += 1
        cachedPendingEntries = (mtime, file.entries)
        return file.entries
    }

    /// 正在播放快照里 key 正好是这一条的那份,不管比已解码的内容新还是旧。只给正文小文件读不到时兜底:快照是完整
    /// 条目,正文都在。
    private static func playingSnapshot(forExactKey key: String) -> EnrichCacheEntry? {
        guard let mtime = diskMTime(playingEntryURL) else { return nil }
        if let c = cachedPlayingEntry, c.mtime == mtime { return c.key == key ? c.entry : nil }
        guard scopedDisk == nil, let file = readPlayingEntry() else { return nil }
        diskReadsOnMain += 1
        cachedPlayingEntry = (mtime, file.key, file.entry)
        return file.key == key ? file.entry : nil
    }

    /// 比已解码内容新的单条快照;没有、比缓存旧、或解不开都是 nil。
    private static func freshPlayingEntry() -> (key: String, entry: EnrichCacheEntry, mtime: Date)? {
        guard let mtime = diskMTime(playingEntryURL) else { return nil }
        if let decoded = cachedMTime, mtime <= decoded { return nil }
        if let c = cachedPlayingEntry, c.mtime == mtime { return (c.key, c.entry, mtime) }
        guard scopedDisk == nil, let file = readPlayingEntry() else { return nil }
        diskReadsOnMain += 1
        cachedPlayingEntry = (mtime, file.key, file.entry)
        return (file.key, file.entry, mtime)
    }

    private nonisolated static func readPlayingEntry() -> PlayingEntryFile? {
        FileIO.read(playingEntryURL).flatMap { FileIO.decodeJSON(PlayingEntryFile.self, from: $0, source: playingEntryURL) }
    }

    private nonisolated static func readPendingEntries() -> PendingEntriesFile? {
        let url = EnrichPendingEntries.url
        return FileIO.read(url).flatMap { FileIO.decodeJSON(PendingEntriesFile.self, from: $0, source: url) }
    }

    // ---- 盘上状态在后台取好(14 章决策 252) ----
    //
    // 播放轮询每一拍、Last.fm 统计 5 秒那一拍都要问主缓存、精简索引、单条快照、待落盘条目这四份文件的 mtime,
    // 后两份变了还要读。这些在轮询自己的后台队列上取好(`readDiskState`),回主线程用 `enterDiskState` /
    // `withDiskState` 交进来:期间这几份文件的 mtime、inode 都用取好的那份,单条快照、待落盘条目用取好时解出来的,
    // 主线程不 stat、不 open。换歌、缓存换代后由事件触发的自动查询(封面、认出的歌手)走 `withBackgroundDiskState`,
    // 当场在后台取一份再进段。不在这些段里的调用(用户点出来的歌词管理、外部编辑这类)照旧当场读盘,拿到的是此刻的值。

    /// 主线程手上那两份单条文件解到了哪一版,后台据此只在文件换了时才读。
    public struct DiskHint: Sendable {
        fileprivate let playingMTime: Date?
        fileprivate let pendingMTime: Date?
    }

    /// 后台取好的盘上状态。
    public struct DiskState: Sendable {
        fileprivate struct Stat: Sendable {
            let mtime: Date?
            let inode: UInt64?
        }
        fileprivate let cache: Stat
        fileprivate let index: Stat
        fileprivate let playingMTime: Date?
        /// 单条快照比 `DiskHint` 那一版新时解出来的内容;没变、不在、解不开为 nil。
        fileprivate let playing: PlayingEntryFile?
        fileprivate let pendingMTime: Date?
        fileprivate let pending: PendingEntriesFile?
        /// 别名表另读的几份文件:引擎三份 MusicBrainz 缓存、两份编目结论(上送写法那一层)。
        fileprivate let aliasCaches: ArtistIdentityCaches.Stamp
        fileprivate let rewrites: ScrobbleRewriteFamilies.Stamp?
    }

    /// `enterDiskState` 交回来的凭据,`leaveDiskState` 用它恢复进来之前的状态。
    public struct DiskScope {
        fileprivate let previous: DiskState?
    }

    /// 正在用的那份后台取好的盘上状态;nil = 当场读盘。
    private static var scopedDisk: DiskState?
    /// 交进来的后台读结果里带了几次解好的单条快照 / 待落盘条目(`debug/state` 的 `enrichCache.diskReads`)。
    private static var diskReadsInBackground = 0
    /// 主线程当场读单条快照 / 待落盘条目的次数(不在 `withDiskState` 段里的调用)。
    private static var diskReadsOnMain = 0

    public static var diskHint: DiskHint {
        DiskHint(playingMTime: cachedPlayingEntry?.mtime, pendingMTime: cachedPendingEntries?.mtime)
    }

    /// 在后台队列上调,别在主线程调。
    public nonisolated static func readDiskState(hint: DiskHint) -> DiskState {
        let playingMTime = mtime(of: playingEntryURL)
        let pendingMTime = mtime(of: EnrichPendingEntries.url)
        return DiskState(
            cache: fileStat(cacheURL), index: fileStat(indexURL),
            playingMTime: playingMTime,
            playing: playingMTime != nil && playingMTime != hint.playingMTime ? readPlayingEntry() : nil,
            pendingMTime: pendingMTime,
            pending: pendingMTime != nil && pendingMTime != hint.pendingMTime ? readPendingEntries() : nil,
            aliasCaches: ArtistIdentityCaches.stamp(), rewrites: ScrobbleRewriteFamilies.stamp())
    }

    /// 别名表另读的文件里哪一类变了。
    public enum AliasSidecarChange: Sendable {
        /// 编目结论(引擎每判一首新歌写一次):这首歌的「第 N 次」该马上并族。
        case rewrites
        /// MusicBrainz 缓存(歌手身份核对、Top 歌手统计这类后台任务写)。
        case identities
    }

    /// 别名表算好之后,它另读的那几份文件变了就作废它、交回是哪一类变了,调用方排一次重算。只在 `withDiskState` 段里用
    /// 后台取好的状态比(段外返回 nil、不碰盘)。这几份文件引擎写了不碰歌词缓存的条目,只靠采纳新一版缓存时比(见 adopt)
    /// 要等引擎下一次整份落盘,最长半小时。见 12 章决策 140。
    public static func dropAliasTablesIfSidecarsMoved() -> AliasSidecarChange? {
        guard let disk = scopedDisk, cachedAliasTables != nil else { return nil }
        let change: AliasSidecarChange
        if disk.rewrites != rewriteCatalogStamp {
            change = .rewrites
        } else if disk.aliasCaches != aliasCachesStamp {
            change = .identities
        } else {
            return nil
        }
        dropAliasTables()
        return change
    }

    /// 交进后台取好的状态,直到 `leaveDiskState`;两者必须成对(调用方放在 `defer` 里)。
    public static func enterDiskState(_ state: DiskState) -> DiskScope {
        if let p = state.playing, let m = state.playingMTime, cachedPlayingEntry?.mtime != m {
            cachedPlayingEntry = (m, p.key, p.entry)
            diskReadsInBackground += 1
        }
        if let p = state.pending, let m = state.pendingMTime, cachedPendingEntries?.mtime != m {
            cachedPendingEntries = (m, p.entries)
            diskReadsInBackground += 1
        }
        let scope = DiskScope(previous: scopedDisk)
        scopedDisk = state
        return scope
    }

    public static func leaveDiskState(_ scope: DiskScope) {
        scopedDisk = scope.previous
    }

    /// 此刻在 `withDiskState` / `enterDiskState` 段里。
    public static var isInDiskState: Bool { scopedDisk != nil }

    public static func withDiskState<T>(_ state: DiskState, _ body: () throws -> T) rethrows -> T {
        let scope = enterDiskState(state)
        defer { leaveDiskState(scope) }
        return try body()
    }

    private nonisolated static let backgroundDiskQueue = DispatchQueue(label: "me.yudaotor.lyrimuse.enrich-disk-state",
                                                                       qos: .userInitiated)

    /// 在串行后台队列上取一份此刻的盘上状态,回主线程在 `withDiskState` 段里跑 `body`;按调用顺序跑,取状态卡住时
    /// 后面的排着等,主线程不等。给轮询那一拍之外、事件触发的自动查询用(见 14 章决策 292)。
    public static func withBackgroundDiskState(_ body: @escaping @MainActor @Sendable () -> Void) {
        let hint = diskHint
        backgroundDiskQueue.async {
            let state = readDiskState(hint: hint)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { withDiskState(state, body) }
            }
        }
    }

    /// 这几份文件的 mtime:`withDiskState` 段里用后台取好的,段外当场 stat。
    private static func diskMTime(_ url: URL) -> Date? {
        guard let s = scopedDisk else { return mtime(of: url) }
        switch url {
        case cacheURL: return s.cache.mtime
        case indexURL: return s.index.mtime
        case playingEntryURL: return s.playingMTime
        case EnrichPendingEntries.url: return s.pendingMTime
        default: return mtime(of: url)
        }
    }

    private nonisolated static func fileStat(_ url: URL) -> DiskState.Stat {
        DiskState.Stat(mtime: mtime(of: url), inode: inode(of: url))
    }

    /// 每拍 poll 调一次:stat 文件,内容落后时安排后台解码(冷启动那一次见 `decodeColdStart`)。
    public static func refreshIfNeeded() {
        let mtime = fileModificationDate
        if mtime == cachedMTime { return }
        guard mtime != nil else {
            // 文件被删了(几乎只发生在手动清理):同步清空,行为与旧实现一致。
            dropDecoded()
            return
        }
        if cachedEntries == nil && !releasedUnderMemoryPressure {
            decodeColdStart()
        } else {
            // 压力让出之后重建走后台(见 releasedUnderMemoryPressure):同步解这份文件实测
            // 要 0.5 秒以上,主线程停这么久是四个展示面一起停;少一拍歌词只是这一拍查不到。
            // 解过的话两次整份重解之间至少隔一段(见 EnrichIndexRefreshPolicy),到点之后的轮询再解。
            guard releasedUnderMemoryPressure || EnrichIndexRefreshPolicy.shouldRedecode(
                hasDecoded: cachedEntries != nil, lastKick: lastDecodeKick, now: ProcessInfo.processInfo.systemUptime)
            else { return }
            releasedUnderMemoryPressure = false
            kickBackgroundDecode()
        }
    }

    /// 当前这首在解出来的那份里查不到:磁盘上那份更新、这一版还没为此提前解过,就不等间隔当场起一次后台重解。
    private static func redecodeSoonIfNewer() {
        let mtime = fileModificationDate
        guard EnrichIndexRefreshPolicy.shouldRedecodeOnMiss(fileMTime: mtime, decodedMTime: cachedMTime,
                                                            lastForcedMTime: missForcedMTime) else { return }
        missForcedMTime = mtime
        kickBackgroundDecode()
    }

    /// 歌词数据刚被改过(「歌词管理」保存/删除、采纳候选,经 forceReloadLyricsForCurrentTrack)时调:作废在飞的
    /// 旧结果、立刻起一次后台解码;解完经 onContentAdopted 捅一次 poll,那一拍按 decodedContentVersion 重灌歌词。
    /// 别改回在主线程同步解,理由见上面那段。
    public static func reloadSoon() {
        decodeGeneration += 1 // 作废在飞的后台解码结果
        inFlightGeneration = nil
        kickBackgroundDecode()
    }

    /// 缓存被内存压力让出、正在(或等着)后台重建,或者冷启动那次后台解码过了头一回的等待还没解完。这段时间 loadEntries
    /// 返回 nil 而不是同步解,LocalPlaybackSource 也不因为"内容版本变了"去重灌同一首歌(引擎里已经解析好的歌词照常显示)。
    static var isRebuilding: Bool {
        cachedEntries == nil && (releasedUnderMemoryPressure || inFlightGeneration != nil)
    }

    /// 整份解不开的那一版文件的 mtime(冷启动那次、后台那次都记)。
    private static var failedDecodeMTime: Date?

    /// 这一版文件是不是上次就没解开。mtime 取不到时不挡(那是文件不在,不是解不开)。纯函数,selftest 覆盖。
    public nonisolated static func decodeAlreadyFailed(mtime: Date?, failedMTime: Date?) -> Bool {
        guard let mtime else { return false }
        return mtime == failedMTime
    }

    /// 冷启动时主线程第一次要条目最多等多久。平常整份解完远用不了这么久,首帧照旧有词;锁屏、优先级被压到后台档时
    /// 解码要十几秒,等满就先当「重建中」(lookup 查不到、不同步解),解完回主线程采纳、捅一次 poll。见 02 章决策 304。
    public nonisolated static let coldDecodeFirstWait: TimeInterval = 2

    /// 冷启动那一次整份解码的结果:文件读不出或解不开时 `entries` 为 nil。
    fileprivate struct ColdDecoded: Sendable {
        let entries: EnrichEntries?
    }

    /// 正在后台跑的冷启动解码,连同起它时那一版文件的 mtime(取在读文件之前:rename 发生在 stat 与 read 之间时读到的是
    /// 更新的内容、记的是旧 mtime,下一拍会再解一次,方向安全)。
    private struct ColdDecode {
        let work: BoundedWaitBackgroundWork<ColdDecoded>
        let generation: Int
        let mtime: Date?
        let fromIndex: Bool
    }

    private static var coldDecode: ColdDecode?
    /// 冷启动解码是主线程等到的、还是后来回主线程收的(`debug/state` 的 `enrichCache.coldDecode`)。
    private static var coldDecodeAdopted = (waited: 0, later: 0)

    /// 冷启动要条目:后台那次还没起就起,主线程第一次最多等 `coldDecodeFirstWait`,解完了当场采纳;之后再问只看解完没有。
    /// 别改回在主线程上读文件、解码:被节流时一次要十几秒,整个 App 跟着停(见 02 章决策 304)。
    private static func decodeColdStart() {
        guard let run = startColdDecode(), let decoded = run.work.result(firstWait: coldDecodeFirstWait) else { return }
        finishColdDecode(generation: run.generation, decoded, waited: true)
    }

    /// 在跑的冷启动解码;还没有就起一个。别的后台解码在飞(`reloadSoon`、压力让出后的重建)、文件不在、这一版上次就解不开时
    /// 返回 nil。
    private static func startColdDecode() -> ColdDecode? {
        if let run = coldDecode, run.generation == decodeGeneration { return run }
        guard inFlightGeneration == nil else { return nil }
        let source = currentSource()
        guard source.mtime != nil, !decodeAlreadyFailed(mtime: source.mtime, failedMTime: failedDecodeMTime) else { return nil }
        lastDecodeKick = ProcessInfo.processInfo.systemUptime
        decodeGeneration += 1
        let gen = decodeGeneration
        inFlightGeneration = gen
        let url = source.url
        // 整份按映射读,几十 MB 的文件内容不拷进堆(见 15 章决策 22)。引擎换这份文件一律是新文件改名过来,不会原地截断。
        let work = BoundedWaitBackgroundWork<ColdDecoded>(work: {
            let data = FileIO.read(url, options: .mappedIfSafe)
            if let data, let entries = EnrichIndexDiff.decodeInBatches(data) {
                FileIO.succeeded("decode", url)
                return ColdDecoded(entries: entries)
            }
            return ColdDecoded(entries: data.flatMap { FileIO.decodeJSON([String: EnrichCacheEntry].self, from: $0, source: url) }
                .map { EnrichEntries($0) })
        }, finished: { decoded in
            finishColdDecode(generation: gen, decoded, waited: false)
        })
        let run = ColdDecode(work: work, generation: gen, mtime: source.mtime, fromIndex: source.isIndex)
        coldDecode = run
        return run
    }

    /// 收下冷启动解码的结果:主线程等到的那次(`waited`)和解完回主线程的那次都走这里,先到的收,另一次什么都不做。
    /// 被 `reloadSoon`、压力让出顶掉的不收。
    private static func finishColdDecode(generation gen: Int, _ decoded: ColdDecoded, waited: Bool) {
        guard let run = coldDecode, run.generation == gen else { return }
        coldDecode = nil
        if inFlightGeneration == gen { inFlightGeneration = nil }
        // 收没收下都接着看有没有索引要建:等本机封面查询的那几处(prepareCoverLookupsInBackground)靠它放行
        defer { buildMissingIndexes() }
        guard gen == decodeGeneration, cachedEntries == nil else { return }
        guard let all = decoded.entries else {
            // 同一版文件不再重试,等文件变了再说;解不开的是索引就作废这一版索引,下一次改读主缓存(见 currentSource)。
            failedDecodeMTime = run.mtime
            if run.fromIndex, let mtime = run.mtime { indexRejectedAt = mtime; failedDecodeMTime = nil }
            return
        }
        if waited { coldDecodeAdopted.waited += 1 } else { coldDecodeAdopted.later += 1 }
        adopt(entries: all, mtime: run.mtime, fromIndex: run.fromIndex, notify: !waited)
    }

    private static func kickBackgroundDecode() {
        guard inFlightGeneration == nil else { return } // 在飞的完成后,下一拍 poll 自然再 kick(2s 节拍天然节流)
        let source = currentSource()
        // 同一版文件上次就没解开:等文件变了再试,口径同冷启动那条路(见 failedDecodeMTime)。不挡的话每拍(2 秒)
        // 重读重解一遍几十 MB,而 App 一直停在旧的那一版。
        if Self.decodeAlreadyFailed(mtime: source.mtime, failedMTime: failedDecodeMTime) { return }
        lastDecodeKick = ProcessInfo.processInfo.systemUptime
        decodeGeneration += 1
        let gen = decodeGeneration
        inFlightGeneration = gen
        let url = source.url
        let fromIndex = source.isIndex
        let memos = indexMemos
        // 手上有已解码的那一版就只解码变了的那几条(见 EnrichIndexDiff),做不了再整份解
        let base = (entries: cachedEntries, generation: contentGeneration)
        Task.detached(priority: .utility) {
            let mtime = mtime(of: url)
            let refresh = FileIO.read(url, options: .mappedIfSafe).flatMap {
                EnrichIndexDiff.refresh($0, entries: base.entries)
            }
            // 派生索引也在这里建好,主线程接过去只换指针(见 DerivedIndexes);输入没变就沿用手上那份
            let derived = refresh.flatMap { r in r.derivedInputsChanged ? DerivedIndexes(r.entries, memos: memos) : nil }
            await MainActor.run {
                if inFlightGeneration == gen { inFlightGeneration = nil }
                guard gen == decodeGeneration else { return } // 被 reloadSoon/压力清空顶掉
                guard let refresh else {
                    // 失败保留旧缓存;记下这一版,文件变了才再试。解不开的是索引就作废这一版索引,下一次改读主缓存
                    // (同冷启动那条路)。
                    failedDecodeMTime = mtime
                    if fromIndex, let mtime { indexRejectedAt = mtime; failedDecodeMTime = nil }
                    return
                }
                // 增量是按 base 那一代算的,中间换过代(冷启动解完、压力让出)就作废,下一拍重来
                if refresh.changedKeys != nil, contentGeneration != base.generation { return }
                adopt(entries: refresh.entries, mtime: mtime, fromIndex: fromIndex, notify: true,
                      derived: derived.map(DerivedUpdate.replace) ?? .keep, aliasInputsChanged: refresh.aliasInputsChanged)
            }
        }
    }

    // ---- 本机封面查询的后台预备(12 章决策 97) ----

    /// 已经解码过一版(内存压力让出之后、冷启动还没解时为 false)。
    public static var hasDecodedEntries: Bool { cachedEntries != nil }

    /// 本机封面查询(`coverURL` / `albumVerifiedCoverURL` / `albumCoverURL`)要用的条目和派生索引都在手上。
    public static var coverLookupsReady: Bool {
        cachedEntries != nil && cachedLooseIndex != nil && cachedLegacyLooseIndex != nil
            && cachedCoverIndex != nil && cachedAlbumCoverIndex != nil
    }

    /// 等本机封面查询备好的回调;nil 表示没人在等。
    private static var coverLookupWaiters: [@MainActor () -> Void]?

    /// 把本机封面查询要用的东西在后台备好、回主线程换上:还没解过(冷启动)就起那次后台解码(已经在解的跟着它,不另解一份),
    /// 解完接着建索引。备好了(或者解不开、被顶掉)在主线程调 `done`。已经备好、`reloadSoon` / 压力让出后的重建在飞、文件不在、
    /// 这一版上次就解不开时不起,返回 false,调用方照旧当场查。
    public static func prepareCoverLookupsInBackground(_ done: @escaping @MainActor () -> Void) -> Bool {
        if coverLookupWaiters != nil {
            coverLookupWaiters?.append(done)
            return true
        }
        guard !coverLookupsReady else { return false }
        if cachedEntries == nil {
            guard !releasedUnderMemoryPressure, startColdDecode() != nil else { return false }
        }
        coverLookupWaiters = [done]
        buildMissingIndexes()
        return true
    }

    // ---- 派生索引只在后台建(12 章决策 227) ----

    /// 主线程查歌词条目、精确 key 没中、宽松索引还在后台建时,头一回最多等多久。平常建完用不了这么久,那首歌跟精确命中的一样
    /// 首帧有词;等不到就当查不到,建好后推进内容版本再来。跟 `coldDecodeFirstWait` 加起来短于看门狗起采的 3 秒。单测调成 0。
    public static var lookupIndexFirstWait: TimeInterval = 0.5

    private typealias IndexMemos = (loose: MemoTable, legacy: MemoTable, title: MemoTable, album: MemoTable, name: MemoTable)

    private static var indexMemos: IndexMemos {
        (looseKeyMemo, legacyLooseKeyMemo, titleCoverKeyMemo, albumCoverKeyMemo, nameLooseKeyMemo)
    }

    /// 后台重解时一次建齐的几份派生索引。
    private struct DerivedIndexes: Sendable {
        let lookups: LookupIndexes
        let covers: CoverIndexes

        init(_ all: EnrichEntries, memos: IndexMemos) {
            lookups = buildLookupIndexes(all, looseKeyMemo: memos.loose, legacyLooseKeyMemo: memos.legacy)
            covers = buildCoverIndexes(all, titleCoverKeyMemo: memos.title, albumCoverKeyMemo: memos.album, nameLooseKeyMemo: memos.name)
        }
    }

    /// 正在后台建的那一份:宽松索引(`lookups`,主线程可以等它)或封面索引(nil)。
    private struct IndexBuild {
        let generation: Int
        let lookups: BoundedWaitBackgroundWork<LookupIndexes>?
    }

    private static var indexBuild: IndexBuild?
    /// 有查询撞上索引还没建好、当成了查不到:`lookupsDeferred` 是宽松索引,`coversDeferred` 是封面索引。
    private static var lookupsDeferred = false
    private static var coversDeferred = false
    /// 补过几次这样的查询,进 `decodedContentVersion`。
    private static var indexedRevision = 0
    /// 冷启动的宽松索引是主线程等到的、还是后来回主线程收的(`debug/state`)。
    private static var lookupIndexesAdopted = (waited: 0, later: 0)

    /// 手上的条目缺哪份索引就在后台建哪份,一次建一份:先宽松索引(查歌词要用),再封面索引(有人查本机封面才建)。
    /// 都不缺、或还没有条目时放行等着的。已经在建的不重来。
    private static func buildMissingIndexes() {
        guard indexBuild == nil else { return }
        guard let all = cachedEntries else {
            // 冷启动解码还在飞:等它解完再来
            if coldDecode == nil { releaseCoverLookupWaiters() }
            return
        }
        let gen = indexInputsGeneration
        let memos = indexMemos
        if cachedLooseIndex == nil || cachedLegacyLooseIndex == nil {
            indexBuild = IndexBuild(generation: gen, lookups: BoundedWaitBackgroundWork(work: {
                buildLookupIndexes(all, looseKeyMemo: memos.loose, legacyLooseKeyMemo: memos.legacy)
            }, finished: { built in
                let current = gen == indexInputsGeneration
                indexBuild = nil
                if current, cachedLooseIndex == nil || cachedLegacyLooseIndex == nil {
                    lookupIndexesAdopted.later += 1
                    installLookupIndexes(built)
                }
                buildMissingIndexes()
                settleDeferredLookups()
            }))
        } else if !coverLookupsReady, coverLookupWaiters != nil || coversDeferred {
            indexBuild = IndexBuild(generation: gen, lookups: nil)
            Task.detached(priority: .userInitiated) {
                let built = buildCoverIndexes(all, titleCoverKeyMemo: memos.title, albumCoverKeyMemo: memos.album,
                                              nameLooseKeyMemo: memos.name)
                await MainActor.run {
                    let current = gen == indexInputsGeneration
                    indexBuild = nil
                    if current { installCoverIndexes(built) }
                    buildMissingIndexes()
                    settleDeferredLookups()
                }
            }
        } else {
            releaseCoverLookupWaiters()
        }
    }

    /// 下一拍再叫:放行可能发生在某次查询半路上,等着的那几处一叫就会再来查。
    private static func releaseCoverLookupWaiters() {
        guard let waiters = coverLookupWaiters else { return }
        coverLookupWaiters = nil
        DispatchQueue.main.async { MainActor.assumeIsolated { for done in waiters { done() } } }
    }

    /// 两份宽松索引在不在手上。不在就在后台建,头一回最多等 `lookupIndexFirstWait`;等不到记一笔(见 `settleDeferredLookups`)。
    /// 别改回在主线程整表现建:慢机器冷启动后第一首歌没精确命中时,一停就是好几秒。
    private static func lookupIndexesReady() -> Bool {
        if cachedLooseIndex != nil, cachedLegacyLooseIndex != nil { return true }
        buildMissingIndexes()
        if let build = indexBuild, build.generation == indexInputsGeneration,
           let built = build.lookups?.result(firstWait: lookupIndexFirstWait) {
            lookupIndexesAdopted.waited += 1
            installLookupIndexes(built)
            return true
        }
        lookupsDeferred = true
        return false
    }

    /// 两份封面索引在不在手上。不在就在后台建、记一笔,不等:封面晚一点出来不碍事。
    private static func coverIndexesReady() -> Bool {
        if cachedCoverIndex != nil, cachedAlbumCoverIndex != nil { return true }
        coversDeferred = true
        buildMissingIndexes()
        return false
    }

    /// 有查询撞上过索引没建好、现在建好了:推进内容版本、捅一次 poll,那几处按版本重来。
    private static func settleDeferredLookups() {
        let lookupsSettled = lookupsDeferred && cachedLooseIndex != nil && cachedLegacyLooseIndex != nil
        let coversSettled = coversDeferred && cachedCoverIndex != nil && cachedAlbumCoverIndex != nil
        guard lookupsSettled || coversSettled else { return }
        if lookupsSettled { lookupsDeferred = false }
        if coversSettled { coversDeferred = false }
        indexedRevision += 1
        onContentAdopted?()
    }

    /// 这一首精确 key 没有条目、宽松索引又还没建好,这会儿查到的「没有」不作数:正在放的同一首别拿它去重灌,不然屏上的歌词
    /// 会先空掉再回来。建好后内容版本推进,那时再来。
    public static func isAwaitingLookupIndexes(artist: String, title: String, album: String) -> Bool {
        guard let all = cachedEntries, cachedLooseIndex == nil || cachedLegacyLooseIndex == nil else { return false }
        let key = EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
        if all.contains(key) || freshPlayingEntry(forKey: key) != nil { return false }
        return !lookupIndexesReady()
    }

    /// 换下来的旧索引、旧记忆表各有几万条,交给后台释放。
    private static func installLookupIndexes(_ built: LookupIndexes) {
        let old = BackgroundRelease(cachedLooseIndex, cachedLegacyLooseIndex, looseKeyMemo, legacyLooseKeyMemo)
        cachedLooseIndex = built.loose
        cachedLegacyLooseIndex = built.legacyLoose
        looseKeyMemo = built.looseKeyMemo
        legacyLooseKeyMemo = built.legacyLooseKeyMemo
        old.inBackground()
    }

    private static func installCoverIndexes(_ built: CoverIndexes) {
        let old = BackgroundRelease(cachedCoverIndex, cachedAlbumCoverIndex, titleCoverKeyMemo, albumCoverKeyMemo, nameLooseKeyMemo)
        cachedCoverIndex = built.covers
        cachedAlbumCoverIndex = built.albumCovers
        titleCoverKeyMemo = built.titleCoverKeyMemo
        albumCoverKeyMemo = built.albumCoverKeyMemo
        nameLooseKeyMemo = built.nameLooseKeyMemo
        old.inBackground()
    }

    /// 上一次清空是不是内存压力让出的。
    ///
    /// 冷启动那次主线程先等一会儿后台解码(没有缓存就什么都查不到,见 `decodeColdStart`);
    /// 压力让出不一样 —— 它发生在**播放中**,同步解就是当场冻住主线程。文件已经涨到
    /// 上百 MB,`Data(contentsOf:)` 加 `JSONDecoder` 实测 0.5 秒起步,而压力事件在内存
    /// 紧张的机器上并不罕见,于是表现为"播着播着毫无征兆地卡死半秒"。
    private static var releasedUnderMemoryPressure = false

    /// 后台解码采纳新内容后的通知钩子(LocalPlaybackSource 注册成"捅一次 poll")——
    /// 不加它的话,内容推进要等下一拍 poll 才被看见,陈旧窗口是**两拍**(kick 一拍 +
    /// 发现一拍):播放档 ~4s、暂停档 ~12s,"暂停看这句歌词等译文"这个典型场景感知
    /// 明显变慢(对抗核实抓出的口径差)。钩子只在真的采纳了新内容时调。
    public static var onContentAdopted: (() -> Void)?

    /// 派生索引在这次采纳里怎么办:换成后台按新内容建好的、作废(由 `buildMissingIndexes` 在后台建)、或者沿用(输入没变,见
    /// EnrichIndexDiff)。
    private enum DerivedUpdate {
        case replace(DerivedIndexes)
        case invalidate
        case keep
    }

    /// `derived`:冷启动那次不带,索引留空、接着在后台建(先交解码结果,首帧的歌词不等索引)。`aliasInputsChanged` 为 false 时别名表
    /// 沿用。
    private static func adopt(entries: EnrichEntries, mtime: Date?, fromIndex: Bool = false,
                              notify: Bool = false, derived: DerivedUpdate = .invalidate,
                              aliasInputsChanged: Bool = true) {
        // 换指针是 O(1),**丢掉上一份不是**:这份字典是从上百 MB 的 JSON 解出来的,
        // 几十万条 `EnrichCacheEntry` 要逐条析构。直接赋值的话这笔析构就落在主线程上
        // (profile 里长这样:adopt 到 _DictionaryStorage.deinit 到 destroy for
        // EnrichCacheEntry),而四个展示面共用这条主线程,一次就是所有歌词一起顿一下。
        // 先把旧引用接住,交给后台队列去释放 —— 主线程这边只剩换指针。
        let previous = BackgroundRelease(cachedEntries)
        cachedMTime = mtime
        cachedEntries = entries
        contentGeneration += 1
        cachedFromIndex = fromIndex
        cachedBody = nil
        // 内容换了,派生索引跟着换:后台已经按新内容建好的直接用,输入没变的沿用,其余作废、接着在后台建
        switch derived {
        case .replace(let d):
            indexInputsGeneration += 1
            installLookupIndexes(d.lookups)
            installCoverIndexes(d.covers)
        case .invalidate:
            indexInputsGeneration += 1
            let old = BackgroundRelease(cachedCoverIndex, cachedAlbumCoverIndex, cachedLooseIndex, cachedLegacyLooseIndex)
            cachedCoverIndex = nil
            cachedAlbumCoverIndex = nil
            cachedLooseIndex = nil
            cachedLegacyLooseIndex = nil
            old.inBackground()
        case .keep:
            break
        }
        // 别名表还读引擎那三份 MusicBrainz 缓存:歌手身份核对、Top 歌手统计这类后台任务只写它们、不碰条目,
        // 只按条目判的话,它们的更新要等下一首新歌入库、整份重解或重启才接得住。
        if aliasInputsChanged || (cachedAliasTables != nil && ArtistIdentityCaches.stamp() != aliasCachesStamp) {
            dropAliasTables()
        }
        // 上送写法那一层还读引擎的编目结论:引擎每判一首新歌就写它,同样不碰条目。
        if cachedAliasTables != nil && ScrobbleRewriteFamilies.stamp() != rewriteCatalogStamp {
            dropAliasTables()
        }
        previous.inBackground()
        if notify { onContentAdopted?() }
        // 这一版自带索引:之前撞上没建好的那几次现在能答了
        settleDeferredLookups()
    }

    /// 内存压力时把全量缓存让出去(解码后的全曲库歌词字符串常驻 ~21MB,而稳态消费只有
    /// 当前 1 个 key)。清空之后下一拍 poll 在后台重建(见 releasedUnderMemoryPressure)。 如实说明让出的
    /// 时效(对抗核实订正):**有快照在轮询**的状态下,下一拍(2-10s)就会冷启动式重建,
    /// 让出只有一拍;真正长效的让出发生在**空闲态**(无播放时 poll 是 10s 档且 lookup
    /// 不消费)。只订「严重」:警告级别并不罕见,让出的十几 MB 一拍之后就重建回来,重建还要临时多占内存;
    /// 别把 `.warning` 加回来。见 15 章决策 28。
    /// 世代号必须一并推进:不推进的话,清空瞬间还在飞的后台解码回来会把刚让出的缓存
    /// 原样灌回,极端时序(清空→冷路径同步解到新版→更旧的在飞结果后到)还会把内容
    /// 倒退一版(对抗核实抓出的竞态)。
    public static func installMemoryPressureRelief() {
        guard memoryPressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.critical], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                decodeGeneration += 1
                inFlightGeneration = nil
                releasedUnderMemoryPressure = true
                dropDecoded()
            }
        }
        source.resume()
        memoryPressureSource = source
    }

    /// 清空解出来的那一份和跟着它走的全部派生表。旧的一律交后台析构:几万条 `EnrichCacheEntry` 在主线程上直接置空会逐条释放,
    /// 内存「严重」紧张时能停三十秒以上(15 章决策 218)。新加跟条目同寿命的表时,这里两处都要写上。
    private static func dropDecoded() {
        let old = BackgroundRelease(cachedEntries, cachedCoverIndex, cachedAlbumCoverIndex, cachedChartLinkIndex,
                                    cachedLooseIndex, cachedLegacyLooseIndex, cachedSongIndex)
        cachedMTime = nil
        cachedEntries = nil
        contentGeneration += 1
        cachedCoverIndex = nil
        cachedAlbumCoverIndex = nil
        cachedChartLinkIndex = nil
        cachedLooseIndex = nil
        cachedLegacyLooseIndex = nil
        indexInputsGeneration += 1
        cachedSongIndex = nil
        dropAliasTables()
        old.inBackground()
    }

    /// 作废本机别名表,旧的交后台析构。
    private static func dropAliasTables() {
        let old = BackgroundRelease(cachedAliasTables)
        cachedAliasTables = nil
        aliasTablesGeneration += 1
        old.inBackground()
    }

    private static func loadEntries() -> EnrichEntries? {
        // 常规读取路径不再自己 stat/解码:poll 每拍的 refreshIfNeeded() 负责推进内容。
        // 这里兜一层"从未加载过"(App 启动后第一次消费先于第一拍 poll,或设置窗的
        // LastfmStatsService 独立调进来):同冷启动那一拍,后台解、主线程只等头一回(decodeColdStart)。
        // 内存压力让出之后别在这里解:那正是 releasedUnderMemoryPressure 要避开的 0.5 秒冻结,
        // 而 11 个调用点(封面、平台链接、lookup……)任何一个先到都会把它绕过去。拿 nil 的调用方
        // 在重建完那一拍(onContentAdopted → poll,封面那条经 enrichContentVersion)会再来。
        if cachedEntries == nil, !releasedUnderMemoryPressure { decodeColdStart() }
        return cachedEntries
    }
}

extension EnrichCacheReader.LocalAliasTables {
    /// 盘上记的旧表(`lyrimuse-lastfm-alias-baseline.json`)没有 `rewriteDisplay`,缺了当空表读:整份解不开会被当成没有记录,
    /// 启动时几千个写法的次数全被标过期。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        artists = try c.decode([String: String].self, forKey: .artists)
        titles = try c.decode([String: [String: String]].self, forKey: .titles)
        entities = try c.decode([String: String].self, forKey: .entities)
        withdrawals = try c.decode([String: SongEntityFamilies.AliasWithdrawal].self, forKey: .withdrawals)
        rewrites = try c.decode([String: String].self, forKey: .rewrites)
        rewriteDisplay = try c.decodeIfPresent([String: ScrobbleRewriteDisplay.Entry].self, forKey: .rewriteDisplay) ?? [:]
    }
}

/// 实体 id → 同曲各写法的 key(按键排好),放在 `MappedTable` 里。
struct SongIndex: Sendable {
    private let table: MappedTable

    init(_ index: [String: [String]]) {
        let builder = MappedTableBuilder(expected: index.count)
        var w = RecordWriter()
        for (song, keys) in index {
            w.reset()
            w.put(keys as [String]?)
            w.bytes.withUnsafeBytes { _ = builder.append(song, $0) }
        }
        table = builder.finish() ?? .empty
    }

    subscript(song: String) -> [String]? {
        table.find(song).flatMap { var r = RecordReader(table.value(at: $0)); return r.strings() }
    }
}
