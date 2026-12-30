import Foundation
import Combine
import CoreGraphics
import ImageIO
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "local")

// 本地播放数据源:音乐本来就在这台 Mac 上放,没道理还要绕一圈公网——播放位置/进度靠
// AppleScript 本地轮询问 Music.app 本身要(零网络、零延迟,见 MediaControlClient.swift),
// 歌词靠读引擎已经解析好、写在磁盘上的那份缓存(同样零网络)。
@MainActor
public final class LocalPlaybackSource: ObservableObject {
    public static let shared = LocalPlaybackSource()

    @Published public private(set) var title: String = ""
    @Published public private(set) var artist: String = ""
    @Published public private(set) var album: String = ""
    /// 这首是 MV。Apple Music 与 Kaset 看快照的 `isMusicVideo`(Kaset 的判据见 `KasetPlayerInfo.isMusicVideo`),网页播放器
    /// 看探针交出的视频类型(`noteBrowserVideo`)。界面专辑位写「MV」、播放状态的 `music_video`(引擎按时长未知解析歌词)、
    /// MV 时间轴都看它,不进任何缓存 key。判据见 `musicVideoTrackKey(...)`。
    @Published public private(set) var isMusicVideo: Bool = false
    /// 播放器没报专辑时,这首在 YouTube Music 上登记的专辑(用 Kaset 放的歌,引擎存进缓存的,见
    /// `EnrichCacheReader.youtubeMusicAlbum`)。只给界面专辑位用(`displayAlbum`),不进任何缓存 key。
    @Published public private(set) var youtubeMusicAlbum: String = ""
    /// 播放器没报专辑、YouTube Music 上也没有专辑时,这一版是不是 MV 版本(用 Kaset 放的歌,引擎判的,见
    /// `EnrichCacheReader.youtubeMusicIsMV`)。只给界面专辑位写「MV」,不碰 `isMusicVideo` 那一套(歌词时长、MV 时间轴);
    /// Kaset 这一拍放的是不是视频版另按它的读数认(`KasetPlayerInfo.isMusicVideo`),进的是 `isMusicVideo`。
    @Published public private(set) var youtubeMusicIsMV: Bool = false
    @Published public private(set) var isPlayingNow: Bool = false
    /// 播放器说在放、声音还没走起来(`MediaControlSnapshot.isWaitingToPlay`:加载、前贴片广告、卡住;目前 Kaset 与 KKBOX 报)。
    /// 灵动岛掉歌名据此等声音走起来再判(`NotchTrackDropTracker`)。
    @Published public private(set) var isWaitingToPlay: Bool = false
    /// 播放控制此刻会被拦下时,屏上这首是哪个播放器的(bundle id,认不出是空串);不拦下是 nil。判据见
    /// `MusicPlaybackController.controlsWithheld`,每拍轮询收尾时刷新。
    @Published public private(set) var playbackControlsWithheldBundleID: String?
    /// 在放的播放器此刻把上一首 / 下一首 / 跳转里的哪几条标成了不可用(只看内置播放器表以外的 App 和网页,已过防抖,见
    /// `PlayerCommandAvailability`、`PlayerCommandGate`)。这几条不发,各展示面画灰、进度条不能拖。
    @Published public private(set) var blockedCommands: Set<PlayerCommand> = []
    @Published public private(set) var currentLine: SyncedLyricLine?
    @Published public private(set) var nextLineText: String?
    /// 下一行摆在哪一边(见 SyncedLyricLine.side)——**独立于 currentLine?.side**,不能假定
    /// 下一句跟当前句是同一位演唱者(悬浮窗"下一句预览"对唱分栏 bug)。
    @Published public private(set) var nextLineSide: LyricDuet.Side?
    /// 下一行的罗马音/译文——跟 currentLine 上同名字段同一对查找函数算出来的,不是简化版。
    /// `currentLine` 为 nil 时(前奏/间奏「•••」下方没有当前行陪衬),那句其实是接下来的
    /// 第一句本身,该按正常行的规格展示这两项,见 LyricsOverlayView.lyricsCard。
    @Published public private(set) var nextLineRomanization: String?
    @Published public private(set) var nextLineTranslation: String?
    /// 下一行的逐词分组(见 `LyricsSyncEngine.TickResolution.nextWordGroups`):`currentLine` 为 nil
    /// 时悬浮歌词用它把罗马音逐词标在那句底下,跟它变成当前行之后的排版一致。
    @Published public private(set) var nextLineWordGroups: [SyncedLyricWordGroup]?
    // "歌词窗口"(完整可滚动歌词列表)用——跟 currentLine/nextLineText 同一拍(fastTick)
    // 算出来,只在真的换了行时才重新赋值(见 fastTick())。allLines 换歌时才重新构造一次
    // (reloadCurrentLyrics()),不需要每 tick 重算——歌词内容本身在同一首歌播放期间不变。
    @Published public private(set) var currentLineIndex: Int?
    /// 歌词窗口的滚动锚(AM 式"滚动先于染色"):一句唱完、下一句还没开始的
    /// 空档里先指向下一行,染色仍看 currentLineIndex。语义与三种空档的划分见
    /// LyricsSyncEngine.scrollLeadIndex;这里跟 currentLineIndex 同一套 tick、同一条
    /// "只在真的变化时才赋值"纪律。
    @Published public private(set) var scrollLineIndex: Int?
    /// 歌词窗口:跟当前行重叠着、还没唱完的前几行(对唱 / 背景人声唱进下一句),升序,平时是空数组。
    /// 语义见 LyricsSyncEngine.TickResolution.overlappingIndices;同一套 tick、同一条"只在真的变化时才赋值"纪律。
    @Published public private(set) var overlappingLineIndices: [Int] = []
    /// 单行展示面(悬浮歌词 / 灵动岛 / 菜单栏 / 触控栏)各自此刻该显示的内容(按各自宽度断句,见
    /// LyricsSyncEngine.surfaceTick)。没开「按宽度重新断句」或那个面还没报宽度时,跟 currentLine / compactLine /
    /// nextLine* 那一套逐行结果相同。
    @Published public private(set) var overlayLyrics = LyricsSyncEngine.SurfaceLyrics.empty
    @Published public private(set) var notchLyrics = LyricsSyncEngine.SurfaceLyrics.empty
    @Published public private(set) var menuBarLyrics = LyricsSyncEngine.SurfaceLyrics.empty
    @Published public private(set) var touchBarLyrics = LyricsSyncEngine.SurfaceLyrics.empty
    /// 菜单栏自适应宽度给整首定的起步槽宽(文字部分):开了按宽度断句是整首最宽的一行(LyricsSyncEngine.widestRow),
    /// 没开是按 `MenuBarSlotPolicy.songRowQuantile` 取的那一行(LyricsSyncEngine.rowWidth)。nil = 还不知道,或此刻没人用
    /// (`trackSongWidth`)。
    @Published public private(set) var menuBarSongRowWidth: CGFloat?
    /// 悬浮歌词整首最宽的那一段:主行,开着读音 / 译文时连它的整行罗马音和译文行一起量(不算下一句)。「上下交替」拿它定两行那一块的宽,
    /// 每句带译文时块宽也一首歌里不变,见 04 章决策 91、98。nil = 还不知道,或此刻没人用(`trackSongWidth`)。
    @Published public private(set) var overlayWidestMainRow: CGFloat?
    /// 单行展示面(灵动岛 / 菜单栏)该显示的那一行(「唱完就切到下一句,
    /// 好提前看到歌词跟唱」)。跟 currentLine 的区别是**唱完就切走**;长间奏中段为 nil,
    /// 由 compactShowsPlaceholder 区分成因。规则见 CompactLyricLead —— 它跟歌词窗口的
    /// scrollLineIndex 是两套,别混(多行有「•••」可停靠,单行没有)。
    @Published public private(set) var compactLine: SyncedLyricLine?
    /// compactLine == nil 的成因:true = 唱完了、下一句还早(画 ♪);false = 压根还没有
    /// 可显示的行(交给各展示面既有的空态分支:搜索中 / 无歌词 / 广告 / 纯音乐…)。
    @Published public private(set) var compactShowsPlaceholder: Bool = false
    /// compactLine 总共会显示多久(毫秒),给菜单栏跑马灯配速。见 CompactLyricLead.displayDurationMs。
    @Published public private(set) var compactDwellMs: Int?
    /// compactLine 出现之后、开唱之前那段"已显示但还没染色"的提前量(毫秒)。菜单栏跑马灯
    /// 拿它当"起步前至少等多久" —— 没染色就不该滚。见 CompactLyricLead.leadInMs。
    @Published public private(set) var compactLeadInMs: Int?
    @Published public private(set) var allLines: [LyricsWindowLine] = []
    // 歌词间奏点(歌词窗口的「•••」):整首歌的间奏位置换歌时算一次;
    // "此刻在不在间奏里"跟 currentLineIndex 一样只在真的变化时赋值(歌词那一拍判定)。
    @Published public private(set) var lyricsGapMarkers: [LyricsGapMarker] = []
    @Published public private(set) var currentGapIndex: Int?
    /// `currentGapIndex` 的不设门槛版本——悬浮歌词兜底用(它没有"沿用上一行"这条退路,
    /// `currentLine` 一旦为 nil 就必须画点什么,门槛只对"值不值得在歌词窗口插一整排三点"
    /// 有意义)。见 `LyricsSyncEngine.gapWindow(after:applyMinimumDuration:)`。
    @Published public private(set) var rawGapWindow: LyricsGapWindow?
    /// 当前行的逐字填色是否已经**完全定格**(所有词/组的过渡带都越过了 [0,1],继续按帧
    /// 重算不会再改变任何像素)。悬浮歌词的 TimelineView 用它做 paused 条件 —— 行尾拖延、
    /// 以最后一行收尾的间奏/曲末期间视觉零变化,不该让 30Hz 的表继续空转。每行至多翻转
    /// 两次(开始填色时 false、填完 true),跟其它 @Published 一样只在真的变化时赋值。
    /// 行级歌词(没有逐字数据)恒为 true —— 那条路径压根没有按帧填色的表可停。
    @Published public private(set) var currentLineFillSettled: Bool = true
    // 当前曲目是否已经解析出任何歌词内容(syncEngine.hasContent 的转发)——只用来跟
    // "currentLine 恰好是 nil"这种正常情况(整曲还没到第一句歌词、两句歌词间的空档)
    // 区分开。引擎对一首没见过的歌是异步解析的(见 lyrimuse-engine/enrich.go
    // trackEnrichment),没解析完之前磁盘缓存里根本没有这个 key,reloadCurrentLyrics()
    // 只能拿到空字符串——这时 hasLyricsContent 为 false,UI 据此判断"这是还没解析出来"
    // 而不是"这首歌就是没歌词/正在间奏"。
    @Published public private(set) var hasLyricsContent: Bool = false
    // 联网查过了、至少一个源(目前是 lrclib)明确说这首歌是纯音乐——补上,
    // 跟 hasLyricsContent 是两个不同维度:hasLyricsContent==false 本身分不清是"还没
    // 解析完"还是"解析完了但真没歌词",这个字段专门标记后一种情况里"有明确依据"的那
    // 一类(而不是"所有源都没搜到"这种更含糊、可能只是没搜对的情况)。UI 侧靠这个字段
    // 决定要不要显示"纯音乐"而不是笼统的占位符——见各 View 里 lyricContent/mainLine
    // 的分支顺序,这个判断必须排在"还在搜索中"那个分支之前,不然一首已经确认是纯音乐
    // 的歌会在播放期间一直卡在"搜索歌词中…"、永远不会显示出这个更准确的结论。
    @Published public private(set) var isCurrentTrackInstrumental: Bool = false
    /// 联网解析已经跑完一轮,但一句歌词都没拿到。
    ///
    /// 跟 hasLyricsContent==false 的区别就是"搜没搜过":没有它的话,一首查遍所有源都
    /// 找不到歌词的歌,只要还在播,界面就会**永远**停在"搜索歌词中…"——那句话在第 3 秒
    /// 是实话,在第 3 分钟就是假话了。判据是缓存条目里的解析时刻(见
    /// EnrichCacheLyrics.resolved)。
    ///
    /// 跟 isCurrentTrackInstrumental 互斥:纯音乐是"有依据地确认没有歌词",比这个更精确,
    /// 所以那一档单独判、并且排在前面(见各 View 的分支顺序)。
    @Published public private(set) var currentTrackHasNoLyrics: Bool = false

    /// 这一条的词只来自播放器推来的字幕或单集自带的文字稿(微信读书、「播客」、Spotify 播客单集),不查歌词缓存:没有就是没有文字稿,
    /// 搜到的歌词也显示不出来,各处不给「搜索歌词…」、「暂无歌词」换成「暂无文字稿」。QQ 音乐、酷狗、酷我的有声节目字幕来自歌词缓存,不算。
    @Published public private(set) var currentTrackUsesTranscript: Bool = false
    /// 正在听声音给文字稿对时(`PodcastTranscriptAligner`):这时没有词不说「暂无文字稿」。
    @Published public private(set) var isAligningTranscript = false
    public func setTranscriptAligning(_ on: Bool) { if on != isAligningTranscript { isAligningTranscript = on } }

    /// 屏上这个播客单集插了广告,文字稿的时间对不上;没插、不是单集为 nil。歌词窗口据此说原因(`SpotifyEpisodes.MissingTranscriptAdvice`)。
    @Published public private(set) var episodeInsertedAds: SpotifyEpisodes.InsertedAds?

    /// 没有时间戳的纯文本歌词兜底——加,只在"这首歌真的没有能同步显示的版本,
    /// 但用户在「搜索候选歌词」弹窗里采纳过一条明确标了 PlainTextOnly 的候选"时非空(见
    /// EnrichCacheReader.EnrichCacheLyrics.plainLyrics / 引擎侧
    /// enrichEntry.PlainLyrics 头注)。桌面悬浮歌词/灵动岛这些依赖时间戳逐字/逐行高亮的
    /// 展示面**不读**这个字段,继续如实显示"无歌词"——只有「歌词窗口」认它,当静态文字
    /// 展示。恒为空串时代表"没有这份兜底",不是"还没加载完",跟 currentTrackHasNoLyrics
    /// 一样以 EnrichCacheLyrics.resolved 为准。
    @Published public private(set) var currentTrackPlainLyrics: String = ""

    /// 完整歌词窗口末尾「创作者：…」的名单(`LyricSongwriters.shown`):引擎存的 Apple 名单优先,没有时取
    /// 歌词正文署名行里的作词 / 作曲者(`LyricsSyncEngine.creditSongwriters`)。没有能同步显示的歌词时为空。
    @Published public private(set) var currentTrackSongwriters: [String] = []
    /// 正在显示的这份歌词(播放器自家那份、主歌词、纯文本兜底里实际显示的那个)要跟着显示的出处,没有为 nil。见 `LyricsCredit`。
    @Published public private(set) var currentLyricsCredit: LyricsCredit?

    /// 引擎报告"这一轮什么都没查到,是因为网络不通"(见 EngineStatus)。
    ///
    /// 跟 currentTrackHasNoLyrics 是互补的两半:那个是"查过了,这首歌没有",这个是
    /// "根本没查成"。没有它的话,断网时界面会一直停在"搜索歌词中…" —— 而那句话在
    /// 断网状态下永远不会有下文。
    @Published public private(set) var engineNetworkDown: Bool = false
    /// 歌词引擎的常驻进程一直不在(`EngineLivenessTracker`,有宽限)。展示面拿它把「搜索歌词中…」换成「歌词引擎未运行」:
    /// 引擎不在就没人去搜,那句话不会有下文。见 15 章决策 115。
    @Published public private(set) var engineNotRunning: Bool = false
    private var engineLiveness = EngineLivenessTracker()
    /// 本机验证用(`debug/engine-alive`):nil = 照实探测;true / false = 把每拍的探测结果当成在 / 不在,宽限照算。
    private var engineDaemonPresenceOverride: Bool?
    /// `refreshEngineHealth` 派出的那次后台读还没回来;没回来就不再派(磁盘卡住时不堆积)。
    private var engineStatusReadInFlight = false
    // Spotify 广告插播——补上:media-control 自己的文档确认广告播放时 album
    // 字段恒为空字符串,靠"当前是 Spotify 在报告 + album 为空"这个信号判断(见
    // apply() 里的计算);跟 isCurrentTrackInstrumental 同一个优先级问题,必须排在
    // "还在搜索中"分支前面——否则一段广告会在整段广告期间一直卡在"搜索歌词中…"
    // (广告的标题/歌手压根不会被写进歌词缓存,见 lyrimuse-engine/enrich.go trackEnrichment
    // 的对应守卫,hasLyricsContent 永远拿不到内容)。
    @Published public private(set) var isCurrentTrackAdBreak: Bool = false
    /// QQ 音乐、酷狗、酷我、波点这一首判成了有声书 / 有声节目(QQ 见 QQSpokenAudio,另外三家见 EnrichCacheReader.kugouSpokenVerdict、
    /// kuwoSpokenVerdict、bodianSpokenVerdict):字幕照常显示,Discord 不显示,引擎不当歌。
    @Published public private(set) var isCurrentTrackSpokenAudio: Bool = false
    /// 会判有声内容的播放器。歌手栏装字幕的听书播放器(`PlayerSubtitles`)放的都是有声内容,「播客」报过来的只有带本机文字稿的单集
    /// (`ApplePodcastTranscripts`),都不用等结论。Spotify 不在这里:它只有播客单集算,按 `SpotifyEpisodes` 认。
    static let spokenAudioPlayers: Set<String> = [PlaybackPlayer.qqMusic.bundleIdentifier, PlaybackPlayer.kugou.bundleIdentifier,
                                                  PlaybackPlayer.kuwo.bundleIdentifier, PlaybackPlayer.weread.bundleIdentifier,
                                                  PlaybackPlayer.applePodcasts.bundleIdentifier, BodianPlayerInfo.bundleID]
    /// 这一首(身份)的结论;nil = 还没判出来。不是上面那几家时 key 为 nil。
    private var spokenAudioKey: String?
    private var spokenAudioVerdict: Bool?
    /// 这一首(身份)从什么时候开始等结论,见 spokenAudioPendingUntil。
    private var spokenAudioKeySince: Date?
    /// 换到 QQ、酷狗的新一首之后,结论没到时 Discord 最多保持上一份这么久(实测 QQ 的结论 0.4 秒左右到)。
    public static let spokenAudioPendingSecs: TimeInterval = 2

    /// QQ、酷狗这一首还在等是不是有声节目的结论:等到什么时候;不在等为 nil。Discord 这段时间保持上一份,别先把一集有声节目
    /// 显示出去(见 DiscordPresenceController)。
    /// Spotify 网页版放的是歌还是播客单集没认出来时同样要等。
    public func spokenAudioPendingUntil(now: Date) -> Date? {
        if let until = SpotifyWebEpisodeProbe.shared.pendingUntil(bundleID: lastSnapshot?.bundleIdentifier, now: now) { return until }
        guard spokenAudioKey != nil, spokenAudioVerdict == nil, let since = spokenAudioKeySince else { return nil }
        let until = since.addingTimeInterval(Self.spokenAudioPendingSecs)
        return now < until ? until : nil
    }
    /// 这条广告在这次插播里是第几条、一共几条(灵动岛显示出来)。
    ///
    /// 只有 **YouTube Music 网页广告**给得出 —— 它自己把「赞助商广告 1/2 ·」写在页面的广告
    /// 徽章上,探针顺路读回来(`YouTubeMusicAdProbe.Reading.adSlot`)。Spotify(原生和网页)
    /// 没有这个东西,恒 nil;英文界面的 "Ad 1 of 2" 也抓不到(探针只认斜杠写法,见那边头注)。
    /// **拿不到就是 nil,界面上那一段不画** —— 同「时长未知不画倒计时」那条纪律,不编数字。
    ///
    /// 跟着 `isCurrentTrackAdBreak` 一起收:广告一结束必须清掉,否则下一首歌的卡片上会
    /// 挂着上一次插播的「1/2」。
    @Published public private(set) var currentAdSlot: YouTubeMusicAdProbe.AdSlot? = nil
    /// 「广告中」那一行的倒计时从哪来(`AdCountdown`)。跟着 `isCurrentTrackAdBreak` 一起收:不在广告里恒为 `.track`。
    @Published public private(set) var adCountdown: AdCountdown = .track
    // 当前曲目已生效的歌词时间轴校正值(毫秒),直接转发 syncEngine.offsetMs。别在外面按「歌手|歌名」
    // 自己拼 key 去 LyricsOffsetStore 查:那边的 LyricsOffsetStore.trackKey 还拼了一段内容指纹,拼不对就永远查到 0。
    //
    // 这个值是**实际生效的总偏移** = 全局基准 + 这首歌的微调
    // (见 LyricsOffsetStore.effectiveOffset)。所有"把歌词时间轴对齐到播放位置"的地方
    // 都该用它 —— 逐字填色算当前毫秒、点某一行反算 seek 目标,用的都必须是引擎真正在
    // 用的那个数。想显示/重置"这首歌调了多少"请用下面的 trackLyricsOffsetMs。
    @Published public private(set) var currentLyricsOffsetMs: Int = 0
    // 上面那个总偏移里**只属于这首歌**的那一半(不含全局基准)。
    //
    // 菜单里偏移那一行的数值和 ↺ 归零认它:显示总和的话,归零后数字停在全局基准上,对不上操作。
    @Published public private(set) var trackLyricsOffsetMs: Int = 0
    /// 总偏移里挂在这份歌词上的那几档(单曲 + 电台,都按歌词指纹存):换一份歌词就不算数。歌词管理的候选预览扣它。
    public private(set) var lyricsBoundOffsetMs = 0
    // "歌词窗口"背景用的模糊封面图——原始图片数据(JPEG/PNG),不是 NSImage:
    // LyrimuseCore 这一层刻意不引入 AppKit/SwiftUI(见 Package.swift 的单向依赖注释),
    // 解码成 NSImage/Image 交给 lyrimuse 主 App target 的 View 自己做。只在换歌那一刻
    // 异步取一次(见 apply()/fetchArtworkForCurrentTrack()),不是每 2 秒轮询的一部分。
    // 换上 / 清掉都交给播放状态文件(引擎用它定封面,不再自己取),同一张图不重复落盘。
    @Published public private(set) var artworkData: Data? {
        didSet { PlaybackStatePublisher.shared.noteArtwork(artworkData) }
    }
    // 从 artworkData 里算出来的单一平均色(十六进制 #RRGGBBAA)——供"跟随封面"外观模式
    // 用作悬浮歌词的动态高亮色。跟 artworkData 同一时刻算好、同一套 expectedKey 换歌
    // 校验(见 fetchArtworkForCurrentTrack()),不是每次渲染都现算。只存十六进制字符串
    // 不存 Color/NSColor——这一层刻意不引入 AppKit/SwiftUI(见 Package.swift 的单向
    // 依赖注释),转成 Color 交给 lyrimuse 主 App target(PlaybackCoordinator)做,跟
    // AppSettings 里所有颜色字段都是"存 hex、用的地方再转 Color"同一个既有模式。
    //
    // 从 artworkAccentHex 改名成这个,同时把"提亮"从这里挪走了 —— 这里
    // 现在是**未经任何调整的原始均值**。原因见下面 accentAgainstStroke 的注释:两个消费面
    // (灵动岛永远深底 / 桌面悬浮歌词背景未知)对"这个颜色该多亮"的要求正好相反,在源头
    // 提前统一成一个"够亮"的值,等于替桌面那一侧做了错误的决定。各自的处理放在
    // PlaybackCoordinator,那里才知道自己是哪个面。
    @Published public private(set) var artworkAverageHex: String?
    /// 这一首播放器推的是登记在案的占位图(`KnownPlaceholderArtwork`),没当封面用。高清替代据此把它当成「播放器没有
    /// 封面」,去缓存里找按这首自己的身份解析出来的那张(见 03 章决策 32)。换歌、换上真封面时清掉。
    @Published public private(set) var artworkIsPlaceholder = false
    /// Spotify 原生客户端这首歌在 Spotify 图床上的封面地址(AppleScript `artwork url`,640 档),由 `SpotifyPositionProbe`
    /// 开播 2.5s 后的那次脚本顺带带回来(经 noteSpotifyArtwork 落到这里,先核对还是这首)。换歌 / 停播置 nil;Spotify 网页版由
    /// BrowserPositionProbe 从页面带回同一格式的地址,其它播放器恒 nil。消费方是 `PlaybackCoordinator.refreshSpotifyOriginalCover`:
    /// 系统那份封面(600×600)本来就身份精确,这条只为把歌词窗口那张 920px 卡换成同一张图的原图档,见 03 章「高清替代」。
    @Published public private(set) var spotifyArtworkURL: URL?
    /// YouTube Music 网页版页面上这首的专辑图地址,浏览器位置探针顺带读到的(还是这首才收,见 noteWebPageArtwork)。
    /// 换歌 / 停播置 nil。只给 App 外面用(Discord 状态的封面),界面不用它。
    @Published public private(set) var webPageArtworkURL: URL?
    /// YouTube Music 网页版放的是视频、页面上没有专辑图时,这支视频的截图地址(`KasetPlayerInfo.videoFrameURL`,还是这首才收,
    /// 见 noteWebPageVideoFrame)。换歌 / 停播置 nil。只给 Discord 状态兜底,界面不用它。
    @Published public private(set) var webPageVideoFrameURL: URL?
    // "歌词窗口"进度条用(随 Apple Music 风格重做补上):暂停时 anchor 会被
    // 置 nil(见 apply() 的 else 分支),进度条如果只认 anchor,一暂停就整个没有位置可
    // 显示。暂停态 media-control/AppleScript 的 elapsedTime 本身就是精确的冻结位置,
    // 这里单独发布出来,让进度条在暂停时显示冻结的进度而不是直接消失。播放中恒为 nil
    // (此时该用 anchor 外推)。
    @Published public private(set) var pausedPositionMs: Int?
    // 当前曲目时长(毫秒)——anchor 里虽然也带 durationMs,但暂停时 anchor 是 nil,
    // 冻结进度条还需要时长算比例,单独发布。没有曲目/时长未知时为 nil。
    @Published public private(set) var currentDurationMs: Int?
    /// 电台专用:当前这首歌已经越过真曲长(= 进了口白那一段)。收歌词看它,见 fastTick()。
    private var radioTrackFinished = false
    /// 同一件事发布给界面:三个展示面在口白期间把歌词那一格换成「口白」,
    /// 语义与既有的 `isCurrentTrackAdBreak` 平行 —— 都是"这一刻在放的不是歌"。
    @Published public private(set) var isRadioTalkBreak = false
    /// 当前这个台的台名与台标(口白期间顶上去,见 RadioStationCard)。抓不到台卡就都是 nil,
    /// 界面退回原样(还显示上一首)—— 宁可保持现状,也不要编一个台名。
    @Published public private(set) var radioStationName: String?
    @Published public private(set) var radioStationArtwork: Data?
    /// 台卡的内存副本 + 还在等封面的那张台卡的 trackKey(台卡那一拍往往还没有图,
    /// 封面是几百毫秒后单独一行,见 noteRadioStationArtwork)。
    private var radioStationCard: RadioStationCard?
    private var radioStationCardLoaded = false
    private var pendingStationCardKey: String?

    /// 要给哪几种文字标罗马音。改了立刻重新加载当前这首 —— 这道开关同时管服务端字段和
    /// 客户端兜底(见 LyricsSyncEngine.romanizationText 那道 guard)。
    @Published public var romanizationScripts: RomanizationScripts = .default {
        didSet { reloadCurrentLyrics() }
    }
    /// 日语读音标罗马字还是假名,同上改了立刻重新加载。
    @Published public var japaneseReading: JapaneseReadingStyle = .romaji {
        didSet { reloadCurrentLyrics() }
    }

    /// 当前这首里一句的读音按字分组(`LyricsSyncEngine.romanizationGroups`),给分享卡片把读音对到字上。
    public func romanizationGroups(lineText: String, timeMs: Int) -> [SyncedLyricWordGroup]? {
        syncEngine.romanizationGroups(lineText: lineText, timeMs: timeMs)
    }
    /// 歌词正文的简繁偏好。改了立刻重新加载当前这首 —— 转换发生在**送进解析引擎之前**,
    /// 缓存里存的原文一个字节都不动,切回来是无损的。
    @Published public var chineseVariant: ChineseVariant = .off {
        didSet { reloadCurrentLyrics() }
    }
    /// 悬浮歌词 / 灵动岛 / 菜单栏 / 触控栏按各自的宽度断句的两件事(见 LyricsSyncEngine.surfaceTick、`LineBreakOptions`):
    /// 放不下的长句拆开、很短的几句并成一句。改了立刻重新加载当前这首;歌词窗口不受影响。
    @Published public var splitsLongLyricLines = false {
        didSet { reloadCurrentLyrics() }
    }
    @Published public var mergesShortLyricLines = false {
        didSet { reloadCurrentLyrics() }
    }
    private var lineBreaks: LineBreakOptions {
        LineBreakOptions(splitsLongLines: splitsLongLyricLines, mergesShortLines: mergesShortLyricLines)
    }

    /// 一个单行展示面报它的宽度预算(一行多宽 + 按它的字体量宽)。断句变了就立刻按当前位置重新发布。
    public func setLineLayoutBudget(_ budget: LineLayoutBudget?, for surface: LineBreakSurface) {
        guard syncEngine.setLayoutBudget(budget, for: surface) else { return }
        if surface == .menuBar { updateMenuBarSongRowWidth() }
        if surface == .overlay { updateOverlayWidestMainRow() }
        if !lyricLinesSuppressed, let pos = anchor?.extrapolatedPositionMs() ?? pausedPositionMs {
            publishSurfaceLyrics(atRawMs: pos)
        }
        retickSoon()
    }

    /// 要把整首逐行量一遍才有的两个宽度。
    public enum SongWidth: Hashable, Sendable {
        /// `overlayWidestMainRow`。
        case overlayBlock
        /// `menuBarSongRowWidth`。
        case menuBarSlot
    }

    private var songWidthUsers: [SongWidth: Set<UUID>] = [:]

    private func wantsSongWidth(_ width: SongWidth) -> Bool { songWidthUsers[width]?.isEmpty == false }

    /// 登记一处要用整首宽度的地方:`wanted` 为真时算用着,返回的凭据放掉就算不用了。一处都没用着时不量、值是 nil;
    /// 有人开始用的那一刻当场量好。整首在主线程上量,几千句的文字稿要几秒,别绕开它直接量(04 章决策 136)。
    public func trackSongWidth(_ width: SongWidth, while wanted: some Publisher<Bool, Never>) -> AnyCancellable {
        let user = UUID()
        let subscription = wanted.removeDuplicates().sink { [weak self] in
            self?.setSongWidth(width, wanted: $0, by: user)
        }
        return AnyCancellable { [weak self] in
            subscription.cancel()
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.setSongWidth(width, wanted: false, by: user) }
            } else {
                Task { @MainActor [weak self] in self?.setSongWidth(width, wanted: false, by: user) }
            }
        }
    }

    private func setSongWidth(_ width: SongWidth, wanted: Bool, by user: UUID) {
        let before = wantsSongWidth(width)
        if wanted { songWidthUsers[width, default: []].insert(user) } else { songWidthUsers[width]?.remove(user) }
        guard wantsSongWidth(width) != before else { return }
        switch width {
        case .overlayBlock: updateOverlayWidestMainRow()
        case .menuBarSlot: updateMenuBarSongRowWidth()
        }
    }

    /// 换了一份歌词:两个整首宽度重算。
    private func refreshSongWidths() {
        updateMenuBarSongRowWidth()
        updateOverlayWidestMainRow()
    }

    private func updateMenuBarSongRowWidth() {
        let width = !wantsSongWidth(.menuBarSlot) ? nil : lineBreaks.isActive
            ? syncEngine.widestRow(.menuBar)
            : syncEngine.rowWidth(.menuBar, atQuantile: MenuBarSlotPolicy.songRowQuantile)
        if width != menuBarSongRowWidth { menuBarSongRowWidth = width }
    }

    private func updateOverlayWidestMainRow() {
        let width = !wantsSongWidth(.overlayBlock) ? nil : lineBreaks.isActive
            ? syncEngine.widestRow(.overlay, mainOnly: true, withSecondaryRows: true)
            : syncEngine.rowWidth(.overlay, atQuantile: 1, mainOnly: true, withSecondaryRows: true)
        if width != overlayWidestMainRow { overlayWidestMainRow = width }
    }

    /// 按悬浮歌词断好的整首歌词(长句拆分 / 短句合并之后),每段带开始时刻。网页歌词 OBS 那条用。
    public func overlayWindowLines() -> [LyricsWindowLine] {
        syncEngine.surfaceWindowLines(.overlay, idPrefix: currentOffsetKey, trackEndMs: currentDurationMs)
    }

    /// 没有按悬浮歌词断句、直接用 `allLines` 的地方拿它插上署名行(`LyricsCredit.line`),不用署名的原样交回。
    public func addingCreditLines(_ lines: [LyricsWindowLine]) -> [LyricsWindowLine] {
        syncEngine.addingCreditLines(lines, idPrefix: currentOffsetKey, trackEndMs: currentDurationMs)
    }

    private func publishSurfaceLyrics(atRawMs pos: Int) {
        let overlay = syncEngine.surfaceTick(.overlay, atMs: pos, trackEndMs: currentDurationMs)
        let notch = syncEngine.surfaceTick(.notch, atMs: pos, trackEndMs: currentDurationMs)
        let menuBar = syncEngine.surfaceTick(.menuBar, atMs: pos, trackEndMs: currentDurationMs)
        let touchBar = syncEngine.surfaceTick(.touchBar, atMs: pos, trackEndMs: currentDurationMs)
        if overlay != overlayLyrics { overlayLyrics = overlay }
        if notch != notchLyrics { notchLyrics = notch }
        if menuBar != menuBarLyrics { menuBarLyrics = menuBar }
        if touchBar != touchBarLyrics { touchBarLyrics = touchBar }
    }
    /// 这台机器上**见过**中文歌词没有。一旦见过就不再变回 false —— 设置项靠它决定要不要
    /// 露出简繁开关,而"这首歌不是中文"不该让一个已经露出来的设置消失。
    ///
    /// 为什么需要这个信号:光看用户的系统语言会漏掉"英文系统、但在听中文歌"的人 ——
    /// 比如英文系统的港台用户,他读繁体、正需要这个开关,而语言列表里可能压根没有中文。
    /// "库里有没有中文歌词"比"用户读什么语言"更贴近"这个设置对你有没有用"。
    @Published public private(set) var sawChineseLyrics = false
    /// **当前这首歌**的歌词会不会真的被简繁转换改动。跟上面那个粘性位是两件事:
    ///   - `sawChineseLyrics` 是"这台机器上见过中文歌词没有",只置不清,给**设置页**用 ——
    ///     一个已经露出来的设置项不该因为换了首歌就消失(见它自己的注释)。
    ///   - 这一个逐曲计算、会来回变,给**悬浮窗右键菜单**用(「只有中文歌
    ///     时才出现简繁转换」)。右键菜单本来就是上下文菜单、每次弹出重建,它里面已经有
    ///     按当前曲目决定显隐的先例(「搜索歌词…」在没歌在播时就不给)。
    ///
    /// 判据直接用 `ChineseVariant.affects`,跟 `converted(_:)` 是同一个函数 —— 保证
    /// "菜单显示 ⟺ 转换真的会发生",不可能出现"开关不见了但歌词还在被转"。
    ///
    /// 译文这一支要**再乘一个「译文正在屏幕上」**,不能只判
    /// `affects(正文) || affects(译文)`:译文没在显示时,把它从简体转成繁体是一次
    /// **看不见**的改动,菜单项就会变成点了没有任何视觉反馈的死项。举例:米津玄师
    /// 《Petrichor》是纯日文歌词(正文那一支正确地判 false),但缓存里带一份中文机翻
    /// `lyrics_tr`,若译文那一支单独点亮菜单,就会出现"播日文歌为什么也显示简繁转换"。
    /// 所以不变量是:**菜单显示 ⟺ 转换真的会发生、而且看得见**。
    ///
    /// 判据本体抽成了纯函数 `supportsChineseVariant(lyrics:translation:translationVisible:)`。
    @Published public private(set) var currentLyricsSupportsChineseVariant = false

    /// 悬浮歌词上有没有译文 —— 镜像 App 层的 `AppSettings.overlayShowTranslation`
    /// (Core 够不到 AppSettings,由 AppDelegate 订阅推进来)。看悬浮歌词那份是因为下面那条判据只给
    /// 悬浮歌词 ⚙ 菜单用。
    ///
    /// 这个开关**不参与歌词装载**:译文转不转由 `chineseVariant` 决定,关掉它只是不画
    /// 那一行,引擎侧照常转(见 reloadCurrentLyrics 里的 `variant.converted(lyricsTr)`)。
    /// 它唯一的用途是上面那条显隐判据 —— Core 之所以需要知道一件纯展示的事,理由在那里。
    /// 也正因为不参与装载,它**不进** `LyricsReloadSnapshot`:那道闸管的是"要不要重算",
    /// 而这个标志的重算发生在闸之前,翻转时正好只更新标志、跳过整段解析。
    @Published public var showsTranslation = false {
        didSet { reloadCurrentLyrics() }
    }

    /// 「简繁转换」这一项该不该露出来。抽成纯函数是为了让 selftest 能直接钉住这条不变量——
    /// `reloadCurrentLyrics()` 要一份真实播放快照才跑得起来,测不到。
    /// (`nonisolated`:不碰任何 @MainActor 隔离状态,跟 `servoDecision` 同一个理由。)
    public nonisolated static func supportsChineseVariant(
        lyrics: String, translation: String, translationVisible: Bool
    ) -> Bool {
        ChineseVariant.affects(lyrics)
            || (translationVisible && ChineseVariant.affects(translation))
    }

    private let syncEngine = LyricsSyncEngine()
    // 公开给 View 层——逐字填色现在按渲染帧频(TimelineView)从这个锚点直接外推真实
    // 播放位置现算,不靠这里的 tick 把预算好的 fillFraction 塞进 currentLine。
    @Published public private(set) var anchor: ProgressAnchor?
    private var lastKey = ""
    private var lastSnapshot: MediaControlSnapshot? {
        didSet { lastSnapshotAppliedAt = Date() }
    }
    /// `lastSnapshot` 最近一次被换上的时刻。跳转之后核「播放器到没到」时,靠它认读数是不是跳转之后才拿到的。
    private var lastSnapshotAppliedAt: Date?
    /// `lastSnapshot` 是不是网络流,按播放器原始报的时长判(`PlaybackStateFile.reportsStream`)。`apply` 会给流换上缓存曲长,
    /// 换完的快照看不出来,写播放状态的 `stream` 用这个。
    private var lastSnapshotReportsStream = false
    /// `lastSnapshot` 是怎么来的(原始标签、套用的署名纠正版本、系统原始标识),写播放状态文件用。
    private var lastProvenance: MediaControlClient.SnapshotProvenance?
    /// 屏上这一首播放器原样报的标签(套用引擎纠正之前)。写「喜欢」时交给播放器那边核对点的是不是还在放的这首。
    public var shownRawTags: PlaybackStateFile.Tags? {
        lastProvenance.flatMap { $0.bundleID == lastSnapshot?.bundleIdentifier ? $0.raw : nil }
    }
    private var tornHold = TornTrackHold()
    /// 这一拍系统推的是不是电台的台名卡片(见 RadioStationCard),写播放状态文件用。
    private var radioStationCardActive = false
    /// 这首是 MV 时按 SponsorBlock 片段换算出的时间轴(见 MusicVideoTimeline),连同它属于哪首歌。
    private var musicVideoTimeline: (trackKey: String, timeline: MusicVideoTimeline)?
    /// 已经为哪首歌发起过片段查询(同一首只查一次,换歌清掉)。
    private var musicVideoLookupKey: String?
    /// 此刻叠进引擎的 MV 偏移(≤ 0),由歌词那一拍按播放位置刷新(插段里 50ms 一拍),见 refreshMusicVideoOffset。
    private var musicVideoOffsetMs = 0
    /// 此刻叠进引擎的空间音频版歌词偏移,由 applyOffsets 按 spatialAudioOffsetMs 现算,见那个函数。
    private var spatialAudioOffsetMs = 0
    /// 上一拍的播放器 bundle id —— 只为「按播放器偏移」那一层服务(见 apply() 里那处判断)。
    /// 不能靠 lastSnapshot 反推:apply() 第一行就把它换成新快照了,等走到判断处已经比不出来。
    private var lastAppliedBundleID: String?
    /// 正在显示的是这个播放器自家平台那份时,那份的来源(引擎的源名);显示的是主歌词时为 nil。见 PlayerLyricsVersion。
    @Published public private(set) var currentPlayerLyricsSource: String?
    /// 同上,连同是哪个播放器、那份相对主歌词错开多少;给搜索面板「当前使用」下面那行说明用。
    @Published public private(set) var currentPlayerLyricsShown: PlayerLyricsShown?
    /// 已落 UserDefaults 的「最后播放器/最后曲目」内存镜像(去重用,见 apply() 里的写点)。
    private var lastPersistedPlayerBundleID: String?
    private var lastPersistedTrackTitle: String?
    private var lastPersistedTrackPlayerBundleID: String?

    /// 最近一次快照实际来自哪个播放器的 bundle id,拿不到就是 nil。给「导出诊断信息」用——
    /// 用户在设置里选的可能是"自动识别",那一档只报设置值等于什么都没说,必须同时报出
    /// 这一刻真正被认下来的是谁。故意不做成 @Published:诊断报告只在导出那一刻读一次,
    /// 发布它只会让所有订阅者跟着每次轮询白重算一遍。
    public var lastResolvedBundleID: String? {
        let id = lastSnapshot?.bundleIdentifier ?? ""
        return id.isEmpty ? nil : id
    }

    /// 这一刻能不能拖进度:在播的播放器吃外部的跳转指令(`PlaybackPlayer.ignoresSeekCommand`),放的不是广告(广告跳不了),
    /// 播放器也没把跳转标成不可用(`blocked`,见 `blockedCommands`)。
    /// 不能拖的,各处进度条只显示不能拖、点歌词不跳,`seek(toMs:)` 什么都不做 —— 发出去它没反应,我们这边先挪过去、
    /// 下一拍又被它的真实位置拉回来。纯函数。
    public nonisolated static func acceptsSeek(bundleID: String?, adBreak: Bool = false, blocked: Set<PlayerCommand> = []) -> Bool {
        !adBreak && !blocked.contains(.seek) && PlaybackPlayer.builtin(forBundleID: bundleID)?.ignoresSeekCommand != true
    }

    public var acceptsSeek: Bool {
        Self.acceptsSeek(bundleID: lastSnapshot?.bundleIdentifier, adBreak: isCurrentTrackAdBreak, blocked: blockedCommands)
    }

    /// 当前这首 Kaset 自己报的封面地址;在放的不是 Kaset、或还没读到这首的为 nil。
    public var kasetArtworkURL: URL? {
        guard lastResolvedBundleID == PlaybackPlayer.kaset.bundleIdentifier else { return nil }
        return MediaControlClient.kasetArtworkURL(forTrackKey: lastKey)
    }

    /// 当前这首 Kaset 放的是视频、没有专辑图时,这支视频的截图地址;在放的不是 Kaset、这首有专辑图、或还没读到为 nil。
    /// 只给 Discord 状态兜底(`KasetPlayerInfo.videoFrameURL`)。
    public var kasetVideoFrameURL: URL? {
        guard lastResolvedBundleID == PlaybackPlayer.kaset.bundleIdentifier else { return nil }
        return MediaControlClient.kasetVideoFrameURL(forTrackKey: lastKey)
    }

    /// 当前这首在 Apple Music 曲库里的曲目 ID(系统会话报的);在放的不是 Apple Music、或系统没报为 nil。
    public var appleCatalogTrackID: Int64? {
        guard lastResolvedBundleID == PlaybackPlayer.appleMusic.bundleIdentifier else { return nil }
        return lastProvenance?.identifiers?.catalogTrackID
    }

    /// 当前这首在 Kaset 里的 videoId;在放的不是 Kaset、或还没读到这首的为 nil。
    public var kasetVideoID: String? {
        guard lastResolvedBundleID == PlaybackPlayer.kaset.bundleIdentifier, let snapshot = lastSnapshot else { return nil }
        return MediaControlClient.kasetVideoID(forTrackKey: snapshot.trackKey)
    }

    /// 这个播放器报的这首在 YouTube Music 上的 videoId:Kaset 读它的脚本接口,Pear Desktop 读它的本机接口(开着时);别家 nil。
    nonisolated static func youtubeMusicVideoID(bundleID: String?, trackKey: String) -> String? {
        switch bundleID {
        case PlaybackPlayer.kaset.bundleIdentifier: return MediaControlClient.kasetVideoID(forTrackKey: trackKey)
        case PlaybackPlayer.pearDesktop.bundleIdentifier: return PearDesktopAPI.shared.videoID(forTrackKey: trackKey)
        case PlaybackPlayer.ytmRs.bundleIdentifier: return YtmRsRemote.shared.videoID(forTrackKey: trackKey)
        default: return nil
        }
    }

    // ---- 播放位置平滑 --------------------
    //
    // 不能每次轮询都把读数直接当新锚点:QQ 音乐没有 AppleScript,elapsedTime 来自 media-control --now 的 elapsedTimeNow
    // 外推值(见 MediaControlClient.swift),同一首歌连续轮询,单次读数相对真实经过的时间能有 ±1~1.5 秒的抖动(每次独立
    // 采样各自的误差,不是持续偏向一个方向),逐字填色会每 2 秒带着这份噪声跳一下。
    //
    // 做法:只在真的发生"不连续"(换歌、暂停与播放切换、或者读数跟"按上一次锚点 + 经过的真实时间外推"的预测值差太多,
    // 说明真的 seek/跳曲了)时才信任这次读数重新锚定;平稳播放期间按真实 wall-clock 经过的时间累加,不理会每次读数自身的
    // 抖动。读数本来就精确的源(Apple Music 走 AppleScript player position,~0.1s)预测值和读数几乎总是相差无几,不会触发
    // "跟预测差太多"这个分支。
    private var trackPosSeconds: Double = 0
    private var posTrackingKey = ""
    /// 上一轮那首是不是广告(换歌那一拍它就是"上一首是不是广告",见 spotifyNaturalStartKind)。
    private var posPrevWasAdBreak = false
    /// Spotify 刚在歌名还没换的时候判过一次「回绕」:什么时刻、判成哪种起播、当时旧曲的钟越界量。自然切歌时 Spotify
    /// 先把进度归零、0.3~0.4 秒后才换歌名;换歌那一拍旧曲的位置已经被回绕归零,不能再拿来算越界量,沿用这一笔
    /// (见 spotifyRenameFollowsWrap)。
    private var spotifyRecentWrap: (at: Date, kind: SpotifyStartKind, clockOverrun: Double)?
    /// Plexamp 最近一次按回绕重估的时刻:它自然连播时新歌的「进度 0」锚点先带着上一首的歌名到,约 0.5 秒后歌名才换,
    /// 换歌那一拍接着用回绕估出的钟(见 plexampRenameFollowsWrapSecs)。
    private var plexampRecentWrapAt: Date?
    private var posWasPlaying = false
    private var posPrevWall: Date?
    // 上一轮的报告值 —— 冻结检测(isFrozenReport)用它算"这一轮报告值前进了多少"。
    // 每次 resolvePositionSeconds 退出时统一更新(defer),换歌/暂停恢复不需要单独清:
    // 那些路径本身就会把它刷成当轮读数,下一轮的差值语义自然正确。
    private var posPrevReported: Double?
    // "真实读数 − 墙钟外推值"偏差的滑动平均,见 servoDecision 的注释。播种/跳变/校正后都归零重新累计。
    private var posErrEMA: Double = 0
    /// 最近一次"播放器说状态变了"的信号到达时刻(只记真状态信号,不记纯锚点刷新)。
    private var posStateSignalAt: Date?
    /// 最近一次「恢复播放」信号的到达时刻(媒体事件流报 playing:true,Spotify / Apple Music 通知报 Playing)。
    /// 播放 → 暂停那一拍清掉,留下来的一定晚于这次暂停,见 resumeSignalAge。
    private var posResumeSignalAt: Date?
    /// 这一段在放从哪一刻开始:暂停信号到了清掉,之后第一个「恢复播放」信号才记,后面再来的不覆盖。QQ 换歌时带新歌名和
    /// 0 锚点的那一行里也有 `playing:true`,`posResumeSignalAt` 会被它刷新成跟锚点同时,见 qqLateZeroAnchorLead。
    private var posResumeEpisodeAt: Date?
    /// 最近一次同一首暂停 → 恢复那一拍的时刻,见 loopRestartFollowsResume。
    private var posLastResumeAt: Date?
    /// 洛雪冷启动(见 lxMusicColdStartPosition):在放信号(哪个播放器发的都记)到时默认输出设备没在转。`signalAnchor` 是那一刻快照里的锚点,
    /// `audioAt` 是设备转起来的时刻(后台盯着记)。用过一次、暂停、等过点、洛雪这一拍走开放 API、设备转起来超过
    /// `lxMusicColdStartMaxAgeSecs` 都清掉。
    private var lxColdStart: (signalAt: Date, signalAnchor: Double?, audioAt: Date?)?
    /// 记下这次冷恢复时洛雪在它设置里选了别的输出设备:那台可能一直闲着,洛雪的读数不等默认设备(见 02 章决策 134);
    /// foobar2000 照等,它自己选的设备读不到(见 02 章决策 213)。
    private var lxColdStartSkipsLXMusic = false
    private var lxColdStartWatch: Task<Void, Never>?
    /// 在转信号不可信的默认输出设备(设备号,见 outputFlagBroken),本次运行内记着;哪次报了在转就去掉。
    private var outputFlagBrokenDevices: Set<UInt32> = []
    /// 最近一次暂停信号到的时刻,冷恢复判送声进程关没关过输出用(见 coldStartOutputStillOpen)。
    private var lastPauseSignalAt: Date?
    /// 最近一次暂停那一拍,冷恢复要看的进程里哪些在送声。别的播放器暂停时洛雪、foobar2000 没在送声,接着点播它们是冷的。
    /// 见 02 章决策 251。
    private var pauseOutputProcesses: Set<String> = []
    /// 暂停那一拍那次送声探测(见 learnOutputFlagReliability)的代次:暂停、续播信号各加一。探测排到时、结果回来时不是最新的
    /// 就丢,晚到的旧结果不盖掉之后的状态。后台排到时也要读,所以带锁。
    private let pauseOutputProbeGeneration = OSAllocatedUnfairLock(initialState: UInt64(0))
    /// 洛雪、any-listen 中途改速度(见 configRateCorrected):这一拍按哪次改速度修正过读数,`lxRateAnchoredChange` 是已经按它重锚过的那次。
    private var lxRateChange: Date?
    private var lxRateAnchoredChange: Date?
    /// 网页版单集约好的页面重读。
    private var webEpisodeRereads = WebEpisodeRereads()
    /// 这一拍的位置用的是洛雪开放 API 推的(见 lxMusicOpenAPISnapshot);`lxOpenAPILogged` 记上一次日志里说的是哪种,变了才记。
    private var lxOpenAPIActive = false
    private var lxOpenAPILogged: Bool?
    private var lxOpenAPIErrorLogged: String?

    /// 这一拍的「恢复信号」还算不算数:只认几秒之内到的。靠轮询(暂停档 6 秒一拍)发现恢复时,手上那个是暂停那一刻的
    /// 旧信号,拿它的年龄当前跳上界,会把起点砍到「暂停值 + 两秒多」,那一拍最多落后约 4 秒;这种时候跟拿不到信号
    /// 一样处理(宁可不砍)。纯函数,selftest 覆盖。
    public nonisolated static func freshResumeSignalAge(signalAt: Date?, now: Date) -> TimeInterval? {
        guard let signalAt else { return nil }
        let age = now.timeIntervalSince(signalAt)
        return age >= 0 && age <= resumeSignalMaxAgeSecs ? age : nil
    }

    /// 恢复信号到轮询看到恢复实测 0.31~0.43s(见 resumeSeedSeconds),去抖 250ms 另算,留足余量。
    public nonisolated static let resumeSignalMaxAgeSecs: TimeInterval = 3

    /// 「恢复播放」信号(posResumeSignalAt)的年龄。它晚于这次暂停,恢复不可能早于它:轮询看到恢复晚了多久
    /// (media-control 卡住、主线程忙),都能拿它当前跳上界、拿「冻结值 + 它的年龄」当真声量恢复领先量。
    /// 不像 freshResumeSignalAge 只认几秒之内 —— 那个分不清最近的信号是暂停还是恢复(见 02 章决策 102)。纯函数,selftest 覆盖。
    public nonisolated static func resumeSignalAge(resumeSignalAt: Date?, now: Date) -> TimeInterval? {
        guard let resumeSignalAt else { return nil }
        let age = now.timeIntervalSince(resumeSignalAt)
        return age >= 0 && age <= resumeSignalMaxTrustSecs ? age : nil
    }
    public nonisolated static let resumeSignalMaxTrustSecs: TimeInterval = 60
    // nonisolated:被 shouldProbeLateAnchor(nonisolated 纯函数)引用,不可变 Sendable。
    private nonisolated static let seekJumpToleranceSecs = 2.0
    /// 已经为哪个锚点问过「晚锚点」确认(见 shouldProbeLateAnchor)。坏锚点在位期间偏差每拍都在,
    /// 不按锚点去重的话会每拍探一次。换歌 / 恢复播放时清掉 —— 新一首的锚点 elapsed 常常也是 0,
    /// 不清就会被上一首的记录误抑制掉第一次确认。
    private var posLateAnchorProbedElapsed: Double?

    // 地板量化源的「前向棘轮」阈值。
    //
    // QQ 音乐上报给 MediaRemote 的位置只有整数秒(6.0/21.0/23.0/25.0),锚点翻转瞬间 elapsedTimeNow 向前跳 +1.001s:向下取整
    // 意味着每个锚点相对真实位置只会晚、不会早(0~1s,平均 0.5s),用户视角就是"歌词永远比实际唱的慢半个字"。这个偏差是单向的,
    // servoDecision 那套按零均值噪声设计的 EMA 收敛到 -0.5s 左右、永远够不到 1.0s 门槛,换歌/恢复播放那一刻播种进来的取整滞后
    // 不会被纠正。
    //
    // 棘轮的依据是一条不等式:对地板量化源,reported = 真实位置 - 取整误差 ≤ 真实位置,恒成立。所以只要 reported > predicted,
    // 就证明 predicted 落后于真实位置,立刻向前采纳是安全的(不可能冲过头);反方向(reported < predicted)分不清是"新锚点取整
    // 得更狠"还是"真实回退",走原有 EMA 路径:前者是单向噪声该忽略,后者(漏观察的短暂停这类)靠 EMA 持续同号累积去修。
    // 0.05s 的下限只为过滤同锚点外推的 ±2ms 漂移,别为它白白重建锚点。
    // nonisolated:被 shouldRatchetForward(nonisolated 纯函数)引用,不可变 Sendable 常量脱离 MainActor 隔离是安全的(不标的话
    // && 右侧的 autoclosure 会报隔离警告)。
    private nonisolated static let flooredForwardSnapEpsilonSecs = 0.05

    /// 位置数据源的三档画像 —— 伺服参数和棘轮适用性都按它选。
    ///
    /// 这个档位同时是 **MediaRemote 锚点补偿机制的总开关**:晚锚点探针、冻结守卫、
    /// `SpotifyPositionProbe` 的位置纠正,只在 `cleanExtrapolated` 这一档成立。哪个播放器归哪一档
    /// 写在 shared/players.json 的 `positionTier` 字段里。
    /// 自然切歌偏置与 repeat-one 回绕重估**不归它管**,归 `carriesGaplessLead`(Spotify 在 precise 档
    /// 照样需要)。
    public enum PositionSourceTier {
        /// Apple Music / Spotify:AppleScript 播放头,读数精确到 ~0.1s,不需要锚点补偿
        /// (Spotify 的自然切歌领先另算,见 carriesGaplessLead)。
        case precise
        /// 酷狗音乐 / 汽水音乐:media-control 外推,稳态读数干净(±0.05s)但换歌初期锚点
        /// 可能带常量超前 —— 门槛要小到能把播种偏差拉回来,又别被暂停/切换瞬间的单发陈旧
        /// 读数(实测 -1.27s 一类)骗出回跳。
        ///
        /// 酷狗归这一档是实测定的,不是猜的:它**播放期间根本不刷新锚点**
        /// (`elapsedTime` 和 `timestamp` 21 秒纹丝不动,恒为开播那一刻的值),位置全靠
        /// `--now` 的墙钟外推。所以读数天然连续、无量化:实测 23.115s 墙钟对应 23.116s
        /// 读数(累计偏差 +0.0011s,单步 ±0.011s 以内,小数位 .467/.550/.620 完全连续)。
        /// 这跟 QQ/网易云那种"整秒下取整 + ±1~1.5s 抖动"是两种完全不同的画像 —— 按
        /// noisyFloored 处理会给它挂上前向棘轮,而棘轮的前提("reported ≤ 真实位置")
        /// 对一个纯外推源根本不成立。
        case cleanExtrapolated
        /// QQ 音乐/网易云:整秒下取整 + ±1~1.5s 抖动,大门槛 + 前向棘轮。Kaset 的 AppleScript 位置同属一类:
        /// 网页每 0.5 秒推一次,读到的只会晚、不会早(见 KasetPlayerInfo 头注)。
        case noisyFloored
    }

    /// bundleID → 数据源画像。纯函数,selftest 直接覆盖。
    public nonisolated static func positionSourceTier(forBundleID bundleID: String?) -> PositionSourceTier {
        // 默认档是 cleanExtrapolated,真正"整秒下取整 + 大抖动"的源显式登记成 noisyFloored。noisyFloored 那一档的两样东西
        // (1.0s 大门槛 + 前向棘轮)都只对整秒量化的源成立(棘轮的前提是"报告值 ≤ 真实位置",下取整才恒成立),而走
        // media-control 的源多数是纯墙钟外推、无量化:酷狗(23 秒累计偏差 +0.0011s)、Arc(同款,小数位完全连续)。把
        // noisyFloored 当默认档等于让每一个没被显式登记的源都套上一副不适用的参数,1.0s 门槛意味着 1 秒以内的固定偏差永远修不掉。
        //
        // bundleID 为 nil(压根没有来源信息)也走这一档:所谓"保守"应该是"别用前提不成立的
        // 棘轮",而不是"选那个门槛最大的"。
        //
        // 哪个播放器归哪一档,在 shared/players.json 的 positionTier 字段(生成成
        // `PlaybackPlayer.positionTierID`)。这里只做两件本地的事:映射成这个类型,以及定
        // "认不出来源"时的默认档 —— 后者是判断,不是每播放器一行的数据,所以留在这里。
        switch PlaybackPlayer.builtin(forBundleID: bundleID)?.positionTierID {
        case "precise": return .precise
        case "noisyFloored": return .noisyFloored
        default: return .cleanExtrapolated
        }
    }

    /// 浏览器探针那笔一次性地面真值,差多少才值得重锚。
    ///
    /// 0.30s 的取法:探针值做完去地板补偿后,自身残余误差是 ±0.5s 内的均匀分布(标准差 ≈0.29s),
    /// 再叠上页面文字本身 ±0.1s 的跳变抖动。门槛低于这个量级只会来回抖,高于它就白白放过
    /// 实测中最常见的那档 0.7~0.9s 系统性偏差。
    ///
    /// 值得重锚的判据是"比噪声大",不是"比 1 秒大":用 `servoDecision` 那套给周期性噪声源设计的门槛来卡一次性样本,
    /// 这条纠偏几乎从不生效。
    public static let groundTruthSnapToleranceSecs: Double = 0.30

    /// Spotify 播放中途重发的「晚锚点」:新的 elapsedTime 比真实位置晚 1~2 秒,单看 MediaRemote
    /// 是一个形状完全正常的锚点。它从两道既有的闸中间漏过去 —— `MediaControlClient.
    /// isStaleAnchorRepublish` 要求 elapsed 逐 ms 相等(这里 elapsed 变了,29.3 ≠ 上一个锚点),
    /// seek 分支要求跳变过 `seekJumpToleranceSecs`(这里够不着 2 秒)。
    ///
    /// 漏过去之后伺服会把它当成新真相:cleanExtrapolated 档 alpha 0.3、单样本限幅 ±0.75,持续
    /// 同号的 1~2 秒误差第 3 拍(~6 秒)就把 EMA 推过 0.4 门槛 snap 过去;此后 reported 与
    /// predicted 同出这一个坏锚点、误差再也不显现 —— 整首歌恒定落后,只有暂停(Spotify 那时会
    /// 重打准锚点)才纠得回来。用户视角就是"歌词慢一两秒,暂停再播放就好了"。
    ///
    /// 一天的真机日志:这种锚点 30 次,幅度集中在 1.0~2.0 秒(另有 38 次锚点冻结重发被 stale 闸
    /// 认出、57 次跳变过 2 秒进 seek 分支)。**幅度越大越容易自愈**是这个坑反直觉的地方 ——
    /// 播到 100 秒时来一个 elapsed=2.5 的锚点(差 97 秒)反而进 seek 分支、探针 1.5 秒纠回来。
    ///
    /// 处置只有一件事:**问一次探针**,位置照旧走伺服,这里不自己动位置。探针 ~1 秒就回来,而
    /// 伺服要 3 拍才 snap,坏值来不及固化;真拖动 0.5~2 秒时探针与新锚点一致、什么都不改,假锚点
    /// 时探针把差折进偏置(与 seek 分支同一条处置,只是门槛低)。
    ///
    /// 0.5 秒的下沿:稳态抖动 ±0.05s、暂停/切换瞬间的单发陈旧读数实测 -1.27s。取 0.5 能把稳态
    /// 噪声挡在外面,又接得住实测幅度最小的那一档(-1.0s);单发陈旧读数多问一次探针无害 ——
    /// 它与新锚点一致时探针什么都不改。纯函数,selftest 直接覆盖。
    ///
    /// Amazon Music 不问:它的读数往回退一截是界面校准扣掉出声延迟(`AmazonMusicUIProbe`),
    /// 不是晚锚点,伺服按 `snapsToReportedPosition` 直接吸附过去;这里再问 Spotify 探针是白问。见 02 章决策 68。
    /// 听书播放器(`PlayerSubtitles`)同样不问:每段字幕都带一份新锚点,往回退的只会是它自己的锚点。
    public nonisolated static func shouldProbeLateAnchor(
        reported: Double, predicted: Double, tier: PositionSourceTier, bundleID: String? = nil
    ) -> Bool {
        guard tier == .cleanExtrapolated, bundleID != PlaybackPlayer.amazonMusic.bundleIdentifier,
              !PlayerSubtitles.carriesSubtitles(bundleID: bundleID) else { return false }
        let backwards = predicted - reported
        return backwards > lateAnchorProbeToleranceSecs && backwards <= seekJumpToleranceSecs
    }

    /// 见 shouldProbeLateAnchor。(nonisolated:同 seekJumpToleranceSecs,纯函数要读它。)
    public nonisolated static let lateAnchorProbeToleranceSecs: Double = 0.5

    /// 探针量出的偏置:**这一拍流读数 − 探针值**,两个数都必须取**原始域**(没扣过偏置的值)。
    ///
    /// 别拿 `resolvePositionSeconds` 里那个 `reported` 当减数 —— 它是 `rawReported - 偏置`,
    /// 已经在扣过偏置的域里。混域算出来的是 `(流读数 − 探针值) + 旧偏置`:旧偏置为 0 时恰好
    /// 等于正解,所以平时看不出来;偏置还在位时再来一次探针(开播那次与锚点变化那次可以隔
    /// 百来毫秒先后落地),这一段差就被叠进去、整首歌的纠偏翻倍。叠出来的方向跟着旧偏置的
    /// 符号走:偏负多了读数被加得过头、歌词偏快,偏正多了减得过头、歌词偏慢,暂停时播放器
    /// 重打准锚点、偏置作废才回得准 —— 表现就是"忽快忽慢、一暂停就对齐"。
    ///
    /// 偏置符号约定:正=流读数超前真声(用时要减),负=落后(用时要加)。纯函数,selftest 覆盖。
    public nonisolated static func probeMeasuredBias(streamRaw: Double, probeRaw: Double) -> Double {
        streamRaw - probeRaw
    }

    /// 只对地板量化源(noisyFloored)生效:棘轮的依据是"reported ≤ 真实位置"这条
    /// 不等式,而 Spotify 的读数恰恰恒略**超前**真值,对它棘轮
    /// 只会把位置锁在抖动的上包络、且 EMA 每次吸附都被清零,永远修不回来。
    /// 见 flooredForwardSnapEpsilonSecs。纯函数,selftest 直接覆盖。
    public nonisolated static func shouldRatchetForward(
        reported: Double, predicted: Double, tier: PositionSourceTier
    ) -> Bool {
        tier == .noisyFloored && reported - predicted > flooredForwardSnapEpsilonSecs
    }

    /// QQ 音乐 Mac 版那几条位置修正(整秒下取整、暂停不报准位置那一套:开播早锚点、整秒重发锚点、拖动补中点、放完归零、
    /// 暂停着开播、晚到的 0 锚点、恢复时按住开头、暂停按屏上位置停住、恢复出声滞后)按这个 bundle id 判:这份会话是 iPad 版报的
    /// (`client`)就换成 iPad 版的,那几条都不套;别的原样交回。iPad 版的进度带微秒,暂停帧报的就是停住的位置,开播、拖动的锚点
    /// 也准,套上取整补偿反而改坏。见 02 章决策 204。纯函数,selftest 覆盖。
    public nonisolated static func qqMacQuirkBundleID(bundleID: String?, client: String?) -> String? {
        bundleID == PlaybackPlayer.qqMusic.bundleIdentifier && client == QQIPadNowPlaying.bundleID ? client : bundleID
    }

    /// 见 qqMacQuirkBundleID。
    private var qqMacQuirkBundleID: String? {
        lastSnapshot.flatMap(Self.qqMacQuirkBundleID)
    }

    /// 见 qqMacQuirkBundleID。
    private nonisolated static func qqMacQuirkBundleID(_ snapshot: MediaControlSnapshot) -> String? {
        qqMacQuirkBundleID(bundleID: snapshot.bundleIdentifier,
                           client: MediaControlClient.reportingClient(forBundleID: snapshot.bundleIdentifier))
    }

    /// QQ 音乐的开播锚点有时比真正出声早(点播那一刻就发 `elapsed=0`,缓冲完才出声),从它外推下来整首偏快,
    /// 而前向棘轮只会往前追、EMA 门槛 1.0s 够不着。这首从开播锚点一路外推下来时(`posAnchorLagSampleValid`),
    /// 读数比外推落后 `earlyStartAnchorMinSecs`~`earlyStartAnchorMaxSecs` 就对齐读数,一首一次;对齐过头变偏慢的,
    /// 交给前向棘轮在下一次重发锚点时追回。上沿必须小于 1 秒:QQ 在整秒跳变时刻重发的锚点偶尔少报一秒,
    /// 起点准时的那种差恰好 1.0,不能采信。只认 QQ(网易云同档但没实测)。见 02 章决策 115。纯函数,selftest 直接覆盖。
    public nonisolated static func correctsEarlyStartAnchor(bundleID: String?, reported: Double, predicted: Double) -> Bool {
        guard bundleID == PlaybackPlayer.qqMusic.bundleIdentifier else { return false }
        let ahead = predicted - reported
        return ahead > earlyStartAnchorMinSecs && ahead < earlyStartAnchorMaxSecs
    }

    /// 见 correctsEarlyStartAnchor。下沿只挡同锚点外推的毫秒级漂移。
    public nonisolated static let earlyStartAnchorMinSecs: Double = 0.1
    /// 见 correctsEarlyStartAnchor。
    public nonisolated static let earlyStartAnchorMaxSecs: Double = 0.8

    /// QQ 曲中自己重发的锚点(不是跟着换歌、恢复、拖动发的那种)是在它播放头跨过整秒的那一刻发的:那一刻真位置恰好是整秒,
    /// 就是报的值,或者少报一秒时报的值 + 1。所以「外推 − 读数」按 1 秒取模、折进 [−0.5, 0.5) 就是我们的误差(正 = 超前),
    /// 超过 `tickAnchorMinErrorSecs` 就对齐,两个方向都纠。前提是误差本来在半秒以内,超过半秒折出来的方向是反的:在 QQ 里拖动
    /// 之后那一截靠 `flooredSeekMidpoint` 压进半秒。只认 QQ。见 02 章决策 118。纯函数,selftest 直接覆盖。
    public nonisolated static func tickAnchorError(bundleID: String?, reported: Double, predicted: Double) -> Double? {
        guard bundleID == PlaybackPlayer.qqMusic.bundleIdentifier else { return nil }
        let diff = predicted - reported
        let folded = diff - (diff + 0.5).rounded(.down)
        return abs(folded) > tickAnchorMinErrorSecs ? folded : nil
    }

    /// 见 tickAnchorError。
    public nonisolated static let tickAnchorMinErrorSecs: Double = 0.1
    /// 换歌、恢复、拖动之后这么久之内 QQ 发的锚点是跟着操作发的,不在整秒时刻,不按 tickAnchorError 纠。
    public nonisolated static let tickAnchorSettleSecs: TimeInterval = 2.5

    /// QQ 被拖动之后报的锚点是整秒下取整的(拖到 89.9 报 89),真位置在它和它 + 1 之间:拖动那一支采信它时按中点补这么多。
    /// 值不到 1 的锚点不补:0 锚点是开播,不是取整。见 02 章决策 118。纯函数,selftest 直接覆盖。
    public nonisolated static func flooredSeekMidpoint(bundleID: String?, anchorElapsedTime: Double?) -> Double {
        guard bundleID == PlaybackPlayer.qqMusic.bundleIdentifier, let anchorElapsedTime, anchorElapsedTime >= 1 else { return 0 }
        return flooredSeekMidpointSecs
    }

    /// 见 flooredSeekMidpoint。
    public nonisolated static let flooredSeekMidpointSecs: Double = 0.5

    /// Lyrimuse 自己发跳转之后,播放器回的那一帧跳转帧怎么用(见 `ownSeekFrame(bundleID:client:)`)。
    public struct OwnSeekFrame: Equatable, Sendable {
        /// 跳转帧比真声超前多少(秒,正 = 超前),对齐时从读数里扣掉。
        public let leadSecs: Double
        public init(leadSecs: Double) {
            self.leadSecs = leadSecs
        }
    }

    /// Lyrimuse 自己发跳转那一刻按目标重锚,可声音要过 0.2～0.7 秒才在目标上响起来;播放器回的跳转帧比这准,但跟重锚值差在
    /// 伺服门槛以下,不对齐的话整段快这一截,直到下一次暂停。读到跳转帧就对齐一次(同 iPad 版酷狗,02 章决策 292)。
    /// 按实测(跳转帧时间戳对暂停帧回推的真声,每家 3 次):
    ///  - 网易云 +0.05～+0.06、汽水 +0.00～+0.01:帧就是真声,不挪;
    ///  - 酷狗 Mac 版 +0.11～+0.15:扣 `kugouMacOwnSeekLeadSecs`。
    /// QQ 不在这里:它的跳转帧进度是目标下取整、时间戳离发出时刻 0.2～0.7 秒不等,不能当钟用,见 `ownSeekStartDelay`。
    /// 只认本体报的(iPad 版、概念版借名报的不算,它们各有各的跳转帧处理)。别家 nil。见 02 章决策 364。纯函数,selftest 覆盖。
    public nonisolated static func ownSeekFrame(bundleID: String?, client: String?) -> OwnSeekFrame? {
        guard let bundleID, client == nil || client == bundleID else { return nil }
        switch bundleID {
        case PlaybackPlayer.netease.bundleIdentifier, PlaybackPlayer.soda.bundleIdentifier:
            return OwnSeekFrame(leadSecs: 0)
        case PlaybackPlayer.kugou.bundleIdentifier:
            return OwnSeekFrame(leadSecs: kugouMacOwnSeekLeadSecs)
        default:
            return nil
        }
    }

    /// 见 ownSeekFrame。
    public nonisolated static let kugouMacOwnSeekLeadSecs: Double = 0.13
    /// QQ Mac 版在放时 Lyrimuse 自己发跳转:声音在发出后 0.40～0.46 秒从目标(带小数)响起,跳转帧不可用(见 ownSeekFrame),
    /// 发出那一刻就按「目标 − 起播延迟」重锚,之后跟正常播放一样处理。延迟取的是对正常恢复播放那档屏上位置的差
    /// (跳转轮减对照,两次实测 0.32 / 0.35),不是对真声的绝对值。只认本体报的,别家 0。见 02 章决策 364。纯函数,selftest 覆盖。
    public nonisolated static func ownSeekStartDelay(bundleID: String?, client: String?) -> Double {
        guard bundleID == PlaybackPlayer.qqMusic.bundleIdentifier, client == nil || client == bundleID else { return 0 }
        return qqOwnSeekStartDelaySecs
    }
    /// 见 ownSeekStartDelay。
    public nonisolated static let qqOwnSeekStartDelaySecs: Double = 0.33
    /// 跳转帧最晚这么久之后读到还认,过了就当别的拖动(网易云的跳转帧实测有晚 9 秒才进事件流的)。
    public nonisolated static let ownSeekFrameWindowSecs: TimeInterval = 12

    /// 这一份锚点是不是那次跳转回的跳转帧:锚点换了(不是发跳转时那份),进度落在目标上。纯函数,selftest 覆盖。
    public nonisolated static func isOwnSeekFrame(anchorElapsed: Double?, target: Double, preSeekAnchor: Double?) -> Bool {
        guard let anchorElapsed, !MediaControlMicros.sameSeconds(anchorElapsed, preSeekAnchor) else { return false }
        return abs(anchorElapsed - target) <= ownSeekFrameTargetToleranceSecs
    }

    /// 见 isOwnSeekFrame。目标按毫秒发出去,播放器回的进度实测就是目标本身;留一点余量给取整。
    public nonisolated static let ownSeekFrameTargetToleranceSecs: Double = 0.3

    /// QQ 自然放完时先把**旧歌**的位置归零发一个锚点,约 0.5 秒后才换歌名。读数回到开头、外推还在曲尾的这一段按住旧歌的位置
    /// 等换歌名,最多 `trackEndZeroHoldSecs`,到点还是这一首才当成重播;不按住的话这几拍会被写成「同一首从头放」,引擎记成
    /// 单曲循环。只认 QQ。见 02 章决策 118。纯函数,selftest 直接覆盖。
    public nonisolated static func holdsTrackEndZero(bundleID: String?, reported: Double, predicted: Double,
                                                     duration: Double) -> Bool {
        guard bundleID == PlaybackPlayer.qqMusic.bundleIdentifier, duration > 0 else { return false }
        return reported <= trackEndZeroMaxReportedSecs && predicted >= duration - trackEndZeroWindowSecs
    }

    /// 见 holdsTrackEndZero。
    public nonisolated static let trackEndZeroMaxReportedSecs: Double = 2.0
    /// 见 holdsTrackEndZero。
    public nonisolated static let trackEndZeroWindowSecs: Double = 2.0
    /// 见 holdsTrackEndZero。
    public nonisolated static let trackEndZeroHoldSecs: TimeInterval = 1.5

    /// QQ 在暂停态开播一首(先在暂停态发 `elapsed=0`、开播后一秒多才补 `1.000`):恢复播放那一拍暂停位置还在开头,这首仍算
    /// 「从开播锚点外推下来」,开播后补的那个锚点照 correctsEarlyStartAnchor 看(不然恢复那条路把这道闸关了,这种开播整首
    /// 快 0.16 秒)。只认 QQ。见 02 章决策 120。纯函数,selftest 直接覆盖。
    public nonisolated static func resumeContinuesStartAnchor(bundleID: String?, frozen: Double?) -> Bool {
        guard bundleID == PlaybackPlayer.qqMusic.bundleIdentifier, let frozen else { return false }
        return frozen <= anchorLagFreshStartMaxSecs
    }

    /// QQ「先报在放、再发 0」那种开播:0 锚点比在放信号晚到 `qqLateZeroAnchorMinGapSecs` 以上时,真起点比这个锚点早
    /// `qqLateZeroAnchorLeadSecs` 左右(按 QQ 桌面歌词量,10 次早 0.06~0.21 秒);晚到不到这么多的两次基本是准的,不补。
    /// `resumeSignalAge` 是在放信号到这一拍过了多久(3 秒以前的不算数)。只认 QQ。见 02 章决策 120。纯函数,selftest 直接覆盖。
    public nonisolated static func qqLateZeroAnchorLead(bundleID: String?, anchorElapsed: Double?, rawReported: Double,
                                                        resumeSignalAge: TimeInterval?) -> Double {
        guard bundleID == PlaybackPlayer.qqMusic.bundleIdentifier, anchorElapsed == 0,
              let resumeSignalAge, resumeSignalAge <= resumeSignalMaxAgeSecs else { return 0 }
        return resumeSignalAge - rawReported >= qqLateZeroAnchorMinGapSecs ? qqLateZeroAnchorLeadSecs : 0
    }

    /// 换歌时先报在放、约 0.4 秒后才发新歌的锚点,真起点就在报在放那一刻:锚点比这一段在放的起点晚到
    /// `lateStartAnchorGapRange` 之内,起点挪到在放信号那一刻,返回要补上的那一截。锚点 elapsed 不一定是 0
    /// (从上次停下的地方恢复开播、试听片段从中段放起时是那个位置)。`playingSince` 是这一段在放开始到这一拍过了多久。
    /// 只认 `lateStartAnchorPlayers`;这份会话是酷狗概念版报的(`client`)不补:它晚到的锚点已经在 `KugouLiteNowPlaying.lateStart` 挪过。
    /// 见 02 章决策 121、123、361。纯函数,selftest 直接覆盖。
    public nonisolated static func lateStartAnchorLead(bundleID: String?, client: String? = nil, anchorElapsed: Double?,
                                                       rawReported: Double, playingSince: TimeInterval?) -> Double {
        guard let bundleID, lateStartAnchorPlayers.contains(bundleID), client != KugouLiteNowPlaying.bundleID,
              let anchorElapsed, let playingSince,
              playingSince <= resumeSignalMaxAgeSecs else { return 0 }
        let gap = playingSince - (rawReported - anchorElapsed)
        return lateStartAnchorGapRange.contains(gap) ? gap : 0
    }

    /// 网易云换歌那一拍没有可用的在放信号(没有、或早过 `resumeSignalMaxAgeSecs`)、事件流也没报过这份锚点(`anchorSeenByStream`)时
    /// 补多少:事件流漏了换歌那几行,只剩轮询读到的 0 秒锚点。它先发一份速率 0 的,那份贴着真起点、不补;约半秒后换成速率 1 的才晚。
    /// `firstObservation`(App 启动后头一次看到)不补:那时本来就没有信号,说明不了漏没漏。
    /// 纯函数,selftest 覆盖。见 02 章决策 464。
    public nonisolated static func missedSignalStartLead(bundleID: String?, anchorElapsed: Double?, anchorRate: Double?,
                                                         playingSince: TimeInterval?, firstObservation: Bool,
                                                         anchorSeenByStream: Bool) -> Double {
        guard bundleID == PlaybackPlayer.netease.bundleIdentifier, !firstObservation, !anchorSeenByStream,
              let anchorElapsed, anchorElapsed <= startAnchorMaxElapsedSecs, let anchorRate, anchorRate > 0 else { return 0 }
        if let playingSince, playingSince <= resumeSignalMaxAgeSecs { return 0 }
        return neteaseMissedSignalLeadSecs
    }

    /// 见 missedSignalStartLead。网易云速率 1 那份开播锚点比真实出声晚多少。
    public nonisolated static let neteaseMissedSignalLeadSecs: Double = 0.40

    /// 洛雪手动换歌、新歌不用缓冲:从上一首直接接过去,中间没报过停,新歌的 0 秒锚点晚约 `lxMusicSteadySwitchLeadSecs`。
    /// 要缓冲的会报停、出声时再报在放和一份准的锚点,在放信号跟锚点贴着,这里不补。事件流没报过这份锚点(`anchorSeenByStream`)
    /// 就分不出缓冲过没有,不补;`firstObservation` 同理。自然连播归 `lxMusicNaturalStartLead`。纯函数,selftest 覆盖。见 02 章决策 464。
    public nonisolated static func lxMusicSteadySwitchLead(bundleID: String?, anchorElapsed: Double?, rawReported: Double,
                                                           playingSince: TimeInterval?, previousPlayedToEnd: Bool,
                                                           firstObservation: Bool, anchorSeenByStream: Bool) -> Double {
        guard bundleID == PlaybackPlayer.lxMusic.bundleIdentifier, anchorElapsed == 0, !previousPlayedToEnd,
              !firstObservation, anchorSeenByStream else { return 0 }
        if let playingSince, playingSince - rawReported <= lateStartAnchorGapRange.upperBound { return 0 }
        return lxMusicSteadySwitchLeadSecs
    }

    /// 见 lxMusicSteadySwitchLead。
    public nonisolated static let lxMusicSteadySwitchLeadSecs: Double = 0.45

    /// 见 lateStartAnchorLead。只放实测过「先报在放、锚点晚到、真起点在报在放那一刻」的播放器。
    public nonisolated static let lateStartAnchorPlayers: Set<String> = [
        PlaybackPlayer.netease.bundleIdentifier, PlaybackPlayer.kugou.bundleIdentifier, PlaybackPlayer.lxMusic.bundleIdentifier,
    ]

    /// `lateStartAnchorLead` 补过的那截,App 重启后同一份锚点接着补的播放器。重启后内存里没有这一段的在放信号到达
    /// 时刻(`playingSince`),lateStartAnchorLead 当场返回 0,拿上一个进程记下的量补回来。跟酷狗的
    /// `MediaControlClient.correctsFromResetAnchor` 分开:那条在 media-control 侧当场补、记候选锚点、盖时刻,这条只管
    /// 重启后接着补。逐家登记实测过「补过的量下一进程仍成立」的。见 02 章决策 451。
    public nonisolated static let restoresLateStartLead: Set<String> = [
        PlaybackPlayer.netease.bundleIdentifier,
    ]

    /// 上一个进程给这份锚点补过的 `lateStartAnchorLead` 量,这个进程接着用:同一个播放器、锚点身份逐字一致、量在
    /// `lateStartAnchorGapRange` 之内才接。锚点身份走 `MediaControlClient.anchorKey`、时间戳位置传 nil(这条路取不到原始
    /// 时间戳),实为「歌手|歌名|原始锚点位置|-」,靠原始锚点位置认这份开播锚点。暂停、拖动、换歌都会让播放器重发锚点、
    /// 原始锚点位置随之变,对不上就不接;同一首从头再放一遍身份一样,靠记下的时刻分开:`playedSecs` 是读数从锚点走出来的秒数,
    /// 跟记录写下至今的时间差出 `restorableLateStartSlackSecs` 就是另一次开播。名单外的播放器不接。跟酷狗共用同一份文件,
    /// 靠 `bundleID` 隔开。纯函数,selftest 直接覆盖。见 02 章决策 451。
    public nonisolated static func restorableLateStartLead(
        record: AnchorStartCorrectionRecord?, bundleID: String?, anchorKey: String, playedSecs: Double, rate: Double, now: Date
    ) -> Double? {
        guard let record, let bundleID, restoresLateStartLead.contains(bundleID),
              record.bundleID == bundleID, record.anchorKey == anchorKey,
              lateStartAnchorGapRange.contains(record.correctionSecs)
        else { return nil }
        let sinceWritten = now.timeIntervalSince1970 - Double(record.writtenAtMs) / 1000
        guard restorableLateStartSlackSecs.contains(playedSecs / (rate > 0 ? rate : 1) - sinceWritten) else { return nil }
        return record.correctionSecs
    }

    /// 读数从锚点走出来的秒数减去记录写下至今的秒数,同一次开播落在这里面:写的时候最多已经放了 `resumeSignalMaxAgeSecs`,
    /// 重启后头一拍读数会晚零点几秒,两头各留一点余量。
    public nonisolated static let restorableLateStartSlackSecs: ClosedRange<Double> = -1.5...(resumeSignalMaxAgeSecs + 1)

    /// 洛雪自然连播:上一首放到头、会话撤掉之后,新歌「在放、进度 0」一拍报齐,没有提前到的在放信号,声音却比这个锚点早
    /// `lxMusicNaturalStartLeadSecs` 左右。在放信号比锚点早到过(手动换歌)的交给 `lateStartAnchorLead`,这里不补;
    /// 比的是两者相差多少(跟 `lateStartAnchorLead` 同一个算法),不是这一段在放了多久 —— 轮询晚几百毫秒才看到这一拍、
    /// 一直在放没停过,在放都算开始得早。`playingSince` 是这一段在放开始到这一拍过了多久,`previousPlayedToEnd` 是上一首
    /// 在放、外推已经走到结尾附近。见 02 章决策 128。纯函数,selftest 直接覆盖。
    public nonisolated static func lxMusicNaturalStartLead(bundleID: String?, anchorElapsed: Double?, rawReported: Double,
                                                           playingSince: TimeInterval?, previousPlayedToEnd: Bool) -> Double {
        guard bundleID == PlaybackPlayer.lxMusic.bundleIdentifier, let anchorElapsed, anchorElapsed == 0,
              previousPlayedToEnd else { return 0 }
        if let playingSince, lateStartAnchorGapRange.contains(playingSince - (rawReported - anchorElapsed)) { return 0 }
        return lxMusicNaturalStartLeadSecs
    }

    /// 见 lxMusicNaturalStartLead。只录洛雪的声音、跳回 0 秒量出开头的静音扣掉,四次自然连播早 0.36~0.39 秒。
    public nonisolated static let lxMusicNaturalStartLeadSecs: Double = 0.38

    /// Plexamp 新起一首(界面点播、经它的播放器接口点播):「在放、进度 0」一帧报齐、没有更早的在放信号,声音却比这个锚点早
    /// `plexampFreshStartLeadSecs` 左右。上一首放到头接过来的(自然连播)锚点反而早于声音,交给 `carriesGaplessLead` 那条估,
    /// 这里不补;锚点过了 `plexampFreshStartMaxElapsedSecs` 的(从某个位置点播)不补。只有 Electron 那一代(4.13 及以前)这样,4.50 起(Tauri)新起一首的锚点
    /// 只早约 0.1 秒、不补。`direct` 是在放着按下一首换过来的,锚点反而早,往回扣(见 PlexampSkipStart)。见 02 章决策 242、465。纯函数,selftest 直接覆盖。
    public nonisolated static func plexampFreshStartLead(bundleID: String?, anchorElapsed: Double?, previousPlayedToEnd: Bool,
                                                         electron: Bool, direct: Bool = false) -> Double {
        guard bundleID == PlaybackPlayer.plexamp.bundleIdentifier, electron, !previousPlayedToEnd, let anchorElapsed,
              anchorElapsed >= 0, anchorElapsed <= plexampFreshStartMaxElapsedSecs else { return 0 }
        return direct ? -PlexampSkipStart.leadSecs : plexampFreshStartLeadSecs
    }

    /// 见 plexampFreshStartLead。咔哒文件对出声,界面点播晚 0.44 秒、接口点播晚 0.39 秒。
    public nonisolated static let plexampFreshStartLeadSecs: Double = 0.4

    /// 新起一首的锚点有时带着 0.05 秒,一样晚(咔哒文件对出声晚 0.37 秒)。
    public nonisolated static let plexampFreshStartMaxElapsedSecs: Double = 0.1

    /// Plexamp 自然连播:回绕重估之后这么久之内换了歌名,算同一次自然过渡(实测歌名晚 0.5 秒左右到)。纯函数,selftest 覆盖。
    public nonisolated static func plexampRenameFollowsWrap(wrapAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(wrapAt)
        return age >= 0 && age <= plexampRenameFollowsWrapSecs
    }

    public nonisolated static let plexampRenameFollowsWrapSecs: TimeInterval = 2

    /// 洛雪停了十来秒以上再放(或闲着时点播):先报在放,锚点是那一刻的进度,可它这时才重新打开音频输出,输出设备闲着
    /// (蓝牙耳机睡了)时还要 0.4~0.8 秒才出声,进度停在锚点上等着,之后也不补报锚点。在放信号到时默认输出设备没在转,
    /// 就等它转起来,那一刻才是真起点:位置 = 那之后发的锚点 + 设备转起来至今。`signalAnchor` 是在放信号那一刻快照里的锚点,
    /// 锚点还是它时(新的那份还没到)不算。设备在转(别的 App 在出声,或者暂停没多久、音频输出还开着)时几乎当场出声,不管。
    /// 见 02 章决策 129。纯函数,selftest 直接覆盖。
    /// 设备转起来超过 `lxMusicColdStartMaxAgeSecs` 还没用上的不算:那时的新锚点早该到了,留到后面(拖动、别的播放器开播后
    /// 才放洛雪)按很久以前的转起来时刻算,整首会错开那么多秒。
    public nonisolated static func lxMusicColdStartPosition(anchorElapsed: Double?, signalAnchor: Double?, audioAt: Date?,
                                                            rate: Double, now: Date) -> Double? {
        guard let anchorElapsed, let audioAt, !MediaControlMicros.sameSeconds(anchorElapsed, signalAnchor),
              now.timeIntervalSince(audioAt) <= lxMusicColdStartMaxAgeSecs else { return nil }
        return anchorElapsed + max(0, now.timeIntervalSince(audioAt)) * rate
    }

    /// 见 lxMusicColdStartPosition。设备转起来之后正常一两拍内就用上(转起来那一刻当场补查一次)。
    public nonisolated static let lxMusicColdStartMaxAgeSecs: TimeInterval = 5

    /// 冷恢复时等默认输出设备转起来才算起点(`lxMusicColdStartPosition`)的播放器:洛雪,还有 foobar2000(设备停着时它也是先报在放、
    /// 锚点在按下那一刻,设备 0.3~0.6 秒后才转起来,出声比转起来晚 0.05~0.1 秒,见 02 章决策 213)。`client` 是报会话的那个版本:iPad 版 foobar2000 冷恢复时锚点只早 0.08~0.1 秒,不等。纯函数,selftest 覆盖。
    public nonisolated static func waitsForOutputDeviceOnColdStart(bundleID: String?, client: String? = nil) -> Bool {
        guard client != FoobarMobileNowPlaying.bundleID else { return false }
        return bundleID == PlaybackPlayer.lxMusic.bundleIdentifier || bundleID == PlaybackPlayer.foobar2000.bundleIdentifier
    }

    /// 冷恢复等设备的播放器各自往设备送声的进程:`leadSecs` 是进程开始送声到真出声隔多久(设备的在转信号不可信时按它估),
    /// `closesAfterPauseSecs` 是暂停后多久关输出。只录各自的声音、在 AirPods Max 上量,送声到出声时快时慢、运行时分不出,
    /// 取多数情况的中间:foobar2000 0.04~0.29 秒;洛雪(送声的是它的 Helper 进程)在放信号比它开始送声晚到约 0.1 秒,
    /// 信号到时已在送声、开始时刻记成信号那一刻,从那一刻算 0.02~0.45 秒,多数约 0.2。
    /// 暂停后 foobar2000 约 7.7 秒、洛雪约 10.1 秒关输出。见 02 章决策 246。
    public struct ColdStartAudioProcess: Sendable, Equatable {
        public let player: String
        public let process: String
        public let leadSecs: Double
        public let closesAfterPauseSecs: Double
    }

    public nonisolated static let coldStartAudioProcesses: [ColdStartAudioProcess] = [
        ColdStartAudioProcess(player: PlaybackPlayer.foobar2000.bundleIdentifier,
                              process: PlaybackPlayer.foobar2000.bundleIdentifier, leadSecs: 0.2, closesAfterPauseSecs: 7.7),
        ColdStartAudioProcess(player: PlaybackPlayer.lxMusic.bundleIdentifier,
                              process: "cn.toside.music.desktop.helper", leadSecs: 0.2, closesAfterPauseSecs: 10.1),
    ]

    /// 要看的送声进程:洛雪在它设置里选了别的输出设备时不看它(它的输出不说明默认设备怎样)。纯函数,selftest 覆盖。
    public nonisolated static func coldStartWatchedProcesses(lxOutputsToDefault: Bool) -> [ColdStartAudioProcess] {
        coldStartAudioProcesses.filter { lxOutputsToDefault || $0.player != PlaybackPlayer.lxMusic.bundleIdentifier }
    }

    /// 默认输出设备的在转信号可不可信,在暂停那一拍判:报在转就可信;报没在转、要看的进程里却有还在送声的(刚暂停,输出还开着)
    /// 就不可信(实测 AirPods Max 出着声也一直报没在转)。都没在送声时说不准(nil)。纯函数,selftest 覆盖。
    public nonisolated static func outputFlagBroken(deviceRunning: Bool, processOutputting: Bool) -> Bool? {
        if deviceRunning { return false }
        return processOutputting ? true : nil
    }

    /// 在放信号到时某个进程已经在送声:暂停那一拍它就在送声、暂停后还没到它关输出的时候,是热恢复(当场出声);暂停够久了、没见过暂停,
    /// 或暂停的是别的播放器(那一拍它没在送声),是它刚重新打开、按冷的算。纯函数,selftest 覆盖。
    public nonisolated static func coldStartOutputStillOpen(pauseAt: Date?, outputtingAtPause: Bool, signalAt: Date,
                                                            closesAfterPauseSecs: Double) -> Bool {
        guard let pauseAt, outputtingAtPause else { return false }
        return signalAt.timeIntervalSince(pauseAt) < closesAfterPauseSecs
    }

    /// 设备的在转信号不可信时,冷恢复的出声时刻按「进程开始送声 + `leadSecs`」估;`outputAt` 是进程开始送声的时刻。
    /// 已知这台不可信:到了估的时刻才交出来(早交屏上会先走)。还不知道:进程开始送声 `coldStartFlagGraceSecs` 后设备仍报没在转
    /// 才算不可信,交出估的时刻补算(好的设备开始送声后 0.2~0.6 秒内报在转)。纯函数,selftest 覆盖。
    public nonisolated static func coldStartEstimatedAudioAt(outputAt: Date?, leadSecs: Double, flagKnownBroken: Bool,
                                                             now: Date) -> Date? {
        guard let outputAt else { return nil }
        let audioAt = outputAt.addingTimeInterval(leadSecs)
        if flagKnownBroken { return now >= audioAt ? audioAt : nil }
        return now.timeIntervalSince(outputAt) >= coldStartFlagGraceSecs ? audioAt : nil
    }

    public nonisolated static let coldStartFlagGraceSecs: TimeInterval = 2

    /// 洛雪、any-listen 播放中途改速度:它们只改音频元素、不重报会话,系统那份速度和锚点都还是旧的。`setting` 是它配置里的速度和改的
    /// 时刻(见 `LXMusicPlaybackRate`)。在放、两份速度不一样时,读数从改的那一刻起换成新速度。它们暂停、恢复、跳转、换歌时按新速度
    /// 重报,那之后两份一样,不动。连着改了几次只看得到最后一次。见 02 章决策 130、327。纯函数,selftest 直接覆盖。
    /// 在放却报 0 倍速时(`configRateFillsZeroRate`)速度换成配置里的;读数是按 1 倍速从锚点外推的(`livePositionSeconds`),
    /// 锚点以来那段按配置速度重新拉伸。
    public nonisolated static func configRateCorrected(_ snapshot: MediaControlSnapshot, setting: LXMusicPlaybackRate.Setting?,
                                                       now: Date) -> MediaControlSnapshot {
        guard configRateBundleIDs.contains(snapshot.bundleIdentifier ?? ""), snapshot.playing == true, let setting,
              let reported = snapshot.playbackRate, let elapsed = snapshot.elapsedTime else { return snapshot }
        if reported <= 0 {
            guard configRateFillsZeroRate(bundleID: snapshot.bundleIdentifier), setting.rate > 0 else { return snapshot }
            return snapshot.withPlaybackRate(setting.rate, elapsed: FoobarStretch.position(anchor: snapshot.anchorElapsedTime ?? elapsed,
                                                                                        oneX: elapsed, rate: setting.rate))
        }
        guard abs(setting.rate - reported) > 0.001 else { return snapshot }
        let since = max(0, (snapshot.capturedAt ?? now).timeIntervalSince(setting.changedAt))
        return snapshot.withPlaybackRate(setting.rate, elapsed: elapsed + (setting.rate - reported) * since)
    }

    /// 在放却报 0 倍速时按配置里的速度走的播放器:any-listen 冷启动续播那份会话报 0 倍速、到下一次回绕 / 暂停才重报。
    /// 只列实测过的播放器。纯函数,selftest 覆盖。见 02 章决策 332。
    public nonisolated static func configRateFillsZeroRate(bundleID: String?) -> Bool {
        bundleID == PlaybackPlayer.anyListen.bundleIdentifier
    }

    /// 速度要按它配置文件修正的播放器(见 configRateCorrected)。
    public nonisolated static let configRateBundleIDs: Set<String> = [PlaybackPlayer.lxMusic.bundleIdentifier,
                                                                      PlaybackPlayer.anyListen.bundleIdentifier]

    /// 洛雪开放 API 开着、推来的又是系统会话报的这一首时,位置、速度换成它推的(外推到读数那一刻),在放时标精确、去掉锚点:
    /// 这一路不靠系统锚点,晚到锚点的补偿、冷启动等设备、中途改速度的修正都用不上。报在放而进度还没走(恢复后输出设备还没转起来)
    /// 按等着出声处理;报出错按没在放(洛雪默认出错自动跳下一首)。对不上这一首、没有进度时 nil,照旧走系统会话那一套。
    /// 见 02 章决策 131。纯函数,selftest 直接覆盖。
    public nonisolated static func lxMusicOpenAPISnapshot(_ s: MediaControlSnapshot, state: LXMusicOpenAPI.State?,
                                                          now: Date) -> MediaControlSnapshot? {
        guard s.bundleIdentifier == PlaybackPlayer.lxMusic.bundleIdentifier, let state,
              LXMusicOpenAPI.describes(state, title: s.title, artist: s.artist),
              let position = LXMusicOpenAPI.position(state, now: s.capturedAt ?? now) else { return nil }
        let rate = (state.playbackRate ?? 0) > 0 ? (state.playbackRate ?? 1) : 1
        let systemPlaying = s.playing == true
        switch state.status {
        case "error":
            return s.withLXMusicClock(position: position, playing: false, rate: rate, waiting: false)
        case "playing":
            return s.withLXMusicClock(position: position, playing: systemPlaying, rate: rate, waiting: !state.advancing)
        default:
            return s.withLXMusicClock(position: position, playing: systemPlaying, rate: rate, waiting: false)
        }
    }

    /// 见 lxMusicColdStartPosition。在放信号之后最多等设备转起来这么久,过了不管。
    public nonisolated static let lxMusicColdStartWaitSecs: TimeInterval = 3

    /// 见 lateStartAnchorLead。超过上沿更像是中途卡了一下,不当成晚到的开播锚点。
    public nonisolated static let lateStartAnchorGapRange: ClosedRange<Double> = 0.15...0.8

    /// 见 qqLateZeroAnchorLead。
    public nonisolated static let qqLateZeroAnchorMinGapSecs: Double = 0.15
    /// 见 qqLateZeroAnchorLead。
    public nonisolated static let qqLateZeroAnchorLeadSecs: Double = 0.12

    /// `resumeDropsToTrackStart` 按住时从哪里接着走。Reamp 是真的从暂停处接着放,恢复信号到这一拍处理之间已经走了一截
    /// (实测约 0.26 秒),按信号之后的时间补上 —— 停在暂停位置的话整段落后这一截,而它补来的准锚点差得不够多,伺服不纠。
    /// QQ 那种多半是暂停着换了歌,停在暂停位置。纯函数,selftest 直接覆盖。
    public nonisolated static func resumeHoldSeed(bundleID: String?, frozen: Double, sinceSignal: Double) -> Double {
        guard bundleID == PlaybackPlayer.reamp.bundleIdentifier else { return frozen }
        return frozen + max(0, sinceSignal - resumeAudioLagSecs(bundleID: bundleID))
    }

    /// QQ 暂停着开播另一首时先报这一首在放、读数掉回开头,0.3~0.6 秒后才换歌名。恢复那一拍读数回到开头、暂停位置却在后面:
    /// 按暂停位置接着走,最多 `resumeZeroHoldSecs`;这期间换了歌名就是换歌,到点还是这一首(暂停中拖回开头)再采信读数。
    /// 不按住的话界面会先跳回这一首开头再换歌。见 02 章决策 120。
    /// Reamp 恢复播放那一拍同样先报一份进度 0 的锚点,约 0.6~0.9 秒后才补准确的,按同一条按住。见 02 章决策 126。
    /// 只认这两家。纯函数,selftest 直接覆盖。
    public nonisolated static func resumeDropsToTrackStart(bundleID: String?, frozen: Double?, reported: Double) -> Bool {
        guard bundleID == PlaybackPlayer.qqMusic.bundleIdentifier || bundleID == PlaybackPlayer.reamp.bundleIdentifier,
              let frozen else { return false }
        return reported <= anchorLagFreshStartMaxSecs && frozen - reported > seekJumpToleranceSecs
    }

    /// `resumeDropsToTrackStart` 最多按住多久。Reamp 暂停着重新打开同一个文件(从头放)也是先报 0,之后不再补:按得越久,
    /// 屏上停在旧位置越久,所以按它补准锚点的最晚时刻(实测 0.88 秒)留点余量;到点那一刻补查一次(`resumeZeroHoldDueBy`),
    /// 不等下一次轮询。QQ 照旧 `trackEndZeroHoldSecs`。纯函数,selftest 直接覆盖。
    public nonisolated static func resumeZeroHoldSecs(bundleID: String?) -> TimeInterval {
        bundleID == PlaybackPlayer.reamp.bundleIdentifier ? 1.2 : trackEndZeroHoldSecs
    }

    /// 按住那一段读到的进度条(`ReampProgressBar`)说明是重新打开从头放:进度条 ≤ 1 秒、屏上(按住的位置)比它靠后
    /// `seekJumpToleranceSecs` 以上。恢复播放时进度条停在暂停位置的整秒,不算。纯函数,selftest 直接覆盖。
    public nonisolated static func resumeZeroIsRestart(barSeconds: Double?, shown: Double) -> Bool {
        guard let barSeconds else { return false }
        return barSeconds <= 1 && shown - barSeconds > seekJumpToleranceSecs
    }

    /// Reamp 恢复后 `resumeAnchorWindowSecs` 内读数跳回开头(暂停着重新打开同一个文件):它报的那份开头锚点有时比真实出声
    /// 晚约 0.5 秒(也有准的),恢复信号的时刻反而准。位置按「恢复信号至今」算,夹在读数和读数 + `restartAnchorLateMaxSecs`
    /// 之间;读数不在开头(> 3 秒)、不在窗口里、不是 Reamp 为 nil。见 02 章决策 126。纯函数,selftest 直接覆盖。
    public nonisolated static func restartFromTopPosition(bundleID: String?, reported: Double, sinceResume: Double?,
                                                          sinceWatchStart: Double?) -> Double? {
        guard bundleID == PlaybackPlayer.reamp.bundleIdentifier, let sinceResume, let sinceWatchStart,
              sinceWatchStart <= resumeAnchorWindowSecs, reported <= trackEndZeroMaxReportedSecs + 1 else { return nil }
        let fromSignal = sinceResume - resumeAudioLagSecs(bundleID: bundleID)
        return min(max(fromSignal, reported), reported + restartAnchorLateMaxSecs)
    }

    /// 见 restartFromTopPosition:实测开头锚点最多晚 0.49 秒。
    public nonisolated static let restartAnchorLateMaxSecs: Double = 0.6

    /// 进度条说明是重新打开从头放之后从哪里走:读数已经在开头(≤ 3 秒)的按 `restartFromTopPosition` 那样夹住;
    /// 读数还是暂停时那份旧锚点外推出来的(补发旧锚点「在放」那种,0.5 秒后才报开头锚点),直接取恢复信号至今。纯函数,selftest 覆盖。
    public nonisolated static func restartFromBarPosition(bundleID: String?, reported: Double, sinceResume: Double) -> Double {
        let fromSignal = max(0, sinceResume - resumeAudioLagSecs(bundleID: bundleID))
        guard reported <= trackEndZeroMaxReportedSecs + 1 else { return fromSignal }
        return min(max(fromSignal, reported), reported + restartAnchorLateMaxSecs)
    }

    /// 正按住的那一段什么时候到点;不在按住、或不是 Reamp 时为 nil(QQ 按住期间会换歌名,不用补查)。纯函数,selftest 直接覆盖。
    public nonisolated static func resumeZeroHoldDueBy(bundleID: String?, since: Date?) -> Date? {
        guard bundleID == PlaybackPlayer.reamp.bundleIdentifier, let since else { return nil }
        return since.addingTimeInterval(resumeZeroHoldSecs(bundleID: bundleID))
    }

    /// Reamp 恢复播放后盯着的那份锚点,见 `resumeAnchorStep`。
    public struct ResumeAnchorWatch: Equatable, Sendable {
        /// 恢复那一拍。
        public var resumedAt: Date
        /// 恢复那一拍起 `resumeAnchorWindowSecs` 内见到的最后一份锚点(elapsed):不拿它伺服。
        public var distrustedAnchorElapsed: Double?

        public init(resumedAt: Date, distrustedAnchorElapsed: Double?) {
            self.resumedAt = resumedAt
            self.distrustedAnchorElapsed = distrustedAnchorElapsed
        }
    }

    /// Reamp 恢复播放后补报的锚点常常不准(偏零点几秒、方向不定),按住时接着走的位置(`resumeHoldSeed` / `resumeSeedSeconds`)
    /// 反而准:恢复后 `resumeAnchorWindowSecs` 内见到的锚点记下来,之后读数还是它时不拿它伺服(`skipServo`),照外推走;
    /// 换了锚点(拖动、换歌)就不再盯,照常伺服。窗口里一律不伺服。只认 Reamp。见 02 章决策 126。纯函数,selftest 直接覆盖。
    public nonisolated static func resumeAnchorStep(bundleID: String?, watch: ResumeAnchorWatch?, anchorElapsed: Double?,
                                                    now: Date) -> (watch: ResumeAnchorWatch?, skipServo: Bool) {
        guard bundleID == PlaybackPlayer.reamp.bundleIdentifier, var watch else { return (nil, false) }
        if now.timeIntervalSince(watch.resumedAt) <= resumeAnchorWindowSecs {
            if let anchorElapsed { watch.distrustedAnchorElapsed = anchorElapsed }
            return (watch, true)
        }
        guard let distrusted = watch.distrustedAnchorElapsed, MediaControlMicros.sameSeconds(anchorElapsed, distrusted) else {
            return (nil, false)
        }
        return (watch, true)
    }

    /// 恢复播放那一拍开始盯;不是 Reamp 为 nil。见 `resumeAnchorStep`。
    public nonisolated static func resumeAnchorWatchStart(bundleID: String?, anchorElapsed: Double?, now: Date) -> ResumeAnchorWatch? {
        guard bundleID == PlaybackPlayer.reamp.bundleIdentifier else { return nil }
        return ResumeAnchorWatch(resumedAt: now, distrustedAnchorElapsed: anchorElapsed)
    }

    /// 见 resumeAnchorStep。Reamp 恢复后约 0.6~0.8 秒补报锚点(先报 0 的那种也在这之内)。
    public nonisolated static let resumeAnchorWindowSecs: TimeInterval = 3

    /// QQ 暂停时多数不重发锚点;补发的是整秒下取整的值,或者暂停前刚重发过的、时间戳新而值少一秒的旧值,都比暂停那一刻早。
    /// 所以暂停事件冻住了外推时,暂停那一拍按屏上位置停住(见 posHeldPause),之后它再报的值按 `pausedReadingReplacesShown`
    /// 决定换不换。见 02 章决策 118。
    /// Reamp 暂停那一拍报的是上一份锚点(恢复播放后那份常没被更正,偏零点几秒),约 1 秒后才补准确的停住位置,
    /// 同样按屏上位置停住。见 02 章决策 126。
    /// 洛雪暂停时不报停在哪,系统按上一份锚点外推出一个值;开播锚点晚到时补上的那一截不在里面。见 02 章决策 129。
    /// 只认这三家。纯函数,selftest 直接覆盖。
    public nonisolated static func holdsShownPositionAtPause(bundleID: String?, frozenByEvent: Bool) -> Bool {
        guard frozenByEvent else { return false }
        return bundleID == PlaybackPlayer.qqMusic.bundleIdentifier || bundleID == PlaybackPlayer.reamp.bundleIdentifier
            || bundleID == PlaybackPlayer.lxMusic.bundleIdentifier
    }

    /// 按屏上位置停住的暂停,播放器再报的值什么时候换上:比屏上还靠前(下取整的值都比真位置早,还靠前说明屏上落后),
    /// 或者差出 `pausedReadingSeekSecs` 以上(暂停中拖过)。纯函数,selftest 直接覆盖。
    public nonisolated static func pausedReadingReplacesShown(reported: Double, shown: Double) -> Bool {
        reported - shown > flooredForwardSnapEpsilonSecs || abs(reported - shown) > pausedReadingSeekSecs
    }

    /// 见 pausedReadingReplacesShown。
    public nonisolated static let pausedReadingSeekSecs: Double = 1.5

    /// 暂停事件没冻住外推、是轮询读到才知道停了的那一拍(焦点被别家占着时只能靠按 bundle id 单问),QQ 停在哪:
    /// 它那份暂停读数是这一段开播时的旧锚点(实测停在 37 秒时报 25),交回焦点补来的暂停帧还是那份、时间戳也旧,
    /// 照读数停会少十几秒、照交回时刻外推又多出整段占用。暂停只能发生在上一拍还在放到这一拍之间,取中点当暂停时刻,
    /// 按屏上外推停在那里(之后按 QQ 的停住规则,见 holdsShownPositionAtPause)。上一拍太久以前(轮询卡过)就不估。
    /// 只认 QQ Mac 版。纯函数,selftest 覆盖。见 02 章决策 363。
    public nonisolated static func unseenPauseInstant(bundleID: String?, frozenByEvent: Bool, readingAnchor: Double?,
                                                      lastPlayingAnchor: Double?, lastPlayingAt: Date?,
                                                      observedAt: Date) -> Date? {
        guard bundleID == PlaybackPlayer.qqMusic.bundleIdentifier, !frozenByEvent, let lastPlayingAt,
              let readingAnchor, let lastPlayingAnchor, MediaControlMicros.sameSeconds(readingAnchor, lastPlayingAnchor)
        else { return nil }
        let gap = observedAt.timeIntervalSince(lastPlayingAt)
        guard gap >= 0, gap <= unseenPauseMaxGapSecs else { return nil }
        return lastPlayingAt.addingTimeInterval(gap / 2)
    }

    /// 见 unseenPauseInstant。播放档轮询 2 秒一拍,留两拍余量。
    public nonisolated static let unseenPauseMaxGapSecs: TimeInterval = 4.5

    /// 焦点被别家占着、QQ 在放时轮询加快到这个间隔:暂停只能靠单问发现,间隔越短 unseenPauseInstant 估的暂停时刻越准
    /// (中点误差 ≤ 半个间隔)。见 02 章决策 363。
    public nonisolated static let focusLostQQPollInterval: TimeInterval = 0.5

    /// 这一拍该不该按 `focusLostQQPollInterval` 轮询:QQ Mac 版在放,而且焦点在别家、正靠单问取它的数。纯函数,selftest 覆盖。
    public nonisolated static func pollsFastWhileFocusLost(bundleID: String?, playing: Bool, directQueryTarget: PlaybackPlayer?) -> Bool {
        playing && bundleID == PlaybackPlayer.qqMusic.bundleIdentifier && directQueryTarget == .qqMusic
    }

    /// 报在放之后多久才真出声:恢复那一拍的前跳上界扣掉这一截。QQ 实测 0.05~0.21 秒、平均约 0.12,别的播放器 0。
    /// 见 02 章决策 118。纯函数,selftest 直接覆盖。
    public nonisolated static func resumeAudioLagSecs(bundleID: String?) -> Double {
        bundleID == PlaybackPlayer.qqMusic.bundleIdentifier ? 0.12 : 0
    }

    // 稳定播放期间不能只按墙钟外推、完全不回看真实读数:任何播种时刻带进来的偏差(App 启动那一拍的读数毛刺、恰好整个落在两次
    // 2 秒轮询之间而完全没被观察到的短暂停,墙钟累加器会把暂停时长也当播放时间加进去)只要小于 2 秒的 seek 容差,就会永久
    // 锁死(reported−predicted 恒等于同一个值,本地进度跟网页一直差一截)。
    //
    // 所以对偏差做指数滑动平均(EMA):持续、同号的真实偏差会让 EMA 收敛到偏差值本身,超过门槛就把外推基准一次性校正回真实
    // 读数(snap)并触发重新锚定;零均值的读数噪声(QQ 音乐 elapsedTimeNow 的 ±1~1.5s 抖动)在 EMA 里相互抵消、到不了门槛。
    // 三档参数按数据源画像选(见 PositionSourceTier):
    // - precise(Apple Music,AppleScript 播放头,读数精确到 ~0.1s):alpha 0.5、门槛
    //   0.15s——持续偏差两三轮(4~6 秒)就校正,稳定期读数噪声 ±0.06s 的 EMA 幅度 ~±0.04,
    //   离门槛很远,不会误触发。
    // - cleanExtrapolated(media-control 纯墙钟外推的源):alpha 0.3、门槛 0.4s——稳态抖动
    //   ±0.05s 离门槛很远;换歌初期播种进来的 0.4~1.3s 超前(MediaRemote 脏窗口)两轮
    //   (~4 秒)就校正;暂停/切换瞬间的单发陈旧读数(实测 -1.27s)只把 EMA 推到 -0.38,
    //   不触发回跳,下一轮干净读数就衰减掉。
    // - noisyFloored(QQ 音乐/网易云,media-control 外推读数):alpha 0.3、门槛
    //   1.0s——±1.5s 零均值抖动的 EMA 分布 ~±0.6,大部分时间到不了 1.0;真有持续 1 秒
    //   以上的锁死偏差(同样低于 2 秒 seek 容差)时几轮后能修正。
    // 纯函数,selftest 直接覆盖(nonisolated:不碰任何 @MainActor 隔离状态)。
    public nonisolated static func servoDecision(errEMA: Double, error: Double, tier: PositionSourceTier) -> (newEMA: Double, snap: Bool) {
        let alpha: Double, threshold: Double
        switch tier {
        case .precise: (alpha, threshold) = (0.5, 0.15)
        case .cleanExtrapolated: (alpha, threshold) = (0.3, 0.4)
        case .noisyFloored: (alpha, threshold) = (0.3, 1.0)
        }
        // cleanExtrapolated 的单样本限幅(冻结守卫的配套):锚点冻结的
        // **第一拍**只表现为一次大负偏差(实测 -1.74),冻结检测要到第二拍(报告值
        // 连续没动)才认得出来 —— 不限幅的话第一拍 0.3×(-1.74) = -0.52 就冲过 0.4
        // 门槛,歌词被拖回半秒。限在 ±0.75:单发异常最多把 EMA 推到 ±0.225,到不了
        // 门槛;真实的持续偏差只是多等一轮(0.8s 偏差第 3 轮仍能校正,见 selftest)。
        let clamped = tier == .cleanExtrapolated ? max(-0.75, min(0.75, error)) : error
        let newEMA = errEMA * (1 - alpha) + clamped * alpha
        return (newEMA, abs(newEMA) > threshold)
    }

    /// 恢复播放时,播种值最多允许比冻结值超前这么多的硬上限(兜底)。
    ///
    /// 正常取值是"状态信号到达至今"这段(实测中位数 0.338s,见 `resumeSeedSeconds`);
    /// 这个常量只在拿不到信号时兜底 —— 那时宁可不砍,也别按一个猜出来的上界砍。
    /// 播放档轮询是 2 秒一拍,取它。
    public nonisolated static let resumeMaxForwardCapSecs: Double = 2.0

    /// 从暂停恢复那一拍该用哪个位置播种。纯函数,selftest 直接覆盖。
    ///
    /// 别直接采信这一笔读数:暂停期间 media-control 的 `elapsedTimeNow` **照样按暂停前的
    /// rate 空转**(见 `livePositionSeconds` 开头那段),恢复那一笔因此普遍超前真实位置 ——
    /// 真机 17 次恢复实测前跳 +0.37~+1.93s,而位置在暂停期间根本没走。种偏之后伺服要
    /// 上百秒才拉得回来,这期间歌词一直偏快(用户视角:"进度偏一点,暂停一下就正常")。
    ///
    /// 冻结值(`pausedPositionMs`)是播放器暂停时自报的真实位置,**暂停中拖进度条也会刷新它**,
    /// 所以它就是恢复那一刻的真值;真正未知的只有"从真按下播放到我们查到"这段延迟。
    /// 它的上界是**恢复信号到达至今**这段(`posStateSignalAt`,实测 0.31~0.43s)——
    /// 恢复不可能发生在信号之前。超过这个上界的超前一律削掉。
    ///
    /// 上界只能用状态信号,不能用"距上一次观测"(暂停档轮询 6 秒一拍,那个上界一路顶到
    /// 兜底值、等于没砍 —— 实测过,中位数反而从 −0.273 退到 −0.350)。
    ///
    /// 落后或小幅超前**原样采信**:播放器真报了个新位置(暂停中拖动、跨曲恢复)就该听它,
    /// 这道闸只砍"不可能发生的前跳"。
    ///
    /// - capSecs: 上界的封顶。拿到「恢复播放」那种信号(见 resumeSignalAge)时传 `.infinity`:那时上界本身就是真的。
    public nonisolated static func resumeSeedSeconds(
        reported: Double, frozen: Double?, maxForwardSecs: Double, capSecs: Double = resumeMaxForwardCapSecs
    ) -> Double {
        guard let frozen else { return reported }
        let ceiling = frozen + min(max(0, maxForwardSecs), capSecs)
        return reported > ceiling ? ceiling : reported
    }

    /// 这个播放器恢复播放那一拍的读数会不会跑到声音前面。Kaset 的位置取自它网页里 video 的 `currentTime`(或对过账的
    /// 网页时钟),暂停期间不空转,读到的只会晚、不会早:恢复(含换歌后从加载走起来)那一拍原样采信,不按
    /// `resumeSeedSeconds` 削。VOX 的位置是它 AppleScript 报的播放头,跟真实出声差几毫秒、暂停期间不走,同样原样采信:
    /// 恢复认得晚(没等到恢复信号、靠暂停档轮询才看到)时,上限按兜底的 2 秒算,会把准的读数削掉一截(见 02 章决策 152)。
    /// Pine Player 的位置是 `PinePlayhead` 从它恢复那份锚点起算的(暂停前的位置接上,或进度条校准过),同样原样采信。
    /// Swinsian 的位置是 `SwinsianPlayhead` 从它恢复的锚点起算、再按脚本整秒的跳变对时的,同样原样采信。
    /// Audirvana 的位置是它脚本报的播放头,跟真实出声差 0.01~0.03 秒、暂停期间不走,同样原样采信。
    /// Cog 的位置是 `CogPlayhead` 从它恢复那份锚点补上固定量、再按 Position 滑块校准的,同样原样采信。
    /// IINA 的位置是 `IINAPlayhead` 从它恢复那份锚点(差 0.02 秒内)起算的,同样原样采信。
    /// VLC 的位置是 `VLCPlayhead` 按恢复后的整秒读数收窄出来的,同样原样采信。
    /// 波点音乐的位置是 `BodianPlayhead` 从出声那一份锚点倒推的(停住的位置接上),同样原样采信。
    /// Serato DJ 的位置是从上台那一刻自己计时的(`SeratoPlayerInfo`),没有锚点可削,同样原样采信。
    /// Plexamp 暂停那条锚点比实际停下处少约 0.3 秒,恢复那条是准的:按暂停位置封顶会把恢复后的位置压慢 0.2 秒、直到下一份
    /// 锚点,同样原样采信(见 02 章决策 242)。
    /// iPad 版网易云(`client`:这份会话实际是谁报的)恢复那一拍的锚点对真值在 0.01 秒上下,换歌开播那一拍补过提前量
    /// (`NetEaseIPadNowPlaying.bareStartLead` / `fullStartLead`),同样原样采信,不然提前量被削成信号至今那一截。见 02 章决策 198。
    /// iPad 版 QQ 音乐开播后那一帧改写帧带着准的进度,常正好落在速率翻 1 那一拍,同样原样采信。见 02 章决策 204。
    /// iPad 版酷狗暂停帧报的就是停住的位置,按「播放」恢复时补成的在放锚点从恢复那一刻起算(`KugouIPadNowPlaying`),同样原样采信。
    /// 见 02 章决策 292。
    /// 酷狗概念版恢复那一帧多半不报,补成的在放锚点从输出重新打开或 Lyrimuse 发出播放那一刻起算(`KugouLiteNowPlaying`),同样原样采信。
    /// any-listen 恢复那一拍的锚点不超前(对出声 −0.02~−0.08 秒);暂停中跳转不发锚点,恢复那份才带着跳到的位置,
    /// 按暂停位置封顶会整段慢掉跳过去的那一截,同样原样采信。见 02 章决策 323。
    /// Spotube 恢复时先只报「在放」,位置从停住处、时刻从头一次见到它在放起算(`SpotubeSessionAnchor`),同样原样采信。
    /// 别的播放器照旧削。纯函数,selftest 覆盖。
    public nonisolated static func resumeReadingNeverLeads(bundleID: String?, client: String? = nil) -> Bool {
        bundleID == PlaybackPlayer.kaset.bundleIdentifier || bundleID == PlaybackPlayer.vox.bundleIdentifier
            || bundleID == PlaybackPlayer.pinePlayer.bundleIdentifier || bundleID == PlaybackPlayer.swinsian.bundleIdentifier
            || bundleID == PlaybackPlayer.plexamp.bundleIdentifier || bundleID == PlaybackPlayer.mygoMusic.bundleIdentifier
            || bundleID == PlaybackPlayer.audirvana.bundleIdentifier || bundleID == PlaybackPlayer.cog.bundleIdentifier
            || bundleID == PlaybackPlayer.seratoDJ.bundleIdentifier || bundleID == PlaybackPlayer.iina.bundleIdentifier
            || bundleID == PlaybackPlayer.anyListen.bundleIdentifier || bundleID == PlaybackPlayer.vlc.bundleIdentifier
            || bundleID == PlaybackPlayer.ytmRs.bundleIdentifier || bundleID == BodianPlayhead.bundleID
            || bundleID == PlaybackPlayer.spotube.bundleIdentifier
            || client == NetEaseIPadNowPlaying.bundleID || client == QQIPadNowPlaying.bundleID
            || client == KugouIPadNowPlaying.bundleID || client == KugouLiteNowPlaying.bundleID
    }

    /// iPad 版酷狗(`client`:这份会话实际是谁报的)按「播放」恢复时,恢复那一拍按只换时间戳的那一帧播种(长停后实测早 0.12~0.17 秒),
    /// 补来的晚锚点挪过之后才准(`KugouIPadNowPlaying.lateResumeAnchor`),两者差在伺服门槛以下、它播放中又不重发锚点,
    /// 不对齐就整段偏早到下次暂停。读数换成这份晚锚点就对齐一次,同一份不再对齐。跳转帧(`KugouIPadNowPlaying.seekAnchor`)同一个判法。
    /// 见 02 章决策 292。纯函数,selftest 覆盖。
    public nonisolated static func adoptsKugouLateResume(client: String?, lateResumeAt: Date?, adopted: Date?) -> Bool {
        guard client == KugouIPadNowPlaying.bundleID, let lateResumeAt else { return false }
        return lateResumeAt != adopted
    }

    /// 漏了开播那一行、由轮询补记起点的播放器(iPad 版网易云、iPad 版酷狗、酷狗概念版、foobar2000、MyGo):换歌那一拍读到时锚点刚打下、还不能认,
    /// 下一拍才认出来往前补,同一份锚点的读数因此往前跳一截,差在伺服门槛附近、要好几拍才追平,读到就对齐一次。只认开播那份锚点
    /// (进度不超过 `polledStartMaxAnchorElapsed`,酷狗概念版连同随后那份准的)、开播头几秒、往前跳的。见 02 章决策 464。纯函数,selftest 覆盖。
    public nonisolated static func alignsPolledStart(client: String?, anchorElapsed: Double?, reported: Double, predicted: Double) -> Bool {
        guard client == NetEaseIPadNowPlaying.bundleID || client == KugouIPadNowPlaying.bundleID
                || client == KugouLiteNowPlaying.bundleID || client.map(CoverStartAnchor.players.contains) == true,
              let anchorElapsed, reported <= polledStartAlignMaxReported else { return false }
        let maxAnchorElapsed = client == KugouLiteNowPlaying.bundleID ? polledStartMaxFollowElapsed : polledStartMaxAnchorElapsed
        return anchorElapsed <= maxAnchorElapsed && polledStartJumpSecs.contains(reported - predicted)
    }

    /// 酷狗概念版开播那份锚点先按晚到的往前挪、约 0.6 秒后跟来一份又认出它本来就准(`KugouLiteNowPlaying.First.followed`):读数往回跳
    /// 约 0.56 秒,走伺服要六七秒才校正、还留约 0.13 秒,读到就对齐一次。只认开播头几秒、那份锚点进度 0.4 秒以内、往回跳的。见 02 章决策 467。纯函数,selftest 覆盖。
    public nonisolated static func alignsFollowedStart(client: String?, anchorElapsed: Double?, reported: Double, predicted: Double) -> Bool {
        guard client == KugouLiteNowPlaying.bundleID, let anchorElapsed, anchorElapsed <= KugouLiteNowPlaying.partialStartMaxElapsed,
              reported <= polledStartAlignMaxReported else { return false }
        return polledStartJumpSecs.contains(predicted - reported)
    }

    /// 开播那份锚点补过之后的进度最多是多少(iPad 版网易云补在进度上,最多 0.45)。
    nonisolated static let polledStartMaxAnchorElapsed: Double = 0.5
    /// 酷狗概念版自然连播后约 1 秒还会来一份准的,进度 1.1~1.55。
    nonisolated static let polledStartMaxFollowElapsed: Double = 2
    /// 读数到这里为止算开播头几秒(轮询约 2 秒一次,留到第三拍)。
    nonisolated static let polledStartAlignMaxReported: Double = 6
    /// 补量让读数往前跳多少(五家补 0.3~0.56 秒,两头各留约 0.1)。
    nonisolated static let polledStartJumpSecs: ClosedRange<Double> = 0.2...0.7

    /// 冻结检测:曲目/广告结尾 Spotify 会把 MediaRemote 锚点冻住 ——
    /// 实测广告结尾 elapsedTimeNow 卡死 6 秒,真声一路走到落后 8 秒。播放中墙钟走了
    /// gap、报告值却几乎没动,这份读数**必然**陈旧(音频在播,诚实的位置不可能不动)。
    /// 判的是"几乎没动"(绝对值),不是"没前进":真实的向后 seek 是大负数、解冻那一拍
    /// 是大正数,都不命中,照常走 seek 分支。gap < 0.75s 的样本不判 —— 事件触发的
    /// 250ms 补查间隔太短,正常前进量也接近 0,分不出真假。只对 cleanExtrapolated
    /// 启用:QQ/网易云的整秒地板在 2s 轮询下本来就该前进 ≥1s,不需要;precise 更不需要。
    /// 纯函数,selftest 直接覆盖。
    public nonisolated static func isFrozenReport(
        reportedAdvance: Double, gap: Double, rate: Double, tier: PositionSourceTier
    ) -> Bool {
        tier == .cleanExtrapolated && gap >= 0.75
            && abs(reportedAdvance) < max(0.1, 0.15 * gap * rate)
    }

    // ---- Spotify 自然切歌(gapless)锚点超前校正 --------------------------
    //
    // 量出来的偏移(样本:Forever Love→在那遙遠的地方,media-control 0.25s 采样 + 旧曲连续外推
    // 做真值):gapless 自然切歌时,Spotify 在**旧曲真声还剩 ~0.84s** 时就换了元数据并
    // 打好新曲锚点(elapsedTime=0),此后整首歌 elapsedTimeNow 恒定超前真声 +0.888s
    // (±0.009s,60s 窗口内纹丝不动,锚点从不重打)。手动点播的锚点是点击瞬间打的、与
    // 真声对齐,所以准——这就是"自然切歌整首偏快、单独点播正常"的完整机理。
    //
    // 伺服(servoDecision)对这种偏差**结构性失明**:稳定播放期间每笔读数都从同一个
    // 超前锚点外推,与我们的墙钟外推步调完全一致,reported−predicted 恒 ≈0,EMA 永远
    // 够不到门槛。所以必须在换歌那一拍用外部真值把偏置量出来、之后每笔读数都扣掉。
    //
    // 真值来源=**上一首歌自己的连续外推**:音频时间是连续的,换歌被观察到那一刻,新曲
    // 的真实位置就是旧曲外推位置越过其时长的量(overrun;负值=旧曲真声还没放完,新曲
    // 位置为负,UI 侧 extrapolatedPositionMs 天然钳到 0,表现为歌词等真声开始才起走)。
    // 旧曲外推的时钟偏移实测 std 0.008s,足够当真值。
    //
    // 这套连续性估计**只给 media-control 那条路用**(cleanExtrapolated 档,以及 Spotify 退回
    // media-control 时)。Spotify 自己的 `player position` 同样整首领先,但不能这么估:交界处声音
    // 并不连续,估出来偏小甚至为负 —— 那条路按起播方式给领先量,见 SpotifyStartKind。
    //
    // 偏置的生命周期:换歌估计(守卫见 naturalAdvanceCorrection);真实 seek(Spotify
    // 会重打锚点,重打后的锚点是准的)清零并改信原始读数;暂停时按读数来源分(见
    // biasSurvivesAnchor);手动换歌/非 Spotify 清零。
    /// 换歌被观察到时,旧曲连续外推位置与其时长的最大允许差距——超出说明不是"自然播完
    /// 切歌"(手动跳歌/外推基准已陈旧),不做校正。取值覆盖实测 ~0.84s 的元数据提前量 +
    /// 通知触发轮询的 ~0.3-0.6s 延迟,再留余量。
    public nonisolated static let naturalAdvanceWindowSecs = 4.0
    /// 锚点超前量的可信区间。下限滤掉测量噪声(Apple Music 级精度的源天然落在这之下);上限之外视为陈旧读数(换歌瞬间
    /// elapsedTimeNow 可能还挂着上一首的值,如 30.3 vs 0.02)或模型失效,放弃校正、照常采信(seek 分支会兜住陈旧值)。
    /// 真实偏置 0.69~1.32s;2.5s 的上限同时把"手动跳歌恰好发生在结尾窗口内"这种误判的伤害钉死在 ≤2.5s(且仅那一首、且是偏慢)。
    public nonisolated static let naturalAdvanceMaxBiasSecs = 2.5
    public nonisolated static let naturalAdvanceMinBiasSecs = 0.05

    /// 自然切歌锚点偏置估计。纯函数,selftest 直接覆盖。
    /// - reported: 新曲第一笔**原始**读数(elapsedTimeNow,未扣任何偏置)
    /// - overrun: 换歌被观察到那一刻,旧曲连续外推位置 − 旧曲时长(负=真声还没放完)
    /// - 返回 (seed, bias):seed=新曲播种位置(=overrun,允许为负),bias=之后每笔读数
    ///   要扣除的超前量;nil=窗口外/偏置不可信,按原逻辑采信读数。
    public nonisolated static func naturalAdvanceCorrection(
        reported: Double, overrun: Double
    ) -> (seed: Double, bias: Double)? {
        guard abs(overrun) <= naturalAdvanceWindowSecs else { return nil }
        let bias = reported - overrun
        guard bias > naturalAdvanceMinBiasSecs, bias <= naturalAdvanceMaxBiasSecs else { return nil }
        return (overrun, bias)
    }

    /// 这份读数带不带"gapless 自然切歌后新曲位置领先真声"的毛病 —— 自然切歌校正与
    /// repeat-one 回绕重估的总闸。纯函数,selftest 直接覆盖。
    ///
    /// 别收回成只看档位:Spotify 的 `player position` 归 precise 档(稳态干净、伺服按精确源
    /// 调参),但它每次起播后都整首领先一截、伺服对它结构性失明(读数与外推同出一个钟)。
    /// 两件事正交,只按档位开就会整首歌偏快、一暂停才对齐。Spotify 那一档具体怎么扣见 SpotifyStartKind。
    ///
    /// 酷狗不开:它的钟在单曲循环回绕与自然切歌处都是连续的(实测差 0.04~0.08s),按旧曲外推越界量估出来的
    /// 只是我们自己外推的误差,而那个偏置一暂停也清不掉。自然切歌晚打的锚点另由
    /// `MediaControlClient.resetAnchorStartCorrection` 按先到的归零锚点补。数据见 02 章「酷狗单曲循环报暂停」「酷狗自然切歌」。
    ///
    /// Amazon Music 不开:它的位置是 `AmazonMusicPlayhead` 自己的钟,自然连播的出声延迟由界面校准
    /// (`AmazonMusicUIProbe`)量出来扣掉;这里再按连续性估一遍就是扣两次,整首慢一个偏置。见 02 章决策 68。
    ///
    /// 洛雪不开:它换歌不是无缝的(会话撤掉、重新加载再开播),新歌的锚点是落后真声、不是超前,按连续性估出来的是负数;
    /// 自然连播晚到的那一截由 `lxMusicNaturalStartLead` 按实测补。见 02 章决策 128。
    ///
    /// Pear Desktop 不开:同洛雪,换歌先撤会话、新歌先发一份速率 0 的占位再发开播锚点,锚点落后真声;
    /// 晚的那一截由锚点滞后学习补(暂停那一拍报的是真实位置)。见 02 章决策 224。
    ///
    /// any-listen 不开:同 Pear,换歌先撤会话约 0.5 秒,新歌锚点比出声晚约 0.5 秒,按连续性估出来的是负数;
    /// 晚的那一截同样交锚点滞后学习。见 02 章决策 323。
    ///
    /// 歌手栏装字幕的听书播放器(`PlayerSubtitles`)不开:字幕的起点就是它发的锚点,按锚点走才跟字幕对得上。
    ///
    /// Spotube 不开:两首之间有 0.1~0.3 秒空当,新歌锚点本身是准的(`SpotubeSessionAnchor`),按连续性估出来的是那段空当。
    ///
    /// Reamp 不开:自然连播、单曲循环回绕时新锚点本来就准(晚的那种由 `ReampSessionAnchor` 挪回来)。它从暂停换到下一份内容时
    /// 先翻「在放」、约 0.5 秒后才换歌名,停在歌尾的旧钟会在这半秒里走过头,被当成自然连播;开着交叉淡入时新歌从淡入那一刻
    /// 就在出声,按旧歌的剩余时长估会整首慢掉淡入那一截。见 02 章决策 445。
    ///
    /// Plexamp 开:精确档,但自然连播、单曲循环回绕时新曲的「进度 0」锚点比声音早约 0.5 秒,之后不再重发。见 02 章决策 242。
    ///
    /// 酷我 不开:换歌时先翻「在放」再换歌名,停在歌尾的旧钟会在这半秒里走过头,被当成自然连播,旧歌的剩余时长被当成超前量
    /// 扣掉,离曲尾越远慢得越多;它播放中每 0.5~1 秒重发准锚点(`followsRepublishedAnchors`),这道校正的偏置却不随新锚点作废,
    /// 整首纠不回来。见 02 章决策 449。
    ///
    /// MyGo 不开:开播锚点已由 `MyGoSessionAnchor` 按真实出声挪准,换歌时旧钟走过头、旧歌剩余时长被当成超前量扣掉,准锚点再扣
    /// 就白慢;系统那份对它的插件流没有时长,要等从 MyGo 界面读到时长才按换歌处理,这段延迟里旧钟走过头,本地曲有时长、当场处理不触发。
    /// 见 02 章决策 452。
    ///
    /// 汽水 不开:开播锚点已由 `SodaSessionAnchor` 挪回真起点。见 02 章决策 454。
    public nonisolated static func carriesGaplessLead(tier: PositionSourceTier, bundleID: String?) -> Bool {
        if PlayerSubtitles.carriesSubtitles(bundleID: bundleID) { return false }
        if bundleID == PlaybackPlayer.plexamp.bundleIdentifier { return true }
        if bundleID == PlaybackPlayer.kugou.bundleIdentifier { return false }
        if bundleID == PlaybackPlayer.amazonMusic.bundleIdentifier { return false }
        if bundleID == PlaybackPlayer.lxMusic.bundleIdentifier { return false }
        if bundleID == PlaybackPlayer.pearDesktop.bundleIdentifier { return false }
        if bundleID == PlaybackPlayer.anyListen.bundleIdentifier { return false }
        if bundleID == PlaybackPlayer.ytmRs.bundleIdentifier { return false }
        if bundleID == PlaybackPlayer.spotube.bundleIdentifier { return false }
        if bundleID == PlaybackPlayer.reamp.bundleIdentifier { return false }
        if bundleID == PlaybackPlayer.kuwo.bundleIdentifier { return false }
        if bundleID == PlaybackPlayer.mygoMusic.bundleIdentifier { return false }
        if bundleID == PlaybackPlayer.soda.bundleIdentifier { return false }
        return tier == .cleanExtrapolated || bundleID == PlaybackPlayer.spotify.bundleIdentifier
    }

    /// 播放器自己的钟是不是已经对回了出声位置 —— 偏置在位时,播放中的读数(已扣偏置)突然比外推
    /// **退回了约一个偏置量**。纯函数,selftest 直接覆盖。
    ///
    /// 暂停那一拍作废偏置(`biasSurvivesAnchor` 的 `playing`)只在**看到**暂停时成立;暂停与恢复落在
    /// 同一个轮询间隙里、一拍都没看到时,偏置还在,而 Spotify 的钟已经对齐,扣完偏置的读数恰好慢一个
    /// 偏置量 —— precise 档伺服一拍就吸附过去,整首偏慢。这个签名不依赖看没看到暂停:暂停对齐、
    /// 往回小拖(拖动同样让钟对齐)、播放中钟停一下等音频,三种成因下"采信原始读数、清偏置"都对。
    /// 漏掉的暂停时长 d 让退回量变成 偏置+d,所以只设"至少退回这么多",不设上限(>2s 走 seek 分支)。
    ///
    /// 只看 `anchorElapsedTime == nil`(读的是播放器自己的钟):media-control 那条路上锚点重发另有
    /// `biasSurvivesAnchor` 盯着,而那边 cleanExtrapolated 档的负偏置(探针量出的锚点落后)语义相反。
    public nonisolated static func playerClockResynced(error: Double, bias: Double, anchorElapsedTime: Double?) -> Bool {
        guard anchorElapsedTime == nil, bias > 0 else { return false }
        return error <= -(bias - playerClockResyncToleranceSecs) && error < -playerClockResyncMinDropSecs
    }

    /// `playerClockResynced` 命中时偏置留不留:Lyrimuse 自己跳转(`ownSeek` 档)之后 `ownSeekResyncWindowSecs` 内那一次退回是
    /// Spotify 的钟从目标退回出声位置,它之后仍领先出声这一档,留着;别的照旧清。纯函数,selftest 覆盖。见 02 章决策 364。
    public nonisolated static func resyncKeepsOwnSeekBias(startKind: SpotifyStartKind?, sinceSeek: TimeInterval?) -> Bool {
        guard startKind == .ownSeek, let sinceSeek else { return false }
        return sinceSeek >= 0 && sinceSeek <= ownSeekResyncWindowSecs
    }

    /// 见 resyncKeepsOwnSeekBias。实测退回在跳转后 0.4 秒左右,轮询慢时晚到 2 秒一拍。
    public nonisolated static let ownSeekResyncWindowSecs: TimeInterval = 3
    /// Spotify 同一首歌里读数换了钟(AppleScript `player position` ⇄ media-control)时怎么处置。
    public enum SpotifyClockAction: Equatable {
        /// 跟这一首采信的钟一致,照常。
        case accept
        /// 偶发退回 media-control 的一拍:不采信它的位置,照外推走。
        case hold
        /// 认定换钟:重锚到这一拍读数、偏置作废。
        case switchClock
    }
    /// 退回 media-control 持续多久才认定换钟(AppleScript 真的不可用了:权限被收回 / Spotify 卡住)。
    public nonisolated static let spotifyForeignClockHoldSecs = 4.0

    /// 纯函数,selftest 直接覆盖。
    ///
    /// 两个钟对同一首歌的读数可以差出一秒多(gapless 自然切歌后 `player position` 自己领先,
    /// media-control 的锚点另有自己的偏差),偏置也只对量它的那个钟成立。所以夹在 AppleScript 读数
    /// 中间的一拍 media-control 不能喂进伺服 —— precise 档一拍就会被它拽过去,下一拍再拽回来。
    /// 持续退回才换钟;回到 AppleScript 立即换回(它是首选的钟)。
    public nonisolated static func spotifyClockAction(
        acceptedPlayerClock: Bool?, readsPlayerClock: Bool, foreignSince: Date?, now: Date
    ) -> SpotifyClockAction {
        guard let accepted = acceptedPlayerClock, accepted != readsPlayerClock else { return .accept }
        if !readsPlayerClock, now.timeIntervalSince(foreignSince ?? now) < spotifyForeignClockHoldSecs {
            return .hold
        }
        return .switchClock
    }

    /// Spotify 自己的钟是不是进了歌尾那段(外推与读数都在最后几秒)。纯函数,selftest 直接覆盖。
    ///
    /// 歌尾最后一秒它会**停住或往回退**(数据见 02 章「订正:自然切歌之后偏快、暂停才对齐」),这时读数既不是真声也不是
    /// "钟已对齐",拿它喂伺服或 `playerClockResynced` 都会把
    /// 位置往回拽 —— 而下一首的自然切歌校正正要拿这一段的连续外推当真值,拽一下就把下一首的偏置估歪
    /// 同样的量。所以这一段照外推走。
    ///
    /// 要求**读数本身**也在歌尾:从歌尾往回拖,读数离开歌尾,照常走 seek 分支,不会被这里吞掉。
    public nonisolated static func inPlayerClockTail(
        predicted: Double, raw: Double, duration: Double, anchorElapsedTime: Double?
    ) -> Bool {
        guard anchorElapsedTime == nil, duration > 0 else { return false }
        return predicted >= duration - playerClockTailSecs && raw >= duration - playerClockTailSecs - 1
    }
    public nonisolated static let playerClockTailSecs = 3.0

    // ---- Spotify 自己的钟:按起播方式分档的领先量 ----
    //
    // `player position` 比恢复播放后的那套钟(暂停冻结值 + 恢复后走过的时间,见 resumeLead)领先一截,
    // **按起播方式分得很开、同一种方式里很稳**:手动点播 / 没预载的换歌 ~0,播放中拖动 ~0.22,
    // 预载好的无缝换歌 ~0.23、广告之后 ~0.25(暂停反推的样本,见 02 章决策 222)。
    // 暂停后恢复那一档不在这里 —— 那一拍当场量(resumeLead)。
    //
    // 别拿"上一首连续放完 = 新曲真值"去估新曲的领先量:交界处声音并不连续(实测新曲出声比
    // 旧曲名义结尾晚 0.5~0.8s,随曲目变),连续性一估就小、甚至估成负数被拒,整首偏快。
    //
    // 先验取实测值;每次暂停再用冻结值反推这一段真实的领先量(pauseResidualLead),按档慢慢修正
    // (np:spotifyStartLeadByKind,机器本地)。

    /// Spotify 这一段是怎么起播的 —— 决定用哪一档领先量,也决定暂停时的残差学进哪一档。
    public enum SpotifyStartKind: String, CaseIterable, Sendable {
        /// 手动点播 / 没预载的换歌(新曲的钟晚于旧曲名义结尾才开始走)。
        case fresh
        /// 播放中在 Spotify 里拖动。
        case seek
        /// 播放中 Lyrimuse 自己发的跳转(AppleScript `set player position`)。跟在 Spotify 里拖动不是一回事:Spotify 的钟
        /// 先按目标走、约 0.4 秒后退回出声位置(`player clock resync`),之后仍领先出声一截(暂停样本实测 0.17～0.26,6 次,02 章决策 364)。
        case ownSeek
        /// 预载好的无缝换歌(新曲的钟在旧曲名义结尾那一刻就开始走),含单曲循环回绕。
        case gapless
        /// 广告放完接着放的那首。广告报的时长不准(实测报 29.99、29.09 就结束),"钟接不接得上"那道判据
        /// 在这里判不准;领先量跟预载无缝换歌同一量级,不能学进 fresh(会把手动点播那档抬高 ~0.25s)。
        case afterAd
    }

    /// 同一首歌里读数跳回开头时,这是重新起播还是拖动。纯函数,selftest 直接覆盖。
    ///
    /// 两者在读数上一模一样(同曲、位置回到 ~0),领先量却差一截(重新起播同 fresh ~0,拖动 ~0.2)。
    /// 能分开它们的是 Spotify 的分布式通知:重新起播(点同一首 / `play track`)先后发 `Stopped` 与
    /// `Playing, Playback Position 0`,拖动一条都不发。数据见 02 章「Spotify 重新起播」。
    ///
    /// 两道窗口都按 Spotify 加载慢留余量:负载高时通知和读数会晚到 ~3s,这一拍读到的已经是 3.3s 左右。
    /// 别收回 3s:那样会把这种重新起播判成拖动,那一首到第一次暂停前一直慢 ~0.2s(见 02 章决策 101)。
    public nonisolated static let spotifyRestartNoticeWindowSecs: TimeInterval = 6
    public nonisolated static let spotifyRestartMaxRawSecs: Double = 6
    public nonisolated static func spotifyJumpKind(raw: Double, playingFromStartNoticeAt: Date?, now: Date) -> SpotifyStartKind {
        guard raw <= spotifyRestartMaxRawSecs, let noticeAt = playingFromStartNoticeAt else { return .seek }
        let age = now.timeIntervalSince(noticeAt)
        return age >= 0 && age <= spotifyRestartNoticeWindowSecs ? .fresh : .seek
    }

    public nonisolated static func spotifyStartLeadPrior(_ kind: SpotifyStartKind) -> Double {
        switch kind {
        case .fresh: return spotifyStartLeadFloorSecs
        case .seek: return 0.22
        case .ownSeek: return 0.2
        case .gapless: return 0.23
        case .afterAd: return 0.25
        }
    }

    /// 上一首还在播、这一首接着起来时的起播方式。纯函数,selftest 直接覆盖。
    /// - previousWasAd: 上一首是不是广告(`isCurrentTrackAdBreak` 在上一首时的值)
    public nonisolated static func spotifyNaturalStartKind(raw: Double, clockOverrun: Double, previousWasAd: Bool) -> SpotifyStartKind {
        if previousWasAd, abs(clockOverrun) <= naturalAdvanceWindowSecs { return .afterAd }
        return isPreloadedGaplessStart(raw: raw, clockOverrun: clockOverrun) ? .gapless : .fresh
    }

    /// 换歌那一拍是不是紧跟着一次回绕:自然切歌时 Spotify 先把进度归零(走单曲循环回绕那一支,按旧曲的钟判过起播方式)、
    /// 0.3~0.4 秒后才换歌名。换歌那一拍旧曲的位置已经被回绕归零,再拿它算越界量会得到 −219 这种数、判成 fresh,
    /// 领先量少补 0.2 秒、整首偏快,所以沿用回绕那一次的判断。真单曲循环歌名不变,不经过这里。纯函数,selftest 直接覆盖。
    /// 见 02 章决策 112。
    public nonisolated static func spotifyRenameFollowsWrap(wrapAt: Date, now: Date, raw: Double) -> Bool {
        let age = now.timeIntervalSince(wrapAt)
        return age >= 0 && age <= spotifyWrapRenameWindowSecs && raw < naturalAdvanceWindowSecs
    }
    /// 实测回绕到换歌名 0.33~0.37 秒,留到 2 秒:负载高时这两份快照会晚到。
    public nonisolated static let spotifyWrapRenameWindowSecs: TimeInterval = 2

    /// 换歌那一拍,是不是预载好的无缝换歌。纯函数,selftest 直接覆盖。
    /// - raw: 新曲第一笔读数(它自己的钟)
    /// - clockOverrun: 旧曲**钟**按连续外推越过其时长的量(= 声音外推越界量 + 旧曲偏置)
    /// 预载时新曲的钟在旧曲钟走到头前后接上,两者相近;没预载时新曲的钟要等加载完才走,晚出一截。
    public nonisolated static func isPreloadedGaplessStart(raw: Double, clockOverrun: Double) -> Bool {
        abs(clockOverrun) <= naturalAdvanceWindowSecs && abs(raw - clockOverrun) <= preloadedClockToleranceSecs
    }
    /// 实测:预载时两者差 −0.9~+0.65s,没预载时新曲的钟晚 1.9s,容差取两簇之间。别收回 0.5:差 0.6~0.9 的预载换歌
    /// 会落进 fresh,把手动点播那档(真实 ~0)学高 ~0.35s,点播的歌到第一次暂停前一直偏慢(见 02 章决策 100)。
    public nonisolated static let preloadedClockToleranceSecs = 1.2

    /// 暂停那一拍反推这一段真实的领先量。纯函数,selftest 直接覆盖。
    /// - bias: 这一段在用的偏置(暂停作废之前的值)
    /// - pauseDelta: 冻结值 − 暂停那一刻屏上位置
    /// 冻结值是 Spotify 收到暂停那一刻的读数;暂停事件要等声音放完淡出(~0.23s)才到,恢复后声音从停下的地方接着放、
    /// 屏上从冻结值接着走。所以偏置跟恢复后那套钟一致时,事件那一刻屏上位置 = 冻结值,真实领先 = 在用的偏置 − delta。
    /// 别给 delta 加一个「淡出量」再比:目标偏多少,暂停前就整首比恢复后慢多少,暂停一下才对齐(见 02 章决策 222)。
    /// 残差超过 1s 多半是别的事(暂停前拖过 / 事件没跟上),不学;略负(手动点播那档真值 ≈0)按下限学。
    public nonisolated static func pauseResidualLead(bias: Double, pauseDelta: Double) -> Double? {
        guard abs(pauseDelta) <= 1.0 else { return nil }
        let lead = bias - pauseDelta
        guard lead >= -leadNegativeSlackSecs, lead <= naturalAdvanceMaxBiasSecs else { return nil }
        return max(lead, spotifyStartLeadFloorSecs)
    }
    /// 起播领先量不低于这个值:偏置为 0 时不记起播档(setReportedBias),那一档就再也收不到暂停样本。
    public nonisolated static let spotifyStartLeadFloorSecs = 0.02
    /// 反推出的领先量比 0 还低这么多就不学(多半是暂停前拖过)。
    public nonisolated static let leadNegativeSlackSecs = 0.1

    /// Spotify 的暂停冻结值比声音停下的地方早这么多:它是收到暂停那一刻的读数,声音淡完才停,恢复后从停下的地方接着放。
    public nonisolated static let spotifyPauseTailSecs = 0.27

    /// 屏上位置要不要补上淡出那一截(`spotifyPauseTailSecs`)。不补时整套位置以冻结值为准、比送出的声音晚这么多:
    /// 蓝牙耳机自己的延迟差不多抵掉它,内建输出(延迟约 0.01 秒)抵不掉。只在内建输出、原速时补,别的输出和倍速照冻结值那套钟;
    /// 学习表(np:spotifyStartLeadByKind)各种输出共用,一律按冻结值那套钟存。纯函数,selftest 直接覆盖。见 02 章决策 381。
    public nonisolated static func spotifyPauseTail(transport: AudioOutputRoute.Transport?, rate: Double) -> Double {
        transport == .builtIn && abs(rate - 1) < 0.01 ? spotifyPauseTailSecs : 0
    }

    /// 桌面版 Spotify 在不在遥控别的设备(见 SpotifyRemotePlayback)。
    private var spotifyRemote = SpotifyRemotePlayback()

    private var spotifyPauseTailNow: Double {
        spotifyRemote.isRemote ? 0 : Self.spotifyPauseTail(transport: currentOutputRoute?.transport, rate: posLastPlayingRate)
    }

    /// 喂一拍 Spotify 读数给遥控判定,返回这一拍翻没翻转。
    private func noteSpotifyRemote(_ snapshot: MediaControlSnapshot, playing: Bool, isSpotifyNative: Bool,
                                   key: String, now: Date) -> Bool {
        guard isSpotifyNative else {
            spotifyRemote = SpotifyRemotePlayback()
            return false
        }
        let raw = Self.reportedSeconds(snapshot, rate: 1, now: now)
        guard spotifyRemote.update(key: key, raw: raw, playing: playing,
                                   output: playing ? env.spotifyOutputState() : .unavailable, now: now) else { return false }
        logger.notice("spotify remote playback: \(self.spotifyRemote.isRemote ? "began" : "ended", privacy: .public) (raw \(raw, format: .fixed(precision: 3)), bias \(self.posReportedBiasSecs, format: .fixed(precision: 3)))")
        return true
    }

    /// 这次暂停补上的淡出量,只对这一个冻结值有效:暂停中拖动之后声音就从新读数起放,不补。没看到播放翻暂停的(启动时已经停着)为 nil。
    private var posSpotifyPauseTail: (key: String, frozen: Double, tail: Double)?

    private func spotifyPauseTail(key: String, raw: Double) -> Double {
        guard let held = posSpotifyPauseTail, held.key == key, abs(held.frozen - raw) < 0.05 else { return 0 }
        return held.tail
    }

    /// 默认输出换了、该不该补淡出量跟着变:正在放的把偏置和屏上位置一起挪过去,停着的改冻结位置。只挪偏置的话,
    /// 下一拍读数落后一截,会被当成钟已对齐把偏置清掉(playerClockResynced)。
    private func refoldSpotifyPauseTail(from old: Double, to new: Double) {
        guard old != new, lastSnapshot?.bundleIdentifier == PlaybackPlayer.spotify.bundleIdentifier,
              lastSnapshot?.anchorElapsedTime == nil else { return }
        if let held = posSpotifyPauseTail {
            posSpotifyPauseTail?.tail = new
            pausedPositionMs = pausedPositionMs.map { $0 + Int(((new - held.tail) * 1000).rounded()) }
        }
        guard posWasPlaying, let current = anchor else { return }
        let bias = max(posReportedBiasSecs + old - new, posBiasStartKind == nil ? 0 : Self.spotifyStartLeadFloorSecs)
        let shift = bias - posReportedBiasSecs
        guard shift != 0 else { return }
        logger.notice("spotify pause tail \(old, format: .fixed(precision: 3)) -> \(new, format: .fixed(precision: 3)): bias \(self.posReportedBiasSecs, format: .fixed(precision: 3)) -> \(bias, format: .fixed(precision: 3))")
        setReportedBias(bias, anchorElapsed: nil, startKind: posBiasStartKind)
        trackPosSeconds = max(0, trackPosSeconds - shift)
        lastPublishedBias = nil
        // 在走的锚点挪它的起点时刻:从曲首起的锚点进度接近 0,挪进度会被 0 截住。
        let running = current.rate > 0
        anchor = ProgressAnchor(durationMs: current.durationMs,
                                progressMs: running ? current.progressMs : max(0, current.progressMs - Int((shift * 1000).rounded())),
                                rate: current.rate, progressTs: current.progressTs, baseAgeMs: current.baseAgeMs,
                                fetchedAt: running ? current.fetchedAt.addingTimeInterval(shift / current.rate) : current.fetchedAt,
                                isFrozen: current.isFrozen)
    }

    /// 学到的领先量怎么更新:EMA,这一档学过的样本不到 `startLeadFastSamples` 个时 α=0.5,之后 α=0.3。
    /// 先验只在一台机器上量过几次,离这台机器的真值可以差出 0.3~0.4s,而样本只在暂停时才有一个;全程 α=0.3
    /// 要暂停五六次才收敛,之前每首都偏(见 02 章决策 65)。收敛之后回到 0.3,别让一次异常样本把整档拽走。
    /// 纯函数,selftest 直接覆盖。
    public nonisolated static func learnedStartLead(current: Double, sample: Double, samplesSoFar: Int) -> Double {
        let alpha = samplesSoFar < startLeadFastSamples ? 0.5 : 0.3
        return current * (1 - alpha) + sample * alpha
    }
    public nonisolated static let startLeadFastSamples = 3

    /// 一份暂停样本怎么处理:离已学值不远就学;偏出 `leadOutlierSecs` 以上的先扣着,下一份同向、
    /// 跟它差不出 `leadOutlierAgreeSecs` 的偏离样本到了才两份一起学,中间来了正常样本就把它丢掉。
    /// 还没学够(`established` 为 false)时照学,不拦先验离真值远的那几次。纯函数,selftest 直接覆盖。见 02 章决策 220。
    public enum LeadSampleVerdict: Equatable { case learn, hold, learnHeldThenThis }
    public nonisolated static func leadSampleVerdict(deviation: Double, heldDeviation: Double?, established: Bool) -> LeadSampleVerdict {
        guard established, abs(deviation) > leadOutlierSecs else { return .learn }
        if let held = heldDeviation, abs(held) > leadOutlierSecs, (held > 0) == (deviation > 0),
           abs(held - deviation) <= leadOutlierAgreeSecs {
            return .learnHeldThenThis
        }
        return .hold
    }
    public nonisolated static let leadOutlierSecs = 0.35
    public nonisolated static let leadOutlierAgreeSecs = 0.25

    /// 暂停那一拍量到、还没学进去的样本。摘下 AirPods 时耳机先让 Spotify 暂停、几秒后系统才把默认输出换掉,
    /// 那一拍量的是换设备途中的残差:样本先挂着,下一次回到在播时、默认输出还是暂停时那台才学;期间输出一换就丢掉。
    private struct PendingPauseLearn {
        var routeUID: String?
        var probeResidual: Double?
        var startLead: (kind: SpotifyStartKind, sample: Double)?
    }
    private var pendingPauseLearn: PendingPauseLearn?
    /// 被扣着的偏离样本(见 leadSampleVerdict):起播领先量按档记,探针领先量按输出设备记,存的是样本本身的值。
    private var heldStartLeadOutlier: [SpotifyStartKind: Double] = [:]
    private var heldProbeLeadOutlier: [String: Double] = [:]

    private func queuePauseLearn(probeResidual: Double? = nil, startLead: (kind: SpotifyStartKind, sample: Double)? = nil) {
        guard !PlaybackSimulation.isActive else { return }
        var pending = pendingPauseLearn ?? PendingPauseLearn(routeUID: currentOutputRoute?.uid)
        if pending.routeUID != currentOutputRoute?.uid { pending = PendingPauseLearn(routeUID: currentOutputRoute?.uid) }
        if let probeResidual { pending.probeResidual = probeResidual }
        if let startLead { pending.startLead = startLead }
        pendingPauseLearn = pending
    }

    private func commitPendingPauseLearn() {
        guard let pending = pendingPauseLearn else { return }
        pendingPauseLearn = nil
        guard pending.routeUID == currentOutputRoute?.uid else {
            logger.notice("pause samples dropped: output route differs from the one at pause")
            return
        }
        if let residual = pending.probeResidual { learnProbeLead(residual: residual) }
        if let start = pending.startLead { learnSpotifyStartLead(kind: start.kind, sample: start.sample) }
    }

    private static let spotifyStartLeadDefaultsKey = "np:spotifyStartLeadByKind"
    private static let pauseJumpHistoryDefaultsKey = "np:pauseJumpHistory"

    /// 各播放器最近几次暂停的跳变量,给诊断报告读(见 PauseJumpHistory)。
    /// 存成 `[String: [Double]]` 的 plist 字典,别存成 Data:`AppSettingsMirror` 会把 np: 键整份写成 JSON,
    /// Data 写不进去,会抛 NSInvalidArgumentException 让 App 退出(见 02 章决策 223)。
    public var pauseJumpHistory: PauseJumpHistory {
        PauseJumpHistory(deltasByBundleID: env.defaults.dictionary(forKey: Self.pauseJumpHistoryDefaultsKey) as? [String: [Double]] ?? [:])
    }

    private func recordPauseJump(_ delta: Double, bundleID: String) {
        guard !PlaybackSimulation.isActive else { return }
        var history = pauseJumpHistory
        let turnedBiased = history.record(delta, bundleID: bundleID)
        env.defaults.set(history.deltasByBundleID, forKey: Self.pauseJumpHistoryDefaultsKey)
        if turnedBiased, let median = history.median(bundleID) {
            logger.notice("pause jump biased: \(bundleID, privacy: .public) median \(median, format: .fixed(precision: 3))s over last \(history.deltasByBundleID[bundleID]?.count ?? 0) pauses (> 0 = lyrics were behind before the pause)")
        }
    }
    /// 每一档学过几个样本(决定 `learnedStartLead` 的 α)。旧版本没有这张表,按 0 算。
    private static let spotifyStartLeadSamplesDefaultsKey = "np:spotifyStartLeadSamplesByKind"
    private static let spotifyStartLeadSchemaDefaultsKey = "np:spotifyStartLeadSchema"

    /// 起播领先量表的规则版本。某一档的**判定或学习规则**变了,就把版本 +1、在 `migratedStartLeadTable`
    /// 里作废那一档(按规则作废,不按数值大小猜哪个坏了)。没有版本号的旧表算 1。
    /// 2:广告之后那首从 fresh 拆出成 afterAd,旧 fresh 值里混着广告之后的样本,作废(见决策 47)。
    /// 3:认预载的容差放宽(preloadedClockToleranceSecs),旧 fresh 值里混着被判成 fresh 的预载换歌,作废(见 02 章决策 100)。
    /// 4:暂停样本以「事件那一刻屏上 = 冻结值」为准(pauseResidualLead),每个样本比版本 3 恰好小
    /// `startLeadSchema4ShiftSecs`;EMA 是线性的,旧值逐档减这么多就等于按新规则重学,样本数保留(见 02 章决策 222)。
    public nonisolated static let spotifyStartLeadSchema = 4
    public nonisolated static let startLeadSchema4ShiftSecs = 0.27

    /// 把按旧规则学的表迁到当前版本。纯函数,selftest 直接覆盖。
    public nonisolated static func migratedStartLeadTable(_ table: [String: Double], fromSchema: Int) -> [String: Double] {
        var migrated = table
        // 2、3 两版都只改了 fresh 的判定。
        if fromSchema < 3 { migrated.removeValue(forKey: SpotifyStartKind.fresh.rawValue) }
        if fromSchema < 4 {
            migrated = migrated.mapValues { max($0 - startLeadSchema4ShiftSecs, spotifyStartLeadFloorSecs) }
        }
        return migrated
    }

    /// 读表;表还是旧版本时先迁一次、连同版本号写回。
    private func loadStartLeadTable() -> [String: Double] {
        let defaults = env.defaults
        let table = (defaults.dictionary(forKey: Self.spotifyStartLeadDefaultsKey) as? [String: Double]) ?? [:]
        let schema = defaults.object(forKey: Self.spotifyStartLeadSchemaDefaultsKey) as? Int ?? 1
        guard schema < Self.spotifyStartLeadSchema else { return table }
        let migrated = Self.migratedStartLeadTable(table, fromSchema: schema)
        defaults.set(migrated, forKey: Self.spotifyStartLeadDefaultsKey)
        // 没有学习值的档,样本数一起清掉:不清的话从先验重新学时 α 已是慢档,要暂停五六次才收敛(见 learnedStartLead)。
        if let counts = defaults.dictionary(forKey: Self.spotifyStartLeadSamplesDefaultsKey) as? [String: Int] {
            defaults.set(counts.filter { migrated[$0.key] != nil }, forKey: Self.spotifyStartLeadSamplesDefaultsKey)
        }
        defaults.set(Self.spotifyStartLeadSchema, forKey: Self.spotifyStartLeadSchemaDefaultsKey)
        logger.notice("spotify start lead table migrated: schema \(schema) -> \(Self.spotifyStartLeadSchema) \(table.keys.sorted(), privacy: .public) -> \(migrated.keys.sorted(), privacy: .public)")
        return migrated
    }

    /// 这一档此刻要从读数里扣多少:表里的值,补淡出量时减掉那一截(见 spotifyPauseTail)。
    private func spotifyStartLead(_ kind: SpotifyStartKind) -> Double {
        if spotifyRemote.isRemote { return 0 }
        let lead = loadStartLeadTable()[kind.rawValue] ?? Self.spotifyStartLeadPrior(kind)
        let tail = spotifyPauseTailNow
        return tail == 0 ? lead : max(lead - tail, Self.spotifyStartLeadFloorSecs)
    }

    private func learnSpotifyStartLead(kind: SpotifyStartKind, sample: Double) {
        guard !PlaybackSimulation.isActive else { return }
        let current = loadStartLeadTable()[kind.rawValue] ?? Self.spotifyStartLeadPrior(kind)
        let samplesSoFar = (env.defaults.dictionary(forKey: Self.spotifyStartLeadSamplesDefaultsKey) as? [String: Int])?[kind.rawValue] ?? 0
        let held = heldStartLeadOutlier[kind]
        switch Self.leadSampleVerdict(deviation: sample - current, heldDeviation: held.map { $0 - current },
                                      established: samplesSoFar >= Self.startLeadFastSamples) {
        case .hold:
            heldStartLeadOutlier[kind] = sample
            logger.notice("spotify start lead outlier held: kind=\(kind.rawValue, privacy: .public) sample=\(sample, format: .fixed(precision: 3)) current \(current, format: .fixed(precision: 3))")
        case .learn:
            heldStartLeadOutlier[kind] = nil
            applySpotifyStartLeadSample(kind: kind, sample: sample)
        case .learnHeldThenThis:
            heldStartLeadOutlier[kind] = nil
            if let held { applySpotifyStartLeadSample(kind: kind, sample: held) }
            applySpotifyStartLeadSample(kind: kind, sample: sample)
        }
    }

    private func applySpotifyStartLeadSample(kind: SpotifyStartKind, sample: Double) {
        var table = loadStartLeadTable()
        let current = table[kind.rawValue] ?? Self.spotifyStartLeadPrior(kind)
        var counts = (env.defaults.dictionary(forKey: Self.spotifyStartLeadSamplesDefaultsKey) as? [String: Int]) ?? [:]
        let samplesSoFar = counts[kind.rawValue] ?? 0
        let updated = Self.learnedStartLead(current: current, sample: sample, samplesSoFar: samplesSoFar)
        table[kind.rawValue] = updated
        counts[kind.rawValue] = samplesSoFar + 1
        env.defaults.set(table, forKey: Self.spotifyStartLeadDefaultsKey)
        env.defaults.set(counts, forKey: Self.spotifyStartLeadSamplesDefaultsKey)
        logger.notice("spotify start lead learned: kind=\(kind.rawValue, privacy: .public) sample=\(sample, format: .fixed(precision: 3)) \(current, format: .fixed(precision: 3)) → \(updated, format: .fixed(precision: 3)) samples=\(samplesSoFar + 1)")
    }

    /// Spotify 自己的钟是不是开播起步晚了:还在曲首几秒、读数(已扣偏置)比外推慢出一截。纯函数,selftest 直接覆盖。
    /// 跟 `playerClockResynced` 的签名重叠(都是"读数落后"),靠"还在曲首"区分 —— 曲首没有可对齐的领先。
    public nonisolated static func playerClockStartedLate(raw: Double, reported: Double, predicted: Double) -> Bool {
        raw < playerClockStartWindowSecs && reported < predicted - playerClockResyncMinDropSecs
    }
    public nonisolated static let playerClockStartWindowSecs = 3.0

    /// 恢复播放那一拍,Spotify 自己的钟领先真声多少。纯函数,selftest 直接覆盖。
    ///
    /// 那个钟是解码器的钟,**每次重新起播都先跑一截**:恢复后第一笔读数比「暂停值 + 恢复后走过的时间」
    /// 领先 0~1.5s(实测见 02 章「订正:自然切歌之后偏快、暂停才对齐」),下一拍伺服就吸附过去、整首偏快,直到下一次暂停它才对回来。
    /// 播种值(resumeSeedSeconds:暂停值 + 状态信号至今)是起播领先量也对齐的那套钟(见 pauseResidualLead),
    /// 差值即领先量。守卫与自然切歌同一套。
    public nonisolated static func resumeLead(raw: Double, seed: Double) -> Double? {
        let lead = raw - seed
        guard lead > naturalAdvanceMinBiasSecs, lead <= naturalAdvanceMaxBiasSecs else { return nil }
        return lead
    }

    /// App 重启后第一拍,能不能接着用上一个进程给这首歌量的偏置。纯函数,selftest 直接覆盖。
    ///
    /// 不接的话,重启那一首余下部分偏快一个偏置量;更糟的是下一首的自然切歌校正拿这段偏快的位置当
    /// 真值,估出来的偏置接近 0 被守卫拒掉,偏快顺着 gapless 连播链传下去。
    ///
    /// 记录是偏置量出来那一拍写的,带着那一刻的位置(`positionSecs`,旧记录没有按 0 算 —— 自然切歌那拍
    /// 位置≈0),所以"从那以后一直连续在放"的签名是:扣掉偏置的读数 ≈ 那一刻的位置 + 记录至今的秒数。
    /// 对不上(中途暂停过 —— 钟已对齐;拖过;重播过)就不接。只接播放器自己的钟那一档
    /// (`anchorElapsed == nil`),media-control 那条路另有锚点判据。
    public nonisolated static func restorablePlayerClockBias(
        record: PositionBiasRecord, bundleID: String?, artist: String, title: String,
        raw: Double, now: Date
    ) -> Double? {
        guard record.anchorElapsed == nil, record.biasSecs > 0,
              record.bundleID == bundleID, record.artist == artist, record.title == title
        else { return nil }
        let age = now.timeIntervalSince1970 - Double(record.writtenAtMs) / 1000
        let expected = (record.positionSecs ?? 0) + age
        guard age >= 0, abs((raw - record.biasSecs) - expected) <= restoreContinuityToleranceSecs else { return nil }
        return record.biasSecs
    }
    /// 记录时位置不是恰好 0(自然切歌播种在 −0.9~+0.7 之间),再留轮询间隔的余量。
    public nonisolated static let restoreContinuityToleranceSecs = 2.0

    /// 退回量跟偏置之间允许差多少(AppleScript 读数稳态噪声 ±0.06s,再留一倍余量)。
    public nonisolated static let playerClockResyncToleranceSecs = 0.15
    /// 至少退回这么多才算 —— 偏置很小(下限 0.05)时别让读数噪声把它误清。
    public nonisolated static let playerClockResyncMinDropSecs = 0.2

    /// 当前曲目读数相对真声的偏差(秒)——resolvePositionSeconds 对每笔原始读数先扣掉它。
    /// 只在 `carriesGaplessLead` 为真的源上非零(cleanExtrapolated 档 + Spotify;Apple Music 恒为 0)。
    /// 正=读数超前真声(gapless 自然切歌,量法见上);
    /// **负=锚点落后真声**(允许:播放器给歌曲发 now-playing 常晚 ~2s 而 elapsedTime
    /// 仍是 0,`SpotifyPositionProbe` 量到的差折进来,见 resolvePositionSeconds 的地面真值分支)。
    private var posReportedBiasSecs: Double = 0
    /// 这份偏置是对着哪个锚点量的(那一刻快照的原始 anchorElapsedTime)。偏置只对这个锚点成立,
    /// 锚点一换就作废,见 biasSurvivesAnchor。偏置为 0 时恒为 nil。
    private var posBiasAnchorElapsed: Double?
    /// 当前偏置是对着这份锚点补的起点差(洛雪:晚到的开播锚点、设备冷启动)。洛雪在放时不重发锚点,偏置一直有效,
    /// 锚点换了(暂停、拖动)才作废,见 biasSurvivesAnchor;不像别的不带领先量的源那样每拍清零。
    private var posBiasHeldToAnchor = false

    private func setReportedBias(_ bias: Double, anchorElapsed: Double?, fromProbe: Bool = false,
                                 fromBrowserProbe: Bool = false, startKind: SpotifyStartKind? = nil, heldToAnchor: Bool = false) {
        posReportedBiasSecs = bias
        posBiasHeldToAnchor = bias != 0 && heldToAnchor
        posBiasAnchorElapsed = bias == 0 ? nil : anchorElapsed
        posBiasFromProbe = bias != 0 && fromProbe
        posBiasFromBrowserProbe = bias != 0 && fromBrowserProbe
        posBiasStartKind = bias == 0 ? nil : startKind
    }
    /// 当前偏置是网页探针的精确读数量出来的(页面 `currentTime` 对流读数)。它跟 Spotify 探针那份一样只属于
    /// 量它时的锚点,走同一道 biasSurvivesAnchor 作废;但不参与 Spotify 的领先量学习。
    private var posBiasFromBrowserProbe = false
    /// 当前偏置是按哪一档起播领先量给的(nil = 别的来源:恢复当场量的、重启接回的、media-control 那条路的)。
    /// 只有它非 nil 时,暂停那一拍的残差才学进对应那一档。
    private var posBiasStartKind: SpotifyStartKind?
    /// 当前偏置是不是 Spotify 探针量出来的(而不是自然切歌估的)——只有它参与 probeLeadSecs 的学习。
    private var posBiasFromProbe = false

    // ---- Spotify 探针钟的领先量(按输出设备分别记) ----
    //
    // AppleScript `player position` 不是用户耳朵里的位置:它比 Spotify 暂停 / 恢复时发布给 MediaRemote 的冻结值恒定领先一段,
    // 量级跟音频输出路径走(内建输出时 0.06~0.14s,蓝牙 AirPods 0.51~0.65s;26s 连续采样里 AppleScript 钟与 MediaRemote 外推的
    // 差是常数,不是开播瞬态)。用户对"准"的判据就是暂停再播之后的位置(= 冻结 / 恢复锚点那套钟),所以探针值要先扣掉这段
    // 领先量,否则整首歌偏快一个蓝牙延迟。
    //
    // 领先量没法直接读,但每次 Spotify 界面里按暂停都送来一份真值:偏置随暂停锚点作废那一拍,「我们停在的位置 − Spotify 冻结值」
    // = 探针领先量(+ 外推漂移 ±0.06)。只在偏置是探针量的时候学(自然切歌估的偏置有自己的误差来源),|残差|>1.5s 不学(暂停中
    // 拖了进度条之类)。
    //
    // 按默认输出设备分别记:领先量是输出链路的属性,一台机器上蓝牙 0.55 / 内建 0.1 交替出现,单个 EMA 在每次切换后都要靠两三次
    // 暂停慢慢收敛、中间那段反着偏。所以按 `AudioOutputRoute.Current.uid` 存一张表(np:spotifyProbeLeadByDevice,机器本地,不随
    // 配置搬家),取值时看此刻的默认输出:学过就用学过的,没学过按传输类型给先验(probeLeadPrior:蓝牙 0.5、内建 0.1,其余 0),
    // 第一份残差直接采信、之后 EMA α=0.5。默认输出一换(AudioOutputRoute.startObserving)立刻换值,并且正在放 Spotify 且偏置是
    // 探针量的就再问一次探针(requestConfirmation),让位置在 ~1s 内按新领先量重折,不等用户暂停。
    private static let probeLeadByDeviceDefaultsKey = "np:spotifyProbeLeadByDevice"
    private static let anchorLagDefaultsKey = "np:anchorLagByPlayer"
    /// 旧的单值键;启动时若表为空就把它归到当前设备名下,然后删掉。
    private static let legacyProbeLeadDefaultsKey = "np:spotifyProbeLeadSecs"
    private nonisolated static let probeLeadLearnAlpha = 0.5
    private nonisolated static let probeLeadMaxResidualSecs = 1.5

    /// 没学过的设备按传输类型给的先验。纯函数,selftest 直接覆盖。数字来自真机:蓝牙 AirPods
    /// 0.51~0.65,内建 0.06~0.14;AirPlay / USB / 显示器音频没量过,给 0(= 不假设)。
    public nonisolated static func probeLeadPrior(for transport: AudioOutputRoute.Transport) -> Double {
        switch transport {
        case .bluetooth: return 0.5
        case .builtIn: return 0.1
        case .airPlay, .display, .usb, .other: return 0
        }
    }

    /// 纯函数,selftest 直接覆盖:一次暂停量到的残差怎么更新这台设备的领先量。
    ///
    /// 残差是扣过当前领先量之后还剩的偏差(我们停在的位置已经减过 `current`),所以真值 = current + residual,不是 residual 本身:
    /// 把残差当真值直接采信会越学越离谱(先验 0.5 下量到残差 0.07,真值是 0.57,却会被写成 0.07)。没学过的设备第一份直接采信
    /// current + residual(先验只是起点),学过的按 α=0.5 往真值靠;残差离谱返回原值。
    public nonisolated static func learnedProbeLead(current: Double, residual: Double, hasPrior: Bool) -> Double {
        guard abs(residual) <= probeLeadMaxResidualSecs else { return current }
        guard hasPrior else { return current + residual }
        return current + residual * probeLeadLearnAlpha
    }

    // ---- 锚点滞后(开播锚点比真声晚打多少) ----
    //
    // 走 media-control 外推的播放器里有一类:**播放期间根本不刷新锚点**(elapsedTime 恒为开播
    // 那一刻的值、timestamp 纹丝不动),位置全靠墙钟外推 —— 那么开播锚点晚打多少,整首歌就恒定
    // 滞后多少,而且曲内没有任何可观测量能揭示它。Electron / Chromium 的 MediaSession
    // 晚于真声更新,这一类居多;Spotify 同病但走 `SpotifyPositionProbe` 那条地面真值路。
    //
    // 自然切歌那套(`naturalAdvanceCorrection`)救不了这一类:旧曲外推和"换歌被观察到"同样
    // 晚这一段,overrun 里两边抵消成 ~0,估不出偏置(估出来恒为 0)。
    //
    // 唯一的真值来源是播放器**自己重发一次带真实位置的锚点** —— 有的在每首歌快放完时发一次,
    // 暂停时也有一次。那一刻量出的残差就是这个播放器的滞后量,
    // 学下来持久化,**下一首开播直接预置**,所以只有第一首吃这个滞后。
    /// 一次残差离谱到这个程度就不是锚点滞后(seek / 换歌错位),原样退回。
    public nonisolated static let anchorLagMaxResidualSecs: Double = 1.5
    /// 学过之后按这个系数往新样本靠(与 probeLead 同量级:单次样本不该整份顶掉历史)。
    public nonisolated static let anchorLagLearnAlpha: Double = 0.4
    /// 一份样本推出来的滞后量(current + residual)低于这个值就不是滞后的测量:锚点不会比真声超前这么多,
    /// 这种样本是开播后一两秒内补发的近 0 锚点之类,学进去会把滞后整份拽回 0。见 02 章决策 218。
    public nonisolated static let anchorLagMinImpliedSecs: Double = -0.3
    /// 学到的滞后量上限。比这还大的"滞后"更可能是别的毛病,补过去只会把歌词推成偏快。
    public nonisolated static let anchorLagMaxSecs: Double = 1.5
    /// 小于这个量不值得补:补偿本身有学习噪声,而这个量级肉眼无感。
    public nonisolated static let anchorLagMinApplySecs: Double = 0.08
    /// 换歌那一笔原始读数大过这个值,就不是"从这首歌的开播锚点跟下来"(App 中途接手别人
    /// 已经在放的歌 / 手动从中间点播),这一首整首不采样。见 posAnchorLagSampleValid。
    public nonisolated static let anchorLagFreshStartMaxSecs: Double = 1.0

    /// 纯函数,selftest 直接覆盖:播放器重发锚点时量到的一次残差怎么更新它的滞后量。
    ///
    /// 残差是**扣过当前滞后量之后**还剩的偏差(外推位置已经补过 `current`),所以真值 =
    /// current + residual —— 跟 `learnedProbeLead` 同一个陷阱,把残差当真值会越学越离谱。
    /// 没学过的第一份直接采信,学过的按 α 往真值靠;结果夹进 [0, anchorLagMaxSecs]:
    /// 负的"滞后"(锚点反而超前)不在这条路的职责里,交给自然切歌偏置。
    /// 学过但值是 0 的(被夹到 0 的条目)按没学过算,下一份真样本直接采信,别按 α 从 0 慢慢爬;
    /// 推出来的滞后低于 `anchorLagMinImpliedSecs` 的样本原样退回。见 02 章决策 218。
    public nonisolated static func learnedAnchorLag(current: Double, residual: Double, hasPrior: Bool,
                                                    alpha: Double = anchorLagLearnAlpha) -> Double {
        guard abs(residual) <= anchorLagMaxResidualSecs, current + residual >= anchorLagMinImpliedSecs else { return current }
        let next = hasPrior && current > 0 ? current + residual * alpha : current + residual
        return min(max(next, 0), anchorLagMaxSecs)
    }

    /// 开播按学到的锚点滞后补的那一截要不要跟着开播锚点保持(`heldToAnchor`,锚点一换就作废)。不估自然切歌超前量的源,
    /// 偏置不保持的话下一拍就被清零,伺服再把补上的那截分几步拉回原始锚点;曲中重发锚点时量到的就成了整份滞后,
    /// 被当残差往上加,学到的值只升不降;暂停、跳转时补上的那截也带进停住的位置,屏上整段超前。只列实测过的播放器。
    /// 纯函数,selftest 覆盖。见 02 章决策 235(Pear Desktop)、02 章决策 323(any-listen)。
    public nonisolated static func holdsAnchorLagSeed(bundleID: String?) -> Bool {
        bundleID == PlaybackPlayer.pearDesktop.bundleIdentifier || bundleID == PlaybackPlayer.anyListen.bundleIdentifier
    }

    /// 这份锚点该不该补学到的滞后:`holdsAnchorLagSeed` 那几家只有开播写的 0 秒锚点晚,暂停恢复、拖动写的(位置不在开头)是准的。
    /// 换歌都从 0 秒起;位置不在开头的是 Lyrimuse 中途启动时头一次看到的那份。别的播放器照旧都补。
    /// 纯函数,selftest 覆盖。见 02 章决策 464。
    public nonisolated static func anchorLagSeedFitsAnchor(anchorElapsed: Double?, bundleID: String?) -> Bool {
        guard holdsAnchorLagSeed(bundleID: bundleID), let anchorElapsed else { return true }
        return anchorElapsed <= startAnchorMaxElapsedSecs
    }

    /// 锚点位置不超过这么多才算开播写的那份。
    public nonisolated static let startAnchorMaxElapsedSecs: Double = 0.1

    /// 还没学到滞后时先按这个补:开播锚点晚多少实测过、每次都差不多的播放器。学到第一份之后只用学到的。
    /// 纯函数,selftest 覆盖。见 02 章决策 464。
    public nonisolated static func anchorLagPrior(bundleID: String?) -> Double {
        bundleID == PlaybackPlayer.anyListen.bundleIdentifier ? 0.46 : 0
    }

    /// 学到的锚点滞后是墙钟上的一段的播放器:它放起来之后才写开播那份 0 秒锚点,晚的是墙钟时间,倍速放时文件位置晚的是
    /// 滞后乘倍速。补的时候乘上当时的倍速,学的时候按当时的倍速除回去(anchorLagSeedSecs / anchorLagResidualSecs)。
    /// 只列实测过的播放器。纯函数,selftest 覆盖。见 02 章决策 326。
    public nonisolated static func anchorLagScalesWithRate(bundleID: String?) -> Bool {
        bundleID == PlaybackPlayer.anyListen.bundleIdentifier
    }

    /// 学到的滞后 lag 这一拍按多少文件位置补。纯函数,selftest 覆盖。
    public nonisolated static func anchorLagSeedSecs(lag: Double, rate: Double, bundleID: String?) -> Double {
        anchorLagScalesWithRate(bundleID: bundleID) && rate > 0 ? lag * rate : lag
    }

    /// 量到的残差(文件位置)换成学进表里的那种单位;rate 是量它之前一直在走的倍速。纯函数,selftest 覆盖。
    public nonisolated static func anchorLagResidualSecs(residual: Double, rate: Double, bundleID: String?) -> Double {
        anchorLagScalesWithRate(bundleID: bundleID) && rate > 0 ? residual / rate : residual
    }

    /// 单曲循环回到开头时按开播补学到的锚点滞后:同一首放到曲尾、先撤会话再从 0 报起,写的这份 0 秒锚点跟换歌开播那份一样晚,
    /// 换歌分支走不到(key 没变),不补的话整圈恒定慢一个滞后。只列实测过的播放器。纯函数,selftest 覆盖。见 02 章决策 326。
    public nonisolated static func seedsAnchorLagOnLoopRestart(bundleID: String?) -> Bool {
        bundleID == PlaybackPlayer.anyListen.bundleIdentifier
    }

    /// 回到开头这一跳跟它的播放顺序对得上:any-listen 只在单曲循环时同一首回到开头(曲尾几秒里拖到 0 秒的锚点同样准、同样满足
    /// `isLoopRestartAnchor`,补了滞后整首超前);读不到播放顺序时照旧算。别的播放器不看。纯函数,selftest 覆盖。
    public nonisolated static func loopRestartMatchesPlayMode(bundleID: String?, mode: MusicPlaybackController.MusicPlaybackMode?) -> Bool {
        guard bundleID == PlaybackPlayer.anyListen.bundleIdentifier else { return true }
        return mode == nil || mode == .repeatOne
    }

    /// 恢复播放之后多久以内回到开头,补的滞后按这一次的越界量估(`loopRestartFollowsResume`)。
    public nonisolated static let loopRestartAfterResumeWindowSecs: Double = 3
    /// 按越界量估的滞后最多补多少(文件时间)。
    public nonisolated static let loopRestartOverrunSeedMaxSecs: Double = 1.5

    /// 这次回到开头离上一次恢复播放不到 `loopRestartAfterResumeWindowSecs`:any-listen 恢复后很快放到曲尾、没撤会话就回开头时,那份
    /// 0 秒锚点有时准、有时跟自然回绕一样晚(恢复时还偶尔先报曲尾),学到的滞后对不上;撤过会话的跟自然回绕一样晚
    /// (`loopRestartFollowsSessionDrop`)。纯函数,selftest 覆盖。见 02 章决策 332。
    public nonisolated static func loopRestartFollowsResume(resumedAt: Date?, now: Date) -> Bool {
        guard let resumedAt else { return false }
        let age = now.timeIntervalSince(resumedAt)
        return age >= 0 && age <= loopRestartAfterResumeWindowSecs
    }

    /// 回到开头之前撤会话保持结束后多久以内算「这次回绕撤过会话」(`loopRestartFollowsSessionDrop`)。放到曲尾那次回绕是同一拍结束保持、
    /// 同一拍交出 0 秒锚点。见 02 章决策 332。
    public nonisolated static let loopRestartGapHoldWindowSecs: Double = 2

    /// 回到开头这一拍之前,这个播放器刚撤过会话、保持刚结束(`loopRestartGapHoldWindowSecs` 以内)。纯函数,selftest 覆盖。见 02 章决策 332。
    public nonisolated static func loopRestartFollowsSessionDrop(bundleID: String?, gapHoldEnd: (bundleID: String, at: Date)?,
                                                                 now: Date) -> Bool {
        guard let bundleID, let gapHoldEnd, gapHoldEnd.bundleID == bundleID else { return false }
        let age = now.timeIntervalSince(gapHoldEnd.at)
        return age >= 0 && age <= loopRestartGapHoldWindowSecs
    }

    /// 回到开头这一拍按越界量估的锚点滞后(文件时间):恢复时重锚过的外推越过曲长多少,减去新锚点以来已经走的那截,
    /// 就是声音回到开头比这份锚点早多少。夹在 0 到 `loopRestartOverrunSeedMaxSecs`。纯函数,selftest 覆盖。
    public nonisolated static func loopRestartOverrunLag(predicted: Double, reported: Double, duration: Double) -> Double {
        min(max(predicted - duration - reported, 0), loopRestartOverrunSeedMaxSecs)
    }

    /// 回到开头那份锚点离 0 秒最多多少:1 倍速时报 0.000,1.5 倍速时报 0.007~0.013。
    public nonisolated static let loopRestartAnchorMaxSecs: Double = 0.1

    /// 同一首这一拍是不是回到开头重放:锚点在 0 秒上(`loopRestartAnchorMaxSecs` 以内;别的拖动报的是拖到的位置),上一拍外推已到曲尾附近
    /// (`naturalAdvanceWindowSecs` 以内,回绕前撤会话那 0.5 秒照外推走过了曲长),读数比外推往回跳了半首以上。
    /// 别只看前两条:开播那份 0 秒锚点它一整首都不重发,放到曲尾那几秒前两条每拍都成立。纯函数,selftest 覆盖。
    /// `maxAnchorElapsed`:锚点离 0 秒最多多少才算回到开头(整秒下取整报 1 的播放器放宽,见 `loopRestartAnchorMaxElapsed`)。
    public nonisolated static func isLoopRestartAnchor(anchorElapsed: Double?, reported: Double, predicted: Double,
                                                       duration: Double,
                                                       maxAnchorElapsed: Double = loopRestartAnchorMaxSecs) -> Bool {
        guard let anchorElapsed, duration > 0 else { return false }
        return abs(anchorElapsed) <= maxAnchorElapsed && abs(predicted - duration) <= naturalAdvanceWindowSecs
            && predicted - reported >= duration / 2
    }

    /// 单曲循环回到开头时按在放信号起算的播放器:回绕时先报暂停(网易云带着曲尾那份位置)或撤一下在放(QQ),再报在放,
    /// 回到开头那份锚点比在放信号晚到,真起点在报在放那一刻(同 `lateStartAnchorLead`);换歌分支走不到(key 没变)。
    /// QQ 那份锚点有时是整秒下取整的 1,别按拖动补半秒。只列实测过的播放器。纯函数,selftest 覆盖。见 02 章决策 329。
    public nonisolated static func startsLoopRestartAtPlayingSignal(bundleID: String?) -> Bool {
        bundleID == PlaybackPlayer.netease.bundleIdentifier || bundleID == PlaybackPlayer.qqMusic.bundleIdentifier
    }

    /// 回到开头那份锚点最大报多少:网易云报 0;QQ 报 0 或整秒下取整的 1(开播后约 1.1 秒才到)。纯函数,selftest 覆盖。
    public nonisolated static func loopRestartAnchorMaxElapsed(bundleID: String?) -> Double {
        bundleID == PlaybackPlayer.qqMusic.bundleIdentifier ? 1 + loopRestartAnchorMaxSecs : loopRestartAnchorMaxSecs
    }

    /// 在放信号离回到开头那一拍最多多久还算这一次回绕的:QQ 按住曲尾等换歌名(`trackEndZeroHoldSecs`)之后才认重播。
    public nonisolated static let loopRestartSignalMaxAgeSecs: TimeInterval = resumeSignalMaxAgeSecs + trackEndZeroHoldSecs

    /// 回到开头那一拍按在放信号补多少:从在放信号算起的位置比读数多出 `lateStartAnchorGapRange` 之内时补上这一截,否则 0
    /// (锚点跟在放信号一起到的、整秒下取整的 1 那种差不到下沿的)。`playingSince` 是这一段在放开始到这一拍过了多久,
    /// 为 nil 或超过 `loopRestartSignalMaxAgeSecs` 时不是回绕(曲尾拖回开头),返回 nil、照拖动处理。纯函数,selftest 覆盖。
    public nonisolated static func loopRestartStartLead(rawReported: Double, playingSince: TimeInterval?) -> Double? {
        guard let playingSince, playingSince >= 0, playingSince <= loopRestartSignalMaxAgeSecs else { return nil }
        let gap = playingSince - rawReported
        return lateStartAnchorGapRange.contains(gap) ? gap : 0
    }

    /// 暂停那一拍学锚点滞后时,屏上位置按暂停帧自己的时间戳退回到暂停那一刻再比:暂停帧晚到时
    /// 屏上位置是在到达那一刻冻住的,直接比会把晚到的那截当成滞后学进去。只列实测过的播放器。纯函数,selftest 覆盖。
    /// 见 02 章决策 328。
    public nonisolated static func learnsLagAtPauseFrameTime(bundleID: String?) -> Bool {
        bundleID == PlaybackPlayer.anyListen.bundleIdentifier
    }

    /// 暂停帧比屏上位置冻住的那一刻早过这么多秒就不学这一次(中间睡过一觉,两边的钟对不上)。
    public nonisolated static let pauseFrameMaxLateSecs: Double = 2

    /// 屏上位置 `shown`(在 `shownAt` 那一刻的,秒)退回到暂停帧的时刻 `pauseFrameAt`;不知道暂停帧的时刻、或它不比 `shownAt` 早时
    /// 原样返回,早过 `pauseFrameMaxLateSecs` 为 nil(这一次不学)。`rate` 是暂停前在放的倍速。纯函数,selftest 覆盖。
    public nonisolated static func pauseLearnShownSecs(shown: Double, shownAt: Date, pauseFrameAt: Date?, rate: Double) -> Double? {
        guard let pauseFrameAt else { return shown }
        let late = shownAt.timeIntervalSince(pauseFrameAt)
        guard late > 0 else { return shown }
        guard late <= pauseFrameMaxLateSecs else { return nil }
        return shown - late * (rate > 0 ? rate : 1)
    }

    /// 这一拍快照报的位置,按读到的时刻补到处理那一刻(见 MediaControlSnapshot.capturedAt)。读到之后超过
    /// `staleCaptureSecs` 才处理的当读数本身不可信,不补(Spotify 自己的钟那份在播时整拍不用,见 isStaleCapture)。
    nonisolated static func reportedSeconds(_ snapshot: MediaControlSnapshot, rate: Double, now: Date) -> Double {
        let captureLag = snapshot.capturedAt.map { now.timeIntervalSince($0) } ?? 0
        let lagFix = captureLag > 0 && captureLag <= staleCaptureSecs ? captureLag * rate : 0
        return (snapshot.elapsedTime ?? 0) + lagFix
    }
    nonisolated static let staleCaptureSecs = 2.0

    /// 读到之后隔了 `staleCaptureSecs` 以上才轮到处理(App 刚启动、主线程还在忙)。纯函数,selftest 直接覆盖。
    public nonisolated static func isStaleCapture(_ snapshot: MediaControlSnapshot, now: Date) -> Bool {
        guard let capturedAt = snapshot.capturedAt else { return false }
        return now.timeIntervalSince(capturedAt) > staleCaptureSecs
    }

    /// 按设备 UID 学到的领先量表。lazy:第一次用到时从 UserDefaults 读,顺带把旧的单值键迁给 `currentOutputRoute`
    /// (读到这张表的路径都先确认了它不为 nil)。别在这里现查 `env.outputRoute()`:它在主线程同步问 CoreAudio,见 15 章决策 135。
    private lazy var probeLeadByDevice: [String: Double] = {
        var table: [String: Double] = [:]
        if let json = env.defaults.string(forKey: Self.probeLeadByDeviceDefaultsKey),
           let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String: Double].self, from: data) {
            table = decoded
        }
        if env.defaults.object(forKey: Self.legacyProbeLeadDefaultsKey) != nil {
            let legacy = env.defaults.double(forKey: Self.legacyProbeLeadDefaultsKey)
            if table.isEmpty, let route = currentOutputRoute {
                table[route.uid] = legacy
                logger.notice("probe lead: migrated legacy value \(legacy, format: .fixed(precision: 3)) to device \(route.name, privacy: .private)")
            }
            env.defaults.removeObject(forKey: Self.legacyProbeLeadDefaultsKey)
            persistProbeLeadTable(table)
        }
        return table
    }()

    private func persistProbeLeadTable(_ table: [String: Double]) {
        if let data = try? JSONEncoder().encode(table), let json = String(data: data, encoding: .utf8) {
            env.defaults.set(json, forKey: Self.probeLeadByDeviceDefaultsKey)
        }
    }

    /// 按 bundle id 学到的锚点滞后量。lazy:第一次用到时从 UserDefaults 读。
    private lazy var anchorLagByPlayer: [String: Double] = {
        guard let json = env.defaults.string(forKey: Self.anchorLagDefaultsKey),
              let data = json.data(using: .utf8),
              let table = try? JSONDecoder().decode([String: Double].self, from: data)
        else { return [:] }
        return table
    }()

    private func persistAnchorLagTable(_ table: [String: Double]) {
        if let data = try? JSONEncoder().encode(table), let json = String(data: data, encoding: .utf8) {
            env.defaults.set(json, forKey: Self.anchorLagDefaultsKey)
        }
    }

    /// 上一拍快照的原始锚点 elapsedTime。只用来认出"播放器这一拍重发了锚点"——重发那一拍
    /// 才有真值可量,之后每拍锚点都保持新值,不能重复学。
    private var posPrevAnchorElapsed: Double?

    /// 这一首的锚点滞后样本还作不作数。
    ///
    /// 滞后量的定义是"开播锚点比真声晚多少",所以只有从开播锚点一路墙钟外推下来、中途没被重锚过的那种曲子量出来才是它。
    /// App 在别人已经放到一半时启动(位置走"首次观察"直接采信读数那条路),歌尾量到的残差可能超过 1 秒,把它当滞后学进去,
    /// 下一首直接偏快一秒。凡是重锚过(seek / 恢复播放 / 探针介入 / 单曲循环回绕)的曲子一律不采样,宁可少学几次。
    private var posAnchorLagSampleValid = false

    /// 这个播放器走不走锚点滞后这套(学一个平均滞后、下一首开播预置)。纯函数,selftest 直接覆盖。
    ///
    /// 酷狗不走:它的晚打时有时无(同一个歌单连着三首,0.5s / 0 / 0.5s),平均值必然有的歌补过头、有的补不够;
    /// 它晚打的那种由 `MediaControlClient.resetAnchorStartCorrection` 逐首补。
    ///
    /// Reamp 不走:开播锚点对出声在 0.01 秒以内,它第一次重发是暂停后补报的停住位置,量到的是那份冻结值自己的误差
    /// (±0.1 秒),学进去会给下一首开头白加一截。见 02 章决策 126。
    ///
    /// 洛雪不走:播放中不重发锚点,第一次重发是暂停那一拍系统按上一个锚点外推的冻结值,量不出开播锚点晚了多少;
    /// 开播晚到的那一截由 `lateStartAnchorLead` / `lxMusicNaturalStartLead` 逐首补。见 02 章决策 128。
    ///
    /// Pine Player 不走:同洛雪,播放中不重发锚点;开播两份锚点取哪份、整秒锚点补多少都在 `PinePlayhead` 里定了。
    ///
    /// Swinsian 不走:位置按脚本整秒的跳变对时(`SwinsianPlayhead`),锚点早晚多少已经量掉了,再学一遍是扣两次。
    ///
    /// Audirvana 不走:没有锚点,每一拍都是脚本报的播放头。
    ///
    /// Cog 不走:每份新锚点都按 Position 滑块校准(`CogPlayhead`),锚点早晚多少已经量掉了。IINA 同理(`IINAPlayhead`)。
    ///
    /// VLC 不走:锚点只到整秒,位置是 `VLCPlayhead` 逐份收窄起点区间得来的,再学一遍是扣两次。波点音乐同理(`BodianPlayhead`)。
    ///
    /// Spotube 不走:锚点晚的那截固定补过了(`SpotubeSessionAnchor`),剩下是正负都有的抖动,学进去只会单边往上偏。
    ///
    /// Serato DJ 不走:没有锚点,位置是从上台那一刻自己计时的(`SeratoPlayerInfo`)。
    ///
    /// 听书播放器(`PlayerSubtitles`)不走:字幕按它发的锚点对时,补上锚点比出声晚的那截反而跟字幕错开。
    ///
    /// 汽水 不走:晚的那截解码时固定挪过了(`SodaSessionAnchor`),以前存着的滞后值不再读。
    public nonisolated static func learnsAnchorLag(bundleID: String?) -> Bool {
        bundleID != PlaybackPlayer.kugou.bundleIdentifier && bundleID != PlaybackPlayer.reamp.bundleIdentifier
            && bundleID != PlaybackPlayer.lxMusic.bundleIdentifier && bundleID != PlaybackPlayer.pinePlayer.bundleIdentifier
            && bundleID != PlaybackPlayer.swinsian.bundleIdentifier && bundleID != PlaybackPlayer.mygoMusic.bundleIdentifier
            && bundleID != PlaybackPlayer.audirvana.bundleIdentifier && bundleID != PlaybackPlayer.cog.bundleIdentifier
            && bundleID != PlaybackPlayer.seratoDJ.bundleIdentifier && bundleID != PlaybackPlayer.iina.bundleIdentifier
            && bundleID != PlaybackPlayer.vlc.bundleIdentifier && bundleID != BodianPlayhead.bundleID
            && bundleID != PlaybackPlayer.spotube.bundleIdentifier && bundleID != PlaybackPlayer.soda.bundleIdentifier
            && !PlayerSubtitles.carriesSubtitles(bundleID: bundleID)
    }

    /// 这个播放器播放中会持续重发准的锚点,外推只是两次重发之间的补间:KKBOX 约每 1.06s 一次、逐次一致,
    /// 开播第一个却晚约 0.18s;酷我约每 0.5~0.6s 一次,开播第一个反而早 0.28~0.5s(见 02 章决策 263)。
    /// 按 cleanExtrapolated 那档 0.4s 的伺服门槛,这一截整首纠不回来,所以这类播放器
    /// 偏差过了 `republishedAnchorSnapSecs` 就对齐读数(读数盖了读到的时刻,见 `MediaControlClient.stampsCaptureTime`);
    /// 暂停那一拍的快照还带着播放时最后那个锚点、真正的暂停锚点晚约 0.2s 才到,见 `pauseAnchorIsStale`。
    /// 见 02 章决策 61。纯函数,selftest 直接覆盖。
    public nonisolated static func followsRepublishedAnchors(bundleID: String?) -> Bool {
        bundleID == PlaybackPlayer.kkbox.bundleIdentifier || bundleID == PlaybackPlayer.kuwo.bundleIdentifier
    }

    /// 稳定播放时偏差过了 `republishedAnchorSnapSecs` 就直接对齐读数、不走 EMA 慢慢收的播放器:跟随重发锚点的(KKBOX、酷我),
    /// 加上位置是按它自己的日志算出来的 Amazon Music(读数就是干净的时钟,界面校准改提前量时一步到位,别被 EMA 拆成
    /// 每拍半秒的几次小跳),和位置是 `PinePlayhead` 那块表的 Pine Player(进度条校准改的零点几秒要当拍到屏上),
    /// Swinsian 同理(`SwinsianPlayhead` 按整秒跳变对时改的那一截),Cog 同理(`CogPlayhead` 按 Position 滑块校准改的那一截),
    /// IINA 同理(`IINAPlayhead` 按进度滑块校准改的那一截),VLC 同理(`VLCPlayhead` 起点区间收窄时改的那一截),波点音乐同理(`BodianPlayhead`)。
    /// iPad 版网易云(`client`:这份会话实际是谁报的)也是:「锁屏歌词」开着时它每换一句都带着准的进度重报一次,开播那个锚点却
    /// 早晚不定(实测早 0.1~0.3 秒或晚 0.45 秒),按网易云 Mac 版那档(只往前纠)早了的整首纠不回来。见 02 章决策 198。
    /// iPad 版 QQ 音乐也是:开播那一帧有时比紧跟的改写帧早 0.58 秒,改写帧和之后的重报才准。见 02 章决策 204。
    /// Spotube 也是:开播、恢复先按停着时发的锚点起算,零点几秒后才补在走的那份,之后整首不再重发(`SpotubeSessionAnchor`)。
    /// 汽水也是:曲尾换歌时先按第一份起算,零点几秒后第二份才定得下起点(`SodaSessionAnchor`),之后整首不再重发。见 02 章决策 454。
    /// 只管伺服这一处;暂停锚点判旧等跟随重发锚点专属的规则仍只看 `followsRepublishedAnchors`。纯函数,selftest 直接覆盖。
    public nonisolated static func snapsToReportedPosition(bundleID: String?, client: String? = nil) -> Bool {
        followsRepublishedAnchors(bundleID: bundleID) || bundleID == PlaybackPlayer.amazonMusic.bundleIdentifier
            || bundleID == PlaybackPlayer.pinePlayer.bundleIdentifier || bundleID == PlaybackPlayer.swinsian.bundleIdentifier
            || bundleID == PlaybackPlayer.cog.bundleIdentifier || bundleID == PlaybackPlayer.iina.bundleIdentifier
            || bundleID == PlaybackPlayer.vlc.bundleIdentifier || bundleID == PlaybackPlayer.ytmRs.bundleIdentifier
            || bundleID == BodianPlayhead.bundleID || bundleID == PlaybackPlayer.spotube.bundleIdentifier
            || bundleID == PlaybackPlayer.soda.bundleIdentifier || client == NetEaseIPadNowPlaying.bundleID || client == QQIPadNowPlaying.bundleID
    }

    /// 跟随重发锚点的播放器,偏差 EMA 过了这个值就对齐读数。
    public nonisolated static let republishedAnchorSnapSecs: Double = 0.1

    /// 差一点就当拍对齐读数、不等偏差 EMA 攒够:汽水的读数是固定锚点按墙钟推的,没有噪声,差出来的只会是起点改挪了
    /// (`SodaSessionAnchor`)。EMA 要两三拍才过门槛、每拍 2 秒,0.1 秒以内的永远过不了。纯函数,selftest 直接覆盖。
    public nonisolated static func alignsAtOnce(bundleID: String?, error: Double) -> Bool {
        bundleID == PlaybackPlayer.soda.bundleIdentifier && abs(error) > alignAtOnceSecs
    }
    public nonisolated static let alignAtOnceSecs: Double = 0.04

    /// 播放翻暂停那一拍的冻结值是不是陈旧的:跟随重发锚点的播放器,最近到达的锚点还是播放中发的(播放时最后那个,
    /// 比暂停早最多一秒),真正的暂停锚点要再过约 0.2s 才到 —— 照它冻结,屏上先往回跳半秒多、再跳回来。
    /// 这时先按暂停事件冻住的屏上位置停着,等锚点变了再换(见 posHeldPause)。屏上位置没被暂停事件冻住时
    /// (没看到事件,外推还在往前走)不停:那个值比暂停晚。纯函数,selftest 直接覆盖。
    public nonisolated static func pauseAnchorIsStale(bundleID: String?, frozenByEvent: Bool,
                                                      latestAnchorPublishedWhilePaused: Bool) -> Bool {
        followsRepublishedAnchors(bundleID: bundleID) && frozenByEvent && !latestAnchorPublishedWhilePaused
    }

    /// 暂停那一拍按屏上位置停住时记下的(那个陈旧锚点的 elapsed, 停住的位置);锚点一变或恢复播放就清掉。
    private var posHeldPause: (anchorElapsed: Double, ms: Int)?
    /// 街声不报时长时的位置表(开播挑锚点、换歌带过来的旧进度、自己跳转不回帧),见 StreetVoiceClock。
    private var streetVoiceClock = StreetVoiceClock()
    /// 最近一拍读到在放的时刻和那一拍的锚点值(见 unseenPauseInstant)。
    private var posLastPlayingTickAt: Date?
    private var posLastPlayingAnchorElapsed: Double?
    /// QQ 曲尾归零那一段从什么时候开始按住的(见 holdsTrackEndZero);不在那一段里为 nil。
    private var posTrackEndZeroSince: Date?
    /// QQ 恢复播放时读数掉回开头、按住暂停位置的那一段从什么时候开始的(见 resumeDropsToTrackStart);不在那一段里为 nil。
    private var posResumeZeroSince: Date?
    /// Reamp 读过进度条的是哪一次恢复(`ResumeAnchorWatch.resumedAt`),一次只派一回。
    private var posRestartBarCheckedFor: Date?
    /// 进度条已经说明这次恢复其实是重新打开从头放(`resumeZeroIsRestart`):下一拍按恢复信号至今重锚(`restartFromBarPosition`)。
    private var posRestartFromBar = false
    /// Reamp 恢复播放后盯着的那份锚点(见 resumeAnchorStep);不在恢复后那一段里为 nil。
    private var posResumeAnchorWatch: ResumeAnchorWatch?
    /// 按 tickAnchorError 看过的那个锚点(elapsed),一个锚点只看一次;换歌 / 恢复 / 拖动时记成那一刻的锚点。
    private var posTickCheckedAnchorElapsed: Double?
    /// 最近一次换歌 / 恢复 / 拖动的时刻,见 tickAnchorSettleSecs。
    private var posTickAnchorSettleFrom: Date?
    /// 已经对齐过的那份 iPad 版酷狗恢复晚锚点(挪过之后的时刻),见 `adoptsKugouLateResume`。
    private var posKugouLateResumeAdopted: Date?
    /// 已经对齐过的那份 iPad 版酷狗跳转帧(挪过之后的时刻),见 `KugouIPadNowPlaying.seekAnchor`。
    private var posKugouSeekAdopted: Date?
    /// 已经对齐过的那份 Plexamp 开播校准,见 `PlexampSessionAnchor.calibratedStart`。
    private var posPlexampStartAdopted: PlexampSessionAnchor.Calibration?
    /// Lyrimuse 自己发的、还在等跳转帧的那次跳转(见 ownSeekFrame)。读到、超时、换歌、暂停、再跳转都清掉。
    private var posOwnSeekWatch: (target: Double, sentAt: Date, preSeekAnchor: Double?, frame: OwnSeekFrame)?

    /// 换歌 / 恢复 / 拖动那一刻:这时的锚点是跟着操作发的,记成看过;之后 `tickAnchorSettleSecs` 内的锚点也不看。
    private func noteTickAnchorSettle(anchorElapsed: Double?, now: Date) {
        posTickCheckedAnchorElapsed = anchorElapsed
        posTickAnchorSettleFrom = now
    }

    /// 这个播放器此刻该预置的锚点滞后量;没学到(或学到的太小)时为 0。
    private func anchorLag(forBundleID bundleID: String?) -> Double {
        guard Self.learnsAnchorLag(bundleID: bundleID),
              let bundleID else { return 0 }
        guard let lag = anchorLagByPlayer[bundleID] else { return Self.anchorLagPrior(bundleID: bundleID) }
        return lag >= Self.anchorLagMinApplySecs ? lag : 0
    }

    /// 事件流报没报过这份锚点,只给 `missedSignalStartLead`、`lxMusicSteadySwitchLead` 用:它不管的播放器一律当报过。
    private func anchorSeenByStream(_ snapshot: MediaControlSnapshot, reported: Double, now: Date) -> Bool {
        guard let bundle = snapshot.bundleIdentifier, Self.lateStartAnchorPlayers.contains(bundle),
              let anchor = snapshot.anchorElapsedTime else { return true }
        let anchoredAt = now.addingTimeInterval(-(reported - anchor) - Self.anchorSeenSlackSecs)
        return env.anchorSeenByStream(MediaControlSnapshot.trackKey(artist: snapshot.artist, title: snapshot.title), anchor, anchoredAt)
    }

    /// 按读数推锚点打下的时刻有毫秒到几百毫秒的出入,往前放宽这么多。
    private nonisolated static let anchorSeenSlackSecs: TimeInterval = 1

    /// 播放器重发锚点那一刻量到一次残差:更新并持久化它的滞后量。
    private func learnAnchorLag(bundleID: String?, residual: Double) {
        guard !PlaybackSimulation.isActive else { return }
        guard Self.learnsAnchorLag(bundleID: bundleID), let bundleID else { return }
        let prior = anchorLagByPlayer[bundleID]
        let next = Self.learnedAnchorLag(current: prior ?? Self.anchorLagPrior(bundleID: bundleID), residual: residual, hasPrior: prior != nil,
                                         alpha: Self.anchorLagLearnAlpha)
        logger.notice("anchor lag learned: player=\(bundleID, privacy: .public) residual=\(residual, format: .fixed(precision: 3)) lag \(prior ?? 0, format: .fixed(precision: 3)) -> \(next, format: .fixed(precision: 3))")
        guard prior != next else { return }
        // "没学过 + 这次也没学出东西"不要建条目:建了之后 hasPrior 就成立,下一次真量到
        // 滞后时会走 α 而不是直接采信(酷狗的换歌残差全被限幅夹成 0,正好踩这个)。
        guard next > 0 || prior != nil else { return }
        anchorLagByPlayer[bundleID] = next
        persistAnchorLagTable(anchorLagByPlayer)
    }

    /// 此刻默认输出设备(`start()` 装上 `AudioOutputRoute.startObserving` 后由它在后台读好送来,之后随系统变化刷新;
    /// 送到之前为 nil,领先量按 0 算)。
    private var currentOutputRoute: AudioOutputRoute.Current?

    /// 此刻该从探针值里扣掉的领先量:这台输出设备学过的值,或按传输类型的先验。
    private var probeLeadSecs: Double {
        guard let route = currentOutputRoute else { return 0 }
        return probeLeadByDevice[route.uid] ?? Self.probeLeadPrior(for: route.transport)
    }

    private func learnProbeLead(residual: Double) {
        guard !PlaybackSimulation.isActive else { return }
        guard let route = currentOutputRoute else { return }
        let current = probeLeadSecs
        let held = heldProbeLeadOutlier[route.uid]
        switch Self.leadSampleVerdict(deviation: residual, heldDeviation: held.map { $0 - current },
                                      established: probeLeadByDevice[route.uid] != nil) {
        case .hold:
            heldProbeLeadOutlier[route.uid] = current + residual
            logger.notice("probe lead outlier held: residual=\(residual, format: .fixed(precision: 3)) (\(route.transport.rawValue, privacy: .public)) lead \(current, format: .fixed(precision: 3))")
        case .learn:
            heldProbeLeadOutlier[route.uid] = nil
            applyProbeLeadResidual(residual, route: route)
        case .learnHeldThenThis:
            heldProbeLeadOutlier[route.uid] = nil
            if let held { applyProbeLeadResidual(held - current, route: route) }
            applyProbeLeadResidual(current + residual - probeLeadSecs, route: route)
        }
    }

    private func applyProbeLeadResidual(_ residual: Double, route: AudioOutputRoute.Current) {
        let prior = probeLeadByDevice[route.uid]
        let next = Self.learnedProbeLead(current: prior ?? Self.probeLeadPrior(for: route.transport),
                                         residual: residual, hasPrior: prior != nil)
        logger.notice("probe lead learned: residual=\(residual, format: .fixed(precision: 3)) device=\(route.name, privacy: .private) (\(route.transport.rawValue, privacy: .public)) lead \(self.probeLeadSecs, format: .fixed(precision: 3)) -> \(next, format: .fixed(precision: 3))")
        guard prior != next else { return }
        probeLeadByDevice[route.uid] = next
        persistProbeLeadTable(probeLeadByDevice)
    }

    /// 默认输出设备换了:换用那台设备的领先量;正在放 Spotify 且偏置是探针量的,再问一次探针让位置按新
    /// 领先量重折(否则要等用户下一次暂停)。`route` 是 `AudioOutputRoute.startObserving` 在后台读好的。
    private func outputRouteChanged(to route: AudioOutputRoute.Current?) {
        guard route != currentOutputRoute else { return }
        let before = probeLeadSecs
        let tailBefore = spotifyPauseTailNow
        currentOutputRoute = route
        if pendingPauseLearn != nil {
            pendingPauseLearn = nil
            logger.notice("pause samples dropped: output route changed before playback resumed")
        }
        refoldSpotifyPauseTail(from: tailBefore, to: spotifyPauseTailNow)
        logger.notice("output route changed: \(route?.name ?? "-", privacy: .private) (\(route?.transport.rawValue ?? "-", privacy: .public)) probe lead \(before, format: .fixed(precision: 3)) -> \(self.probeLeadSecs, format: .fixed(precision: 3))")
        if posBiasFromProbe, posWasPlaying,
           lastSnapshot?.bundleIdentifier == PlaybackPlayer.spotify.bundleIdentifier {
            env.spotifyProbeRequestConfirmation(posTrackingKey)
        }
    }

    /// 上一次写下的偏置记录(见 PositionBiasFile)。
    private var lastPublishedBias: PositionBiasRecord?

    /// 把 Spotify 的偏置记下来,App 重启后接回(见 restorablePlayerClockBias)。只在内容变了才写;别的播放器只在需要
    /// 把上一条非零记录作废时才写一条 0 —— 免得 Apple Music 每换一首歌都落一次盘。
    private func publishPositionBiasIfChanged(snapshot: MediaControlSnapshot, isSpotifyNative: Bool, now: Date) {
        let record = PositionBiasRecord(
            artist: snapshot.artist ?? "", title: snapshot.title ?? "",
            bundleID: snapshot.bundleIdentifier ?? "",
            anchorElapsed: posBiasAnchorElapsed, biasSecs: posReportedBiasSecs,
            writtenAtMs: Int64(now.timeIntervalSince1970 * 1000),
            positionSecs: trackPosSeconds)
        if let last = lastPublishedBias, last.sameContent(as: record) { return }
        guard isSpotifyNative || (lastPublishedBias?.biasSecs ?? 0) != 0 else { return }
        lastPublishedBias = record
        env.writePositionBias(record)
    }

    /// 偏置能不能跟着这个锚点继续用。纯函数,selftest 直接覆盖。
    ///
    /// 别让偏置在"暂停与恢复"之间继承(以为冻结值来自同一个超前锚点):gapless 切歌
    /// 后 Spotify 自己的钟会停一下等新音频,稳态时就是音频位置(暂停冻结值 152.673 与 App 已扣偏置
    /// 的显示 152.689 只差 16ms,而当时偏置 1.080)。偏置只属于**量它时对着的那个**锚点;Spotify 后来
    /// 重新发布的任何锚点 —— 暂停冻结值、恢复、拖动 —— 都对齐它的钟,原始 elapsedTime 必然变了,这时
    /// 再扣偏置就是把准的值往回拖一个偏置量(实测暂停瞬间 −1.097s)。MediaRemote 指令暂停不重发锚点
    /// (原始 elapsedTime 不变),那时暂停值来自我们自己按开播锚点外推,偏置照旧扣 —— 所以判据是
    /// "锚点的原始 elapsedTime 还是不是量偏置时那个",不是"现在是不是暂停"。
    ///
    /// 判据是"= 量偏置时的那个值",不是"= elapsedTime 0":Spotify 有时开播半秒内会把锚点从 0@T 改发成 1.923@T,只认 0 的话
    /// 这首歌任何偏置都活不过下一拍。`measuredAgainst` 缺失时按 elapsedTime 0 判。
    ///
    /// `anchorElapsedTime == nil` = 这一拍读的是播放器自己的钟(Spotify 的 AppleScript `player position`),
    /// 没有锚点可比。那个钟**一暂停就对回出声位置**(暂停冻结值比暂停前一刻的读数退回一个偏置量,
    /// 伺服 errEMA 同期 ≈0),所以偏置只活到暂停那一拍:`playing == false` 即作废。
    public nonisolated static func biasSurvivesAnchor(anchorElapsedTime: Double?, measuredAgainst: Double? = nil, playing: Bool = true) -> Bool {
        guard let anchorElapsedTime else { return playing }
        guard let measuredAgainst else { return anchorElapsedTime <= 0.001 }
        return abs(anchorElapsedTime - measuredAgainst) <= 0.001
    }

    /// 探针值该不该扣领先量;同一条判据也决定一次暂停残差有没有资格拿来学领先量。
    ///
    /// 探针读的是播放器自己的钟,而那个钟**只在开播锚点还在位的那段时间超前真声** —— gapless
    /// 切歌后它先跑、等音频跟上(同 biasSurvivesAnchor 头注里那段)。播放器一旦在曲中重发锚点
    /// (暂停 / 恢复 / 拖动),钟就与真声一致,探针本身即真值,这时再扣一个领先量等于凭空造出
    /// 一个偏置,整首歌恒定偏慢那一段,直到暂停时冻结值把它揭穿。
    ///
    /// 两种场合的样本**绝不能喂进同一个领先量**:曲中样本把它往 0 拽、切歌样本把它往
    /// 0.8 拽,学出来的中间值在两边都是错的 —— 一边扣多、一边扣少,而且方向相反。表现是
    /// 歌词进度忽前忽后、一按暂停就跳回准的位置(暂停时偏置作废,显示改用播放器的冻结值)。
    /// 真机按 `measuredAgainst` 分组,两簇残差符号完全不重叠:开播锚点那档 +0.25 / +0.26 / +0.59,
    /// 曲中重打那档 −1.00 / −0.83(且量值正好等于当时的领先量,即真实领先量是 0)。
    ///
    /// 领先量按输出设备存盘(probeLeadByDevice),但**设备不是这件事的自变量** —— 决定它的是
    /// 探针在什么时机量的。设备维度留着不改只是因为动存盘格式的代价更大;别据此以为换耳机
    /// 会改变这个量。
    public nonisolated static func probeLeadApplies(anchorElapsedTime: Double?) -> Bool {
        guard let anchorElapsedTime else { return true }
        return anchorElapsedTime <= 0.001
    }

    /// 播放时钟的只读快照,给「导出诊断信息」用(第 14 章 §7)。
    ///
    /// 为什么需要它:「歌词慢半拍」是这个 App 最难复现、也最常被报的一类问题,而它至少有四种成因,修法完全不同 —— 帧率掉了 /
    /// `positionSourceTier` 判错(把精确源当成外推源)/ 伺服在反复 snap(位置读数抖)/ 自然切歌偏置估歪。诊断报告里没有播放时钟
    /// 状态的话,这四种在报障里长得一模一样,只能靠猜加翻引擎日志。
    ///
    /// 这些全是本来就在内存里的字段,这里只是把它们读出来 —— 零热路径成本,不新增任何计算。
    /// 刻意做成一次性快照而不是 @Published:诊断导出是"点一下读一次"的动作,做成发布属性
    /// 会让每次伺服调整都推着订阅者重渲染。
    public struct ClockSnapshot: Sendable {
        public var tier: String
        public var posErrEMASecs: Double
        public var reportedBiasSecs: Double
        /// 桌面版 Spotify 在遥控别的设备。
        public var spotifyRemote: Bool
        public var anchorRate: Double?
        public var anchorAgeSecs: Double?
        public var effectiveLyricsOffsetMs: Int
        public var lrcOffsetMs: Int
        public var fillSettled: Bool
        public var hasLyrics: Bool
        public var isPlaying: Bool
    }

    public var clockSnapshot: ClockSnapshot {
        let tier = Self.positionSourceTier(forBundleID: lastSnapshot?.bundleIdentifier)
        return ClockSnapshot(
            tier: String(describing: tier),
            posErrEMASecs: posErrEMA,
            reportedBiasSecs: posReportedBiasSecs,
            spotifyRemote: spotifyRemote.isRemote,
            anchorRate: anchor?.rate,
            anchorAgeSecs: anchor.map { Date().timeIntervalSince($0.fetchedAt) },
            effectiveLyricsOffsetMs: currentLyricsOffsetMs,
            lrcOffsetMs: syncEngine.lrcOffsetMs,
            fillSettled: currentLineFillSettled,
            hasLyrics: hasLyricsContent,
            isPlaying: isPlayingNow
        )
    }
    /// 上一轮快照的曲目时长(秒)——自然切歌判定要用"旧曲"的时长,而 resolve 被调用时
    /// snapshot 已经是新曲的了。apply() 每轮末尾更新(与 posTrackingKey 同批)。
    private var posPrevDurationSecs: Double = 0
    /// 最近一拍在放时按的倍速(没报、报 0 的按 1)。暂停那一拍学锚点滞后时按它把残差换回墙钟(anchorLagResidualSecs)。
    private var posLastPlayingRate: Double = 1
    /// 上一轮快照的播放器(仅当它 `carriesGaplessLead`,否则 nil)——自然切歌校正的"旧曲真值"
    /// 必须来自**同一个**播放器自己的连续外推;auto 模式跨播放器切歌时,拿 QQ/网易云的整秒
    /// 地板外推或 Apple Music 的播放头当旧曲真值去估 Spotify 偏置是错的。
    private var posPrevGaplessLeadBundleID: String?
    /// 这一首 Spotify 眼下采信哪个钟(true = AppleScript `player position`;非 Spotify 为 nil)。
    /// 换歌 / 首次观察 / 恢复播放那一拍按那一拍的读数定,见 spotifyClockAction。
    private var posSpotifyAcceptedPlayerClock: Bool?
    /// 读数从哪一刻起一直来自另一个钟(nil = 没在换钟)。
    private var posSpotifyForeignClockSince: Date?
    /// 进程启动后第一份带曲目的快照是否已经处理过 —— 接回上一个进程的偏置只在那一拍做。
    private var posBiasRestoreChecked = false
    /// 这一拍 `lateStartAnchorLead` 当场算出的开播补正要落盘:在放信号那一刻起算的量,连同锚点身份记下,
    /// App 重启后接着补(见 restorableLateStartLead)。在 resolvePositionSeconds 里记,这一拍处理完统一写。
    private var pendingLateStartWrite: (bundle: String, key: String, secs: Double)?
    /// 盘上那份记录是哪份锚点身份的;作废过或没有就是 nil。同一首又准点开播时据此作废它(补量写 0)。
    private var recordedLateStartAnchorKey: String?
    /// 暂停期间上一轮的原始冻结读数——暂停中用户在播放器里拖进度条时,冻结值会跳变
    /// (Spotify 同时重打对齐真声的锚点),旧偏置必须作废;不检测的话恢复播放后整曲
    /// 反向偏慢一个旧偏置。播放态清 nil。
    private var posPausedRawSecs: Double?

    /// 换曲那一拍"按字段/页面判定这条是不是广告"(纯函数,selftest 钉着;收出来):
    ///   - YouTube Music 探针判成广告 → 广告(`showsAdBadge`:只有 `.ad` 算,nil 不算);
    ///   - Spotify **网页版**:只认 `SpotifyWebAdProbe` 的正向证据 `.ad`,nil / `.song` 都不算 ——
    ///     配对关系不等于此刻在放 Spotify,不能按配对套下面那套启发式;
    ///   - 播放器自己给了广告结论的(`playerSaysAd`:Kaset、Spotify 原生客户端的 URI):说是广告就是,说不是就不套下面的字段启发式;
    ///   - Spotify **原生**客户端说不上来时:字段启发式(album 空 / artist 空 / 标题「—」;已经认出是播客单集的不套),另有 AppleScript
    ///     `spotify url` 异步复核兜底;引擎不另判,只认写进播放状态的结论。本地文件的标签常常缺歌手或专辑名,字段跟广告一样,
    ///     所以 URI 有结论时一定要先看它(见 02 章决策 439);
    ///   - 其它播放器一律不是广告。
    public static func adBreakByFields(
        isSpotifyNative: Bool, title: String, artist: String, album: String,
        youTubeMusicVerdict: YouTubeMusicAdProbe.Verdict?, spotifyWebVerdict: SpotifyWebAdProbe.Verdict?,
        playerSaysAd: Bool? = nil
    ) -> Bool {
        if playerSaysAd == true { return true }
        if YouTubeMusicAdProbe.showsAdBadge(verdict: youTubeMusicVerdict) { return true }
        if spotifyWebVerdict == .ad { return true }
        return isSpotifyNative && playerSaysAd == nil && !title.isEmpty && (album.isEmpty || artist.isEmpty || title == "—")
    }

    /// 播放器自己对这一条是不是广告的结论:先看快照自带的(`MediaControlSnapshot.isAd`),没有的话原生 Spotify 看最近一条说的就是
    /// 这一条的通知(问不到它的脚本时快照不带结论)。两边都没有为 nil,由字段启发式猜。纯函数,selftest 覆盖。
    public nonisolated static func playerSaysAd(_ snapshot: MediaControlSnapshot, spotifyNotice: SpotifyNotificationHint?) -> Bool? {
        if let ad = snapshot.isAd { return ad }
        guard snapshot.bundleIdentifier == PlaybackPlayer.spotify.bundleIdentifier else { return nil }
        return spotifyNotice?.saysAd(title: snapshot.title, artist: snapshot.artist, album: snapshot.album)
    }

    /// 「广告中」标志的状态机(纯函数,selftest 钉着):
    ///   - 换曲那一拍按当下字段/页面判定定初值(`adByFields`);
    ///   - 同曲期间字段/页面说是广告 → 往 true 棘轮(Spotify 广告字段会闪变,见 apply() 里那段);
    ///   - 同曲期间页面或播放器明确说是歌(`.song`,不是 nil)→ 回落成 false。YouTube Music 的音乐视频会走到这一条:前贴片广告跟
    ///     正片共用同一份 MediaSession 元数据,判定会在同一个 key 下先 ad 后 song(见 YouTubeMusicAdProbe.verdictMaxAge 的注释);
    ///     Spotify 的歌先按字段判成了广告、URI 晚一拍才到的也靠它回来;
    ///   - 其余保持不变(含 nil:探针超时/还没探到,不许把已判定的广告抹掉,也不许把歌变成广告)。
    /// Spotify 的 AppleScript 复核在别处异步把它置 true,跟这里不冲突:它的 `.song` 只来自 URI,不来自字段。
    public static func nextAdBreakState(
        previous: Bool, isNewTrack: Bool, adByFields: Bool, pageVerdict: YouTubeMusicAdProbe.Verdict?
    ) -> Bool {
        if isNewTrack { return adByFields }
        if adByFields { return true }
        if pageVerdict == .song { return false }
        return previous
    }

    /// 播放器自己给的广告结论换成状态机吃的判定:说是正片(false)就是 `.song` —— 前贴片广告跟正片共用同一首的身份,
    /// 广告一过要靠它回落。纯函数,selftest 覆盖。
    public nonisolated static func playerAdVerdict(_ isAd: Bool?) -> YouTubeMusicAdProbe.Verdict? {
        isAd.map { $0 ? .ad : .song }
    }

    /// 这个播放器的广告跟正片共用同一首歌的身份(Kaset:前贴片广告期间报的就是接下来那首)。它的广告只在界面上亮
    /// 「广告中」,不写进播放状态的 `ad`:引擎按身份认广告,开播时看到一次就整首不记收听、不搜歌词。纯函数,
    /// selftest 覆盖。
    public nonisolated static func adSharesTrackIdentity(bundleID: String?) -> Bool {
        bundleID == PlaybackPlayer.kaset.bundleIdentifier
    }

    /// 换曲那一拍对 Spotify 原生客户端做广告分类:先看 Spotify 自己刚广播的通知
    /// (`SpotifyNotificationHint`,Track ID 前缀是权威分类、且比 MediaRemote 早到),按快照的歌名/歌手核对是
    /// 同一首才采信 —— 说是广告就当场置位,说是曲目就到此为止,**不再 fork osascript**。通知没到 / 对不上这首
    /// (App 刚启动、Spotify 没广播)才退回 AppleScript 复核(classifySpotifyViaAppleScript)。
    /// 只在 换曲 + 原生 Spotify + URI 说不上来 + 字段启发式没判中 时调。
    private func spotifyNativeAdCheckForNewTrack(snapshot: MediaControlSnapshot) {
        if let hint = spotifyNotificationHint, hint.matches(title: snapshot.title, artist: snapshot.artist) {
            if hint.isAd, !isCurrentTrackAdBreak { isCurrentTrackAdBreak = true }
            logger.debug("spotify ad check: notification says \(hint.isAd ? "ad" : "track", privacy: .public) for key=\(snapshot.trackKey, privacy: .public)")
            return
        }
        classifySpotifyViaAppleScript(forKey: snapshot.trackKey, title: snapshot.title, artist: snapshot.artist)
    }

    /// 位置探针带回这首歌的图床地址;还是这首才收(晚到的地址不能挂到下一首头上,同 classifySpotifyViaAppleScript
    /// 回来时那道核对)。
    public func noteSpotifyArtwork(url: URL, forKey key: String) {
        guard lastSnapshot?.trackKey == key else {
            logger.notice("spotify artwork url: dropped, track moved on (for key=\(key, privacy: .public))")
            return
        }
        if spotifyArtworkURL != url {
            spotifyArtworkURL = url
            logger.notice("spotify artwork url: \(url.lastPathComponent, privacy: .public) for key=\(key, privacy: .public)")
        }
        rememberEpisodeCover(url)
    }

    /// 播客单集不进歌词缓存,停播后查不到封面:把图床地址连同是哪一集另存一份。读的一侧(`EpisodeCover.url`)按歌名歌手核对,
    /// 换了别的歌、广告撤回之后对不上就不用,所以不用跟「上次在听」那几个键一起清。
    private func rememberEpisodeCover(_ url: URL) {
        guard let episode = SpotifyEpisodes.episode(lastSnapshot), !PlaybackSimulation.isActive else { return }
        let value = EpisodeCover.encode(title: episode.title, artist: episode.show, url: url)
        guard UserDefaults.standard.dictionary(forKey: EpisodeCover.defaultsKey) as? [String: String] != value else { return }
        UserDefaults.standard.set(value, forKey: EpisodeCover.defaultsKey)
    }

    /// 浏览器位置探针带回 YouTube Music 网页版这首的专辑图;还是这首才收(同 noteSpotifyArtwork)。
    public func noteWebPageArtwork(url: URL, forKey key: String) {
        guard lastSnapshot?.trackKey == key else { return }
        if webPageArtworkURL != url { webPageArtworkURL = url }
    }

    /// 浏览器位置探针带回 YouTube Music 网页版这支视频的截图(页面上没有专辑图时才有);还是这首才收(同 noteSpotifyArtwork)。
    public func noteWebPageVideoFrame(url: URL, forKey key: String) {
        guard lastSnapshot?.trackKey == key else { return }
        if webPageVideoFrameURL != url { webPageVideoFrameURL = url }
    }

    /// 浏览器位置探针带回 Spotify 网页版这首的曲目 ID;还是这首才收(同 noteSpotifyArtwork)。写进播放状态的
    /// `spotify_track_id`,跟原生客户端那份同一个字段。
    public func noteWebSpotifyTrackID(_ id: String, forKey key: String) {
        guard let snapshot = lastSnapshot, snapshot.identityKey == key, let bundleID = snapshot.bundleIdentifier else { return }
        guard webSpotifyTrackID?.id != id || webSpotifyTrackID?.key != key else { return }
        webSpotifyTrackID = (key, bundleID, id)
        logger.notice("spotify web track id: \(id, privacy: .public) for key=\(key, privacy: .public)")
    }

    /// 网页播放器交出的视频身份:是 MV(`MusicVideoTimeline.isMusicVideoType`)时按 `noteMusicVideo` 换算时间轴。
    public func noteBrowserVideo(_ video: BrowserPositionProbe.VideoIdentity, forKey key: String) {
        guard MusicVideoTimeline.isMusicVideoType(video.musicVideoType) else { return }
        noteMusicVideo(videoID: video.videoID, forKey: key)
    }

    /// 这首放的是 MV(网页播放器看探针交出的视频类型,Kaset 看 `KasetPlayerInfo.isMusicVideo`):查 SponsorBlock 标注的
    /// 非音乐片段,按「这份歌词的来源自报的歌曲版时长」建时间轴;检查不过就什么都不做。同一首只查一次。
    ///
    /// 片段一到先只扣片头(不需要歌曲版时长,见 MusicVideoTimeline 头注),再等歌词判决拿歌曲版时长升级成全部片段。
    /// 第一次放的歌,判决要等全部歌词源应答(实测半分钟上下):每 `musicVideoSongDurationRetrySecs` 秒重读一次
    /// 缓存键与判决明细,最多 `musicVideoSongDurationAttempts` 次,换歌即停。片段有缓存,重试不再联网。
    private func noteMusicVideo(videoID: String, forKey key: String) {
        guard let snapshot = lastSnapshot, snapshot.trackKey == key else { return }
        musicVideoKey = key
        if !isMusicVideo { isMusicVideo = true }
        guard musicVideoLookupKey != key else { return }
        musicVideoLookupKey = key
        musicVideoLookupBasis = (key, videoID, musicVideoLyricsContext(forKey: key)?.lyricsSource)
        let videoDuration = currentDurationMs.map { Double($0) / 1000 }
        let attempts = Self.musicVideoSongDurationAttempts
        let retryNanos = UInt64(Self.musicVideoSongDurationRetrySecs * 1_000_000_000)
        Task.detached(priority: .utility) { [weak self] in
            guard let result = await SponsorBlockSegments.shared.segments(forVideoID: videoID) else { return }
            guard !result.cuts.isEmpty else {
                await self?.adoptMusicVideoTimeline(nil, forKey: key, videoID: videoID, cutCount: 0, songDuration: nil)
                return
            }
            let duration = result.videoDurationSecs ?? videoDuration ?? 0
            if let leadingOnly = MusicVideoTimeline.make(cuts: result.cuts, videoDurationSecs: duration, songDurationSecs: nil) {
                await self?.adoptMusicVideoTimeline(leadingOnly, forKey: key, videoID: videoID,
                                                    cutCount: result.cuts.count, songDuration: nil)
            }
            var songDuration: Double?
            for attempt in 0..<attempts {
                if attempt > 0 { try? await Task.sleep(nanoseconds: retryNanos) }
                guard let context = await self?.musicVideoLyricsContext(forKey: key) else { return }
                if let cacheKey = context.cacheKey,
                   let record = DecisionSidecar.loadRecord(key: cacheKey,
                                                           directory: LyrimusePaths.configFile(DecisionSidecar.directoryName)) {
                    songDuration = MusicVideoTimeline.songDurationSecs(fromDecisionRecord: record,
                                                                       lyricsSource: context.lyricsSource)
                }
                if songDuration != nil { break }
            }
            guard let songDuration else { return }
            let timeline = MusicVideoTimeline.make(cuts: result.cuts, videoDurationSecs: duration, songDurationSecs: songDuration)
            await self?.adoptMusicVideoTimeline(timeline, forKey: key, videoID: videoID,
                                                cutCount: result.cuts.count, songDuration: songDuration)
        }
    }

    /// 上一次查 MV 时间轴时用的 videoId 与当时显示的歌词来源。歌曲版时长取自「显示的那份歌词」的判决,
    /// 同一首歌的歌词换了来源(引擎播放中重选,见 02 章决策 49 追加)就要按新判决重查一次,见 recheckMusicVideoTimelineIfLyricsChanged。
    private var musicVideoLookupBasis: (key: String, videoID: String, lyricsSource: String?)?

    /// 同一首歌的歌词缓存变了之后调:显示的歌词换了来源才重查,其余情况什么都不做。
    private func recheckMusicVideoTimelineIfLyricsChanged(forKey key: String) {
        guard let basis = musicVideoLookupBasis, basis.key == key, musicVideoLookupKey == key,
              let source = musicVideoLyricsContext(forKey: key)?.lyricsSource, source != basis.lyricsSource else { return }
        logger.notice("music video timeline: lyrics source changed \(basis.lyricsSource ?? "-", privacy: .public) -> \(source, privacy: .public), rechecking song duration")
        musicVideoLookupKey = nil
        noteMusicVideo(videoID: basis.videoID, forKey: key)
    }

    public static let musicVideoSongDurationAttempts = 10
    public static let musicVideoSongDurationRetrySecs: Double = 4

    /// 这首歌此刻在歌词缓存里的键与歌词来源;已经换歌返回 nil。缓存读取要在主线程。
    private func musicVideoLyricsContext(forKey key: String) -> (cacheKey: String?, lyricsSource: String?)? {
        guard let snapshot = lastSnapshot, snapshot.trackKey == key else { return nil }
        let artist = snapshot.artist ?? "", title = snapshot.title ?? "", album = snapshot.album ?? ""
        return (EnrichCacheReader.resolvedKey(artist: artist, title: title, album: album),
                EnrichCacheReader.sourceInfo(artist: artist, title: title, album: album)?.lyricsSource)
    }

    private func adoptMusicVideoTimeline(_ timeline: MusicVideoTimeline?, forKey key: String, videoID: String,
                                         cutCount: Int, songDuration: Double?) {
        guard lastSnapshot?.trackKey == key else { return }
        guard let timeline else {
            logger.notice("music video timeline: not applied for \(videoID, privacy: .public) (cuts=\(cutCount, privacy: .public) songDuration=\(songDuration ?? -1, privacy: .public))")
            return
        }
        musicVideoTimeline = (key, timeline)
        logger.notice("music video timeline: applied for \(videoID, privacy: .public) (cuts=\(timeline.cuts.count, privacy: .public) complete=\(timeline.isComplete, privacy: .public) songDuration=\(songDuration ?? -1, privacy: .public))")
        if let anchor {
            refreshMusicVideoOffset(atRawMs: anchor.extrapolatedPositionMs())
        } else if let frozen = pausedPositionMs {
            refreshMusicVideoOffset(atRawMs: frozen)
        }
    }

    /// 按此刻的播放位置刷新 MV 偏移,变了才重灌引擎。不是 MV / 时间轴不属于这首歌时归零。
    /// 听声音对出来的那一层(`LyricsAutoAlignment`)前后段可能不一样,同一拍里跟着刷新。
    private func refreshMusicVideoOffset(atRawMs rawMs: Int) {
        let next = musicVideoOffset(atRawMs: rawMs)
        guard next != musicVideoOffsetMs || heardOffset(atRawMs: rawMs) != heardOffsetMs else { return }
        musicVideoOffsetMs = next
        applyOffsets(atRawMs: rawMs)
    }

    private func musicVideoOffset(atRawMs rawMs: Int) -> Int {
        guard let mv = musicVideoTimeline, mv.trackKey == lastSnapshot?.trackKey else { return 0 }
        return mv.timeline.offsetMs(atVideoMs: rawMs)
    }

    /// 认成 MV 的那首歌的 trackKey(见 isMusicVideo)。
    private var musicVideoKey: String?

    /// 歌词带的空间音频版偏移(`LRCParser.SpatialAudioCue`)此刻要叠进引擎多少,引擎口径(正数 = 歌词提前)。
    ///
    /// 只认 Apple Music:这是 Apple 给它自己的空间音频版的偏移。Music.app 报的这首时长跟歌词所属立体声版的时长差出
    /// `spatialDurationToleranceSecs` 以上,说明它放的是另一份母带(空间音频版),才用;差出 `spatialDurationMaxSecs`
    /// 以上的不是同一首的两版混音(电台报的整档节目时长、读错),不用。MV 走自己的时间轴,不用。
    /// Apple 的偏移是「歌词要晚多少」,跟引擎口径相反,取反。纯函数,selftest 覆盖。见 09 章决策 149。
    public nonisolated static func spatialAudioOffsetMs(cue: LRCParser.SpatialAudioCue?, bundleID: String?,
                                                        playingDuration: Double?, isMusicVideo: Bool) -> Int {
        guard let cue, bundleID == PlaybackPlayer.appleMusic.bundleIdentifier, !isMusicVideo,
              let playing = playingDuration, playing > 0 else { return 0 }
        let diff = abs(playing - Double(cue.stereoDurationMs) / 1000)
        guard diff > spatialDurationToleranceSecs, diff <= spatialDurationMaxSecs else { return 0 }
        return -cue.lyricOffsetMs
    }

    /// 同一份母带(立体声 / 无损)Music.app 报的时长跟目录时长只差几十毫秒,空间音频版差得多。
    public nonisolated static let spatialDurationToleranceSecs: Double = 0.5
    /// 同一首歌两版混音的时长差的上限,超过就不是这回事(`ProgressAnchor.spatialDurationMaxSecs`)。
    public nonisolated static let spatialDurationMaxSecs: Double = ProgressAnchor.spatialDurationMaxSecs

    /// 按此刻的快照与歌词算空间音频偏移(spatialAudioOffsetMs 的输入取自哪里,只在这一处)。
    private func currentSpatialAudioOffsetMs() -> Int {
        let snapshot = lastSnapshot
        return Self.spatialAudioOffsetMs(
            cue: syncEngine.spatialAudioCue, bundleID: snapshot?.bundleIdentifier, playingDuration: playingDuration(snapshot),
            isMusicVideo: musicVideoKey != nil && musicVideoKey == snapshot?.trackKey)
    }

    /// 快照这一首实际在放的那一版的时长(见 applePlayingDuration)。模拟播放带了在放那一版的时长(`debug/simulate?playing-duration=`)
    /// 就用它,验在放那一版跟目录时长不一样时的进度(05 章决策 194)。
    private func playingDuration(_ snapshot: MediaControlSnapshot?) -> Double? {
        guard let snapshot else { return nil }
        if snapshot.bundleIdentifier == PlaybackSimulation.bundleIdentifier, let playing = PlaybackSimulation.current?.playingDuration {
            return playing
        }
        let system = snapshot.bundleIdentifier == PlaybackPlayer.appleMusic.bundleIdentifier
            ? MediaControlClient.appleMusicSystemDuration(forTrack: snapshot.trackKey) : nil
        return Self.applePlayingDuration(bundleID: snapshot.bundleIdentifier, scriptDuration: snapshot.duration,
                                         systemDuration: system)
    }

    /// Apple Music 实际在放的那一版的时长。AppleScript 报的是目录里立体声版的时长,系统媒体信息报的才是在放的那一版;
    /// 两者差在空间音频那个区间(`spatialDurationToleranceSecs`~`spatialDurationMaxSecs`)里时取系统的,否则就是快照里的。
    /// 只给认空间音频版、界面上的总时长(进度条、剩余时间、拖进度换算、Discord)用 —— 播放位置本来就是在放那一版的时间轴。
    /// 写给引擎的、挑录音变体的仍用快照里的:那个要跟目录、歌词时长对得上。纯函数,selftest 覆盖。
    public nonisolated static func applePlayingDuration(bundleID: String?, scriptDuration: Double?,
                                                        systemDuration: Double?) -> Double? {
        guard bundleID == PlaybackPlayer.appleMusic.bundleIdentifier, let system = systemDuration, system > 0,
              let script = scriptDuration, script > 0 else { return scriptDuration }
        let diff = abs(system - script)
        return diff > spatialDurationToleranceSecs && diff <= spatialDurationMaxSecs ? system : script
    }

    /// 时长(秒)换成毫秒整数;非有限、不大于 0、到了 `MediaControlSnapshot.endlessDurationSecs` 的(网络流报的 Int64 最大值)
    /// 都当没有时长,换算不溢出。纯函数,selftest 覆盖。
    public nonisolated static func durationMs(_ seconds: Double?) -> Int? {
        guard let seconds, seconds.isFinite, seconds > 0, seconds < MediaControlSnapshot.endlessDurationSecs else { return nil }
        return Int(seconds * 1000)
    }

    /// 挑同名不同录音变体(`~durN`)用的时长,口径跟引擎的 `lyricsDurationSecs` 一致:电台(整档节目的时长)、
    /// MV(视频比录音室版长)都当未知。纯函数,selftest 覆盖。
    public nonisolated static func lyricsLookupDuration(isRadio: Bool, isMusicVideo: Bool, bundleID: String?,
                                                        duration: Double?) -> Double? {
        if isRadio || isMusicVideo { return nil }
        if bundleID == PlaybackPlayer.qqMusic.bundleIdentifier, let duration, qqTrialLength.contains(duration) { return nil }
        return duration
    }

    /// QQ 音乐非会员试听报的时长范围:会员歌只放开头 60 秒,位置跟整首重合,引擎按整首解析(qqtrial.go),这边不按 60 秒
    /// 去挑时长变体,不然整段试听找不到条目、一直没词。跟引擎 qqtrial.go 的 qqTrialMinSecs / qqTrialMaxSecs 必须一起改。
    /// 见 02 章决策 205。
    public nonisolated static let qqTrialLength: ClosedRange<Double> = 59...61

    /// 界面专辑位显示的字:播放器报的专辑;没报时 YouTube Music 上登记的那张(用 Kaset 放的歌);都没有、又是 MV 时写
    /// `musicVideoLabel`(MV 不属于任何专辑,不留一块空白)。只画在界面上 —— 缓存 key、简介、链接一律仍用 `album`。
    /// 纯函数,selftest 覆盖。
    public nonisolated static func displayAlbum(album: String, youtubeMusicAlbum: String, isMusicVideo: Bool,
                                                musicVideoLabel: String) -> String {
        if !album.isEmpty { return album }
        if !youtubeMusicAlbum.isEmpty { return youtubeMusicAlbum }
        return isMusicVideo ? musicVideoLabel : ""
    }

    /// 给人看的专辑名(列表、筛选、详情、搜歌词预填……):播放器报的(键里那一段);没报时 YouTube Music 上登记的那张
    /// (用 Kaset 放的歌)。两样都没有才是空。查缓存、写回一律仍按键里的专辑,不能换成它。纯函数,selftest 覆盖。
    public nonisolated static func albumOrListed(album: String, youtubeMusicAlbum: String) -> String {
        album.isEmpty ? youtubeMusicAlbum : album
    }

    /// 这一拍之后「认成 MV 的那首」是哪首。按曲目记住、换歌作废:Apple Music 暂停时不走 JXA
    /// (`MediaControlClient.adaptedSnapshot`),快照里没有这一位;网页那一位要等探针,也不是每拍都有。
    /// `unmarkedMusicVideo`(快照明说不是 MV,见 `snapshotSaysNotMusicVideo`)当场作废。纯函数,selftest 覆盖。
    public nonisolated static func musicVideoTrackKey(previous: String?, currentKey: String, markedMusicVideo: Bool,
                                                      unmarkedMusicVideo: Bool = false) -> String? {
        if markedMusicVideo { return currentKey }
        if unmarkedMusicVideo { return nil }
        return previous == currentKey ? previous : nil
    }

    /// 快照明说这一首此刻不是 MV。只认 Spotify(系统报音频,`MediaControlClient.spotifyMusicVideoMark`)和 Pear Desktop(本机
    /// 接口报歌曲版,`PearDesktopAPI.Song.isMusicVideo`)那一位:同一首在视频、音频之间切,歌名歌手不变,不清就一直按 MV 处理。
    /// Apple Music 的 false 可能是读 `media kind` 失败,不算。纯函数,selftest 覆盖。
    public nonisolated static func snapshotSaysNotMusicVideo(_ snapshot: MediaControlSnapshot) -> Bool {
        snapshot.isMusicVideo == false && (snapshot.bundleIdentifier == PlaybackPlayer.spotify.bundleIdentifier
            || snapshot.bundleIdentifier == PlaybackPlayer.pearDesktop.bundleIdentifier)
    }

    /// 换歌 / 停播时清掉 MV 时间轴(偏移随下一次 applyOffsets 归零)。
    private func clearMusicVideoTimeline() {
        musicVideoTimeline = nil
        musicVideoLookupKey = nil
        musicVideoLookupBasis = nil
        musicVideoOffsetMs = 0
    }

    /// 上一次写 `np:lastTrackPlayedAt` 是哪首、什么时候(见 apply 里那一段的节流)。
    private var lastPlayedAtWrite: (key: String, at: Date) = ("", .distantPast)

    /// 测试播放(测试期开关开着、或歌手在测试曲名单里)不记成「上次在听」。租约在 `start()` 里后台读一次,
    /// `debug/scrobble-hold` 改完送进来(`scrobbleHoldChanged`)。见 12 章决策 102。停着的测试曲(`ScrobbleHold.ParkedTracks`)
    /// 存在 `parkedTestTracksDefaultsKey`,App 重启后接着认。
    private var lastTrackRecordGate = ScrobbleHold.RecordGate(
        parked: ScrobbleHold.ParkedTracks(json: UserDefaults.standard.string(forKey: LocalPlaybackSource.parkedTestTracksDefaultsKey)))
    public static let parkedTestTracksDefaultsKey = "np:lastTrackParkedTestTracks"

    /// 测试期开关的租约表改了(`debug/scrobble-hold` 写完调这里)。
    public func scrobbleHoldChanged(_ leases: [ScrobbleHold.Lease]) {
        lastTrackRecordGate.leasesChanged(leases)
    }

    /// 放掉 `bundle` 那个播放器停着的测试曲(`debug/scrobble-hold-parked?drop=`),改了就存。原来没记返回 false。
    @discardableResult
    public func dropParkedTestTrack(bundle: String) -> Bool {
        guard lastTrackRecordGate.dropParked(bundle: bundle) else { return false }
        UserDefaults.standard.set(lastTrackRecordGate.parked.json, forKey: Self.parkedTestTracksDefaultsKey)
        return true
    }

    /// 「上次在听」这一拍写进去之前的样子(见 apply 里 np:lastTrack* 那一段)。只留最近一次。
    private var lastTrackBeforeWrite: (key: String, title: String?, artist: String?, album: String?, player: String?,
                                       playedAt: Double?, persistedTitle: String?, persistedPlayer: String?)?

    /// 晚到的广告确认:这一首刚被记成「上次在听」,撤回成写之前的那首。
    private func revertLastTrackAfterAd(key: String) {
        guard let prev = lastTrackBeforeWrite, prev.key == key else { return }
        lastTrackBeforeWrite = nil
        let defaults = UserDefaults.standard
        for (k, v) in [("np:lastTrackTitle", prev.title), ("np:lastTrackArtist", prev.artist), ("np:lastTrackAlbum", prev.album),
                       ("np:lastTrackPlayerBundleID", prev.player)] {
            if let v { defaults.set(v, forKey: k) } else { defaults.removeObject(forKey: k) }
        }
        if let playedAt = prev.playedAt {
            defaults.set(playedAt, forKey: "np:lastTrackPlayedAt")
        } else {
            defaults.removeObject(forKey: "np:lastTrackPlayedAt")
        }
        lastPersistedTrackTitle = prev.persistedTitle
        lastPersistedTrackPlayerBundleID = prev.persistedPlayer
        logger.notice("spotify ad confirmed late; last-played track reverted")
    }

    /// 问 Spotify 这一条是什么,输出由 `SpotifyNotificationHint(classifyOutput:)` 读。
    private nonisolated static let spotifyClassifyScript = MusicPlaybackController.spotifyRunningGuard + #"""
        tell application "Spotify"
            set uri to (spotify url of current track) as text
            set tags to (name of current track) & linefeed & (artist of current track) & linefeed & (album of current track)
            return uri & linefeed & tags & linefeed & (spotify url of current track)
        end tell
        """#

    /// 问一次 `spotify url`,按 URI 类型处置这一条:广告 → 置「广告中」并撤回「上次在听」;播客单集、
    /// DJ 口播这类 → 按通知的格式补记一条给 `MediaControlClient`(它只认通知),再补查一次:单集照有声内容显示,别的当没在放。
    /// 歌 → 字段启发式先判成了广告的,补记成一条提示再补查一次,由 `apply()` 核对标签后收回「广告中」。
    /// 权威广告判据:AppleScript 的 `spotify url` 对广告返回 "spotify:ad:…"。每次换曲最多一次、后台异步,失败静默退回字段启发式。
    /// 结果回来时先核对还是不是同一首:广告只有二三十秒,晚到的 true 不能扣在下一首真歌头上。
    private func classifySpotifyViaAppleScript(forKey key: String, title: String?, artist: String?) {
        let album = lastSnapshot?.album ?? ""
        let noticeWhenAsked = spotifyNotificationHint
        Task.detached(priority: .utility) {
            guard let r = ProcessRunner.run(
                "/usr/bin/osascript",
                ["-e", Self.spotifyClassifyScript],
                timeout: MusicPlaybackController.appleScriptTimeout),
                r.succeeded, let answer = SpotifyNotificationHint(classifyOutput: r.stdoutText)
            else { return }
            let uri = answer.trackID
            let kind = answer.contentKind
            await MainActor.run { [weak self] in
                guard let self, self.lastSnapshot?.trackKey == key else { return }
                if kind == .music {
                    // 等结果的这段时间收到过新通知的,以通知为准:它可能说的已经是下一首。
                    guard self.isCurrentTrackAdBreak, self.spotifyNotificationHint == noticeWhenAsked,
                          answer.saysAd(title: title, artist: artist, album: album) == false else { return }
                    self.spotifyNotificationHint = answer
                    self.handlePlayerInfoChanged(freezeExtrapolation: false, stateSignal: false)
                    return
                }
                if kind == .ad {
                    if !self.isCurrentTrackAdBreak { self.isCurrentTrackAdBreak = true }
                    self.revertLastTrackAfterAd(key: key)
                    return
                }
                MediaControlClient.noteSpotifyNotice(
                    SpotifyNotificationHint(trackID: uri, name: title ?? "", artist: artist ?? "", album: album))
                self.handlePlayerInfoChanged(freezeExtrapolation: false, stateSignal: false)
            }
        }
    }

    /// 一次开播(换歌、单曲循环回到开头)补了多少:补了就记下来给重启后用,没补就作废盘上同一份锚点身份的旧记录。
    private func noteLateStartLead(_ lead: Double, anchorKey: String?) {
        guard let anchorKey, let bundle = lastSnapshot?.bundleIdentifier, Self.restoresLateStartLead.contains(bundle),
              lead > 0 || anchorKey == recordedLateStartAnchorKey else { return }
        pendingLateStartWrite = (bundle, anchorKey, lead)
    }

    // 调用方(apply())只在"这一轮确实在播放"时才会调用这个函数——暂停态不需要外推,
    // apply() 的 else 分支直接把 anchor 置 nil,不经过这里。
    //
    // 返回值除了外推出的秒数,还带一个 didReanchor:标记这次是不是真的发生了"不连续"
    // (换歌/刚恢复播放/第一次观察/真实 seek,即用了 reported 而不是 predicted)。
    // 调用方(apply())用这个标记判断"这次真的有必要重新构造 anchor 吗"——见那边注释。
    /// `isGroundTruthSeed`:这一笔读数是不是**探针直接问播放器要来的地面真值**(浏览器探针问网页 DOM、
    /// Spotify 探针问 AppleScript `player position`),而不是 MediaRemote 报的外推值。为真时走一条
    /// 专门的重锚路径,见函数体里地面真值那一支的注释。`anchorElapsedTime`:这拍快照的原始锚点 elapsedTime,只用来
    /// 给新量出的偏置记"对着哪个锚点量的"(biasSurvivesAnchor)。`streamRaw`:探针那一拍 MediaRemote 自己的
    /// 读数(snapshot.elapsedTime),偏置按它折,见地面真值分支。
    /// - gaplessLeadBundleID: 这一拍的播放器,仅当它 `carriesGaplessLead`(否则 nil)。自然切歌校正、
    ///   repeat-one 回绕重估与偏置的存续都只看它,不看 `tier`。
    /// - clockAction: Spotify 同曲换钟的处置(见 spotifyClockAction),只在同曲稳定播放那条路上生效。
    /// - restoredBias: App 重启后第一拍可接着用的偏置(见 restorablePlayerClockBias),只在换歌分支生效。
    private func resolvePositionSeconds(reported rawReported: Double, rate: Double, key: String, now: Date, tier: PositionSourceTier, gaplessLeadBundleID: String?, clockAction: SpotifyClockAction = .accept, restoredBias: Double? = nil, isGroundTruthSeed: Bool = false, groundTruthFromBrowser: Bool = false, anchorElapsedTime: Double? = nil, streamRaw: Double? = nil, anchorLagSeed: Double = 0, lateStartAnchorKey: String? = nil, restoredLateStartLead: Double? = nil, isFirstObservation: Bool = false, anchorSeenByStream: Bool = true) -> (seconds: Double, didReanchor: Bool) {
        // 锚点偏置(见 naturalAdvanceCorrection 一带的注释):同曲期间每笔读数相对真声恒定偏
        // bias(正=超前,负=落后),先扣掉再进入后续所有判断。raw 值只在三处直接用:换歌时的偏置
        // 估计、冻结检测的逐笔差分(常量偏置在差分里天然消掉,但语义上按原始值记)、
        // 以及真实 seek 之后的重新采信(Spotify 重打的新锚点是准的,偏置随之作废)。
        if gaplessLeadBundleID == nil, posReportedBiasSecs != 0, !posBiasHeldToAnchor {
            // 同 key 跨播放器接续(同一首歌从 Spotify 切到别的源)不触发换歌分支——偏置
            // 只对 Spotify 这类会领先的源有意义,源变了立即作废。
            setReportedBias(0, anchorElapsed: nil)
        }
        let reported = rawReported - posReportedBiasSecs
        // 冻结检测要用"上一轮的报告值",这里先算差值、再统一记录本轮值(defer 保证
        // 每条退出路径都记,包括下面的各个 early return)。探针那一笔**不记**:它不是
        // MediaRemote 流里的样本,记了会让下一拍的差分变成"探针值→流读数"的假倒退,
        // 恰好落进冻结守卫的"几乎没动"区间(Δ≈2s、间隔 2s 时差分≈0)。
        let reportedAdvance = rawReported - (posPrevReported ?? rawReported)
        defer { if !isGroundTruthSeed { posPrevReported = rawReported } }
        // seek 刚发出去的一小段时间里,播放器可能还没跳过去(或这份快照是 seek 之前抓的)。
        // 这种读数比目标位置更靠近旧位置,采信它就会把刚跳过去的进度条/歌词硬拽回原处。
        // 直接沿用当前外推值(等于"这一轮不更新位置"),等播放器状态跟上。
        // 只对同一首歌生效:seek 永远发生在曲内,换歌那一拍(拖到结尾触发自然切歌/
        // seek 后 1.2s 内恰好换歌)不能被整拍拒收——否则新曲第一拍被吞、apply() 末尾又
        // 已把 posTrackingKey 推进成新曲,换歌分支(含自然切歌校正)被永久跳过。
        if key == posTrackingKey,
           rejectsReadingAfterSeek(reported, now: now) {
            return (trackPosSeconds, false)
        }
        // 默认作废,只有下面几条"位置是连续的"路径把它放回来 —— 新增分支忘了放回来只会
        // 少学一次,忘了作废却会学进一个不是滞后的数。
        let anchorLagSampleWasValid = posAnchorLagSampleValid
        posAnchorLagSampleValid = false
        guard key == posTrackingKey, posWasPlaying, let prevWall = posPrevWall else {
            var resumeZeroAt: Date?
            var resumeAnchorWatch: ResumeAnchorWatch?
            if key != posTrackingKey {
                // 换歌:先判是不是 gapless 自然切歌——上一首(还在播)按墙钟连续外推已经
                // 走到结尾附近。是的话按连续性播种 + 量出锚点超前量;否则(手动点播/首次
                // 观察/别的播放器)原样采信这次读数、偏置清零。只对 carriesGaplessLead 的源启用:
                // Apple Music 的播放头本身就是真值,QQ/网易云的整秒地板会把偏置估计噪声化。
                var corrected: (seed: Double, bias: Double)?
                // 上一首在放、外推已经走到结尾附近(见 lxMusicNaturalStartLead)。判法同下面的自然切歌,但不看 carriesGaplessLead。
                let previousPlayedToEnd: Bool = {
                    guard posWasPlaying, let prevWall = posPrevWall, posPrevDurationSecs > 0 else { return false }
                    let overrun = trackPosSeconds + now.timeIntervalSince(prevWall) * (rate > 0 ? rate : 1) - posPrevDurationSecs
                    return abs(overrun) <= Self.naturalAdvanceWindowSecs
                }()
                // Spotify 自己的钟不走连续性估计,按起播方式给领先量(见 SpotifyStartKind)。
                let isSpotifyPlayerClock = gaplessLeadBundleID == PlaybackPlayer.spotify.bundleIdentifier
                    && anchorElapsedTime == nil
                var spotifyKind: SpotifyStartKind?
                var spotifyClockOverrun: Double?
                let recentWrap = spotifyRecentWrap
                spotifyRecentWrap = nil
                let plexampWrapAt = plexampRecentWrapAt
                plexampRecentWrapAt = nil
                var plexampFollowsWrap = false
                if isSpotifyPlayerClock, let wrap = recentWrap,
                   Self.spotifyRenameFollowsWrap(wrapAt: wrap.at, now: now, raw: rawReported) {
                    spotifyKind = wrap.kind
                    spotifyClockOverrun = wrap.clockOverrun
                    logger.notice("spotify rename after wrap: \(now.timeIntervalSince(wrap.at), format: .fixed(precision: 3))s later, keeping kind=\(wrap.kind.rawValue, privacy: .public)")
                } else if let wrapAt = plexampWrapAt, Self.plexampRenameFollowsWrap(wrapAt: wrapAt, now: now),
                          lastSnapshot?.bundleIdentifier == PlaybackPlayer.plexamp.bundleIdentifier,
                          posWasPlaying, let prevWall = posPrevWall {
                    // 自然连播:回绕那一拍已经按新歌的「进度 0」锚点量过超前量,这里接着那只钟走。
                    let seed = trackPosSeconds + now.timeIntervalSince(prevWall) * (rate > 0 ? rate : 1)
                    corrected = (seed, rawReported - seed)
                    plexampFollowsWrap = true
                    logger.notice("plexamp rename after wrap: \(now.timeIntervalSince(wrapAt), format: .fixed(precision: 3))s later, seed \(seed, format: .fixed(precision: 3))s")
                } else if let bundle = gaplessLeadBundleID, bundle == posPrevGaplessLeadBundleID,
                   posWasPlaying, let prevWall = posPrevWall,
                   posPrevDurationSecs > 0 {
                    let overrun = trackPosSeconds
                        + now.timeIntervalSince(prevWall) * (rate > 0 ? rate : 1)
                        - posPrevDurationSecs
                    if isSpotifyPlayerClock {
                        // 旧曲的钟 = 声音外推 + 旧曲偏置(此刻还没换成新曲的)。
                        let clockOverrun = overrun + posReportedBiasSecs
                        spotifyClockOverrun = clockOverrun
                        spotifyKind = Self.spotifyNaturalStartKind(
                            raw: rawReported, clockOverrun: clockOverrun,
                            previousWasAd: posPrevWasAdBreak)
                    } else {
                        corrected = Self.naturalAdvanceCorrection(reported: rawReported, overrun: overrun)
                    }
                    if !isSpotifyPlayerClock, corrected == nil, abs(overrun) <= Self.naturalAdvanceWindowSecs {
                        // 像自然切歌、估出来的偏置却不可信:多半是上一首的位置本身就偏了(重启 / 恢复后没扣
                        // 领先量),偏快顺着连播链往下传。留一行,排查时不用再从 stepMs 反推。
                        logger.notice("natural advance rejected: raw \(rawReported, format: .fixed(precision: 3)) overrun \(overrun, format: .fixed(precision: 3)) → bias \(rawReported - overrun, format: .fixed(precision: 3))")
                    }
                }
                // 学到过锚点滞后的播放器:用它,并让自然切歌那套让位(负=锚点落后真声)。
                // 播种值同样要补上 —— 开播那一笔原始读数是 0,而真声已经走了这么多。
                //
                // 谁优先不是随手定的:滞后量是播放器**自报真实位置**直接量出来的,自然切歌
                // 那套是拿"旧曲外推越过时长多少"间接推的,而旧曲外推本身就带着同一个滞后 ——
                // 估出来的会是「锚点**超前**」,方向相反、量级也不对。让它压在滞后补偿上面,等于用间接的错数盖掉直接量到的真数。
                let seedLag = anchorLagSeed
                let natural = seedLag > 0 ? nil : corrected
                // 日志要说的是"这一首最后按哪套播种的",不是"自然切歌估出了什么" —— 估出来
                // 却被让位时照打那行,排查的人会以为它生效了。
                if let natural {
                    logger.notice("natural advance: seed \(natural.seed, format: .fixed(precision: 3))s, anchor leads audio by \(natural.bias, format: .fixed(precision: 3))s (raw \(rawReported, format: .fixed(precision: 3)))")
                } else if seedLag > 0 {
                    // 让位与"压根没估出来"要分开写:拿一个哨兵值混着打,日志会说成"自然切歌估了
                    // −1.000 被让位",而那一刻它其实什么都没估。
                    if let corrected {
                        logger.notice("anchor lag seeded: \(seedLag, format: .fixed(precision: 3))s (raw \(rawReported, format: .fixed(precision: 3)), natural advance estimate \(corrected.bias, format: .fixed(precision: 3)) superseded)")
                    } else {
                        logger.notice("anchor lag seeded: \(seedLag, format: .fixed(precision: 3))s (raw \(rawReported, format: .fixed(precision: 3)))")
                    }
                }
                setReportedBias(natural?.bias ?? -seedLag, anchorElapsed: anchorElapsedTime,
                                heldToAnchor: natural == nil && seedLag > 0
                                    && Self.holdsAnchorLagSeed(bundleID: lastSnapshot?.bundleIdentifier))
                trackPosSeconds = natural?.seed ?? (rawReported + seedLag)
                let playingSince = posResumeEpisodeAt.map { now.timeIntervalSince($0) }
                // 开播晚到锚点的补量:当场从在放信号那一刻算得出就用它,并记下这份锚点身份待落盘;重启后在放信号到达
                // 时刻丢了、当场算 0 时,接上一个进程记的那份(见 restorableLateStartLead)。
                let liveLateLead = Self.lateStartAnchorLead(
                    bundleID: lastSnapshot?.bundleIdentifier,
                    client: MediaControlClient.reportingClient(forBundleID: lastSnapshot?.bundleIdentifier),
                    anchorElapsed: anchorElapsedTime, rawReported: rawReported, playingSince: playingSince)
                let missedLead = liveLateLead == 0 && restoredLateStartLead == nil
                    ? Self.missedSignalStartLead(
                        bundleID: lastSnapshot?.bundleIdentifier, anchorElapsed: anchorElapsedTime,
                        anchorRate: lastSnapshot?.playbackRate, playingSince: playingSince,
                        firstObservation: isFirstObservation, anchorSeenByStream: anchorSeenByStream)
                    : 0
                let lateLead: Double
                var lateLeadFromRestore = false
                if liveLateLead == 0, let restoredLateStartLead {
                    lateLead = restoredLateStartLead
                    lateLeadFromRestore = true
                } else {
                    lateLead = liveLateLead + missedLead
                    noteLateStartLead(lateLead, anchorKey: lateStartAnchorKey)
                }
                let startLead = Self.qqLateZeroAnchorLead(
                    bundleID: qqMacQuirkBundleID, anchorElapsed: anchorElapsedTime, rawReported: rawReported,
                    resumeSignalAge: playingSince)
                    + lateLead
                    + Self.lxMusicNaturalStartLead(
                        bundleID: lastSnapshot?.bundleIdentifier, anchorElapsed: anchorElapsedTime, rawReported: rawReported,
                        playingSince: playingSince, previousPlayedToEnd: previousPlayedToEnd)
                    + Self.lxMusicSteadySwitchLead(
                        bundleID: lastSnapshot?.bundleIdentifier, anchorElapsed: anchorElapsedTime, rawReported: rawReported,
                        playingSince: playingSince, previousPlayedToEnd: previousPlayedToEnd,
                        firstObservation: isFirstObservation, anchorSeenByStream: anchorSeenByStream)
                    + Self.plexampFreshStartLead(
                        bundleID: lastSnapshot?.bundleIdentifier, anchorElapsed: anchorElapsedTime,
                        previousPlayedToEnd: previousPlayedToEnd || plexampFollowsWrap,
                        electron: lastSnapshot?.bundleIdentifier == PlaybackPlayer.plexamp.bundleIdentifier
                            && PlexampPlayerAPI.isElectronBuild(pid: lastSnapshot?.processIdentifier),
                        direct: PlexampSkipStart.isDirect(title: lastSnapshot?.title, artist: lastSnapshot?.artist, album: lastSnapshot?.album))
                if let bundle = lastSnapshot?.bundleIdentifier,
                   bundle == PlaybackPlayer.qqMusic.bundleIdentifier || Self.lateStartAnchorPlayers.contains(bundle)
                    || bundle == PlaybackPlayer.plexamp.bundleIdentifier {
                    logger.notice("start anchor: raw=\(rawReported, format: .fixed(precision: 3)) anchorElapsed=\(anchorElapsedTime ?? -1, format: .fixed(precision: 3)) playingSince=\(playingSince ?? -1, format: .fixed(precision: 3))s previousPlayedToEnd=\(previousPlayedToEnd) lead=\(startLead, format: .fixed(precision: 3)) missed=\(missedLead, format: .fixed(precision: 3))")
                }
                trackPosSeconds += startLead
                if startLead != 0, lastSnapshot?.bundleIdentifier == PlaybackPlayer.lxMusic.bundleIdentifier
                    || lastSnapshot?.bundleIdentifier == PlaybackPlayer.plexamp.bundleIdentifier {
                    // 补上的这一截折进偏置,伺服不拿锚点外推把它拉回去。见 02 章决策 129。
                    setReportedBias(posReportedBiasSecs - startLead, anchorElapsed: anchorElapsedTime, heldToAnchor: true)
                } else if startLead != 0, lateLeadFromRestore || missedLead != 0,
                          let bundle = lastSnapshot?.bundleIdentifier, Self.restoresLateStartLead.contains(bundle) {
                    // 漏了在放信号按平时晚多少补的(见 missedSignalStartLead)、重启后用读回那份补量:同样折进偏置,扛过重启后播放器再次重发的同一份滞后锚点,
                    // 伺服不把它拉回去。当场从在放信号算得的那一支(live)不走这里。见 02 章决策 451。
                    setReportedBias(posReportedBiasSecs - startLead, anchorElapsed: anchorElapsedTime, heldToAnchor: true)
                }
                if natural == nil, seedLag == 0, let restoredBias {
                    // App 重启后的第一拍,接着用上一个进程给这首歌量的偏置(见 restorablePlayerClockBias)。
                    logger.notice("anchor bias restored after relaunch: \(restoredBias, format: .fixed(precision: 3))s (raw \(rawReported, format: .fixed(precision: 3)))")
                    setReportedBias(restoredBias, anchorElapsed: nil)
                    trackPosSeconds = rawReported - restoredBias
                } else if isSpotifyPlayerClock {
                    // 上一拍不在播(首次观察 / 暂停中换了歌)时不知道怎么起播的:按 fresh 给,但不学。
                    let kind = spotifyKind ?? .fresh
                    let lead = spotifyStartLead(kind)
                    // 带上旧曲的钟越界量:判没判成预载(isPreloadedGaplessStart)靠它核。
                    let overrunNote = spotifyClockOverrun.map { String(format: ", old clock overrun %.3f", $0) } ?? ""
                    logger.notice("spotify start lead: kind=\(kind.rawValue, privacy: .public)\(spotifyKind == nil ? " (unknown start)" : "", privacy: .public) lead \(lead, format: .fixed(precision: 3))s (raw \(rawReported, format: .fixed(precision: 3))\(overrunNote, privacy: .public))")
                    setReportedBias(lead, anchorElapsed: nil, startKind: spotifyKind)
                    trackPosSeconds = rawReported - lead
                }
                // 自然切歌接手的那一首不采样(两套补偿会互相学);剩下的只认真·开播。
                posAnchorLagSampleValid = natural == nil && rawReported <= Self.anchorLagFreshStartMaxSecs
                    && Self.anchorLagSeedFitsAnchor(anchorElapsed: anchorElapsedTime, bundleID: lastSnapshot?.bundleIdentifier)
            } else {
                // 刚从暂停恢复播放 / 首次观察(同曲)。这一笔读数在暂停期间被 elapsedTimeNow
                // 空转污染过,不能原样采信 —— 削掉"不可能发生的前跳",见 resumeSeedSeconds。
                // 读数不会超前声音的播放器原样采信(resumeReadingNeverLeads)。
                let freshSignalAge = Self.freshResumeSignalAge(signalAt: posStateSignalAt, now: now)
                // 「恢复播放」那种信号晚于这次暂停:看到恢复晚了也拿它当上界、不封顶(见 resumeSignalAge)。
                let resumeSignalAge = Self.resumeSignalAge(resumeSignalAt: posResumeSignalAt, now: now)
                let sinceSignal = resumeSignalAge ?? freshSignalAge ?? Self.resumeMaxForwardCapSecs
                // 冷启动还在等设备转起来:还没出声,先停在暂停位置,转起来再按 lxMusicColdStartPosition 重算。
                let awaitingAudio = coldStartWaitsForOutputDevice(bundleID: lastSnapshot?.bundleIdentifier) && !lxOpenAPIActive
                    && lxColdStart.map { $0.audioAt == nil } ?? false
                // 洛雪开放 API 推的是它音频元素的进度,恢复时声音没走起来它也停着,跟 Kaset 一样原样采信。
                // Spotify 遥控别的设备时也采信读数:恢复通知本身晚到约一秒,拿它算起点会晚这么多(见 02 章决策 394)。
                trackPosSeconds = Self.resumeReadingNeverLeads(
                    bundleID: lastSnapshot?.bundleIdentifier,
                    client: MediaControlClient.reportingClient(forBundleID: lastSnapshot?.bundleIdentifier)) || lxOpenAPIActive || spotifyRemote.isRemote
                    ? reported
                    : Self.resumeSeedSeconds(
                        reported: reported,
                        frozen: pausedPositionMs.map { Double($0) / 1000 },
                        maxForwardSecs: awaitingAudio
                            ? 0 : sinceSignal - Self.resumeAudioLagSecs(bundleID: qqMacQuirkBundleID),
                        capSecs: resumeSignalAge == nil ? Self.resumeMaxForwardCapSecs : .infinity)
                let frozen = pausedPositionMs.map { Double($0) / 1000 }
                posAnchorLagSampleValid = Self.resumeContinuesStartAnchor(bundleID: qqMacQuirkBundleID, frozen: frozen)
                if let frozen, Self.resumeDropsToTrackStart(bundleID: qqMacQuirkBundleID, frozen: frozen, reported: reported) {
                    logger.notice("resume to track start: frozen=\(frozen, format: .fixed(precision: 3)) reported=\(reported, format: .fixed(precision: 3)), keeping the paused position until the title changes")
                    trackPosSeconds = Self.resumeHoldSeed(bundleID: lastSnapshot?.bundleIdentifier, frozen: frozen,
                                                          sinceSignal: sinceSignal)
                    resumeZeroAt = now
                }
                if pausedPositionMs != nil {
                    resumeAnchorWatch = Self.resumeAnchorWatchStart(bundleID: lastSnapshot?.bundleIdentifier,
                                                                    anchorElapsed: anchorElapsedTime, now: now)
                }
                // Spotify 自己的钟恢复播放后重新领先(见 resumeLead):差值折进偏置,屏上从播种值接着走。
                if gaplessLeadBundleID != nil, !spotifyRemote.isRemote, anchorElapsedTime == nil, resumeSignalAge != nil || freshSignalAge != nil,
                   pausedPositionMs != nil,
                   let lead = Self.resumeLead(raw: rawReported, seed: trackPosSeconds) {
                    logger.notice("resume lead: seed \(self.trackPosSeconds, format: .fixed(precision: 3))s, player clock leads audio by \(lead, format: .fixed(precision: 3))s (raw \(rawReported, format: .fixed(precision: 3)))")
                    setReportedBias(lead, anchorElapsed: nil)
                }
            }
            posErrEMA = 0
            // 换歌 / 恢复播放:上一段的「晚锚点已确认过」记录作废(见 posLateAnchorProbedElapsed)。
            posLateAnchorProbedElapsed = nil
            posTrackEndZeroSince = nil
            posResumeZeroSince = resumeZeroAt
            posResumeAnchorWatch = resumeAnchorWatch
            noteTickAnchorSettle(anchorElapsed: anchorElapsedTime, now: now)
            return (trackPosSeconds, true)
        }
        let gap = now.timeIntervalSince(prevWall)
        let predicted = trackPosSeconds + gap * rate
        switch clockAction {
        case .accept:
            break
        case .hold:
            trackPosSeconds = predicted
            return (trackPosSeconds, false)
        case .switchClock:
            logger.notice("spotify clock switch: raw=\(rawReported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)) bias=\(self.posReportedBiasSecs, format: .fixed(precision: 3)) toPlayerClock=\(anchorElapsedTime == nil)")
            setReportedBias(0, anchorElapsed: nil)
            trackPosSeconds = rawReported
            posErrEMA = 0
            return (trackPosSeconds, true)
        }
        // Lyrimuse 自己发的跳转:读到播放器回的跳转帧就按它对齐一次(见 ownSeekFrame)。
        if let watch = posOwnSeekWatch {
            if now.timeIntervalSince(watch.sentAt) > Self.ownSeekFrameWindowSecs {
                posOwnSeekWatch = nil
            } else if Self.isOwnSeekFrame(anchorElapsed: anchorElapsedTime, target: watch.target,
                                          preSeekAnchor: watch.preSeekAnchor) {
                posOwnSeekWatch = nil
                logger.notice("own seek frame: reported=\(reported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)) lead=\(watch.frame.leadSecs, format: .fixed(precision: 3)) sinceSeek=\(now.timeIntervalSince(watch.sentAt), format: .fixed(precision: 3))")
                trackPosSeconds = reported - watch.frame.leadSecs
                posErrEMA = 0
                return (trackPosSeconds, true)
            }
        }
        // 探针的一次性地面真值:不走 EMA,超过门槛直接重锚。
        //
        // 这条必须有,否则这个纠偏几乎永远不会生效:它是"每首歌一次"的样本,而 `servoDecision` 对 noisyFloored 是 alpha 0.3 /
        // 门槛 1.0,单个样本最多把 EMA 推到 `0.3 × 误差`,要误差超过 3.33 秒才可能触发;这档常见的真实偏差只有 0.7~0.9 秒。
        //
        // 一次性直接采信跟 `BrowserPositionProbe` 类头注那条"不持续覆盖"不冲突:那条防的是每 ~0.9 秒拿一份整秒读数覆盖一次连续
        // 外推、造成周期性回退;这里每首歌只发生一次,采信完立刻把稳态精度交还给连续外推。
        //
        // 位置有讲究,排在冻结守卫之前:探针这一笔不是流里的样本,冻结 / 回绕 / seek 三条守卫对它都是误判。尤其 seek 分支:差超过
        // 2s 时把它当"用户拖动"采信后顺手清偏置,下一拍流读数又差回 2s、再被当成一次拖动重锚回去,纠偏活不过一拍。它仍必须排在
        // 前向棘轮之前:浏览器探针值做过去地板补偿(`flooredMidpointBiasSecs`),不再满足棘轮赖以成立的"reported ≤ 真实位置"。
        //
        // Spotify(cleanExtrapolated)要把量到的差折进偏置,不能只重锚一次:Spotify 给歌曲发 now-playing 常晚 ~2s 而 elapsedTime
        // 仍是 0,之后整首歌 MediaRemote 的每笔读数都从这个晚打的锚点外推、恒定落后 ~2s。只重锚一次的话,下一拍起流读数与外推差回
        // ~2s:差 >2s 走 seek 分支当场拽回,差 <2s 三拍 EMA 拽回(限幅 ±0.75、门槛 0.4),暂停时又落后将近 2 秒而伺服认为一切正常。
        // 把 Δ 折进 posReportedBiasSecs(负值=锚点落后)之后,后续每笔读数先加回这段差,与重锚后的外推一致,伺服才不会再"纠正"
        // 回去。探针值本身在 Spotify 的钟域里,与流读数同源,先扣同一个旧偏置再比是对的(gapless 时它同样超前真声 ~0.9s,见
        // SpotifyPositionProbe 头注)。偏置归属这一拍的锚点(biasSurvivesAnchor):暂停 / 拖动后 Spotify 重发的锚点是准的,偏置随之作废。
        if isGroundTruthSeed {
            // 网页探针的精确读数是页面自己的钟,不在流读数的钟域里,不扣流的旧偏置。
            let truth = groundTruthFromBrowser ? rawReported : reported
            let delta = truth - predicted
            let tolerance = groundTruthFromBrowser
                ? BrowserPositionProbe.preciseSnapToleranceSecs : Self.groundTruthSnapToleranceSecs
            guard abs(delta) > tolerance else {
                // 差在门槛内:探针与流一致,这一笔什么都不改。noisyFloored 继续往下走(棘轮 / EMA 照常吃这一笔);
                // cleanExtrapolated 直接沿用外推。
                if tier == .cleanExtrapolated {
                    trackPosSeconds = predicted
                    return (trackPosSeconds, false)
                }
                return resolveSteadyState(reported: reported, predicted: predicted, key: key, tier: tier)
            }
            if tier == .cleanExtrapolated, let streamRaw {
                // 偏置 = 这一拍流读数 − 探针值,不是 predicted − 探针值:开播半秒 Spotify 可能把锚点从 0 改发成 2.4 左右,流读数已跟着
                // 新锚点、我们的外推还在旧锚点上,按 predicted 折会把这段差也折进去,流读数再扣它就超前真声。偏置的定义是"流读数相对
                // 真声偏多少",量它就得拿流读数本身当被减数;我们自己的外推只决定"这一下要不要重锚"。
                // 不设上限:探针已经两次采样验过钟在走(SpotifyPositionProbe.clockIsRunning),而流那边倒是会差出 60~110 秒(Spotify
                // 把开播那份 now-playing 带着新时间戳晚发,决策 29),上限取 6s 会恰好把这类真纠偏挡掉。
                setReportedBias(
                    Self.probeMeasuredBias(streamRaw: streamRaw, probeRaw: rawReported),
                    anchorElapsed: anchorElapsedTime, fromProbe: !groundTruthFromBrowser,
                    fromBrowserProbe: groundTruthFromBrowser)
            }
            logger.notice("browser probe reanchor: reported=\(truth, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)) delta=\(delta, format: .fixed(precision: 3)) bias=\(self.posReportedBiasSecs, format: .fixed(precision: 3)) precise=\(groundTruthFromBrowser)")
            trackPosSeconds = truth
            posErrEMA = 0
            return (trackPosSeconds, true)
        }
        // 冻结守卫(必须在 seek 分支**之前**):冻结的读数越冻越落后,几秒
        // 后就会超过 2s 的 seek 容差 —— 放到 seek 分支后面的话,位置会被"重锚"回冻结值,
        // 歌尾歌词整段倒回去。命中时维持墙钟外推、不喂 EMA;解冻那一拍报告值大步前跳,
        // 自然落进 seek 分支瞬间追上。判据与边界见 isFrozenReport 注释。
        if Self.isFrozenReport(reportedAdvance: reportedAdvance, gap: gap, rate: rate, tier: tier) {
            trackPosSeconds = predicted
            posAnchorLagSampleValid = anchorLagSampleWasValid
            return (trackPosSeconds, false)
        }
        // 单曲循环(repeat-one)的 gapless 回绕:key 不变、走不到换歌分支,但与跨曲自然
        // 切歌是同一机制(引擎驱动的自然过渡,新锚点先于真声打好)——不识别的话会落进
        // 下面的 seek 分支把量准的偏置清掉,循环第 2 遍起整曲回到偏快(对抗
        // 审查抓出)。签名=外推已到曲尾窗口、且按"回绕真值=越界量"估出的偏置落在可信
        // 区间(稳定播放到曲尾时 raw 是大值,估出的偏置≈整曲时长,天然不命中;向后拖到
        // 曲首的误判面与"手动跳歌落窗"同级,伤害同被 2.5s 上限钉死且方向偏慢)。
        let isSpotifyPlayerClock = gaplessLeadBundleID == PlaybackPlayer.spotify.bundleIdentifier
            && anchorElapsedTime == nil
        // Spotify 自己的钟:回绕同样按起播方式给领先量(见 SpotifyStartKind),签名 = 读数回到曲首、外推在曲尾附近。
        if isSpotifyPlayerClock, posPrevDurationSecs > 0,
           rawReported < Self.naturalAdvanceWindowSecs,
           abs(predicted - posPrevDurationSecs) <= Self.naturalAdvanceWindowSecs {
            let clockOverrun = predicted + posReportedBiasSecs - posPrevDurationSecs
            let kind: SpotifyStartKind = Self.isPreloadedGaplessStart(raw: rawReported, clockOverrun: clockOverrun) ? .gapless : .fresh
            let lead = spotifyStartLead(kind)
            logger.notice("repeat-one wrap: spotify start lead kind=\(kind.rawValue, privacy: .public) lead \(lead, format: .fixed(precision: 3))s (raw \(rawReported, format: .fixed(precision: 3)), old clock overrun \(clockOverrun, format: .fixed(precision: 3)))")
            spotifyRecentWrap = (now, kind, clockOverrun)
            setReportedBias(lead, anchorElapsed: nil, startKind: kind)
            trackPosSeconds = rawReported - lead
            posErrEMA = 0
            return (trackPosSeconds, true)
        }
        if !isSpotifyPlayerClock, gaplessLeadBundleID != nil, posPrevDurationSecs > 0,
           let corr = Self.naturalAdvanceCorrection(reported: rawReported, overrun: predicted - posPrevDurationSecs) {
            logger.notice("repeat-one wrap: seed \(corr.seed, format: .fixed(precision: 3))s, anchor leads audio by \(corr.bias, format: .fixed(precision: 3))s (raw \(rawReported, format: .fixed(precision: 3)))")
            if lastSnapshot?.bundleIdentifier == PlaybackPlayer.plexamp.bundleIdentifier { plexampRecentWrapAt = now }
            setReportedBias(corr.bias, anchorElapsed: anchorElapsedTime)
            trackPosSeconds = corr.seed
            posErrEMA = 0
            return (trackPosSeconds, true)
        }
        // 单曲循环回到开头、开播锚点照样晚的播放器:按开播那样补学到的滞后、跟这份锚点保持(见 seedsAnchorLagOnLoopRestart)。
        // 排在 seek 分支之前,不然这一跳被当成拖动、原样采信晚锚点。刚恢复播放、没撤会话就回到开头的按这一次的越界量补
        // (loopRestartFollowsResume、loopRestartFollowsSessionDrop)。
        if anchorLagSeed > 0, Self.seedsAnchorLagOnLoopRestart(bundleID: lastSnapshot?.bundleIdentifier),
           Self.isLoopRestartAnchor(anchorElapsed: anchorElapsedTime, reported: reported, predicted: predicted,
                                    duration: posPrevDurationSecs),
           Self.loopRestartMatchesPlayMode(bundleID: lastSnapshot?.bundleIdentifier, mode: env.anyListenPlayMode()) {
            let afterResume = Self.loopRestartFollowsResume(resumedAt: posLastResumeAt, now: now)
                && !Self.loopRestartFollowsSessionDrop(bundleID: lastSnapshot?.bundleIdentifier, gapHoldEnd: env.latestGapHoldEnd(), now: now)
            let seed = afterResume
                ? Self.loopRestartOverrunLag(predicted: predicted, reported: rawReported, duration: posPrevDurationSecs)
                : anchorLagSeed
            logger.notice("repeat-one wrap: anchor lag seeded \(seed, format: .fixed(precision: 3))s (raw \(rawReported, format: .fixed(precision: 3)), predicted \(predicted, format: .fixed(precision: 3)), afterResume=\(afterResume), learned \(anchorLagSeed, format: .fixed(precision: 3)))")
            setReportedBias(-seed, anchorElapsed: anchorElapsedTime,
                            heldToAnchor: Self.holdsAnchorLagSeed(bundleID: lastSnapshot?.bundleIdentifier))
            trackPosSeconds = rawReported + seed
            posErrEMA = 0
            posAnchorLagSampleValid = true
            noteTickAnchorSettle(anchorElapsed: anchorElapsedTime, now: now)
            return (trackPosSeconds, true)
        }
        // Spotify 自己的钟在歌尾会停住或往回退:这一段照外推走,见 inPlayerClockTail。排在 seek 分支之前 ——
        // 停住的读数加上偏置,几拍就够得着 2s 容差,会被当成一次往回拖。只对会领先的源(Spotify)开。
        if gaplessLeadBundleID != nil,
           Self.inPlayerClockTail(predicted: predicted, raw: rawReported, duration: posPrevDurationSecs, anchorElapsedTime: anchorElapsedTime) {
            trackPosSeconds = predicted
            return (trackPosSeconds, false)
        }
        // QQ 自然放完、换歌名之前那几拍:按住旧歌的位置,见 holdsTrackEndZero。
        if Self.holdsTrackEndZero(bundleID: qqMacQuirkBundleID, reported: reported, predicted: predicted,
                                  duration: posPrevDurationSecs) {
            let since = posTrackEndZeroSince ?? now
            if posTrackEndZeroSince == nil {
                posTrackEndZeroSince = now
                logger.notice("track end zero: reported=\(reported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)) duration=\(self.posPrevDurationSecs, format: .fixed(precision: 3)), holding the old position until the title changes")
            }
            if now.timeIntervalSince(since) < Self.trackEndZeroHoldSecs {
                trackPosSeconds = min(predicted, posPrevDurationSecs)
                return (trackPosSeconds, false)
            }
            logger.notice("track end zero: still the same track after \(now.timeIntervalSince(since), format: .fixed(precision: 2))s, treating it as a restart")
        }
        posTrackEndZeroSince = nil
        // 单曲循环回到开头、锚点比在放信号晚到的播放器:从在放信号起算(见 startsLoopRestartAtPlayingSignal)。排在拖动分支之前,
        // 不然这一跳原样采信晚锚点(QQ 报 1 的还按拖动补半秒)。
        if Self.startsLoopRestartAtPlayingSignal(bundleID: lastSnapshot?.bundleIdentifier),
           Self.isLoopRestartAnchor(anchorElapsed: anchorElapsedTime, reported: rawReported, predicted: predicted,
                                    duration: posPrevDurationSecs,
                                    maxAnchorElapsed: Self.loopRestartAnchorMaxElapsed(bundleID: lastSnapshot?.bundleIdentifier)),
           let lead = Self.loopRestartStartLead(rawReported: rawReported,
                                                playingSince: posResumeEpisodeAt.map { now.timeIntervalSince($0) }) {
            logger.notice("repeat-one wrap: start at the playing signal, lead \(lead, format: .fixed(precision: 3))s (raw \(rawReported, format: .fixed(precision: 3)), anchorElapsed \(anchorElapsedTime ?? -1, format: .fixed(precision: 3)), predicted \(predicted, format: .fixed(precision: 3)))")
            setReportedBias(0, anchorElapsed: nil)
            trackPosSeconds = rawReported + lead
            noteLateStartLead(lead, anchorKey: lateStartAnchorKey)
            posErrEMA = 0
            noteTickAnchorSettle(anchorElapsed: anchorElapsedTime, now: now)
            return (trackPosSeconds, true)
        }
        // QQ 恢复播放时读数掉回开头的那一段:接着按暂停位置走,见 resumeDropsToTrackStart。
        // Reamp 进度条说明这次恢复其实是重新打开从头放:按恢复信号至今重锚,不等它报开头锚点、也不等按住到点。
        if posRestartFromBar {
            posRestartFromBar = false
            posResumeZeroSince = nil
            if let sinceResume = posResumeEpisodeAt.map({ now.timeIntervalSince($0) }) {
                let restart = Self.restartFromBarPosition(bundleID: lastSnapshot?.bundleIdentifier,
                                                          reported: rawReported, sinceResume: sinceResume)
                logger.notice("restart from top: progress bar at the top, reported=\(rawReported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)), starting at \(restart, format: .fixed(precision: 3))")
                setReportedBias(0, anchorElapsed: nil)
                trackPosSeconds = restart
                posErrEMA = 0
                noteTickAnchorSettle(anchorElapsed: anchorElapsedTime, now: now)
                return (trackPosSeconds, true)
            }
        }
        if let since = posResumeZeroSince {
            if now.timeIntervalSince(since) < Self.resumeZeroHoldSecs(bundleID: lastSnapshot?.bundleIdentifier),
               reported <= Self.trackEndZeroMaxReportedSecs + 1 {
                trackPosSeconds = predicted
                return (trackPosSeconds, false)
            }
            posResumeZeroSince = nil
        }
        if abs(reported - predicted) > Self.seekJumpToleranceSecs,
           let restart = Self.restartFromTopPosition(
               bundleID: lastSnapshot?.bundleIdentifier, reported: rawReported,
               sinceResume: posResumeEpisodeAt.map { now.timeIntervalSince($0) },
               sinceWatchStart: posResumeAnchorWatch.map { now.timeIntervalSince($0.resumedAt) }) {
            logger.notice("restart from top: reported=\(rawReported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)), starting from the resume signal at \(restart, format: .fixed(precision: 3))")
            setReportedBias(0, anchorElapsed: nil)
            trackPosSeconds = restart
            posErrEMA = 0
            noteTickAnchorSettle(anchorElapsed: anchorElapsedTime, now: now)
            return (trackPosSeconds, true)
        }
        if abs(reported - predicted) > Self.seekJumpToleranceSecs {
            // 真实 seek/跳变:直接重锚到这次读数。seek 时 Spotify 会重打锚点,重打后的
            // 锚点与真声对齐(与手动点播同一性质),自然切歌偏置随之作废——清零并改信
            // 原始读数,否则整首歌会反向偏慢一个旧偏置。
            //
            // 已知边界(单源本质歧义,不修):偏置在位时,
            // 用户在 Spotify 自己界面里**小幅**拖动(幅度 < 偏置+2s ≈ 3s)——重打后的
            // 锚点是准的,但扣着旧偏置的读数跳变量 |d−bias| 不过 2s 门槛,进不来这个
            // 分支,伺服会把该曲余下部分收敛到"真声−偏置"(恒慢 ~0.9s)。单凭
            // elapsedTimeNow 分不出"带偏置的锚点没动"和"准锚点+拖了≈偏置":拖动
            // ≥3s(绝大多数)正常进此分支纠正,换歌即自愈。
            setReportedBias(0, anchorElapsed: nil)
            let midpoint = Self.flooredSeekMidpoint(bundleID: qqMacQuirkBundleID, anchorElapsedTime: anchorElapsedTime)
            if midpoint > 0 {
                logger.notice("floored seek anchor: raw=\(rawReported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)) anchorElapsed=\(anchorElapsedTime ?? -1, format: .fixed(precision: 3)), adding \(midpoint, format: .fixed(precision: 2))s")
            }
            trackPosSeconds = rawReported + midpoint
            posErrEMA = 0
            noteTickAnchorSettle(anchorElapsed: anchorElapsedTime, now: now)
            if isSpotifyPlayerClock {
                // Spotify 自己的钟:拖动之后同样先于出声跑一截(见 SpotifyStartKind.seek);
                // 跳回开头且刚收到过「从头播放」的通知的是重新起播,按 fresh(见 spotifyJumpKind)。
                let kind = Self.spotifyJumpKind(
                    raw: rawReported, playingFromStartNoticeAt: spotifyPlayingFromStartNoticeAt, now: now)
                let lead = spotifyStartLead(kind)
                // 带上从头播放的通知是多久前到的:分没分出重新起播(spotifyJumpKind)靠它核。
                let noticeNote = spotifyPlayingFromStartNoticeAt.map {
                    String(format: ", restart notice %.3fs ago", now.timeIntervalSince($0))
                } ?? ", no restart notice"
                logger.notice("spotify start lead: kind=\(kind.rawValue, privacy: .public) lead \(lead, format: .fixed(precision: 3))s (raw \(rawReported, format: .fixed(precision: 3))\(noticeNote, privacy: .public))")
                setReportedBias(lead, anchorElapsed: nil, startKind: kind)
                trackPosSeconds = rawReported - lead
            }
            // Spotify 原生:先照单全收,再问一次 Spotify 的钟确认这个新锚点是真的(
            // 见 SpotifyPositionProbe.requestConfirmation)。真拖动探针与新锚点一致、什么都不改;
            // Spotify 把开播那份 now-playing 带着新时间戳晚发(播到 60s 时来一个 0.367)那种假锚点,
            // 探针 ~1s 后把位置纠回去、差折进偏置。只对 cleanExtrapolated:探针本来就只对它开。
            if tier == .cleanExtrapolated {
                env.spotifyProbeRequestConfirmation(key)
            }
            return (trackPosSeconds, true)
        }
        // Spotify 自己的钟开播头几秒还没走起来(加载中,实测首笔 0.001、1.3s 后才到 0.087):我们按起播领先量
        // 播的种已经往前外推,读数反而落在后面。这不是"钟对齐了",是钟起步晚了 —— 跟着钟重新对准,偏置保留。
        // 必须排在 playerClockResynced 之前,否则会被当成对齐、连偏置一起清掉。
        if isSpotifyPlayerClock, posReportedBiasSecs > 0,
           Self.playerClockStartedLate(raw: rawReported, reported: reported, predicted: predicted) {
            logger.notice("player clock started late: reported=\(reported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)) raw=\(rawReported, format: .fixed(precision: 3)) bias=\(self.posReportedBiasSecs, format: .fixed(precision: 3))")
            trackPosSeconds = reported
            posErrEMA = 0
            // 偏置文件里那一份的位置已经对不上了,下一拍按新位置重写(重启后接回时靠它核连续性)。
            lastPublishedBias = nil
            return (trackPosSeconds, true)
        }
        // 读的是 Spotify 自己的钟、偏置在位,读数退回了约一个偏置量:钟已对回出声位置(没看到的暂停 /
        // 往回小拖),见 playerClockResynced。必须排在伺服之前 —— precise 档一拍就会吸附到"慢一个偏置"的值上。
        if Self.playerClockResynced(error: reported - predicted, bias: posReportedBiasSecs, anchorElapsedTime: anchorElapsedTime),
           Self.resyncKeepsOwnSeekBias(startKind: posBiasStartKind, sinceSeek: lastSeekAt.map { now.timeIntervalSince($0) }) {
            // Lyrimuse 自己发的跳转:Spotify 的钟退回出声位置后仍领先出声 ownSeek 那一档,偏置留着,按扣过的读数对齐。
            logger.notice("player clock resync after own seek: reported=\(reported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)) raw=\(rawReported, format: .fixed(precision: 3)) bias=\(self.posReportedBiasSecs, format: .fixed(precision: 3)) kept")
            trackPosSeconds = reported
            posErrEMA = 0
            lastPublishedBias = nil
            return (trackPosSeconds, true)
        }
        if Self.playerClockResynced(error: reported - predicted, bias: posReportedBiasSecs, anchorElapsedTime: anchorElapsedTime) {
            logger.notice("player clock resync: reported=\(reported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)) raw=\(rawReported, format: .fixed(precision: 3)) bias=\(self.posReportedBiasSecs, format: .fixed(precision: 3))")
            setReportedBias(0, anchorElapsed: nil)
            trackPosSeconds = rawReported
            posErrEMA = 0
            return (trackPosSeconds, true)
        }
        // 跳变够不着 seek 容差、但读数相对外推**向后**退了半秒以上:Spotify 中途重发的晚锚点
        // 长这个样子,机制与取值见 shouldProbeLateAnchor。只问探针,位置照旧往下走伺服。
        if Self.shouldProbeLateAnchor(reported: reported, predicted: predicted, tier: tier,
                                      bundleID: lastSnapshot?.bundleIdentifier),
           !MediaControlMicros.sameSeconds(anchorElapsedTime, posLateAnchorProbedElapsed) {
            posLateAnchorProbedElapsed = anchorElapsedTime
            logger.notice("late anchor suspected: reported=\(reported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)) behind=\(predicted - reported, format: .fixed(precision: 3)) anchorElapsed=\(anchorElapsedTime ?? -1, format: .fixed(precision: 3))")
            env.spotifyProbeRequestConfirmation(key)
        }
        // Plexamp 开播锚点按时间线校准过(见 PlexampStartCalibration):差常在伺服门槛以下、播放中又不重发锚点,读到新的一份就对齐一次。
        // 校准过的是对着出声量的,自然连播按连续性估的偏置作废。
        if lastSnapshot?.bundleIdentifier == PlaybackPlayer.plexamp.bundleIdentifier,
           let start = PlexampSessionAnchor.calibratedStart(), start != posPlexampStartAdopted {
            posPlexampStartAdopted = start
            logger.notice("plexamp start calibrated: raw=\(rawReported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)) bias=\(self.posReportedBiasSecs, format: .fixed(precision: 3)) anchorElapsed=\(anchorElapsedTime ?? -1, format: .fixed(precision: 3))")
            setReportedBias(0, anchorElapsed: nil)
            trackPosSeconds = rawReported
            posErrEMA = 0
            return (trackPosSeconds, true)
        }
        if Self.alignsPolledStart(
            client: MediaControlClient.reportingClient(forBundleID: lastSnapshot?.bundleIdentifier),
            anchorElapsed: anchorElapsedTime, reported: reported, predicted: predicted) {
            logger.notice("polled start aligned: reported=\(reported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3))")
            trackPosSeconds = reported
            posErrEMA = 0
            return (trackPosSeconds, true)
        }
        if Self.alignsFollowedStart(
            client: MediaControlClient.reportingClient(forBundleID: lastSnapshot?.bundleIdentifier),
            anchorElapsed: anchorElapsedTime, reported: reported, predicted: predicted) {
            logger.notice("followed start aligned: reported=\(reported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3))")
            trackPosSeconds = reported
            posErrEMA = 0
            return (trackPosSeconds, true)
        }
        // iPad 版酷狗恢复后补来的晚锚点挪过之后才是真起点,恢复那一拍按更早的那一帧播的种,差在伺服门槛以下,读到它就对齐一次。
        let kugouLateResume = KugouIPadNowPlaying.lateResumeAnchor(elapsed: anchorElapsedTime, now: now)
        if Self.adoptsKugouLateResume(
            client: MediaControlClient.reportingClient(forBundleID: lastSnapshot?.bundleIdentifier),
            lateResumeAt: kugouLateResume, adopted: posKugouLateResumeAdopted) {
            posKugouLateResumeAdopted = kugouLateResume
            logger.notice("kugou ipad late resume anchor: reported=\(reported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3))")
            trackPosSeconds = reported
            posErrEMA = 0
            return (trackPosSeconds, true)
        }
        // iPad 版酷狗的跳转帧挪过之后才是真起点;Lyrimuse 自己发的跳转在发出那一刻已按目标重锚,差在伺服门槛以下,读到它就对齐一次。
        let kugouSeek = KugouIPadNowPlaying.seekAnchor(elapsed: anchorElapsedTime, now: now)
        if Self.adoptsKugouLateResume(
            client: MediaControlClient.reportingClient(forBundleID: lastSnapshot?.bundleIdentifier),
            lateResumeAt: kugouSeek, adopted: posKugouSeekAdopted) {
            posKugouSeekAdopted = kugouSeek
            logger.notice("kugou ipad seek anchor: reported=\(reported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3))")
            trackPosSeconds = reported
            posErrEMA = 0
            return (trackPosSeconds, true)
        }
        // QQ 发了一个新锚点(值不小于 1、跟上次看过的不同),一个锚点只看一次:从开播锚点一路外推下来时按 correctsEarlyStartAnchor
        // 看开播锚点有没有打早(对齐之后这首不再算「从开播锚点外推下来」,闸保持关着,上面已置 false);离上一次换歌 / 恢复 /
        // 拖动够久的是整秒跳变那一刻发的,按 tickAnchorError 两个方向都纠。见 02 章决策 115、118。
        if let anchorElapsed = anchorElapsedTime, anchorElapsed >= 1, !MediaControlMicros.sameSeconds(anchorElapsed, posTickCheckedAnchorElapsed) {
            posTickCheckedAnchorElapsed = anchorElapsed
            let bundle = qqMacQuirkBundleID
            if anchorLagSampleWasValid,
               Self.correctsEarlyStartAnchor(bundleID: bundle, reported: reported, predicted: predicted) {
                logger.notice("early start anchor: reported=\(reported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)) ahead=\(predicted - reported, format: .fixed(precision: 3)) anchorElapsed=\(anchorElapsedTime ?? -1, format: .fixed(precision: 3))")
                trackPosSeconds = reported
                posErrEMA = 0
                return (trackPosSeconds, true)
            }
            if let from = posTickAnchorSettleFrom, now.timeIntervalSince(from) >= Self.tickAnchorSettleSecs,
               let error = Self.tickAnchorError(bundleID: bundle, reported: reported, predicted: predicted) {
                logger.notice("tick anchor: reported=\(reported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)) error=\(error, format: .fixed(precision: 3)) anchorElapsed=\(anchorElapsed, format: .fixed(precision: 3))")
                trackPosSeconds = predicted - error
                posErrEMA = 0
                return (trackPosSeconds, true)
            }
        }
        // Reamp 恢复后补报的锚点不拿来伺服,见 resumeAnchorStep。
        let resumeAnchor = Self.resumeAnchorStep(bundleID: lastSnapshot?.bundleIdentifier, watch: posResumeAnchorWatch,
                                                 anchorElapsed: anchorElapsedTime, now: now)
        if let watch = posResumeAnchorWatch, resumeAnchor.watch == nil {
            logger.notice("resume anchor: new anchor \(anchorElapsedTime ?? -1, format: .fixed(precision: 3)) after the distrusted \(watch.distrustedAnchorElapsed ?? -1, format: .fixed(precision: 3)), servo back on (reported=\(reported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)))")
        } else if let distrusted = resumeAnchor.watch?.distrustedAnchorElapsed,
                  distrusted != posResumeAnchorWatch?.distrustedAnchorElapsed {
            logger.notice("resume anchor: not following anchor \(distrusted, format: .fixed(precision: 3)), reported=\(reported, format: .fixed(precision: 3)) predicted=\(predicted, format: .fixed(precision: 3)) off=\(reported - predicted, format: .fixed(precision: 3))")
        }
        posResumeAnchorWatch = resumeAnchor.watch
        posAnchorLagSampleValid = anchorLagSampleWasValid
        if resumeAnchor.skipServo {
            trackPosSeconds = predicted
            return (trackPosSeconds, false)
        }
        return resolveSteadyState(reported: reported, predicted: predicted, key: key, tier: tier)
    }

    /// resolvePositionSeconds 的尾段:前向棘轮 + 偏差 EMA 伺服。拆出来是因为探针那一笔差在门槛内时(noisyFloored)也要走到这里。
    private func resolveSteadyState(reported: Double, predicted: Double, key: String, tier: PositionSourceTier) -> (seconds: Double, didReanchor: Bool) {
        if Self.shouldRatchetForward(reported: reported, predicted: predicted, tier: tier) {
            // 地板量化源(QQ 音乐/网易云)的前向棘轮:reported 恒 ≤ 真实位置,它比外推值
            // 靠前就证明外推值落后了,立刻向前采纳 —— 理由见 flooredForwardSnapEpsilonSecs。
            trackPosSeconds = reported
            posErrEMA = 0
            return (trackPosSeconds, true)
        }
        // 稳定播放:默认继续墙钟外推,但用偏差 EMA 盯着"外推值是不是持续偏离真实读数"
        // ——持续偏差超过门槛就一次性校正(见 servoDecision 注释,修"播种偏差/漏观察的
        // 短暂停造成的永久锁死")。校正也走 didReanchor=true,让 apply() 重建锚点,
        // 不然校正只改了内部累加器、UI 用的锚点还在按旧基准外推,校正根本到不了屏幕。
        let (newEMA, snap) = Self.servoDecision(errEMA: posErrEMA, error: reported - predicted, tier: tier)
        posErrEMA = newEMA
        let followsAnchors = Self.snapsToReportedPosition(
            bundleID: lastSnapshot?.bundleIdentifier,
            client: MediaControlClient.reportingClient(forBundleID: lastSnapshot?.bundleIdentifier))
        if snap || (followsAnchors && abs(newEMA) > Self.republishedAnchorSnapSecs)
            || Self.alignsAtOnce(bundleID: lastSnapshot?.bundleIdentifier, error: reported - predicted) {
            trackPosSeconds = tier == .precise || followsAnchors ? reported : predicted + newEMA
            posErrEMA = 0
            return (trackPosSeconds, true)
        }
        trackPosSeconds = predicted
        return (trackPosSeconds, false)
    }

    private var pollTimer: Timer?
    /// 歌词那一拍的一次性定时器,见 `scheduleNextTick`。
    private var fastTimer: Timer?
    private var screenLocked = false

    // Music.app 的播放状态变化通知(加,借鉴 FlowX)——见
    // startObservingPlayerInfoNotification() 的注释。
    private var playerInfoObserver: NSObjectProtocol?
    private var spotifyInfoObserver: NSObjectProtocol?
    private var voxTrackObserver: NSObjectProtocol?
    private var swinsianObservers: [NSObjectProtocol] = []
    private var audirvanaObserver: NSObjectProtocol?
    /// 这一段暂停从什么时候起(在放时为 nil)。恢复只有一条即时信号的播放器按它决定暂停时轮询的快慢,见 `pollsFastWhilePaused`。
    private var pausedObservedAt: Date?
    /// Spotify 最近一条 PlaybackStateChanged 通知里的分类提示(Track ID / Name / Artist),给换曲那一拍的
    /// 广告判定用,见 spotifyNativeAdCheckForNewTrack 与 SpotifyNotificationHint 头注。只在 apply() 里读。
    private var spotifyNotificationHint: SpotifyNotificationHint?
    /// Spotify 网页版这首的曲目 ID(浏览器位置探针从页面播放器状态里读到,见 noteWebSpotifyTrackID),连同它属于哪个播放器的哪一首。
    private var webSpotifyTrackID: (key: String, bundleID: String, id: String)?
    /// 最近一条「Playing、位置 ≈0」的 Spotify 通知是什么时候到的(见 spotifyJumpKind)。
    private var spotifyPlayingFromStartNoticeAt: Date?
    // media-control 的事件流(QQ 音乐/网易云没有分布式通知,靠它)。见
    // MediaControlStreamWatcher —— 事件同样只当"提前 poll 一次"的信号。
    private var streamWatcher: MediaControlStreamWatcher?
    /// Kaset 内嵌网页那份会话在不在放(见 KasetWebSessionWatcher),Kaset 是当前播放器时开着(`syncKasetWebWatch`)。
    private var kasetWebWatcher: KasetWebSessionWatcher?
    // 通知去抖动:待触发的那次补查(收到新通知就取消重排)——见
    // handlePlayerInfoChanged() 的注释。
    private var pendingNotificationPoll: Task<Void, Never>?
    private static let playerInfoDebounce: Duration = .milliseconds(250)

    /// 跟随重发锚点的播放器下一份锚点最晚该到的时刻一过就补查一次(见 `MediaControlClient.republishHold`):卡在加载时
    /// 及时停住,不等兜底轮询。每拍新快照重排。
    private var pendingRepublishCheck: Task<Void, Never>?
    /// 补查排在到点之后这么久(判据是严格超过)。
    private static let republishCheckMarginSecs: TimeInterval = 0.05

    /// Reamp 每次恢复播放:在后台读进度条(当场一次,没归 0 隔 `resumeZeroBarRecheckSecs` 再读一次),说明其实是重新打开从头放
    /// 就马上再轮询一次、按恢复信号至今重锚(`posRestartFromBar`),不等它报开头锚点、也不等按住到点。见 resumeZeroIsRestart。
    private func checkRestartBar() {
        guard let resumedAt = posResumeAnchorWatch?.resumedAt, posRestartBarCheckedFor != resumedAt else { return }
        posRestartBarCheckedFor = resumedAt
        let recheck = Self.resumeZeroBarRecheckSecs
        Task.detached(priority: .userInitiated) { [weak self] in
            var bar = ReampProgressBar.seconds()
            if let first = bar, first > 1 {
                try? await Task.sleep(for: .seconds(recheck))
                bar = ReampProgressBar.seconds()
            }
            await self?.noteRestartBar(bar, resumedAt: resumedAt)
        }
    }

    private func noteRestartBar(_ bar: Double?, resumedAt: Date) {
        guard posResumeAnchorWatch?.resumedAt == resumedAt else { return }
        guard Self.resumeZeroIsRestart(barSeconds: bar, shown: trackPosSeconds) else {
            logger.notice("resume: progress bar \(bar ?? -1, format: .fixed(precision: 0)) with shown \(self.trackPosSeconds, format: .fixed(precision: 3)), a real resume")
            return
        }
        logger.notice("resume: progress bar \(bar ?? -1, format: .fixed(precision: 0)) with shown \(self.trackPosSeconds, format: .fixed(precision: 3)), reopened from the top")
        posRestartFromBar = true
        poll()
    }

    /// 见 checkRestartBar。重新打开后进度条 0.11~0.14 秒归 0。
    nonisolated static let resumeZeroBarRecheckSecs: TimeInterval = 0.4

    private func scheduleRepublishCheck(dueBy: Date?) {
        pendingRepublishCheck?.cancel()
        pendingRepublishCheck = nil
        guard let dueBy else { return }
        let delay = max(0, dueBy.timeIntervalSinceNow) + Self.republishCheckMarginSecs
        pendingRepublishCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.pendingRepublishCheck = nil
            self?.poll()
        }
    }

    /// 位置状态机的外部依赖(见 PlaybackPositionEnvironment)。
    private let env: PlaybackPositionEnvironment

    /// 线上实例不在这里读输出设备:那要同步等 coreaudiod,这里在主线程上。第一份由 `start()` 里的
    /// `AudioOutputRoute.startObserving` 在后台读好送来(见 15 章决策 129)。
    private init() {
        env = .live
    }

    private init(environment: PlaybackPositionEnvironment) {
        env = environment
        currentOutputRoute = environment.outputRoute()
    }

    /// 回放测试用的独立实例:不 `start()`、不挂通知,外部依赖全换成 `environment`。
    public static func makeForPositionReplay(environment: PlaybackPositionEnvironment) -> LocalPlaybackSource {
        LocalPlaybackSource(environment: environment)
    }

    /// 回放:默认输出设备换了。
    public func replayOutputRoute(_ route: AudioOutputRoute.Current?) { outputRouteChanged(to: route) }

    /// 回放一拍快照:key 与换歌的算法同 `apply`,只跑位置状态机。
    public func replayPosition(_ reported: MediaControlSnapshot, now: Date, isAdBreak: Bool = false) {
        let snapshot = holdingPausedSeek(reported, now: now)
        let key = snapshot.identityKey
        let trackChanged = key != lastKey
        let previousKey = lastKey
        if trackChanged { lastKey = key }
        lastSnapshot = snapshot
        applyPosition(snapshot: snapshot, key: key, trackChanged: trackChanged, previousKey: previousKey,
                      isSpotifyNative: snapshot.bundleIdentifier == PlaybackPlayer.spotify.bundleIdentifier,
                      isAdBreak: isAdBreak, now: now)
    }

    /// 回放:一拍快照走线上那条 `apply`(歌词从缓存或模拟播放那一份读)。只在数据目录指到临时目录的测试里用。
    public func replayApply(_ snapshot: MediaControlSnapshot) { apply(snapshot) }

    /// 回放:一条播放器状态通知到达(线上是 handlePlayerInfoChanged:记下时刻;暂停类通知同时冻住外推)。
    public func replayPlayerStateEvent(at date: Date, freeze: Bool) {
        posStateSignalAt = date
        if freeze { posResumeEpisodeAt = nil }
        if freeze { clearLXMusicColdStart() }
        if freeze { freezeExtrapolationUntilNextPoll(now: date) }
    }

    /// 回放:Spotify「Playing、位置 ≈0」通知到达的时刻(线上由通知观察者记,见 spotifyJumpKind)。
    public func replaySpotifyPlayingFromStartNotice(at date: Date) { spotifyPlayingFromStartNoticeAt = date }

    /// 回放:恢复之后读到了进度条(线上由 checkRestartBar 在后台读)。
    public func replayRestartBar(_ bar: Double?) {
        guard posResumeAnchorWatch != nil, Self.resumeZeroIsRestart(barSeconds: bar, shown: trackPosSeconds) else { return }
        posRestartFromBar = true
    }

    /// 洛雪开放 API 这一拍用没用上,变了记一行;报出错时每首记一次。
    private func noteLXMusicOpenAPI(using: Bool, isLXMusic: Bool, state: LXMusicOpenAPI.State?, title: String?) {
        lxOpenAPIActive = using
        if isLXMusic, lxOpenAPILogged != using {
            lxOpenAPILogged = using
            logger.notice("lx open api: \(using ? "using LX's own clock" : "not in use (off, not connected or another track)", privacy: .public)")
        }
        if using, state?.status == "error", lxOpenAPIErrorLogged != title {
            lxOpenAPIErrorLogged = title
            logger.notice("lx open api: LX reports a playback error, treating it as not playing")
        }
    }

    /// 洛雪开放 API 推来播放类的变化(在放 / 暂停 / 出错、换歌、速度、声音走起来):跟系统通知一样补查一次。
    public func lxMusicOpenAPIChanged() {
        handlePlayerInfoChanged(freezeExtrapolation: false, stateSignal: true)
    }

    /// Serato DJ 遥控协议推来的变化:补查一次。屏上就是 Serato 时暂停先冻住外推、暂停恢复记成状态变化;别家在屏上时只补查
    /// (它可能要顶上来),不动别家的锚点。
    public func seratoRemoteChanged(_ change: SeratoRemote.Change) {
        let onScreen = lastResolvedBundleID == SeratoPlayerInfo.bundleID
        handlePlayerInfoChanged(freezeExtrapolation: onScreen && change == .paused, stateSignal: onScreen && change != .moved)
    }

    /// 回放:洛雪的在放信号到时默认输出设备没在转(线上在 handlePlayerInfoChanged 里判)。
    public func replayLXMusicColdStartSignal(at date: Date) { beginLXMusicColdStart(signalAt: date, watch: false) }

    /// 回放:默认输出设备转起来了(线上由 watchLXMusicColdStart 在后台盯着记)。
    public func replayLXMusicAudioStarted(at date: Date) {
        if lxColdStart != nil { lxColdStart?.audioAt = date }
    }

    /// 这一拍的读数要不要按这次冷恢复等默认设备:`waitsForOutputDeviceOnColdStart` 的播放器,洛雪选了别的输出设备时除外。
    private func coldStartWaitsForOutputDevice(bundleID: String?) -> Bool {
        Self.waitsForOutputDeviceOnColdStart(bundleID: bundleID, client: MediaControlClient.reportingClient(forBundleID: bundleID))
            && !(lxColdStartSkipsLXMusic && bundleID == PlaybackPlayer.lxMusic.bundleIdentifier)
    }

    /// 见 lxMusicColdStartPosition。`watch` 为真时在后台每 10 毫秒看一次默认输出设备,转起来就记下时刻、马上轮询一次;
    /// 同时记 `watched` 里的进程什么时候开始送声(`outputAt` 是信号到时已经刚开始送声的),设备的在转信号不可信时按
    /// coldStartEstimatedAudioAt 估出声时刻。
    private func beginLXMusicColdStart(signalAt: Date, watch: Bool, device: UInt32? = nil, watched: [ColdStartAudioProcess] = [],
                                       outputAt: [String: Date] = [:]) {
        lxColdStartWatch?.cancel()
        lxColdStart = (signalAt, lastSnapshot?.anchorElapsedTime, nil)
        guard watch else { return }
        let deadline = signalAt.addingTimeInterval(Self.lxMusicColdStartWaitSecs)
        let knownBroken = device.map { outputFlagBrokenDevices.contains($0) } ?? false
        lxColdStartWatch = Task.detached(priority: .userInitiated) { [weak self] in
            var outputAt = outputAt
            while Date() < deadline, !Task.isCancelled {
                let now = Date()
                if ProcessAudioOutput.defaultOutputDeviceIsRunning() == true {
                    await self?.noteLXMusicAudioStarted(at: now, signalAt: signalAt, device: device)
                    return
                }
                for p in watched where outputAt[p.process] == nil && ProcessAudioOutput.isRunningOutput(bundleID: p.process) {
                    outputAt[p.process] = now
                }
                for p in watched {
                    guard let started = outputAt[p.process],
                          let audioAt = Self.coldStartEstimatedAudioAt(outputAt: started, leadSecs: p.leadSecs,
                                                                       flagKnownBroken: knownBroken, now: now) else { continue }
                    await self?.noteLXMusicAudioEstimated(at: audioAt, signalAt: signalAt, process: p, outputAt: started,
                                                          device: device, learned: !knownBroken)
                    return
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            await self?.expireLXMusicColdStart(signalAt: signalAt)
        }
    }

    private func noteLXMusicAudioStarted(at date: Date, signalAt: Date, device: UInt32? = nil) {
        if let device, outputFlagBrokenDevices.remove(device) != nil {
            logger.notice("output device \(device, privacy: .public) reported running, trusting its running flag again")
        }
        guard lxColdStart?.signalAt == signalAt else { return }
        lxColdStart?.audioAt = date
        poll()
    }

    /// 设备的在转信号不可信,出声时刻按送声进程估(见 coldStartEstimatedAudioAt)。`learned` 为真是这一次才判出这台不可信。
    private func noteLXMusicAudioEstimated(at date: Date, signalAt: Date, process: ColdStartAudioProcess, outputAt: Date,
                                           device: UInt32?, learned: Bool) {
        guard lxColdStart?.signalAt == signalAt else { return }
        if learned, let device, outputFlagBrokenDevices.insert(device).inserted {
            logger.notice("output device \(device, privacy: .public) still reports idle \(Self.coldStartFlagGraceSecs, format: .fixed(precision: 1))s after \(process.process, privacy: .public) started its output, not trusting its running flag")
        }
        logger.notice("lx cold start: output device never reported running, \(process.process, privacy: .public) output started +\(outputAt.timeIntervalSince(signalAt), format: .fixed(precision: 3))s after the playing signal, audio taken at +\(date.timeIntervalSince(signalAt), format: .fixed(precision: 3))s")
        lxColdStart?.audioAt = date
        poll()
    }

    /// 暂停那一拍判默认输出设备的在转信号可不可信(见 outputFlagBroken),记下要看的进程哪些在送声。问 CoreAudio 的那段在后台
    /// (`env.pauseOutputProbe`),主线程上不问;结果回来之前 `pauseOutputProcesses` 是空的(当作都没在送声)。见 15 章决策 136。
    private func learnOutputFlagReliability() {
        pauseOutputProcesses = []
        let generations = pauseOutputProbeGeneration
        let generation = generations.withLock { value -> UInt64 in
            value &+= 1
            return value
        }
        let apply: @MainActor @Sendable (PauseOutputProbe.Sample) -> Void = { [weak self] sample in
            self?.applyPauseOutputSample(sample, generation: generation)
        }
        let probe = env.pauseOutputProbe
        probe.runInBackground {
            guard generations.withLock({ $0 == generation }), let sample = probe.sample() else { return }
            probe.deliverOnMain { MainActor.assumeIsolated { apply(sample) } }
        }
    }

    /// 暂停那一拍的探测结果回到主线程:之后又来了暂停或续播信号(代次变了)就丢。
    private func applyPauseOutputSample(_ sample: PauseOutputProbe.Sample, generation: UInt64) {
        guard pauseOutputProbeGeneration.withLock({ $0 == generation }) else { return }
        pauseOutputProcesses = Set(sample.outputting)
        guard let device = sample.device else { return }
        let outputting = sample.outputting.first
        switch Self.outputFlagBroken(deviceRunning: device.running, processOutputting: outputting != nil) {
        case true?:
            if outputFlagBrokenDevices.insert(device.id).inserted {
                logger.notice("output device \(device.id, privacy: .public) reports idle while \(outputting ?? "", privacy: .public) is still outputting, not trusting its running flag")
            }
        case false?:
            if outputFlagBrokenDevices.remove(device.id) != nil {
                logger.notice("output device \(device.id, privacy: .public) reported running, trusting its running flag again")
            }
        case nil:
            break
        }
    }

    /// 回放:一条暂停信号到达(线上是 handlePlayerInfoChanged 里暂停那一拍)。
    public func replayPauseSignal(at date: Date) {
        lastPauseSignalAt = date
        learnOutputFlagReliability()
    }

    /// 回放:暂停那一拍记下的送声进程、记着的在转信号不可信的设备。
    public var replayPauseOutputProcesses: Set<String> { pauseOutputProcesses }
    public var replayOutputFlagBrokenDevices: Set<UInt32> { outputFlagBrokenDevices }

    private func expireLXMusicColdStart(signalAt: Date) {
        guard lxColdStart?.signalAt == signalAt, lxColdStart?.audioAt == nil else { return }
        logger.notice("lx cold start: output device still idle \(Self.lxMusicColdStartWaitSecs, format: .fixed(precision: 1))s after the playing signal, leaving the position as is")
        lxColdStart = nil
    }

    private func clearLXMusicColdStart() {
        lxColdStartWatch?.cancel()
        lxColdStartWatch = nil
        lxColdStart = nil
    }

    /// 设备早就转起来了却一直没用上(新锚点跟在放信号那一刻的一样、读数走了开放 API、在放的根本不是洛雪):丢掉,
    /// 下一次冷恢复重新记。
    private func dropStaleLXMusicColdStart(now: Date) {
        guard let audioAt = lxColdStart?.audioAt, now.timeIntervalSince(audioAt) > Self.lxMusicColdStartMaxAgeSecs else { return }
        logger.notice("lx cold start: output device started \(now.timeIntervalSince(audioAt), format: .fixed(precision: 1))s ago and no new anchor used it, dropping")
        clearLXMusicColdStart()
    }

    /// 回放:换上一份歌词。只装进引擎、重算整首宽度,不查缓存、不发布歌词行。
    public func replayLyrics(_ lyrics: String, wordLyrics: String = "") {
        syncEngine.load(lyrics: lyrics, lyricsTr: "", lyricsRoma: "", lyricsYRC: wordLyrics, lineBreaks: lineBreaks)
        refreshSongWidths()
    }

    /// 回放:一条「恢复播放」信号到达(线上是 handlePlayerInfoChanged 的 resumeSignal)。
    public func replayResumeSignal(at date: Date) {
        pauseOutputProbeGeneration.withLock { $0 &+= 1 }
        posStateSignalAt = date
        posResumeSignalAt = date
        if posResumeEpisodeAt == nil { posResumeEpisodeAt = date }
    }

    /// 回放:此刻屏上的位置(播放中按锚点外推,暂停时是冻结位置)。
    public func replayPositionMs(at now: Date) -> Int? {
        anchor?.extrapolatedPositionMs(now: now) ?? pausedPositionMs
    }

    /// 回放:当前在用的锚点偏置(正 = 读数超前真声)。
    public var replayReportedBiasSecs: Double { posReportedBiasSecs }

    /// 回放:解算用的轨道位置(下一拍按它外推、判差)。
    public var replayTrackPosSeconds: Double { trackPosSeconds }

    /// 回放:Lyrimuse 自己发出一次跳转(线上是 `seek(toMs:)` 发出成功之后那一段)。
    public func replaySentSeek(toSeconds seconds: Double, at now: Date) {
        applySentSeek(seconds: seconds, clampedMs: Int((seconds * 1000).rounded()), now: now)
    }

    public func start() {
        reschedulePollTimer()
        startObservingPlayerInfoNotification()
        // 内存紧张时让出解码后的全曲库歌词缓存(~21MB),见 EnrichCacheReader 注释。
        EnrichCacheReader.installMemoryPressureRelief()
        // 后台解码采纳新内容即回捅一次 poll:新歌词/译文不等下一拍轮询(暂停档 6s)才
        // 上屏,见 EnrichCacheReader.onContentAdopted 注释。
        EnrichCacheReader.onContentAdopted = { [weak self] in self?.poll() }
        let holdURL = LyrimusePaths.configFile(ScrobbleHold.fileName)
        Task.detached(priority: .utility) { [weak self] in
            let leases = ScrobbleHold.leases(from: FileIO.read(holdURL))
            await MainActor.run {
                guard let self, !self.lastTrackRecordGate.leasesKnown else { return }
                self.scrobbleHoldChanged(leases)
            }
        }
        // 快速 tick 不在这里无条件启动——是否需要它取决于第一次 poll() 拿到的播放
        // 状态,交给 apply() 里的 ensureFastTimerRunning()/stopFastTimer() 决定。
        poll()
    }

    public func stop() {
        pollTimer?.invalidate(); pollTimer = nil
        for observer in [playerInfoObserver, spotifyInfoObserver, voxTrackObserver, audirvanaObserver].compactMap({ $0 })
            + swinsianObservers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        swinsianObservers = []
        audirvanaObserver = nil
        playerInfoObserver = nil
        spotifyInfoObserver = nil
        voxTrackObserver = nil
        streamWatcher?.stop()
        streamWatcher = nil
        kasetWebWatcher?.watch(bundleID: nil)
        kasetWebWatcher = nil
        AmazonMusicLogWatcher.onPlaybackEvent = nil
        PlexampStartCalibration.onCalibrated = nil
        pendingNotificationPoll?.cancel()
        pendingNotificationPoll = nil
        pendingRepublishCheck?.cancel()
        pendingRepublishCheck = nil
        stopFastTimer()
    }

    // Music.app 每次换歌/暂停/恢复播放都会往分布式通知中心广播一条 "com.apple.Music.playerInfo"(系统级、无需任何额外权限,
    // 跟"自动化"权限无关),Spotify 有自己的 com.spotify.client.PlaybackStateChanged。两个都订阅,补上 2 秒轮询天然的感知延迟。
    // QQ 音乐/网易云没有等价通知,它们靠 media-control 的事件流(见 MediaControlStreamWatcher)。
    //
    // 通知只当作"提前触发一次 poll()"的信号,别"顺手优化"成从 notification.userInfo 里取标题/播放状态/位置直接喂状态(userInfo
    // 里确实带着这些字段)。这个类的状态机已经相当微妙(poll 世代号防乱序、resolvePositionSeconds 的位置平滑 + 伺服校正、
    // ensureFastTimerRunning 的生命周期),再引入一条"绕过 poll() 直接改状态"的并行路径,就要两套数据源互相对账:通知先到还是
    // 轮询先到、通知里的位置跟 AppleScript 读数哪个更准、平滑器该信谁,这些都是乱序 bug 温床。所有状态变更只发生在 apply() 这
    // 一条路径上,通知的唯一作用是让那条路径提早跑一次,世代号防护(见 poll())照常生效。
    //
    // 一个划得很窄的例外(与 02 章决策 1 里 stream watcher 那条同性质):Spotify 那条通知的 userInfo 会被读 Track ID / Name /
    // Artist 三个键,只为给换曲那一拍的广告分类提供权威依据(`spotify:ad:` 前缀,跟 AppleScript `spotify url` 是同一个值,但不用
    // fork 子进程、而且比 MediaRemote 那份 now-playing 早到)。位置、播放状态、标题仍然一律不从通知喂;分类结果也只在 apply() 里、
    // 按快照的歌名/歌手核对过之后才生效(见 spotifyNativeAdCheckForNewTrack)。通知没收到就退回 osascript。
    //
    // 两条订阅都不按 features.players 条件挂载:某个播放器可能开着但不在当前选中集合里,那种情况下补查一次 poll() 完全无害
    // (poll() 自己会核对 bundleIdentifier,见 MediaControlClient.fetchSnapshot 的各条分支)。
    private func startObservingPlayerInfoNotification() {
        startStreamWatcher()
        // Spotify 位置探针顺带带回的图床地址落到 spotifyArtworkURL(还是这首才收,见 noteSpotifyArtwork)。
        SpotifyPositionProbe.shared.setArtworkSink { [weak self] key, url in
            Task { @MainActor [weak self] in self?.noteSpotifyArtwork(url: url, forKey: key) }
        }
        // 网页版 Spotify 同款:浏览器位置探针从页面 cover-art-image 顺带读到图床地址,也落到同一个
        // 属性;下游 PlaybackCoordinator 那条原图档替代路不分原生还是网页。
        BrowserPositionProbe.shared.setArtworkSink { [weak self] key, url in
            Task { @MainActor [weak self] in self?.noteSpotifyArtwork(url: url, forKey: key) }
        }
        // YouTube Music 网页版页面上的专辑图另存一份,只给 App 外面用(见 webPageArtworkURL)。
        BrowserPositionProbe.shared.setPageArtworkSink { [weak self] key, url in
            Task { @MainActor [weak self] in self?.noteWebPageArtwork(url: url, forKey: key) }
        }
        // 放的是视频、页面上没有专辑图时的视频截图,只给 Discord 状态兜底(见 webPageVideoFrameURL)。
        BrowserPositionProbe.shared.setPageVideoFrameSink { [weak self] key, url in
            Task { @MainActor [weak self] in self?.noteWebPageVideoFrame(url: url, forKey: key) }
        }
        // 同一次探针顺带读到的视频身份:是 MV 时按 SponsorBlock 片段换算时间轴(见 noteBrowserVideo)。
        BrowserPositionProbe.shared.setVideoSink { [weak self] key, video in
            Task { @MainActor [weak self] in self?.noteBrowserVideo(video, forKey: key) }
        }
        // Spotify 网页版的曲目 ID 写进播放状态(见 noteWebSpotifyTrackID)。
        BrowserPositionProbe.shared.setSpotifyTrackIDSink { [weak self] key, id in
            Task { @MainActor [weak self] in self?.noteWebSpotifyTrackID(id, forKey: key) }
        }
        // 探针结果一落地就补查一次,不等下一拍 2s 轮询来消费:poll() 自己会核对曲目,
        // 消费那边还有 posWasPlaying / key 两道门,多这一次查询完全无害。
        SpotifyPositionProbe.shared.setResultSink { [weak self] _ in
            Task { @MainActor [weak self] in self?.poll() }
        }
        // 两条**广告闸**探针同款。它们跟上面那条位置探针不是一回事:位置探针迟到
        // 只是位置晚几秒纠偏,这两条迟到会让快照被 `gate` 整条丢掉 —— 换曲/广告边界那一拍新 key
        // 下缓存必然是空的,fail-closed 拒掉之后原本要干等一整个轮询周期才有人去读探针刚探回来的
        // 结果,这段干等就是用户看到的"广告完了之后几秒没有歌曲信息、灵动岛退到兜底图标"。
        // 挂上之后这段等待 = 探针往返本身(~187ms)。poll() 自己会核对曲目身份,多查一次无害。
        YouTubeMusicAdProbe.shared.setResultSink { [weak self] _ in
            Task { @MainActor [weak self] in self?.poll() }
        }
        SpotifyWebAdProbe.shared.setResultSink { [weak self] _ in
            Task { @MainActor [weak self] in self?.poll() }
        }
        // Spotify 网页版这一条是歌还是播客单集认出来了、文字稿读到了,同样马上补一拍。
        SpotifyWebEpisodeProbe.shared.setResultSink { [weak self] in
            Task { @MainActor [weak self] in self?.poll() }
        }
        // Firefox 系浏览器的页面读数由扩展送来(`BrowserExtensionStore`):页面状态一变就补查,广告边界、换歌不等下一拍。
        BrowserExtensionStore.shared.setReportSink { [weak self] in
            Task { @MainActor [weak self] in self?.poll() }
        }
        // Kaset 这一条是不是播客单集问出结论了:马上补查一次,开播被按住的这一条不用等下一拍(见 KasetVideoKind)。
        KasetVideoKind.setResultSink { [weak self] in
            Task { @MainActor [weak self] in self?.poll() }
        }
        // 「播客」这一集的文字稿引擎刚写好:马上补一拍,不等下一拍(没在放音乐时一拍 10 秒,02 章决策 351)。
        ApplePodcastTranscripts.setReplySink { [weak self] in
            Task { @MainActor [weak self] in self?.poll() }
        }
        // 酷狗概念版不报恢复、靠输出重新打开或自己发出的播放认出来:认出或撤回就补一拍(见 KugouLiteNowPlaying)。
        KugouLiteNowPlaying.setResumeSink { [weak self] resumed in
            Task { @MainActor [weak self] in self?.handlePlayerInfoChanged(resumeSignal: resumed) }
        }
        // 默认输出设备一换,探针领先量跟着换(见 probeLeadByDevice 一带注释)。
        AudioOutputRoute.startObserving { [weak self] route in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.outputRouteChanged(to: route) } }
        }
        guard playerInfoObserver == nil else { return }
        let center = DistributedNotificationCenter.default()
        let handler: (Notification) -> Void = { [weak self] note in
            let playing = (note.userInfo?["Player State"] as? String) == "Playing"
            MainActor.assumeIsolated { self?.handlePlayerInfoChanged(resumeSignal: playing) }
        }
        playerInfoObserver = center.addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"),
            object: nil, queue: .main, using: handler)
        // Spotify 的这条通知同样"一次操作连发多条、且第一条可能还带着旧状态",所以走
        // 完全相同的 250ms 去抖动补查路径,不需要为它单独调参。
        spotifyInfoObserver = center.addObserver(
            forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil, queue: .main) { [weak self] note in
                // 读 Track ID / Name / Artist 做广告分类(上面那段 里的窄例外);位置与播放状态只在问不到 Spotify 的
                // AppleScript 时由 MediaControlClient.spotifyNoticeReading 拿去当它自己的钟,别的时候照旧只当
                // "提前 poll 一次"的信号。userInfo 在主队列上读,跟下面 handler 同一条路。
                let hint = SpotifyNotificationHint(userInfo: note.userInfo)
                if let hint { MediaControlClient.noteSpotifyNotice(hint) }
                let playing = (note.userInfo?["Player State"] as? String) == "Playing"
                let playingFromStart = playing
                    && ((note.userInfo?["Playback Position"] as? NSNumber)?.doubleValue ?? .infinity) < 1
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let hint, self.spotifyNotificationHint != hint { self.spotifyNotificationHint = hint }
                    if playingFromStart { self.spotifyPlayingFromStartNoticeAt = Date() }
                    self.handlePlayerInfoChanged(resumeSignal: playing)
                }
            }
        // VOX 只在开播、换歌时发这一条(开始放之后 0.8~1.2 秒,userInfo 为空;暂停、恢复、跳转都不发,见 02 章决策 153):
        // 当提前 poll 一次的信号,不冻结外推、不记成状态变化;另记下时刻,重开同一个文件时靠它认(`VoxPlayerInfo.unpublishedRestart`)。
        voxTrackObserver = center.addObserver(
            forName: NSNotification.Name(VoxPlayerInfo.trackChangedNotification),
            object: nil, queue: .main) { [weak self] _ in
                guard !SourceKnockout.isOut(.voxNotice) else { return }
                VoxPlayerInfo.noteTrackChange(at: Date())
                MainActor.assumeIsolated { self?.handlePlayerInfoChanged(freezeExtrapolation: false, stateSignal: false) }
            }
        // Swinsian 开播、恢复、暂停、换歌、循环绕回都发(跳转不发),带精确的位置:记下当锚点(SwinsianPlayhead),
        // 同时是暂停、恢复的即时信号。
        swinsianObservers = SwinsianPlayerInfo.noticeNames.map { name in
            center.addObserver(forName: NSNotification.Name(name), object: nil, queue: .main) { [weak self] note in
                guard !SourceKnockout.isOut(.swinsianNotice),
                      let notice = SwinsianPlayerInfo.Notice(name: note.name.rawValue, userInfo: note.userInfo, at: Date())
                else { return }
                SwinsianPlayerInfo.note(notice)
                MainActor.assumeIsolated {
                    self?.handlePlayerInfoChanged(freezeExtrapolation: !notice.playing, stateSignal: true,
                                                  resumeSignal: notice.playing)
                }
            }
        }
        // Audirvana 开播、恢复、暂停、换歌、放完停住都发(`AudirvanaPlayerInfo.noticeName`),但换歌那一条报的状态可能是 Paused,
        // 跳转不发:只当提前读一次脚本的信号,不冻结外推、不记成状态变化。
        audirvanaObserver = center.addObserver(
            forName: NSNotification.Name(AudirvanaPlayerInfo.noticeName),
            object: nil, queue: .main) { [weak self] _ in
                guard !SourceKnockout.isOut(.audirvanaNotice) else { return }
                MainActor.assumeIsolated { self?.handlePlayerInfoChanged(freezeExtrapolation: false, stateSignal: false) }
            }
    }

    // media-control 事件流跟两条分布式通知走**同一条**去抖动补查路径:三个来源都只是
    // "有动静了"的信号,合并成一次 poll() 正是想要的效果(比如 Spotify 换歌会同时触发
    // 它自己的通知和 MediaRemote 的事件,合并后只查一次)。
    private func startStreamWatcher() {
        guard streamWatcher == nil else { return }
        LXMusicOpenAPI.shared.setChangeHandler { change in
            switch change {
            case .playback:
                Task { @MainActor [weak self] in self?.lxMusicOpenAPIChanged() }
            case .controls:
                NotificationCenter.default.post(name: LXMusicOpenAPI.controlsChangedNotification, object: nil)
            }
        }
        // Pear Desktop 的推送:换歌、播放 / 暂停、拖进度同样补查一次 poll()(见 PearDesktopPush)。
        PearDesktopPush.shared.setEventHandler { [weak self] event in
            guard !SourceKnockout.isOut(.pearPush) else { return }
            Task { @MainActor [weak self] in
                switch event {
                case .trackChanged:
                    self?.handlePlayerInfoChanged(freezeExtrapolation: false, stateSignal: false)
                case .playState(let playing):
                    self?.handlePlayerInfoChanged(freezeExtrapolation: !playing, stateSignal: true, resumeSignal: playing)
                case .seeked:
                    self?.handlePlayerInfoChanged(freezeExtrapolation: false, stateSignal: true)
                }
            }
        }
        // ytm-rs 的遥控接口:换歌、加载完开播 / 暂停、拖进度、量出来的速度变了同样补查一次 poll()(见 YtmRsRemote;拔腿开关在它保活那一处)。
        YtmRsRemote.shared.setEventHandler { [weak self] event in
            Task { @MainActor [weak self] in
                switch event {
                case .trackChanged, .rateChanged:
                    self?.handlePlayerInfoChanged(freezeExtrapolation: false, stateSignal: false)
                case .playState(let playing):
                    self?.handlePlayerInfoChanged(freezeExtrapolation: !playing, stateSignal: true, resumeSignal: playing)
                case .seeked:
                    self?.handlePlayerInfoChanged(freezeExtrapolation: false, stateSignal: true)
                }
            }
        }
        // Serato DJ 遥控协议推来屏上那一台的变化(暂停、恢复、换台换歌、位置跳了、连上断开):同样补查一次 poll()(见 SeratoRemote)。
        SeratoRemote.shared.setChangeHandler { change in
            Task { @MainActor [weak self] in self?.seratoRemoteChanged(change) }
        }
        // Safari 页面的钟停住 / 又走了(系统那份什么都不报):同样补查一次 poll(),停住时先冻住外推(见 SafariStallWatch)。
        SafariStallWatch.shared.setChangeHandler { frozen in
            Task { @MainActor [weak self] in
                self?.handlePlayerInfoChanged(freezeExtrapolation: frozen, stateSignal: false)
            }
        }
        let watcher = MediaControlStreamWatcher { [weak self] pauseSignal, resumeSignal in
            guard !SourceKnockout.isOut(.streamEvents) else { return }
            MainActor.assumeIsolated {
                self?.handlePlayerInfoChanged(freezeExtrapolation: pauseSignal,
                                              stateSignal: pauseSignal || resumeSignal,
                                              resumeSignal: resumeSignal)
            }
        }
        streamWatcher = watcher
        watcher.start()
        // Kaset 不发通知,系统里它自己那份会话又常停在旧状态:盯它内嵌网页那份,暂停、恢复同样补查一次 poll()。
        kasetWebWatcher = KasetWebSessionWatcher { [weak self] signal in
            self?.handlePlayerInfoChanged(freezeExtrapolation: signal == .paused, stateSignal: true)
        }
        // Amazon Music 拖动进度时系统 Now Playing 什么都不报,只有它的日志里有(见 AmazonMusicLogWatcher):日志里出了
        // 播放事件同样补查一次 poll()。
        AmazonMusicLogWatcher.onPlaybackEvent = { [weak self] pause in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handlePlayerInfoChanged(freezeExtrapolation: pause, stateSignal: true)
                }
            }
        }
        // Plexamp 新起一首的开播锚点校准好了(见 PlexampStartCalibration):播放状态没变,只补查一次。
        PlexampStartCalibration.onCalibrated = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handlePlayerInfoChanged(freezeExtrapolation: false, stateSignal: false)
                }
            }
        }
    }

    // 通知到达 → 去抖动之后补查一次 poll()。
    //
    // 用"去抖动"(延迟一小段再查,期间再来通知就重新计时)而不是"立刻查一次+之后节流",
    // 是实测量出来的必要选择,不是随手挑的:
    // ① Music.app 一次用户操作会连发 2 条 playerInfo(实测:按暂停 → 第一条 +116ms、
    //    第二条 +231ms),而且**第一条带的往往还是操作前的旧状态**(按暂停时第一条
    //    Player State 居然是 Playing,第二条才是 Paused);
    // ② 更关键的是 Music.app 自己的 AppleScript 可见状态也不是立刻切换的——实测
    //    `player state` 在命令后 +134ms 读到的还是 playing,到 +294ms 才变成 paused。
    // 所以"收到第一条通知就立刻查"会有很大概率读到一份还没切换完的快照,再叠加
    // "之后节流把真正带新状态的第二条吞掉",结果是白跑一次子进程、状态还得等下一次 2 秒
    // 轮询才纠正过来——比不加这套通知机制还糟。250ms 去抖动同时解掉这两点:一次操作的
    // 连发被合并成一次查询,且这次查询稳定发生在状态真正切换完之后(最后一条通知
    // +231ms,再等 250ms,查询落在 ~+480ms,远晚于 ~+294ms 的状态稳定点)。
    //
    // 感知延迟 ~0.5 秒且稳定(只靠 2 秒轮询是平均 1 秒、最坏 2 秒)。2 秒轮询 Timer 继续独立运行,是这套机制的兜底:
    // 去抖动/取消逻辑万一有边界情况没覆盖到,最坏也只是退化成只靠轮询,不会漏状态。
    /// `freezeExtrapolation` = 这个信号有没有可能意味着播放状态变了。
    ///
    /// 别无条件冻:冻结期间位置**完全不走**,而逐字填色直接读这个锚点 —— 一次信号就是
    /// 一次几百毫秒的停顿再跳过去(实测 148~462ms)。两条分布式通知本来就只在状态变化时发,
    /// 照旧冻;media-control 事件流不一样,它连锚点刷新也发,而把当前歌词行塞进署名字段的
    /// 播放器**每唱一句就刷新一次锚点** —— 那种信号按状态变化处理,就是每句开头顿一下。
    private func handlePlayerInfoChanged(freezeExtrapolation: Bool = true,
                                        stateSignal: Bool = true,
                                        resumeSignal: Bool = false) {
        // 记时刻和冻结外推是**两件事**:冻结只认暂停(纯锚点刷新冻了就是每句一顿),
        // 而"状态什么时候变的"这个上界,暂停和恢复都要记。
        if stateSignal { posStateSignalAt = Date() }
        if freezeExtrapolation, stateSignal {
            posResumeEpisodeAt = nil
            clearLXMusicColdStart()
            if !resumeSignal {
                lastPauseSignalAt = Date()
                learnOutputFlagReliability()
            }
        }
        if resumeSignal {
            pauseOutputProbeGeneration.withLock { $0 &+= 1 }
            posResumeSignalAt = Date()
            if posResumeEpisodeAt == nil { posResumeEpisodeAt = posResumeSignalAt }
            // 不看上一份是不是洛雪:打开洛雪点歌时 App 记着的还是别的播放器。只在洛雪、foobar2000 的读数上用,见调用处。洛雪在它设置里
            // 选了别的输出设备时不等默认设备:那台可能一直闲着,等满 3 秒歌词就定住 3 秒(见 02 章决策 134)。
            // 设备报没在转、送声进程却是暂停后一直开着输出的(在转信号不可信的设备上的热恢复):当场出声,不等。
            // 这两个播放器都没在跑时不问 CoreAudio:那是跟 coreaudiod 的同步往返,问到的也只给它们用(见 15 章决策 182)。
            dropStaleLXMusicColdStart(now: Date())
            if lxColdStart == nil, env.pauseOutputProbe.coldStartPlayersRunning() != false,
               let device = ProcessAudioOutput.defaultOutputDeviceState(), !device.running {
                let signalAt = Date()
                lxColdStartSkipsLXMusic = !LXMusicOpenAPI.outputsToDefaultDevice(LXMusicOpenAPI.shared.currentConfig())
                let watched = Self.coldStartWatchedProcesses(lxOutputsToDefault: !lxColdStartSkipsLXMusic)
                let open = watched.filter { ProcessAudioOutput.isRunningOutput(bundleID: $0.process) }
                if let warm = open.first(where: { Self.coldStartOutputStillOpen(
                    pauseAt: lastPauseSignalAt, outputtingAtPause: pauseOutputProcesses.contains($0.process),
                    signalAt: signalAt, closesAfterPauseSecs: $0.closesAfterPauseSecs) }) {
                    logger.notice("lx cold start: \(warm.process, privacy: .public) kept its output open since the pause, not waiting for the device")
                } else {
                    if lxColdStartSkipsLXMusic {
                        logger.notice("lx cold start: LX Music outputs to a device of its own choosing, only other players wait for the default one")
                    }
                    beginLXMusicColdStart(signalAt: signalAt, watch: true, device: device.device, watched: watched,
                                          outputAt: Dictionary(uniqueKeysWithValues: open.map { ($0.process, signalAt) }))
                }
            }
        }
        if freezeExtrapolation { freezeExtrapolationUntilNextPoll() }
        pendingNotificationPoll?.cancel()
        pendingNotificationPoll = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.playerInfoDebounce)
            guard !Task.isCancelled else { return }
            self?.pendingNotificationPoll = nil
            self?.poll()
        }
    }

    /// 收到"播放器状态有变"的通知之后、真正查到新状态之前,先把位置外推**冻住**。
    ///
    /// ---- 为什么需要它 ----
    ///
    /// 通知在用户按下暂停后 ~116ms 就到了,但我们要等去抖结束(查询落在 ~480ms,理由见
    /// handlePlayerInfoChanged 上面那段实测)才拿得到"确实暂停了"这个事实。这中间外推
    /// 还在按播放速度往前跑,等真相到达时显示位置已经超前了将近半秒 —— 一切到暂停的
    /// 冻结位置(pausedPositionMs 是播放器报的真实值)就往回跳:进度条退一点、时间数字
    /// 倒退一秒、运气不好还跨过一句歌词,歌词跟着"变一下"。
    /// 表现是"暂停时进度条有时突然回退一点","有时"正对应那半秒是否恰好跨过一句歌词的边界。
    ///
    /// 冻住之后,误差只剩通知本身那 ~116ms,跳变基本看不出来。
    ///
    /// ---- 为什么这么做是安全的 ----
    ///
    /// rate 置 0 时 extrapolatedPositionMs 直接返回锚点值、不再随时间推进(见
    /// ProgressAnchor),所以"冻结"不需要任何一处 UI 配合,进度条/歌词行照常读 anchor。
    ///
    /// 万一这条通知其实不是暂停(换歌、seek),接下来那次 poll() 会照常重建锚点、位置继续
    /// 走,代价只是这 ~360ms 里进度条没动 —— 而那两个场景本来就要把显示整个重置。
    ///
    /// 从暂停**恢复**播放时 anchor 本来就是 nil,下面的 guard 直接放行,不会误冻。
    ///
    /// 这个冻结锚点靠 apply() 里那句 `needsNewAnchor` 中的 `anchor?.rate != rate`
    /// 被换掉:冻结时 rate 置 0,而播放中的 rate 是 1,两者不等就必然重建锚点。仍在播放
    /// 时走这条(位置继续走),已经暂停则走 `anchor = nil` 那条。**别把 needsNewAnchor
    /// 里的 rate 比较去掉** —— 去掉之后稳定播放期间会认为"不必重锚",这个 rate=0 的锚点
    /// 就永远留在那儿,进度条从此不动。
    private func freezeExtrapolationUntilNextPoll(now: Date = Date()) {
        guard let current = anchor, current.rate > 0 else { return }
        anchor = ProgressAnchor(
            durationMs: current.durationMs,
            progressMs: current.extrapolatedPositionMs(now: now),
            rate: 0,
            // 已经把外推结果落成了锚点位置本身,不需要再带任何年龄基准。
            progressTs: nil,
            baseAgeMs: nil,
            fetchedAt: now,
            isFrozen: true)
    }

    /// 轮询间隔按播放状态分档:每一拍都要 fork 一个子进程
    /// (media-control 或 osascript),固定 2s 意味着**彻底没在放歌**的机器也一天 fork
    /// 三万多次、常驻 0.5-1% 单核底噪。降速是安全的:三路事件唤醒(AM/Spotify 分布式
    /// 通知 + media-control stream,见 startObservingPlayerInfoNotification)会把
    /// 播放/暂停/换歌的感知拉回亚秒级,慢节拍只是它们全失效时的兜底。
    /// 播放中保持 2s 不动——scrobble 计时、enrich mtime 检查、"还没解析出歌词"的重试
    /// 全搭在这个节拍上,不能慢。
    private enum PollInterval {
        static let playing: TimeInterval = 2
        static let paused: TimeInterval = 6
        static let idle: TimeInterval = 10
        /// 刚开始拿不到快照的头几拍仍按播放档轮询,之后才认命降档。见 `desiredPollInterval`。
        static let nilGraceTicks = 3
    }

    private var currentPollInterval: TimeInterval = PollInterval.playing

    /// 此刻该用的轮询间隔。暂停(有曲目没在放)6s:用户在播放器里拖进度条这类"不发通知
    /// 的静默变化"最坏晚 6s 被兜到,可接受;空闲(连曲目都没有)10s。
    ///
    /// 刚失去快照的头几拍必须留在 2s 档。`clearIfWasPlaying()` 会把 title 清空(那是对的,停播不该留半吊子状态),于是下面那行
    /// 立刻判成"空闲"、降到 10s,而快照变 nil 最常见的原因根本不是空闲,是浏览器播放的广告闸 fail-closed 丢了这一拍
    /// (`trustedPlaybackRejected` → 探针判定还没到 → `gate` 拒)。一拍本该 2 秒就自愈的抖动,被降档自己延长成 10 秒:一次拿不到
    /// → 把下次去拿的时间推迟 5 倍,而探针 ~187ms 就把结果放进缓存了,没人去读;这段时间菜单栏塌成图标、灵动岛退到兜底图标。
    ///
    /// 3 拍 = 6 秒:真停播(Music.app 退出 / 播放列表放完)时多跑两次 poll 就降档,代价可忽略;而任何"一两拍就自愈"的抖动全程
    /// 留在 2s 档。
    ///
    /// 播放器说在放、声音还没走起来(`MediaControlSnapshot.isWaitingToPlay`:加载、广告、卡住)也留在 2s 档。
    ///
    /// Serato DJ 有一台载入了、在等按播放(`SeratoPlayerInfo.watchingForPress`)也按 2s 档:它不发任何通知,开播时刻要靠
    /// 前后两次读库夹出来,隔得久了库里读到的是周期改写的时刻(02 章决策 301)。
    private var desiredPollInterval: TimeInterval {
        if Self.pollsFastWhileFocusLost(bundleID: qqMacQuirkBundleID, playing: isPlayingNow,
                                        directQueryTarget: MediaControlClient.focusControlContext().directQueryTarget) {
            return Self.focusLostQQPollInterval
        }
        if isPlayingNow || lastSnapshot?.isWaitingToPlay == true { return PollInterval.playing }
        if SeratoPlayerInfo.watchingForPress() { return PollInterval.playing }
        if !title.isEmpty, Self.pollsFastWhilePaused(bundleID: lastSnapshot?.bundleIdentifier,
                                                     pausedFor: pausedObservedAt.map { Date().timeIntervalSince($0) }) {
            return PollInterval.playing
        }
        // 播放器在加载下一首(`targetLoading`)时留着上一首,轮询也留在播放档,别等暂停档的慢节拍才认出新歌。
        if consecutiveNilSnapshots > 0, consecutiveNilSnapshots <= PollInterval.nilGraceTicks || nilStreakIsLoading {
            return PollInterval.playing
        }
        return title.isEmpty ? PollInterval.idle : PollInterval.paused
    }

    /// 暂停时也按播放档轮询的那一段有多长。
    public nonisolated static let fastPausedPollWindow: TimeInterval = 600

    /// 恢复播放只有 media-control 事件流一条即时信号的播放器:VOX 的通知只在换歌时发,Reamp、Pine、汽水、KKBOX、foobar2000、酷我、
    /// any-listen、波点音乐、Spotube 不发分布式通知(16 章第 21 节各自的 A4)。见 02 章决策 179、323。
    nonisolated static let singleResumeSignalBundleIDs: Set<String> = [
        PlaybackPlayer.vox, .reamp, .pinePlayer, .soda, .kkbox, .foobar2000, .kuwo, .anyListen, .bodian, .spotube,
    ].reduce(into: []) { $0.insert($1.bundleIdentifier) }

    /// 刚暂停的这一段要不要按播放档(2 秒)轮询:只对 `singleResumeSignalBundleIDs`,事件流漏了也在 2 秒内认出恢复,
    /// 不用等暂停档的 6 秒;停得久了退回暂停档。纯函数,selftest 覆盖。
    public nonisolated static func pollsFastWhilePaused(bundleID: String?, pausedFor: TimeInterval?) -> Bool {
        guard let bundleID, singleResumeSignalBundleIDs.contains(bundleID), let pausedFor, pausedFor >= 0 else { return false }
        return pausedFor < fastPausedPollWindow
    }

    private func reschedulePollTimer() {
        reschedulePollTimer(interval: PollInterval.playing)
    }

    private func reschedulePollTimer(interval: TimeInterval) {
        pollTimer?.invalidate()
        currentPollInterval = interval
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        // 留 10% 余量让系统把这一拍跟别的唤醒并在一起;歌词那一拍(scheduleTick)要准,不在这里。
        t.tolerance = interval * 0.1
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    /// 每拍 poll 末尾调:状态档位变了才重建 Timer(重建本身廉价,但没必要每拍做)。
    /// 事件唤醒(handlePlayerInfoChanged→poll)让"暂停→播放"在下一拍前就被感知,
    /// 感知到的那拍会立刻把节拍调回 2s。
    private func adjustPollCadence() {
        let desired = desiredPollInterval
        if desired != currentPollInterval { reschedulePollTimer(interval: desired) }
    }

    /// 屏幕锁上时停掉歌词那一拍。
    ///
    /// 锁屏时没有任何人在看歌词。只停这一条:2 秒 poll 必须继续跑,否则锁屏期间听的歌不会被记录、
    /// Last.fm / ListenBrainz 提交会整段丢失 —— 那是不可恢复的数据,省一点电不值当。
    public func setScreenLocked(_ locked: Bool) {
        guard screenLocked != locked else { return }
        screenLocked = locked
        logger.notice("screen \(locked ? "locked" : "unlocked", privacy: .public); word-level tick \(locked ? "paused" : "resumed", privacy: .public)")
        if locked {
            stopFastTimer()
            return
        }
        refreshBlockedCommands()
        catchUpLines() // 立刻补一拍,由它排后面的拍
    }

    /// 在播时把当前句算到此刻。锁着屏时只补这一拍,不接着排。
    public func catchUpLines() {
        if anchor != nil { fastTick() }
    }

    /// 又有界面在用播放位置了(解锁、亮屏、副屏连上):停着的播放头复查当场补一次,不等下一拍轮询。别的播放器没有停着的复查,不动。
    public func recheckSliderPosition() {
        guard isPlayingNow, let bundleID = lastSnapshot?.bundleIdentifier,
              PlayheadSliderAudience.bundleIDs.contains(bundleID) else { return }
        poll()
    }

    /// 一拍最长隔多久:漏算了某个时刻,那一样最多晚这么久变。
    private static let maximumTickInterval: TimeInterval = 1
    /// MV 插段里一拍隔多久:歌曲时间停着、偏移每一刻都在变。
    private static let holdTickInterval: TimeInterval = 0.05
    /// 排到某个时刻时多等这一点,醒来时播放位置已经越过它。
    private static let tickSlack: TimeInterval = 0.002
    private static let minimumTickInterval: TimeInterval = 0.005

    /// 歌词那一拍不按固定频率走:每拍结束时取引擎给的「下一个会变的时刻」(`LyricsSyncEngine.nextChangeMs`)、
    /// 这一行填完的时刻、下一段 MV 插段开始的时刻、听声音对出来的那一层换段的时刻里最早的一个,按播放速率换成墙钟,排一次性定时器
    /// (见 08 章决策 47)。
    /// 锁屏、没有歌词内容时不排。
    private func scheduleNextTick(atRawMs pos: Int, anchor: ProgressAnchor) {
        guard !screenLocked, syncEngine.hasContent else {
            stopFastTimer()
            return
        }
        var next = syncEngine.nextChangeMs(afterRaw: pos, trackEndMs: currentDurationMs, surfaces: Self.tickedSurfaces)
        if !currentLineFillSettled {
            let settle = settledThresholdMs - syncEngine.effectiveOffsetMs
            if settle > pos { next = min(next ?? settle, settle) }
        }
        var interval = Self.maximumTickInterval
        if let mv = musicVideoTimeline, mv.trackKey == lastSnapshot?.trackKey {
            if mv.timeline.holdsSong(atVideoMs: pos) {
                interval = Self.holdTickInterval
            } else if let start = mv.timeline.nextHoldStartMs(afterVideoMs: pos) {
                next = min(next ?? start, start)
            }
        }
        // 听声音对出来的那一层换段时偏移跟着变。
        if let start = heardSteps.first(where: { $0.fromMs > pos })?.fromMs { next = min(next ?? start, start) }
        if let next {
            let rate = anchor.rate > 0 ? anchor.rate : 1
            interval = min(interval, Double(next - pos) / 1000 / rate + Self.tickSlack)
        }
        scheduleTick(after: max(interval, Self.minimumTickInterval))
    }

    /// 排下一拍,替换掉还没到的那一拍。必须挂 .common mode,否则菜单打开 / 拖拽悬浮窗时不走。
    private func scheduleTick(after seconds: TimeInterval) {
        fastTimer?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fastTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        fastTimer = timer
    }

    /// 播放位置之外的输入变了(偏移、歌词内容、展示面宽度):在播的话下一圈运行循环补一拍,由它重排后面的拍。
    /// 一拍里面也会调到这里(MV 偏移),所以不当场跑。暂停着没有拍在跑,同样下一圈按冻结位置重选一次
    /// (暂停 ≠ 清空,08 章决策 11):不然要等下一次轮询(暂停档约 6 秒),屏上那一句跟歌词窗口对不上。
    private func retickSoon() {
        guard !screenLocked else { return }
        if anchor == nil {
            guard pausedPositionMs != nil, !pausedReselectPending else { return }
            pausedReselectPending = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pausedReselectPending = false
                    guard self.anchor == nil, self.pausedPositionMs != nil, !self.screenLocked else { return }
                    self.resolveLinesForPausedPosition()
                }
            }
            return
        }
        guard syncEngine.hasContent, !lyricLinesSuppressed else { return }
        scheduleTick(after: 0)
    }

    /// 暂停时排了那一次重选、还没跑(一圈运行循环里多处输入一起变时只跑一次)。
    private var pausedReselectPending = false

    private func stopFastTimer() {
        fastTimer?.invalidate()
        fastTimer = nil
    }

    /// 记下这个台的台卡。名字一变就落盘;封面要等取图那条路回来(台卡那一拍常常没有图)。
    private func noteRadioStationCard(name: String, hash: String, trackKey: String) {
        pendingStationCardKey = trackKey
        guard radioStationCard?.stationHash != hash || radioStationCard?.name != name else { return }
        // 换台了就整张换掉(旧台的封面扣在新台头上比没有封面更糟);同台改名只换名字、留住封面。
        let keptArtwork = radioStationCard?.stationHash == hash ? radioStationCard?.artwork : nil
        let card = RadioStationCard(stationHash: hash, name: name, artwork: keptArtwork)
        radioStationCard = card
        RadioStationCardFile.write(card)
        logger.notice("radio station card: name=\(name, privacy: .public) hasArtwork=\(keptArtwork != nil)")
    }

    /// 取图那条路拿到了图 —— 如果它属于刚才那张台卡,就补进去。
    private func noteRadioStationArtwork(_ data: Data?, forKey key: String) {
        guard let data, !data.isEmpty, key == pendingStationCardKey,
              var card = radioStationCard, card.artwork != data else { return }
        card.artwork = data
        radioStationCard = card
        RadioStationCardFile.write(card)
        if radioStationName == card.name { radioStationArtwork = data }
        logger.notice("radio station card: artwork attached bytes=\(data.count)")
    }

    /// 这一刻在放的不是这首歌本身,歌词行一律不显示,只留「口白」「广告中」这类状态:
    ///   - 电台两首歌之间主持人说话:元数据还停在上一首、表也还在走,不收的话上一首的歌词会在说话声里继续滚
    ///     (判定在 apply 里按真曲长算,见 radioTrackFinished);
    ///   - 广告:前贴片广告跟正片共用身份的播放器(Kaset、YouTube Music 的音乐视频),广告期间载着的已经是正片的
    ///     歌词,不收的话「广告中」下面会提前露出正片的第一句。
    /// 歌词那一拍、暂停时那一次解析、展示面改宽度时那一次发布都先看它。
    private var lyricLinesSuppressed: Bool { radioTrackFinished || isCurrentTrackAdBreak }

    /// 上一拍选「显示哪一句」用的位置(见 `LineSelectionHold`)。切歌、重载歌词、App 自己发起的跳转、暂停、
    /// 清空显示时清掉。
    private var lineSelectionHeldMs: Int?

    /// 把"当前该显示哪一行"这一组发布状态清干净。**只清行,不碰曲目 / 封面 / 时长** ——
    /// 那是 clearIfWasPlaying() 的活(整个停播)。逐个先比再赋:这些都是 @Published,
    /// 无条件赋值会让订阅者每拍重渲染(理由同 apply() 里那段注释)。
    private func clearLineDisplay() {
        lineSelectionHeldMs = nil
        if currentLine != nil { currentLine = nil }
        if nextLineText != nil { nextLineText = nil }
        if nextLineSide != nil { nextLineSide = nil }
        if nextLineRomanization != nil { nextLineRomanization = nil }
        if nextLineTranslation != nil { nextLineTranslation = nil }
        if nextLineWordGroups != nil { nextLineWordGroups = nil }
        if currentLineIndex != nil { currentLineIndex = nil }
        if scrollLineIndex != nil { scrollLineIndex = nil }
        if !overlappingLineIndices.isEmpty { overlappingLineIndices = [] }
        if overlayLyrics != .empty { overlayLyrics = .empty }
        if notchLyrics != .empty { notchLyrics = .empty }
        if menuBarLyrics != .empty { menuBarLyrics = .empty }
        if touchBarLyrics != .empty { touchBarLyrics = .empty }
        if compactLine != nil { compactLine = nil }
        if compactShowsPlaceholder { compactShowsPlaceholder = false }
        if compactDwellMs != nil { compactDwellMs = nil }
        if compactLeadInMs != nil { compactLeadInMs = nil }
        // 没有可显示的行,间奏点和"填色未定格"也一并归位 —— 别让上一首歌的残留值
        // 挂着(fillSettled 归 true:没有行就没有可动的填色,表该停着)。
        if currentGapIndex != nil { currentGapIndex = nil }
        if rawGapWindow != nil { rawGapWindow = nil }
        if !currentLineFillSettled { currentLineFillSettled = true }
    }

    /// 没有 anchor(暂停,或曲目还在但位置已冻结)时按冻结位置 pausedPositionMs 解一次当前歌词行;真的没有冻结位置、或引擎里
    /// 没有歌词内容时才清空。
    ///
    /// apply() 和 fastTick() 必须都走这里,别各写一份"anchor 为 nil 就清空":seek(toMs:) 末尾无条件调 fastTick()(拖动进度条时
    /// 歌词立刻跟到新位置),两份不一致的话,暂停状态下拖一次进度条,行就被清掉,要等下一次 apply()(2 秒轮询)才回来。
    ///
    /// 不要在这里另外加 currentLyricsOffsetMs:activeLine/upcomingLineText/activeLineIndex 内部都会先做 rawPosMs + offsetMs
    /// (见 LyricsSyncEngine),手动再加一次就是双倍校正。
    private func resolveLinesForPausedPosition() {
        lineSelectionHeldMs = nil
        guard let frozen = pausedPositionMs, syncEngine.hasContent, !lyricLinesSuppressed else {
            clearLineDisplay()
            return
        }
        refreshMusicVideoOffset(atRawMs: frozen)
        // 打包查询:四个值要的是同一个 posMs 的同一次定位,见 LyricsSyncEngine.tickQuery。
        let r = syncEngine.tickQuery(atMs: frozen, trackEndMs: currentDurationMs)
        if r.line != currentLine { currentLine = r.line }
        if r.compactLine != compactLine { compactLine = r.compactLine }
        if r.compactPlaceholder != compactShowsPlaceholder { compactShowsPlaceholder = r.compactPlaceholder }
        if r.compactDwellMs != compactDwellMs { compactDwellMs = r.compactDwellMs }
        if r.compactLeadInMs != compactLeadInMs { compactLeadInMs = r.compactLeadInMs }
        if r.nextText != nextLineText { nextLineText = r.nextText }
        if r.nextSide != nextLineSide { nextLineSide = r.nextSide }
        if r.nextRomanization != nextLineRomanization { nextLineRomanization = r.nextRomanization }
        if r.nextTranslation != nextLineTranslation { nextLineTranslation = r.nextTranslation }
        if r.nextWordGroups != nextLineWordGroups { nextLineWordGroups = r.nextWordGroups }
        if r.index != currentLineIndex { currentLineIndex = r.index }
        if r.scrollIndex != scrollLineIndex { scrollLineIndex = r.scrollIndex }
        if r.overlappingIndices != overlappingLineIndices { overlappingLineIndices = r.overlappingIndices }
        if r.gapIndex != currentGapIndex { currentGapIndex = r.gapIndex }
        if r.rawGapWindow != rawGapWindow { rawGapWindow = r.rawGapWindow }
        publishSurfaceLyrics(atRawMs: frozen)
        updateLineFillSettled(line: r.line, index: r.index, atRawMs: frozen)
    }

    /// 按「锚点外推 + `leadMs`」解一次的歌词行,给提前画的副屏用(见 `lyricsLookahead(leadMs:)`)。
    public struct LyricsLookahead: Equatable, Sendable {
        public let index: Int?
        public let scrollIndex: Int?
        public let overlappingIndices: [Int]
        public let gapIndex: Int?
        /// 下一次可能变在多少毫秒之后(播放位置时间轴);往后不会再变时 nil。
        public let nextChangeInMs: Int?
    }

    /// 同 `fastTick` 那次打包查询,只是位置提前 `leadMs`;不改这里的任何状态(引擎的定位缓存会被踢一下,只在换行前那一小段)。
    /// 没有锚点(暂停)、没有歌词内容、歌词被压着(广告、电台串场)时 nil。
    public func lyricsLookahead(leadMs: Int) -> LyricsLookahead? {
        guard let anchor, syncEngine.hasContent, !lyricLinesSuppressed else { return nil }
        let pos = anchor.extrapolatedPositionMs() + leadMs
        let r = syncEngine.tickQuery(atMs: pos, trackEndMs: currentDurationMs)
        return LyricsLookahead(index: r.index, scrollIndex: r.scrollIndex, overlappingIndices: r.overlappingIndices,
                               gapIndex: r.gapIndex, nextChangeInMs: syncEngine.nextChangeMs(afterRaw: pos, trackEndMs: currentDurationMs).map { $0 - pos })
    }

    /// 歌词那一拍发布的几个面。实时活动不在里面:它要提前取词,自己定下一次的时刻(`liveActivityLookahead`)。
    private static let tickedSurfaces = LineBreakSurface.allCases.filter { $0 != .liveActivity }

    /// 实时活动胶囊「提前一小段之后」该显示的内容。
    public struct LiveActivityLookahead: Equatable {
        public let line: SyncedLyricLine?
        /// 前奏、间奏里,没有哪一句可显示。
        public let isInterlude: Bool
        /// 从此刻起多久之后内容会变(播放位置时间轴);往后不会再变时 nil。
        public let nextChangeInMs: Int?
        /// 胶囊里接下来那一段的字。
        public let nextText: String?
        /// 点开后的卡片要的整句和前后几句;没要时 nil。
        public let card: LyricsSyncEngine.LiveActivityCardLines?
    }

    /// `cardLines`:卡片要当前句前面、后面各几句,用不着整句时给 nil。`leadMs` 按这份歌词有没有逐字时间取;暂停时不提前。没有歌词、歌词被压着(广告、电台串场)时 nil。
    /// 要先给 `.liveActivity` 报过宽度预算(`setLineLayoutBudget`)。不改这里的任何状态。
    public func liveActivityLookahead(cardLines: (before: Int, after: Int)? = nil,
                                      leadMs: (_ hasWordTiming: Bool) -> Int) -> LiveActivityLookahead? {
        guard syncEngine.hasContent, !lyricLinesSuppressed else { return nil }
        guard let pos = anchor.map({ $0.extrapolatedPositionMs() + leadMs(syncEngine.showsWordTiming) }) ?? pausedPositionMs
        else { return nil }
        let lyrics = syncEngine.surfaceTick(.liveActivity, atMs: pos, trackEndMs: currentDurationMs)
        let next = syncEngine.nextChangeMs(afterRaw: pos, trackEndMs: currentDurationMs, surfaces: [.liveActivity])
        return LiveActivityLookahead(line: lyrics.compactLine, isInterlude: lyrics.compactLine == nil,
                                     nextChangeInMs: next.map { $0 - pos }, nextText: lyrics.compactNextText,
                                     card: cardLines.map { syncEngine.liveActivityCardLines(lyrics, before: $0.before, after: $0.after) })
    }

    private func fastTick() {
        if lyricLinesSuppressed {
            clearLineDisplay()
            stopFastTimer()
            return
        }
        guard let anchor else {
            resolveLinesForPausedPosition()
            stopFastTimer()
            return
        }
        let pos = anchor.extrapolatedPositionMs()
        refreshMusicVideoOffset(atRawMs: pos)
        // 只在真的换了行/换了下一句预览时才赋值——这两个是 @Published,SwiftUI 不管
        // 新旧值是否相等,只要赋值就会通知订阅者重新渲染。逐字填色已经交给
        // TimelineView 按渲染帧频现算(不经过这两个属性),这里每一拍只是为了判断当前
        // 该显示哪一行,绝大多数 tick 其实还是同一行——无条件赋值会让悬浮窗所在的
        // LyricsOverlayView(以及任何订阅 PlaybackCoordinator 的其它 View,比如"歌词
        // 管理"窗口)整个 body 跟着每一拍都重算一遍,造成播放期间的卡顿。
        // 打包查询:当前行/下一句/行下标/间奏下标要的是同一个 pos 的同一次定位,tickQuery 让下标只算一次、还带单调窗口记忆化。
        // 选句用的位置:小幅往回纠正时停在上一拍那里(见 LineSelectionHold);填色和下一拍的时刻照实际位置。
        let selectPos = LineSelectionHold.position(raw: pos, held: lineSelectionHeldMs)
        lineSelectionHeldMs = selectPos
        let r = syncEngine.tickQuery(atMs: selectPos, trackEndMs: currentDurationMs)
        if r.line != currentLine { currentLine = r.line }
        if r.compactLine != compactLine { compactLine = r.compactLine }
        if r.compactPlaceholder != compactShowsPlaceholder { compactShowsPlaceholder = r.compactPlaceholder }
        if r.compactDwellMs != compactDwellMs { compactDwellMs = r.compactDwellMs }
        if r.compactLeadInMs != compactLeadInMs { compactLeadInMs = r.compactLeadInMs }
        if r.nextText != nextLineText { nextLineText = r.nextText }
        if r.nextSide != nextLineSide { nextLineSide = r.nextSide }
        if r.nextRomanization != nextLineRomanization { nextLineRomanization = r.nextRomanization }
        if r.nextTranslation != nextLineTranslation { nextLineTranslation = r.nextTranslation }
        if r.nextWordGroups != nextLineWordGroups { nextLineWordGroups = r.nextWordGroups }
        if r.index != currentLineIndex { currentLineIndex = r.index }
        if r.scrollIndex != scrollLineIndex { scrollLineIndex = r.scrollIndex }
        if r.overlappingIndices != overlappingLineIndices { overlappingLineIndices = r.overlappingIndices }
        if r.gapIndex != currentGapIndex { currentGapIndex = r.gapIndex }
        if r.rawGapWindow != rawGapWindow { rawGapWindow = r.rawGapWindow }
        publishSurfaceLyrics(atRawMs: selectPos)
        updateLineFillSettled(line: r.line, index: r.index, atRawMs: pos)
        scheduleNextTick(atRawMs: pos, anchor: anchor)
    }

    /// 见 currentLineFillSettled 的注释。阈值(该行从哪一毫秒起定格)是纯数值,算法在
    /// KaraokeFill.lineFillSettledMs(selftest 覆盖);这里只负责跟填色视图同一个时间基准
    /// 比较 —— 视图的 currentMs = 外推位置 + offsetMs(见 LyricsOverlayView.mainLine),
    /// 词的时间戳是歌词原始时间轴,所以这里同样要加 offsetMs 再比。
    // 阈值是行级常量(只由词/组的时间轴决定),按行记忆化:引擎的行是按下标记忆化的同一实例,`==` 走同一性快路径,换行才真的
    // 重算一次,tick 退化为一次整数比较。
    private var settledThresholdLines: [SyncedLyricLine?] = []
    private var settledThresholdIndex: Int?
    private var settledThresholdMs = 0

    private func updateLineFillSettled(line: SyncedLyricLine?, index: Int?, atRawMs rawMs: Int) {
        let settled: Bool
        if let words = line?.words {
            let lines = [line, overlayLyrics.line, notchLyrics.line, menuBarLyrics.line]
            if lines != settledThresholdLines || index != settledThresholdIndex {
                settledThresholdLines = lines
                settledThresholdIndex = index
                // 各版取最晚的:歌词窗口那一版(跟下一行重叠的行不压末字、保留真实时间,见 windowLineWords)、
                // 这一行本身,以及三个单行展示面此刻各自显示的那一句(按宽度断句时可能是几句合成的、或者拆开的
                // 一段)。按早的那版定格,别的面会在词唱完之前被定格成全填色、或者停表冻住。背景人声也逐字填色,
                // 常常唱到主句结束之后,一并算进去。
                let windowWords = index.flatMap { syncEngine.windowLineWords(at: $0) } ?? words
                var threshold = KaraokeFill.lineFillSettledMs(
                    words: windowWords + (line?.backgroundWords ?? []), groups: nil)
                // 歌词窗口里唱过的词还要再浮一段(KaraokeLift),浮到顶之前不算定格 —— 定格那一刻
                // 窗口按终态画,还在半路的词会一下跳到顶。背景人声不上浮,不算。
                threshold = max(threshold, KaraokeLift.lineSettledMs(words: windowWords))
                for shown in lines {
                    guard let shown, let shownWords = shown.words else { continue }
                    threshold = max(threshold, KaraokeFill.lineFillSettledMs(
                        words: shownWords + (shown.backgroundWords ?? []), groups: shown.wordGroups))
                }
                settledThresholdMs = threshold
            }
            // 必须用 effectiveOffsetMs(含歌词自带的 [offset:]),不能用 offsetMs:
            // settledThresholdMs 来自词时间戳(歌词原始时间轴),而"播放位置 → 歌词时间轴"
            // 的换算就是引擎那句「所有查询入口都必须用 effectiveOffsetMs」管的事;这处在引擎外面,用 offsetMs 的话带非零 [offset:]
            // 的歌"行内填色已完成"的判定会偏差相应毫秒数。
            settled = rawMs + syncEngine.effectiveOffsetMs >= settledThresholdMs
        } else {
            settled = true
            settledThresholdLines = []
        }
        if settled != currentLineFillSettled { currentLineFillSettled = settled }
    }

    /// `clearIfWasPlaying` 要不要清:在播,或者还留着这首歌的任何痕迹(曲名、曲目 key、暂停位置、锚点)。纯函数,selftest 覆盖。
    public nonisolated static func hasTrackStateToClear(isPlaying: Bool, title: String, lastKey: String,
                                                        pausedPositionMs: Int?, hasAnchor: Bool) -> Bool {
        isPlaying || !title.isEmpty || !lastKey.isEmpty || pausedPositionMs != nil || hasAnchor
    }

    /// 把这一拍认定的播放状态交给 `PlaybackStatePublisher`(写 `lyrimuse-playback-state.json`,引擎读)。
    /// 每拍轮询的出口与拖动之后各调一次;保活由发布方自己的计时器做,不走这里。
    /// 身份按引擎的口径清洗(`EnrichCacheKeys.cleanTag`),位置不含歌词偏移。
    private func publishPlaybackState(now: Date = Date()) {
        // 模拟播放不写给引擎(引擎据此打卡、推送):引擎照旧当在放模拟之前那首,保活由发布方自己续。正在放的本地文件
        // 由模拟深链自己设(DebugDeepLinks)。
        guard !PlaybackSimulation.isActive else { return }
        guard !title.isEmpty, let snapshot = lastSnapshot else {
            NowPlayingLocalFileModel.shared.update(nil)
            PlaybackStatePublisher.shared.publish(.idle(), now: now)
            return
        }
        let clean = EnrichCacheKeys.cleanTag
        let bundleID = snapshot.bundleIdentifier ?? ""
        let provenance = lastProvenance.flatMap { $0.bundleID == bundleID ? $0 : nil }
        let positionSecs: Double? = isPlayingNow
            ? anchor.map { Double($0.extrapolatedPositionMs(now: now)) / 1000 }
            : pausedPositionMs.map { Double($0) / 1000 }
        let radio = snapshot.isRadio == true
            ? PlaybackStateFile.Radio(stationHash: currentStationHash ?? "", stationName: radioStationName,
                                      talkBreak: isRadioTalkBreak, stationCard: radioStationCardActive)
            : nil
        let tags = PlaybackStateFile.Tags(title: clean(title), artist: clean(artist), album: clean(album))
        // 单集换到的那一拍就写明是有声内容,不等收尾那次判定:引擎看到没有这一位的先当歌去搜词。
        let spotifyEpisode = SpotifyEpisodes.episode(snapshot) != nil
        let trackPrefix = "spotify:track:"
        let spotifyTrackID = spotifyNotificationHint.flatMap { hint -> String? in
            guard bundleID == PlaybackPlayer.spotify.bundleIdentifier,
                  hint.matches(title: snapshot.title, artist: snapshot.artist),
                  hint.trackID.hasPrefix(trackPrefix) else { return nil }
            let id = String(hint.trackID.dropFirst(trackPrefix.count))
            return id.isEmpty ? nil : id
        } ?? webSpotifyTrackID.flatMap { web -> String? in
            web.key == snapshot.identityKey && web.bundleID == bundleID ? web.id : nil
        }
        // Spotify 网页版这一条是歌还是播客单集还没认出来:照常立刻写给引擎,只标上「还没认出来」。拿到曲目 ID 就一定是歌。
        let spokenPending = !spotifyEpisode && spotifyTrackID == nil
            && SpotifyWebEpisodeProbe.shared.undecided(bundleID: snapshot.bundleIdentifier, now: now)
        let appleLibraryTrack = bundleID == PlaybackPlayer.appleMusic.bundleIdentifier
            ? AppleMusicLocalFile.current(artist: snapshot.artist ?? "", title: snapshot.title ?? "",
                                          catalogTrackID: provenance?.identifiers?.catalogTrackID)
            : nil
        var input = PlaybackStateFile.Input(
            player: bundleID, title: tags.title, artist: tags.artist, album: tags.album,
            raw: provenance?.raw ?? tags, appliedFixRev: provenance?.appliedFixRev ?? 0,
            playing: isPlayingNow, durationSecs: snapshot.duration,
            catalogTrackID: provenance?.identifiers?.catalogTrackID
                ?? (bundleID == SeratoPlayerInfo.bundleID
                    ? SeratoPlayerInfo.currentAppleMusicCatalogID(artist: snapshot.artist ?? "", title: snapshot.title ?? "")
                    : nil),
            trackNumber: provenance?.identifiers?.trackNumber,
            mediaType: provenance?.identifiers?.mediaType,
            musicVideo: isMusicVideo, radio: radio,
            ad: isCurrentTrackAdBreak && !Self.adSharesTrackIdentity(bundleID: bundleID), positionSecs: positionSecs,
            spotifyTrackID: spotifyTrackID,
            amazonTrackID: bundleID == PlaybackPlayer.amazonMusic.bundleIdentifier
                ? AmazonMusicLogWatcher.shared.logTrackID(
                    forTrackKey: MediaControlSnapshot.trackKey(artist: snapshot.artist, title: snapshot.title))
                : nil,
            youtubeMusicVideoID: Self.youtubeMusicVideoID(bundleID: bundleID, trackKey: snapshot.trackKey),
            localFile: bundleID == VoxPlayerInfo.bundleID
                ? VoxPlayerInfo.currentFilePath(artist: snapshot.artist ?? "", title: snapshot.title ?? "")
                : bundleID == AudirvanaPlayerInfo.bundleID
                ? AudirvanaPlayerInfo.currentFilePath(artist: snapshot.artist ?? "", title: snapshot.title ?? "")
                : bundleID == SeratoPlayerInfo.bundleID
                ? SeratoPlayerInfo.currentFilePath(artist: snapshot.artist ?? "", title: snapshot.title ?? "")
                : bundleID == PinePlayerInfo.bundleID
                ? PinePlayerInfo.currentFilePath(artist: snapshot.artist ?? "", title: snapshot.title ?? "")
                : bundleID == PlaybackPlayer.appleMusic.bundleIdentifier
                ? appleLibraryTrack?.path
                : bundleID == AnyListenPlayerInfo.bundleID
                ? AnyListenPlayerInfo.currentFilePath(artist: snapshot.artist ?? "", title: snapshot.title ?? "")
                : PlayerTitleSplit.currentFilePath(bundleID: bundleID, artist: snapshot.artist ?? "",
                                                   title: snapshot.title ?? "")
                    ?? PlayerOpenFile.currentFilePath(bundleID: bundleID, artist: snapshot.artist ?? "",
                                                      title: snapshot.title ?? "")
                    ?? (bundleID == SwinsianPlayerInfo.bundleID
                        ? SwinsianPlayerInfo.currentFilePath(rawTitle: snapshot.title) : nil),
            spoken: spotifyEpisode
                ? true : Self.spokenAudioPlayers.contains(bundleID) && spokenAudioKey == snapshot.identityKey
                ? spokenAudioVerdict : nil,
            spokenPending: spokenPending ? true : nil,
            appleCatalogStream: appleLibraryTrack?.catalogStream == true ? true : nil,
            stream: lastSnapshotReportsStream ? true : nil,
            rate: PlaybackStateFile.playbackRate(bundleID: bundleID, anchorRate: anchor?.rate, spotifyEpisode: spotifyEpisode))
        // 换歌途中算在放、位置停着:引擎照 1 倍推会多计几秒收听。
        if snapshot.isChangingTrack == true { input.rate = 0 }
        NowPlayingLocalFileModel.shared.update(input.localFile.map { NowPlayingLocalFile(player: bundleID, path: $0) })
        followLocalFileArtwork(path: input.localFile, snapshot: snapshot)
        PlaybackStatePublisher.shared.publish(input, now: now)
    }

    // nil 快照(真的没有任何曲目在加载)和"有曲目但不是 Apple Music"共用同一套清理。
    //
    // title/artist/album 一起清:暂停根本不走这条路径(暂停时 media-control 仍然给出一份带曲目的快照,playing=false,走的是
    // apply(),曲目信息本来就留着),能走到这里的只有"真的什么都没在放"。只清歌词不清曲目的话,一张专辑放完之后"歌词窗口"会停在
    // 一个半吊子状态:曲名歌手还在,封面变回占位音符、配色没了、歌词列表空了写着"无歌词",看着像坏了而不是像停了。别的界面早就
    // 防过空标题:菜单栏那条 `if !coordinator.title.isEmpty` 直接不显示这一行,灵动岛 `poller.title.isEmpty ? "♪" : poller.title`
    // 回退成音符。
    //
    // allLines/artworkData 也要清:LyricsWindowView 判断"有没有内容可展示"用的是 `allLines.isEmpty`,不清空这个数组,"歌词窗口"
    // 会无限期冻结显示停播前那首歌的完整歌词列表和封面模糊背景,直到下一次真正播放新曲目。
    //
    // 条件不能只看 isPlayingNow:「先暂停、再退出播放器 / 暂停后 stop」恰好走到这里,而这时 isPlayingNow 早就是 false,只看它的话
    // 整段什么都不做,播放器都关了,悬浮窗、灵动岛、歌词窗口还一直挂着那首暂停的歌。条件是「还有这首歌的任何残留」;清完这几样
    // 都空了,之后每拍再进来什么都不做。
    private func clearIfWasPlaying() {
        if Self.hasTrackStateToClear(isPlaying: isPlayingNow, title: title, lastKey: lastKey,
                                     pausedPositionMs: pausedPositionMs, hasAnchor: anchor != nil) {
            isPlayingNow = false
            if isWaitingToPlay { isWaitingToPlay = false }
            anchor = nil
            currentLine = nil
            nextLineText = nil
            nextLineSide = nil
            nextLineRomanization = nil
            nextLineTranslation = nil
            nextLineWordGroups = nil
            currentLineIndex = nil
            scrollLineIndex = nil
            overlappingLineIndices = []
            overlayLyrics = .empty
            notchLyrics = .empty
            menuBarLyrics = .empty
            touchBarLyrics = .empty
            compactLine = nil
            compactShowsPlaceholder = false
            compactDwellMs = nil
            compactLeadInMs = nil
            allLines = []
            lyricsGapMarkers = []
            currentGapIndex = nil
            rawGapWindow = nil
            if !currentLineFillSettled { currentLineFillSettled = true }
            artworkData = nil
            artworkAverageHex = nil
            if spotifyArtworkURL != nil { spotifyArtworkURL = nil }
            if webPageArtworkURL != nil { webPageArtworkURL = nil }
            if webPageVideoFrameURL != nil { webPageVideoFrameURL = nil }
            clearMusicVideoTimeline()
            pausedPositionMs = nil
            currentDurationMs = nil
            // 曲目本身也清掉,理由见上面那段。跟着一起清的还有"这首歌"的几个判定 ——
            // 留着的话停播之后空状态会写成「纯音乐」/「广告中」这种明显不对的文案。
            if !title.isEmpty { title = "" }
            if !artist.isEmpty { artist = "" }
            if !album.isEmpty { album = "" }
            if !youtubeMusicAlbum.isEmpty { youtubeMusicAlbum = "" }
            if youtubeMusicIsMV { youtubeMusicIsMV = false }
            musicVideoKey = nil
            if isMusicVideo { isMusicVideo = false }
            if hasLyricsContent { hasLyricsContent = false }
            if isCurrentTrackInstrumental { isCurrentTrackInstrumental = false }
            if currentTrackHasNoLyrics { currentTrackHasNoLyrics = false }
            if currentTrackUsesTranscript { currentTrackUsesTranscript = false }
            if episodeInsertedAds != nil { episodeInsertedAds = nil }
            if isCurrentTrackAdBreak { isCurrentTrackAdBreak = false }
            if adCountdown != .track { adCountdown = .track }
            // 等值闸快照必须一起失效:上面把 allLines 等发布状态清空了,而引擎/缓存文件
            // 里的内容还是原样 —— 不失效的话,同一首歌再次播放时 reloadCurrentLyrics 会被
            // 内容等值闸吞掉,allLines 永远回不来(闸只保证"引擎状态不用重算",保证不了
            // "发布状态还在")。
            lastReloadSnapshot = nil
            // lastKey 必须一起清空,否则上面清掉的 allLines/artworkData 再也回不来。
            //
            // apply() 里重建这两样的两条路径都只在**换歌**时才跑:
            // reloadCurrentLyrics() 的条件是 `trackChanged || !syncEngine.hasContent`,
            // 而 syncEngine 在这里并没有被卸载、hasContent 仍是 true;取封面那条更是只有
            // `if trackChanged`。而 trackChanged 是 `key != lastKey` —— 不清 lastKey 的话,
            // 同一首歌恢复播放时 trackChanged 就是 false,两条路径全部跳过,"歌词窗口"会
            // 一直停在 allLines 为空的"无歌词"占位态、灵动岛也一直没有封面,直到用户换一
            // 首歌为止;而桌面悬浮歌词因为直接读 syncEngine(见 fastTick),显示的却是正常
            // 的,两个窗口互相矛盾。
            //
            // 这条路径不罕见:Music.app 退出、播放列表放完进入 stopped、以及选了 QQ 音乐/
            // 网易云/Spotify/自动识别时被别的 App(比如网页视频)抢走一次系统 Now Playing
            // 焦点,都会让快照变成 nil 走到这里。
            lastKey = ""
            // 位置追踪的私有状态也要一起断链:不清的话,
            // "上一首还在播"这份陈旧状态会一直活着,中断(焦点被抢/退出/stopped)之后
            // 另起的一首歌若恰好落进自然切歌窗口(|overrun|≤4 且假偏置落 (0.05,2.5]),
            // 会被伪判成 gapless 自然切歌、种下最多 2.5s 的假偏置且整曲不自愈——改动前
            // 换歌分支无条件采信读数,这份陈旧状态才是无害的。
            posWasPlaying = false
            posPrevWall = nil
            posPrevDurationSecs = 0
            posLateAnchorProbedElapsed = nil
            setReportedBias(0, anchorElapsed: nil)
            stopFastTimer()
        }
    }

    // poll 之间乱序完成的保护:每次 Timer 触发都新起一个 Task,内部子进程调用(几十~上百毫秒,权限弹窗/系统繁忙时可能明显变慢)
    // 之间没有任何互斥,较早发起的一次如果比较晚发起的一次更慢完成,会在 apply() 里用一份过期快照覆盖掉刚生效的新快照,标题/歌词
    // 短暂跳回上一首歌。用单调递增的世代号标记"这是第几次发起的轮询",子进程返回后只在"比已经生效的那一轮更新"时才继续走
    // apply()/clearIfWasPlaying()(见 pollResultIsCurrent)。跟 fetchArtworkForCurrentTrack() 用 expectedKey 做的事是同一个模式,
    // 只是这里换歌与否都要防护,不能用 trackKey 当世代标识。
    //
    // poll 有两个调用方(2 秒轮询 Timer + playerInfo 通知补查,见 handlePlayerInfoChanged),这道防护保护的是"任意两次 poll() 的
    // 返回乱序",跟谁触发的无关。通知补查跟定时轮询挨得很近时,后发起的那次赢,先发起的那次结果被丢弃,正是想要的行为。
    private var pollGeneration = 0
    /// 单飞:同一时刻只有一轮 poll 在飞,在飞时来的请求合并成回来后补跑一次(见 PollSingleFlight)。
    private var pollFlight = PollSingleFlight()

    /// 阻塞的子进程调用(media-control / osascript 往返,最坏等满超时再补 SIGKILL)不放进 Swift 的协作线程池:那个池子
    /// 只有 CPU 核数那么多线程,几次卡住的调用就能占满,取封面、算颜色、广告复核全跟着排队(探针实测十几秒)。
    /// 轮询单飞,一条串行队列就够;取封面另走一条,两边互不排队。
    private nonisolated static let pollQueue = DispatchQueue(label: "lyrimuse.playback.poll", qos: .userInitiated)
    // 取封面跟轮询同一档:换歌那一刻就要看到,utility 档在机器满载时会被排到后面。
    private nonisolated static let artworkQueue = DispatchQueue(label: "lyrimuse.playback.artwork", qos: .userInitiated)

    nonisolated static func runOffPool<T: Sendable>(_ queue: DispatchQueue, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    /// 一轮 poll 收尾:放开单飞,期间有人要过就立刻补跑。
    private func finishPoll() {
        refreshPlaybackControlsWithheld()
        refreshBlockedCommands()
        refreshSpokenAudio()
        refreshPlayerSubtitles()
        syncKasetWebWatch()
        if pollFlight.finish() { poll() }
    }

    /// QQ 音乐这一首是不是有声节目:每拍轮询收尾看一次。缓存里有了这首的 QQ 歌曲页才问得了;判出来就当场重写一次播放状态。
    private func refreshSpokenAudio() {
        let spotifyEpisode = SpotifyEpisodes.episode(lastSnapshot) != nil
        guard !title.isEmpty, let snapshot = lastSnapshot,
              spotifyEpisode || Self.spokenAudioPlayers.contains(snapshot.bundleIdentifier ?? "") else {
            spokenAudioKey = nil
            spokenAudioVerdict = nil
            if isCurrentTrackSpokenAudio { isCurrentTrackSpokenAudio = false }
            return
        }
        let key = snapshot.identityKey
        if key != spokenAudioKey {
            spokenAudioKey = key
            spokenAudioKeySince = Date()
            spokenAudioVerdict = nil
            if isCurrentTrackSpokenAudio { isCurrentTrackSpokenAudio = false }
        }
        guard spokenAudioVerdict == nil else { return }
        if spotifyEpisode || PlayerSubtitles.carriesSubtitles(bundleID: snapshot.bundleIdentifier)
            || snapshot.bundleIdentifier == PlaybackPlayer.applePodcasts.bundleIdentifier {
            applySpokenAudio(true, mid: "subtitles")
            publishPlaybackState()
            return
        }
        if snapshot.bundleIdentifier == PlaybackPlayer.kugou.bundleIdentifier {
            // 酷狗:引擎开播时读它的队列判,结论跟着这一首的缓存条目过来(见 EnrichCacheReader.kugouSpokenVerdict)。
            guard let verdict = EnrichCacheReader.kugouSpokenVerdict(artist: artist, title: title, album: album) else { return }
            applySpokenAudio(verdict, mid: "kugou")
            if verdict { publishPlaybackState() }
            return
        }
        if snapshot.bundleIdentifier == PlaybackPlayer.kuwo.bundleIdentifier {
            // 酷我:会话没报专辑的,引擎问酷我它所在的专辑判,结论跟着这一首的缓存条目过来(见 EnrichCacheReader.kuwoSpokenVerdict)。
            guard let verdict = EnrichCacheReader.kuwoSpokenVerdict(artist: artist, title: title, album: album) else { return }
            applySpokenAudio(verdict, mid: "kuwo")
            if verdict { publishPlaybackState() }
            return
        }
        if snapshot.bundleIdentifier == BodianPlayerInfo.bundleID {
            guard let verdict = EnrichCacheReader.bodianSpokenVerdict(artist: artist, title: title, album: album) else { return }
            applySpokenAudio(verdict, mid: "bodian")
            if verdict { publishPlaybackState() }
            return
        }
        guard let mid = EnrichCacheReader.platformLinks(artist: artist, title: title, album: album)?.qqSong
                .flatMap({ PlatformLinks.qqSongMID(songPage: $0.absoluteString) }) else { return }
        if let known = QQSpokenAudio.shared.cached(mid: mid) { return applySpokenAudio(known, mid: mid) }
        QQSpokenAudio.shared.classify(mid: mid) { [weak self] verdict in
            Task { @MainActor [weak self] in
                guard let self, self.spokenAudioKey == key, self.spokenAudioVerdict == nil else { return }
                self.applySpokenAudio(verdict, mid: mid)
                self.publishPlaybackState()
            }
        }
    }

    /// 听书播放器又来了一句字幕(`PlayerSubtitles.revision` 变了)、「播客」放行的单集、Spotify 的播客单集换了文字稿(`ApplePodcastTranscripts.revision`):
    /// 按新的重载这一集的歌词。
    private var playerSubtitlesRevision = -1
    /// 文字稿的时间挪过了、或者收起了:当场重载,不等下一拍轮询。
    public func transcriptTimingChanged() { refreshPlayerSubtitles() }
    private func refreshPlayerSubtitles() {
        let ads = SpotifyEpisodes.episode(lastSnapshot)?.insertedAds(follows: TranscriptAlignment.isEnabled)
        if ads != episodeInsertedAds { episodeInsertedAds = ads }
        let bundleID = lastSnapshot?.bundleIdentifier
        let revision: Int
        if PlayerSubtitles.carriesSubtitles(bundleID: bundleID) {
            revision = PlayerSubtitles.revision
        } else if bundleID == PlaybackPlayer.applePodcasts.bundleIdentifier || SpotifyEpisodes.episode(lastSnapshot) != nil {
            revision = ApplePodcastTranscripts.revision
        } else {
            return
        }
        guard revision != playerSubtitlesRevision else { return }
        playerSubtitlesRevision = revision
        reloadCurrentLyrics()
    }

    private func applySpokenAudio(_ verdict: Bool, mid: String) {
        spokenAudioVerdict = verdict
        if verdict != isCurrentTrackSpokenAudio { isCurrentTrackSpokenAudio = verdict }
        if verdict {
            logger.notice("spoken audio: id=\(mid, privacy: .public) title=\(self.title, privacy: .public), showing subtitles, not reported as a song")
        }
    }

    /// 播放控制此刻会不会被拦下,变了才发布。
    private func refreshPlaybackControlsWithheld() {
        let withheld = (playbackControlsWithheldOverride ?? MusicPlaybackController.controlsWithheld()) ? (lastResolvedBundleID ?? "") : nil
        if withheld != playbackControlsWithheldBundleID { playbackControlsWithheldBundleID = withheld }
    }

    private nonisolated static let commandQueue = DispatchQueue(label: "lyrimuse.playback.commands", qos: .utility)
    private var commandGate = PlayerCommandGate()
    /// 正在后台读指令标记,读完才读下一次。
    private var commandReadInFlight = false
    private var blockedCommandsOverride: Set<PlayerCommand>?

    /// 每拍轮询收尾看一次播放器把哪几条指令标成了不可用,变了才发布。读在后台队列上,不占轮询那条;在放的不归它管
    /// (内置播放器、内置网页平台、模拟播放、没有曲目)就清空、不读。
    private func refreshBlockedCommands() {
        if let blockedCommandsOverride {
            publishBlockedCommands(blockedCommandsOverride)
            return
        }
        guard !title.isEmpty, !PlaybackSimulation.isActive, let bundleID = lastResolvedBundleID,
              PlayerCommandAvailability.applies(
                toBundleID: bundleID, webPlatformID: BrowserPositionProbe.shared.playingPlatformID(forBundleID: bundleID)) else {
            commandGate = PlayerCommandGate()
            publishBlockedCommands([])
            return
        }
        let track = lastKey
        commandGate.follow(player: bundleID, track: track, playing: isPlayingNow, locked: screenLocked, now: Date())
        publishBlockedCommands(commandGate.blocked)
        guard !commandReadInFlight, commandGate.needsRead(now: Date()) else { return }
        commandReadInFlight = true
        let reportedTitle = shownRawTags?.title ?? EnrichCacheKeys.cleanTag(title)
        Task {
            let reading = await Self.runOffPool(Self.commandQueue) {
                NowPlayingClientsProbe.commandSessions(forBundleID: bundleID)
                    .flatMap { PlayerCommandAvailability.blocked(in: $0, title: reportedTitle) }
            }
            self.finishCommandRead(reading, player: bundleID, track: track)
        }
    }

    /// 读回来时已经换了播放器或换了歌,这份不用。等确认的不等下一拍轮询(暂停时 6 秒才一拍),满 `confirmAfter` 就再读一次。
    private func finishCommandRead(_ reading: Set<PlayerCommand>?, player: String, track: String) {
        commandReadInFlight = false
        guard blockedCommandsOverride == nil, player == lastResolvedBundleID, track == lastKey else { return }
        let wasConfirming = commandGate.isConfirming
        commandGate.note(reading, now: Date())
        publishBlockedCommands(commandGate.blocked)
        guard commandGate.isConfirming, !wasConfirming else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(PlayerCommandGate.confirmAfter + 0.05))
            self?.refreshBlockedCommands()
        }
    }

    private func publishBlockedCommands(_ next: Set<PlayerCommand>) {
        guard next != blockedCommands else { return }
        blockedCommands = next
        logger.notice("player commands unavailable: [\(next.map(\.name).sorted().joined(separator: ","), privacy: .public)] player=\(self.lastResolvedBundleID ?? "-", privacy: .public)")
    }

    /// 本机验证用(`debug/player-commands`):当作播放器把这几条标成了不可用,不看是哪个播放器、不等防抖;nil 交还给真实读数。
    /// 当场刷新一次。这几条真发指令时同样不发。
    public func setBlockedCommandsOverride(_ blocked: Set<PlayerCommand>?) {
        blockedCommandsOverride = blocked
        refreshBlockedCommands()
    }

    public var hasBlockedCommandsOverride: Bool { blockedCommandsOverride != nil }

    private var playbackControlsWithheldOverride: Bool?

    /// 本机验证用(`debug/controls-withheld`):播放控制当作被拦下(true)/ 没拦下(false),nil 交还给真实判定。只改展示,
    /// 真发指令照旧走 `MusicPlaybackController` 自己的判定。当场刷新一次,不等下一拍轮询。
    public func setPlaybackControlsWithheldOverride(_ withheld: Bool?) {
        playbackControlsWithheldOverride = withheld
        refreshPlaybackControlsWithheld()
        logger.notice("playback controls withheld override \(withheld.map { $0 ? "on" : "off" } ?? "auto", privacy: .public)")
    }

    public var hasPlaybackControlsWithheldOverride: Bool { playbackControlsWithheldOverride != nil }

    /// Kaset 是当前播放器(在放、暂停着都算)时盯着它内嵌网页那份会话,换了播放器、停了不盯。每拍轮询收尾调。
    private func syncKasetWebWatch() {
        let kaset = !title.isEmpty && lastSnapshot?.bundleIdentifier == PlaybackPlayer.kaset.bundleIdentifier
        kasetWebWatcher?.watch(bundleID: kaset ? PlaybackPlayer.kaset.bundleIdentifier : nil)
    }

    /// 最近一次被采用的那一轮的世代号。
    private var pollAppliedGeneration = 0
    /// 这一轮及更早发起的一律作废(seek 时记下,见 `seek(toMs:)`)。
    private var pollInvalidatedThrough = 0

    /// 一轮 poll 的结果还能不能用:比已采用的那轮新,且不是 seek 之前发起的。
    /// 别写成「必须是最后发起的那一轮」:每轮都比轮询间隔慢时(自动化权限弹窗挂着,Spotify 的 osascript
    /// 每次都等满 5 秒超时,而轮询 2 秒一轮),每个结果回来时都已经有更晚的一轮在飞,全被丢掉,
    /// 界面一直空着(见 02 章决策 63)。纯函数,selftest 直接覆盖。
    public nonisolated static func pollResultIsCurrent(generation: Int, appliedGeneration: Int,
                                                       invalidatedThrough: Int) -> Bool {
        generation > appliedGeneration && generation > invalidatedThrough
    }

    /// 连续多少次 poll() 拿到了 nil 快照,给下面"snapshot failed"那行判断该不该打日志用:只在状态刚变成这样(从"有快照"变成
    /// "没有")时打一次;状态持续存在时(比如权限真的被收回了)每隔约 5 分钟(`% 30` × 10s 空闲档)再打一次,不完全沉默。每拍都打
    /// 的话,空闲档 10s 一拍,一晚上挂机就是几百条一模一样的行,能占到诊断导出 24 小时日志的三成,把有用的信号淹没掉。
    private var consecutiveNilSnapshots = 0
    /// 这一串连续拿不到快照是从哪一刻开始的。焦点那一档的宽限按秒算,见
    /// `MediaControlClient.focusHeldGraceSeconds`。
    private var nilStreakStartedAt: Date?
    /// 这一串空快照的原因是播放器在加载下一首(`MediaControlClient.SnapshotFailure.targetLoading`)。
    private var nilStreakIsLoading = false
    /// 「要查的播放器在出声、却没有任何 App 在报 Now Playing」那行日志的节流,见 `PlayerReportingDiagnostics`。
    private var unreportedOutputThrottle = PlayerReportingDiagnostics.UnreportedOutputThrottle()
    /// 同一状态持续多久提示去看播放器自己的开关,见 `PlayerReportingDiagnostics.reportingSwitchCauses`。
    private var reportingSwitchHintTimer = PlayerReportingDiagnostics.ReportingSwitchHintTimer()

    private func poll() {
        guard pollFlight.begin() else { return }
        pollGeneration += 1
        let generation = pollGeneration
        // 同步阻塞调用(内部 fork 子进程等待退出),挪到专用队列上跑,不卡主线程、不占协作线程池(见 pollQueue)。
        // 失败原因跟快照在同一条队列上一起取:它是 MediaControlClient 的全局量,回到主线程再读就可能已经不是这一轮的。
        // 歌词缓存那几份文件的状态也在这条队列上取好,这一拍主线程上的缓存查询都用它,不碰盘(见 14 章决策 252)。
        Task {
            var diskScope: EnrichCacheReader.DiskScope?
            defer {
                self.finishPoll()
                if let diskScope { EnrichCacheReader.leaveDiskState(diskScope) }
            }
            let diskHint = EnrichCacheReader.diskHint
            let polled: (MediaControlSnapshot?, MediaControlClient.SnapshotProvenance?, MediaControlClient.SnapshotFailure?,
                         [(name: String, bundleID: String)], [String], EnrichCacheReader.DiskState)
            if let simulated = PlaybackSimulation.current {
                // 模拟播放(见 14 章决策 98)时不读播放器,这一拍按模拟那一份造。
                let disk = await Self.runOffPool(Self.pollQueue) { EnrichCacheReader.readDiskState(hint: diskHint) }
                polled = (simulated.snapshot(at: Date()), nil, nil, [], [], disk)
            } else {
                polled = await Self.runOffPool(Self.pollQueue) {
                    let fetched = MediaControlClient.fetchSnapshotWithProvenance()
                    let failure = MediaControlClient.lastSnapshotFailure
                    // 没有任何 App 在报时顺带看要查的播放器在不在出声,只读 CoreAudio 进程对象、不起子进程。
                    let outputting = fetched.snapshot == nil && failure == .nobodyReporting
                        ? PlayerReportingDiagnostics.outputtingBundleIDs() : []
                    let unreported = PlayerReportingDiagnostics.outputtingPlayers(
                        selected: PlaybackPlayerPreference.selected, outputting: outputting)
                    let switchHint = PlayerReportingDiagnostics.reportingSwitchCandidates(unreported: unreported,
                                                                                          outputting: outputting)
                    return (fetched.snapshot, fetched.provenance, failure, unreported, switchHint,
                            EnrichCacheReader.readDiskState(hint: diskHint))
                }
            }
            let (snapshot, provenance, snapshotFailure, unreportedOutput, switchHintCandidates, disk) = polled
            diskScope = EnrichCacheReader.enterDiskState(disk)
            guard Self.pollResultIsCurrent(generation: generation, appliedGeneration: self.pollAppliedGeneration,
                                           invalidatedThrough: self.pollInvalidatedThrough) else {
                logger.debug("poll result discarded: stale generation (\(generation) vs applied \(self.pollAppliedGeneration), invalidated through \(self.pollInvalidatedThrough))")
                return
            }
            self.pollAppliedGeneration = generation
            // 没有播放器在放时走不到 apply:空闲页等着补上一首的封面,版本得在这里推进。
            if snapshot == nil { self.advanceEnrichContentVersion() }
            let dueUnreported = self.unreportedOutputThrottle.due(unreportedOutput.map(\.bundleID), now: Date())
            for player in unreportedOutput where dueUnreported.contains(player.bundleID) {
                logger.notice("\(player.name, privacy: .public) (\(player.bundleID, privacy: .public)) is outputting audio but not reporting Now Playing")
            }
            for bundleID in self.reportingSwitchHintTimer.due(switchHintCandidates, now: Date()) {
                logger.notice("\(bundleID, privacy: .public) kept outputting audio without reporting Now Playing; hinting its reporting switch")
                NotificationCenter.default.post(name: PlayerReportingDiagnostics.reportingSwitchHintNotification, object: nil,
                                                userInfo: [PlayerReportingDiagnostics.reportingSwitchBundleIDKey: bundleID])
            }
            guard let snapshot else {
                // 返回 nil 不只是"调用失败"(比如没有"自动化"权限),更常见的是真的没有
                // 任何曲目在加载(比如 Music.app 处于 stopped 而不是 paused——paused 时
                // 仍会给一个 playing=false 的正常快照,只有"压根没曲目"才会是 nil)。必须
                // 清理播放状态(anchor=nil 时清 currentLine/nextLineText+停快速计时器,
                // 加 isPlayingNow=false),否则从"正在播放"切到这种 nil 快照时,状态栏/
                // 悬浮窗会卡在停播前那一刻不会自己恢复。曲目信息(title/artist/album)也一起清,理由见 clearIfWasPlaying。
                self.consecutiveNilSnapshots += 1
                if self.nilStreakStartedAt == nil { self.nilStreakStartedAt = Date() }
                if self.consecutiveNilSnapshots == 1 || self.consecutiveNilSnapshots % 30 == 0 {
                    // logger.error(_:) 吃的是 OSLogMessage,只认编译期字符串插值,不能用
                    // `+` 拼运行时 String——先把可变的那半拼成局部变量,再一次性插值进去。
                    let streakSuffix = self.consecutiveNilSnapshots > 1
                        ? " streak=\(self.consecutiveNilSnapshots)" : ""
                    // 说出具体是哪一种(枚举见 MediaControlClient.SnapshotFailure):几种原因合成一句话的话,诊断日志里只有这一句时
                    // 指不出任何方向。
                    let reason = snapshotFailure?.rawValue ?? "unknown"
                    // notice 而不是 error:这多数时候是正常状态(Music 没开 / 没曲目在放),
                    // 落盘留线索就够,不该在 error 级别里跟真正的故障混在一起。后缀显式 .public ——
                    // 默认 private 会把它打成 <private>,24 小时日志里 36 条全是 <private> 尾巴。
                    logger.notice("snapshot failed: \(reason, privacy: .public)\(streakSuffix, privacy: .public)")
                }
                // 单拍 nil 不清状态:判据与代价见
                // MediaControlClient.nilSnapshotClearsState。屏上是收掉的模拟留下的那首时不留(PlaybackSimulation.isLeftover)。
                let failure = snapshotFailure
                self.nilStreakIsLoading = failure == .targetLoading
                let nilStreakSeconds = Date().timeIntervalSince(self.nilStreakStartedAt ?? Date())
                if PlaybackSimulation.isLeftover(shownBundleID: self.lastSnapshot?.bundleIdentifier)
                    || MediaControlClient.nilSnapshotClearsState(
                    consecutiveNilCount: self.consecutiveNilSnapshots,
                    failure: failure, nilStreakSeconds: nilStreakSeconds) {
                    clearIfWasPlaying()
                    self.publishPlaybackState()
                } else {
                    if MediaControlClient.isFocusHeldElsewhere(failure), self.consecutiveNilSnapshots == 1 {
                        // 进入这一档时打一次(不是每拍),口径同 MediaControlClient 那条 fallback notice。
                        let grace = Int(MediaControlClient.focusHeldGraceSeconds)
                        logger.notice("focus held by another app; holding playback state (grace \(grace, privacy: .public)s)")
                    }
                    PlaybackStatePublisher.shared.setHolding(true)
                }
                self.adjustPollCadence()
                return
            }
            if self.consecutiveNilSnapshots > 0 {
                logger.notice("snapshot recovered after \(self.consecutiveNilSnapshots) consecutive failures")
                self.consecutiveNilSnapshots = 0
                self.nilStreakStartedAt = nil
                self.nilStreakIsLoading = false
            }
            // isMusicApp 现在直接由 MediaControlClient 硬编码为 true(只在真的问到
            // Music.app 自己的当前曲目时才会返回非 nil 快照,不再是系统级 Now Playing
            // 焦点判断)——这个 guard 仍然保留,当作一层保险。
            guard snapshot.isMusicApp == true else {
                logger.debug("snapshot ignored: not Apple Music (isMusicApp=\(String(describing: snapshot.isMusicApp)))")
                clearIfWasPlaying()
                self.publishPlaybackState()
                self.adjustPollCadence()
                return
            }
            // 撕裂快照按住:这一拍整份不采纳,屏上、发布状态都停在上一首(见 TornTrackHold)。
            let tornCurrent = self.title.isEmpty ? nil : self.lastSnapshot.map(TornTrackHold.Fields.init)
            switch self.tornHold.decide(current: tornCurrent, next: TornTrackHold.Fields(snapshot), now: Date()) {
            case .holdStarted:
                logger.notice("now playing: holding \(snapshot.title ?? "", privacy: .public) — torn snapshot (the title changed, the rest or the duration is still the previous track's)")
                self.adjustPollCadence()
                return
            case .holding:
                self.adjustPollCadence()
                return
            case .released:
                logger.notice("now playing: releasing \(snapshot.title ?? "", privacy: .public) after \(Int(TornTrackHold.maxHold))s — the torn shape persisted")
            case .accept:
                break
            }
            logger.debug("snapshot ok: playing=\(snapshot.playing == true)")
            self.lastProvenance = provenance
            self.apply(self.holdingPausedSeek(snapshot, now: Date()))
            self.pollAfterPausedSeekHold(snapshot)
            self.publishPlaybackState()
            // 状态落定后按播放态调轮询档位(播放 2s/暂停 6s/空闲 10s,见 PollInterval)。
            self.adjustPollCadence()
        }
    }

    /// 在后台读 `EngineStatus`(按 mtime 缓存,常态是一次 stat)、看一眼引擎常驻进程在不在(`EngineDaemonProbe`,不起子进程),
    /// 回到主线程才更新 `engineNetworkDown` / `engineNotRunning`。主线程上 stat 碰上磁盘卡住就是几秒的卡顿(14 章决策 194)。
    /// 只有这一处读它们,一次只在飞一个,结果按派出顺序落下。这两项只给界面说状态,位置、换歌判断都不读它们。
    private func refreshEngineHealth() {
        guard !engineStatusReadInFlight else { return }
        engineStatusReadInFlight = true
        Task.detached(priority: .utility) { [weak self] in
            let down = EngineStatus.networkLooksDown
            let present = EngineDaemonProbe.daemonPID() != nil
            await self?.finishEngineStatusRead(down, daemonPresent: present)
        }
    }

    private func finishEngineStatusRead(_ down: Bool, daemonPresent: Bool) {
        engineStatusReadInFlight = false
        if down != engineNetworkDown { engineNetworkDown = down }
        let present = engineDaemonPresenceOverride ?? daemonPresent
        let notRunning = engineLiveness.observe(daemonPresent: present, now: ProcessInfo.processInfo.systemUptime)
        if notRunning != engineNotRunning {
            engineNotRunning = notRunning
            logger.notice("engine liveness: \(notRunning ? "daemon absent past the grace period, showing not running" : "daemon back", privacy: .public)")
        }
    }

    /// 本机验证用(`debug/engine-alive`):把常驻进程的探测结果当成在(true)/ 不在(false),nil 交还给真实探测。
    /// 宽限和拍数照常算,验得到「刚不在时不报、满宽限才报、回来立刻清」。
    public func setEngineDaemonPresenceOverride(_ present: Bool?) {
        engineDaemonPresenceOverride = present
        logger.notice("engine liveness: presence override \(present.map { $0 ? "present" : "absent" } ?? "auto", privacy: .public)")
    }

    private func apply(_ rawSnapshot: MediaControlSnapshot) {
        // 电台的分母:系统报的 `duration` 是**整档节目**的(实测 3390.122s = 56 分半),
        // 而位置已经在 MediaControlClient 里换成了单曲口径(见 RadioTrackClock)。分母不跟着换,
        // 灵动岛和歌词窗口就会显示成「2:29 / 56:30」—— 这是明显的自相矛盾。
        // 真曲长由引擎从 Apple 目录查到(实测把 3390.122 纠成 226.283)并写进歌词缓存,这里读出来替换。
        //
        // 缓存里还没有这首歌时(刚换曲、歌词还在解析)**保留快照自己那份**,绝不置 0:
        // 进度锚点按 durationMs 夹位置(ProgressClock),0 会把位置钉死在开头、整档没有歌词
        // 代价只是换曲后头几秒分母偏大,缓存一落地自己纠正。
        //
        // 放在 apply 最前面而不是 MediaControlClient 里:EnrichCacheReader 是 @MainActor 隔离的,
        // 快照那条路是 nonisolated,够不着。
        // 这一拍之后所有针对这首的缓存查询都按它的时长挑同名不同录音的变体(见 EnrichCacheReader.matchedKey)。
        // 电台的系统时长是整档节目,不给。MV 也不给:引擎对 MV 按「时长未知」解析(snapshot.lyricsDurationSecs),
        // 只用基条目、从不建时长变体;这边照传视频时长的话,听过音频版的歌再看 MV,视频时长跟基条目差出 12% 以上,
        // 就去找一个引擎永远不会建的 `~durN`,整首一直在转圈。是不是 MV 按下面同一套判据(这一拍还没更新 musicVideoKey)。
        let playingMusicVideo = Self.musicVideoTrackKey(previous: musicVideoKey, currentKey: rawSnapshot.trackKey,
                                                        markedMusicVideo: rawSnapshot.isMusicVideo == true,
                                                        unmarkedMusicVideo: Self.snapshotSaysNotMusicVideo(rawSnapshot))
            == rawSnapshot.trackKey
        EnrichCacheReader.notePlayingDuration(
            artist: rawSnapshot.artist ?? "", title: rawSnapshot.title ?? "", album: rawSnapshot.album ?? "",
            secs: Self.lyricsLookupDuration(isRadio: rawSnapshot.isRadio == true, isMusicVideo: playingMusicVideo,
                                            bundleID: rawSnapshot.bundleIdentifier, duration: rawSnapshot.duration))
        var snapshot = rawSnapshot
        // Reamp、VOX 的电台流同样没有曲长,起点推算过(`PlayerTitleSplit.streamClockKnown`)的才拿缓存里的曲长建锚点;
        // 缓存里没有曲长时退到歌词判决记下的那首的时长(引擎不给它回填)。
        let streamClock = PlayerTitleSplit.streamClockKnown(
            bundleID: rawSnapshot.bundleIdentifier, duration: rawSnapshot.duration, elapsed: rawSnapshot.elapsedTime)
        if rawSnapshot.isRadio == true || streamClock,
           let cached = EnrichCacheReader.trackDurationSecs(
               artist: rawSnapshot.artist ?? "", title: rawSnapshot.title ?? "", album: rawSnapshot.album ?? "",
               allowsLyricsMatch: streamClock),
           cached > 0, cached != rawSnapshot.duration {
            snapshot = rawSnapshot.withDuration(cached)
        }
        // 台卡:开台那一刻系统会先推一张 **artist 为空、title 就是台名**的载荷(实测三次:
        // `|NCT 127`、`|YEONJUN`、`|petal radio`,enrich key 的第一段是歌手)。这是**唯一**能拿到
        // 台名台标的时机 —— 口白期间系统一个字段都不变(整段 61 秒的口白都是这样)。
        // 判据与理由见 RadioStationCard。
        let stationHash = MediaControlClient.currentRadioStationHash()
        if stationHash != nil, !radioStationCardLoaded {
            radioStationCardLoaded = true
            radioStationCard = RadioStationCardFile.load()
        }
        let stationCardName = stationHash.flatMap {
            RadioStationCardFile.stationName(isRadio: snapshot.isRadio == true, stationHash: $0,
                                             title: snapshot.title, artist: snapshot.artist)
        }
        if let hash = stationHash, let name = stationCardName {
            noteRadioStationCard(name: name, hash: hash, trackKey: snapshot.trackKey)
        }
        // 这首歌放完了没有(电台专用,判据见 RadioTrackClock.passedTrackEnd)。位置用快照里那份
        // **没被夹过**的原始值:进度锚点的 extrapolatedPositionMs 会把位置夹在 [0, duration],
        // 从那边永远看不到"越过曲长"。时长拿不到时 passedTrackEnd 返回 false,不会误收。
        // 台卡期间同样「不是歌」。开台那几十秒系统把台名当一首歌推过来(实测 33.4 秒),
        // 不拦的话歌词那一格会一路走到「搜索歌词中…」再到「暂无歌词」。收进同一个标记 = 三个展示面
        // 一起显示「口白」+ 台名台标,不用各自再判一次。引擎那侧有同判据的对应守卫
        // (`radioStationCard`,不把台卡写进歌词缓存)。
        let finished = stationCardName != nil || RadioTrackClock.passedTrackEnd(
            position: snapshot.isRadio == true ? (snapshot.elapsedTime ?? 0) : 0,
            durationSecs: snapshot.isRadio == true ? snapshot.duration : nil)
        // 这一刻在放哪个台 —— 电台时间轴校准按「台 + 曲目」记(见 LyricsOffsetStore.radioOffsets),
        // 所以要把它留到 nudge / applyOffsets 用得着的地方。不是电台就是 nil。
        if currentStationHash != stationHash { currentStationHash = stationHash }
        let station = RadioStationCardFile.card(radioStationCard, forStation: stationHash)
        if station?.name != radioStationName { radioStationName = station?.name }
        if station?.artwork != radioStationArtwork { radioStationArtwork = station?.artwork }
        if finished != isRadioTalkBreak { isRadioTalkBreak = finished }
        radioStationCardActive = stationCardName != nil
        if finished != radioTrackFinished {
            radioTrackFinished = finished
            // 只在翻转时打一行。这个判定要靠歌词缓存里的真曲长,缓存没命中时 duration 还是整档
            // 节目那个大数、判定恒 false —— 那种"安静地不生效"只有日志看得见。
            logger.notice("radio track finished=\(finished) card=\(stationCardName != nil) pos=\(snapshot.elapsedTime ?? -1, format: .fixed(precision: 1)) dur=\(snapshot.duration ?? -1, format: .fixed(precision: 1))")
        }
        lastSnapshotReportsStream = PlaybackStateFile.reportsStream(bundleID: rawSnapshot.bundleIdentifier,
                                                                    duration: rawSnapshot.duration)
        lastSnapshot = snapshot
        scheduleRepublishCheck(dueBy: snapshot.republishDueBy)
        // title/artist/album/isPlayingNow 只在真的变化时才赋值——理由跟 fastTick() 里
        // currentLine/nextLineText/currentLineIndex 的既有注释完全一样:这几个都是
        // @Published,Combine 不管新旧值是否相等,只要赋值就会通知订阅者。同一首歌播放期间
        // 这四个字段每 2 秒轮询其实拿到的都是同一份值,无条件赋值会让"歌词窗口"(以及任何
        // 订阅 PlaybackCoordinator 的其它 View)的整个 body 跟着每 2 秒重算一次——
        // 歌词窗口的封面模糊背景就会每 2 秒重新解码 + 重新高斯模糊(下面的 anchor 同理,两处都得只在变化时赋值)。
        let newTitle = snapshot.title ?? ""
        if newTitle != title { title = newTitle }
        let newArtist = snapshot.artist ?? ""
        if newArtist != artist { artist = newArtist }
        let newAlbum = snapshot.album ?? ""
        if newAlbum != album { album = newAlbum }
        let newListedAlbum = newAlbum.isEmpty && !newTitle.isEmpty
            ? EnrichCacheReader.youtubeMusicAlbum(artist: newArtist, title: newTitle, album: newAlbum) ?? "" : ""
        if newListedAlbum != youtubeMusicAlbum { youtubeMusicAlbum = newListedAlbum }
        let newListedMV = newAlbum.isEmpty && newListedAlbum.isEmpty && !newTitle.isEmpty
            && EnrichCacheReader.youtubeMusicIsMV(artist: newArtist, title: newTitle, album: newAlbum)
        if newListedMV != youtubeMusicIsMV { youtubeMusicIsMV = newListedMV }
        musicVideoKey = Self.musicVideoTrackKey(previous: musicVideoKey, currentKey: snapshot.trackKey,
                                                markedMusicVideo: snapshot.isMusicVideo == true,
                                                unmarkedMusicVideo: Self.snapshotSaysNotMusicVideo(snapshot))
        let newIsMusicVideo = musicVideoKey == snapshot.trackKey
        if newIsMusicVideo != isMusicVideo { isMusicVideo = newIsMusicVideo }
        let newIsPlayingNow = snapshot.playing == true
        if newIsPlayingNow != isPlayingNow { isPlayingNow = newIsPlayingNow }
        if newIsPlayingNow { pausedObservedAt = nil } else if pausedObservedAt == nil { pausedObservedAt = Date() }
        let newIsWaitingToPlay = snapshot.isWaitingToPlay == true
        if newIsWaitingToPlay != isWaitingToPlay { isWaitingToPlay = newIsWaitingToPlay }
        // 当前 / 停播前最后认下来的播放器,测试播放也写:歌词管理手动搜索「与当前播放器同源」加分、「切换到播放器」读它。
        // 停播页「继续播放 / 打开 X」读的是下面跟「上次在听」一起写的 np:lastTrackPlayerBundleID(12 章决策 103)。
        // 落 UserDefaults,只在值变化时写,2 秒轮询不刷盘。
        let bid = snapshot.bundleIdentifier ?? ""
        if !bid.isEmpty, !newTitle.isEmpty, bid != lastPersistedPlayerBundleID, !PlaybackSimulation.isActive {
            UserDefaults.standard.set(bid, forKey: "np:lastPlayerBundleID")
            lastPersistedPlayerBundleID = bid
        }
        // 广告判定必须在下面 np:lastTrack* 落盘**之前**算出来:那几个键是"上次在听什么"
        // (停播页的唱片 hero、待机页、歌词窗口都读它),一段广告不该被记成上次在听的歌。
        // YT Music 的广告会走到这里(为了让 UI 能显示「广告中」,见 YouTubeMusicAdProbe.Gate.acceptAsAd),所以这道保护要在这里做。
        // 判定语义见下面 isCurrentTrackAdBreak 那一段。
        let isSpotifyNative = snapshot.bundleIdentifier == PlaybackPlayer.spotify.bundleIdentifier
        // 播客单集认出来时就知道不是广告,也没有专辑名:不套字段启发式,换曲那一拍也不用再问 URI。
        let isSpotifyEpisode = isSpotifyNative && SpotifyEpisodes.episode(snapshot) != nil
        let isSpotifyWeb = BrowserPositionProbe.shared.isPaired(bundleID: snapshot.bundleIdentifier, platformID: "spotifyWeb")
        // YouTube Music 网页版的广告:它的字段形状跟"真歌但没报专辑名"分不开
        // (广告的 artist 是**广告主频道名**、非空,album 空),所以下面那套 adByFields 启发式
        // 对它无效 —— 判据只能来自页面本身。这里读的正是 MediaControlClient 刚用过的同一份
        // 探针缓存(同一个 key、同一把锁),两边不会得出不同结论。
        let youTubeMusicAdKey = YouTubeMusicAdProbe.trackKey(artist: snapshot.artist, title: snapshot.title)
        // 用 showsAdBadge 而不是 `!= .song`:判定**缺失**时绝不能点亮「广告中」,
        // 否则探针一超时就会在真歌上贴广告标签。方向与 gate 相反,理由见它的头注。
        // 读的是 **badge 口径**(`cachedBadgeVerdict`，02 章决策 #26):只靠裸标题撑起来的
        // 广告判定在这里算「拿不准」(nil)。换歌那两三秒页面标题就是裸的「YouTube Music」,而 YT Music
        // 首次发布元数据常常不带 album、会被 MediaControlClient 那道闸踢一次探针 —— 恰好探到,弱 ad 就
        // 缓存到了下一首歌的 key 下,下一拍换曲按当下判定定初值,整首真歌被贴「广告中」。gate 那边仍按任一命中即广告。
        let youTubeMusicVerdict = YouTubeMusicAdProbe.shared.cachedBadgeVerdict(forKey: youTubeMusicAdKey)
        // Spotify 网页版只认页面的正向证据(`SpotifyWebAdProbe` 判成广告),不套原生那套"album 空 / artist 空 / 标题「—」"字段
        // 启发式:`isSpotifyWeb` 只说明"这个浏览器配对过 Spotify 网页版",不说明此刻在放的是 Spotify(一个浏览器可以同时配对
        // spotifyWeb 和 youtubeMusic),YT Music 里 album 为空的 MV(MV 常常不报专辑名)会被"album 空即广告"整首标成「广告中」。
        // 网页版广告的形状(artist 空)本来就只有在 `SpotifyWebAdProbe` 判成广告时才过得了 MediaControlClient 那道闸(见
        // spotifyWebAdAccepted),这里读同一份缓存,两边口径一致;原生 Spotify 的启发式 + AppleScript 复核原样不动。
        let spotifyWebVerdict: SpotifyWebAdProbe.Verdict? = isSpotifyWeb
            ? SpotifyWebAdProbe.shared.cachedVerdict(
                forKey: SpotifyWebAdProbe.trackKey(artist: snapshot.artist, title: snapshot.title))
            : nil
        let playerSaysAd = Self.playerSaysAd(snapshot, spotifyNotice: isSpotifyEpisode ? nil : spotifyNotificationHint)
        let adByFields = Self.adBreakByFields(
            isSpotifyNative: isSpotifyNative && !isSpotifyEpisode, title: newTitle, artist: newArtist, album: newAlbum,
            youTubeMusicVerdict: youTubeMusicVerdict, spotifyWebVerdict: spotifyWebVerdict,
            playerSaysAd: playerSaysAd)
        // 原生 Spotify 的广告常常伪装成正常歌曲字段,字段启发式认不出:Spotify 刚广播的通知(同步,换曲那一拍就在)
        // 说是广告就不写;通知没到、要等 AppleScript 复核的那条是异步的,确认之后由 revertLastTrackAfterAd 把写进去的撤回。
        // 同一首已经确认是广告的(isCurrentTrackAdBreak 同曲只往 true 棘轮),之后几拍也不写。
        let spotifyNoticeSaysAd = isSpotifyNative
            && (spotifyNotificationHint.map { $0.isAd && $0.matches(title: snapshot.title, artist: snapshot.artist) } ?? false)
        let knownAdThisTrack = isCurrentTrackAdBreak && snapshot.identityKey == lastKey
        // 测试播放同样不记成「上次在听」,下面两处落盘共用这一拍的判定(见 12 章决策 102)。
        let parkedBefore = lastTrackRecordGate.parked
        let recordsLastTrack = !newTitle.isEmpty
            && lastTrackRecordGate.allows(track: snapshot.trackKey, bundle: bid, artist: newArtist, title: newTitle,
                                          playing: newIsPlayingNow, now: Date())
        if lastTrackRecordGate.parked != parkedBefore {
            UserDefaults.standard.set(lastTrackRecordGate.parked.json, forKey: Self.parkedTestTracksDefaultsKey)
        }
        if !newTitle.isEmpty, !adByFields, !spotifyNoticeSaysAd, !knownAdThisTrack, recordsLastTrack,
           newTitle != lastPersistedTrackTitle || (!bid.isEmpty && bid != lastPersistedTrackPlayerBundleID),
           !PlaybackSimulation.isActive {
            let defaults = UserDefaults.standard
            lastTrackBeforeWrite = (key: snapshot.trackKey,
                                    title: defaults.string(forKey: "np:lastTrackTitle"),
                                    artist: defaults.string(forKey: "np:lastTrackArtist"),
                                    album: defaults.string(forKey: "np:lastTrackAlbum"),
                                    player: defaults.string(forKey: "np:lastTrackPlayerBundleID"),
                                    playedAt: defaults.object(forKey: "np:lastTrackPlayedAt") as? Double,
                                    persistedTitle: lastPersistedTrackTitle,
                                    persistedPlayer: lastPersistedTrackPlayerBundleID)
            UserDefaults.standard.set(newTitle, forKey: "np:lastTrackTitle")
            UserDefaults.standard.set(newArtist, forKey: "np:lastTrackArtist")
            // 专辑才补上(停播页的唱片 hero 要显示「歌手 · 专辑」)。它跟着
            // 曲名一起写、不单独判变化:同一首歌的专辑不会中途变,而换歌必然触发这个分支。
            // 旧安装第一次打开新版停播页时这个键还不存在 —— 消费方按「空就只显示歌手」处理。
            UserDefaults.standard.set(newAlbum, forKey: "np:lastTrackAlbum")
            // 这首是哪家放的,停播页「继续播放 / 打开 X」指它。只在这里跟三键一起写,两边不会一个是测试曲、一个是真歌。
            if !bid.isEmpty {
                UserDefaults.standard.set(bid, forKey: "np:lastTrackPlayerBundleID")
                lastPersistedTrackPlayerBundleID = bid
            }
            lastPersistedTrackTitle = newTitle
        }
        // 菜单栏面板停播卡的「上次播放 · 时间」:最后一次真在放这首的时刻。换歌那一拍写一次,之后在放时最多每分钟写一次。
        // 只在真在放时写:App 重启后认到同一首暂停着的歌,不能把时刻刷成重启那一刻。
        if newIsPlayingNow, !newTitle.isEmpty, !adByFields, !spotifyNoticeSaysAd, !knownAdThisTrack, recordsLastTrack,
           !PlaybackSimulation.isActive {
            let now = Date()
            if snapshot.trackKey != lastPlayedAtWrite.key || now.timeIntervalSince(lastPlayedAtWrite.at) >= 60 {
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "np:lastTrackPlayedAt")
                lastPlayedAtWrite = (snapshot.trackKey, now)
            }
        }
        // Spotify 广告插播判断(URI 权威;拿不到 URI 时字段启发式 + 同曲棘轮 + AppleScript 复核)。
        // 不能每一拍都按"当下字段"重判:广告字段会闪变(开播 album 空、几拍后补齐),看走眼的那几拍 UI 会退回"歌名 + 搜索歌词中"。
        // 换曲那一拍按加宽的启发式(album 空/artist 空/标题「—」)定初值,同曲期间字段只往 true 棘轮、不回落;是原生 Spotify 就再异步
        // 问一次本尊(`spotify url` 前缀是权威分类,广告可以带全 artist/title/album 骗过启发式),结果回来仍是这首才采纳。结论写进
        // 播放状态的 ad,引擎不另判、只认它(上报、搜歌词都按它挡)。
        //
        // 网页版:Spotify 网页版只认 `SpotifyWebAdProbe` 的正向证据(广告样本 `album="" artist="" title="广告" duration≈30s`),
        // 不按"配对过 spotifyWeb"套原生那套启发式:配对关系不等于此刻在放 Spotify(一个浏览器可能两个平台都配了),会把 YT Music 里
        // 没有专辑名的 MV 整首判成广告。YouTube Music 网页版的广告 artist 是广告主频道名、非空,跟"真歌但没报专辑名"在字段上分不开,
        // 只能问页面(`YouTubeMusicAdProbe` 异步查、结果进缓存)。判据收在 `adBreakByFields`(纯函数,selftest 钉着)。
        //
        // isSpotifyNative/isSpotifyWeb/youTubeMusicVerdict/adByFields 几个局部量在上面 np: 落盘那段之前就算好了(广告不该被记成
        // "上次在听"),这里直接用。
        // 同曲棘轮有一个例外:YouTube Music 的音乐视频前贴片广告不是独立的 now-playing 条目,它在 `#movie_player` 里放、
        // MediaSession 元数据却一直是这首歌自己的,于是页面判定会在同一个 key 下先 ad 后 song。只往 true 棘轮的话,前贴片一过、
        // 整首 MV 都挂着「广告中」。所以页面明确说是歌(`.song`,不是 nil)时允许回落;原生 Spotify 只有 URI 明确说是歌才回落,
        // 字段变齐了不算(广告字段会闪变)。状态机收在 nextAdBreakState 里,selftest 钉着。
        // 原生 Spotify 的 pageVerdict 只来自 URI 的结论,不读 YT Music 探针;浏览器播放一律传 YT Music 探针的判定,不能按
        // isSpotifyWeb 置 nil:那会让配对了 Spotify 网页版的浏览器里的 YT Music MV 在前贴片放完后回落不了。
        // 「是不是新曲」跟 lastKey 用同一把尺子(identityKey):拿 trackKey 比的话,署名不可信的播放器两者恒不相等,每拍都算新曲,
        // 同曲期间只往「广告」方向棘轮的规则就失效了。
        let nextAd = Self.nextAdBreakState(
            previous: isCurrentTrackAdBreak, isNewTrack: snapshot.identityKey != lastKey,
            adByFields: adByFields,
            pageVerdict: Self.playerAdVerdict(playerSaysAd) ?? (isSpotifyNative ? nil : youTubeMusicVerdict))
        if isCurrentTrackAdBreak != nextAd { isCurrentTrackAdBreak = nextAd }
        // 广告计数跟着广告态一起收:不在广告里就必须是 nil,否则下一首歌会挂着
        // 上一次插播的「1/2」。读的是**同一份缓存**(`cachedReading`),不额外踢探针 —— 它跟
        // 上面那条 `cachedBadgeVerdict` 是同一次读数的两个字段,不会出现"判定说广告、计数
        // 却来自另一拍"的错位。徽章从 1/2 翻到 2/2 最多滞后一个探测周期(广告期间 5 秒一探),
        // 可以接受:为一个装饰性计数把 AppleEvent 往返频率翻倍不值。
        // Pear Desktop 的计数是跳广告门槛遍历它的辅助功能树时顺手读的徽章(`PearDesktopAdSkip.adSlot`)。
        let nextAdSlot = nextAd
            ? (PearDesktopAdSkip.isPear(snapshot.bundleIdentifier)
                ? PearDesktopAdSkip.adSlot()
                : YouTubeMusicAdProbe.shared.cachedReading(forKey: youTubeMusicAdKey)?.adSlot)
            : nil
        if currentAdSlot != nextAdSlot { currentAdSlot = nextAdSlot }
        let nextCountdown = AdCountdown.next(
            isAdBreak: nextAd, sharesIdentity: Self.adSharesTrackIdentity(bundleID: snapshot.bundleIdentifier),
            adDuration: snapshot.adDuration, adElapsed: snapshot.adElapsed, capturedAt: snapshot.capturedAt ?? Date(),
            previous: adCountdown, sameTrack: snapshot.identityKey == lastKey)
        if adCountdown != nextCountdown { adCountdown = nextCountdown }
        // 只要「广告中」还亮着、而且是浏览器播放,就**每拍**再踢一次 YT Music 探针(决策 #26)。
        // 只在 MediaControlClient 那道闸"album 为空"时才踢的话:YT Music 首次发布元数据常常不带 album、几百毫秒后重发才带上,
        // 重发之后基础守卫直接放行、再没有地方去问页面,状态机等的那个 `.song` 永远不会来;60 秒可读期一过判定变 nil、按「保持」
        // 走,整首歌挂着「广告中」直到换歌(决策 25 的"广告 5 秒再探"在这条路上没人触发)。kickIfNeeded 内部按判定分档(广告 5 秒
        // 一探、歌 60 秒不动),真广告期间也就是每 5 秒一次往返。不踢的情况:原生 Spotify(它按自己的
        // URI 判,不看网页);`spotifyWebVerdict == .ad`(那是 Spotify 网页广告,
        // 去问 YT Music 标签页只会 NOTFOUND 白烧一次往返);非浏览器 bundle 在 kickIfNeeded 里自然 no-op。
        if nextAd, !isSpotifyNative, spotifyWebVerdict != .ad {
            YouTubeMusicAdProbe.shared.kickIfNeeded(
                bundleIdentifier: snapshot.bundleIdentifier, key: youTubeMusicAdKey,
                title: snapshot.title, playing: snapshot.playing != false)
        }
        // 暂停着的浏览器播放:进度探测不跑,面板角标「是哪个网页平台」的证据另外补(见 identifyIfNeeded)。
        if snapshot.playing != true {
            BrowserPositionProbe.shared.identifyIfNeeded(
                bundleIdentifier: snapshot.bundleIdentifier, key: snapshot.identityKey, title: newTitle)
        }
        // 权威复核只对原生客户端有意义(`spotify url` 与通知里的 Track ID 都是原生 App 才有,网页版没有这
        // 两个接口)——网页版只吃字段启发式本身的结果。URI 已经有结论的不用再问;说不上来的先问 Spotify 自己刚广播的通知、
        // 对不上才退回 osascript,见 spotifyNativeAdCheckForNewTrack。
        if snapshot.identityKey != lastKey, isSpotifyNative, !isSpotifyEpisode, playerSaysAd == nil {
            if !adByFields {
                spotifyNativeAdCheckForNewTrack(snapshot: snapshot)
            } else {
                // 字段启发式判中、又没有这一条的通知(App 启动时它已经在放):缺标签的本地文件、没认出来的播客单集 / DJ 口播也长这样,
                // 问一次 URI 才分得清,见 classifySpotifyViaAppleScript。
                classifySpotifyViaAppleScript(forKey: snapshot.trackKey, title: snapshot.title, artist: snapshot.artist)
            }
        }

        // identityKey 而不是 trackKey:署名不可信的播放器要把署名剔出身份,否则换歌头几秒
        // 身份会抖好几次(见 MediaControlSnapshot.identityKey)。封面核对那边用的是同一把尺子。
        let key = snapshot.identityKey
        let trackChanged = key != lastKey
        // 必须在这里留一份旧 key:下面 `lastKey = key` 之后,`lastKey` 就等于 `key` 了,
        // 到浏览器探针那一段(`if trackChanged`)再读它只会读到新值。留它是为了让探针的
        // "重新开放额度"日志能分辨这次到底是**真换歌**(旧 key 非空、跟新的不一样)还是
        // **中断后重新接上**(旧 key 为空 —— 快照变 nil 那条路径把 lastKey 清成了 "",
        // 见上面 `lastKey = ""` 一带)。
        let previousKey = lastKey
        // 同一首歌播到中途,引擎还可能给它补出译文、或者换上一份更好的歌词(见引擎的 backfillTranslation / retryLyricsUpgrade /
        // rescoreLyrics)。所以每拍都按 mtime 看一次,不只在换歌或"完全没歌词"时才重读:否则中途补上的东西要等下一次换歌才看得到。
        //
        // 别加"已经有译文了就不用再盯"这类闸门:译文不只会从无到有,还会被顶替。网易云先给一份固定中文的社区译文("已有译文"成立、
        // 不再盯了),采集器随后判定它语言跟设置对不上、机翻成英文写回去,而这边已经不看了,界面就一直停在那份中文上。
        //
        // 代价是可控的:mtime 只是一次 stat,而重新解析只在文件真的被改写时发生 —— 那时候
        // 下一次 lookup() 本来也要重新解析(EnrichCacheReader 自己就是按 mtime 缓存的)。
        // 跟下面读 enrich cache 的 mtime 挂在同一个节拍上(每次快照,约 2s 一次)。
        // 「网络不通」状态文件和引擎常驻进程同一节拍在后台看、看完再更新 engineNetworkDown / engineNotRunning(见 refreshEngineHealth)。
        refreshEngineHealth()

        // 每拍先让 Reader 推进内容(mtime 变了在后台解码,见 refreshIfNeeded 注释),触发
        // 键用**已解码代**的版本而不是文件即时 mtime——stale 返回窗口里拿文件 mtime 触发
        // 会提前吃掉这次变化,后台解码完成后就再没有东西触发 reload 了。
        EnrichCacheReader.refreshIfNeeded()
        // 先无条件推进对外那个信号 —— 它的消费方(高清封面重查)关心的是"缓存内容变了",
        // 跟下面那个 reload 是否触发无关(reload 还看 trackChanged/hasContent)。
        let enrichMTime = advanceEnrichContentVersion()
        // 缓存被内存压力让出、正在后台重建时,同一首歌不因为"版本变了"去重灌:那一拍 lookup 拿不到东西,
        // 重灌只会把引擎里好好的歌词换成空的;重建完 onContentAdopted 捅的那一拍再来。换歌照常走。
        // 宽松索引还在后台建、这首又没精确命中时同理:这会儿的「查不到」不作数(见 isAwaitingLookupIndexes)。
        let enrichRebuilding = EnrichCacheReader.isRebuilding || (!trackChanged && EnrichCacheReader.isAwaitingLookupIndexes(
            artist: snapshot.artist ?? "", title: snapshot.title ?? "", album: snapshot.album ?? ""))
        if trackChanged || ((!syncEngine.hasContent || enrichMTime != lastEnrichMTime) && !enrichRebuilding) {
            if trackChanged {
                logger.notice("track changed: \(snapshot.artist ?? "", privacy: .public) - \(snapshot.title ?? "", privacy: .public)")
                TrackChangeSettle.shared.trackChanged()
                if snapshot.bundleIdentifier == PlaybackPlayer.lxMusic.bundleIdentifier {
                    let title = snapshot.title, artist = snapshot.artist
                    Task.detached(priority: .utility) { LXMusicPlayLater.noteStartedPlaying(title: title, artist: artist) }
                }
                // 上一首的图床地址跟着换歌走;新地址要等探针 2.5s 后带回来(见 spotifyArtworkURL)。
                if spotifyArtworkURL != nil { spotifyArtworkURL = nil }
                if webPageArtworkURL != nil { webPageArtworkURL = nil }
                if webPageVideoFrameURL != nil { webPageVideoFrameURL = nil }
                webSpotifyTrackID = nil
                if artworkIsPlaceholder { artworkIsPlaceholder = false }
                clearMusicVideoTimeline()
            }
            lastKey = key
            lastEnrichMTime = enrichMTime
            reloadCurrentLyrics()
            if !trackChanged { recheckMusicVideoTimelineIfLyricsChanged(forKey: snapshot.trackKey) }
        }
        // Kaset、Pear Desktop 放的是视频版:跟网页播放器一样按 SponsorBlock 片段换算时间轴(同一首只查一次,见 noteMusicVideo)。
        // 要排在上面换歌清时间轴之后,不然换歌那一拍记下的「查过了」被清掉,下一拍再查一次。
        if isMusicVideo,
           let videoID = Self.youtubeMusicVideoID(bundleID: snapshot.bundleIdentifier, trackKey: snapshot.trackKey) {
            noteMusicVideo(videoID: videoID, forKey: snapshot.trackKey)
        }
        // 换了播放器也要重算偏移 —— 上面那个 reload 的触发条件是「换歌 / 没内容 / 缓存变了」,
        // **不含**"播放器变了"。而 trackKey 只由 歌手|歌名 决定:.auto 档下焦点在两个 App 之间
        // 切、或两个播放器放同名曲目时,曲目没"变"、内容也在,于是 applyOffsets 不跑,新播放器
        // 会继续套用**上一个播放器**那一档 —— 正是"把浏览器的补偿套到 Apple Music 上"这个
        // effectiveOffset 注释里明写要防的形态(加播放器维度时发现)。
        //
        // 放在 reload 判断之后:换歌那一支已经经 reloadCurrentLyrics → applyOffsets 算过一遍,
        // 这里只补"没换歌但换了播放器"这一种情况,不重复跑。
        let bundleID = snapshot.bundleIdentifier
        // 换歌、换播放器都记一笔(同一天同一个播放器在 TelemetryActivity 里去重):只在换播放器时记,连着几天只用一个播放器就只记到第一天。
        if trackChanged || bundleID != lastAppliedBundleID {
            TelemetryActivity.shared.notePlayer(bundleID: bundleID)
            TelemetryFirstDay.shared.notePlayerDetected()
        }
        if bundleID != lastAppliedBundleID {
            lastAppliedBundleID = bundleID
            // 同一首换了播放器:这个播放器有它自家那份时换成它(PlayerLyricsVersion),正文没变时 reload 自己早退。
            if !trackChanged, syncEngine.hasContent {
                reloadCurrentLyrics()
                applyOffsets()
            }
        }
        // 同一首歌 Music.app 晚一拍才报出实际在放那一版的时长,空间音频偏移跟着重算(换歌那一支已经算过)。
        if !trackChanged, syncEngine.hasContent, currentSpatialAudioOffsetMs() != spatialAudioOffsetMs { applyOffsets() }

        if trackChanged {
            // 换歌时**不再**立即清空上一首歌的封面。
            //
            // 立即清空造成的后果比"背景多显示上一首模糊图"严重得多——"歌词窗口"的背景、
            // 文字颜色、封面占位
            // 全都挂在 artworkData != nil 上(见 LyricsWindowView.hasArtworkBackground),
            // 一清空,整扇窗从"封面模糊底 + 白色文字"整体回落到"系统默认背景 + 主文字色",
            // 浅色外观下就是**整窗白闪一下**,而封面取图有真实的、可感知的延迟(fork 子进程
            // + 管道读取 + base64 解码)。相比之下"背景多显示 200~500ms 上一首的模糊图"几乎
            // 无感——Apple Music 自己也是留着旧封面直到新封面加载完再交叉淡入。
            //
            // 现在交给 fetchArtworkForCurrentTrack 的完成回调收敛:拿到新封面就替换,确认这
            // 首歌没有封面(结果为 nil)就在那一刻清空——两种情况都只有一次视觉变化,没有
            // "先白闪再回来"。
            //
            // 但完成回调不能是唯一出路:MediaControlClient.fetchArtwork() 一次最长要等满子进程超时(10 秒),
            // 重试几轮加起来更久,这段时间里旧封面一直挂着。所以再加一道超时兜底,见 scheduleArtworkStaleTimeout;
            // 第一次取图还在路上,期限按 artworkInFlightBackstop 排。
            scheduleArtworkStaleTimeout(forKey: key, after: Self.artworkInFlightBackstop)
            artworkLocalFile = nil
            fetchArtworkForCurrentTrack(expectedKey: key, album: snapshot.album, bundleID: snapshot.bundleIdentifier)
        }

        // elapsedTime 对 Apple Music 是 Music.app 自己实时算出来的精确播放位置;对 QQ
        // 音乐是 media-control --now 的外推值,带噪声,经 resolvePositionSeconds 平滑
        // 过再用(见该函数注释)。
        applyPosition(snapshot: snapshot, key: key, trackChanged: trackChanged, previousKey: previousKey,
                      isSpotifyNative: isSpotifyNative, isAdBreak: isCurrentTrackAdBreak, now: Date())
        // Reamp 恢复按住到点时补查一次,跟重发锚点的补查共用一个定时器、取早的那个。要排在位置解算之后:按住是这一拍才设上的。
        if let holdDue = Self.resumeZeroHoldDueBy(bundleID: snapshot.bundleIdentifier, since: posResumeZeroSince) {
            scheduleRepublishCheck(dueBy: [snapshot.republishDueBy, holdDue].compactMap { $0 }.min())
        }
        checkRestartBar()
        if anchor == nil {
            // 暂停(anchor == nil 但曲目还在、位置已冻结)时**不能**把当前歌词行清掉。
            //
            // 不能无条件三连清空:一按暂停就让悬浮歌词/灵动岛/菜单栏那一行歌词
            // 直接消失、歌词窗口的高亮也没了,会破坏用户按暂停的典型场景——"这句是什么?
            // 我看一下"。停掉歌词那一拍是对的(暂停期间位置不
            // 再前进,不会再变),但"停止推进"跟"清空显示"是两回事。
            //
            // 暂停态有精确的冻结位置(pausedPositionMs,见上面那段注释:AppleScript 和
            // media-control 在暂停时给的 elapsedTime 都是冻结值),所以直接按这个位置解一
            // 次当前行即可。真的没有位置或没有歌词内容时才回落到清空。
            stopFastTimer()
            resolveLinesForPausedPosition()
        } else if syncEngine.hasContent {
            // 每次 poll 都按新锚点补一拍、重排后面的拍:锚点一改,原来排好的时刻就不准了。
            fastTick()
        } else {
            // 在播、但引擎里没有任何歌词内容(纯音乐/广告/还没解析出来):每一拍 fastTick
            // 的四个查询都扫空数组、四个守卫全不触发,一拍拍空转纯属浪费 ——
            // 暂停(上面)和锁屏(setScreenLocked)都已特判掉这种空转,这里补上"在播但
            // 没词"这一档。先补最后一拍把可能残留的行状态清掉再停表;引擎中途解析
            // 出歌词会改 enrich 文件 mtime,上面 reloadCurrentLyrics 那个分支会让下一轮
            // apply(≤2s)重新走到 hasContent 分支拉起定时器。
            fastTick()
            stopFastTimer()
        }
    }

    /// 换了歌、这一拍位置却算不了(`applyPosition` 开头那两支提前返回):上一首留下的锚点、冻结位置拿掉,总时长换成这一首的
    /// (没有就是 nil)。不碰 `posTrackingKey` 和各项学习:下一拍有了时长照常按换歌处理。见 02 章决策 306。
    private func dropPreviousTrackPosition(_ snapshot: MediaControlSnapshot) {
        if anchor != nil { anchor = nil }
        if pausedPositionMs != nil { pausedPositionMs = nil }
        let duration = Self.durationMs(playingDuration(snapshot))
        if duration != currentDurationMs { currentDurationMs = duration }
    }

    /// 换歌途中(`MediaControlSnapshot.isChangingTrack`)停在这一份报的位置上,锚点标成冻住的,逐字填色跟着停。
    /// 离屏上停着的位置不到 `changingTrackKeepSecs` 就不动它:上一首停住的那一份跟通知冻住的差零点几秒,换过去会抖一下。
    /// 报的是 0 秒时照样回到 0:新歌还没出声,屏上走过的那零点几秒是凭开播读数推的。
    private func holdPositionWhileChangingTrack(_ snapshot: MediaControlSnapshot, now: Date) {
        let positionMs = Int(max(0, snapshot.elapsedTime ?? 0) * 1000)
        let durationMs = Self.durationMs(playingDuration(snapshot))
        if pausedPositionMs != nil { pausedPositionMs = nil }
        if durationMs != currentDurationMs { currentDurationMs = durationMs }
        let shownMs = anchor?.extrapolatedPositionMs(now: now)
        let keeps = shownMs.map { $0 == positionMs || (positionMs > 0 && abs($0 - positionMs) < Int(Self.changingTrackKeepSecs * 1000)) } ?? false
        if let anchor, anchor.isFrozen, keeps, anchor.durationMs == durationMs ?? 0 { return }
        anchor = ProgressAnchor(durationMs: durationMs ?? 0, progressMs: keeps ? shownMs ?? positionMs : positionMs, rate: 0,
                                progressTs: nil, baseAgeMs: nil, fetchedAt: now, isFrozen: true)
    }

    nonisolated static let changingTrackKeepSecs: Double = 1

    /// 街声这一首没报时长(它多半整首都不报):位置走 `streetVoiceClock`,不过下面那套按锚点学习的修正。
    static func isStreetVoiceWithoutDuration(_ snapshot: MediaControlSnapshot) -> Bool {
        snapshot.bundleIdentifier == PlaybackPlayer.streetVoiceCN.bundleIdentifier
            && (snapshot.duration == nil || snapshot.duration == 0)
    }

    /// 这一首没有时长、位置照样往前走的:街声,和 Spotube 5.x(`SpotubePlayerInfo.keepsPositionWithoutDuration`)。别的播放器等有时长的那一拍。
    static func keepsPositionWithoutDuration(_ snapshot: MediaControlSnapshot) -> Bool {
        isStreetVoiceWithoutDuration(snapshot) || SpotubePlayerInfo.keepsPositionWithoutDuration(
            bundleID: snapshot.bundleIdentifier, client: MediaControlClient.reportingClient(forBundleID: snapshot.bundleIdentifier),
            duration: snapshot.trackDuration)
    }

    /// 位置状态机:这一拍的快照 → 锚点 / 暂停位置 / 偏置,以及各项学习。`apply` 每拍调一次;
    /// 回放测试经 `replayPosition` 直接调它(外部依赖全走 `env`,见 PlaybackPositionEnvironment)。
    /// - isAdBreak: 这一首此刻是不是广告(`isCurrentTrackAdBreak`),下一次换歌时当"上一首是不是广告"用。
    private func applyPosition(snapshot reading: MediaControlSnapshot, key: String, trackChanged: Bool, previousKey: String,
                               isSpotifyNative: Bool, isAdBreak: Bool, now: Date) {
        let isLXMusic = reading.bundleIdentifier == PlaybackPlayer.lxMusic.bundleIdentifier
        let apiState = env.lxMusicOpenAPI(isLXMusic)
        let viaAPI = Self.lxMusicOpenAPISnapshot(reading, state: apiState, now: now)
        noteLXMusicOpenAPI(using: viaAPI != nil, isLXMusic: isLXMusic, state: apiState, title: reading.title)
        // 开放 API 这一路不靠系统锚点,冷启动等设备用不上(见 lxMusicOpenAPISnapshot);留着会被之后系统那份的锚点按旧时刻用掉。
        if viaAPI != nil { clearLXMusicColdStart() } else { dropStaleLXMusicColdStart(now: now) }
        let isAnyListen = reading.bundleIdentifier == PlaybackPlayer.anyListen.bundleIdentifier
        let rateSetting = viaAPI == nil && reading.playing == true
            ? (isLXMusic ? env.lxMusicPlaybackRate() : isAnyListen ? env.anyListenPlaybackRate() : nil) : nil
        let snapshot = viaAPI ?? Self.configRateCorrected(reading, setting: rateSetting, now: now)
        lxRateChange = viaAPI == nil && snapshot.playbackRate != reading.playbackRate ? rateSetting?.changedAt : nil
        let playing = snapshot.playing == true
        if playing || trackChanged { posHeldPause = nil }
        // 网页探针的每首额度换歌就重开,不管这一拍在不在播、有没有时长。别挪进下面 `if playing, let duration` 那支:
        // 页面内换歌的头一拍常常还没有时长,跳过这一步,探针就还记着上一次探过的 key,A → B → A 切回来时一次都不探。
        if trackChanged { env.browserProbeTrackChanged(previousKey, key) }
        // 正在换歌:位置停住,别的什么都不记,新歌走起来那一拍按换歌处理(同下面没有时长那一支)。
        if snapshot.isChangingTrack == true {
            holdPositionWhileChangingTrack(snapshot, now: now)
            return
        }
        // 在播、但这一拍没有时长(网页播放器、汽水换歌的头一两拍常这样,见 MediaControlSnapshot.duration;网络流报的无限长同样算没有,
        // 见 `trackDuration`):位置这一拍
        // 算不了,也不是暂停。别落进下面的暂停分支 —— 那一支清掉锚点之后,末尾照样把 posTrackingKey / posWasPlaying 推到
        // 新曲,下一拍有了时长就被当成「同曲稳定播放」,换歌那一支(锚点滞后预置、自然切歌校正)整首都不跑。这一拍什么都
        // 不记:同一首留着原来的锚点接着外推;换了歌先拿掉上一首的锚点,等有时长的那一拍按换歌处理。
        if playing, snapshot.trackDuration == nil {
            // 街声、Spotube 5.x 可能整首都不报时长,但系统提供了可用的已播秒数。只驱动歌词,不伪造进度条分母。
            // Spotube 自然连播那份的位置是零点零几秒的负数,是准的,屏上由锚点夹在 0。
            let isStreetVoice = Self.isStreetVoiceWithoutDuration(snapshot)
            if Self.keepsPositionWithoutDuration(snapshot),
               let elapsed = snapshot.elapsedTime, elapsed.isFinite, elapsed >= 0 || !isStreetVoice,
               elapsed < MediaControlSnapshot.endlessDurationSecs {
                let rawRate = snapshot.playbackRate ?? 1
                let rate = rawRate.isFinite && rawRate > 0 && rawRate <= 16 ? rawRate : 1
                let reported = Self.reportedSeconds(snapshot, rate: rate, now: now)
                if !isStreetVoice, !trackChanged, anchor != nil, rejectsReadingAfterSeek(reported, now: now) { return }
                let position = isStreetVoice ? streetVoiceClock.playingPosition(
                    key: key, anchorElapsed: snapshot.anchorElapsedTime, reported: reported, rate: rate, now: now) : reported
                let ms = Int(position * 1000)
                if trackChanged || anchor?.durationMs != 0 || anchor?.rate != rate
                    || abs((anchor?.extrapolatedPositionMs(now: now) ?? 0) - ms) > 100 {
                    anchor = ProgressAnchor(durationMs: 0, progressMs: ms, rate: rate,
                                            progressTs: nil, baseAgeMs: 0, fetchedAt: now)
                }
                if pausedPositionMs != nil { pausedPositionMs = nil }
                if currentDurationMs != nil { currentDurationMs = nil }
                if posReportedBiasSecs != 0 { setReportedBias(0, anchorElapsed: nil) }
                posTrackingKey = key
                posWasPlaying = true
                posPrevWall = now
                posPrevDurationSecs = 0
                posPrevGaplessLeadBundleID = nil
                trackPosSeconds = position
                return
            }
            if key != posTrackingKey { dropPreviousTrackPosition(snapshot) }
            return
        }
        // Spotify 自己的钟(AppleScript 那份)在播、但读数是好几秒前读的:位置同样算不了,照上面那支处理。拿它起锚的话,
        // 下一拍新读数领先好几秒、被当成拖动按 seek 档扣领先量,重启接回偏置的连续性签名也对不上。只对 Spotify 这一份。见 02 章决策 221。
        if playing, isSpotifyNative, snapshot.anchorElapsedTime == nil, Self.isStaleCapture(snapshot, now: now) {
            if key != posTrackingKey { dropPreviousTrackPosition(snapshot) }
            logger.notice("stale snapshot skipped for position: captured \(now.timeIntervalSince(snapshot.capturedAt ?? now), format: .fixed(precision: 3))s ago")
            return
        }
        let spotifyRemoteFlipped = noteSpotifyRemote(snapshot, playing: playing, isSpotifyNative: isSpotifyNative, key: key, now: now)
        // 暂停/恢复那一拍的诊断:用户看到"一按暂停歌词进度变一下",要量的就是
        // "暂停前一刻屏上外推到哪"与"冻结值"之差、以及"冻结值"与"恢复后第一笔"之差。两个
        // 变量只在状态翻转的那一拍非 nil,日志也只在那一拍打一行。
        var pauseShownMs: Int?
        var pauseAnchorWasFrozenByEvent = false
        /// 这一拍暂停作废的偏置是哪一档起播领先量、值多少(见 pauseResidualLead)。
        var pauseLearnStart: (kind: SpotifyStartKind, bias: Double)?
        // 锚点偏置(自然切歌量的、Spotify 探针量的、网页探针精确读数量的)只属于量它时对着的那个锚点:播放器重新发布了
        // 锚点(暂停冻结 / 恢复 / 拖动,原始 elapsedTime 变了)就作废;读的是 Spotify 自己的钟时暂停即作废。
        // 见 biasSurvivesAnchor。放在播放/暂停两个分支之前 —— 暂停分支的 pausedPositionMs 和播放分支的
        // resolvePositionSeconds 都要看到清零后的值。
        // 暂停、换歌了,还没等到的跳转帧不等了(见 ownSeekFrame)。
        if !playing || key != posTrackingKey { posOwnSeekWatch = nil }
        if isSpotifyNative || posBiasFromBrowserProbe || posBiasHeldToAnchor, key == posTrackingKey, posReportedBiasSecs != 0,
           !Self.biasSurvivesAnchor(anchorElapsedTime: snapshot.anchorElapsedTime, measuredAgainst: posBiasAnchorElapsed, playing: playing) {
            logger.notice("anchor bias dropped: elapsed=\(snapshot.anchorElapsedTime ?? -1, format: .fixed(precision: 3)) (-1 = player clock) measuredAgainst=\(self.posBiasAnchorElapsed ?? -1, format: .fixed(precision: 3)) bias=\(self.posReportedBiasSecs, format: .fixed(precision: 3)) playing=\(playing)")
            // 暂停发布的冻结值是耳朵里的位置,跟我们(探针纠过的)停在的位置一比就是探针钟的领先量。
            // 已经在暂停态(冻结锚点晚一拍才到)取 pausedPositionMs;同一拍翻转的取被事件冻住的锚点外推值。
            //
            // 只有"偏置是对着开播锚点量的"这一档有资格当领先量样本 —— 曲中重打的锚点上探针
            // 本来就是真值,那一档的残差量的是我们多扣的那一份,喂进去会把两种场合搅成一个数
            // (见 probeLeadApplies)。
            if !playing, posBiasFromProbe, Self.probeLeadApplies(anchorElapsedTime: posBiasAnchorElapsed),
               let frozen = snapshot.anchorElapsedTime {
                let oursMs = anchor == nil ? pausedPositionMs : anchor?.extrapolatedPositionMs(now: now)
                if let oursMs {
                    queuePauseLearn(probeResidual: Double(oursMs) / 1000 - frozen)
                }
            }
            // Spotify 自己的钟按起播方式给的偏置:暂停那一拍拿冻结值反推这一段真实的领先量,学进那一档
            // (下面 pause transition 那一行算,那时屏上位置和冻结值都齐了)。
            if !playing, snapshot.anchorElapsedTime == nil, let kind = posBiasStartKind {
                pauseLearnStart = (kind, posReportedBiasSecs)
            }
            setReportedBias(0, anchorElapsed: nil)
            // 播放中换了锚点就再问一次 Spotify 的钟(见 SpotifyPositionProbe.requestConfirmation):
            // 新锚点准就什么都不改;它要是又晚了 2s(或干脆是假的),探针把新偏置量出来。暂停
            // 发的冻结锚点不问 —— 那个就是 Spotify 自己的钟,而且探针只在播放中消费。
            if playing, isSpotifyNative {
                env.spotifyProbeRequestConfirmation(key)
            }
        }
        // 非 Spotify 的纯外推源重发锚点的那一拍:播放器自己报的位置就是真值,
        // 跟我们的外推一比就是这个播放器的锚点滞后量。见 learnedAnchorLag 一带的注释。
        //
        // 只在**变化的那一拍**量:重发之后锚点会一直保持新值,每拍都量的话第二拍起残差恒为
        // 0,刚学到的滞后量立刻被稀释回去。
        // 量完要把预置的偏置清掉:偏置是对着开播那个晚打的锚点估的,播放器重发的这个锚点
        // 本身是准的(与 biasSurvivesAnchor 同一条理由)。
        // 电台必须排除:电台那份快照的 `anchorElapsedTime` 装的是**整档节目的位置**
        // (`radioPosition ?? raw.elapsedTime`),每拍都在变,"锚点重发"这条判据对它每拍都成立。
        // 网页版单集不学:它的锚点是跟着拖动、变速重发的,跟开播滞后无关。
        let isWebEpisode = SpotifyEpisodes.episode(bundleID: snapshot.bundleIdentifier, title: snapshot.title,
                                                   artist: snapshot.artist)?.webBundleID != nil
        if !isSpotifyNative, !isWebEpisode, key == posTrackingKey, posAnchorLagSampleValid, snapshot.isRadio != true,
           Self.positionSourceTier(forBundleID: snapshot.bundleIdentifier) == .cleanExtrapolated,
           let republished = snapshot.anchorElapsedTime, republished > 0,
           let previousAnchor = posPrevAnchorElapsed, abs(republished - previousAnchor) > 0.001 {
            // 播放翻暂停的**那一拍**要用被冻住的锚点外推值,不能用 pausedPositionMs —— 后者
            // 这一拍才算出来,此刻还是上一拍播放态留下的 nil,于是一次都学不成(酷狗只在暂停时
            // 报真值,整个漏光)。锚点要到下面的暂停分支才被清掉,这里还在。
            let oursMs = anchor == nil ? pausedPositionMs : anchor?.extrapolatedPositionMs(now: now)
            // 在放时比的是播放器报的、外推到这一拍的位置,不是锚点值本身:锚点发出到这一拍处理已经过了一截
            // (轮询间隔,0.1~0.3 秒),拿锚点值跟外推到此刻的位置比,滞后量每次都少算这一截。见 02 章决策 218。
            let theirs = playing && snapshot.elapsedTime != nil
                ? Self.reportedSeconds(snapshot, rate: (snapshot.playbackRate ?? 0) > 0 ? snapshot.playbackRate ?? 1 : 1, now: now)
                : republished
            var ours = oursMs.map { Double($0) / 1000 }
            if !playing, let shown = ours, let anchor, Self.learnsLagAtPauseFrameTime(bundleID: snapshot.bundleIdentifier) {
                let shownAt = anchor.isFrozen ? anchor.fetchedAt : now
                let frameAt = MediaControlClient.pausedFrameInstant(bundleID: snapshot.bundleIdentifier, elapsed: republished)
                ours = Self.pauseLearnShownSecs(shown: shown, shownAt: shownAt, pauseFrameAt: frameAt, rate: posLastPlayingRate)
                if let frameAt {
                    logger.notice("anchor lag pause frame: \(shownAt.timeIntervalSince(frameAt), format: .fixed(precision: 3))s before the shown position froze, shown \(shown, format: .fixed(precision: 3)) -> \(ours ?? -1, format: .fixed(precision: 3))")
                }
            }
            if let ours {
                learnAnchorLag(bundleID: snapshot.bundleIdentifier,
                               residual: Self.anchorLagResidualSecs(residual: theirs - ours, rate: posLastPlayingRate,
                                                                    bundleID: snapshot.bundleIdentifier))
            }
            if posReportedBiasSecs != 0 { setReportedBias(0, anchorElapsed: nil) }
            // 重发之后这一首的位置已经换了基准,后面再量的都不是开播锚点的滞后。
            posAnchorLagSampleValid = false
        }
        let webEpisodeAnchorMoved = isWebEpisode && playing && (key != posTrackingKey || !posWasPlaying
            || !MediaControlMicros.sameSeconds(snapshot.anchorElapsedTime, posPrevAnchorElapsed))
        posPrevAnchorElapsed = snapshot.anchorElapsedTime
        let isFirstObservationSinceLaunch = !posBiasRestoreChecked
        posBiasRestoreChecked = true
        if playing, let duration = snapshot.trackDuration {
            commitPendingPauseLearn()
            posLastPlayingTickAt = now
            posLastPlayingAnchorElapsed = snapshot.anchorElapsedTime
            // 切歌/加载瞬间 Spotify 会短暂报 rate=0(playing 仍 true),按 1 计——与
            // 引擎的 reconcile 规则一致。不归一的话 predicted 停走,下一拍正常
            // 前进的读数会被误判成 seek 跳变,顺手把自然切歌偏置也清了(
            // 对抗审查抓出)。真暂停走的是下面的 else 分支,不经过这里。
            var rate = snapshot.playbackRate ?? 1
            if rate <= 0 { rate = 1 }
            let webEpisodeRateChanged = webEpisodeAnchorMoved && key == posTrackingKey && posWasPlaying && rate != posLastPlayingRate
            posLastPlayingRate = rate
            // 数据源三档画像(见 PositionSourceTier):Apple Music / Spotify=AppleScript
            // 播放头(precise);酷狗 / 汽水音乐=干净的 media-control 外推
            // (cleanExtrapolated);QQ 音乐 / 网易云=整秒下取整带抖动(noisyFloored)。
            // 各档伺服参数见 servoDecision。
            let tier = Self.positionSourceTier(forBundleID: snapshot.bundleIdentifier)
            // 浏览器地面真值探针(见 BrowserPositionProbe 头注):对受支持的浏览器+网站,换歌后探测一次网页 DOM
            // 拿真实播放位置,当"精确种子值"喂给 resolvePositionSeconds(tier 按
            // noisyFloored——它就是整秒地板量化读数),走正常的 seek-跳变/棘轮/EMA 判定,
            // 而不是绕开整套伺服逻辑直接采信。命中一次大跳变就会重锚,解决"换歌后进度
            // 偏慢"的原始问题;这首歌只消费一次(见 consumeCorrection),稳态精度交还给
            // 本来就更准的 .cleanExtrapolated 连续外推,不会被整秒精度的探针值持续覆盖
            // 导致周期性回退。
            if trackChanged {
                // Spotify 原生客户端:开播 2.5s 后问一次。它带回两样东西 —— `artwork url`
                // (图床 640 档地址,任何档位都要,见 spotifyArtworkURL)和 player position
                // (只有 cleanExtrapolated 档消费,见下面那处闸门)。
                env.spotifyProbeTrackChanged(key, isSpotifyNative)
            }
            // `expectedDuration` 不是可选的锦上添花:探针拿它在 JS 里认"这个标签页放的
            // 是不是同一首歌"(见 `BrowserPositionProbe.pageDurationToleranceSecs`),
            // YouTube Music 插播广告、同一浏览器里开着第二个 Spotify 标签页都靠它认出来。
            // 这里的 `duration` 已经被外层 `if playing, let duration = snapshot.trackDuration` 保证是有限的真实曲长。
            if webEpisodeAnchorMoved {
                // 新锚点之前读到的页面位置是拖动 / 变速之前的,不能再交出来。
                env.browserProbeSeeked(now)
                webEpisodeRereads.anchorMoved(at: now)
            } else if !isWebEpisode {
                webEpisodeRereads.cancel()
            } else if webEpisodeRereads.takeDue(now: now) {
                env.browserProbeReread(key)
            }
            env.browserProbeKick(snapshot.bundleIdentifier, key, duration)
            let rawReportedForResolve: Double
            let effectiveTier: PositionSourceTier
            var usedBrowserProbe = false
            // 别在这里加"拿 MediaRemote 位置当参照物"的守卫:这个探针存在的前提就是网页播放器的 `elapsedTime` 恒为 0,拿它当参照物,
            // 守卫就退化成"只有页面放在前 8 秒内的修正才采纳",而消费又是每首歌一次性的,整首歌都跑在错锚点上(换成外推值同样不行,
            // 见 `BrowserPositionProbe.pageClockIsRunning` 一带的头注)。
            // 可信度判据已经全部下沉进探针内部(同一首歌 + 页面的钟在走),那里才有能证明这
            // 两件事的材料;这一层只负责把探针值当"精确种子"喂进伺服逻辑。
            var browserProbePrecise = false
            // 整秒读数在 Safari 上一律不用(见 floorReadingApplies);额度照样消费,免得同一首反复探。
            var browserCorrection = env.browserProbeConsume(key, rate, now)
            if let c = browserCorrection, !c.isPrecise,
               !BrowserPositionProbe.floorReadingApplies(reportedBundleID: snapshot.bundleIdentifier) {
                logger.notice("browser probe floor reading ignored: \(c.seconds, format: .fixed(precision: 3))s vs stream \((snapshot.elapsedTime ?? -1), format: .fixed(precision: 3))s (bundle \(snapshot.bundleIdentifier ?? "-", privacy: .public))")
                browserCorrection = nil
            }
            if let probed = browserCorrection {
                rawReportedForResolve = probed.seconds
                // 精确读数(页面 `currentTime`)跟流读数同一个钟:按源本来的档位走,cleanExtrapolated 时差值
                // 折进偏置、锚点一重发就作废(见 biasSurvivesAnchor)。整秒读数仍按 noisyFloored。
                effectiveTier = probed.isPrecise ? tier : .noisyFloored
                browserProbePrecise = probed.isPrecise
                usedBrowserProbe = true
            } else if tier == .cleanExtrapolated, posWasPlaying, key == posTrackingKey,
                      let probed = env.spotifyProbeConsume(key, rate, now) {
                // Spotify 的一次性真值(见 SpotifyPositionProbe):同样走 isGroundTruthSeed 通道,
                // 档位不变(cleanExtrapolated)。只在稳定播放中消费 —— 刚换歌那一拍要留给自然切歌
                // 校正播种,刚恢复播放那一拍恢复锚点本身就是准的。
                //
                // 档位闸不能去掉:这个探针纠的是 media-control 锚点与 `player position` 的差。
                // 快照本身已经是 `player position`(precise 档)时,两边同一个钟,再纠一遍只会把
                // 领先量凭空扣进位置里。探针在那一档仍然会跑,但只为顺路带回 `artwork url`。
                //
                // 领先量只在开播锚点还在位时才扣:播放器在曲中重发过锚点的话,它的钟已经与真声
                // 对齐,探针本身就是真值,再扣一次就是凭空造一个偏置(见 probeLeadApplies)。
                let lead = Self.probeLeadApplies(anchorElapsedTime: snapshot.anchorElapsedTime)
                    ? probeLeadSecs : 0
                rawReportedForResolve = probed - lead
                effectiveTier = tier
                usedBrowserProbe = true // 名字沿用:含义是"这一笔是地面真值种子",见 resolvePositionSeconds
            } else {
                // 读数在后台读到之后,主线程可能卡半秒多才轮到这里:按读到的时刻补到 now,别让卡顿伪装成
                // 位置误差(见 reportedSeconds)。
                rawReportedForResolve = Self.reportedSeconds(snapshot, rate: rate, now: now)
                effectiveTier = tier
                // 位置来自精确播放时钟的那一拍(Kaset 内嵌网页那份会话,`MediaControlSnapshot.positionIsPrecise`)跟网页探针的
                // 精确读数走同一条真值通道:差过 `BrowserPositionProbe.preciseSnapToleranceSecs` 就重锚,差在门槛内照常进伺服。
                if snapshot.positionIsPrecise == true {
                    usedBrowserProbe = true
                    browserProbePrecise = true
                }
            }
            // Spotify 这一拍读的是哪个钟:AppleScript 那份没有锚点信息(anchorElapsedTime == nil)。
            // 换歌 / 首次观察 / 恢复播放那一拍按这一拍定,之后同曲换钟走 spotifyClockAction。
            let readsPlayerClock = snapshot.anchorElapsedTime == nil
            if !isSpotifyNative || key != posTrackingKey || !posWasPlaying {
                posSpotifyAcceptedPlayerClock = isSpotifyNative ? readsPlayerClock : nil
                posSpotifyForeignClockSince = nil
            }
            // App 重启后的第一拍(见 restorablePlayerClockBias)。只在这一拍读一次文件。
            var restoredBias: Double?
            if isFirstObservationSinceLaunch, isSpotifyNative, readsPlayerClock, !usedBrowserProbe,
               key != posTrackingKey, let record = env.readPositionBias() {
                restoredBias = Self.restorablePlayerClockBias(
                    record: record, bundleID: snapshot.bundleIdentifier,
                    artist: snapshot.artist ?? "", title: snapshot.title ?? "",
                    raw: rawReportedForResolve, now: now)
                // 接回来的就是文件里这一份:记成"已发布",别用新的写入时刻重写它 —— 同一首里再重启一次,
                // 连续性签名还要对着偏置量出来那一刻。
                if restoredBias != nil { lastPublishedBias = record }
            }
            // 开播晚到锚点的补量:这份锚点身份(歌手|歌名|原始锚点位置)每拍算一次,当场补得出就连这身份一起落盘;
            // 重启后的第一拍读上一个进程记的那份接着补(见 restorableLateStartLead)。只对登记过的播放器算,别家不碰。
            var lateStartAnchorKey: String?
            var restoredLateStartLead: Double?
            if let bundle = snapshot.bundleIdentifier, Self.restoresLateStartLead.contains(bundle),
               snapshot.anchorElapsedTime != nil {
                let anchorKey = MediaControlClient.anchorKey(
                    artist: snapshot.artist, title: snapshot.title,
                    elapsedTime: snapshot.anchorElapsedTime, timestamp: nil)
                lateStartAnchorKey = anchorKey
                if isFirstObservationSinceLaunch {
                    let record = env.readAnchorStartCorrection()
                    if record?.bundleID == bundle, record?.correctionSecs != 0 { recordedLateStartAnchorKey = record?.anchorKey }
                    restoredLateStartLead = Self.restorableLateStartLead(
                        record: record, bundleID: bundle, anchorKey: anchorKey,
                        playedSecs: rawReportedForResolve - (snapshot.anchorElapsedTime ?? 0), rate: rate, now: now)
                }
            }
            var clockAction = SpotifyClockAction.accept
            if isSpotifyNative, !usedBrowserProbe {
                clockAction = Self.spotifyClockAction(
                    acceptedPlayerClock: posSpotifyAcceptedPlayerClock, readsPlayerClock: readsPlayerClock,
                    foreignSince: posSpotifyForeignClockSince, now: now)
                // 进出遥控:本机声音量的偏置作废,按这一拍读数重锚,跟换钟同一条路。
                if spotifyRemoteFlipped { clockAction = .switchClock }
                switch clockAction {
                case .accept:
                    posSpotifyForeignClockSince = nil
                case .hold:
                    if posSpotifyForeignClockSince == nil { posSpotifyForeignClockSince = now }
                case .switchClock:
                    posSpotifyAcceptedPlayerClock = readsPlayerClock
                    posSpotifyForeignClockSince = nil
                }
            }
            var (positionSeconds, didReanchor) = resolvePositionSeconds(
                reported: rawReportedForResolve, rate: rate, key: key, now: now,
                tier: effectiveTier,
                gaplessLeadBundleID: Self.carriesGaplessLead(tier: effectiveTier, bundleID: snapshot.bundleIdentifier)
                    ? snapshot.bundleIdentifier : nil,
                clockAction: clockAction,
                restoredBias: restoredBias,
                isGroundTruthSeed: usedBrowserProbe,
                groundTruthFromBrowser: browserProbePrecise,
                anchorElapsedTime: snapshot.anchorElapsedTime, streamRaw: snapshot.elapsedTime,
                anchorLagSeed: usedBrowserProbe || !Self.anchorLagSeedFitsAnchor(
                    anchorElapsed: snapshot.anchorElapsedTime, bundleID: snapshot.bundleIdentifier) ? 0 : Self.anchorLagSeedSecs(lag: anchorLag(forBundleID: snapshot.bundleIdentifier),
                                                                             rate: rate, bundleID: snapshot.bundleIdentifier),
                lateStartAnchorKey: lateStartAnchorKey, restoredLateStartLead: restoredLateStartLead,
                isFirstObservation: isFirstObservationSinceLaunch,
                anchorSeenByStream: anchorSeenByStream(snapshot, reported: rawReportedForResolve, now: now))
            if let cold = lxColdStart, coldStartWaitsForOutputDevice(bundleID: snapshot.bundleIdentifier),
               let started = Self.lxMusicColdStartPosition(anchorElapsed: snapshot.anchorElapsedTime, signalAnchor: cold.signalAnchor,
                                                           audioAt: cold.audioAt, rate: rate, now: now) {
                logger.notice("lx cold start: output device started \(cold.audioAt.map { $0.timeIntervalSince(cold.signalAt) } ?? -1, format: .fixed(precision: 3))s after the playing signal, anchor \(snapshot.anchorElapsedTime ?? -1, format: .fixed(precision: 3)) → \(started, format: .fixed(precision: 3)) (was \(positionSeconds, format: .fixed(precision: 3)))")
                clearLXMusicColdStart()
                setReportedBias(rawReportedForResolve - started, anchorElapsed: snapshot.anchorElapsedTime, heldToAnchor: true)
                trackPosSeconds = started
                posErrEMA = 0
                positionSeconds = started
                didReanchor = true
            }
            if webEpisodeRateChanged, !usedBrowserProbe {
                // 上一拍到现在有一截按旧倍速走,拿新倍速乘整段会多算;变速时会话重发的锚点是准的,按它重锚。
                setReportedBias(0, anchorElapsed: nil)
                logger.notice("web episode rate change: \(rate, format: .fixed(precision: 2))x, \(positionSeconds, format: .fixed(precision: 3)) -> \(rawReportedForResolve, format: .fixed(precision: 3))")
                trackPosSeconds = rawReportedForResolve
                posErrEMA = 0
                positionSeconds = rawReportedForResolve
                didReanchor = true
            }
            if let change = lxRateChange, change != lxRateAnchoredChange {
                // 换上新速度的头一拍:上一拍到现在按旧速度外推过,按修正过的读数重锚(偏置照留)。
                lxRateAnchoredChange = change
                let corrected = rawReportedForResolve - posReportedBiasSecs
                logger.notice("config rate change: \(snapshot.playbackRate ?? -1, format: .fixed(precision: 2))x since \(now.timeIntervalSince(change), format: .fixed(precision: 2))s ago, \(positionSeconds, format: .fixed(precision: 3)) → \(corrected, format: .fixed(precision: 3))")
                trackPosSeconds = corrected
                posErrEMA = 0
                positionSeconds = corrected
                didReanchor = true
            }
            if !posWasPlaying, key == posTrackingKey, let prevPaused = pausedPositionMs {
                // 暂停→恢复翻转的那一拍(同曲)。delta = 恢复后第一笔 − 暂停冻结值。
                env.browserProbeReopenAfterResume(key)
                posLastResumeAt = now
                logger.notice("resume transition: paused=\(Double(prevPaused) / 1000, format: .fixed(precision: 3)) resumed=\(positionSeconds, format: .fixed(precision: 3)) raw=\(rawReportedForResolve, format: .fixed(precision: 3)) delta=\(positionSeconds - Double(prevPaused) / 1000, format: .fixed(precision: 3)) rate=\(snapshot.playbackRate ?? -1, format: .fixed(precision: 2)) signalAge=\(self.posStateSignalAt.map { now.timeIntervalSince($0) } ?? -1, format: .fixed(precision: 3)) wouldSeed=\(Double(prevPaused) / 1000 + (self.posStateSignalAt.map { now.timeIntervalSince($0) } ?? 0), format: .fixed(precision: 3))")
            }
            // 只在真的有必要时才重新构造锚点——稳定播放期间(没有换歌/没有真实
            // seek/rate 和时长都没变),继续外推旧锚点在数学上跟重新构造一份新锚点得到
            // 完全相同的 extrapolatedPositionMs(now:) 结果(旧锚点的 fetchedAt+
            // progressMs 组合本身已经蕴含了外推到任意后续时刻的正确基准),重新赋值纯属
            // 多余的 @Published 通知。anchor 是结构体、不是 Equatable(fetchedAt 每次
            // 构造都不同,天然没法直接比较新旧是否相等),所以显式判断"这次是不是真的
            // 需要重新锚定"——首次锚定/换歌/真实不连续(didReanchor)/倍速或时长变化,
            // 缺一不可,不能只挑一两个条件。
            let needsNewAnchor = anchor == nil || trackChanged || didReanchor
                || anchor?.rate != rate || anchor?.durationMs != Int(duration * 1000)
            if needsNewAnchor {
                anchor = ProgressAnchor(
                    durationMs: Int(duration * 1000),
                    progressMs: Int(positionSeconds * 1000),
                    rate: rate,
                    progressTs: nil,
                    baseAgeMs: 0, // 本机直接读取,没有网络延迟需要外推的锚点年龄
                    fetchedAt: now
                )
            }
        } else {
            // 换了歌、新歌的第一帧就没在放(QQ 音乐按「下一首」时常这样):屏上的位置是上一首的,不拿来当这次暂停停住的地方。
            if key != posTrackingKey, anchor != nil {
                posResumeSignalAt = nil
                anchor = nil
            }
            if let anchor {
                // 屏上此刻显示的位置:通知已把锚点冻住(rate=0)就是冻住那一刻的值,否则是
                // 还在往前跑的外推值 —— 两种形态的"暂停跳变"成因不同,一起记下来。
                pauseShownMs = anchor.extrapolatedPositionMs(now: now)
                pauseAnchorWasFrozenByEvent = anchor.rate == 0
                // 之前的恢复信号作废:恢复那一拍只认这次暂停之后到的(见 resumeSignalAge)。
                posResumeSignalAt = nil
                self.anchor = nil
                if isSpotifyNative, snapshot.anchorElapsedTime == nil, posWasPlaying, key == posTrackingKey,
                   let frozen = snapshot.elapsedTime {
                    posSpotifyPauseTail = (key, frozen, spotifyPauseTailNow)
                }
                if let shown = pauseShownMs, let stale = snapshot.anchorElapsedTime,
                   Self.pauseAnchorIsStale(bundleID: snapshot.bundleIdentifier, frozenByEvent: pauseAnchorWasFrozenByEvent,
                                           latestAnchorPublishedWhilePaused: env.latestAnchorPublishedWhilePaused())
                    || Self.holdsShownPositionAtPause(bundleID: Self.qqMacQuirkBundleID(snapshot), frozenByEvent: pauseAnchorWasFrozenByEvent) {
                    posHeldPause = (stale, shown)
                    logger.notice("pause hold: snapshot still carries the last playing anchor \(stale, format: .fixed(precision: 3)), keeping the shown position \(Double(shown) / 1000, format: .fixed(precision: 3)) until the pause anchor lands")
                }
                if posHeldPause == nil, let stale = snapshot.anchorElapsedTime,
                   let pauseAt = Self.unseenPauseInstant(bundleID: Self.qqMacQuirkBundleID(snapshot),
                                                         frozenByEvent: pauseAnchorWasFrozenByEvent, readingAnchor: stale,
                                                         lastPlayingAnchor: posLastPlayingAnchorElapsed,
                                                         lastPlayingAt: posLastPlayingTickAt, observedAt: now) {
                    let held = anchor.extrapolatedPositionMs(now: pauseAt)
                    posHeldPause = (stale, held)
                    logger.notice("pause hold (unseen pause): reading \(snapshot.elapsedTime ?? -1, format: .fixed(precision: 3)) carries an old anchor, stopping at \(Double(held) / 1000, format: .fixed(precision: 3)) (midpoint \(now.timeIntervalSince(pauseAt), format: .fixed(precision: 3))s ago)")
                }
            }
            // 暂停态里换了曲目(暂停中点了另一首):没有走 resolvePositionSeconds,自然
            // 切歌偏置的归零要在这里补上——新曲的冻结位置是新锚点的值,跟旧偏置无关。
            if key != posTrackingKey, posReportedBiasSecs != 0 { setReportedBias(0, anchorElapsed: nil) }
            // 暂停中用户在播放器里拖了进度条:冻结值跳变 = Spotify 已重打对齐真声的
            // 锚点,旧偏置作废(见 posPausedRawSecs 注释)。我们自己 UI 里的暂停拖动走
            // seek(toMs:),那边已经清过,这里再看到的跳变清一次也只是幂等。
            let frozenRaw = snapshot.elapsedTime ?? 0
            if let prev = posPausedRawSecs, abs(frozenRaw - prev) > Self.seekJumpToleranceSecs,
               posReportedBiasSecs != 0 {
                setReportedBias(0, anchorElapsed: nil)
            }
            posPausedRawSecs = frozenRaw
        }
        // "歌词窗口"进度条的暂停态冻结位置/时长——见两个属性定义处的注释。跟其它
        // @Published 一样只在真的变化时才赋值。暂停态的 snapshot.elapsedTime 就是精确的
        // 冻结位置(AppleScript 对 Apple Music、media-control 的原始 elapsedTime 对其它
        // 播放器都是"暂停即冻结",见 MediaControlClient.fetchRawMediaControlSnapshot
        // 里暂停分支的注释),不需要再经过 resolvePositionSeconds 平滑。
        let newDurationMs = Self.durationMs(playingDuration(snapshot))
        if newDurationMs != currentDurationMs { currentDurationMs = newDurationMs }
        // 暂停态也要挡住 seek 之后的陈旧读数——播放分支走 resolvePositionSeconds,那个
        // 函数一进门就有 shouldRejectStalePositionAfterSeek 这层保护;这里若直接采信
        // snapshot.elapsedTime,会导致:暂停时拖进度条,seek(toMs:) 刚把 pausedPositionMs
        // 设成目标位置,紧接着这一轮 apply() 抓到的快照可能还是 seek 之前的位置(播放器
        // 没跟上,或这份快照本来就是 seek 之前抓的),于是进度条和歌词被硬拽回原处,过
        // 一两轮才跳到目标——手感上就是"弹回去一下再过去"。判定为陈旧时沿用当前值
        // (seek 刚写进去的目标位置),等播放器状态跟上。
        let newPausedPositionMs: Int? = {
            guard !playing else { return nil }
            // 冻结的 elapsedTime 带着同一个超前锚点的值——自然切歌偏置在暂停态同样要扣
            // (不扣的话,暂停看歌词那一眼恰恰是偏快 ~0.9s 的)。
            let reported = max(0, (snapshot.elapsedTime ?? 0) - posReportedBiasSecs)
                + spotifyPauseTail(key: key, raw: snapshot.elapsedTime ?? 0)
            if Self.isStreetVoiceWithoutDuration(snapshot) {
                let position = streetVoiceClock.pausedPosition(
                    key: key, anchorElapsed: snapshot.anchorElapsedTime, reported: reported, now: now)
                return Int(position * 1000)
            }
            if let target = lastSeekTargetSecs, rejectsReadingAfterSeek(reported, now: now) {
                return pausedPositionMs ?? Int(target * 1000)
            }
            if let held = posHeldPause {
                if let anchorNow = snapshot.anchorElapsedTime, abs(anchorNow - held.anchorElapsed) < 0.001 { return held.ms }
                // QQ 暂停中再报的值多半是下取整的,见 pausedReadingReplacesShown;不换的话记住这个锚点、接着停在原处。
                if let anchorNow = snapshot.anchorElapsedTime,
                   Self.holdsShownPositionAtPause(bundleID: Self.qqMacQuirkBundleID(snapshot), frozenByEvent: true),
                   !Self.pausedReadingReplacesShown(reported: reported, shown: Double(held.ms) / 1000) {
                    posHeldPause = (anchorNow, held.ms)
                    return held.ms
                }
                posHeldPause = nil
            }
            return Int(reported * 1000)
        }()
        if newPausedPositionMs != pausedPositionMs { pausedPositionMs = newPausedPositionMs }
        if let shown = pauseShownMs, let paused = newPausedPositionMs {
            // 播放→暂停翻转的那一拍。delta<0 = 显示往回退,>0 = 往前补。
            logger.notice("pause transition: shown=\(Double(shown) / 1000, format: .fixed(precision: 3)) frozenRaw=\(snapshot.elapsedTime ?? -1, format: .fixed(precision: 3)) bias=\(self.posReportedBiasSecs, format: .fixed(precision: 3)) paused=\(Double(paused) / 1000, format: .fixed(precision: 3)) delta=\(Double(paused - shown) / 1000, format: .fixed(precision: 3)) frozenByEvent=\(pauseAnchorWasFrozenByEvent) errEMA=\(self.posErrEMA, format: .fixed(precision: 3))")
            if pauseAnchorWasFrozenByEvent, let bundleID = snapshot.bundleIdentifier {
                recordPauseJump(Double(paused - shown) / 1000, bundleID: bundleID)
            }
            // 屏上位置得是被暂停事件当场冻住的那一刻(frozenByEvent),跟冻结值比才有意义。
            if pauseAnchorWasFrozenByEvent, let learn = pauseLearnStart,
               let sample = Self.pauseResidualLead(
                   bias: learn.bias,
                   pauseDelta: Double(paused - shown) / 1000 - spotifyPauseTail(key: key, raw: snapshot.elapsedTime ?? 0)) {
                queuePauseLearn(startLead: (learn.kind, sample))
            }
        }
        // 无论这一轮是否在播放,都要更新这三个状态,供下一轮判断"是不是刚从暂停里恢复
        // 播放"——只在上面播放分支里更新的话,"播放→暂停→再播放"这个序列会因为暂停期间
        // 完全没走到这行,让下一次恢复播放时的判断误用暂停前的陈旧 posPrevWall/
        // posWasPlaying,而不是正确识别出"刚从暂停恢复"。
        posTrackingKey = key
        posWasPlaying = playing
        posPrevWall = now
        posPrevWasAdBreak = isAdBreak
        publishPositionBiasIfChanged(snapshot: snapshot, isSpotifyNative: isSpotifyNative, now: now)
        // 这一拍当场算出的开播补量落盘:每次开播写一次,重启后接着补(见 restorableLateStartLead)。
        if let pending = pendingLateStartWrite {
            pendingLateStartWrite = nil
            recordedLateStartAnchorKey = pending.secs > 0 ? pending.key : nil
            env.writeAnchorStartCorrection(AnchorStartCorrectionRecord(
                bundleID: pending.bundle, anchorKey: pending.key, correctionSecs: pending.secs,
                writtenAtMs: Int64(now.timeIntervalSince1970 * 1000)))
        }
        // 自然切歌判定要用"旧曲"的时长/来源——resolve 被调用时 snapshot 已是新曲,所以
        // 这里每轮把本轮的存下来,下一轮它们就是"上一首的"。
        posPrevDurationSecs = snapshot.duration ?? 0
        posPrevGaplessLeadBundleID = Self.carriesGaplessLead(
            tier: Self.positionSourceTier(forBundleID: snapshot.bundleIdentifier),
            bundleID: snapshot.bundleIdentifier) ? snapshot.bundleIdentifier : nil
        if playing, posPausedRawSecs != nil { posPausedRawSecs = nil }
        if playing, posSpotifyPauseTail != nil { posSpotifyPauseTail = nil }
    }

    // 供外部(EnrichCacheStore 保存/删除歌词后)强制重新读取当前曲目的歌词——正常情况
    // apply() 只在换歌那一刻才 reloadCurrentLyrics(),同一首歌播放中途改了缓存内容
    // 不会自动重新读。本地模式的 EnrichCacheReader 每次都是直接读磁盘文件,写完盘立刻
    // 调用这个就能拿到最新内容,不需要等引擎重启。
    public func forceReloadLyricsForCurrentTrack() {
        // 刚写的内容在后台解(EnrichCacheReader.reloadSoon;同步解 32MB 的索引要 125~200ms,主线程上
        // 四个展示面一起卡)。解完经 onContentAdopted 捅一次 poll:apply() 见 decodedContentVersion 变了
        // 就重灌,末尾按有没有内容补一拍 / 停掉歌词那一拍,暂停态按冻结位置解一次当前行。
        EnrichCacheReader.reloadSoon()
    }

    // seek 之后短暂不信"更像 seek 之前"的位置读数,见 seek(toMs:) 与
    // shouldRejectStalePositionAfterSeek 的注释。
    private var lastSeekTargetSecs: Double?
    private var lastSeekPrevSecs: Double?
    private var lastSeekAt: Date?
    /// 跳的是哪一首:换了歌,新歌的读数不跟上一首的目标比。
    private var lastSeekKey: String?
    public nonisolated static let seekSettleWindow: TimeInterval = 1.2

    /// seek 刚发出去之后,这一份位置读数是不是"还是 seek 之前的播放器状态"、该整份丢弃。
    ///
    /// 纯函数,便于 selftest 覆盖。判据:还在窗口内,且这次读数**更靠近 seek 前的旧位置**
    /// 而不是目标位置。相等时不丢(拖动幅度极小时两者本来就分不开,丢了反而卡住自愈)。
    public nonisolated static func shouldRejectStalePositionAfterSeek(
        reported: Double, target: Double, previous: Double, elapsedSinceSeek: TimeInterval
    ) -> Bool {
        guard elapsedSinceSeek >= 0, elapsedSinceSeek < seekSettleWindow else { return false }
        return abs(reported - previous) < abs(reported - target)
    }

    /// 最近这一串发给 Apple Music 的跳转,别家不记。
    private var appleSeekTrail: AppleSeekTrail?

    /// 跳转之后这份读数是不是旧的(见 shouldRejectStalePositionAfterSeek、AppleSeekTrail)。
    private func rejectsReadingAfterSeek(_ reported: Double, now: Date) -> Bool {
        guard let target = lastSeekTargetSecs, let prev = lastSeekPrevSecs, let at = lastSeekAt, lastSeekKey == lastKey else { return false }
        return Self.shouldRejectStalePositionAfterSeek(
            reported: reported, target: target, previous: prev, elapsedSinceSeek: now.timeIntervalSince(at))
            || appleSeekTrail?.isEarlierReading(reported, trackKey: lastKey, now: now) == true
    }

    /// 跳转发出后多久核一次「播放器到没到」。只记日志,不改任何状态;要比 `seekSettleWindow` 长,才读得到跳转之后的那份。
    public nonisolated static let seekLandingCheckDelay: TimeInterval = 2.0

    /// 跳转之后播放器的读数落在哪:到了目标附近、还在原来的位置往后走,或者两边都不像 / 跳得太近分不开。
    public enum SeekLanding: String, Equatable, Sendable {
        case landed
        case notLanded = "not landed"
        case unclear
    }

    /// 纯函数,selftest 覆盖。`elapsed` 是发出跳转到这份读数之间过了多久,在放时两边的期望位置都往后推这么多;
    /// 目标离原位置不到两倍容差时分不开,一律 `.unclear`。
    public nonisolated static func seekLanding(target: Double, previous: Double, reported: Double,
                                               elapsed: Double, playing: Bool) -> SeekLanding {
        let tolerance = 2.0
        guard abs(target - previous) >= 2 * tolerance else { return .unclear }
        let advance = playing ? max(0, elapsed) : 0
        if abs(reported - (target + advance)) <= tolerance { return .landed }
        if abs(reported - (previous + advance)) <= tolerance { return .notLanded }
        return .unclear
    }

    /// 最近一次跳转的编号。核对那一拍发现后面又跳过、或者已经换了歌,就不下结论。
    private var seekCheckGeneration = 0

    /// 记下这次跳转发给了谁、从哪跳到哪,并排一次 `checkSeekLanding`。
    private func noteSeekSent(target: Double, previous: Double, route: MusicPlaybackController.ControlRoute, at sentAt: Date) {
        seekCheckGeneration += 1
        let generation = seekCheckGeneration
        let key = lastKey
        let player = lastSnapshot?.bundleIdentifier ?? "-"
        logger.notice("seek sent: player=\(player, privacy: .public) route=\(String(describing: route), privacy: .public) from=\(previous, format: .fixed(precision: 2)) to=\(target, format: .fixed(precision: 2))")
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.seekLandingCheckDelay))
            self?.checkSeekLanding(generation: generation, key: key, target: target, previous: previous, sentAt: sentAt)
        }
    }

    /// 跳转发出 `seekLandingCheckDelay` 之后,拿那之后才到的读数判一次到没到,带上判断用的数值记一行。
    private func checkSeekLanding(generation: Int, key: String, target: Double, previous: Double, sentAt: Date) {
        guard generation == seekCheckGeneration, key == lastKey else { return }
        guard let snapshot = lastSnapshot, let appliedAt = lastSnapshotAppliedAt, appliedAt > sentAt,
              let reading = snapshot.elapsedTime else {
            logger.notice("seek landing unknown: no reading since the seek to=\(target, format: .fixed(precision: 2))")
            return
        }
        let now = Date()
        let playing = snapshot.playing ?? false
        let readAt = snapshot.capturedAt ?? appliedAt
        let reported = reading + (playing ? (snapshot.playbackRate ?? 1) : 0) * now.timeIntervalSince(readAt)
        let landing = Self.seekLanding(target: target, previous: previous, reported: reported,
                                       elapsed: now.timeIntervalSince(sentAt), playing: playing)
        logger.notice("seek \(landing.rawValue, privacy: .public): player=\(snapshot.bundleIdentifier ?? "-", privacy: .public) from=\(previous, format: .fixed(precision: 2)) to=\(target, format: .fixed(precision: 2)) reported=\(reported, format: .fixed(precision: 2)) playing=\(playing) readAge=\(now.timeIntervalSince(readAt), format: .fixed(precision: 2))")
    }

    /// 模拟播放开 / 关 / 跳转之后马上按新的来源跑一拍;在飞的那一拍是按旧来源取的,作废。
    public func simulationChanged() {
        pollInvalidatedThrough = pollGeneration
        pollFlight.invalidateInFlight()
        poll()
    }

    /// 跳到曲目内的某个位置(毫秒):发指令给播放器,并立刻把本地外推重锚到目标位置。
    ///
    /// 必须自己重锚、不能等下一轮轮询自愈:
    /// ① 轮询是 2 秒一轮(reschedulePollTimer),不重锚的话最坏要等 2 秒歌词才跟上,而拖进度条这个动作用户预期是即时反馈;
    /// ② 小幅拖动会被永久吞掉:resolvePositionSeconds 里那道 seekJumpToleranceSecs(2 秒)判定"读数跟外推差 2 秒以内算稳定播放,
    ///    继续按旧基准外推",拖动幅度小于 2 秒时它压根不认为发生了跳变,伺服 EMA 也会把这点差异当噪声慢慢磨平。
    ///
    /// 重锚要同时改三处,少一处就会被下一轮"稳定播放"分支按旧值覆盖回去:trackPosSeconds(外推累加器)、posPrevWall(外推的墙钟
    /// 基准)、posErrEMA(清零,拖动不是需要伺服慢慢校正的漂移)。anchor 也当场重建,让 UI 这一帧就跳过去,不等 apply()。
    ///
    /// 暂停状态下也允许拖:此时 anchor 是 nil、pausedPositionMs 才是显示源,所以只更新它。
    /// 返回发没发出去。
    @discardableResult
    public func seek(toMs targetMs: Int) -> Bool {
        guard acceptsSeek else {
            logger.notice("seek ignored: \(self.isCurrentTrackAdBreak ? "an ad is playing" : self.blockedCommands.contains(.seek) ? "the player marks seeking as unavailable" : "the current player does not accept seek commands", privacy: .public)")
            return false
        }
        let clampedMs = max(0, min(targetMs, currentDurationMs ?? targetMs))
        let seconds = Double(clampedMs) / 1000
        // 模拟播放跳的是模拟那一份,不发给真实播放器。
        if PlaybackSimulation.seek(toSeconds: seconds) {
            recentSeek = RecentSeek(trackKey: lastKey, targetMs: clampedMs, at: Date())
            simulationChanged()
            return true
        }
        // .auto/多选模式下要按"这一刻实际在播的是谁"选后端,不能只看设置值——只要不是排他地
        // 选了 Apple Music 一个(PlaybackPlayerPreference.isExclusivelyAppleMusic 为 false),
        // 写路径会走 media-control,而读路径对 Apple Music 走的是精确的 AppleScript 播放头,
        // 两条路不一致。
        let resolvedIsAppleMusic = lastSnapshot?.bundleIdentifier == PlaybackPlayer.appleMusic.bundleIdentifier
        // Kaset 的跳转定向发给它本体,跳完停了要补播放,所以带上跳转前在不在放(见 MusicPlaybackController.seekRoute)。
        let kasetWasPlaying = lastSnapshot?.bundleIdentifier == PlaybackPlayer.kaset.bundleIdentifier
            ? (lastSnapshot?.playing ?? false) : nil
        // 有几家暂停中收到跳转会自己放起来,跳完要停回去(见 MusicPlaybackController.seek)。
        let pausedBundleID = lastSnapshot?.playing == true ? nil : lastSnapshot?.bundleIdentifier
        // 没发出去(焦点被别的 App 占着)就别把屏上位置挪到目标:播放器没动,挪了要等下一拍才被拽回来。
        guard let route = MusicPlaybackController.seek(toSeconds: seconds, preferAppleScript: resolvedIsAppleMusic,
                                                       kasetWasPlaying: kasetWasPlaying, pausedBundleID: pausedBundleID) else { return false }

        let now = Date()
        appleSeekTrail = resolvedIsAppleMusic
            ? AppleSeekTrail(after: appleSeekTrail, trackKey: lastKey, from: trackPosSeconds, to: seconds, at: now) : nil
        recentSeek = RecentSeek(trackKey: lastKey, targetMs: clampedMs, at: now)
        lineSelectionHeldMs = nil
        noteSeekSent(target: seconds, previous: trackPosSeconds, route: route, at: now)
        env.browserProbeSeeked(now)
        MediaControlClient.noteOwnSeek(to: seconds, at: now)
        // 作废所有在飞的 poll:它们的快照是 seek **之前**抓的(子进程往返几十到几百毫秒),
        // 落地后会被 resolvePositionSeconds 当成"真实 seek 跳变"硬重锚回旧位置,表现成
        // 松手跳过去、一瞬间又弹回来。这一行只治"已经在飞"的那次;seek 本身还有 ~300ms
        // 才在播放器侧生效(Music.app 的 AppleScript 状态实测要 ~294ms 才切换,见
        // handlePlayerInfoChanged 那段注释),那之后**新发起**的 poll 同样会读到旧位置,
        // 靠上面那个接受窗兜。
        pollInvalidatedThrough = pollGeneration
        // 在飞的那一轮作废了,回来后补跑一轮拿拖动之后的状态(单飞,见 PollSingleFlight)。
        pollFlight.invalidateInFlight()
        applySentSeek(seconds: seconds, clampedMs: clampedMs, now: now)
        // 歌词高亮跟着立刻走到新位置,不等下一拍(排好的下一拍按旧位置算,那一拍之前
        // 屏幕上仍是旧的一句,拖动时看着像没反应)。
        fastTick()
        publishPlaybackState(now: now)
        return true
    }

    /// 暂停中发给 `MusicPlaybackController.startsPlayingAfterPausedSeek` 那几家的跳转:它会自己放起来,`checkAfterPausedSeek` 随后把它停回去。
    private var pausedSeekHold: (key: String, target: Double, at: Date)?
    /// 挡过在放的读数、已经排好到点再读一轮的那次跳转(`pausedSeekHold.at`)。
    private var pausedSeekRecheckAt: Date?

    /// 播放器自己放起来到停回去的那一截照停在目标上处理。照读数走的话,播放键闪一下;停住的位置按它报的下取整的整秒往回退,落到上一句;
    /// 这一截里再按一次跳转会当成在放、不再停回去,歌就一直放下去。见 02 章决策 410。
    private func holdingPausedSeek(_ reported: MediaControlSnapshot, now: Date) -> MediaControlSnapshot {
        guard let hold = pausedSeekHold else { return reported }
        guard hold.key == reported.identityKey, now.timeIntervalSince(hold.at) < Self.pausedSeekHoldSecs else {
            pausedSeekHold = nil
            return reported
        }
        return reported.playing == true ? reported.paused(at: hold.target) : reported
    }

    /// 比 `checkAfterPausedSeek` 问完的 2 秒稍长;到点还在放就照读数走。
    public nonisolated static let pausedSeekHoldSecs: TimeInterval = 2.4

    /// 这一截里挡掉了在放的读数时,隔多久再读一轮;不用再读为 nil,每次跳转只给一次。用户可能已经用媒体键或在播放器里恢复了,
    /// 屏上停着就按暂停档轮询,不补这一轮要多停几秒才动。见 02 章决策 415。
    public func pausedSeekRecheckDelay(_ reported: MediaControlSnapshot, now: Date = Date()) -> TimeInterval? {
        guard let hold = pausedSeekHold, reported.playing == true, pausedSeekRecheckAt != hold.at else { return nil }
        pausedSeekRecheckAt = hold.at
        return max(0, Self.pausedSeekHoldSecs - now.timeIntervalSince(hold.at)) + 0.05
    }

    private func pollAfterPausedSeekHold(_ reported: MediaControlSnapshot) {
        guard let delay = pausedSeekRecheckDelay(reported) else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            self?.poll()
        }
    }

    /// 用户自己按了播放 / 暂停:不再当成停着。返回按下时是不是正这么当着:那一截播放器可能已经自己放起来,这一下要发「播放」,
    /// 发切换会把它停住。
    @discardableResult
    public func endPausedSeekHold(now: Date = Date()) -> Bool {
        defer { pausedSeekHold = nil }
        return pausedSeekHold.map { $0.key == lastKey && now.timeIntervalSince($0.at) < Self.pausedSeekHoldSecs } ?? false
    }

    /// 上一次发出的跳转(拖进度条、点歌词、快捷键都算),连按时接着它数(`RecentSeek`)。
    private var recentSeek: RecentSeek?

    /// 此刻的播放位置和在不在走;没有曲目为 nil。连着按时按上一次的目标算。
    private func hotkeySeekOrigin(now: Date) -> (positionMs: Int, advancing: Bool)? {
        guard !title.isEmpty, let shown = anchor?.extrapolatedPositionMs(now: now) ?? pausedPositionMs else { return nil }
        let advancing = anchor.map { !$0.isFrozen } ?? false
        let position = recentSeek?.position(reportedMs: shown, trackKey: lastKey, advancing: advancing, now: now) ?? shown
        return (position, advancing)
    }

    /// 快退 / 快进一步(步长和落点同灵动岛那两颗,`NotchQuickAction.seekTarget`)。
    public func seekStep(forward: Bool, now: Date = Date()) -> LyricLineSeek.Outcome {
        guard let origin = hotkeySeekOrigin(now: now) else { return .notPlaying }
        guard acceptsSeek else { return isCurrentTrackAdBreak ? .adBreak : .unsupported }
        let target = NotchQuickAction.seekTarget(
            from: origin.positionMs, forward: forward,
            durationMs: ProgressAnchor.shownDurationMs(anchor: anchor, playingDurationMs: currentDurationMs))
        return seek(toMs: target) ? .sent : .withheld
    }

    /// 重听这句 / 上一句 / 下一句。`surface`、`revealsNextEarly` 说明照哪个面上显示的句子算(见 `LyricsSyncEngine.seekLines`)。
    public func seekLyricLine(_ command: LyricLineSeek.Command, surface: LineBreakSurface?, revealsNextEarly: Bool,
                              now: Date = Date()) -> LyricLineSeek.Outcome {
        guard let origin = hotkeySeekOrigin(now: now) else { return .notPlaying }
        guard acceptsSeek else { return isCurrentTrackAdBreak ? .adBreak : .unsupported }
        guard syncEngine.hasContent, !lyricLinesSuppressed else { return .noLyrics }
        let duration = currentDurationMs
        let clock = lyricsClock()
        let lines = LyricLineSeek.playable(
            syncEngine.seekLines(surface: surface, revealsNextEarly: revealsNextEarly, trackEndMs: duration,
                                 seekMs: clock.playbackMs(atLyricsMs:)),
            durationMs: duration)
        switch LyricLineSeek.resolve(command, in: lines, atMs: clock.lyricsMs(atPlaybackMs: origin.positionMs),
                                     recentLine: recentSeek?.lineIndex(in: lines, trackKey: lastKey, now: now)) {
        case let .jump(toMs): return seek(toMs: toMs) ? .sent : .withheld
        case let .refused(reason): return reason
        }
    }

    /// 从歌词时间轴上的这一刻开始放(各处点一句歌词都走这里,进度条用的是播放位置,走 `seek(toMs:)`)。
    /// `totalOffsetMs` 是别的歌词(搜索候选)此刻叠在播放位置上的总偏移,nil = 正在用的那份(`currentLyricsOffsetMs`)。
    @discardableResult
    public func seek(toLyricsMs ms: Int, totalOffsetMs: Int? = nil) -> Bool {
        seek(toMs: lyricsClock(totalOffsetMs: totalOffsetMs).playbackMs(atLyricsMs: ms))
    }

    private func lyricsClock(totalOffsetMs: Int? = nil) -> LyricsPlaybackClock {
        // 别的歌词(搜索候选)的总偏移里没有听声音对出来的那一层,那一层只属于在用的这份。
        let heard = totalOffsetMs == nil ? heardSteps : []
        return LyricsPlaybackClock(totalOffsetMs: totalOffsetMs ?? currentLyricsOffsetMs, musicVideoOffsetMs: musicVideoOffsetMs,
                                   timeline: activeMusicVideoTimeline, heardOffsetMs: heard.isEmpty ? 0 : heardOffsetMs, heard: heard,
                                   nowMs: currentRawPositionMs)
    }

    private var activeMusicVideoTimeline: MusicVideoTimeline? {
        guard let mv = musicVideoTimeline, mv.trackKey == lastSnapshot?.trackKey else { return nil }
        return mv.timeline
    }

    /// 跳转发出去之后位置状态机这一侧的改动(回放测试经 `replaySentSeek` 走同一段)。
    private func applySentSeek(seconds: Double, clampedMs: Int, now: Date) {
        // 在放时 QQ 发出后要过一截才在目标上出声,按「目标 − 起播延迟」重锚(见 ownSeekStartDelay)。
        let startDelay = anchor == nil ? 0 : Self.ownSeekStartDelay(
            bundleID: lastSnapshot?.bundleIdentifier,
            client: MediaControlClient.reportingClient(forBundleID: lastSnapshot?.bundleIdentifier ?? ""))
        let startMs = max(0, clampedMs - Int((startDelay * 1000).rounded()))
        // 记下"从哪跳到哪",用来在接下来一小段时间里识别并丢弃 seek 之前采样的陈旧读数。
        lastSeekPrevSecs = trackPosSeconds
        lastSeekTargetSecs = seconds
        lastSeekAt = now
        lastSeekKey = lastKey
        trackPosSeconds = startDelay == 0 ? seconds : Double(startMs) / 1000
        posPrevWall = now
        posErrEMA = 0
        noteTickAnchorSettle(anchorElapsed: lastSnapshot?.anchorElapsedTime, now: now)
        // 我们主动发的 seek 同样会让 Spotify 重打锚点(与真声对齐)——锚点偏置作废。
        setReportedBias(0, anchorElapsed: nil)
        // 例外:读的是 Spotify 自己的钟、且正在放 —— 跳完它照样先于出声跑一截(SpotifyStartKind.ownSeek),
        // 这里不预置的话,下一拍读数领先这一截,伺服一拍就吸附过去。暂停中拖的,恢复那一拍当场量。
        if anchor != nil, lastSnapshot?.bundleIdentifier == PlaybackPlayer.spotify.bundleIdentifier,
           lastSnapshot?.anchorElapsedTime == nil {
            setReportedBias(spotifyStartLead(.ownSeek), anchorElapsed: nil, startKind: .ownSeek)
        }
        // 在放时等播放器回的跳转帧,读到对齐一次(见 ownSeekFrame)。这次跳转回的锚点不是开播锚点,别当滞后量样本学。
        posOwnSeekWatch = nil
        pausedSeekHold = anchor == nil && MusicPlaybackController.startsPlayingAfterPausedSeek(bundleID: qqMacQuirkBundleID)
            ? (lastKey, seconds, now) : nil
        if anchor != nil, let snapshot = lastSnapshot,
           let frame = Self.ownSeekFrame(bundleID: snapshot.bundleIdentifier,
                                         client: MediaControlClient.reportingClient(forBundleID: snapshot.bundleIdentifier ?? "")) {
            posOwnSeekWatch = (seconds, now, snapshot.anchorElapsedTime, frame)
        }
        if let snapshot = lastSnapshot, Self.isStreetVoiceWithoutDuration(snapshot) {
            streetVoiceClock.noteOwnSeek(to: seconds, playing: anchor != nil, now: now)
        }
        if lastSnapshot?.bundleIdentifier == VLCPlayhead.bundleID { VLCPlayhead.noteOwnSeek(to: seconds) }
        if lastSnapshot?.bundleIdentifier == BodianPlayhead.bundleID { BodianPlayhead.noteOwnSeek(to: seconds) }
        if lastSnapshot?.bundleIdentifier == CogPlayhead.bundleID { CogPlayhead.noteOwnSeek(to: seconds) }
        if lastSnapshot?.bundleIdentifier == PlaybackPlayer.pinePlayer.bundleIdentifier { PinePlayhead.noteOwnSeek(to: seconds, at: now) }
        if let existing = anchor {
            anchor = ProgressAnchor(
                durationMs: existing.durationMs,
                progressMs: startMs,
                rate: existing.rate,
                progressTs: nil,
                baseAgeMs: 0,
                fetchedAt: now,
                isFrozen: existing.isFrozen
            )
        } else if currentDurationMs != nil || lastSnapshot.map(Self.keepsPositionWithoutDuration) == true {
            // 暂停态:显示源是 pausedPositionMs(见 apply() 里那段注释),没有锚点可改。
            pausedPositionMs = clampedMs
            posSpotifyPauseTail = nil
            // QQ 回报的是拖到的目标下取整,按屏上位置停住的规则停在目标上(见 pausedReadingReplacesShown)。
            // any-listen 停着时跳转不重发锚点,快照一直带着跳转前那份,停在目标上等锚点换。
            if Self.holdsShownPositionAtPause(bundleID: qqMacQuirkBundleID, frozenByEvent: true)
                || lastSnapshot?.bundleIdentifier == PlaybackPlayer.anyListen.bundleIdentifier {
                posHeldPause = (lastSnapshot?.anchorElapsedTime ?? -1, clampedMs)
            }
        }
    }

    // 单曲歌词时间轴微调——只对"当前正在播的这首歌"生效,立即体现在下一次 fastTick()
    // 里(不等换歌/下次轮询)。没有任何曲目信息(currentOffsetKey 还是空)时静默什么都
    // 不做,不会把校正值存进一个毫无意义的空 key 下面。
    @discardableResult
    public func nudgeLyricsOffset(by deltaMs: Int) -> Int {
        guard lastSnapshot != nil else { return trackLyricsOffsetMs }
        // 电台上调的是**这个台上这首歌**那一档(「仅适用于这个电台里播放的歌」)。
        // 绝不能落进按曲目那层:实测同一首歌正常播放本来是准的,把电台的 δ 套过去会把对的搞错。
        // 听声音对出来的那部分并进手调:从屏上此刻的样子接着调,那一层作废。
        let radioKey = currentRadioOffsetKey, deltaMs = deltaMs + heardOffsetMs
        declineHeardAlignment()
        if !radioKey.isEmpty {
            LyricsOffsetStore.shared.nudgeRadio(by: deltaMs, forKey: radioKey)
        } else {
            LyricsOffsetStore.shared.nudge(by: deltaMs, forKey: currentOffsetKey, pinKey: offsetPinKey,
                                           siblings: currentOffsetSiblings)
        }
        applyOffsets(userChanged: true)
        // 返回**这首歌**那部分,不是总和:调用方(快捷键的提示条、菜单标题)说的是
        // "这首歌调到了多少",全局基准不该混进那个数字里。
        return trackLyricsOffsetMs
    }

    public func resetLyricsOffset() {
        guard lastSnapshot != nil else { return }
        // 只清这首歌的微调。全局基准是设备侧的固定延迟,跟"这首歌歌词准不准"是两件事,
        // 被一次「重置」连带抹掉的话,用户得回设置里重新调一遍(见 LyricsOffsetStore
        // .globalOffsetMs 的注释)。
        // 电台上「归零」清的也是电台那一档 —— 跟上面 nudge 对称,不然调得进去、清不掉。
        let radioKey = currentRadioOffsetKey
        declineHeardAlignment()
        if !radioKey.isEmpty {
            LyricsOffsetStore.shared.setRadioOffset(0, forKey: radioKey)
        } else {
            LyricsOffsetStore.shared.reset(forKey: currentOffsetKey, pinKey: offsetPinKey, siblings: currentOffsetSiblings)
        }
        applyOffsets(userChanged: true)
    }

    /// 改全局基准(设置页那个控件)。所有歌都受影响,正在播的这首立刻跟上。
    public func setGlobalLyricsOffset(_ ms: Int) {
        LyricsOffsetStore.shared.setGlobalOffset(ms)
        guard lastSnapshot != nil else { return }
        applyOffsets()
    }

    /// 改某个播放器那档(设置页那个下拉框选中具体播放器时的控件)。只有当前正在播的**恰好
    /// 就是它**时才需要立刻重算 —— 改别的播放器的档位对眼下这首歌没有任何影响,白跑一次
    /// applyOffsets 会顺带把两个 @Published 推一遍。
    ///
    /// 这一档是用户显式配置的(见 LyricsOffsetStore.playerOffsets)。
    public func setPlayerLyricsOffset(_ ms: Int, forBundleID bundleID: String) {
        LyricsOffsetStore.shared.setPlayerOffset(ms, forBundleID: bundleID)
        guard playsUnder(bundleID) else { return }
        applyOffsets()
    }

    /// 撤掉某个播放器单独那档、改回跟随「全部播放器」(设置页那颗 ×)。重算的条件同上。
    public func clearPlayerLyricsOffset(forBundleID bundleID: String) {
        LyricsOffsetStore.shared.removePlayerOffset(forBundleID: bundleID)
        guard playsUnder(bundleID) else { return }
        applyOffsets()
    }

    /// 正在播的是不是这个 App,两边都换成宿主再比:设置页改的是 Safari 那一行,快照报的是它的媒体进程。
    private func playsUnder(_ bundleID: String) -> Bool {
        guard let playing = lastSnapshot?.bundleIdentifier else { return false }
        return (TrustedPlayers.mediaProxyOwner(of: playing) ?? playing) == (TrustedPlayers.mediaProxyOwner(of: bundleID) ?? bundleID)
    }

    /// 把「全局基准 + 这个播放器那档 + 这首歌的微调」算出来灌进引擎,并把两个对外属性刷成一致。
    ///
    /// 所有入口(换歌词内容、nudge、reset、改全局基准/从 store 重读)都走这里。
    /// 别让它们各自赋值:分散写迟早漏掉一处,漏掉的表现是"某条路径下全局偏移不生效",只在特定操作顺序下复现,极难归因。
    /// `userChanged`:用户刚调过这首的偏移(菜单、快捷键、歌词管理的输入框),遥测据此分手调和沿用(`noteOffsetTelemetry`)。
    /// `rawMs`:此刻的播放位置,不给就现算。听声音对出来的那一层按它取哪一段。
    private func applyOffsets(userChanged: Bool = false, atRawMs rawMs: Int? = nil) {
        // 播放到这首歌时把 pin 状态跟当前校正值重新对一遍(双向,见那个方法的注释)。只看这条写法自己键下的值,
        // 读穿来的不算。幂等,状态已经一致时是纯内存判断。
        LyricsOffsetStore.shared.syncPinToOffset(forKey: currentOffsetKey, pinKey: offsetPinKey)
        let track = LyricsOffsetStore.shared.offset(forKey: currentOffsetKey, siblings: currentOffsetSiblings)
        // 播放器那层按**这一刻真正在播的那个 App** 算。拿不到身份(还没有快照)时传 nil,
        // 那层就按 0 算 —— 绝不能猜一个,否则会把浏览器的补偿套到 Apple Music 上。
        let radioKey = currentRadioOffsetKey
        let effective = LyricsOffsetStore.shared.effectiveOffset(
            forKey: currentOffsetKey, bundleID: lastSnapshot?.bundleIdentifier, radioKey: radioKey,
            siblings: currentOffsetSiblings
        )
        // 空间音频偏移是这份歌词对这一版母带的属性,跟 MV 偏移一样只进引擎与 currentLyricsOffsetMs。
        let spatial = currentSpatialAudioOffsetMs()
        if spatial != spatialAudioOffsetMs {
            spatialAudioOffsetMs = spatial
            let cue = syncEngine.spatialAudioCue
            logger.notice("spatial audio lyrics offset: \(spatial, privacy: .public)ms (playing \(self.playingDuration(self.lastSnapshot) ?? -1, format: .fixed(precision: 3))s, script \(self.lastSnapshot?.duration ?? -1, format: .fixed(precision: 3))s, stereo \(cue?.stereoDurationMs ?? -1, privacy: .public)ms, cue \(cue?.lyricOffsetMs ?? 0, privacy: .public)ms)")
        }
        appliedHandOffsetMs = handOffsetMs
        heardOffsetMs = heardOffset(atRawMs: rawMs ?? currentRawPositionMs)
        // MV 偏移只进引擎与 currentLyricsOffsetMs(歌词对齐用),不进 trackLyricsOffsetMs(「你调了多少」)。
        syncEngine.offsetMs = effective + musicVideoOffsetMs + spatialAudioOffsetMs + heardOffsetMs
        // 对外报的是**引擎真正在用的那个数**,含这份歌词自己带的 `[offset:]`
        // (`syncEngine.lrcOffsetMs`,见 LRCParser.parseOffsetMs)。
        //
        // 必须含它:这个属性的唯一用途是"把歌词时间轴换算到播放位置",点一句歌词跳转(`seek(toLyricsMs:)`)
        // 也按它反算。漏掉 LRC 那一层的话,带非零 offset 的歌点行会跳到隔壁行。
        // 用户可见的那两个数(设置页的基准、菜单里的单曲值)都不含它,那是对的:LRC offset
        // 不是用户调出来的,不该出现在"你调了多少"里。
        let effectiveWithLRC = effective + musicVideoOffsetMs + spatialAudioOffsetMs + heardOffsetMs + syncEngine.lrcOffsetMs
        // 只在真的变了时才赋值:这两个都是 @Published,每次赋值都会推着订阅者重渲染,
        // 而 reloadCurrentLyrics 在"歌词还没解析出来"时会被反复调用(见那边的注释)。
        if currentLyricsOffsetMs != effectiveWithLRC { currentLyricsOffsetMs = effectiveWithLRC }
        // 对外那个"这首歌调到了多少"在电台上报的是**电台那一档** —— 用户此刻按加减键改的就是它,
        // 显示另一个数会让人以为没生效。听声音对出来的加在里面:加减键从它接着调。
        let radio = radioKey.isEmpty ? 0 : LyricsOffsetStore.shared.radioOffset(forKey: radioKey)
        let shown = (radioKey.isEmpty ? track : radio) + heardOffsetMs
        if trackLyricsOffsetMs != shown { trackLyricsOffsetMs = shown }
        lyricsBoundOffsetMs = track + radio + heardOffsetMs
        noteOffsetTelemetry(songMs: radioKey.isEmpty ? track : track + radio, radio: !radioKey.isEmpty, userChanged: userChanged)
        // 前奏那个间奏点的起点跟着总偏移走(见 LyricsSyncEngine.gapWindow),偏移变了要重算。
        let newMarkers = syncEngine.gapMarkers()
        if newMarkers != lyricsGapMarkers { lyricsGapMarkers = newMarkers }
        retickSoon()
    }

    // MARK: - 听声音对出来的那一层

    /// 此刻叠进去的那部分,引擎口径。见 `LyricsAutoAlignment`、02 章决策 455。
    private var heardOffsetMs = 0

    private var currentRawPositionMs: Int { anchor?.extrapolatedPositionMs() ?? pausedPositionMs ?? 0 }

    /// 用户自己调的:单曲,加上电台那一档。
    private var handOffsetMs: Int {
        LyricsOffsetStore.shared.offset(forKey: currentOffsetKey, siblings: currentOffsetSiblings)
            + LyricsOffsetStore.shared.radioOffset(forKey: currentRadioOffsetKey)
    }

    /// 单独给这个播放器设的比「全部播放器」多出来的部分。
    private var playerOwnOffsetMs: Int {
        LyricsOffsetStore.shared.baseOffsetMs(forBundleID: lastSnapshot?.bundleIdentifier) - LyricsOffsetStore.shared.globalOffsetMs
    }

    private var heardAlignmentKey: String {
        LyricsAutoAlignStore.key(trackKey: currentOffsetKey, stationHash: lastSnapshot?.isRadio == true ? currentStationHash ?? "" : nil,
                                 durationSecs: currentDurationMs.map { Double($0) / 1000 })
    }

    /// 歌词每一拍都要问,一首都没听过时不拼键。
    private var heardAlignment: LyricsAutoAlignment? {
        LyricsAutoAlignStore.shared.isEmpty ? nil : LyricsAutoAlignStore.shared.alignment(forKey: heardAlignmentKey)
    }

    private func companionOffset(atRawMs rawMs: Int) -> Int {
        musicVideoOffset(atRawMs: rawMs) + spatialAudioOffsetMs + syncEngine.lrcOffsetMs
    }

    /// 此刻能叠上去的那一层。用户那一档跟听的时候不一样就不叠:加起来不是当初听出来的数。
    private var usableHeardAlignment: LyricsAutoAlignment? {
        heardAlignment.flatMap { $0.state == .aligned && $0.manualMs == handOffsetMs ? $0 : nil }
    }

    private func heardOffset(atRawMs rawMs: Int) -> Int {
        usableHeardAlignment?.offsetMs(atMs: rawMs, companionMs: companionOffset(atRawMs:)) ?? 0
    }

    private var heardSteps: [LyricsAutoAlignment.Step] { usableHeardAlignment?.steps(companionMs: companionOffset(atRawMs:)) ?? [] }

    /// 用户调过几次正在放的这首(提前延后、归零、另敲了值),有没有听出来过都算。还在听的那一轮据此知道该停
    /// (`SongAlignRound.stopIfDeclined`)。归零时偏移本来就是 0 也要让它知道,所以自己发布。
    @Published public private(set) var heardAlignmentDeclines = 0

    /// 上一次算进去的用户那一档(`handOffsetMs`),认出歌词管理里改的是不是正在放的这首。
    private var appliedHandOffsetMs = 0

    /// 用户自己接着调、归零、另敲了值:在听的那一轮停下;听出来过的那一层不再用,也别再自动听这首。
    /// 没有听出来过就不记「别再自动听」:用户动的是自己调的那一档,不是嫌听出来的不对。
    private func declineHeardAlignment() {
        heardOffsetMs = 0
        heardAlignmentBefore = nil
        heardAlignmentDeclines += 1
        guard let heard = heardAlignment, heard.state != .declined else { return }
        LyricsAutoAlignStore.shared.set(LyricsAutoAlignment(state: .declined), forKey: heardAlignmentKey)
    }

    /// 这一轮听之前那一层是什么,撤回时放回去。
    private var heardAlignmentBefore: (key: String, value: LyricsAutoAlignment?)?

    /// 正在放、能对着声音听的那首歌;播客、有声书、广告、电台口播、纯音乐、没有带时间的歌词时为 nil。
    public struct AlignableSong: Equatable, Sendable {
        /// `LyricsAutoAlignStore` 的键:换歌、换歌词、换录音都会变。
        public let key: String
        public let trackKey: String
        public let bundleID: String
        public let durationSecs: Double?
        public let isRadio: Bool
        public let isMusicVideo: Bool
        public let handTuned: Bool

        public init(key: String, trackKey: String, bundleID: String, durationSecs: Double?, isRadio: Bool, isMusicVideo: Bool, handTuned: Bool) {
            (self.key, self.trackKey, self.bundleID, self.durationSecs) = (key, trackKey, bundleID, durationSecs)
            (self.isRadio, self.isMusicVideo, self.handTuned) = (isRadio, isMusicVideo, handTuned)
        }

        /// 同一份歌词,可「该不该自动听」要重判:网页版是不是 MV 晚于歌词才知道,手调随时会改。
        public func needsReview(since old: AlignableSong) -> Bool {
            (isRadio, isMusicVideo, handTuned) != (old.isRadio, old.isMusicVideo, old.handTuned)
        }

        /// 还是那首歌、那份歌词、那份录音,听到一半的接着听。
        public func continues(_ old: AlignableSong) -> Bool {
            bundleID == old.bundleID && LyricsAutoAlignStore.isSameRecording(key, old.key)
        }
    }

    public var alignableSong: AlignableSong? {
        guard let snapshot = lastSnapshot, let bundleID = snapshot.bundleIdentifier, syncEngine.hasContent, !currentTrackUsesTranscript,
              !isCurrentTrackInstrumental, !lyricLinesSuppressed, !isRadioTalkBreak else { return nil }
        let key = heardAlignmentKey
        guard !key.isEmpty else { return nil }
        return AlignableSong(key: key, trackKey: snapshot.trackKey, bundleID: bundleID, durationSecs: currentDurationMs.map { Double($0) / 1000 },
                             isRadio: snapshot.isRadio == true, isMusicVideo: isMusicVideo, handTuned: handOffsetMs != 0)
    }

    public var alignmentLyrics: LyricsSyncEngine.AlignmentLyrics { syncEngine.alignmentLyrics }

    /// 播放位置 `rawMs` 处屏上的歌词按差多少秒显示(`SongSpeechMatch` 的口径,正数是声音比歌词晚)。不含「全部播放器」基准。
    public func shownLyricsDelaySecs(atRawMs rawMs: Int) -> Double {
        -Double(handOffsetMs + playerOwnOffsetMs + companionOffset(atRawMs: rawMs) + heardOffset(atRawMs: rawMs)) / 1000
    }

    /// 听出来从 `fromSecs` 起差 `diff` 秒,在 `atSecs` 附近听的。`isFirst` 是这一轮的头一个结论,整首换成它;后面的接着加一段。
    public func adoptHeardAlignment(forKey key: String, diff: Double, fromSecs: Double, atSecs: Double, isFirst: Bool) {
        guard isAlignable(key) else { return }
        let old = heardAlignment, segment = LyricsAutoAlignment.Segment(fromMs: Int(fromSecs * 1000), atMs: Int(atSecs * 1000),
                                                                        neededMs: -Int((diff * 1000).rounded()))
        var next = LyricsAutoAlignment(state: .aligned, manualMs: handOffsetMs, playerMs: playerOwnOffsetMs)
        if isFirst {
            heardAlignmentBefore = (key, old)
            next.segments = [segment]
        } else {
            // 这一轮听到一半,用户归零、撤回了:以用户的为准。
            guard old?.state != .declined else { return }
            // 头一个结论是「本来就对得上」时,听过的那一处照原样:按此刻屏上的数补一段。
            let fineAt = old?.segments.first?.atMs ?? 0
            let before = old?.state == .aligned ? old?.segments ?? [] : [LyricsAutoAlignment.Segment(
                fromMs: 0, atMs: fineAt, neededMs: handOffsetMs + playerOwnOffsetMs + companionOffset(atRawMs: fineAt))]
            if old?.state != .aligned { heardAlignmentBefore = (key, old) }
            next.segments = LyricsAutoAlignment.inserting(segment, into: before)
        }
        LyricsAutoAlignStore.shared.set(next, forKey: key)
        applyOffsets()
    }

    /// 在 `atSecs` 听过了,本来就对得上:记下来,以后不用再听。用户撤回过、又按按钮重新听的,原来那个「别再听」的记号也换掉,
    /// 后面的段才接得上。
    public func noteHeardAlignmentFine(forKey key: String, atSecs: Double) {
        guard isAlignable(key), heardAlignment == nil || heardAlignment?.state == .declined else { return }
        let at = Int(atSecs * 1000)
        LyricsAutoAlignStore.shared.set(LyricsAutoAlignment(state: .fine, segments: [.init(
            fromMs: 0, atMs: at, neededMs: handOffsetMs + playerOwnOffsetMs + companionOffset(atRawMs: at))]), forKey: key)
    }

    private func isAlignable(_ key: String) -> Bool { alignableSong.map { LyricsAutoAlignStore.isSameRecording($0.key, key) } ?? false }

    /// 撤回这一轮听出来的:回到听之前的样子,用户手调的那份从头到尾没动过。
    public func undoHeardAlignment() {
        let key = heardAlignmentKey
        guard !key.isEmpty, heardAlignment?.state == .aligned else { return }
        let before = heardAlignmentBefore.flatMap { LyricsAutoAlignStore.isSameRecording($0.key, key) ? $0.value : nil }
        heardAlignmentBefore = nil
        LyricsAutoAlignStore.shared.set(before?.state == .aligned ? before : LyricsAutoAlignment(state: .declined), forKey: key)
        applyOffsets()
    }

    /// 清掉全部听出来的值之后,正在放的这首当场跟上。
    public func heardAlignmentsCleared() {
        heardAlignmentBefore = nil
        guard lastSnapshot != nil else { return }
        applyOffsets()
    }

    /// 歌词那一版的时长:显示的这份歌词的来源自报的曲长,还没有判决时为 nil。读盘在后台。
    public func lyricsVersionDurationSecs() async -> Double? {
        guard let key = lastSnapshot?.trackKey, let context = musicVideoLyricsContext(forKey: key), let cacheKey = context.cacheKey else { return nil }
        let lyricsSource = context.lyricsSource
        return await Task.detached(priority: .utility) {
            DecisionSidecar.loadRecord(key: cacheKey, directory: LyrimusePaths.configFile(DecisionSidecar.directoryName))
                .flatMap { MusicVideoTimeline.songDurationSecs(fromDecisionRecord: $0, lyricsSource: lyricsSource) }
        }.value
    }

    /// 显示着带时间轴的歌词时给遥测记这首歌此刻的偏移(单曲 + 电台那一层,和这个播放器用的基准),广告、还没有正文时不记。
    /// 分档与去重在 `TelemetryActivity.noteLyricsOffset`,见 14 章决策 311。
    private func noteOffsetTelemetry(songMs: Int, radio: Bool, userChanged: Bool) {
        guard TelemetryActivity.shared.isRecording, syncEngine.hasContent, !isCurrentTrackAdBreak,
              let snapshot = lastSnapshot, snapshot.trackKey != "|", !currentOffsetKey.hasSuffix("|") else { return }
        let bundleID = snapshot.bundleIdentifier
        let store = LyricsOffsetStore.shared
        TelemetryActivity.shared.noteLyricsOffset(
            track: snapshot.trackKey, bundleID: bundleID, songMs: songMs, radio: radio, userChanged: userChanged,
            baseMs: store.baseOffsetMs(forBundleID: bundleID), playerBase: store.hasPlayerOffset(forBundleID: bundleID))
    }

    // 供"歌词管理"窗口的偏移输入框用——那边直接写 LyricsOffsetStore(不经过
    // nudge/reset,是敲一个具体数值),写完之后调这个让当前正在播的这首歌(如果编辑的
    // 恰好就是它)立刻用上新值,不用等下次换歌。跟别的歌词内容(key 对不上当前曲目)
    // 无关时,这里只是把 currentOffsetKey 对应的值重新读一遍、原样赋回去,是个安全的
    // 空操作。
    public func refreshOffsetFromStore() {
        guard lastSnapshot != nil else { return }
        // 听出来的是在原来那个值上算的,作废。改的是别的歌时这首的值没变,不动;从同曲别的写法借来的值在歌词缓存重建期间
        // 读不到,那不是用户改的,也不从这里走。
        if handOffsetMs != appliedHandOffsetMs { declineHeardAlignment() }
        applyOffsets(userChanged: true)
    }

    // 跟 syncEngine 实际加载的歌词内容(lyrics+lyricsYRC)绑在一起算出来的 key——见
    // reloadCurrentLyrics() 里怎么算的。只在换歌词内容那一刻更新一次,nudge/reset 直接
    // 复用,不用每次都重新拼一遍(也保证跟读校正值时用的是同一个 key)。
    private var currentOffsetKey = ""

    // 同一首歌在 LyricsPinStore 里的身份 —— 归一化的 enrich key(artist|title|album),
    // **不含**歌词内容指纹。两个 key 各管一件事:上面那个决定"这份校正值属于哪一份歌词
    // 内容",这个决定"哪首歌不许后台再换歌词源"。内容指纹恰恰是会变的那一半,拿它当 pin
    // 的身份等于"内容一换 pin 也失效",正好把要防的事情放过去(见 LyricsPinStore)。
    private var currentPinKey = ""

    /// 单曲校正值跟钉住联动时用的 pin key。显示的是播放器自家那份(currentPlayerLyricsSource 非 nil)时为空串:那份的校正值
    /// 只属于那份正文,不钉主歌词那条缓存,也不在两份之间挪值(syncPinToOffset 遇空串不动)。见 08 章决策 65。
    private var offsetPinKey: String { currentPlayerLyricsSource == nil ? currentPinKey : "" }

    /// 同一首歌的其它写法,单曲偏移按它读穿(见 LyricsOffsetSiblings)。跟 currentOffsetKey 同一刻算。
    private var currentOffsetSiblings = LyricsOffsetSiblings.none

    /// 这一刻在放的电台(载荷里的 `radioStationHash`),不是电台就是 nil。见 currentRadioOffsetKey。
    private var currentStationHash: String?

    /// 这首歌**在这个台上**的时间轴校准 key。不是电台 / 拿不到台标哈希 / 还没有曲目身份 → 空串,
    /// 那一层整个不适用。
    private var currentRadioOffsetKey: String {
        guard lastSnapshot?.isRadio == true, let hash = currentStationHash else { return "" }
        return LyricsOffsetStore.radioKey(stationHash: hash, trackKey: currentOffsetKey)
    }

    /// 上一次重灌时缓存内容的版本(`EnrichCacheReader.decodedContentVersion`)。变了就说明引擎又写过、已经解码上来,
    /// 当前这首歌的内容可能已经不是手上这一份了(见 apply() 里那段注释)。
    private var lastEnrichMTime: EnrichCacheReader.ContentVersion?

    /// enrich 缓存**已解码那一代**的版本(= `EnrichCacheReader.decodedContentVersion`)。
    ///
    /// 为什么要把它 @Published 出去:引擎解析一首没听过的歌要好几秒(cover_url 可能晚 8 秒才写进缓存),只靠曲目 / 封面字节的
    /// 变化触发的话,`PlaybackCoordinator.refreshHighResCover()` 换歌后 300ms 那一次查询时缓存里还没有这首歌,clearHighRes() 之后
    /// 就不再重试,整首歌都停在系统那张 100×100 上。这个信号让"缓存里多了东西"也能成为一个重查触发点,判据跟歌词重载用的是同一代
    /// 版本号,不会出现"歌词换上了、封面没跟上"的偏差。
    ///
    /// 只在**变化**时赋值:@Published 是 willSet 语义,同值重复赋会白广播一轮下游订阅。
    @Published public private(set) var enrichContentVersion: EnrichCacheReader.ContentVersion?

    /// 推进 `enrichContentVersion`(没变不发),返回此刻的版本。
    @discardableResult
    private func advanceEnrichContentVersion() -> EnrichCacheReader.ContentVersion {
        let version = EnrichCacheReader.decodedContentVersion
        if enrichContentVersion != version { enrichContentVersion = version }
        return version
    }

    /// reloadCurrentLyrics 的**全部**会影响引擎装载/派生状态的输入快照。相等 到 整段重算
    /// (简繁转换×3 + 引擎 load + allLines/gapMarkers 重建)可以跳过。
    /// trackKey 必须在里面:两首都没有歌词的歌五个字段全空相等,不带曲目身份的话
    /// 换歌会被闸误吞,currentOffsetKey/applyOffsets/allLines 的 idPrefix、以及 load 的
    /// 抬头识别(trackTitle/trackArtist)全部停留在上一首,偏移校正会串歌。
    private struct LyricsReloadSnapshot: Equatable {
        let trackKey: String
        let lyrics, lyricsTr, lyricsRoma, lyricsYRC, lyricsBG: String
        let instrumental, resolved: Bool
        // 补搜跑完时常常只翻这一位(正文还是空的、resolved 早就是真):不比它,这道闸会把那次重算吞掉,
        // currentTrackHasNoLyrics 不再更新,界面停在「搜索歌词中…」直到换歌。
        let searchIncomplete: Bool
        let lineBreaks: LineBreakOptions
        let variant: ChineseVariant
        let romanizationScripts: RomanizationScripts
        let japaneseReading: JapaneseReadingStyle
        let isCantonese: Bool
        let isHokkien: Bool
        // 没有时间戳的纯文本兜底(见 currentTrackPlainLyrics 头注)跟 lyrics 一样参与这道内容等值闸:不然采纳/更换
        // 一条纯文本候选之后,闸会因为其它字段没变误判"内容没变"而跳过重算,新内容显示不出来。
        let plainLyrics: String
        // Apple 名单可能比正文晚到(存量条目播放时才补),只变它也得重算。
        let songwriters: [String]
        // 借来的假名标注同理(存量条目播放时才补问)。
        let kanaDonor: String
        // 用户手改的假名标注、哪几句读音是用户写的:歌词管理保存后正文可能没变,只变它们也得重算。
        let kanaUser: String
        let romaUser: String
        // 认歌词开头抬头用的同曲条目歌名、歌手:引擎在缓存落盘几秒后才给新写法记上实体,正文没变、这一份变了也得重载。
        let headerAliases: [LRCParser.HeaderIdentity]
        let credit, plainCredit: LyricsCredit?
    }
    private var lastReloadSnapshot: LyricsReloadSnapshot?

    private func reloadCurrentLyrics() {
        guard let snapshot = lastSnapshot else { return }
        // 听书播放器的歌词是它推过来的字幕(见 PlayerSubtitles),「播客」和 Spotify 播客单集的是本机文字稿(见 ApplePodcastTranscripts),不查缓存。
        let transcript = PlayerSubtitles.lyrics(bundleID: snapshot.bundleIdentifier, album: snapshot.album, title: snapshot.title)
            ?? ApplePodcastTranscripts.lyrics(bundleID: snapshot.bundleIdentifier, title: snapshot.title, artist: snapshot.artist)
        // 放在等值闸之前:一条先按歌查缓存、随后才认出是单集时,两次都是空内容,闸会早退。
        let usesTranscript = transcript != nil
        if usesTranscript != currentTrackUsesTranscript { currentTrackUsesTranscript = usesTranscript }
        let found = transcript ?? PlaybackSimulation.current?.ownLyrics ?? EnrichCacheReader.lookup(
            artist: snapshot.artist ?? "",
            title: snapshot.title ?? "",
            album: snapshot.album ?? ""
        )
        // 这个播放器有它自家平台那份、而且是对着现在这份主歌词比出来的,就换用它(正文、译文、逐字、背景人声一起换;
        // 罗马音是对着主歌词那几行的,不带过去)。见 PlayerLyricsVersion。
        let playerVersion = PlayerLyricsVersion.chosen(
            found?.playerVersions ?? [:], bundleID: snapshot.bundleIdentifier,
            lyrics: found?.lyrics ?? "", lyricsYRC: found?.lyricsYRC ?? "")
        if playerVersion?.source != currentPlayerLyricsSource { currentPlayerLyricsSource = playerVersion?.source }
        let shown = playerVersion.map {
            PlayerLyricsShown(bundleID: snapshot.bundleIdentifier ?? "", source: $0.source, shiftMs: $0.shiftMs)
        }
        if shown != currentPlayerLyricsShown { currentPlayerLyricsShown = shown }
        let shownTr = playerVersion?.lyricsTr ?? found?.lyricsTr ?? ""
        let shownRoma = playerVersion == nil ? found?.lyricsRoma ?? "" : ""
        let shownYRC = playerVersion?.lyricsYRC ?? found?.lyricsYRC ?? ""
        let shownBG = playerVersion?.lyricsBG ?? found?.lyricsBG ?? ""
        // 见过中文歌词就记一笔(粘性,只置不清)。判据用共享的 `ChineseVariant.affects`,跟转换本身是同一个函数,别在这里另抄一份。
        // 刻意放在下面的等值闸之前:闸命中早退时这两个标志也必须照常更新。
        let raw = playerVersion?.lyrics ?? found?.lyrics ?? ""
        if !sawChineseLyrics, ChineseVariant.affects(raw) {
            sawChineseLyrics = true
        }
        // 逐曲的那个每次都要**重算**(它会来回变),不能跟着上面那个 `if !sawChineseLyrics`
        // 的早退一起被跳掉。译文只在**正在显示**时才算进来,理由见它声明处。
        currentLyricsSupportsChineseVariant = Self.supportsChineseVariant(
            lyrics: raw,
            translation: shownTr,
            translationVisible: showsTranslation)
        // 内容等值闸:失效键是整个 enrich 缓存文件的 mtime,引擎给别的歌写盘(专辑预取最多 30 首逐个落盘/译文回填/重打分)都会带着
        // 一字未变的 found 走到这里;不早退的话每次都白跑简繁转换×3 + 全套解析过滤 + 整曲罗马音/分词重算 + allLines/gapMarkers
        // 重建,单次 10-50ms 主线程,正撞上 30Hz 填色渲染。快照含 resolved/instrumental:它们翻转("搜索中"→"确实没有")时快照
        // 必不相等,不会被闸吞掉;比较用 String ==(mtime 已变时 lookup 是新解码实例,引用比较必 miss,别指望它)。闸只跳"重算",
        // 不跳上面的粘性置位;闸后的 found 派生赋值(hasLyricsContent 等)在快照相等时算出来的必然是同值,skip 无害。
        let reloadSnapshot = LyricsReloadSnapshot(
            trackKey: "\(snapshot.artist ?? "")|\(snapshot.title ?? "")|\(snapshot.album ?? "")",
            lyrics: raw,
            lyricsTr: shownTr,
            lyricsRoma: shownRoma,
            lyricsYRC: shownYRC,
            lyricsBG: shownBG,
            instrumental: found?.instrumental ?? false,
            resolved: found?.resolved ?? false,
            searchIncomplete: found?.searchIncomplete ?? false,
            lineBreaks: lineBreaks,
            variant: chineseVariant,
            romanizationScripts: romanizationScripts,
            japaneseReading: japaneseReading,
            isCantonese: found?.isCantonese ?? false,
            isHokkien: found?.isHokkien ?? false,
            plainLyrics: found?.plainLyrics ?? "",
            songwriters: found?.songwriters ?? [],
            kanaDonor: found?.kanaDonor ?? "",
            kanaUser: found?.kanaUser ?? "",
            romaUser: playerVersion == nil ? found?.romaUser ?? "" : "",
            headerAliases: EnrichCacheReader.headerAliases(
                artist: snapshot.artist ?? "", title: snapshot.title ?? "", album: snapshot.album ?? ""),
            credit: (playerVersion == nil ? found?.lyricsCredit : playerVersion?.credit).flatMap { $0.isShown ? $0 : nil },
            plainCredit: found?.plainLyricsCredit.flatMap { $0.isShown ? $0 : nil })
        if reloadSnapshot == lastReloadSnapshot {
            logger.debug("lyrics reload skipped: content unchanged (mtime-only churn)")
            // 正文没变,读穿的兄弟写法却可能变了(缓存重建完才拿得到、引擎给这条补上了实体):单独对一次。
            let siblings = EnrichCacheReader.offsetSiblings(
                artist: snapshot.artist ?? "", title: snapshot.title ?? "", album: snapshot.album ?? "")
            if siblings != currentOffsetSiblings {
                currentOffsetSiblings = siblings
                applyOffsets()
            }
            return
        }
        lastReloadSnapshot = reloadSnapshot
        // 内容真变了才清防回跳(LineSelectionHold):只是缓存文件被别的歌写了一下、内容没变的那次不算重载。
        lineSelectionHeldMs = nil
        // 简繁转换只作用在展示上:正文、译文、逐字数据都转,罗马音是拉丁字母不用转。
        // 逐字数据整串转是安全的 —— 时间戳是数字,转换只碰汉字。
        let variant = chineseVariant
        // 日文歌里被源写成简体的汉字先修回(`JapaneseKanjiRepair`,规则见那边),再做
        // 用户的简繁偏好。顺序无所谓 —— `converted` 见到假名就整份放过,对日文歌本来就是空操作 ——
        // 但概念上先修源的错、再套用户的偏好。整首判定用正文,正文为空(只有逐字)才看逐字串;
        // 译文是中文、罗马音是拉丁字母,都不进修回。
        // 同形异码字(康熙部首等)最先换回标准字,署名过滤、日文汉字修复、简繁转换、罗马音都按标准字认。
        // 只换送进引擎的文本;下面算校正值 key 的仍用缓存原文。
        let text = HanCompatibility.normalized(raw)
        let rawYRC = HanCompatibility.normalized(shownYRC)
        let japaneseSong = Romanizer.looksJapaneseSong(text.isEmpty ? rawYRC : text)
        // 排字语言要在引擎加载之前设好:加载时就会按各面宽度断句、量宽度,量宽度要跟画字同一口径。
        LyricTypesetting.setJapaneseSong(japaneseSong)
        LyricTypesetting.setTraditionalChinese(variant == .traditional)
        // 引擎侧还有第二道指纹早退(见 LyricsSyncEngine.load 注释),两道闸各管一层:这里
        // 管"连转换都别做",那里兜"其它调用方/清过发布状态后的重灌"。
        syncEngine.load(
            lyrics: variant.converted(JapaneseKanjiRepair.repair(text, japaneseSong: japaneseSong)),
            lyricsTr: variant.converted(HanCompatibility.normalized(shownTr)),
            lyricsRoma: shownRoma,
            lyricsYRC: variant.converted(JapaneseKanjiRepair.repair(rawYRC, japaneseSong: japaneseSong)),
            lyricsBG: variant.converted(HanCompatibility.normalized(shownBG)),
            // 借来的假名标注按行文字对上正文,所以跟正文做同样的变换。
            kanaDonor: variant.converted(JapaneseKanjiRepair.repair(
                HanCompatibility.normalized(found?.kanaDonor ?? ""), japaneseSong: japaneseSong)),
            kanaUser: variant.converted(JapaneseKanjiRepair.repair(
                HanCompatibility.normalized(reloadSnapshot.kanaUser), japaneseSong: japaneseSong)),
            romaUser: reloadSnapshot.romaUser,
            // 用来认出歌词文件开头那行「曲名 - 歌手」抬头,见 looksLikeHeaderLine;同曲条目里别的写法的歌名、歌手也算。
            trackTitle: snapshot.title ?? "",
            trackArtist: snapshot.artist ?? "",
            headerAliases: reloadSnapshot.headerAliases,
            romanizationScripts: romanizationScripts,
            japaneseReading: japaneseReading,
            songIsCantonese: found?.isCantonese ?? false,
            songIsHokkien: found?.isHokkien ?? false,
            lineBreaks: lineBreaks,
            creditLine: reloadSnapshot.credit?.line ?? "",
            spokenText: found?.lyricsSource == TelemetryLyricSource.subtitles,
            silentUntilMs: ApplePodcastTranscripts.silentUntilMs(
                bundleID: snapshot.bundleIdentifier, title: snapshot.title, artist: snapshot.artist)
        )
        refreshSongWidths()
        // 以前按带 BOM 的正文算过指纹、存下的校正值,先挪到新 key 上(见 LyricsOffsetStore.adoptLegacyKey)。
        // 单曲校正值按显示的这份正文算 key:换用播放器自家那份时它有自己的校正值,不跟主歌词的混。
        LyricsOffsetStore.shared.adoptLegacyKey(
            artist: snapshot.artist ?? "", title: snapshot.title ?? "",
            lyrics: raw, lyricsYRC: shownYRC)
        currentOffsetKey = LyricsOffsetStore.trackKey(
            artist: snapshot.artist ?? "",
            title: snapshot.title ?? "",
            lyrics: raw,
            lyricsYRC: shownYRC
        )
        // 钉在这首实际落着的那条缓存上(EnrichCacheReader.resolvedKey,含旧规则兜底),时长变体位照留:引擎按变体键判钉住没有,
        // 「歌词管理」的 pinKey 也是缓存 key 本身,剥掉的话校准钉到另一段录音上,两段之间来回搬。缓存里还没有这首时用
        // EnrichCacheKeys.normalizedKey(引擎马上按它新建),不能拿播放器报的原始三段自己拼。
        let pinArtist = snapshot.artist ?? "", pinTitle = snapshot.title ?? "", pinAlbum = snapshot.album ?? ""
        currentPinKey = EnrichCacheReader.resolvedKey(artist: pinArtist, title: pinTitle, album: pinAlbum)
            ?? EnrichCacheKeys.normalizedKey(artist: pinArtist, title: pinTitle, album: pinAlbum)
        currentOffsetSiblings = EnrichCacheReader.offsetSiblings(
            artist: snapshot.artist ?? "", title: snapshot.title ?? "", album: snapshot.album ?? "")
        applyOffsets()
        // hasLyricsContent/allLines 只在真的变化时才赋值——理由跟上面 apply() 里
        // title/artist/album 的同款注释一样。这个函数不止在真的换歌时调用,"歌词还没
        // 解析完、每轮都重试"那个分支(见 apply() 里 `!syncEngine.hasContent` 条件)会让
        // 这个函数在同一首歌播放期间被反复调用——这种情况下 hasContent 和 allLines 每次
        // 算出来的都是同一个"还没解析出来"的空结果,无条件赋值会白白触发订阅者(含"歌词
        // 窗口")重渲染。allLines 是 [LyricsWindowLine],Equatable(见 LyricsSyncEngine.swift
        // 里的定义),数组比较是安全、开销可忽略的操作(同一首歌的行数通常只有几十行)。
        let newHasContent = syncEngine.hasContent
        if newHasContent != hasLyricsContent { hasLyricsContent = newHasContent }
        let newInstrumental = found?.instrumental ?? false
        if newInstrumental != isCurrentTrackInstrumental { isCurrentTrackInstrumental = newInstrumental }
        // 解析跑完了、又不是纯音乐、还是一句都没有 —— 那就是真的没有,别再说"搜索中"。
        // 但"跑完了"不等于"问过了":那一轮要是有源因为熔断冷却被整个跳过(直连 DNS 抽风
        // 之类),下这个结论就是把一次网络事故说成了这首歌的属性。searchIncomplete 就是
        // 那种情况,引擎那边还欠一次快速补搜,界面继续说"搜索中"才是实话——它不会
        // 无限转圈,补搜一跑完这个标记就没了,详见 EnrichCacheLyrics.searchIncomplete。
        let newNoLyrics = (found?.resolved ?? false) && !newHasContent && !newInstrumental
            && !(found?.searchIncomplete ?? false)
        if newNoLyrics != currentTrackHasNoLyrics { currentTrackHasNoLyrics = newNoLyrics }
        // 纯文本兜底只在"确实没有能同步显示的版本"时才有展示意义——newHasContent 为 true
        // 时(不管是不是这首歌待会儿又补出了带时间戳的版本)优先用那份,不显示纯文本,
        // 避免"歌词窗口"同时收到两份内容不一定完全一致的候选、不知道信哪个。
        let newPlainLyrics = newHasContent ? "" : HanCompatibility.normalized(found?.plainLyrics ?? "")
        if newPlainLyrics != currentTrackPlainLyrics { currentTrackPlainLyrics = newPlainLyrics }
        // Apple 名单跟正文一样过简繁转换;署名行取出的名单本来就是从转换后的正文里取的。
        let newSongwriters = newHasContent
            ? LyricSongwriters.shown(
                apple: (found?.songwriters ?? []).map { variant.converted(HanCompatibility.normalized($0)) },
                credits: syncEngine.creditSongwriters)
            : []
        if newSongwriters != currentTrackSongwriters { currentTrackSongwriters = newSongwriters }
        let newCredit = newHasContent ? reloadSnapshot.credit : newPlainLyrics.isEmpty ? nil : reloadSnapshot.plainCredit
        if newCredit != currentLyricsCredit { currentLyricsCredit = newCredit }
        // "歌词窗口"的全部行只在换歌词内容这一刻重新构造一次——同一首歌播放期间歌词
        // 本身不变,不需要每一拍都重算。idPrefix 用 currentOffsetKey(已经是
        // 按当前曲目算出来的标识),保证换歌后这里产出的每个 LyricsWindowLine.id 整体
        // 跟上一首歌不同,SwiftUI 的 ForEach 才会做一次干净的整体替换而不是逐行"变形"
        // (见 LyricsWindowLine 类型定义处的注释)。
        let buildStarted = Date()
        let newAllLines = syncEngine.allLines(idPrefix: currentOffsetKey)
        let buildTook = Date().timeIntervalSince(buildStarted)
        // 这一下在主线程上:用时满 slowWindowLinesBuildSecs 就记一行,看得出换歌时卡在这里多久。
        if buildTook >= Self.slowWindowLinesBuildSecs {
            logger.notice("lyrics: built \(newAllLines.count) window lines in \(Int(buildTook * 1000))ms")
        }
        if newAllLines != allLines { allLines = newAllLines }
        // 间奏点跟 allLines 同一时机重算 —— 纯由时间轴决定,同一首歌播放期间不变。
        let newMarkers = syncEngine.gapMarkers()
        if newMarkers != lyricsGapMarkers { lyricsGapMarkers = newMarkers }
        noteLyricsTelemetry(trackKey: reloadSnapshot.trackKey, hasContent: newHasContent, instrumental: newInstrumental,
                            noLyrics: newNoLyrics, plain: newPlainLyrics, isCantonese: found?.isCantonese ?? false,
                            source: playerVersion?.source ?? found?.lyricsSource,
                            origin: playerVersion?.origin ?? found?.lyricsOrigin, plainSource: found?.plainLyricsSource,
                            miss: found?.missReason)
        logger.debug("lyrics reloaded: hasContent=\(self.syncEngine.hasContent) found=\(found != nil)")
    }

    /// 词只来自字幕、文字稿的节目(见 `currentTrackUsesTranscript`)没有词时不算「没找到歌词」:没有去搜过。有词的照记。
    /// 纯函数,selftest 覆盖。
    public nonisolated static func countsLyricsResult(hasContent: Bool, usesTranscript: Bool) -> Bool {
        hasContent || !usesTranscript
    }

    /// 这首歌的歌词落定了(有词、纯音乐、或搜完确实没有)就给遥测记一笔;还在搜、广告、没有文字稿的单集不记。`source` 是显示的那份主歌词的来源
    /// (换用了播放器自家那份时是那份的),`origin` 是那份正文从哪来,`plainSource` 是纯文本兜底的来源(纯文本档不分本机 / 联网),`miss` 是没找到的原因。
    /// 判语言和记账在 `telemetryQueue` 上按交来的顺序做:拉丁字母这类要系统认语言(`NLLanguageRecognizer`),每次都现装一遍
    /// 语言识别模型、读模型文件,不能放在主线程上。见 14 章决策 237。
    private func noteLyricsTelemetry(trackKey: String, hasContent: Bool, instrumental: Bool, noLyrics: Bool,
                                     plain: String, isCantonese: Bool, source: String?, origin: String?, plainSource: String?,
                                     miss: TelemetryLyricsMiss?) {
        guard TelemetryActivity.shared.isRecording, !isCurrentTrackAdBreak, trackKey != "||",
              hasContent || instrumental || noLyrics,
              Self.countsLyricsResult(hasContent: hasContent, usesTranscript: currentTrackUsesTranscript) else { return }
        let result = TelemetryLyricsResult(LyricsKind.classify(
            hasWordTiming: syncEngine.showsWordTiming, hasLyrics: hasContent,
            hasPlainTextFallback: !plain.isEmpty, isInstrumental: instrumental))
        let sample: (script: LyricScript, text: String)?
        switch result {
        case .word, .line:
            sample = syncEngine.telemetryLanguageSample
        case .plain, .instrumental, .none:
            sample = nil
        }
        let shown = result == .plain ? plainSource : source
        let shownOrigin = result == .plain ? nil : origin
        let now = Date()
        Self.telemetryQueue.async {
            let language: TelemetrySongLanguage?
            if result == .plain {
                // 整首文字种类同样可能要系统认语言(西里尔字母分不出是哪种时)。
                let script = Romanizer.songScript(of: plain)
                language = TelemetrySongLanguage(
                    script: isCantonese && (script == .chinese || script == .korean) ? .cantonese : script, text: plain)
            } else {
                language = sample.map { TelemetrySongLanguage(script: $0.script, text: $0.text) }
            }
            let counts = TelemetryActivity.shared.noteLyricsResult(track: trackKey, result: result, source: shown, origin: shownOrigin,
                                                                   miss: miss, language: language, now: now)
            if let counts { TelemetryFirstDay.shared.noteSongs(day: Telemetry.day(now), lyrics: counts) }
            if TelemetryLyricSource.results.contains(result) { TelemetryFirstDay.shared.noteLyricsShown() }
        }
    }
    /// 歌词结果记账的串行队列,同一首后到的那笔晚记,`noteLyricsResult` 按它挪档。
    private nonisolated static let telemetryQueue = DispatchQueue(label: "lyrimuse.telemetry.lyrics", qos: .utility)

    /// 换歌时整首歌词行(`allLines`)建了这么久就记一行日志。
    private static let slowWindowLinesBuildSecs: TimeInterval = 0.05

    // 换歌那一刻异步取一次封面图(子进程调用,挪到后台线程,理由跟 poll() 一样)。等
    // 结果回来时如果又换了下一首歌(expectedKey 跟这时的 lastKey 对不上),说明这份图
    // 已经过时,直接丢弃——不会把上一首歌的封面错挂到新歌上。拿不到(没有 media-control
    // 二进制/bundle id 对不上/这首歌本来就没有封面数据)时置 nil,不保留上一首歌的封面
    // 硬挂着——跟 title/artist/album 故意保留"最近一次播放信息"是两回事:那三个字段是
    // 文字,显示旧值不会误导人;封面是背景图,挂着上一首歌的图会让人以为"这就是当前
    // 这首歌的封面",必须清空。
    // 换歌后"旧封面最多还能挂多久"的兜底期限,从**一次取图结束**算起:取图回来了却还没定案(读空、载荷还是
    // 上一首的),旧封面最多再挂 3 秒。取图还在路上时期限另算,见 artworkInFlightBackstop —— 那段时间没有任何
    // 证据说明这首歌没有封面,只是子进程还没回来。
    private static let artworkStaleTimeout: TimeInterval = 3
    // 一次取图还在路上时的兜底期限:子进程最多跑 MediaControlClient.artworkTimeout 就会被收掉,再加 artworkStaleTimeout 的宽限。
    // 机器满载时起子进程、读几百 KB 的 base64 本身就可能超过 3 秒,期限太短的话兜底会在取图还没返回时先开火,同一张专辑的下一首
    // 也会先把封面清掉、几秒后才回来。这个期限只防子进程真卡死,正常取图远远用不到。
    private static let artworkInFlightBackstop: TimeInterval = MediaControlClient.artworkTimeout + artworkStaleTimeout
    private var artworkStaleTimeoutTask: Task<Void, Never>?

    /// 换歌时安排一次"旧封面过期清理"。只在真的有旧封面可挂时才安排——本来就没有封面的
    /// 情况下什么都不用做。取图回调先到就会把这个任务取消掉(见 fetchArtworkForCurrentTrack)。
    private func scheduleArtworkStaleTimeout(forKey key: String, after: TimeInterval? = nil) {
        artworkStaleTimeoutTask?.cancel()
        artworkStaleTimeoutTask = nil
        guard artworkData != nil else { return }
        let deadline = after ?? Self.artworkStaleTimeout
        artworkStaleTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(deadline))
            guard !Task.isCancelled, let self, self.lastKey == key else { return }
            logger.debug("artwork stale timeout: clearing previous cover after \(deadline)s")
            self.artworkData = nil
            self.artworkAverageHex = nil
            self.artworkStaleTimeoutTask = nil
        }
    }

    // 换歌后取图拿到 nil 时的重试节奏(秒)。切歌那一刻系统 Now Playing 的封面往往还没更新完,media-control 会先返回"有新曲目
    // 元数据、但没有 artworkData"。不能一次 nil 就当成"这首歌没有封面"定案:整首歌都会显示占位音符 + 系统浅色背景(切歌后录屏:
    // 左栏平均亮度从 0.446 升到 0.946 并一直保持),表现是"切歌白屏一下子"。
    //
    // 间隔递增而不是等间隔:绝大多数情况第一次重试(0.3s)就有了,不值得为罕见的慢场景把每次切歌都拖长。
    //
    // 不能只按这几个 sleep 之和(2.1s)去论证"落在 artworkStaleTimeout(3s)之内":这条链上还有最多 4 次 attempt(),每次都要
    // fork media-control 子进程、把几百 KB 的 base64 封面读到 EOF、waitUntilExit 再解码,单次就是几百毫秒量级。只要平均往返超过
    // ~225ms,3s 的兜底就会在重试还没跑完时先开火,把旧封面清掉(先闪成系统浅色背景,重试成功后再闪回来)。所以每次重试前把兜底
    // 任务重新排一遍(见 fetchArtworkForCurrentTrack 里的调用),期限盖住这次等待加下一次取图(artworkInFlightBackstop),既不会
    // 打断重试,也保留"子进程真挂住就别无限期挂着旧封面"。
    private static let artworkRetryDelays: [TimeInterval] = [0.3, 0.6, 1.2]

    // 首轮定案后按这张表再确认几次(累计 3 / 8 / 16 / 31 秒)。两件事靠它收敛:
    //
    // 1. 首轮可能抓到"新标题+旧封面"的合体载荷 —— 识别陈旧封面靠的是载荷自带的
    //    artist/title(见 fetchArtwork 的 trackKey 注释),但系统侧先换标题、封面字段
    //    晚一拍才刷时,这份陈旧带着**新歌**的标识,首轮的比对拦不住。
    // 2. 播放器会**先推自己的占位图、真封面晚几秒才推**。酷狗 3.3.2 实测:换歌后头 8 秒
    //    推的是它内置的那张蓝底黑胶唱片(同一张图被本机十几首歌共用),之后才换成真封面。
    //    网易云"先给占位图、匹配到曲库后换真图"是同一类行为。
    //
    // 别退回"只确认一次"。3 秒那一档整个落在占位期里,字节没变就不替换、之后再也不看,
    // 结果是**整首歌**都挂着播放器的占位图。它是一张合法的 600×600 JPEG,取图这条路上没有
    // 任何一道判据能识破它,日志里也不留痕迹——看起来完全像"封面取不到"。
    //
    // 登记在案的占位图(KnownPlaceholderArtwork)只是它的补充,不能替代它:那张表按字节指纹认图,
    // 播放器换一版内置图就静默失效。按时间多确认几次是通用的——没有这个行为的播放器只是多几次
    // 字节比对,相同就原样丢弃。
    //
    // 档位密在 3~16 秒之间,是按占位期的实测分布排的:同一个播放器上量到过 3.2 / 7 / 8 秒
    // 三种翻转时刻。稀疏排法(累计 3 / 8 / 16)在 8 秒那一档翻转的歌上最坏要等到第 16 秒才
    // 换掉占位图;加密到累计 3 / 6 / 9 / 12 / 16 之后,翻转到换上的滞后收在 3 秒以内。
    // 首尾两档不动:3 秒是"翻转最快的那种"能赶上的最早时机,31 秒是整条确认链的收尾。
    // 别为了省这两次取图把中间挖空——挖掉的正是占位期的众数所在。
    private static let artworkConfirmDelays: [TimeInterval] = [3, 3, 3, 3, 4, 15]

    // 首轮留着旧封面等真图(见 fetchArtworkForCurrentTrack 里的 holdingPrevious)最多等到二次确认的
    // 哪一档(累计秒数)。9 秒盖住实测的换图时刻(酷狗占位图 3.2 / 7 / 8 秒;Spotify 系统侧切到新歌
    // 常见 3~9 秒),到这一档还没等到就当场清掉旧封面。清理必须在确认循环里做,别交给定时器:
    // 确认间隔和 artworkStaleTimeout 都是 3 秒,定时器的期限必然跟某一档确认撞在一起,旧封面先被
    // 清成灰底、下一拍真图才到。
    private static let artworkHoldLimit: TimeInterval = 9

    /// 封面载荷的曲目标识和当前曲目是否算同一首。大小写不敏感:media-control 对同一首歌报过大小写不一致的元数据,按大小写敏感
    /// 比对的话那类歌会被误判成"别的歌的封面"而永远显示占位。
    public nonisolated static func artworkKeyMatches(_ payloadKey: String, _ expectedKey: String) -> Bool {
        payloadKey.compare(expectedKey, options: [.caseInsensitive]) == .orderedSame
    }

    /// 一次取图为什么没换上(英文,进日志):取图那边给的原因,或者载荷里的图是别的歌的、是登记在案的占位图。取到了这首的图
    /// 返回 nil。纯函数,selftest 覆盖。
    public nonisolated static func artworkMissDescription(data: Data?, payloadKey: String?, miss: String?,
                                                          expectedKey: String) -> String? {
        if let miss { return miss }
        guard let data else { return "no artwork" }
        guard let payloadKey else { return "the system cover carries no track key" }
        if !artworkKeyMatches(payloadKey, expectedKey) { return "the system cover belongs to \(payloadKey)" }
        if KnownPlaceholderArtwork.isPlaceholder(data) { return "the player's built-in placeholder" }
        return nil
    }

    /// 洛雪换歌后交给系统的头一两张封面可能还是上一首的,载荷里的标题却已经是新歌,按标识认不出:跟换歌时挂着的那张字节相同、
    /// 两首的专辑名又都有且不同,就当成它还没换图。专辑相同(同一张专辑的下一首)或缺专辑名时照常采纳。见 02 章决策 132。纯函数,selftest 覆盖。
    public nonisolated static func lxMusicArtworkIsPrevious(bundleID: String?, data: Data?, previousData: Data?,
                                                            previousAlbum: String?, album: String?) -> Bool {
        guard bundleID == PlaybackPlayer.lxMusic.bundleIdentifier, let data, let previousData, data == previousData else {
            return false
        }
        let before = previousAlbum?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let now = album?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !before.isEmpty && !now.isEmpty && before.compare(now, options: [.caseInsensitive]) != .orderedSame
    }

    /// 洛雪自己给这一首的封面,取图时排在系统那份前面:先要开放 API 推来的(开着、推的是这一首时),再要引擎从它本机列表记下的
    /// (`player_covers`),都没有或下不到时 nil。它交给系统的封面换歌后会一直停在上一张(咪咕源的封面地址它自己也加载不出来),
    /// `lxMusicArtworkIsPrevious` 按字节跟换歌前那张比,只认得出紧挨着的那一次:App 刚启动、上一首已换成这里的封面时都认不出,
    /// 会把上一首的图当成这首的、再交给引擎存成设备封面。见 02 章决策 136。`listed` 是这一首的 `player_covers` 里洛雪那张
    /// (`EnrichCacheReader.playerCoverURLs` 只能在主线程读,调用方先取好)。会阻塞到下载结束,只在取图队列上调;两个闭包给 selftest 换。
    public nonisolated static func lxMusicOwnArtwork(
        title: String?, artist: String?, listed: URL?,
        openAPI: (String?, String?) -> Data? = { LXMusicOpenAPI.shared.artworkData(title: $0, artist: $1) },
        download: (URL) -> Data? = { LXMusicOpenAPI.shared.artworkData(url: $0) }
    ) -> (data: Data, from: String)? {
        if let data = openAPI(title, artist) { return (data, "open API") }
        guard let listed, let data = download(listed) else { return nil }
        return (data, "its list")
    }

    /// 上一次记「用了洛雪自带封面」那行日志的那首:取图每隔几秒复核一次,同一首只记第一次。
    private nonisolated static let lxOwnArtworkLoggedKey = OSAllocatedUnfairLock<String?>(initialState: nil)

    /// 上一轮取图时那首的专辑名(`lxMusicArtworkIsPrevious` 拿它跟这一首比)。
    private var artworkFetchAlbum: String?

    /// 二次确认那张表跑完、这首还没有系统封面时,隔多久再取一次:5 分钟内 15 秒一次,之后 60 秒一次。纯函数,selftest 覆盖。
    public nonisolated static func artworkLateRetryDelay(afterWaiting waited: TimeInterval) -> TimeInterval {
        waited < 300 ? 15 : 60
    }

    /// 每起一轮取图加一。同一首重新开播(快照断过一拍、切走又切回)会另起一轮,上一轮还在等晚到的封面就让给它。
    private var artworkFetchGeneration = 0

    /// 这一首最近一拍报的本地文件(`local_file`)。换歌时清空。
    private var artworkLocalFile: ArtworkLocalFile?

    public struct ArtworkLocalFile: Equatable, Sendable {
        public var key: String
        public var path: String
        public init(key: String, path: String) {
            self.key = key
            self.path = path
        }
    }

    /// 这一拍的本地文件要不要让封面重取:同一首(`key` 跟记下的一样)换成了另一个文件才要;头一次记下、换了歌都不要
    /// (换歌那一拍 apply 已经取过)。纯函数,selftest 覆盖。
    public nonisolated static func localFileSwitchRefetchesArtwork(previous: ArtworkLocalFile?, key: String, path: String) -> Bool {
        guard let previous else { return false }
        return previous.key == key && previous.path != path
    }

    public enum FileSwitchArtworkOutcome: Equatable, Sendable { case hold, unchanged, replace }

    /// 换文件那一轮取到的封面怎么落:没取到就留着现在挂着的、交给确认循环(到 `artworkHoldLimit` 那一档还没有才清);
    /// 跟挂着的逐字节相同就不重发(不重画、不重新取色);不同才换。纯函数,selftest 覆盖。
    public nonisolated static func fileSwitchArtworkOutcome(fetched: Data?, shown: Data?) -> FileSwitchArtworkOutcome {
        guard let fetched else { return .hold }
        return fetched == shown ? .unchanged : .replace
    }

    /// 同一首换了本地文件(几份拷贝嵌的封面不一样):按正在放的那份重取封面。只起取图这一件事,不算换歌:歌词、收听、
    /// 换歌动效、位置都不动;只读系统会话和文件,不联网。publishPlaybackState 每拍带着算好的 `local_file` 调。见 03 章决策 74。
    private func followLocalFileArtwork(path: String?, snapshot: MediaControlSnapshot) {
        let key = snapshot.identityKey
        guard let path, !key.isEmpty, key == lastKey else { return }
        let previous = artworkLocalFile
        let now = ArtworkLocalFile(key: key, path: path)
        if previous != now { artworkLocalFile = now }
        guard Self.localFileSwitchRefetchesArtwork(previous: previous, key: key, path: path) else { return }
        logger.notice("artwork: local file changed for \(key, privacy: .public) to \(URL(fileURLWithPath: path).lastPathComponent, privacy: .public), refetching its cover")
        fetchArtworkForCurrentTrack(expectedKey: key, album: snapshot.album, bundleID: snapshot.bundleIdentifier, fileSwitch: true)
    }

    /// `fileSwitch`:同一首换了本地文件那一轮(`followLocalFileArtwork`)。现在挂着的就是这首的封面,只在取到不一样的图时换。
    private func fetchArtworkForCurrentTrack(expectedKey: String, album: String?, bundleID: String?, fileSwitch: Bool = false) {
        artworkFetchGeneration += 1
        let generation = artworkFetchGeneration
        let previousData = artworkData
        let previousAlbum = artworkFetchAlbum
        artworkFetchAlbum = album
        Task {
            // 取图不顺手预算均值色:重试打满 key 不匹配、confirm 拿到相同字节这些注定丢弃的路径上,预算的取色纯属白烧;确定采纳
            // 那一刻再算(仍在后台,见 hexFor)。
            // miss:没取到图时为什么,进日志(见 artworkMissDescription)。
            @MainActor func attempt() async -> (data: Data?, payloadKey: String?, miss: String?) {
                // 模拟播放带了封面(debug/simulate?artwork=):直接交这一份,不读播放器。
                if let simulated = PlaybackSimulation.current, simulated.artwork != nil {
                    return (simulated.artwork, expectedKey, nil)
                }
                // Kaset 的系统会话里从不带图,封面是它自己报的那张(`MediaControlClient.kasetArtwork`)。每次取都按此刻认下的播放器挑:
                // 换歌那一拍记在了别的来源名下,后面的重试照样取得到 Kaset 那张(02 章决策 91)。
                let fromKaset = self.lastResolvedBundleID == PlaybackPlayer.kaset.bundleIdentifier
                // 洛雪:先用它自己给这一首的封面,见 lxMusicOwnArtwork。
                let lxTrack = self.lastResolvedBundleID == PlaybackPlayer.lxMusic.bundleIdentifier
                    ? (title: self.lastSnapshot?.title, artist: self.lastSnapshot?.artist,
                       listed: EnrichCacheReader.playerCoverURLs(artist: self.lastSnapshot?.artist ?? "", title: self.lastSnapshot?.title ?? "",
                                                                 album: album ?? "")[PlaybackPlayer.lxMusic.bundleIdentifier])
                    : nil
                // Audirvana 不往系统报,封面是它脚本给的那张(`MediaControlClient.audirvanaArtwork`)。
                let fromAudirvana = self.lastResolvedBundleID == PlaybackPlayer.audirvana.bundleIdentifier
                // Serato DJ 同样不往系统报,封面取台上那首文件自带的(`MediaControlClient.seratoArtwork`)。
                let fromSerato = self.lastResolvedBundleID == PlaybackPlayer.seratoDJ.bundleIdentifier
                // Pear Desktop:系统那份拿不到这首的图时用它本机接口报的那张(`PearDesktopAPI.artwork`)。
                let fromPear = self.lastResolvedBundleID == PlaybackPlayer.pearDesktop.bundleIdentifier
                return await Self.runOffPool(Self.artworkQueue) { () -> (Data?, String?, String?) in
                    if fromKaset {
                        guard let result = MediaControlClient.kasetArtwork(forTrackKey: expectedKey) else {
                            return (nil, nil, "Kaset's own cover for this track is not read yet")
                        }
                        return (result.data, result.trackKey, nil)
                    }
                    if fromAudirvana {
                        guard let result = MediaControlClient.audirvanaArtwork(forTrackKey: expectedKey) else {
                            return (nil, nil, "Audirvana has no cover for this track")
                        }
                        return (result.data, result.trackKey, nil)
                    }
                    if fromSerato {
                        guard let result = MediaControlClient.seratoArtwork(forTrackKey: expectedKey) else {
                            return (nil, nil, "the Serato DJ track's file has no cover")
                        }
                        return (result.data, result.trackKey, nil)
                    }
                    if let lxTrack, let own = Self.lxMusicOwnArtwork(title: lxTrack.title, artist: lxTrack.artist, listed: lxTrack.listed) {
                        if Self.lxOwnArtworkLoggedKey.withLock({ last in defer { last = expectedKey }; return last != expectedKey }) {
                            logger.notice("artwork: using LX Music's own cover for \(expectedKey, privacy: .public) (from \(own.from, privacy: .public))")
                        }
                        return (own.data, expectedKey, nil)
                    }
                    let fetched = MediaControlClient.fetchArtworkExplained()
                    if fromPear, !(fetched.artwork.map { Self.artworkKeyMatches($0.trackKey, expectedKey) } ?? false),
                       let own = PearDesktopAPI.shared.artwork(forTrackKey: expectedKey) {
                        return (own.data, own.trackKey, nil)
                    }
                    guard let result = fetched.artwork else { return (nil, nil, fetched.miss) }
                    return (result.data, result.trackKey, nil)
                }
            }
            // 这一轮还作数:没换歌,也没有另起一轮(A→B→A 切回来、同一首重新开播)。旧的那一轮带着过期的状态,别跟新一轮并行跑。
            @MainActor func current() -> Bool {
                generation == self.artworkFetchGeneration && expectedKey == self.lastKey
            }
            func hexFor(_ data: Data?) async -> String? {
                guard let data else { return nil }
                return await Task.detached { Self.computeAverageHex(from: data) }.value
            }
            // "这一把算不算定案":拿到了图,且载荷标识对得上这首歌。没拿到图 = 系统侧封面
            // 还没更新完(见 artworkRetryDelays 的注释);拿到了但标识对不上 = 系统侧整个
            // Now Playing 条目还是上一首的,这份图是**上一首的封面**,同样按"还没更新完"
            // 重试,绝不能直接挂上(举例:网易云云盘歌若直接挂上,会沿用上一首封面)。
            // 换文件那一轮读到的还是挂着的那张时也按重试表再读几次:播放器可能还没把新文件的图报上来。
            func isFinal(_ data: Data?, _ payloadKey: String?) -> Bool {
                guard data != nil, let payloadKey else { return false }
                return Self.artworkKeyMatches(payloadKey, expectedKey) && !isPrevious(data) && !(fileSwitch && data == previousData)
            }
            // 换文件那一轮还是同一首,挂着的那张就是这首的,不按「上一首的图」认。
            func isPrevious(_ data: Data?) -> Bool {
                !fileSwitch && Self.lxMusicArtworkIsPrevious(bundleID: bundleID, data: data, previousData: previousData,
                                                             previousAlbum: previousAlbum, album: album)
            }
            var (data, payloadKey, miss) = await attempt()
            // 没定案就重试几次。每次重试前都重新核对 expectedKey——期间用户可能又切了
            // 下一首,那就直接放弃这一轮,交给新那一轮自己去取。
            var round = 0
            while !isFinal(data, payloadKey), round < Self.artworkRetryDelays.count {
                guard current() else { return }
                // 把兜底清理往后推一轮,盖住这次等待和下一次取图,理由见 artworkRetryDelays 上面那段注释。
                self.scheduleArtworkStaleTimeout(
                    forKey: expectedKey, after: Self.artworkRetryDelays[round] + Self.artworkInFlightBackstop)
                try? await Task.sleep(for: .seconds(Self.artworkRetryDelays[round]))
                guard current() else { return }
                (data, payloadKey, miss) = await attempt()
                round += 1
            }
            guard current() else { return }
            // 首轮没等到这首歌能用的图,又不能断定它没有封面,就**留着当前挂着的旧封面**,交给下面的
            // 二次确认换上(到 artworkHoldLimit 那一档还等不到才清)。两种情况:
            //  - 重试打满载荷仍是别的歌的:系统侧还没切到这首(Spotify 实测常要 3~30 秒)。这张图绝不能
            //    挂上,但它也不是"这首没有封面"的证据,清空会让歌词窗口整窗回落成无封面的样子再闪回来;
            //  - 登记在案的播放器内置占位图(KnownPlaceholderArtwork):挂一张跟这首歌无关的唱片,比
            //    "旧封面多留几秒"糟。
            // 留一条日志:万一两条路径的元数据出现系统性偏差(同一首歌两个 key 恒不相等),前一条会对
            // 每首歌都触发,靠日志能一眼定位;后一条用来确认占位图登记表还在生效。
            var holdingPrevious = false
            if let payloadKey, data != nil, !Self.artworkKeyMatches(payloadKey, expectedKey) {
                logger.notice("artwork payload key mismatch after retries: payload=\(payloadKey, privacy: .public) expected=\(expectedKey, privacy: .public), keeping previous cover")
                holdingPrevious = true
            } else if isPrevious(data) {
                logger.notice("artwork: LX Music still reports the previous track's cover for \(expectedKey, privacy: .public), waiting for the new one")
                holdingPrevious = true
            } else if let data, KnownPlaceholderArtwork.isPlaceholder(data) {
                logger.notice("artwork placeholder recognized: bytes=\(data.count), keeping previous cover")
                holdingPrevious = true
                self.artworkIsPlaceholder = true
            } else if fileSwitch, Self.fileSwitchArtworkOutcome(fetched: data, shown: self.artworkData) == .hold {
                holdingPrevious = true
            }
            if holdingPrevious {
                // 清旧封面由确认循环在 artworkHoldLimit 那一档做;兜底任务只防子进程卡死(确认循环跑不下去),
                // 期限排在那一档之后。
                self.scheduleArtworkStaleTimeout(
                    forKey: expectedKey, after: Self.artworkHoldLimit + Self.artworkStaleTimeout)
            } else {
                // 结果定案了(data 为 nil = 重试完还是没有,判定这首歌确实没有封面),
                // 兜底任务**先**撤掉再去取色 —— 取色那次 await 有几十毫秒,3s 兜底在最后
                // 一次尝试逼近期限时可能正落在这个窗口里开火,把旧封面清掉又立刻被新封面
                // 覆盖,白闪一跳。
                self.artworkStaleTimeoutTask?.cancel()
                self.artworkStaleTimeoutTask = nil
                if fileSwitch, Self.fileSwitchArtworkOutcome(fetched: data, shown: self.artworkData) == .unchanged {
                    logger.notice("artwork: the new local file of \(expectedKey, privacy: .public) carries the cover already shown")
                } else {
                    // 定案才取色(后台),丢弃路径一次都不算。
                    let averageHex = await hexFor(data)
                    guard current() else { return }
                    if data != nil, self.artworkIsPlaceholder { self.artworkIsPlaceholder = false }
                    self.artworkData = data
                    self.artworkAverageHex = averageHex
                    self.noteRadioStationArtwork(data, forKey: expectedKey)
                    if fileSwitch {
                        logger.notice("artwork: switched to the cover of the new local file of \(expectedKey, privacy: .public): bytes=\(data?.count ?? 0)")
                    }
                    logger.debug("artwork fetched: bytes=\(data?.count ?? 0) retries=\(round) average=\(averageHex ?? "nil")")
                }
            }

            // 二次确认,理由见 artworkConfirmDelays 的注释。换上一次就收工——占位图换成
            // 真封面是一次性事件。
            //
            // 某一档读空、或读到别的歌,要 continue 不能 return:一次瞬时的读取失败不该
            // 把已经挂好的封面抹掉,更不该让后面几档不再检查(播放器换真图的那一刻正好撞上
            // 一次空载荷,整首歌就再也没有第二次机会了)。
            var waited: TimeInterval = 0
            var lastMiss = Self.artworkMissDescription(data: data, payloadKey: payloadKey, miss: miss, expectedKey: expectedKey)
            for delay in Self.artworkConfirmDelays {
                try? await Task.sleep(for: .seconds(delay))
                waited += delay
                guard current() else { return }
                let confirm = await attempt()
                guard current() else { return }
                lastMiss = Self.artworkMissDescription(data: confirm.data, payloadKey: confirm.payloadKey, miss: confirm.miss,
                                                       expectedKey: expectedKey)
                // 留着的旧封面恰好就是这首的(同一张专辑的下一首,字节相同):等到了,别再按期限清掉。
                if holdingPrevious, let confirmData = confirm.data, let confirmKey = confirm.payloadKey,
                   Self.artworkKeyMatches(confirmKey, expectedKey), confirmData == self.artworkData, !isPrevious(confirmData) {
                    holdingPrevious = false
                    if self.artworkIsPlaceholder { self.artworkIsPlaceholder = false }
                    self.artworkStaleTimeoutTask?.cancel()
                    self.artworkStaleTimeoutTask = nil
                    // 字节没变也重新发布一次:交给引擎的设备封面按发布那一刻的 play_seq 认这首,不发布就还记在上一首名下;
                    // 留旧封面期间按「播放器没有封面」铺上的高清图也靠这一下重新判。换文件那一轮这首本来就挂着它,不重发。
                    if !fileSwitch { self.artworkData = confirmData }
                    continue
                }
                guard let confirmData = confirm.data, let confirmKey = confirm.payloadKey,
                      Self.artworkKeyMatches(confirmKey, expectedKey),
                      // 这一档又读到占位图:字节确实跟当前挂着的不一样,但它不是真封面,
                      // 换上去等于把上面那道闸白拦一次。
                      !KnownPlaceholderArtwork.isPlaceholder(confirmData),
                      !isPrevious(confirmData),
                      confirmData != self.artworkData else {
                    // 留着旧封面等到了期限还没等到这首的图:当场清掉,理由见 artworkHoldLimit。
                    if holdingPrevious, waited >= Self.artworkHoldLimit {
                        holdingPrevious = false
                        self.artworkStaleTimeoutTask?.cancel()
                        self.artworkStaleTimeoutTask = nil
                        if self.artworkData != nil {
                            logger.notice("artwork: no cover for \(expectedKey, privacy: .public) \(waited, privacy: .public)s after the track change, clearing the previous one")
                            self.artworkData = nil
                            self.artworkAverageHex = nil
                        }
                    }
                    continue
                }
                // 先比完字节确认真的要换,才算这一份的均值色(attempt 顺手预算的话,字节相同
                // 丢弃的常态路径每次白算一遍取色)。
                let confirmHex = await hexFor(confirmData)
                guard current() else { return }
                logger.notice("artwork confirm pass replaced cover after \(waited, privacy: .public)s: bytes=\(confirmData.count) hadCover=\(self.artworkData != nil)")
                // 兜底任务要一起撤:留着旧封面那条路上它还在倒数,不撤的话几秒后会把刚换上的真封面清掉。
                self.artworkStaleTimeoutTask?.cancel()
                self.artworkStaleTimeoutTask = nil
                if self.artworkIsPlaceholder { self.artworkIsPlaceholder = false }
                self.artworkData = confirmData
                self.artworkAverageHex = confirmHex
                self.noteRadioStationArtwork(confirmData, forKey: expectedKey)
                return
            }
            // 播放器交给系统的封面可能晚得多(KKBOX 刚打开时放的第一首晚了 76 秒):这首还没有封面就接着隔一阵取一次,
            // 直到取到或换歌;同一首另起了一轮取图(`artworkFetchGeneration`)就让给那一轮。见 03 章决策 33。
            @MainActor func stillWaiting() -> Bool {
                generation == self.artworkFetchGeneration && expectedKey == self.lastKey && self.artworkData == nil
            }
            guard stillWaiting(),
                  CoverArtReplacementGate.waitsForLateSystemArtwork(bundleID: self.lastResolvedBundleID) else { return }
            logger.notice("artwork: still no matching system cover \(waited, privacy: .public)s after the track change for \(expectedKey, privacy: .public); last attempt: \(lastMiss ?? "-", privacy: .public)")
            while true {
                let delay = Self.artworkLateRetryDelay(afterWaiting: waited)
                try? await Task.sleep(for: .seconds(delay))
                waited += delay
                guard stillWaiting() else { return }
                // 暂停着不取,恢复播放后接着取。
                guard self.isPlayingNow else { continue }
                let late = await attempt()
                guard stillWaiting() else { return }
                guard let lateData = late.data,
                      Self.artworkMissDescription(data: late.data, payloadKey: late.payloadKey, miss: late.miss,
                                                  expectedKey: expectedKey) == nil,
                      !isPrevious(lateData)
                else { continue }
                let lateHex = await hexFor(lateData)
                guard stillWaiting() else { return }
                logger.notice("artwork: system cover arrived \(waited, privacy: .public)s after the track change for \(expectedKey, privacy: .public): bytes=\(lateData.count)")
                if self.artworkIsPlaceholder { self.artworkIsPlaceholder = false }
                self.artworkData = lateData
                self.artworkAverageHex = lateHex
                self.noteRadioStationArtwork(lateData, forKey: expectedKey)
                return
            }
        }
    }

    // 从封面原始图片数据算出一个单一的平均色,供"跟随封面"外观模式当动态高亮色用——
    // 算法跟同类开源实现一致:把
    // 整张图平均成一个像素,而不是 K-means/直方图那类更贵的聚类算法,对"给悬浮歌词提供
    // 一个跟封面基调呼应的强调色"这个用途完全够用。
    //
    // 这里只求均值,不做任何亮度调整:"保证够亮"那条地板是给灵动岛(永远深底)定的,桌面悬浮歌词不该吃到,见 artworkAverageHex 和
    // accentAgainstStroke 的注释。提亮/压暗按消费面各自处理。
    //
    // nonisolated:纯函数,不读写这个类的任何 @MainActor 隔离状态,允许从
    // fetchArtworkForCurrentTrack() 里的后台 Task.detached 闭包(非 MainActor)直接调用,
    // 不需要为了调用它专门跳回主线程再跳出去。
    nonisolated private static func computeAverageHex(from data: Data) -> String? {
        // 直接按缩略图解码:只要均值,大封面不必整张解开。
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 512] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return computeAverageHex(cgImage: image)
    }

    /// CGImage 入口——给已经解码好的图用(PlaybackCoordinator 的高清封面是下载回来的
    /// NSImage,拿不到原始字节,没必要为了走 Data 入口再编码一遍)。
    public nonisolated static func computeAverageHex(cgImage: CGImage) -> String? {
        CoverPixelAverage.premultipliedRGBA(of: cgImage, in: [CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)])?
            .first.flatMap(averageHex(premultipliedRGBA:))
    }

    /// 把 `CoverPixelAverage` 给的那一个像素(预乘 alpha 的 RGBA8)写成不透明的 `#RRGGBBFF`。带透明区的封面(网页、同目录 PNG)
    /// 透明的部分在预乘值里按黑算,除回 alpha 才是看得见那部分的颜色;整张都透明返回 nil。
    public nonisolated static func averageHex(premultipliedRGBA px: [UInt8]) -> String? {
        guard px.count >= 4, px[3] > 0 else { return nil }
        let alpha = Int(px[3])
        func channel(_ v: UInt8) -> Int { min(255, (Int(v) * 255 + alpha / 2) / alpha) }
        return String(format: "#%02X%02X%02XFF", channel(px[0]), channel(px[1]), channel(px[2]))
    }

    // 取色纯函数在 `CoverAccentMath`(底层),这里按原名转发给既有调用方。
    nonisolated public static func brightenedAccent(
        r: Double, g: Double, b: Double, floor: Double = 0.62
    ) -> (r: Double, g: Double, b: Double) {
        CoverAccentMath.brightenedAccent(r: r, g: g, b: b, floor: floor)
    }

    nonisolated public static func accentForDarkBackdrop(
        r: Double, g: Double, b: Double, lumaFloor: Double = 0.62
    ) -> (r: Double, g: Double, b: Double) {
        CoverAccentMath.accentForDarkBackdrop(r: r, g: g, b: b, lumaFloor: lumaFloor)
    }

    nonisolated public static let notchCoverArtOverlayOpacity: Double = CoverAccentMath.notchCoverArtOverlayOpacity

    nonisolated public static let notchCoverArtBackdropLumaCap: Double = CoverAccentMath.notchCoverArtBackdropLumaCap

    nonisolated public static func notchCoverArtOverlayOpacity(brightLuma: Double) -> Double {
        CoverAccentMath.notchCoverArtOverlayOpacity(brightLuma: brightLuma)
    }

    nonisolated public static func accentForCoverArtBackground(
        r: Double, g: Double, b: Double,
        rawR: Double, rawG: Double, rawB: Double,
        overlayOpacity: Double = notchCoverArtOverlayOpacity,
        minContrast: Double = 4.5
    ) -> (r: Double, g: Double, b: Double) {
        CoverAccentMath.accentForCoverArtBackground(r: r, g: g, b: b, rawR: rawR, rawG: rawG, rawB: rawB, overlayOpacity: overlayOpacity, minContrast: minContrast)
    }

    nonisolated public static func accentAgainstStroke(
        r: Double, g: Double, b: Double,
        strokeR: Double, strokeG: Double, strokeB: Double,
        minContrast: Double = 3.0
    ) -> (r: Double, g: Double, b: Double) {
        CoverAccentMath.accentAgainstStroke(r: r, g: g, b: b, strokeR: strokeR, strokeG: strokeG, strokeB: strokeB, minContrast: minContrast)
    }

    nonisolated public static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        CoverAccentMath.relativeLuminance(r: r, g: g, b: b)
    }

    nonisolated public static func contrastRatio(_ l1: Double, _ l2: Double) -> Double {
        CoverAccentMath.contrastRatio(l1, l2)
    }
}
