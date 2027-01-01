import AppKit
import Foundation
import Combine
import LyrimuseCore
import SwiftUI
import os

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "coordinator")

/// 「歌词窗口」AM 式动画背景的一套预烘焙图层(烘焙见 PlaybackCoordinator
/// .bakeWindowBackgroundLayers,做法见 `AMBackdrop`,消费见 LyricsWindowView.WindowAnimatedBackground)。
/// class 而非 struct:视图用实例身份(===)当换歌交叉淡入/动画重启的触发键,
/// Equatable 按身份实现正是为了配 `.animation(value:)`。
final class WindowBackgroundLayers: Equatable {
    /// 底层(第一份封面副本,外延铺满)和上层(第二、三份共用,带软边透明)。
    let baked: AMBackdrop.Baked
    /// 动画起点(秒,`AMBackdrop.startTime`):同一首歌每次从同一处转起。
    let startTime: Double
    /// 背景均色的色相/饱和度:左栏次级元素(副行/时间/进度已播段)要做 AM 式 vibrancy 染色 ——
    /// AM 的次级文字不是半透明白(那样三通道等效 α 应相等,对着 AM 截图逐通道反解是 r0.74/g0.58/b0.49),
    /// 而是背景色相的亮化低饱和版。这里存底层可见区均色转 HSB 的 h/s,亮度各元素自定。
    let tintHue: Double
    let tintSaturation: Double
    /// 背景均色的**亮度**(屏幕上见到的亮度,背景上不再压遮罩)。固定亮度档的 vibrancy
    /// 染色在亮封面(金色 bgV≈0.7)上会撞上背景亮度直接隐形,文字类调用靠它做最小对比度自适应
    /// (见 amVibrantColor)。0 = 未知(取色失败),不做自适应、用固定亮度档(见 AMVibrancy.brightness)。
    let tintBrightness: Double

    init(baked: AMBackdrop.Baked, startTime: Double,
         tintHue: Double = 0, tintSaturation: Double = 0, tintBrightness: Double = 0) {
        self.baked = baked
        self.startTime = startTime
        self.tintHue = tintHue
        self.tintSaturation = tintSaturation
        self.tintBrightness = tintBrightness
    }

    static func == (l: WindowBackgroundLayers, r: WindowBackgroundLayers) -> Bool { l === r }
}

// 只有本地 media-control 一个数据源,这个类是 LocalPlaybackSource 的一层薄转发;留着这一层、
// 不让 UI 直接碰 LocalPlaybackSource.shared,以后要接别的数据源时 UI 层不用跟着改。
@MainActor
final class PlaybackCoordinator: ObservableObject {
    static let shared = PlaybackCoordinator()

    @Published private(set) var title: String = ""
    /// 界面上显示的歌名(`TrackNameDisplay.cleaned`)。拿它画界面,别拿它当 key(查缓存 / 拼链接 / 打卡仍用 `title`)。
    @Published private(set) var displayTitle: String = ""
    @Published private(set) var artist: String = ""
    /// 界面上显示的歌手名。判据见 `PlayerArtistFix.displayArtist` —— 署名不可信的播放器在
    /// 纠正落地之前是空串;画之前过一遍 `TrackNameDisplay.cleaned`。拿它画界面,别拿它当 key(查缓存 / 拼链接 / 打卡仍用 `artist`)。
    @Published private(set) var displayArtist: String = ""
    @Published private(set) var album: String = ""
    /// 播放器没报专辑时 YouTube Music 上登记的那张(见 `LocalPlaybackSource.youtubeMusicAlbum`)。只给界面用。
    @Published private(set) var youtubeMusicAlbum: String = ""
    /// 界面上专辑位显示的字,判据见 `LocalPlaybackSource.displayAlbum`(播放器报的 → YouTube Music 上登记的 →「MV」)。
    /// 同样过一遍 `TrackNameDisplay.cleaned`。只画在界面上 —— 缓存 key、简介、链接一律仍用 `album`。
    @Published private(set) var displayAlbum: String = ""
    /// 播放器没报歌手时引擎认出来的歌手 / 专辑,给上面两个显示位兜底(`InferredTrackIdentity`,见 03 章决策 32)。
    @Published private var inferredIdentity: InferredTrackIdentity?
    @Published private(set) var isPlayingNow: Bool = false
    /// 播放器说在放、声音还没走起来,见 `LocalPlaybackSource.isWaitingToPlay`。
    @Published private(set) var isWaitingToPlay: Bool = false
    /// 播放控制此刻被拦下时悬停要说的那句,没拦下是 nil(见 `LocalPlaybackSource.playbackControlsWithheldBundleID`)。
    /// 各展示面据此把上一首 / 播放暂停 / 下一首画灰(`withheldControlOpacity`)。
    @Published private(set) var playbackControlsWithheldReason: String?
    /// 播放器自己标成不可用的上一首 / 下一首 / 跳转(见 `LocalPlaybackSource.blockedCommands`)。对应的键画灰,进度条、点歌词跳转
    /// 经 `acceptsSeek` 一起关掉。
    @Published private(set) var blockedCommands: Set<PlayerCommand> = []
    /// 播放控制被拦下时那几颗键的不透明度。
    static let withheldControlOpacity: Double = 0.35
    // isPlayingNow 的"缓收版":开始播放立刻为 true,停止播放要**静默满宽限期**才变 false。
    //
    // 给"要不要把悬浮窗/灵动岛收起来"这类决策用,不给歌词显示用 —— 歌词该在暂停的一瞬间
    // 就停住,而窗口不该。切歌间隙、seek、缓冲都会让 isPlayingNow 短暂掉 false,跟着它走
    // 就会看到灵动岛缩回刘海再弹出来、悬浮窗闪一下,而用户从头到尾都在听同一首歌。
    //
    // 只延后"停",不延后"起":恢复播放必须立刻有反应,那是用户刚刚按下的操作。
    //
    // 暂停 / 恢复要等播放器的通知或下一次 2 秒轮询才感知得到(见 LocalPlaybackSource.handlePlayerInfoChanged),
    // "宽限期内恢复 → 取消收起"这条路很少走到;真正起作用的是另一半:切歌间隙、seek 这类
    // isPlayingNow 只掉 false 一瞬间的抖动。
    @Published private(set) var isPlayingSmoothed: Bool = false
    // 停播宽限 0.25 秒:取更长的值(如 2 秒)盖得住换歌间隙和常见的 seek/缓冲,但加上收起动画本身的时长,
    // 用户按下暂停之后要盯着一个没在动的灵动岛等好几秒,明显像卡住了。0.25 秒仍能吸收亚 1/4 秒的瞬时
    // false(播放器切歌那一下的空档),人对这个量级的延迟基本无感,观感就是"一暂停就收"。
    //
    // 别直接归零:归零意味着 isPlayingNow 任何一次瞬时 false 都会立刻触发收起/隐藏,换歌、seek、
    // 缓冲时就会看到灵动岛缩回去再弹出来。若换歌/seek 时看到灵动岛缩一下又弹开,就是播放器的空档
    // 超过了这个窗口,调回 0.5(只此一个常量)。
    private static let stopGracePeriod: TimeInterval = 0.25
    private var stopGraceWork: DispatchWorkItem?
    /// userTogglePlayPause 乐观翻转后的对账定时(见那边注释)。
    private var optimisticReconcileWork: DispatchWorkItem?
    @Published private(set) var currentLine: SyncedLyricLine?
    @Published private(set) var nextLineText: String?
    // 下一句摆哪一边,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var nextLineSide: LyricDuet.Side?
    // 下一行的罗马音/译文,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var nextLineRomanization: String?
    @Published private(set) var nextLineTranslation: String?
    @Published private(set) var nextLineWordGroups: [SyncedLyricWordGroup]?
    @Published private(set) var hasLyricsContent: Bool = false
    // 联网查过了、明确是纯音乐,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var isCurrentTrackInstrumental: Bool = false
    @Published private(set) var currentTrackHasNoLyrics: Bool = false
    // 词只来自字幕 / 文字稿,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var currentTrackUsesTranscript: Bool = false
    @Published private(set) var isAligningTranscript = false
    @Published private(set) var episodeInsertedAds: SpotifyEpisodes.InsertedAds?
    /// 上面两项合成的「这首没有歌词」(`NoLyricsAutoHide.lacksLyrics`),「纯音乐/无歌词时隐藏」(灵动岛是收起歌词行)读它。
    @Published private(set) var currentTrackLacksLyrics: Bool = false
    // 没有时间戳的纯文本歌词兜底,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var currentTrackPlainLyrics: String = ""
    // 完整歌词窗口末尾「创作者：…」的名单,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var currentTrackSongwriters: [String] = []
    @Published private(set) var currentLyricsCredit: LyricsCredit?
    /// 引擎报"网络不通,这一轮查不了"(见 EngineStatus)。
    @Published private(set) var engineNetworkDown: Bool = false
    /// 歌词引擎的常驻进程一直不在,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var engineNotRunning: Bool = false
    // Spotify 广告插播,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var isCurrentTrackAdBreak: Bool = false
    /// 电台口白:当前这首歌已经放完、台里在说话。语义与 `isCurrentTrackAdBreak`
    /// 平行 —— 都是"这一刻在放的不是歌",三个展示面据此把歌词那一格换成「口白」。
    @Published private(set) var isRadioTalkBreak: Bool = false
    /// 这一刻有没有歌词时间轴可调:广告、口白、纯音乐、暂无歌词(含仅有纯文本)没有,别的时候有
    /// (`LyricsLineDisplay.offersTimelineControls`)。灵动岛时间行中间那组、两处菜单的「歌词偏移」订它。
    var offersLyricsTimeline: AnyPublisher<Bool, Never> {
        Publishers.CombineLatest4($isCurrentTrackAdBreak, $isRadioTalkBreak, $isCurrentTrackInstrumental, $currentTrackHasNoLyrics)
            .map { LyricsLineDisplay.offersTimelineControls(isAdBreak: $0, isRadioTalk: $1, isInstrumental: $2, hasNoLyrics: $3) }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }
    /// 口白期间顶上去的台名与台标。抓不到台卡时是 nil,界面退回原样(还显示上一首),
    /// 判据与实测见 `RadioStationCard`。
    @Published private(set) var radioStationName: String?
    @Published private(set) var radioStationImage: NSImage?
    /// 这条广告是插播里的第几条 / 一共几条。只有 YT Music 网页广告给得出,
    /// 拿不到是 nil、界面上那一段不画。语义与生命周期见 `LocalPlaybackSource.currentAdSlot`。
    @Published private(set) var currentAdSlot: YouTubeMusicAdProbe.AdSlot? = nil
    /// 「广告中」那一行的倒计时从哪来,见 `LocalPlaybackSource.adCountdown`。
    @Published private(set) var adCountdown: AdCountdown = .track
    @Published private(set) var anchor: ProgressAnchor?
    // "歌词窗口"(完整可滚动歌词列表)用,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var currentLineIndex: Int?
    // 歌词窗口滚动锚(AM 式"滚动先于染色"),见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var scrollLineIndex: Int?
    // 歌词窗口里跟当前行重叠着还在唱的前几行,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var overlappingLineIndices: [Int] = []
    // 单行展示面(悬浮歌词 / 灵动岛 / 菜单栏 / 触控栏)各自按宽度断句后此刻该显示的内容,见 LocalPlaybackSource
    // 同名属性的注释。
    @Published private(set) var overlayLyrics = LyricsSyncEngine.SurfaceLyrics.empty
    @Published private(set) var notchLyrics = LyricsSyncEngine.SurfaceLyrics.empty
    @Published private(set) var menuBarLyrics = LyricsSyncEngine.SurfaceLyrics.empty
    @Published private(set) var touchBarLyrics = LyricsSyncEngine.SurfaceLyrics.empty
    @Published private(set) var menuBarSongRowWidth: CGFloat?
    /// 登记一处用 `menuBarSongRowWidth` 的地方(`LocalPlaybackSource.trackSongWidth`)。哪些设置下用得上见 `MenuBarSlotPolicy.needsSongWidth`。
    func trackMenuBarSlotWidth(while shown: some Publisher<Bool, Never>) -> AnyCancellable {
        let s = AppSettings.shared
        return LocalPlaybackSource.shared.trackSongWidth(
            .menuBarSlot,
            while: Publishers.CombineLatest3(shown, s.$menuBarLyricsWidthMode, s.$menuBarLyricsContent)
                .combineLatest(s.$menuBarSecondaryLine, s.$menuBarTranslationInline)
                .map { base, secondary, inline in
                    let (shown, widthMode, content) = base
                    return MenuBarSlotPolicy.needsSongWidth(
                        shown: shown, adaptiveWidth: widthMode == .adaptive, showsSongTitle: content.showsSongTitle,
                        textMode: MenuBarLyricText.mode(translationOnly: content == .translation, secondary: secondary,
                                                        inline: inline))
                })
    }
    @Published private(set) var overlayWidestMainRow: CGFloat?
    // 单行展示面(灵动岛/菜单栏)专用的三个值,见 LocalPlaybackSource 同名属性与 CompactLyricLead。
    @Published private(set) var compactLine: SyncedLyricLine?
    @Published private(set) var compactShowsPlaceholder: Bool = false
    @Published private(set) var compactDwellMs: Int?
    /// compactLine 出现之后、开唱之前那段还没染色的提前量(毫秒)。见 CompactLyricLead.leadInMs。
    @Published private(set) var compactLeadInMs: Int?
    @Published private(set) var allLines: [LyricsWindowLine] = []
    // 歌词间奏点(歌词窗口的「•••」),见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var lyricsGapMarkers: [LyricsGapMarker] = []
    @Published private(set) var currentGapIndex: Int?
    /// `currentGapIndex` 的不设门槛版本,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var rawGapWindow: LyricsGapWindow?
    // 当前行逐字填色是否已定格(悬浮歌词的 TimelineView 停表条件),见 LocalPlaybackSource
    // 同名属性的注释。
    @Published private(set) var currentLineFillSettled: Bool = true
    // "歌词窗口"背景用的模糊封面图,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var artworkData: Data?
    // 上面那份原始字节解码出来的位图,只在封面数据真的变了的时候解一次。灵动岛、歌词窗口、触控栏
    // 都读封面,各自现调 `NSImage(data:)` 的话,每次 body 重算都要把同一张几百 KB 的 JPEG 重解一遍——
    // 而 body 重算在换歌词行、换歌、重锚进度时都会发生,远比"每首歌一次"频繁。解码收敛到这一层做一次、
    // 各处共用。
    //
    // 放在这一层而不是 LocalPlaybackSource:跟 artworkAccentColor 同一个分层理由——
    // LyrimuseCore 那一层不引入 AppKit/SwiftUI,类型转换只能在这一层做。
    @Published private(set) var artworkImage: NSImage?
    /// 上面那张的高清替代,只在系统给的那份实在太小、或者压根不是封面的形状时才有值(否则 nil,消费方退回
    /// artworkImage)。给歌词窗口那张最大 460pt(Retina 下 920px)的封面卡用。
    ///
    /// 系统 Now Playing 的封面分辨率由播放器决定:网易云 macOS 客户端只给 100×100(`get` 和 `get --now`、自带和
    /// homebrew 两份 media-control 都是这个尺寸,media-control 也没有"要大图"的参数),放到 920px 显示等于放大 9 倍;
    /// QQ 音乐客户端给 300×300,恰好卡在阈值边界上(见 lowResArtworkThreshold)。
    ///
    /// 替代图来自引擎已经存在缓存里的 `cover_url`(网易云/Apple/QQ 解析歌词时顺手记下的);取用前还会过一遍
    /// `EnrichCacheReader.nativeSizedCoverURL` 把图源自己的尺寸档顶到最大(网易云摘 param、QQ 提到 800、Apple 提到 1200),
    /// 否则 QQ 源那张存的也只有 300、白替一趟。
    ///
    /// 只在系统那份 ≤ lowResArtworkThreshold、或者不是方形时才替(判定收在 `CoverArtReplacementGate`,交给引擎的
    /// 设备封面也按它判)。系统那份才是"正在播的这一项"的权威图;缓存里那张是按歌手/歌名/专辑匹配出来的,同名不同版本时
    /// 可能是另一张封面。播放器本来就给大图时(Apple Music)完全不碰这条路。
    ///
    /// 形状也要判:YouTube Music 的 MV 条目经 Safari MediaSession 上报的 artwork 是 320×180 的视频缩略图,宽 320 刚越过
    /// 300 的门槛,不判形状就会被当成正经封面原样显示,再被展示面的 scaledToFill 裁成方块。
    @Published private(set) var highResArtworkImage: NSImage?
    /// 上面那张高清替代的**预缩小图**(≤256px),给菜单栏面板 44pt 那格小封面
    /// 用。`highResArtworkImage` 是 `NSImage(data:)` 懒解码的**原图档**(给歌词窗口 920pt@2x
    /// 的封面卡),面板每次打开都是全新建树、首帧直接画它 = 在主线程把一张 1400~3000px 的
    /// 图整张解码再缩到 88px,离线量过一次要 ~30ms(300px 的只要 5ms);面板收起即整树释放,
    /// 所以这笔账每次打开都可能重付。这里在图到货那一刻、跟均值色同一个后台任务里缩好,
    /// 面板拿到就是画起来只要 1~2ms 的小图。跟 `blurredArtworkImage` 同一个"到货时离线烘
    /// 一次、视图只铺静态图"的纪律。nil 的含义跟 highResArtworkImage 一致,同进退。
    @Published private(set) var highResArtworkThumbnail: NSImage?
    /// 灵动岛 coverArt 背景用的**预烘焙模糊图**:封面到货时离线烘焙一次(见 rebakeBlurredArtwork),
    /// 视图直接铺静态图。别改回视图层挂 `.blur(radius:)`:那是合成期实时滤镜,灵动岛窗口播放期间因
    /// 逐字填色/音浪/跑马灯几乎永动,GPU 每次重合成都会对同一张封面重算同一个模糊结果。
    /// 源取 highResArtworkImage ?? artworkImage;nil = 还没烘出来/没有封面,视图铺纯黑。
    @Published private(set) var blurredArtworkImage: NSImage?
    /// 上面那张模糊图的亮区色(`NotchBackdropTone`),跟它一起烘、一起换;nil = 没有模糊图。灵动岛背景按它压暗,
    /// `notchAccentColor` 按它做对比度检查。
    @Published private(set) var notchBackdropTone: NotchBackdropTone?
    /// 「歌词窗口」AM 式动画背景的一套预烘焙图层(依据 Priva28 gist + AMLL 反推的 AM 架构,见 07 章
    /// 「背景取色逼近 Apple Music」):暗底 + 3 份封面**不同区域**取色的羽化光斑,视图层 lighten
    /// (变亮)混合 + 慢速 GPU 旋转——lighten 让封面亮色区变成浮在暗底上的光斑(普通
    /// 叠加会把亮暗平均掉,怎么调都"平"),动画让背景像 AM 一样缓慢流动。烘焙离线一次,
    /// 视图层只做变换动画,无合成期滤镜。
    @Published private(set) var windowBackgroundLayers: WindowBackgroundLayers?
    /// 上面那张高清替代的均值色(十六进制,格式同 LocalPlaybackSource.artworkAverageHex)。
    /// 有高清图时两个"跟随封面"强调色必须按它算:系统那份可能是网易云的灰底音符占位图,
    /// 界面上实际显示的是高清替代,强调色还按占位图算就是一团跟画面无关的灰。nil = 没有
    /// 高清替代,强调色回落到系统那份的均值(见下面两条管线的 highResHex ?? systemHex)。
    @Published private(set) var highResAverageHex: String?

    /// 当前这首歌的**动态封面**本地文件(Apple Music 的 motion artwork)。
    /// nil = 这张专辑没有 / 还没下好 / 用户关了开关 —— 三种情况在界面上都是"铺静态封面",
    /// 消费面不需要区分。整条链路见 `MotionCoverStore` 与 `MotionCoverManifest` 的头注。
    ///
    /// 它跟 `highResArtworkImage` 是**并行**的两件事,不互相替代:静态高清图管"这一格画什么",
    /// 动态封面只在它之上再叠一层会动的画面,拿不到就退回静态图。所以这里**不**参与均值取色 ——
    /// 强调色仍旧按静态图算,不然同一张专辑会因为"动画播到哪一帧"而颜色抖动。
    @Published private(set) var motionCoverFile: URL?
    /// Spotify Canvas 的本地文件(歌词窗口完整尺寸「封面」背景下当背景)。nil = 这首没有 / 没下好 / 被总闸拦了。
    @Published private(set) var spotifyCanvasFile: URL?
    private var spotifyCanvasTask: Task<Void, Never>?
    private var motionCoverTask: Task<Void, Never>?
    // 从封面均值算出来的动态高亮色,**桌面悬浮歌词专用**(已经从 LocalPlaybackSource
    // 转发的十六进制字符串转成 Color——LyrimuseCore 那一层不引入 SwiftUI,转换只能在
    // 这一层做,见 LocalPlaybackSource.artworkAverageHex 的注释)。供"跟随封面"外观模式
    // 用,见 displayForegroundColor。
    //
    // 这一侧的背景是壁纸/任意窗口,不能假定深浅,所以判据是"跟描边色够对比"而不是
    // "够亮"(见 LocalPlaybackSource.accentAgainstStroke);描边关着时才退回"够亮"。
    // 因此它依赖描边那两项设置——改描边颜色/开关会连带重算这个色,这是有意的。
    @Published private(set) var artworkAccentColor: Color?
    // 同一份封面均值的"深色背景"变体:先过 HSB 亮度地板(brightenedAccent),再补一道
    // 感知亮度下限(见 LocalPlaybackSource.accentForDarkBackdrop 的注释:HSB 地板拦不住
    // 饱和冷色,纯蓝 luma 只有 0.07,贴在灵动岛的深色背景上区分度差)。只给灵动岛消费 ——
    // 它的三种风格底色全是暗的,越亮越好;桌面那一侧正好相反,见上面。
    @Published private(set) var notchAccentColor: Color?
    // 当前曲目已生效的歌词时间轴校正值,见 LocalPlaybackSource 同名属性的注释——直接转发权威值,
    // 别在这一层另外拼 key 重新查:存储用的 key 是 LyricsOffsetStore.trackKey(多一段内容指纹),
    // 自己拼 "\(artist)|\(title)" 查出来的永远是 0。
    @Published private(set) var currentLyricsOffsetMs: Int = 0
    // 上面那个总偏移里只属于当前这首歌的那一半,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var trackLyricsOffsetMs: Int = 0
    // "歌词窗口"进度条的暂停态冻结位置/时长,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var pausedPositionMs: Int?
    @Published private(set) var currentDurationMs: Int?

    /// 单行展示面(灵动岛/菜单栏)的配速用时长:compactLine **总共会显示多久**。
    ///
    /// 算不出来时退回 currentLineDwellSeconds —— 主要是**最后一句**:引擎不知道曲目时长,
    /// 而那边有(用曲目时长兜底,尾奏通常还有几秒够滚完)。
    var compactDwellSeconds: Double? {
        if let ms = compactDwellMs, ms > 50 { return Double(ms) / 1000 }
        // 这条退路 **几乎不可达**:曲长已经喂进引擎(见 tickQuery 的
        // trackEndMs),最后一句的窗口也算得出来了,只剩"连曲长都不知道"这一种。
        //
        // 刻意**不**在它上面叠 compactLeadInSeconds:它按 currentLineIndex 取行,而
        // 提前量窗口里那是**已经唱完的上一句** —— 基数本来就错的,再补一段提前量只是把
        // 错数字算得更精细。真正的修法是上面那条(让引擎算得出来),不是修饰这条。
        return currentLineDwellSeconds
    }

    /// compactLine 出现之后、开唱之前那段还没染色的提前量(秒)。菜单栏跑马灯拿它当
    /// "起步前至少等多久" —— 没染色就不该滚,见 MenuBarMarquee.pacing 约束 4。
    /// 0 = 出现即开唱(行级 LRC 恒为 0,它从不抢跑)。
    var compactLeadInSeconds: Double {
        guard let ms = compactLeadInMs, ms > 0 else { return 0 }
        return Double(ms) / 1000
    }

    /// 当前行会显示多久(毫秒)。窗口口径见 `LyricDisplayWindow`(最后一句用曲长兜底,时间戳异常
    /// 返回 nil,调用方拿它做除数);还没播到第一句、没有歌词时也是 nil。用的是两句歌词时间戳之差,
    /// 歌词时间轴校准(currentLyricsOffsetMs)同时加在两句上,不影响它;最后一句兜底的曲长是播放时间,要加上它换到歌词时间。
    var currentLineDwellMs: Int? {
        LyricDisplayWindow.of(index: currentLineIndex, starts: allLines.lazy.map(\.timeMs),
                              trackDurationMs: currentDurationMs.map { $0 + currentLyricsOffsetMs })?.dwellMs
    }

    /// 同 `currentLineDwellMs`,单位秒。
    var currentLineDwellSeconds: Double? { currentLineDwellMs.map { Double($0) / 1000 } }

    /// 副行这一首实际用哪一档:设置里选的,这首有词却一句译文 / 读音都没有时按「无译文时 / 无读音时」换成下一句或不显示
    /// (Core `LyricSecondaryLine.resolved(in:fallback:)`,看整首 `allLines`)。触控栏、灵动岛、菜单栏各传各的设置。
    func shownSecondaryLine(_ setting: LyricSecondaryLine, fallback: LyricSecondaryFallback) -> LyricSecondaryLine {
        Self.shownSecondaryLine(setting, fallback: fallback, in: allLines)
    }

    nonisolated static func shownSecondaryLine(_ setting: LyricSecondaryLine, fallback: LyricSecondaryFallback,
                                               in lines: [LyricsWindowLine]) -> LyricSecondaryLine {
        setting.resolved(in: lines.lazy.map(\.line), fallback: fallback)
    }

    /// 同上的订阅版:整首歌词(译文后到也算)或两项设置一变就重算,去重。闭包只用参数,@Published 在 willSet 时发布。
    func shownSecondaryLinePublisher<S: Publisher, F: Publisher>(setting: S, fallback: F) -> AnyPublisher<LyricSecondaryLine, Never>
    where S.Output == LyricSecondaryLine, S.Failure == Never, F.Output == LyricSecondaryFallback, F.Failure == Never {
        Publishers.CombineLatest3($allLines, setting, fallback)
            .map { lines, setting, fallback in Self.shownSecondaryLine(setting, fallback: fallback, in: lines) }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    /// 歌词时钟在不在走:在播,而且锚点没被暂停通知冻住(冻住时 isPlayingNow 要等下一次轮询才翻,按墙钟自己跑的
    /// 逐字 / 滚动动画这段时间会先冲再跳回)。同悬浮歌词、灵动岛、歌词窗口各自那份(04 章决策 71、07 章决策 167)。
    var lyricsClockRunning: Bool { isPlayingNow && !(anchor?.isFrozen ?? false) }

    /// 歌词时间轴上的此刻(毫秒):锚点外推 ?? 暂停冻结的位置,再叠歌词时间轴偏移。悬浮歌词和触控栏的
    /// 图层歌词行装动画时都读它。只给歌词用:进度条、播放位置不叠这个偏移,别拿它。
    func lyricsTimelineMs(now: Date = Date()) -> Int {
        (anchor?.extrapolatedPositionMs(now: now) ?? pausedPositionMs ?? 0) + currentLyricsOffsetMs
    }

    /// 提前 `leadMs` 解一次歌词行,给网页歌词副屏用,见 `LocalPlaybackSource.lyricsLookahead`。
    func lyricsLookahead(leadMs: Int) -> LocalPlaybackSource.LyricsLookahead? {
        LocalPlaybackSource.shared.lyricsLookahead(leadMs: leadMs)
    }

    private var cancellables: [AnyCancellable] = []
    private var started = false

    private init() {}

    // 供 EnrichCacheStore 保存/删除/移除逐字后调用——默认只在"换歌"那一刻才重新读
    // 歌词,同一首歌播放中途改了缓存内容不会自动生效,这里直接读磁盘强制刷新,写完盘
    // 立刻调用就行。
    func refreshLyricsForCurrentTrack() {
        LocalPlaybackSource.shared.forceReloadLyricsForCurrentTrack()
    }

    // 拖进度条跳转——转发给 LocalPlaybackSource,由它发指令 + 立刻重锚(见那边注释)。
    // UI 层(歌词窗口/灵动岛的进度条)只认 PlaybackCoordinator。
    func seek(toMs targetMs: Int) {
        LocalPlaybackSource.shared.seek(toMs: targetMs)
    }

    /// 点一句歌词从那里放,见 LocalPlaybackSource 同名方法。别自己拿行时间减偏移再调 `seek(toMs:)`:MV 夹着插段时会差出插段的长度。
    func seek(toLyricsMs ms: Int, totalOffsetMs: Int? = nil) {
        LocalPlaybackSource.shared.seek(toLyricsMs: ms, totalOffsetMs: totalOffsetMs)
    }

    /// 快捷键的快退 / 快进、按句跳,见 LocalPlaybackSource 同名方法。
    func seekStep(forward: Bool) -> LyricLineSeek.Outcome {
        LocalPlaybackSource.shared.seekStep(forward: forward)
    }

    func seekLyricLine(_ command: LyricLineSeek.Command, surface: LineBreakSurface?,
                       revealsNextEarly: Bool) -> LyricLineSeek.Outcome {
        LocalPlaybackSource.shared.seekLyricLine(command, surface: surface, revealsNextEarly: revealsNextEarly)
    }

    /// 这一刻在播的播放器能不能拖进度(见 `LocalPlaybackSource.acceptsSeek`)。各处进度条、点歌词跳转都看它。
    var acceptsSeek: Bool { LocalPlaybackSource.shared.acceptsSeek }

    // 「导出诊断信息」用:这一刻实际被认下来的播放器,翻成人读得懂的名字。认不出来的
    // bundle id 原样附上(比只说"未知"有用得多——排查时那串 id 就是线索)。
    var resolvedPlayerDescription: String {
        guard let id = LocalPlaybackSource.shared.lastResolvedBundleID else { return "none (no snapshot yet)" }
        if let known = PlaybackPlayer.allCases.first(where: { $0.bundleIdentifier == id }) {
            return "\(known.rawValue) (\(id))"
        }
        return "unknown (\(id))"
    }

    // 菜单栏面板「正在播放」卡右上角的来源角标:此刻实际被认下来的播放器
    // 的人话名。认不出来/还没有任何快照给 nil,角标整个不显示 —— 别摆一个「未知」。
    // 不用单独发布:播放器切换必然伴随曲目/播放态变化,面板反正会跟着那些 @Published 重渲染。
    var resolvedPlayerDisplayName: String? {
        guard let id = LocalPlaybackSource.shared.lastResolvedBundleID else { return nil }
        if let platformID = resolvedWebPlatformID,
           let platform = BrowserPositionProbe.supportedPlatforms.first(where: { $0.id == platformID }) {
            return platform.displayName
        }
        return PlaybackPlayer.allCases.first { $0 != .auto && $0.bundleIdentifier == id }?.displayName
    }

    /// 浏览器在放的是哪个**网页音乐平台**(nil = 不是网页播放器 / 认不出来)。
    ///
    /// 浏览器在放 YouTube Music / Spotify 网页版时,来源角标显示那个平台而不是浏览器;别的网站照旧显示
    /// 浏览器。判据全在 `BrowserPositionProbe.playingPlatformID`(证据优先、配对推断兜底,那边有完整取舍),
    /// 这里只负责把它接上当前这条播放。歌词窗口简介面板的「网页」行也用它(Spotify 网页版要认成 Spotify 那个平台)。
    var resolvedWebPlatformID: String? {
        guard let id = LocalPlaybackSource.shared.lastResolvedBundleID else { return nil }
        return BrowserPositionProbe.shared.playingPlatformID(forBundleID: id)
    }

    /// 上面那个的图标版:取**已安装播放器的真实 App 图标**。
    /// 查找/缓存逻辑收在 `AppIconResolver`(跟另外两处消费点共用一份缓存,
    /// 见那个类型的类头注)。没装(理论上不可能:它正在放)/认不出来给 nil,角标不显示;图标还在后台读时给占位图,
    /// 那一格先空着,读的视图要观察 `AppIconCache.shared`。
    ///
    /// 浏览器多一层:认得出在放哪个网页音乐平台时,画**平台**图标而不是
    /// 浏览器图标(YouTube Music / Spotify 网页版)。认不出来(没配对、配了两个又还没探到、
    /// 或者放的压根不是这两个站)照旧画浏览器图标,不做猜测。
    ///
    /// 点击走 `openResolvedPlayer()`:认得出平台时翻到**正在放歌的那枚标签页**(网页平台的
    /// "对应播放器页面"是标签页,不是整个浏览器),翻不到或原生播放器退回整 App 激活。
    var resolvedPlayerIcon: NSImage? {
        guard let id = LocalPlaybackSource.shared.lastResolvedBundleID else { return nil }
        if let platformID = resolvedWebPlatformID, let icon = WebPlatformIcon.image(platformID) {
            return icon
        }
        // 浏览器图标按宿主取:Safari 上报的 com.apple.WebKit.GPU 查不到 App 图标。
        return AppIconResolver.icon(forBundleID: BrowserPositionProbe.probeTargetBundleID(forReported: id) ?? id)
    }

    /// 点面板右上角的来源角标:把正在播放的那个播放器唤到前台。
    ///
    /// 别用 NSRunningApplication.activate()(在跑就激活、没在跑才 openApplication):
    /// 实测点了毫无反应:macOS 14 起的**协作式激活**会把「后台 accessory App 请求
    /// 激活别的 App」静默拒绝 —— 不报错、不打日志、就是不动。NSWorkspace.openApplication
    /// 是系统认可的路径:对已在跑的 App 等价于"带到前台"(open -b 同款行为),没在跑就
    /// 顺便启动,一条路两件事。
    ///
    /// 要按**宿主**找 App(`probeTargetBundleID`):Safari 上报的 `com.apple.WebKit.GPU`
    /// 不是一个能打开的 App,裸查 `urlForApplication` 必然落空。浏览器网页应用例外:打开它自己的壳(带 Dock 图标的那个),
    /// 不打开宿主浏览器。
    func openResolvedPlayerApp() {
        let reported = LocalPlaybackSource.shared.lastResolvedBundleID
        let target = BrowserWebApp.platformID(of: reported) != nil
            ? reported : BrowserPositionProbe.probeTargetBundleID(forReported: reported)
        guard let id = target else {
            logger.notice("openResolvedPlayerApp: no resolved player")
            return
        }
        guard let url = PlayerBundleAliases.applicationURL(forBundleID: id, launching: true) else {
            logger.notice("openResolvedPlayerApp: no app for \(id, privacy: .public)")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            if let error {
                logger.notice("openResolvedPlayerApp: \(id, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            } else {
                logger.notice("openResolvedPlayerApp: activated \(id, privacy: .public)")
            }
        }
    }

    /// 点来源角标 / 「在 XX 中显示」的统一入口:把此刻正在播放的播放器带到台前。
    /// 原生播放器 = 激活那个 App(`openResolvedPlayerApp`);网页平台(YouTube Music /
    /// Spotify 网页版)= 先把**正在放歌的那枚标签页**翻到台前(`revealPlayingTab`,URL 判据
    /// 与进度探测同一份),翻不到再退回整 App 激活 —— 兜底永远在,不比只有整 App 激活差。
    ///
    /// 为什么网页平台不能只激活 App:歌多半就是在那个浏览器里放的,点击时浏览器本来就常是
    /// 前台 App,再"激活"一次等于什么都没发生;要跳的"播放器页面"是那枚标签页。
    ///
    /// 找标签页要给浏览器发好几条事件(秒级上限),丢后台任务跑,不在点击的那条主线程上等。
    func openResolvedPlayer() {
        guard let id = LocalPlaybackSource.shared.lastResolvedBundleID else {
            logger.notice("openResolvedPlayer: no resolved player")
            return
        }
        // 网页应用的页面就在它自己的窗口里,打开壳就是翻到那一页。
        guard let platformID = resolvedWebPlatformID, BrowserWebApp.platformID(of: id) == nil else {
            openResolvedPlayerApp()
            return
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            if BrowserPositionProbe.revealPlayingTab(bundleID: id, platformID: platformID) { return }
            await MainActor.run { self?.openResolvedPlayerApp() }
        }
    }

    // 单曲歌词时间轴微调——转发给 LocalPlaybackSource,UI 层(菜单/快捷键)只认
    // PlaybackCoordinator,不用关心底下具体是谁在跑。
    /// 返回累加后的新偏移(毫秒),给快捷键那边闪一条提示用;不关心结果的调用方直接忽略。
    @discardableResult
    func nudgeLyricsOffset(by deltaMs: Int) -> Int {
        LocalPlaybackSource.shared.nudgeLyricsOffset(by: deltaMs)
    }

    func resetLyricsOffset() {
        LocalPlaybackSource.shared.resetLyricsOffset()
    }

    // 供"歌词管理"窗口的偏移输入框用——那边直接写 LyricsOffsetStore(敲一个具体数值,
    // 不是靠 nudge 累加),写完调这个让数据源重新读一遍,如果编辑的恰好是正在播的
    // 这首歌,立刻就能看到效果,不用等下次换歌。
    func refreshLyricsOffsetForCurrentTrack() {
        LocalPlaybackSource.shared.refreshOffsetFromStore()
    }

    // 全局歌词时间轴基准 —— 对所有歌生效,跟上面那个单曲微调叠加(见
    // LyricsOffsetStore.globalOffsetMs)。设置页那个控件走这里。
    var globalLyricsOffsetMs: Int { LyricsOffsetStore.shared.globalOffsetMs }

    /// 写走这里而不是直接写 store:改完要让**正在播的这首**立刻用上新值,那一步在
    /// LocalPlaybackSource 里(见 setGlobalLyricsOffset)。读则直接观察
    /// LyricsOffsetStore.shared —— 它是 ObservableObject,没在放歌时也能刷新界面。
    func setGlobalLyricsOffset(_ ms: Int) {
        LocalPlaybackSource.shared.setGlobalLyricsOffset(ms)
    }

    // 「按播放器」那一层—— 同一个控件上的下拉框选中具体播放器时,改的是这层。
    // 读写各走哪边的理由跟上面全局那层完全一致。
    func playerLyricsOffsetMs(forBundleID bundleID: String) -> Int {
        LyricsOffsetStore.shared.playerOffset(forBundleID: bundleID)
    }

    func setPlayerLyricsOffset(_ ms: Int, forBundleID bundleID: String) {
        LocalPlaybackSource.shared.setPlayerLyricsOffset(ms, forBundleID: bundleID)
    }

    func clearPlayerLyricsOffset(forBundleID bundleID: String) {
        LocalPlaybackSource.shared.clearPlayerLyricsOffset(forBundleID: bundleID)
    }

    /// 这一刻真正在播的那个 App 的 bundle id —— 设置页拿它在下拉框里标出"正在播放"那一项,
    /// 用户不用自己猜"我现在这首是哪个 App 在放"。故意不做成 @Published(理由见
    /// LocalPlaybackSource.lastResolvedBundleID):设置页本来就有 2 秒的轮询在跑。
    var resolvedPlayerBundleID: String? { LocalPlaybackSource.shared.lastResolvedBundleID }

    // 「喜欢」:哪些播放器有见 MusicPlaybackController.supportsFavorite。nil 有明确含义 ——"这个播放器
    // 根本没有这回事"(或没拿到权限),悬浮窗据此整个不显示那个按钮,而不是显示一个永远点不亮的心。
    //
    // 这条状态**不**跟着 2 秒轮询走:读一次不便宜(Apple Music 要起一个 osascript 子进程),为一个绝大多数
    // 时候不变的布尔值每 2 秒读一次不值当。只在几个时机刷新 —— 换歌时(见 start() 里那条订阅)、歌词
    // 窗口出现 / App 回到前台、悬浮窗控制排露出来的时候(见 LyricsOverlayView)。后者正好覆盖了"用户在
    // 播放器里自己点了心、回头来看悬浮窗"这种情况。
    @Published private(set) var isFavorited: Bool?
    /// 上一次换歌的时刻和那一首(歌名|歌手),「喜欢」靠菜单标题读写的播放器按它推迟读写(07 章决策 147)。
    private var trackChangedAt = Date.distantPast
    private var currentTrackKey = ""
    /// 这个歌名是什么时候换上的。歌手晚到的播放器(`favoriteLateArtistSeconds`)靠它认「只是补上了歌手」。
    private var trackTitleChangedAt = Date.distantPast
    /// 最近一次只补上歌手的那次:曲目身份从 `from` 变成 `to`,还是同一首。
    private var lateArtistRename: (from: String, to: String)?
    /// 靠菜单标题写「喜欢」没写成的那一首:这一首不再显示心、不再按(没登录的网易云按下去会弹登录窗口,每点一下弹一次),
    /// 换歌后自然恢复。
    private var favoriteUnavailableTrackKey: String?
    /// 换歌后等菜单标题换好再读一次「喜欢」。
    private var settledFavoriteRefresh: Task<Void, Never>?
    private var favoriteRead: Task<Void, Never>?
    private var lastVisibleFavoriteRefresh = Date.distantPast
    private var favoriteBlockedForTrack: Bool { favoriteUnavailableTrackKey == currentTrackKey }

    /// 播放模式(列表/随机/列表循环/单曲循环)。哪些播放器有见 MusicPlaybackController.supportsExtendedControls;
    /// media-control 走的系统级 MediaRemote 没有这个概念 —— 所以 nil 同样表示"这个播放器根本没有这回事",
    /// 按钮据此整个不显示。刷新时机也跟"喜欢"共用(换歌 / 窗口出现 / App 回到前台):
    /// 用户可能在播放器里自己改了模式,我们没有任何事件能收到,只能在这几个时机回读。
    @Published private(set) var playbackMode: MusicPlaybackController.MusicPlaybackMode?
    /// 这个播放器此刻能切哪几档(随机 / 列表循环 / 单曲循环;模式为 nil 时为空)。随机、循环两颗键各按它显示,
    /// 循环键按有没有单曲循环走三态或两态;灵动岛展开区的两颗键只在随机、循环都能切时出现。跟 `playbackMode`
    /// 只经 `applyPlaybackMode` 一起赋值,别单独改其中一个。
    @Published private(set) var playbackModeOptions: MusicPlaybackController.PlaybackModeOptions = []

    /// 用户动作序号,"喜欢"和"播放模式"各一份。
    ///
    /// 回读是**异步**的(要起一个 osascript 子进程,实测约 125ms),而这期间用户完全可能已经
    /// 点了按钮。没有这道守卫的话,一次在途的旧读数会把刚点出来的新状态盖回去 —— 最容易撞上
    /// 的时机就是"点击窗口把 App 激活"本身:激活触发一次刷新,紧接着的那一下点击落在按钮上,
    /// 读数回来正好把它抹掉。读之前记下序号,回来发现序号变了就整个丢弃。
    private var favoritedActionSeq = 0
    /// 上次由 Lyrimuse 给哪一首写「喜欢」、什么时候写的。快捷键回读时据此判断读数是不是还没跟上(`adoptsFavoriteReadback`)。
    private var lastFavoriteWrite: (trackKey: String, at: Date)?
    /// 还没落定的那次「喜欢」写入,落定就清空(`favoriteRereadWaitsForWrite`)。
    private var pendingFavoriteWrite: (trackKey: String, at: Date)?
    private var playbackModeActionSeq = 0
    private var volumeActionSeq = 0

    /// Music.app 自己的输出音量(0~100)。nil = 当前播放器没有这个概念/没拿到权限,
    /// 跟"喜欢""播放模式"同一个约定,界面据此整个不显示这个控件。
    @Published private(set) var soundVolume: Int?
    /// 读不到音量、但能说清怎么才有时的那句话(音量胶囊灰着显示、悬停给它):在放洛雪、它的开放 API 没开;在放 any-listen(音量只读)。
    /// 别的时候 nil。
    @Published private(set) var volumeHint: String?
    /// 有 `volumeHint` 时灰着的胶囊显示的档位:洛雪、any-listen 配置文件里的音量(`LXMusicOpenAPI.configVolumePercent`、
    /// `AnyListenPlayerInfo.Settings.effectiveVolume`,只读,静音为 0);读不到为 nil。
    @Published private(set) var volumeHintLevel: Int?

    /// 音量写入的合流状态:同一时刻只允许一次 osascript 在飞,拖动期间新来的值只更新
    /// pendingVolumeTarget,等在飞的那次回来再补写最后一个值。
    ///
    /// 必须做成"同一时刻只飞一次":滑杆的 DragGesture.onChanged 每来一个
    /// 鼠标移动事件就调一次 setVolume,而每次 setVolume 都 `Task.detached` 起一个
    /// **osascript 子进程**(实测单次往返 Music 90ms / Spotify 101ms)——拖一秒钟就是六十到
    /// 一百多个进程同时在飞,互相抢 CPU,主线程跟着被拖垮,滑块跟不上手指。
    ///
    /// 为什么用"同一时刻只飞一次"而不是按固定间隔节流:写一次本来就要 ~100ms,这个规则会
    /// 自然收敛到约 10 次/秒,不需要另外拍一个魔数;而且"回来后若还有新值就再写一次"保证
    /// **最后松手的那个值一定落地**,不会停在中途某个位置。
    private var volumeWriteInFlight = false
    private var pendingVolumeTarget: Int?
    /// 写网页版音量没写进去、正等着换歌空档过去再按新标题写一次的那个值(`retryWebVolumeAfterTrackChange`)。
    private var webVolumeRetryPending = false

    /// 静音之前的音量,用来再点一次时还原。
    ///
    /// 静音必须是个**开关**,不能是无条件 setVolume(0)——已经是 0 的时候再点
    /// 等于把 0 写成 0,什么都不会发生。
    private var volumeBeforeMute: Int?

    /// 这一刻**实际在播**的是不是 Apple Music。
    ///
    /// 判定必须看这个,不能看 PlaybackPlayerPreference.selected/isExclusivelyAppleMusic。
    /// 设置里那一档可以是"自动识别"、或者多选了好几个,那时选中集合不排他地等于 {.appleMusic},
    /// 但实际在播的完全可能就是 Apple Music —— 用设置值判断会让这颗心在这些情况下永远不出现。
    /// seek 那条路径用的是同一个信号(见 LocalPlaybackSource.seek 里的 resolvedIsAppleMusic)。
    private var isAppleMusicPlayingNow: Bool {
        LocalPlaybackSource.shared.lastResolvedBundleID == PlaybackPlayer.appleMusic.bundleIdentifier
    }

    /// 播放控制被拦下时的那句说明。认得出播放器就点名(「QQ 音乐」),认不出说「播放」;Serato DJ 本身就不收控制,照实说。
    static func withheldControlsReason(bundleID: String) -> String {
        guard let player = PlaybackPlayer.allCases.first(where: { $0 != .auto && $0.bundleIdentifier == bundleID }) else {
            return L10n.t("其他 App 正占用播放焦点，暂时无法控制播放")
        }
        if player == .seratoDJ { return String(format: L10n.t("「%@」不接受外部的播放控制"), player.displayName) }
        return String(format: L10n.t("其他 App 正占用播放焦点，暂时无法控制「%@」"), player.displayName)
    }

    /// **这一刻实际在播**的那个播放器。注意不是设置里选的那个 —— 设置可能是"自动识别",
    /// 而这几个控件要按真正在播的那个 App 发指令。
    private var currentPlayer: PlaybackPlayer? {
        let bundleID = LocalPlaybackSource.shared.lastResolvedBundleID
        return PlaybackPlayer.allCases.first { $0 != .auto && $0.bundleIdentifier == bundleID }
    }

    /// `currentPlayer` 的 rawValue;调试深链的 `expect` 对它、`debug/state` 的 `playerID` 报它。
    var currentPlayerID: String? { currentPlayer?.rawValue }

    /// 能接受「播放模式 / 音量」这两组扩展控制的当前播放器,不能就是 nil(按钮据此不显示)。哪些播放器
    /// 能见 MusicPlaybackController.supportsExtendedControls;QQ 音乐只有模式(菜单栏「播放模式」,
    /// `QQMusicMenuControl`),音量读不到、那颗胶囊不出现。网易云等 .app 里没有 .sdef 的不行。
    private var extendedControlPlayer: PlaybackPlayer? {
        guard let player = currentPlayer,
              MusicPlaybackController.supportsExtendedControls(player) else { return nil }
        return player
    }

    /// 有「喜欢」的当前播放器(见 MusicPlaybackController.supportsFavorite),没有就是 nil(按钮据此不显示)。
    private var favoritePlayer: PlaybackPlayer? {
        guard let player = currentPlayer, MusicPlaybackController.supportsFavorite(player) else { return nil }
        return player
    }

    /// 循环键、点赞、音量走浏览器里 YouTube Music 网页版(`YouTubeMusicWebControls`)时的那个浏览器,不是就 nil。只在当前播放器
    /// 不是内置播放器时看(内置的走 `extendedControlPlayer` / `favoritePlayer`)。网页版没有随机。
    /// `resolvedWebPlatformID` 只是推断,读写脚本另外核对页面上放的是不是当前这一首(带上标题),见 02 章决策 150。
    private var youtubeMusicWebTarget: YouTubeMusicWebControls.Target? {
        guard currentPlayer == nil else { return nil }
        return YouTubeMusicWebControls.target(
            reportedBundleID: LocalPlaybackSource.shared.lastResolvedBundleID, webPlatformID: resolvedWebPlatformID,
            title: LocalPlaybackSource.shared.title,
            isPaired: { BrowserPositionProbe.shared.isPaired(bundleID: $0, platformID: YouTubeMusicWebControls.platformID) })
    }

    /// 网页版三样一次读回,各按自己的动作序号丢弃过期结果(同 `refreshExtendedControls`)。
    private func refreshYouTubeMusicWeb(_ web: YouTubeMusicWebControls.Target, mode: Bool, favorite: Bool, volume: Bool) {
        let favSeq = favoritedActionSeq
        let modeSeq = playbackModeActionSeq
        let volSeq = volumeActionSeq
        Task.detached(priority: .utility) {
            let state = YouTubeMusicWebControls.readState(web)
            await MainActor.run { [weak self] in
                guard let self else { return }
                if mode, self.playbackModeActionSeq == modeSeq {
                    self.applyPlaybackMode(state?.mode.map {
                        MusicPlaybackController.PlaybackModeState(mode: $0, options: YouTubeMusicWebControls.modeOptions)
                    })
                }
                if favorite, self.favoritedActionSeq == favSeq, self.isFavorited != state?.liked {
                    self.isFavorited = state?.liked
                }
                if volume, self.volumeActionSeq == volSeq, self.soundVolume != state?.volume {
                    self.soundVolume = state?.volume
                }
            }
        }
    }

    /// Apple Music 走 AppleScript 需要"自动化"权限;后台刷新路径上检查它,**绝不弹窗**。
    /// Spotify 不走这个检查:本仓没有针对它的权限探测(读播放位置那条路也没有),权限没给时
    /// 脚本自然失败、读回 nil,按钮不显示 —— 跟"读不出来就不显示"是同一个降级路径。
    ///
    /// 只能在后台任务里 await,别改回主线程上同步调 `MusicAutomationPermission.check`:
    /// 那次系统调用可能永远不返回,整个 App 跟着冻住(02 章决策 8)。查询超时当没权限。
    nonisolated private static func backgroundRefreshAllowed(for player: PlaybackPlayer) async -> Bool {
        // VLC 的脚本只管控制和音量,后台读音量不替用户弹「自动化」授权框:没授权就不读,授权在设置页那张权限卡里点。
        if player == .vlc {
            return await MusicAutomationPermission.status(bundleID: player.bundleIdentifier, askIfNeeded: false) == .authorized
        }
        guard player == .appleMusic else { return true }
        return await MusicAutomationPermission.checkAppleMusicSafely(askIfNeeded: false)
    }

    /// 播放模式不发脚本、不用等「自动化」授权的播放器:VLC 的随机 / 循环读它的菜单(辅助功能,没授权读出来是 nil,不弹框)。
    nonisolated static let modeReadsWithoutScript: Set<PlaybackPlayer> = [.vlc]

    /// 后台回读播放模式前的判断,见 `modeReadsWithoutScript`。
    nonisolated private static func modeRefreshAllowed(for player: PlaybackPlayer) async -> Bool {
        if modeReadsWithoutScript.contains(player) { return true }
        return await backgroundRefreshAllowed(for: player)
    }

    /// 模拟播放带了音量(`debug/simulate?volume=`):喜欢、播放模式照模拟播放器没有,音量用模拟那一份。
    private func applySimulatedVolume(_ value: Int) {
        if isFavorited != nil { isFavorited = nil }
        applyPlaybackMode(nil)
        applyVolumeHint(.none)
        if soundVolume != value { soundVolume = value }
    }

    /// `keepsMode`:播放模式不动(读模式期间用户点过随机 / 循环,留着点击后那一份)。
    private func clearExtendedControls(mode: MusicPlaybackController.PlaybackModeState? = nil, keepsMode: Bool = false) {
        if isFavorited != nil { isFavorited = nil }
        if !keepsMode { applyPlaybackMode(mode) }
        if soundVolume != nil { soundVolume = nil }
        applyVolumeHint(.none)
    }

    /// 音量提示(见 volumeHint)是哪一句、配置里的音量是多少。
    struct VolumeHintReading: Equatable, Sendable {
        enum Kind: Sendable { case anyListen, lxMusicOpenAPIOff }
        var kind: Kind?
        var level: Int?
        static let none = VolumeHintReading(kind: nil, level: nil)
    }

    /// 读洛雪、any-listen 的配置文件算音量提示。会 stat、读盘,在后台任务里调,结果交给 `applyVolumeHint`。
    nonisolated static func volumeHintReading(player: PlaybackPlayer?, volume: Int?) -> VolumeHintReading {
        guard volume == nil else { return .none }
        switch player {
        case .anyListen:
            return VolumeHintReading(kind: .anyListen, level: AnyListenPlayerInfo.currentSettings()?.effectiveVolume)
        case .lxMusic:
            let config = LXMusicOpenAPI.shared.currentConfig()
            guard config?.enabled != true else { return .none }
            return VolumeHintReading(kind: .lxMusicOpenAPIOff, level: LXMusicOpenAPI.configVolumePercent(config))
        default:
            return .none
        }
    }

    /// 见 volumeHint。只换文案和音量,不读文件(读盘在 `volumeHintReading`)。
    private func applyVolumeHint(_ reading: VolumeHintReading) {
        let hint: String? = switch reading.kind {
        case .anyListen: L10n.t("请在 Any Listen 中调节音量")
        case .lxMusicOpenAPIOff: L10n.t("在洛雪音乐的设置中开启开放 API 后可调节音量")
        case nil: nil
        }
        let level = hint == nil ? nil : reading.level
        if volumeHint != hint { volumeHint = hint }
        if volumeHintLevel != level { volumeHintLevel = level }
    }

    /// 换歌时的三项后台回读(喜欢/播放模式/音量)合并成**一次** osascript 子进程,不分三次 fork、
    /// 三次 TCC 检查。三个 seq 守卫各管各的:期间用户点了喜欢/切了模式/拖了音量,对应项的回读结果
    /// 单独作废,不牵连另两项。
    func refreshExtendedControls() {
        if let simulated = PlaybackSimulation.current?.volume {
            applySimulatedVolume(simulated)
            return
        }
        guard let player = extendedControlPlayer else {
            if let web = youtubeMusicWebTarget {
                // 不先清,换歌时几颗键不闪一下。
                refreshYouTubeMusicWeb(web, mode: true, favorite: true, volume: true)
            } else if favoritePlayer != nil {
                // 只有「喜欢」、没有播放模式和音量的播放器(网易云等):另两项清掉,喜欢单独回读,不先清(换歌时心不闪)。
                // 见 07 章决策 146。
                applyPlaybackMode(nil)
                if soundVolume != nil { soundVolume = nil }
                applyVolumeHint(.none)
                refreshFavorited()
            } else {
                clearExtendedControls()
            }
            return
        }
        let includeFavorited = MusicPlaybackController.supportsFavorite(player)
        let favSeq = favoritedActionSeq
        let favoriteWaits = MusicPlaybackController.favoriteRereadWaitsForWrite(player, writing: pendingFavoriteWrite?.trackKey == currentTrackKey)
        let modeSeq = playbackModeActionSeq
        let volSeq = volumeActionSeq
        Task.detached(priority: .utility) {
            guard await Self.backgroundRefreshAllowed(for: player) else {
                let mode = Self.modeReadsWithoutScript.contains(player) ? MusicPlaybackController.playbackMode(for: player) : nil
                // 跟下面成功那一支一样比对 `modeSeq`:读菜单要几百毫秒,读的是点击前的档(见 02 章决策 347)。
                await MainActor.run { [weak self] in
                    guard let self, self.extendedControlPlayer == player, self.favoritedActionSeq == favSeq else { return }
                    self.clearExtendedControls(mode: mode, keepsMode: self.playbackModeActionSeq != modeSeq)
                }
                return
            }
            let state = MusicPlaybackController.extendedControlsState(
                for: player, includeFavorited: includeFavorited)
            let hint = Self.volumeHintReading(player: player, volume: state.volume)
            await MainActor.run { [weak self] in
                guard let self, self.extendedControlPlayer == player else { return }
                if self.favoritedActionSeq == favSeq, !favoriteWaits {
                    let value = includeFavorited && !self.favoriteBlockedForTrack ? state.favorited : nil
                    if self.isFavorited != value { self.isFavorited = value }
                }
                if self.playbackModeActionSeq == modeSeq {
                    self.applyPlaybackMode(state.mode)
                }
                if self.volumeActionSeq == volSeq, self.soundVolume != state.volume {
                    self.soundVolume = state.volume
                }
                self.applyVolumeHint(hint)
            }
        }
    }

    /// 「喜欢」读的是别处的播放器(菜单标题、Amazon 的资料库):换歌那一刻那次回读可能读到上一首的,过一会儿再读一次纠正;
    /// 还读不到的按 `favoriteRereadSeconds` 接着补读。
    private func scheduleSettledFavoriteRefresh() {
        settledFavoriteRefresh?.cancel()
        guard let player = favoritePlayer else { return }
        let rereads = MusicPlaybackController.favoriteRereadSeconds(for: player)
        guard !rereads.isEmpty else { return }
        settledFavoriteRefresh = Task { [weak self] in
            var waited: TimeInterval = 0
            for at in rereads {
                try? await Task.sleep(for: .seconds(at - waited))
                guard !Task.isCancelled, let self, waited == 0 || (self.isFavorited == nil && !self.favoriteBlockedForTrack) else { return }
                self.refreshFavorited()
                waited = at
            }
        }
    }

    /// 同一首歌里，在播放器中点了喜欢也要同步。多块屏幕共享一次查询，不排队堆积菜单调用。
    func refreshVisibleFavorite() {
        guard let player = favoritePlayer, !title.isEmpty, !isCurrentTrackAdBreak,
              favoriteRead == nil, pendingFavoriteWrite?.trackKey != currentTrackKey else { return }
        let now = Date()
        guard now.timeIntervalSince(lastVisibleFavoriteRefresh) >= 1,
              MusicPlaybackController.favoriteWriteDelay(for: player, sinceTrackChange: now.timeIntervalSince(trackChangedAt)) == 0 else { return }
        if MusicPlaybackController.reconcilesFavoriteAfterWrite(player), let write = lastFavoriteWrite,
           write.trackKey == currentTrackKey, now.timeIntervalSince(write.at) < MusicPlaybackController.favoriteReadbackLagSeconds { return }
        lastVisibleFavoriteRefresh = now
        refreshFavorited()
    }

    /// 重新读一次当前曲目的"喜欢"状态。当前在播的播放器没有「喜欢」、或 Apple Music 的自动化权限还没拿到时
    /// 置 nil(按钮据此整个不显示)。
    ///
    /// 权限用 askIfNeeded: false 检查 —— 这是个后台刷新,绝不能因为它弹出系统授权对话框。
    func refreshFavorited() {
        guard let player = favoritePlayer else {
            if let web = youtubeMusicWebTarget {
                refreshYouTubeMusicWeb(web, mode: false, favorite: true, volume: false)
            } else if isFavorited != nil {
                isFavorited = nil
            }
            return
        }
        if favoriteBlockedForTrack {
            if isFavorited != nil { isFavorited = nil }
            return
        }
        guard !MusicPlaybackController.favoriteRereadWaitsForWrite(player, writing: pendingFavoriteWrite?.trackKey == currentTrackKey) else { return }
        let seq = favoritedActionSeq
        favoriteRead?.cancel()
        favoriteRead = Task.detached(priority: .utility) { [weak self] in
            let value = await Self.backgroundRefreshAllowed(for: player)
                ? MusicPlaybackController.favoritedState(for: player) : nil
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.favoriteRead = nil
                guard self.favoritedActionSeq == seq, self.favoritePlayer == player else { return }
                guard self.isFavorited != value else { return }
                self.isFavorited = value
            }
        }
    }

    /// 重新读一次播放模式。跟 refreshFavorited 同一套前置判断和后台线程约定。
    func refreshPlaybackMode() {
        if extendedControlPlayer == nil, let web = youtubeMusicWebTarget {
            refreshYouTubeMusicWeb(web, mode: true, favorite: false, volume: false)
            return
        }
        guard let player = extendedControlPlayer else {
            applyPlaybackMode(nil)
            return
        }
        let seq = playbackModeActionSeq
        Task.detached(priority: .utility) {
            let value = await Self.modeRefreshAllowed(for: player)
                ? MusicPlaybackController.playbackMode(for: player) : nil
            await MainActor.run { [weak self] in
                guard let self, self.playbackModeActionSeq == seq else { return }
                self.applyPlaybackMode(value)
            }
        }
    }

    /// 重新读一次 Music.app 的音量。跟 refreshFavorited 同一套前置判断与守卫。
    func refreshVolume() {
        if let simulated = PlaybackSimulation.current?.volume {
            applySimulatedVolume(simulated)
            return
        }
        guard let player = extendedControlPlayer else {
            if let web = youtubeMusicWebTarget {
                refreshYouTubeMusicWeb(web, mode: false, favorite: false, volume: true)
            } else if soundVolume != nil {
                soundVolume = nil
            }
            return
        }
        let seq = volumeActionSeq
        Task.detached(priority: .utility) {
            let value = await Self.backgroundRefreshAllowed(for: player)
                ? MusicPlaybackController.soundVolume(for: player) : nil
            let hint = Self.volumeHintReading(player: player, volume: value)
            await MainActor.run { [weak self] in
                guard let self, self.volumeActionSeq == seq else { return }
                self.applyVolumeHint(hint)
                guard self.soundVolume != value else { return }
                self.soundVolume = value
            }
        }
    }

    /// 拖音量滑杆。跟"喜欢"一样先乐观更新再写回去 —— 滑杆必须跟着手指走,不能等
    /// osascript 往返(实测约 125ms)才动。
    func setVolume(_ value: Int) {
        if PlaybackSimulation.setVolume(value) {
            let target = min(100, max(0, value))
            if soundVolume != target { soundVolume = target }
            return
        }
        let writer: VolumeWriter
        if let player = extendedControlPlayer {
            writer = .player(player)
        } else if let web = youtubeMusicWebTarget {
            writer = .youtubeMusicWeb(web)
        } else {
            return
        }
        let target = min(100, max(0, value))
        // 先乐观更新:滑杆必须跟着手指走,不能等 osascript 往返(~100ms)才动。
        // 相等守卫:@Published 是 willSet 语义,赋相同的值照样广播 objectWillChange。拖动中
        // 相邻鼠标事件量化到同一个整数(慢速微调/抖动/拖出 0~100 两端被 clamp)时,这些纯
        // 重复赋值会白白打醒 coordinator 的全部观察面 —— 下面的合流机制只保护 osascript
        // 那一半,@Published 这一半靠这里。三条 refresh 回读路径早就有同款守卫,唯独这条
        // 用户手指驱动的最高频写入漏了。
        if soundVolume != target { soundVolume = target }
        volumeActionSeq &+= 1
        // 真正的写入排队,不是每个鼠标事件都起一个子进程 —— 见 pendingVolumeTarget 的注释。
        pendingVolumeTarget = target
        pumpVolumeWrite(for: writer)
    }

    /// 音量写给谁:内置播放器走它自己的脚本,YouTube Music 网页版改它页面上的音量条。
    private enum VolumeWriter: Sendable {
        case player(PlaybackPlayer)
        case youtubeMusicWeb(YouTubeMusicWebControls.Target)
    }

    /// 把排队的音量值写下去。同一时刻只允许一次在飞;写完如果期间又来了新值,立刻补写一次,
    /// 保证最后松手的那个值一定落地。
    private func pumpVolumeWrite(for writer: VolumeWriter) {
        guard !volumeWriteInFlight, let target = pendingVolumeTarget else { return }
        pendingVolumeTarget = nil
        volumeWriteInFlight = true
        Task.detached(priority: .userInitiated) {
            // 权限弹窗只对 Apple Music 弹 —— 这是用户主动点的,该问就问;Spotify 没有对应的
            // 探测,直接发脚本,失败了走下面的回读纠正。
            // let(不是 var):var 会被下面的 MainActor.run 闭包捕获,Swift 6 模式下直接是错误。
            let ok: Bool
            switch writer {
            case .player(let player):
                if player == .appleMusic,
                   await !MusicAutomationPermission.checkAppleMusicSafely(askIfNeeded: true) {
                    ok = false
                } else {
                    ok = MusicPlaybackController.setSoundVolume(target, for: player)
                }
            case .youtubeMusicWeb(let web):
                ok = YouTubeMusicWebControls.setVolume(target, web)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.volumeWriteInFlight = false
                if self.pendingVolumeTarget != nil {
                    // 拖动还在继续(或刚结束但最后一个值还没写),补写最新的那个。
                    self.pumpVolumeWrite(for: writer)
                } else if !ok, case .youtubeMusicWeb(let web) = writer, !self.webVolumeRetryPending {
                    self.retryWebVolumeAfterTrackChange(target, failedTitle: web.title, seq: self.volumeActionSeq)
                } else if !ok {
                    // 只有写没被接受时才回读纠正乐观更新。写成功就**不回读**:Music.app 的
                    // getter 滞后于 setter,这时候读回来的是旧值,只会把刚画对的抹掉。
                    self.refreshVolume()
                }
            }
        }
    }

    /// 网页版音量没写进去:多半是换歌空档里页面已经是下一首、屏上还按住上一首,按标题找不到那一页(写脚本只动放着这一首的页面,
    /// 02 章决策 150)。等空档过去(最多 `PlayerGapHold.webHostWindow`),屏上换成了别的标题就按新标题再写一次;
    /// 期间又动过音量、或者标题没变,照旧回读纠正。见 02 章决策 289。
    private func retryWebVolumeAfterTrackChange(_ value: Int, failedTitle: String, seq: Int,
                                                deadline: Date = Date().addingTimeInterval(PlayerGapHold.webHostWindow)) {
        webVolumeRetryPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            guard self.volumeActionSeq == seq else {
                self.webVolumeRetryPending = false
                return
            }
            if MediaControlClient.isHoldingWebGap(), Date() < deadline {
                self.retryWebVolumeAfterTrackChange(value, failedTitle: failedTitle, seq: seq, deadline: deadline)
                return
            }
            guard let web = self.youtubeMusicWebTarget, web.title != failedTitle else {
                self.webVolumeRetryPending = false
                self.refreshVolume()
                return
            }
            self.setVolume(value)
            self.webVolumeRetryPending = false
        }
    }

    /// 静音 / 取消静音。已经静音时还原到静音前那个音量;没有记录(比如一进来音量就是 0)
    /// 时给一个能听见的默认值,总好过点了没反应。
    func toggleMute() {
        guard let current = soundVolume else { return }
        if current > 0 {
            volumeBeforeMute = current
            setVolume(0)
        } else {
            setVolume(volumeBeforeMute ?? 50)
            volumeBeforeMute = nil
        }
    }

    /// `playbackMode` 与 `playbackModeOptions` 的唯一写入点。判等再写,两个都是 @Published。
    private func applyPlaybackMode(_ state: MusicPlaybackController.PlaybackModeState?) {
        let mode = state?.mode
        let options = state?.options ?? []
        if playbackMode != mode { playbackMode = mode }
        if playbackModeOptions != options { playbackModeOptions = options }
    }

    /// 直接设到某一档(歌词窗口按 Apple Music 排布把三态拆成「随机/循环」两颗
    /// 互斥按钮,要的是"点谁设谁"而不是循环下一档)。乐观更新/权限检查/写成功不回读,
    /// 跟 toggleFavorited 完全同一套取舍。
    func setPlaybackMode(_ target: MusicPlaybackController.MusicPlaybackMode) {
        if extendedControlPlayer == nil, let web = youtubeMusicWebTarget {
            setYouTubeMusicWebMode(target, web: web)
            return
        }
        guard let player = extendedControlPlayer else { return }
        // 播放器此刻够不到的档位静默降为列表,别让乐观更新画出一个永远写不进去的图标。
        // 上次没读到模式时没有乐观更新,写之前当场重读(`playbackModeWrite`)。
        let known = knownPlaybackModeOptions
        if let known {
            applyPlaybackMode(MusicPlaybackController.PlaybackModeState(mode: known.resolving(target), options: known))
        }
        playbackModeActionSeq &+= 1
        let seq = playbackModeActionSeq
        Task.detached(priority: .userInitiated) {
            if player == .appleMusic,
               await !MusicAutomationPermission.checkAppleMusicSafely(askIfNeeded: true) {
                await MainActor.run { [weak self] in self?.refreshPlaybackMode() }
                return
            }
            guard let write = MusicPlaybackController.playbackModeWrite(
                target, known: known, reread: { MusicPlaybackController.playbackMode(for: player) }) else { return }
            if known == nil { await MainActor.run { [weak self] in self?.applyRereadPlaybackMode(write, seq: seq) } }
            let wrote = MusicPlaybackController.setPlaybackMode(write.mode, for: player)
            // 写成功就**不回读**:Music.app 的 getter 滞后于 setter(见 setPlaybackMode
            // 的注释),这时候读回来的是旧值,只会把刚画对的图标又抹掉。只有写没被接受时
            // 才需要问一遍真实状态,好把乐观更新纠回去。
            guard !wrote else { return }
            await MainActor.run { [weak self] in self?.refreshPlaybackMode() }
        }
    }

    /// 网页版的循环键,取舍同 `setPlaybackMode`:乐观更新、写成了不回读、没写成回读纠正。
    private func setYouTubeMusicWebMode(_ target: MusicPlaybackController.MusicPlaybackMode,
                                        web: YouTubeMusicWebControls.Target) {
        let known = knownPlaybackModeOptions
        if let known {
            applyPlaybackMode(MusicPlaybackController.PlaybackModeState(mode: known.resolving(target), options: known))
        }
        playbackModeActionSeq &+= 1
        let seq = playbackModeActionSeq
        Task.detached(priority: .userInitiated) {
            guard let write = MusicPlaybackController.playbackModeWrite(target, known: known, reread: {
                YouTubeMusicWebControls.readState(web)?.mode.map {
                    MusicPlaybackController.PlaybackModeState(mode: $0, options: YouTubeMusicWebControls.modeOptions)
                }
            }) else { return }
            if known == nil { await MainActor.run { [weak self] in self?.applyRereadPlaybackMode(write, seq: seq) } }
            guard !YouTubeMusicWebControls.setMode(write.mode, web) else { return }
            await MainActor.run { [weak self] in self?.refreshPlaybackMode() }
        }
    }

    /// 上次读到的能切哪几档;没读到模式时为 nil(此刻的 `playbackModeOptions` 是空集合,不能拿来判档)。
    private var knownPlaybackModeOptions: MusicPlaybackController.PlaybackModeOptions? {
        playbackMode == nil ? nil : playbackModeOptions
    }

    /// 设模式前当场重读到的结果先画上(期间又有别的模式动作就不画),跟乐观更新同一个口径。
    private func applyRereadPlaybackMode(_ state: MusicPlaybackController.PlaybackModeState, seq: Int) {
        guard playbackModeActionSeq == seq else { return }
        applyPlaybackMode(state)
    }

    /// 点心:翻转当前曲目的"喜欢"状态。先乐观更新本地状态好让按钮立刻有反馈;写被接受了就不回读
    /// (Music.app 的 getter 会滞后),写失败或等待期间换了歌才回读纠正。
    ///
    /// 权限检查用 askIfNeeded: true —— 这是用户主动点的,该问就问,跟播放控制那三个按钮同一套
    /// (见 LyricsOverlayWindowController.withMusicPermission)。
    /// `written`:写入有了结果时回调一次(播放器接了 true,没写、没接 false);网页版那一支不回调。
    func toggleFavorited(written: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        if favoritePlayer == nil, let web = youtubeMusicWebTarget {
            // 网页版的赞,取舍同下面:乐观更新、写成了不回读、没写成回读纠正。
            let target = !(isFavorited ?? false)
            isFavorited = target
            favoritedActionSeq &+= 1
            Task.detached(priority: .userInitiated) {
                guard !YouTubeMusicWebControls.setLiked(target, web) else { return }
                await MainActor.run { [weak self] in self?.refreshFavorited() }
            }
            return
        }
        guard let player = favoritePlayer, !favoriteBlockedForTrack else {
            written?(false)
            return
        }
        let target = !(isFavorited ?? false)
        isFavorited = target
        favoritedActionSeq &+= 1
        let trackKey = currentTrackKey
        let shown = LocalPlaybackSource.shared.shownRawTags
        let writtenAt = Date()
        lastFavoriteWrite = (trackKey, writtenAt)
        pendingFavoriteWrite = (trackKey, writtenAt)
        let delay = MusicPlaybackController.favoriteWriteDelay(for: player,
                                                               sinceTrackChange: Date().timeIntervalSince(trackChangedAt))
        Task.detached(priority: .userInitiated) {
            // 刚换歌:菜单标题可能还是上一首的状态,照它判断会把这一首按反。等标题换好;等的时候又换了歌就作废。
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
                guard await MainActor.run(body: { [weak self] in self?.isCurrentTrack(trackKey) == true }) else {
                    await MainActor.run { [weak self] in
                        self?.settleFavoriteWrite(writtenAt)
                        self?.refreshFavorited()
                        written?(false)
                    }
                    return
                }
            }
            // Apple Music 用 checkAppleMusicSafely 而不是 checkForCurrentPlayerSafely:后者在设置为
            // "自动识别"时会直接返回 true(它假定别的播放器不需要这个权限),而这里已经确认
            // 实际在播的就是 Apple Music,必须真的查一次权限,否则下面的 AppleScript 会静默失败。
            if player == .appleMusic,
               await !MusicAutomationPermission.checkAppleMusicSafely(askIfNeeded: true) {
                await MainActor.run { [weak self] in
                    self?.settleFavoriteWrite(writtenAt)
                    self?.refreshFavorited()
                    written?(false)
                }
                return
            }
            // 跟播放模式同一个道理:写被接受了就别马上回读,Music.app 的 getter 会滞后。Kaset 没登录时不理这条命令,
            // 那时 setFavorited 回 false,照样回读纠正。
            let result = MusicPlaybackController.setFavorited(target, for: player, shown: shown)
            guard result != .landed else {
                await MainActor.run { [weak self] in self?.settleFavoriteWrite(writtenAt) }
                if let written { await MainActor.run { written(true) } }
                // Music.app 的写入要好几秒才生效,这期间反向再写一次会被吞掉。过了滞后期这次仍是最后一次写、还是这一首时
                // 回读一次,跟写的不一样就补写。见 07 章决策 175。
                guard MusicPlaybackController.reconcilesFavoriteAfterWrite(player) else { return }
                try? await Task.sleep(for: .seconds(MusicPlaybackController.favoriteReadbackLagSeconds))
                let stillLatest = await MainActor.run { [weak self] in
                    self?.lastFavoriteWrite?.at == writtenAt && self?.isCurrentTrack(trackKey) == true
                }
                guard stillLatest, let landed = MusicPlaybackController.favoritedState(for: player), landed != target else { return }
                logger.notice("toggleFavorited: favorite write did not stick for \(player.rawValue, privacy: .public), writing again")
                _ = MusicPlaybackController.setFavorited(target, for: player)
                return
            }
            await MainActor.run { [weak self] in
                written?(false)
                guard let self else { return }
                self.settleFavoriteWrite(writtenAt)
                if self.lastFavoriteWrite?.at == writtenAt { self.lastFavoriteWrite = nil }
                // 按下去没生效:多半是没登录(弹了登录窗口、接口不理)、界面上找不到那颗键,这一首不再显示心、不再按。
                // 没按(`.skipped`:在放的已经不是点的那首)不算,心照样显示。
                if result == .ignored, MusicPlaybackController.hidesFavoriteWhenWriteIgnored(player), self.isCurrentTrack(trackKey) {
                    logger.notice("toggleFavorited: favorite did not change for \(player.rawValue, privacy: .public), hiding the heart for this track")
                    self.favoriteUnavailableTrackKey = self.currentTrackKey
                }
                self.refreshFavorited()
            }
        }
    }

    /// 曲目身份变了。只是补上了歌手(`MusicPlaybackController.isLateArtist`)时还是同一首,等着写的「喜欢」跟到新身份上。
    private func noteTrackKey(_ key: String) {
        let now = Date(), old = currentTrackKey
        let title = LocalPlaybackSource.shared.title
        let late = favoritePlayer.map {
            MusicPlaybackController.isLateArtist(from: old, to: key, title: title, sinceTitleChange: now.timeIntervalSince(trackTitleChangedAt),
                                                 player: $0)
        } ?? false
        trackChangedAt = now
        currentTrackKey = key
        if late {
            lateArtistRename = (old, key)
            if let write = lastFavoriteWrite, write.trackKey == old { lastFavoriteWrite = (key, write.at) }
            if let write = pendingFavoriteWrite, write.trackKey == old { pendingFavoriteWrite = (key, write.at) }
        } else {
            lateArtistRename = nil
            trackTitleChangedAt = now
            favoritedActionSeq &+= 1
            favoriteUnavailableTrackKey = nil
            if isFavorited != nil { isFavorited = nil }
        }
    }

    /// 屏上还是不是 `key` 那一首(中途只补上了歌手的也算)。
    private func isCurrentTrack(_ key: String) -> Bool {
        currentTrackKey == key || lateArtistRename.map { $0.from == key && $0.to == currentTrackKey } == true
    }

    /// `at` 那次写入有了结果。后面又点过一次的,留给后一次来清。
    private func settleFavoriteWrite(_ at: Date) {
        if pendingFavoriteWrite?.at == at { pendingFavoriteWrite = nil }
    }

    enum ShortcutFavoriteResult {
        case liked, unliked, notPlaying, unsupported, unreadable, failed, needsPermission

        @MainActor func flash(includeSuccess: Bool) {
            switch self {
            case .liked, .unliked:
                if includeSuccess {
                    GlobalHotkeys.flashHint(icon: self == .liked ? "heart.fill" : "heart",
                                            text: self == .liked ? L10n.t("已喜欢") : L10n.t("已取消喜欢"))
                }
            case .notPlaying: GlobalHotkeys.flashHint(icon: "heart.slash", text: L10n.t("未在播放"))
            case .unsupported: GlobalHotkeys.flashHint(icon: "heart.slash", text: L10n.t("当前播放器不支持喜欢"))
            case .unreadable: GlobalHotkeys.flashHint(icon: "heart.slash", text: L10n.t("读取失败，请重试"))
            case .failed: GlobalHotkeys.flashHint(icon: "heart.slash", text: L10n.t("写入失败"))
            case .needsPermission: GlobalHotkeys.flashHint(icon: "lock", text: L10n.t("需要在系统设置中允许控制 Apple Music"))
            }
        }
    }

    /// 灵动岛中缺少权限的心仍能打开授权入口。只在用户点按时请求，授权后只读，不补按。
    func toggleIslandFavorite() {
        guard !isCurrentTrackAdBreak, !title.isEmpty, pendingFavoriteWrite?.trackKey != currentTrackKey else { return }
        if let player = favoritePlayer, player.needsAccessibilityPermission {
            let permission = AccessibilityPermission.shared
            let need = AccessibilityPermission.Need.players([player])
            permission.refresh()
            if !permission.isMet(need) {
                GlobalHotkeys.flashHint(icon: "lock", text: L10n.t("辅助功能权限"))
                permission.handleAction(need)
                return
            }
        }
        guard !favoriteBlockedForTrack else { return ShortcutFavoriteResult.failed.flash(includeSuccess: false) }
        toggleFavoritedFromShortcut(on: nil, confirm: true) { $0.flash(includeSuccess: false) }
    }

    /// 全局快捷键 / `action/toggle-favorite` 的「喜欢」。界面都没开时 `isFavorited` 可能是上一首的、或者还没读过,照它取反会
    /// 按反:内置播放器先读一次这一首此刻的状态,`on` 给了就设成它,没给就取反。写入交给 `toggleFavorited`(乐观更新、
    /// 刚换歌时等标题、写不成回读都在那边)。网页版没有同步读法,照界面那份取反。
    func toggleFavoritedFromShortcut(on: Bool?, confirm: Bool = false, done: @escaping @MainActor @Sendable (ShortcutFavoriteResult) -> Void) {
        guard !title.isEmpty else { return done(.notPlaying) }
        if favoritePlayer == nil, youtubeMusicWebTarget != nil {
            if confirm && isFavorited == nil {
                refreshFavorited()
                return done(.unreadable)
            }
            let now = isFavorited ?? false
            let target = on ?? !now
            if target != now { toggleFavorited() }
            return done(target ? .liked : .unliked)
        }
        guard let player = favoritePlayer, !favoriteBlockedForTrack else { return done(.unsupported) }
        let trackKey = currentTrackKey
        let sequence = favoritedActionSeq
        let delay = confirm ? MusicPlaybackController.favoriteWriteDelay(for: player, sinceTrackChange: Date().timeIntervalSince(trackChangedAt)) : 0
        Task.detached(priority: .userInitiated) {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            if player == .appleMusic, await !MusicAutomationPermission.checkAppleMusicSafely(askIfNeeded: true) {
                await MainActor.run { done(.needsPermission) }
                return
            }
            let current = MusicPlaybackController.favoritedState(for: player)
            await MainActor.run { [weak self] in
                guard let self, self.currentTrackKey == trackKey, self.favoritePlayer == player else { return }
                if confirm {
                    guard self.favoritedActionSeq == sequence, !self.isCurrentTrackAdBreak else { return }
                    guard current != nil else {
                        self.refreshFavorited()
                        return done(.unreadable)
                    }
                }
                if MusicPlaybackController.shortcutFavoriteUnknown(readback: current, local: self.isFavorited) {
                    return done(.unsupported)
                }
                // 网易云等菜单写入已经等到标题翻转，播放器里紧接着的手动改动应立即采信。
                let sinceWrite = self.lastFavoriteWrite.flatMap { write -> TimeInterval? in
                    guard write.trackKey == trackKey, MusicPlaybackController.reconcilesFavoriteAfterWrite(player) else { return nil }
                    return Date().timeIntervalSince(write.at)
                }
                if let current, MusicPlaybackController.adoptsFavoriteReadback(current, local: self.isFavorited,
                                                                               sinceLocalWrite: sinceWrite) {
                    self.isFavorited = current
                    self.favoritedActionSeq &+= 1
                }
                let now = self.isFavorited ?? false
                let target = on ?? !now
                let result: ShortcutFavoriteResult = target ? .liked : .unliked
                guard target != now else { return done(result) }
                if confirm {
                    self.toggleFavorited { ok in done(ok ? result : .failed) }
                    return
                }
                guard MusicPlaybackController.shortcutAwaitsFavoriteWrite(player) else {
                    self.toggleFavorited()
                    return done(result)
                }
                let failure: ShortcutFavoriteResult = MusicPlaybackController.hidesFavoriteWhenWriteIgnored(player) ? .unsupported : .failed
                self.toggleFavorited { ok in done(ok ? result : failure) }
            }
        }
    }

    // 应用启动时调一次即可——只有一个数据源,不需要再区分"切换模式",started 只是防手滑
    // 重复调用重新订阅一遍。
    func start() {
        guard !started else { return }
        started = true
        let s = LocalPlaybackSource.shared
        // 桌面悬浮歌词那份封面取色要跟着描边设置一起算(见下面 artworkAccentColor 那条
        // 订阅),所以这里也要拿到 AppSettings。
        let settings = AppSettings.shared
        s.start()
        // 这一组里的去抖都挂主队列、别挂 RunLoop.main:菜单栏菜单开着时主线程在事件跟踪模式里转,RunLoop.main 的计时器
        // 要等菜单关了才走,换歌后的高清封面、收藏 / 随机状态都会跟着晚(见 01 章决策 11)。
        cancellables = [
            // 洛雪开放 API 开着时,屏上每换一句告诉它一声,跟洛雪自己换句的时刻比(只进日志,见 LXMusicLyricCheck)。
            $currentLine.map { $0?.plainText ?? "" }.removeDuplicates()
                .sink { [weak self] text in
                    guard self?.currentPlayer == .lxMusic else { return }
                    LXMusicOpenAPI.shared.noteDisplayedLine(text, at: Date())
                },
            // MyGo 同名同歌手的本机文件和插件音源前后接着放:曲目身份没变、换歌那次回读不会来,对上的文件一变就重读「喜欢」,
            // 上一份写不进去时藏起来的心也放出来(见 02 章决策 252)。
            NotificationCenter.default.publisher(for: PlayerOpenFile.mygoSourceChangedNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, self.currentPlayer == .mygoMusic else { return }
                    if self.favoriteBlockedForTrack { self.favoriteUnavailableTrackKey = nil }
                    self.refreshFavorited()
                },
            // 洛雪开放 API 推来收藏、音量的变化(在洛雪里点的也算):回读这两项。
            NotificationCenter.default.publisher(for: LXMusicOpenAPI.controlsChangedNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, self.currentPlayer == .lxMusic else { return }
                    self.refreshFavorited()
                    self.refreshVolume()
                },
            s.$title.assign(to: \.title, on: self),
            s.$title.map(TrackNameDisplay.cleaned).removeDuplicates().assign(to: \.displayTitle, on: self),
            // 换歌就重读一次"喜欢"状态。用 title+artist 组合去重而不是只看 title:同名不同
            // 歌手的曲目(翻唱/合辑里很常见)只看 title 会被当成同一首,漏掉一次刷新。
            // 防抖 50ms:LocalPlaybackSource 换歌时 title / artist 是先后分开写的,不压一下会先放出一个
            // 「新歌名|旧歌手」的中间态,一次换歌就起两次 osascript 回读(停播时依次清空也一样)。
            s.$title.combineLatest(s.$artist)
                .map { "\($0)|\($1)" }
                .debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)
                .removeDuplicates()
                .sink { [weak self] key in
                    guard let self else { return }
                    self.noteTrackKey(key)
                    // 三项合并成一次 osascript 回读,见
                    // refreshExtendedControls;单项 refresh 保留给写后回读/视图 onAppear。
                    self.refreshExtendedControls()
                    self.scheduleSettledFavoriteRefresh()
                },
            s.$artist.assign(to: \.artist, on: self),
            // 除了 artist / title 变化,纠正文件换了一版也要重算:署名本来就干净的歌,纠正落地时
            // artist / title 一个字都不变(App 2 秒一拍、引擎 5 秒一拍,App 先看到新歌那一拍
            // 文件里还是上一首),只靠 combineLatest 会把这首歌的歌手位整首钉在空串上。
            // 文件变了没有靠 PlayerArtistFix.changes(盯配置目录的目录事件),不每秒 stat;只在播放时订阅,
            // 暂停 / 停播时纠正文件不会变。恢复播放时立刻补一拍(prepend)。见 02 章决策 139。
            s.$artist.combineLatest(
                s.$title,
                s.$isPlayingNow.removeDuplicates()
                    .map { playing -> AnyPublisher<Void, Never> in
                        playing
                            ? PlayerArtistFix.changes.prepend(()).eraseToAnyPublisher()
                            : Just(()).eraseToAnyPublisher()
                    }
                    .switchToLatest(),
                $inferredIdentity
            )
                .map { artist, title, _, inferred in
                    InferredTrackIdentity.displayArtist(
                        playerArtist: artist,
                        display: PlayerArtistFix.displayArtist(
                            bundle: LocalPlaybackSource.shared.lastResolvedBundleID,
                            title: title, artist: artist),
                        inferred: inferred)
                }
                .map(TrackNameDisplay.cleaned)
                .removeDuplicates()
                .assign(to: \.displayArtist, on: self),
            s.$album.assign(to: \.album, on: self),
            s.$youtubeMusicAlbum.assign(to: \.youtubeMusicAlbum, on: self),
            s.$album.combineLatest(s.$youtubeMusicAlbum, s.$isMusicVideo, s.$youtubeMusicIsMV)
                .combineLatest($inferredIdentity)
                .map { fields, inferred in
                    let (album, listed, isMusicVideo, listedMV) = fields
                    let display = LocalPlaybackSource.displayAlbum(album: album, youtubeMusicAlbum: listed, isMusicVideo: isMusicVideo || listedMV,
                                                                   musicVideoLabel: L10n.t("MV"))
                    return InferredTrackIdentity.displayAlbum(playerAlbum: album, display: display, inferred: inferred)
                }
                .map(TrackNameDisplay.cleaned)
                .removeDuplicates()
                .assign(to: \.displayAlbum, on: self),
            s.$isPlayingNow.assign(to: \.isPlayingNow, on: self),
            s.$isPlayingNow.sink { [weak self] playing in self?.updateSmoothedPlaying(playing) },
            s.$isWaitingToPlay.assign(to: \.isWaitingToPlay, on: self),
            s.$playbackControlsWithheldBundleID.removeDuplicates()
                .map { $0.map(PlaybackCoordinator.withheldControlsReason(bundleID:)) }
                .assign(to: \.playbackControlsWithheldReason, on: self),
            s.$blockedCommands.removeDuplicates().assign(to: \.blockedCommands, on: self),
            s.$currentLine.sink { [weak self] line in
                logger.debug("coordinator currentLine updated: hasLine=\(line != nil) hasWords=\(line?.words != nil) hasMainText=\(line?.mainText != nil)")
                self?.currentLine = line
            },
            s.$nextLineText.assign(to: \.nextLineText, on: self),
            s.$nextLineSide.assign(to: \.nextLineSide, on: self),
            s.$nextLineRomanization.assign(to: \.nextLineRomanization, on: self),
            s.$nextLineTranslation.assign(to: \.nextLineTranslation, on: self),
            s.$nextLineWordGroups.assign(to: \.nextLineWordGroups, on: self),
            s.$anchor.assign(to: \.anchor, on: self),
            s.$hasLyricsContent.assign(to: \.hasLyricsContent, on: self),
            s.$isCurrentTrackInstrumental.assign(to: \.isCurrentTrackInstrumental, on: self),
            s.$currentTrackHasNoLyrics.assign(to: \.currentTrackHasNoLyrics, on: self),
            s.$currentTrackUsesTranscript.assign(to: \.currentTrackUsesTranscript, on: self),
            s.$isAligningTranscript.assign(to: \.isAligningTranscript, on: self),
            s.$episodeInsertedAds.assign(to: \.episodeInsertedAds, on: self),
            // 防抖 50ms:两项是先后分开写的,从纯音乐换到一首没搜到词的歌会先放出一个「两项都是 false」的中间态,
            // 不压一下开着「纯音乐/无歌词时隐藏」的窗口会闪出来一下、灵动岛的歌词行会弹出来一下(见 04 章决策 58)。
            s.$isCurrentTrackInstrumental.combineLatest(s.$currentTrackHasNoLyrics)
                .map { NoLyricsAutoHide.lacksLyrics(isInstrumental: $0, hasNoLyrics: $1) }
                .debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)
                .removeDuplicates()
                .assign(to: \.currentTrackLacksLyrics, on: self),
            s.$currentTrackPlainLyrics.assign(to: \.currentTrackPlainLyrics, on: self),
            s.$currentTrackSongwriters.assign(to: \.currentTrackSongwriters, on: self),
            s.$currentLyricsCredit.assign(to: \.currentLyricsCredit, on: self),
            s.$engineNetworkDown.assign(to: \.engineNetworkDown, on: self),
            s.$engineNotRunning.assign(to: \.engineNotRunning, on: self),
            s.$isCurrentTrackAdBreak.assign(to: \.isCurrentTrackAdBreak, on: self),
            s.$isRadioTalkBreak.assign(to: \.isRadioTalkBreak, on: self),
            s.$radioStationName.assign(to: \.radioStationName, on: self),
            // 台标同样在这一层解一次码,消费方直接拿 NSImage —— 理由同下面 artworkImage 那条。
            s.$radioStationArtwork
                .map { $0.flatMap(ImageMemoryCache.Variant.original.decode) }
                .assign(to: \.radioStationImage, on: self),
            s.$currentAdSlot.assign(to: \.currentAdSlot, on: self),
            s.$adCountdown.assign(to: \.adCountdown, on: self),
            s.$currentLineIndex.assign(to: \.currentLineIndex, on: self),
            s.$scrollLineIndex.assign(to: \.scrollLineIndex, on: self),
            s.$overlappingLineIndices.assign(to: \.overlappingLineIndices, on: self),
            s.$overlayLyrics.assign(to: \.overlayLyrics, on: self),
            s.$notchLyrics.assign(to: \.notchLyrics, on: self),
            s.$menuBarLyrics.assign(to: \.menuBarLyrics, on: self),
            s.$touchBarLyrics.assign(to: \.touchBarLyrics, on: self),
            s.$menuBarSongRowWidth.assign(to: \.menuBarSongRowWidth, on: self),
            s.$overlayWidestMainRow.assign(to: \.overlayWidestMainRow, on: self),
            s.$compactLine.assign(to: \.compactLine, on: self),
            s.$compactShowsPlaceholder.assign(to: \.compactShowsPlaceholder, on: self),
            s.$compactDwellMs.assign(to: \.compactDwellMs, on: self),
            s.$compactLeadInMs.assign(to: \.compactLeadInMs, on: self),
            s.$allLines.assign(to: \.allLines, on: self),
            s.$lyricsGapMarkers.assign(to: \.lyricsGapMarkers, on: self),
            s.$currentGapIndex.assign(to: \.currentGapIndex, on: self),
            s.$rawGapWindow.assign(to: \.rawGapWindow, on: self),
            s.$currentLineFillSettled.assign(to: \.currentLineFillSettled, on: self),
            s.$artworkData.assign(to: \.artworkData, on: self),
            // 解码在这里做一次,消费方直接拿 NSImage,不在 view body 里反复解同一张图,见 artworkImage
            // 声明处的注释。@Published 的 willSet 语义让这两条订阅在同一次调用里同步跑完,artworkData 和
            // artworkImage 不会跨渲染帧不一致(SwiftUI 在这一轮 runloop 结束时才真正重绘)。
            // 按高清替代同一档解码(≤1024px,解码时就降采样):同目录封面、洛雪自带封面是原样字节,3000² 的图整张解出来
            // 要占几十 MB、在主线程解几十毫秒。原始字节照旧留给引擎和取色。
            s.$artworkData
                .map { $0.flatMap(ImageMemoryCache.Variant.original.decode) }
                .assign(to: \.artworkImage, on: self),
            // 高清封面:换歌或换封面之后重找一次,见 highResArtworkImage 的注释。
            //
            // debounce 不是为了省请求,是为了**避开 @Published 的 willSet 时机**:
            // 这四个属性各自的订阅回调都跑在"值还没落库"的那一刻,回调里读 self 的其它
            // 属性可能读到上一首的值。等 300ms 之后所有
            // willSet 都已落定,refreshHighResCover() 再去读一份自洽的快照。
            // 这 300ms 用户看不见 —— 系统那张小图在第一帧就已经显示了。
            // 这几条防抖后的补查都经 `EnrichCacheReader.withBackgroundDiskState`:缓存文件的 stat / 读在后台取好,
            // 按触发顺序回主线程查(Spotify 原图那条要排在换歌这条之后,同走一条队列才保得住),见 14 章决策 292。
            Publishers.CombineLatest4(s.$title, s.$artist, s.$album, s.$artworkData)
                .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
                .sink { [weak self] _, _, _, _ in
                    EnrichCacheReader.withBackgroundDiskState { [weak self] in
                        self?.refreshInferredIdentity()
                        self?.refreshHighResCover()
                        // 动态封面挂同一个时机、同一个理由(避开 willSet、300ms 用户无感),
                        // 不另起一条 debounce。
                        self?.refreshMotionCover()
                        self?.refreshSpotifyCanvas()
                    }
                },
            // 认出占位图那一刻封面字节不一定变(上一首本来就没有封面),上面那条不会触发:这里补查一次(见 03 章决策 32)。
            s.$artworkIsPlaceholder
                .removeDuplicates()
                .filter { $0 }
                .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in EnrichCacheReader.withBackgroundDiskState { [weak self] in self?.refreshHighResCover(onlyIfMissing: true) } },
            // 缓存里多了东西也要补查一次:换歌那条(CombineLatest4)只在曲目/封面字节变化时跑,而引擎解析一首
            // 没听过的歌要好几秒(开播后七八秒才写进 cover_url),换歌后 300ms 那一次必然查空;不补查的话
            // 整首歌都停在系统那张小图上(网易云只给 100×100)。
            //
            // onlyIfMissing:引擎写缓存是常态(每解析一首歌都写),铺着的高清图还在候选里就不动(不撤了重铺,0.5s 交叉淡入
            // 会闪一下);引擎这次播放改了这首的 cover_url 才换。
            s.$enrichContentVersion
                .dropFirst() // 启动时那一次不是"新解析出来的",换歌那条路已经覆盖
                .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in
                    EnrichCacheReader.withBackgroundDiskState { [weak self] in
                        self?.refreshInferredIdentity()
                        self?.refreshHighResCover(onlyIfMissing: true)
                        // 动态封面同样需要这条补查路 —— 它读的是引擎写的同一份 enrich 缓存,
                        // 第一次听的歌在换歌后 300ms 那一次必然查空(解析要好几秒)。
                        self?.refreshMotionCover(onlyIfMissing: true)
                        self?.refreshSpotifyCanvas(onlyIfMissing: true)
                    }
                },
            // Spotify Canvas 的开关、窗口背景档位变了立刻重算。@Published 在 willSet 时发布:开关用发布出来的值,背景档位推到下一拍再读。
            settings.$spotifyCanvasEnabled
                .dropFirst()
                .sink { [weak self] enabled in self?.refreshSpotifyCanvas(enabled: enabled) },
            settings.$lyricsWindowBackgroundMode
                .dropFirst()
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refreshSpotifyCanvas() },
            // 动态封面的两个总闸变化时立刻重算:用户拨了开关、或者系统进出低电量模式。
            // 关掉要当场停下(而不是等下一首),打开也该当场生效。
            // @Published 在 willSet 时发布:回调里再读 AppSettings.shared.motionCoverEnabled 拿到的是旧值,
            // 新值只能用发布出来的这个参数。
            settings.$motionCoverEnabled
                .dropFirst()
                .sink { [weak self] enabled in self?.refreshMotionCover(enabled: enabled) },
            // 来源勾选变了同样当场重算:关掉的那一处这一首立刻不叠,不等引擎播到时重核。
            FeatureSettingsStore.shared.$motionCoverSources
                .dropFirst()
                .removeDuplicates()
                .sink { [weak self] sources in self?.refreshMotionCover(sources: sources) },
            // 动态封面要跟显示的封面比:高清替代换上、撤掉都重新比一次(见 refreshMotionCover)。
            $highResArtworkImage
                .dropFirst()
                .removeDuplicates { $0 === $1 }
                .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in EnrichCacheReader.withBackgroundDiskState { [weak self] in self?.refreshMotionCover() } },
            NotificationCenter.default.publisher(for: NSNotification.Name.NSProcessInfoPowerStateDidChange)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    self?.refreshMotionCover()
                    self?.refreshSpotifyCanvas()
                },
            // 有地方要显示动态封面了(封面卡出现、副屏网页开始有人看):补一次。没人看时 refreshMotionCover 自己收掉。
            NotificationCenter.default.publisher(for: MotionCoverDemand.changed)
                .sink { [weak self] _ in
                    self?.refreshMotionCover(onlyIfMissing: true)
                    self?.refreshSpotifyCanvas(onlyIfMissing: true)
                },
            // @Published 在赋值前推送:推到下一拍,refreshMotionCover 读 viewerCount 才是新值。
            WebLyricsServer.screen.$viewerCount
                .map { $0 > 0 }
                .removeDuplicates()
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refreshMotionCover() },
            // Spotify 原生客户端的图床地址到了(开播 2.5s 后的位置探针顺带带回,
            // 见 LocalPlaybackSource.spotifyArtworkURL),或者系统封面字节变了(上面那条路会顺手清掉高清图,
            // 这里按同一地址放回去)。跟 artworkData 合在一起订阅、比上面多等 50ms,保证跑在
            // refreshHighResCover 的 clearHighRes() **之后**,不然刚换上的原图会被它撤掉。
            Publishers.CombineLatest(s.$spotifyArtworkURL, s.$artworkData)
                .debounce(for: .milliseconds(350), scheduler: DispatchQueue.main)
                .sink { [weak self] url, _ in EnrichCacheReader.withBackgroundDiskState { [weak self] in self?.refreshSpotifyOriginalCover(url) } },
            // 两个消费面各自从**同一份原始均值**派生自己那一版,处理都是纯数学,放在这一层
            // 跟 hex→Color 的转换一起做,每首歌只算一次,不在两边的 body 里反复算。
            // (十六进制字符串必须在这一层才转得成 Color——LocalPlaybackSource 所在的
            // LyrimuseCore 不引入 SwiftUI,见该属性定义处的注释。)
            //
            // 桌面悬浮歌词:背景未知,判据是"跟描边色够对比",所以要跟着描边设置一起算。
            // 两条管线都优先吃高清替代的均值(highResHex ?? systemHex),理由见
            // highResAverageHex 的注释:强调色要跟实际显示的那张图对上。
            Publishers.CombineLatest4(
                s.$artworkAverageHex,
                $highResAverageHex,
                settings.$textStrokeEnabled,
                settings.$textStrokeColorHex
            )
            .map { systemHex, highResHex, strokeOn, strokeHex -> Color? in
                guard let hex = highResHex ?? systemHex,
                      let ns = NSColor(hexStringWithAlpha: hex) else { return nil }
                // NSColor(hexStringWithAlpha:) 用 srgbRed 构造,分量可以直接读,
                // 不需要再过一次 usingColorSpace。
                let (r, g, b) = (ns.redComponent, ns.greenComponent, ns.blueComponent)
                // 描边关着(或者淡到基本不存在)时字直接压在未知背景上,没有"跟谁对比"
                // 可言 —— 退回保证够亮的那条规则。
                // 0.5 这个门槛是取舍不是测量:半透明描边的实际观感取决于它背后是什么,
                // 而那正是这一层不知道的东西。
                guard strokeOn,
                      let stroke = NSColor(hexStringWithAlpha: strokeHex),
                      stroke.alphaComponent >= 0.5
                else {
                    let lifted = LocalPlaybackSource.brightenedAccent(r: r, g: g, b: b)
                    return Color(.sRGB, red: lifted.r, green: lifted.g, blue: lifted.b)
                }
                let fitted = LocalPlaybackSource.accentAgainstStroke(
                    r: r, g: g, b: b,
                    strokeR: stroke.redComponent,
                    strokeG: stroke.greenComponent,
                    strokeB: stroke.blueComponent)
                return Color(.sRGB, red: fitted.r, green: fitted.g, blue: fitted.b)
            }
            // 输出去重:四个输入里任何一个抖动(高清 hex 的 nil 重赋值是
            // 常客)都会重发,而算出来的颜色多数时候没变——Color? 是 Equatable,挡在
            // assign 前面,别让 coordinator 的全部观察面白挨一轮 objectWillChange。
            .removeDuplicates()
            .assign(to: \.artworkAccentColor, on: self),
            // 灵动岛:背景永远深色,判据是"够亮"——先过 HSB 亮度地板,再补一道感知亮度
            // 下限(饱和冷色 HSB 地板拦不住,见 accentForDarkBackdrop)。
            //
            // notchCardStyle 也是输入:上面两步假设背景永远接近纯黑,对纯黑/深色渐变两种风格成立,
            // 但 coverArt 风格的背景亮度正比于封面本身的亮度——亮封面(比如黄底)叠 45% 黑之后依然不暗,
            // 固定的文字亮度地板量不出这种情况,文字会跟背景撞色(实测 WCAG 对比度只有 2.78;灵动岛字号
            // 9~13.5pt 够不上 WCAG 大号文字那档,门槛该是 4.5)。只在这个风格下多算一步
            // accentForCoverArtBackground,纯黑/深色渐变两种风格背景是真的暗,不需要多算。未展开、展开两种风格里有一种是
            // 「跟随封面」就多算:这份颜色只在那一态用得上(另一态前景是白,见 NotchPlayback.accent / expandedAccent)。
            // 背景亮区(`notchBackdropTone`)到了就按它查:歌词落在封面亮区时看得清看不清取决于那一块,均值会估低;
            // 背景压暗也随亮区加深,两者配套传。还没烘出来时按均值和固定压暗查。
            Publishers.CombineLatest4(
                s.$artworkAverageHex, $highResAverageHex,
                settings.$notchCardStyle.combineLatest(settings.$notchExpandedCardStyle)
                    .map { $0 == .coverArt || $1 == .coverArt },
                $notchBackdropTone)
                .map { systemHex, highResHex, usesCoverArt, tone -> Color? in
                    guard let hex = highResHex ?? systemHex,
                          let ns = NSColor(hexStringWithAlpha: hex) else { return nil }
                    let rawR = ns.redComponent, rawG = ns.greenComponent, rawB = ns.blueComponent
                    let base = LocalPlaybackSource.brightenedAccent(r: rawR, g: rawG, b: rawB)
                    var lifted = LocalPlaybackSource.accentForDarkBackdrop(
                        r: base.r, g: base.g, b: base.b)
                    if usesCoverArt {
                        lifted = LocalPlaybackSource.accentForCoverArtBackground(
                            r: lifted.r, g: lifted.g, b: lifted.b,
                            rawR: tone?.r ?? rawR, rawG: tone?.g ?? rawG, rawB: tone?.b ?? rawB,
                            overlayOpacity: tone?.overlayOpacity ?? LocalPlaybackSource.notchCoverArtOverlayOpacity)
                    }
                    return Color(.sRGB, red: lifted.r, green: lifted.g, blue: lifted.b)
                }
                .removeDuplicates() // 同 artworkAccentColor 那条的理由
                .assign(to: \.notchAccentColor, on: self),
            s.$currentLyricsOffsetMs.assign(to: \.currentLyricsOffsetMs, on: self),
            s.$trackLyricsOffsetMs.assign(to: \.trackLyricsOffsetMs, on: self),
            s.$pausedPositionMs.assign(to: \.pausedPositionMs, on: self),
            s.$currentDurationMs.assign(to: \.currentDurationMs, on: self),
            // 灵动岛 coverArt 背景的模糊图,封面(系统份或高清替代)一变就重烘一次 ——
            // 见 blurredArtworkImage 声明处的注释。sink 用参数值,不回读属性(willSet 时机)。
            Publishers.CombineLatest($artworkImage, $highResArtworkImage)
                .map { system, high in high ?? system }
                // 恒等去重:高清封面刷新路径会对 highResArtworkImage
                // 反复赋 nil(每次换歌 1-2 次),CombineLatest 每次都发——源图引用没变时
                // 重烘两份 720px 高斯模糊纯属白做,还白触发下游 0.5s 交叉淡入。
                .removeDuplicates(by: { $0 === $1 })
                .sink { [weak self] source in self?.rebakeBlurredArtwork(from: source) },
        ]
    }

    private var blurBakeTask: Task<Void, Never>?

    private func rebakeBlurredArtwork(from source: NSImage?) {
        blurBakeTask?.cancel()
        blurBakeTask = nil
        guard let source,
              let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            // 换歌时旧封面先清空、新封面要过零点几秒才到:这段空档里先别撤背景。撤了歌词窗口就露出
            // 窗口底色(浅色外观下是白的),每次换歌闪一下白(07 章决策 84)。新封面在等待期内到了,
            // 这个任务被下一次烘焙取消、背景直接交叉淡入接上;真没封面才撤。
            blurBakeTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: Self.artworkGapGraceNanos)
                guard let self, !Task.isCancelled else { return }
                if self.blurredArtworkImage != nil { self.blurredArtworkImage = nil }
                if self.notchBackdropTone != nil { self.notchBackdropTone = nil }
                if self.windowBackgroundLayers != nil { self.windowBackgroundLayers = nil }
            }
            return
        }
        // 光斑取区/姿态的种子:同一首歌每次烘出同一布局(烘焙里不允许真随机——换歌
        // 交叉淡入的触发键是图层实例,布局还随机跳会被看成"背景闪变")。跨进程稳定,
        // 用 FNV 而不是 hashValue(SipHash 每次启动换 key)。
        let s = LocalPlaybackSource.shared
        let seed = Self.stableSeed("\(s.artist)|\(s.title)")
        blurBakeTask = Task { [weak self] in
            // 烘焙放后台,跟 refreshHighResCover 里算均值色同一套写法。
            // 两份一起烘(灵动岛 + 歌词窗口,参数见各自 @Published 的注释),共享一次
            // 源图解码;单次烘焙毫秒级,合在一个任务里不值得再拆。
            let baked = await Task.detached(priority: .utility) {
                let blurred = CoverBackdropBlur.bake(cg)
                let tone = blurred.flatMap(NotchBackdropTone.bright(cgImage:))
                let notch = blurred.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
                return (notch: notch, tone: tone, window: Self.bakeWindowBackgroundLayers(cgImage: cg, seed: seed))
            }.value
            guard let self, !Task.isCancelled else { return }
            // 烘不出来(解码 / 渲染失败)也要覆盖掉:留着就是上一首的背景挂在这一首上。
            self.notchBackdropTone = baked.tone
            self.blurredArtworkImage = baked.notch
            self.windowBackgroundLayers = baked.window
        }
    }

    /// 封面清空后等多久才撤背景(见 rebakeBlurredArtwork)。要盖住换歌时新封面到货的延迟(实测零点几秒),
    /// 又不能长到「真没封面」时上一首的背景挂得让人看出来。
    private static let artworkGapGraceNanos: UInt64 = 1_500_000_000

    nonisolated private static func stableSeed(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return h
    }

    /// 「歌词窗口」AM 式动画背景的图层烘焙:两张 240² 位图 + 动画起点 + 取色用的均色(做法见 `AMBackdrop`)。
    nonisolated static func bakeWindowBackgroundLayers(cgImage: CGImage, seed: UInt64) -> WindowBackgroundLayers? {
        guard let baked = AMBackdrop.bake(cgImage) else { return nil }
        let m = baked.meanColor
        var h: CGFloat = 0, sat: CGFloat = 0, v: CGFloat = 0
        NSColor(srgbRed: m.r, green: m.g, blue: m.b, alpha: 1).getHue(&h, saturation: &sat, brightness: &v, alpha: nil)
        return WindowBackgroundLayers(baked: baked, startTime: AMBackdrop.startTime(seed: seed),
                                      tintHue: Double(h), tintSaturation: Double(sat), tintBrightness: Double(v))
    }

    /// 系统那份封面的边长**不超过**这个像素数,才去缓存里找高清替代。300 的依据:歌词窗口
    /// 那张封面卡最大 460pt,Retina 下 920px —— 300px 已经是 3 倍放大、肉眼能看出软,再小
    /// 就明显糊了;而正常给图的播放器(Apple Music)都远在这条线之上,一次都不会触发。
    ///
    /// 判据是"≤ 300"而不是"< 300":QQ 音乐客户端往系统 Now Playing 报的封面恰好就是 300×300,
    /// 严格小于的话这条路对它一次都不会触发,而 300px 在封面卡上正是"3 倍放大、肉眼能看出软"那一档。
    ///
    /// 这不是唯一的触发条件:系统那份**不是方形**(长宽比偏离正方形超过 15%)时
    /// 也替,判定收在 `CoverArtReplacementGate`,理由见 highResArtworkImage 的注释。
    private static let lowResArtworkThreshold = 300

    /// 系统这份封面要不要找高清替代(nil = 不找),判据见 `CoverArtReplacementGate.reason`。
    /// `refreshHighResCover` 和 `seeksHighResCover` 共用这一处。
    private static func highResReplacementReason(systemSize: (width: Int, height: Int),
                                                 bundleID: String?, playerHasOwnCover: Bool) -> CoverArtReplacementGate.Reason? {
        CoverArtReplacementGate.reason(
            width: systemSize.width, height: systemSize.height, lowResThreshold: lowResArtworkThreshold,
            systemNeverHasArtwork: CoverArtReplacementGate.missingArtworkUsesMatchedCover(bundleID: bundleID),
            systemArtworkIsPlaceholder: LocalPlaybackSource.shared.artworkIsPlaceholder,
            playerHasOwnCover: playerHasOwnCover)
    }

    /// 正在放的这首在当前播放器里自带的封面(引擎从播放器本机数据里读的,见 `EnrichCacheReader.playerCoverURLs`),换成要大图时
    /// 那一档。没有为 nil。
    private static func currentPlayerOwnCover() -> URL? {
        let s = LocalPlaybackSource.shared
        guard let bundleID = s.lastResolvedBundleID, !s.title.isEmpty else { return nil }
        return EnrichCacheReader.playerCoverURLs(artist: s.artist, title: s.title, album: s.album)[bundleID]
            .map(EnrichCacheReader.nativeSizedCoverURL)
    }

    /// 播放器没报歌手时,读引擎认出来的歌手 / 专辑(见 `inferredIdentity`)。换歌、缓存内容变了时重读,跟高清封面同一个时机。
    private func refreshInferredIdentity() {
        let s = LocalPlaybackSource.shared
        let next = s.artist.isEmpty && !s.title.isEmpty
            ? EnrichCacheReader.inferredIdentity(artist: s.artist, title: s.title, album: s.album) : nil
        if inferredIdentity != next { inferredIdentity = next }
    }

    /// 界面上的封面会不会换成高清替代:系统那份太小、不是封面的形状,或播放器从不报封面。换歌通知按它决定
    /// 要不要等高清替代到货。
    var seeksHighResCover: Bool {
        Self.highResReplacementReason(systemSize: CoverArtReplacementGate.pixelSize(of: artworkData),
                                      bundleID: LocalPlaybackSource.shared.lastResolvedBundleID,
                                      playerHasOwnCover: Self.currentPlayerOwnCover() != nil) != nil
    }

    private var highResCoverTask: Task<Void, Never>?
    /// Spotify 原生客户端「同一张图的原图档」那条替代路(见 refreshSpotifyOriginalCover)。
    private var spotifyCoverTask: Task<Void, Never>?
    /// `spotifyCoverTask` 正在下的那个地址;下完(没被取消)清掉。
    private var spotifyCoverTaskURL: URL?
    /// 上一次成功换上去的那个图床地址 —— 同一地址不重复下载、不闪:refreshHighResCover 因 artworkData
    /// 重发而清空高清图之后,那条路会按同一地址从内存缓存原样放回去。换歌(地址变 nil)时清。
    private var spotifyCoverAppliedURL: URL?
    /// `refreshHighResCover` 铺上去的那张高清替代:地址和图。撤掉高清图时一起清。
    private var highResCoverApplied: (url: URL, image: NSImage)?

    /// 给当前曲目找一张比系统那份更大的封面。见 highResArtworkImage 的注释。
    ///
    /// onlyIfMissing:给"缓存内容变了"那条补查路用 —— 已经拿到高清图就直接不动,别走下面
    /// 那条 clearHighRes()→重下 的路(会让封面闪一下,理由见调用点)。换歌那条路传 false:
    /// 上一首的高清图**必须**立刻撤掉。
    /// - Parameter onlyIfMissing: 补查路(引擎写了缓存、认出占位图)用:这里铺上的高清图照常按缓存里此刻的候选核一遍
    ///   (候选里还有它就不动,引擎这次播放改了 cover_url 就换),别的路铺上的(Spotify 原图档)不碰。
    private func refreshHighResCover(onlyIfMissing: Bool = false) {
        if onlyIfMissing, highResArtworkImage != nil, highResCoverApplied == nil { return }
        highResCoverTask?.cancel()
        highResCoverTask = nil
        // 刻意重新从数据源读,而不是用订阅回调的参数:那几个值来自 willSet 时机,
        // 彼此可能不是同一首歌的(见调用点注释)。
        let s = LocalPlaybackSource.shared
        // Spotify 原图档那条路挂上的图不归这里撤:它的身份由播放时刻保证(图床地址是这首的),系统封面
        // 后到、被清掉或换了一份都不影响它。撤了再等那条路 350ms 后放回,中间背景会整块消失一下。
        // 换歌时 spotifyArtworkURL 先被置空,这道闸自然不成立,上一首的原图照常撤掉。
        if let applied = spotifyCoverAppliedURL, applied == s.spotifyArtworkURL, highResArtworkImage != nil {
            return
        }
        let (title, artist, album) = (s.title, s.artist, s.album)
        // @Published 是 willSet 语义,给已是 nil 的属性再赋 nil 照样广播——四条清空路径
        // 每次换歌至少走一条,不加闸就是每换歌 1-2 轮白广播,还会穿透下游按 === 去重的
        // 订阅。撤掉旧图的语义不变,只是已经空了就别再赋。
        func clearHighRes() {
            if highResArtworkImage != nil { highResArtworkImage = nil }
            if highResArtworkThumbnail != nil { highResArtworkThumbnail = nil }
            if highResAverageHex != nil { highResAverageHex = nil }
            highResCoverApplied = nil
        }
        guard !title.isEmpty else {
            clearHighRes()
            return
        }
        let systemSize = CoverArtReplacementGate.pixelSize(of: s.artworkData)
        let systemPixels = systemSize.width
        // 系统那份够大且是方形(或者压根没有封面 —— 那时该显示占位音符,不该悄悄换成缓存里
        // 匹配到的另一张图;从不往系统里报封面的、放本地文件的播放器和洛雪除外,见 CoverArtReplacementGate.missingArtworkUsesMatchedCover)就不动。
        // 「不是封面的形状」(YouTube Music MV 的 16:9 视频缩略图)跟「太小」一样要找替代,两条
        // 的后续接受判据不同,见 CoverArtReplacementGate.accepts。
        let playerOwn = Self.currentPlayerOwnCover()
        guard let reason = Self.highResReplacementReason(systemSize: systemSize, bundleID: s.lastResolvedBundleID,
                                                         playerHasOwnCover: playerOwn != nil) else {
            clearHighRes()
            return
        }
        // 用 albumMatchedCoverURL,不是 coverURL:后者会退到"忽略专辑"的兜底,同一首歌换了个专辑版本
        // (比如 Gold / Explicit 版对原版,缓存里还留着原版的旧记录)时可能凑出一张**别的版本**的封面。
        // 系统这份的专辑名来自 Now Playing、就是当前真正在播的这一版,没有必要也不应该退这一步——
        // 选错版本的封面会被 start() 里 enrichContentVersion 补查路的 onlyIfMissing 焊死到
        // 换歌之前,详见 albumMatchedCoverURL 的注释。
        // 按顺序试,头一张够格的就用;系统那份还没有时只认播放器自带的那张,见 replacementCandidates。
        let candidates = CoverArtReplacementGate.replacementCandidates(
            cached: EnrichCacheReader.albumMatchedCoverURL(artist: artist, title: title, album: album),
            playerOwn: playerOwn, reason: reason
        ).map(EnrichCacheReader.nativeSizedCoverURL)
        guard !candidates.isEmpty else {
            // 引擎还没解析完(第一次听的歌):缓存写入后会再触发一次补查(见 start() 里
            // enrichContentVersion 那条订阅),这里不是终点。
            logger.debug("highres: no cached cover yet for \(title, privacy: .public) (system=\(systemSize.width, privacy: .public)x\(systemSize.height, privacy: .public)px, reason=\(String(describing: reason), privacy: .public))")
            clearHighRes()
            return
        }
        // 铺着的就是其中一张(同一首的系统封面换了、留着的旧封面到期清掉):不撤了重铺,撤掉再挂回来,0.5s 交叉淡入会让封面闪一下。
        if let applied = highResCoverApplied, candidates.contains(applied.url), let shown = highResArtworkImage,
           shown === applied.image { return }
        // 上一首的高清图必须立刻撤掉:留着的话换歌后到新图下载完之间会显示上一首的封面,
        // 比"先小图后变清晰"糟得多。均值色跟图同进退。
        clearHighRes()
        highResCoverTask = Task { [weak self] in
            for url in candidates {
                // 走 App 已有的那套内存缓存(同 URL 并发只发一次请求、命中不闪占位符)。
                // 原图档:这张要给歌词窗口 920pt@2x 的封面卡当高清替代,不能吃缩略降采样。
                let loaded = await ImageMemoryCache.shared.load(url, variant: .original)
                guard !Task.isCancelled else { return }
                guard let image = loaded else { continue }
                // 下载期间可能已经换歌了 —— 这张是上一首的,丢掉。
                guard Self.stillTrack(title, artist, album) else { return }
                // 太小那条:拿回来的还不如系统那份大就不值得换(缓存里可能存着一张同样小的图);
                // 形状那条:替代图自己得是张方形封面,不再拿"比系统那份宽"当门槛 —— 换的是形状
                // 不是分辨率,否则 1280×720 的视频帧会把 600×600 的真封面挡在外面。
                // 尺寸按像素比(NSImage.pixelWidth / pixelHeight),不能用 size 的点数 —— 带 DPI 标签的图两者相差几倍,
                // 出处见 CachedImage.swift 里那个 extension 的注释。
                guard CoverArtReplacementGate.accepts(candidateWidth: image.pixelWidth,
                                                      candidateHeight: image.pixelHeight,
                                                      systemWidth: systemPixels, reason: reason) else { continue }
                // 均值色跟图一起给(理由见 highResAverageHex 的注释)。CIAreaAverage 放到
                // 后台算,跟 LocalPlaybackSource 取图那条路的做法一致,不挡主线程。
                var hex: String?
                var thumbnail: NSImage?
                if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    // 均值色和面板小图同一趟后台算:两个都只依赖这张 CGImage,分两趟就是把同一张
                    // 大图的解码结果多搬一遍。
                    (hex, thumbnail) = await Task.detached {
                        (LocalPlaybackSource.computeAverageHex(cgImage: cg),
                         Self.downscaledThumbnail(cg, maxPixel: 256))
                    }.value
                }
                guard !Task.isCancelled, Self.stillTrack(title, artist, album) else { return }
                logger.debug("highres: swapped in \(image.pixelWidth, privacy: .public)px for \(title, privacy: .public) (system=\(systemSize.width, privacy: .public)x\(systemSize.height, privacy: .public)px, reason=\(String(describing: reason), privacy: .public))")
                self?.highResArtworkImage = image
                self?.highResArtworkThumbnail = thumbnail
                self?.highResAverageHex = hex
                self?.highResCoverApplied = (url, image)
                return
            }
        }
    }

    /// 下载、取色回来时还是发起那一首:歌名、歌手、专辑都没变(连着放两首同名歌,只比歌名会把上一首的图挂到下一首上)。
    private static func stillTrack(_ title: String, _ artist: String, _ album: String) -> Bool {
        let s = LocalPlaybackSource.shared
        return s.title == title && s.artist == artist && s.album == album
    }

    /// 动态封面:查这张专辑有没有,有就把本地文件备好,跟此刻显示的封面是同一张图才叠上去。
    ///
    /// 纪律逐条照 `refreshHighResCover`,理由也一样:
    ///   * **重新从数据源读快照**,不用订阅回调的参数(那几个值来自 willSet 时机,彼此可能不是
    ///     同一首歌的);
    ///   * **换歌立刻撤掉上一首那份** —— 留着的话新歌开头会顶着上一首的动画,比"先静态后动"糟；
    ///   * 已是 nil 就不再赋 nil(@Published 是 willSet 语义,白广播会穿透下游去重);
    ///   * 比完、下载完再校验一次 `title` 没变。
    ///
    /// 跟那条**不同**的两点:
    ///   * 用 `albumMatchedMotionCover`(精确 key → 仍然认专辑的 looseMatch),同样不退到"忽略专辑"
    ///     那一级 —— 在这里退一步拿到的是**另一张专辑的动画**,比一张静态错图扎眼得多；
    ///   * 同一张专辑的下一首:盘上那份已经在播就先留着,比完对不上再撤,不闪回静态图。
    /// - Parameter enabled: 开关刚拨动时由订阅传进来的新值(那一刻 AppSettings 里还是旧值);其余调用读设置。
    private func refreshMotionCover(onlyIfMissing: Bool = false, enabled: Bool? = nil, sources: Set<MotionCoverSource>? = nil) {
        if onlyIfMissing, motionCoverFile != nil { return }
        motionCoverTask?.cancel()
        motionCoverTask = nil
        let s = LocalPlaybackSource.shared
        let (title, artist, album) = (s.title, s.artist, s.album)
        func clear() {
            if motionCoverFile != nil { motionCoverFile = nil }
        }
        guard !title.isEmpty else {
            clear()
            return
        }
        // 总闸收在这里算一次:用户的开关、以及低电量模式。两者都**不是视图环境值**,而两个消费面
        // (歌词窗口封面卡、灵动岛)要问的是同一个问题 —— 各自 body 里判一遍必然漂。视图侧只剩
        // 两件它自己才知道的事:`reduceMotion`(环境值)和"我这一面此刻可不可见"。
        //
        // 低电量模式下不动:macOS 的低电量本来就降刷新、限后台活动,一个装饰性的 24fps 循环正是
        // 该第一个让位的东西。它变化时有 NSProcessInfoPowerStateDidChange,下面订阅了。
        guard enabled ?? AppSettings.shared.motionCoverEnabled,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else {
            clear()
            return
        }
        // 歌词窗口的封面卡、副屏网页歌词都没在显示:不下载、不取帧(每张新专辑几 MB 加一百多毫秒 CPU)。
        guard MotionCoverDemand.wanted else {
            clear()
            return
        }
        // 设置里没勾的那一处不叠。引擎记的结论是按当时那组来源核的,换了一组要等播到时重核,这里先按地址的来源筛掉。
        guard let found = EnrichCacheReader.albumMatchedMotionCover(artist: artist, title: title, album: album),
              (sources ?? FeatureSettingsStore.shared.motionCoverSources).contains(MotionCoverSource(master: found.master)) else {
            clear()
            return
        }
        // 动画只叠在跟它是同一张图的封面上:拿视频中段那一帧跟此刻显示的封面(highResArtworkImage 优先,没有才退系统那份,
        // 跟六处图像消费面同一口径)比,盘上已有的那份也比,比过的按参照图记着不重复解帧(MotionCoverStore.prepare)。封面还没到
        // 就先不叠:封面到了(artworkData、highResArtworkImage 变了)会再走一遍。见 03 章决策 53。
        //
        // 引擎靠专辑身份核验放行的(identityVerified),核的是引擎这条的封面就是 Apple 那张专辑的官方封面;动画首帧本来就跟封面
        // 长得不一样(满幅原图 vs 带标题的方版、上色版 vs 压银浮雕版),再拿中段帧比会把确认过的身份否掉。这一种只确认此刻显示的
        // 就是引擎那张封面(同一张图),是就不比中段帧,不是照常比。
        //
        // 主线程只取一次 CGImage,指纹放到后台算:整图、去边各 64 次 CIAreaAverage,在主线程上换歌那一下要占
        // 一百多毫秒(03 章决策 34)。
        guard let shown = (highResArtworkImage ?? artworkImage)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            clear()
            return
        }
        let cached = MotionCoverStore.shared.cachedFile(master: found.master)
        if cached == nil || motionCoverFile != cached { clear() }
        let engineCover = found.identityVerified ? found.cover.map(EnrichCacheReader.nativeSizedCoverURL) : nil
        let shownIsEngineCover = engineCover != nil && highResArtworkImage != nil && highResCoverApplied?.url == engineCover
        motionCoverTask = Task { [weak self] in
            let reference = await Task.detached(priority: .utility) { CoverFingerprint.reference(of: shown) }.value
            var compareFrame = !shownIsEngineCover
            if compareFrame, let engineCover,
               let cover = await ImageMemoryCache.shared.load(engineCover)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let same = await Task.detached(priority: .utility) { CoverFingerprint.matches(cover, reference: reference).same }.value
                compareFrame = !same
            }
            guard !Task.isCancelled else { return }
            let file = await MotionCoverStore.shared.prepare(master: found.master, reference: compareFrame ? reference : nil)
            // 比的、下载的这段时间换歌了 —— 这份是上一首的。
            guard !Task.isCancelled, LocalPlaybackSource.shared.title == title else { return }
            if let file {
                if self?.motionCoverFile != file { self?.motionCoverFile = file }
            } else if self?.motionCoverFile != nil {
                self?.motionCoverFile = nil
            }
        }
    }

    /// 这首的 Spotify Canvas:引擎从 Spotify 本机缓存里读出地址记进条目(lyrimuse-engine/spotifycanvas.go),这里下载、交给歌词
    /// 窗口当背景。几道闸:开关、窗口背景是「封面」那档、不在低电量模式、完整尺寸那张封面卡在屏上(`MotionCoverDemand.cardShown`)。
    /// 「减弱动态效果」是视图环境值,在 `LyricsWindowView.artworkBackground` 里判。见 07 章决策 183。
    private func refreshSpotifyCanvas(onlyIfMissing: Bool = false, enabled: Bool? = nil) {
        if onlyIfMissing, spotifyCanvasFile != nil { return }
        spotifyCanvasTask?.cancel()
        spotifyCanvasTask = nil
        let s = LocalPlaybackSource.shared
        let (title, artist, album) = (s.title, s.artist, s.album)
        func clear() {
            if spotifyCanvasFile != nil { spotifyCanvasFile = nil }
        }
        guard !title.isEmpty, enabled ?? AppSettings.shared.spotifyCanvasEnabled,
              AppSettings.shared.lyricsWindowBackgroundMode == .artwork,
              !ProcessInfo.processInfo.isLowPowerModeEnabled, MotionCoverDemand.cardShown,
              let remote = EnrichCacheReader.spotifyCanvas(artist: artist, title: title, album: album) else {
            clear()
            return
        }
        if let hit = SpotifyCanvasStore.shared.cachedFile(remote) {
            if spotifyCanvasFile != hit { spotifyCanvasFile = hit }
            return
        }
        clear()
        spotifyCanvasTask = Task { [weak self] in
            let file = await SpotifyCanvasStore.shared.prepare(remote)
            // 下载这段时间换歌了 —— 这份是上一首的。只比歌名会把上一首的 Canvas 挂到同名的下一首上。
            guard !Task.isCancelled, Self.stillTrack(title, artist, album) else { return }
            if self?.spotifyCanvasFile != file { self?.spotifyCanvasFile = file }
        }
    }

    /// Spotify 原生客户端:把高清替代换成**同一张图的原图档**。
    ///
    /// 跟 refreshHighResCover 那条路的分工:那条只在系统那份太小 / 不是方形时才去缓存里按文字匹配找替代;
    /// 而 Spotify 交给系统的封面实测是 600×600(与 Spotify 图床 640 档同一张图,8×8 均值哈希距离 0),又方
    /// 又不小,永远不进那条路 —— 可歌词窗口那张卡要画到 920px。这里拿的是 AppleScript `artwork url`
    /// (SpotifyPositionProbe 开播 2.5s 后那次脚本顺带带回),身份由播放时刻保证、不靠匹配,所以不需要
    /// CoverArtReplacementGate 那套判据,只要"拿回来的比系统那份宽"就换。下载顺序 原图(82c1,实测
    /// 800 / 1425 / 2000)→ 640,见 SpotifyArtworkURL.downloadCandidates。
    ///
    /// 时序:换歌时 LocalPlaybackSource 把 spotifyArtworkURL 置 nil,这里只清自己的记录、不动图(旧图由
    /// refreshHighResCover 的 clearHighRes 撤);探针带回地址 → 下载 → 换上,期间显示系统那份 600。
    ///
    /// 系统那份没有时(换歌那几秒系统还挂着上一首、被 fetchArtworkForCurrentTrack 丢掉),这张就是唯一的封面:
    /// 先下 640 档立刻挂上,再升级原图档;系统那份在时仍先下原图。下载走 DirectFirstImageLoad(先直连、
    /// 连不上再走系统代理):经系统代理时这两档实测要几十秒到超时,直连一两秒。每一档都等到下载结束,
    /// 下完还是这首才换 —— 别加「等 N 秒就放弃」:放弃之后图照样下完,却没人再把它挂上。
    /// 同一地址已经换上就不再动(spotifyCoverAppliedURL),避免 artworkData 重发时清空→重设闪一下;
    /// 反过来被清空了(highResArtworkImage == nil)就按同一地址从内存缓存放回。
    private func refreshSpotifyOriginalCover(_ url: URL?) {
        // 同一个地址的那一轮还在下(先挂上小档、接着往大档升级):让它跑完。先取消再判「已经挂上」的话,
        // 系统封面一到货就把升级掐掉,整首停在小档。
        if let url, spotifyCoverTask != nil, spotifyCoverTaskURL == url { return }
        spotifyCoverTask?.cancel()
        spotifyCoverTask = nil
        spotifyCoverTaskURL = nil
        guard let url else {
            spotifyCoverAppliedURL = nil
            return
        }
        if spotifyCoverAppliedURL == url, highResArtworkImage != nil { return }
        let s = LocalPlaybackSource.shared
        let title = s.title
        guard !title.isEmpty, s.spotifyArtworkURL == url else { return }
        // 系统那份的像素宽(NSImage.pixelWidth 读图头,不触发整图解码)。没有系统封面时按 0 算 —— 任何原图都比它大。
        let systemWidth = artworkImage?.pixelWidth ?? 0
        let candidates = SpotifyArtworkURL.downloadCandidates(for: url)
        let ordered = systemWidth == 0 ? Array(candidates.reversed()) : candidates
        spotifyCoverTaskURL = url
        spotifyCoverTask = Task { [weak self] in
            defer {
                if !Task.isCancelled {
                    self?.spotifyCoverTask = nil
                    self?.spotifyCoverTaskURL = nil
                }
            }
            var shownWidth = systemWidth
            var loadedAny = false
            for candidate in ordered {
                if Task.isCancelled { return }
                // 原图档:这张要给歌词窗口 920pt@2x 的封面卡,不能吃缩略降采样(同 refreshHighResCover)。
                guard let image = await DirectFirstImageLoad.loadOriginal(candidate) else {
                    continue
                }
                loadedAny = true
                // 下载期间可能已经换歌了 —— 这张是上一首的,丢掉。
                guard !Task.isCancelled, LocalPlaybackSource.shared.title == title,
                      LocalPlaybackSource.shared.spotifyArtworkURL == url else { return }
                // 比大小用像素(NSImage.pixelWidth),不能用 NSImage.size:那是"点",会跟着 JPEG 里的 DPI 元数据走 ——
                // Spotify 图床的原图带 797 dpi,2000×2000 的图 size.width 只有 181(装机实测;用点数就会在
                // 这里把原图当成小图丢掉的)。理由与出处见 NSImage.pixelWidth 的注释(CachedImage.swift)。
                let width = image.pixelWidth
                guard width > shownWidth else { continue }
                var hex: String?
                var thumbnail: NSImage?
                if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    (hex, thumbnail) = await Task.detached {
                        (LocalPlaybackSource.computeAverageHex(cgImage: cg),
                         Self.downscaledThumbnail(cg, maxPixel: 256))
                    }.value
                }
                guard !Task.isCancelled, LocalPlaybackSource.shared.title == title else { return }
                logger.notice("spotify original cover: swapped in \(width, privacy: .public)px for \(title, privacy: .public) (system=\(systemWidth, privacy: .public)px)")
                self?.highResArtworkImage = image
                self?.highResArtworkThumbnail = thumbnail
                self?.highResAverageHex = hex
                self?.spotifyCoverAppliedURL = url
                shownWidth = width
            }
            if !loadedAny {
                logger.notice("spotify original cover: no candidate loaded for \(title, privacy: .public)")
            } else if shownWidth == systemWidth {
                logger.notice("spotify original cover: nothing larger than system \(systemWidth, privacy: .public)px, keeping system cover")
            }
        }
    }

    /// 把一张(已解码的)CGImage 等比缩到最长边 ≤ maxPixel,给 highResArtworkThumbnail 用。
    /// 纯 CoreGraphics,可以在后台线程跑;本来就不比 maxPixel 大的图原样包成 NSImage 返回。
    nonisolated private static func downscaledThumbnail(_ cg: CGImage, maxPixel: Int) -> NSImage? {
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return nil }
        let longest = max(w, h)
        guard longest > maxPixel else {
            return NSImage(cgImage: cg, size: NSSize(width: w, height: h))
        }
        let scale = CGFloat(maxPixel) / CGFloat(longest)
        let tw = max(1, Int((CGFloat(w) * scale).rounded()))
        let th = max(1, Int((CGFloat(h) * scale).rounded()))
        guard let ctx = CGContext(
            data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: tw, height: th))
        guard let out = ctx.makeImage() else { return nil }
        return NSImage(cgImage: out, size: NSSize(width: tw, height: th))
    }

    // 悬浮歌词实际显示用的前景色——"跟随封面"外观模式开着且这首歌已经算出动态高亮色
    // 时用它,否则退回用户在"外观"设置里手选的固定色(没有封面数据、还没算出来、或者
    // 干脆没开这个模式都算这一档)。只被 LyricsOverlayView 消费,灵动岛/歌词窗口有
    // 各自独立的、故意不接入 ColorTheme 的前景色规则(见 SettingsView.swift"外观"分组
    // 的 footer 注释),不应该跟着"跟随封面"变。
    var displayForegroundColor: Color {
        let settings = AppSettings.shared
        if settings.followsCoverArt, let accent = artworkAccentColor {
            return accent
        }
        return settings.foregroundColor
    }

    /// 播放/暂停 —— 各 UI 面(歌词窗/灵动岛/悬浮层热键/菜单栏面板/全局快捷键)都走这里,
    /// 不直接调 MusicPlaybackController.playPause():指令送出后**乐观翻转**观感层 isPlayingSmoothed
    /// (`MusicPlaybackController.shownPlayingAfterPlayPause`)。菜单通路在 AXPress 送出后才回报,没按下去不翻。
    /// 真实链路(命令→播放器切状态→分布式通知→250ms 去抖→poll 子进程→apply)要 0.5~1s,等它回读再动画,
    /// 对比 AM 的即时反馈明显迟钝。
    ///
    /// 只翻观感层、不碰 isPlayingNow 真值:进度时钟/歌词填色仍由 poll 链路驱动,状态机
    /// 不引入第二条写路径。万一命令没落地(播放器没开/权限没给),真值不会来"纠正"它
    /// (updateSmoothedPlaying 只在 isPlayingNow **变化**时被调),所以 2.5s 后对账一次、
    /// 拨回真值 —— 有 grace 定时在跑说明真值正在按老路径收敛,那种情况不抢。
    func userTogglePlayPause() {
        let targetBundleID = LocalPlaybackSource.shared.lastResolvedBundleID
        let truthAtTap = isPlayingNow
        let resumeOnly = LocalPlaybackSource.shared.endPausedSeekHold()
        MusicPlaybackController.playPause(resumeOnly: resumeOnly) { [weak self] route in
            guard let route, let self, LocalPlaybackSource.shared.lastResolvedBundleID == targetBundleID else { return }
            stopGraceWork?.cancel()
            stopGraceWork = nil
            isPlayingSmoothed = MusicPlaybackController.shownPlayingAfterPlayPause(
                route: route, shown: isPlayingSmoothed, truthAtTap: truthAtTap, truthNow: isPlayingNow)
            optimisticReconcileWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.optimisticReconcileWork = nil
                if self.isPlayingSmoothed != self.isPlayingNow, self.stopGraceWork == nil {
                    self.isPlayingSmoothed = self.isPlayingNow
                }
            }
            optimisticReconcileWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
        }
    }

    private func updateSmoothedPlaying(_ playing: Bool) {
        stopGraceWork?.cancel()
        stopGraceWork = nil
        if playing {
            if !isPlayingSmoothed { isPlayingSmoothed = true }
            return
        }
        // 已经是 false 就不必再排一次(重复的停止事件不该刷新宽限期起点)。
        guard isPlayingSmoothed else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stopGraceWork = nil
            // 到期时再核一次当下的真实状态:这段时间里可能已经恢复播放了。
            if !self.isPlayingNow { self.isPlayingSmoothed = false }
        }
        stopGraceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stopGracePeriod, execute: work)
    }
}
