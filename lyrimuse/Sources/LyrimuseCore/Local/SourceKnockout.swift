import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 验证「一条来源断了另一条撑不撑得住」用的开关:关掉某一条来源,代码按它断了走退路。只经 `debug/knockout` 深链改
/// (本机偏好 `debug:deepLinks` 打开时才认),不落盘,App 重启全部复原。见 16 章「来源冗余与拔腿测试」。
public enum SourceKnockout {
    /// 能关掉的来源。名字就是深链里 `leg=` 的取值。
    public enum Leg: String, CaseIterable, Sendable {
        /// VOX 的 AppleScript 读数(曲目、位置、当前文件、封面):关掉后当成没授「自动化」权限。
        case voxScript = "vox-script"
        /// Apple Music 的脚本读数(只勾了它时的主路、焦点被占 / 通道坏了时的第一级):关掉后当成没授「自动化」权限。
        case appleMusicScript = "apple-music-script"
        /// Spotify 的脚本读数(焦点被占 / 通道坏了时的第一级):关掉后当成没授「自动化」权限。
        case spotifyScript = "spotify-script"
        /// Kaset 的脚本读数(系统那份不对时顶替、焦点被占时的第一级):关掉后当成没授「自动化」权限。
        case kasetScript = "kaset-script"
        /// VOX 换歌时发的分布式通知(`com.coppertino.Vox.trackChanged`)。
        case voxNotice = "vox-notice"
        /// media-control 事件流(暂停、恢复、换歌的即时信号):关掉后只剩轮询和各播放器自己的通知。
        case streamEvents = "stream-events"
        /// 系统 Now Playing 里的封面图(含按 bundle id 单问的那份)。
        case systemArtwork = "system-artwork"
        /// Pine Player 开着的文件(按标签认曲目、精确时长,`PinePlayerInfo`):关掉后只拆系统那份的歌手一栏。
        case pineFile = "pine-file"
        /// QQ 音乐 / 网易云 / 酷狗 / Spotify 放本机文件、foobar2000 开着的那个文件(`PlayerOpenFile`:标签、路径交引擎读本地歌词、
        /// 同目录封面)、any-listen 库里队列认出的本机文件(`AnyListenPlayerInfo`):关掉后曲目只用系统那份,不写 `local_file`。
        case playerFile = "player-file"
        /// Pine Player 界面上的进度条(跳转、恢复之后补位置的小数,`PinePlayhead`):关掉后当成没授「辅助功能」权限。
        case pineSlider = "pine-slider"
        /// Cog 窗口里的 Position 滑块(恢复、点播、冷启动之后校准位置,量变速后的速率,`CogPlayhead`):关掉后当成没授「辅助功能」权限,
        /// 恢复锚点按固定量补,别的照锚点走。
        case cogSlider = "cog-slider"
        /// Cog 主窗口的播放列表(放流时核对系统那份是不是留着上一首的歌手,`CogStream.checkedArtist`):关掉后当成读不到,照系统那份。
        case cogPlaylist = "cog-playlist"
        /// foobar2000 主窗口的进度条(量 DSP 变速后的实际速度,`FoobarStretch`):关掉后照最后量出的速度走。
        case foobarSlider = "foobar-slider"
        /// Amazon Music 的日志(位置时钟、暂停 / 拖动的即时信号、当前曲目的 ASIN):关掉后当成日志读不到,位置落到自记时。
        case amazonLog = "amazon-log"
        /// Amazon Music 界面上的播放时间(连播提前量、自记时的对表,`AmazonMusicUIProbe`):关掉后当成没授「辅助功能」权限。
        case amazonScreen = "amazon-screen"
        /// Pear Desktop 本机接口的 WebSocket 推送(换歌、播放 / 暂停、拖进度的即时信号,`PearDesktopPush`):关掉后只剩轮询和
        /// 系统事件流。
        case pearPush = "pear-push"
        /// Swinsian 的脚本读数(每拍核对整秒、盯整秒跳变,`SwinsianPlayhead`;当前文件的一条退路):关掉后当成没授「自动化」权限,
        /// 位置只按两份锚点走。
        case swinsianScript = "swinsian-script"
        /// Swinsian 的分布式通知(开播、恢复、暂停、换歌、循环绕回的锚点和即时信号,当前文件的一条退路)。
        case swinsianNotice = "swinsian-notice"
        /// Audirvana 的脚本读数(曲目、状态、位置、当前文件、封面、播放控制都靠它;它不往系统报):关掉后它整个认不出来。
        case audirvanaScript = "audirvana-script"
        /// Audirvana 的分布式通知(开播、恢复、暂停、换歌的即时信号):关掉后只剩按节拍读脚本。
        case audirvanaNotice = "audirvana-notice"
        /// Serato DJ 的历史库(`master.sqlite`:台上是哪首、上台时刻,`SeratoPlayerInfo`;它不往系统报):关掉后它整个认不出来。
        case seratoHistory = "serato-history"
        /// Serato DJ 的遥控协议(`SeratoRemote`:按台推来的暂停、实际位置、歌名、文件):关掉后断开、撤掉发布,`holdSecs` 后退回历史库。
        case seratoRemote = "serato-remote"
        /// ytm-rs 的遥控接口(加载中、开播时刻、喜欢 / 模式 / 音量、视频封面里的 videoId,`YtmRsRemote`):关掉后断开,只走系统会话。
        case ytmRsRemote = "ytm-rs-remote"
        /// IINA 窗口里的进度滑块(开播、改速之后校准位置,`IINAPlayhead`):关掉后当成没授「辅助功能」权限,开播锚点按固定量补,
        /// 别的照锚点走。
        case iinaSlider = "iina-slider"
        /// VLC 菜单栏「播放」里随机、循环的勾和主窗口的播放列表(`VLCMenuControl`、`VLCPlaylist`):关掉后当成没授「辅助功能」权限,
        /// 两颗键不显示、待播退回同专辑预取。
        case vlcMenu = "vlc-menu"
    }

    private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "knockout")
    private static let state = OSAllocatedUnfairLock<Set<Leg>>(initialState: [])

    public static func isOut(_ leg: Leg) -> Bool {
        state.withLock { $0.contains(leg) }
    }

    public static func set(_ leg: Leg, out: Bool) {
        state.withLock { if out { $0.insert(leg) } else { $0.remove(leg) } }
        logger.notice("source knockout \(leg.rawValue, privacy: .public) \(out ? "off" : "back on", privacy: .public)")
    }

    /// 此刻关着的来源(按名字排),写进 `debug/state`。
    public static var knockedOut: [String] {
        state.withLock { $0.map(\.rawValue).sorted() }
    }
}
