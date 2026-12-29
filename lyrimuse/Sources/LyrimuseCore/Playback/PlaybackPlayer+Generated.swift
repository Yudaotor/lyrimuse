// 由 scripts/gen-players.py 从 shared/players.json 生成,请勿手改。
// 接一个新播放器:改那份 JSON → 跑 `python3 scripts/gen-players.py` → 补一张品牌图标。
// CI 跑 `--check` 对账,手改这里会红。
//
// 这个类型为什么是「用户显式选择」而不是运行时自动判定、.auto 为什么是那条原则的
// 例外、bundleIdentifier 为什么对 .auto 返回空字符串 —— 完整背景在 PlaybackPlayer.swift。

import Foundation

public enum PlaybackPlayer: String, CaseIterable, Identifiable, Codable, Hashable {
    /// 系统自带,走 AppleScript(JXA)直问 Music.app,因此要一份「自动化」权限;scrobbleLabel 同时是 mediaPlayerLabel 认不出来源时的兜底值。
    case appleMusic = "apple_music"
    /// 无 AppleScript 字典(核实过:无 .sdef、未开 NSAppleScriptEnabled),走 media-control;读数整秒下取整 + ±1~1.5s 抖动。随机 / 循环走它菜单栏「播放控制 → 播放模式」(QQMusicMenuControl),所以要辅助功能权限;失焦时播放 / 暂停、上一首、下一首也按这个菜单里的项(PlaybackMenuControl)。
    case qqMusic = "qq_music"
    /// 同 QQ 音乐:无 AppleScript 字典,走 media-control,整秒量化。失焦时三项播放控制走自身「控制」菜单(PlaybackMenuControl),需要辅助功能权限;「喜欢」也按同一菜单里的「喜欢歌曲」(NetEaseMenuControl)。不接失焦 seek,没有模式键。冷启动后一两秒内开播,它启动时那次延迟的清空会把在放的会话撤掉、声音照放,直到暂停或换歌才重新登记(02 章决策 96)。
    case netease = "netease_music"
    /// Mac Catalyst 应用,靠 MPNowPlayingInfoCenter 发布进 MediaRemote。processName 是 UTF-8 12 字节,内核 p_comm 上限 16 字节——再长两个汉字 pgrep -x 就会失效。「喜欢」按它菜单栏的「喜欢歌曲」、读播放条那颗心(KugouMenuControl),所以要辅助功能权限。iPad 版(com.kugou.kugou1002,可执行文件 kugou)、酷狗概念版(com.kugou.kgyouth,可执行文件 kgyouth)按它认(PlayerBundleAliases、KugouIPadNowPlaying、KugouLiteNowPlaying)。
    case kugou = "kugou_music"
    /// 原生 AppKit 的 App Store 版(带沙盒),没有 AppleScript 字典、没有 URL scheme,走 media-control。系统会话报歌名、歌手、专辑、时长和毫秒级位置,不带封面;播放中每 0.5~0.6 秒重发一次锚点,形态同 KKBOX(followsRepublishedAnchors)。暂停时 playbackRate 仍是 1,按 playing 判状态。失焦时三项播放控制走它自己的「播放控制」菜单(PlaybackMenuControl,「播放」「暂停」标题随状态变),要辅助功能权限。喜欢读它容器 cloud.db 里当前账号的「我喜欢听」,写按「编辑」菜单的收藏/取消收藏(KuwoFavoriteControl),没登录不显示。nativeLyricSource 填 kuwo:引擎先读它容器里当场落盘的 DocumentData/Lyric/「歌手 - 歌名 - rid.lrcx」,要完全磁盘访问。
    case kuwo = "kuwo_music"
    /// 酷我旗下的官网版(Flutter + mpv,不带沙盒),没有 AppleScript 字典、没有 URL scheme,走 media-control。系统会话报歌名、歌手(每个字后面夹着 U+200B,BodianPlayerInfo 清掉)、整秒时长、速率、位置和封面,不报专辑和媒体类型,queueIndex / totalQueueCount 恒为 1 / 10。位置是下取整的整秒,放着时每 0.49~0.60 秒重报一次,换成 BodianPlayhead 那块表。曲目 id 就是酷我的,引擎从它的历史库(database/songDB.db)取 id、专辑和封面,从 cache/lyric 读它落盘的歌词(nativeLyricSource 填 kuwo)。焦点被占时的播放控制、播放模式和喜欢按它播放条上的键(BodianControls),要辅助功能权限;喜欢的状态读它的库(BodianFavorite),登录了才有。processName 是中文,UTF-8 12 字节。
    case bodian = "bodian_music"
    /// Electron 应用,走 media-control。只在开播发一个 elapsed=0 锚点、播放中不再重发(实测 42 秒里 elapsedTime 恒 0、timestamp 冻在开播那一刻),位置全靠墙钟外推,所以归 cleanExtrapolated —— 这也正是它此前作为信任播放器走的那一档,内置化不改变位置行为。那个 0 锚点有概率被原样重发一次,由 zeroAnchorRepublishWindowSecs 的时间窗兜住。processName 是 UTF-8 12 字节,与酷狗同长,在内核 p_comm 16 字节上限内。「喜欢」读、按底部播放条那颗心,失焦时三项播放控制也按这条播放条上的键(SodaMusicControl),所以要辅助功能权限。
    case soda = "soda_music"
    /// Electron 应用,走 media-control,没有 AppleScript 字典、没有沙盒。播放中约每 1.06 秒重发一次锚点,位置精确到微秒、跟墙钟一致(实测 92 秒累计偏差 0.8 毫秒),归 cleanExtrapolated —— 跟它此前作为信任播放器走的是同一档,内置化不改变位置行为。开播先发一帧只有歌名的(歌手空、时长 0、rate 0),约半秒后才补齐,所以 artistArrivesLate;开播那个 0 锚点没见过原样重发。切歌时会先撤掉 Now Playing(多数 4~5 秒,刚开播一张专辑后的第一次切歌实测有过 19 秒),暂停着点开新列表加载时也撤,所以 dropsSessionBetweenTracks。歌手名取每首歌自己的 artist_roles,同一个歌手也时有时无括号里的译名(`Taylor Swift` / `Taylor Swift (泰勒絲)`、`周杰倫` / `周杰倫 (Jay Chou)`)。nativeLyricSource 填 kkbox:不是歌词源(接入走不通,见 kkboxlyrics.go 头注),是用它放歌时读它自己缓存里的那份歌词,享受同源加权。processName 5 字节。
    case kkbox = "kkbox"
    /// 街声大陆版(5.14.1,Apple Silicon 上跑的 iPhone / iPad 应用,没有 AppleScript 字典、带沙盒),走 media-control。系统会话只报歌名、歌手和封面:每首时长都是 0、专辑为空。容器里的歌曲缓存库(streetvoice_13.sqlite,换歌那一刻写入这一首)有曲目 id、整秒时长和上传者用户名,引擎按歌名 + 歌手认出这一首,补打卡时长、记曲目 id 和网页歌曲页,上传者登的歌词当本机歌词(nativeLyricSource 填 streetvoice,不是歌词源,见 streetvoicelyrics.go),所以要完全磁盘访问;没授权时打卡时长退回已采纳歌词的曲长(streetVoiceSessionDurationSecs)。锚点只在开播、暂停、恢复时发,Lyrimuse 发的跳转不回帧,归 cleanExtrapolated,位置由 App 的 StreetVoiceClock 算:换歌第一帧带着上一首的进度,开播帧早于真起点约 0.2 秒,约 0.5~0.57 秒后补发的 0 帧晚 0.2~0.4 秒,偶尔还有更晚的 0 帧(见过 +1.35、+3.8 秒)。暂停中收到暂停命令会放起来。退出时先报暂停再撤会话。processName 11 字节。
    case streetVoiceCN = "streetvoice_cn"
    /// 自己有 AppleScript 字典,曲目与播放位置都走它直问 Spotify.app(跟 Apple Music 同一条路);media-control 只负责回答「现在是谁在放」,以及 AppleScript 不可达时兜底。duration 那边是毫秒,Music.app 是秒。播客单集(spotify:episode:)当有声内容:脚本报单集名、节目名(在 album)和单集 id,本机缓存里有 Spotify 自己下载的同步文字稿时逐词显示,没有的只显示单集名、节目名、封面和进度;DJ 口播、有声书不当歌。
    case spotify = "spotify"
    /// CEF 桌面客户端(x86_64,在 Apple 芯片上走 Rosetta),走 media-control,没有 AppleScript 字典、没有沙盒。系统 Now Playing 里**没有 elapsedTime**:时间戳是这首真正出声(缓冲完)的时刻,暂停只翻 playing、playbackRate 恒为 1、时间戳不动,拖动进度什么都不报,media-control 的 seek 命令它也不响应。所以位置不取系统值,由 AmazonMusicPlayhead 按它自己的日志(开播 / 暂停 / 恢复 / 拖动 / 缓冲卡顿)重放,读不到日志时退回按开播时刻加暂停记时;换上去的是干净锚点,归 cleanExtrapolated。切歌不撤会话,开播的 0 锚点不重发,歌手不晚到。刚开播时偶尔先发一帧上一次会话的旧曲目(旧时间戳、playing 为真),约 3 秒后才换成真的。播客歌手、专辑为空、时长大于 0。多个歌手用 ` & ` 连,专辑名常带 ` [Explicit]`。nativeLyricSource 填 amazon:不是歌词源,是用它放歌时读它自己缓存里的那份歌词(逐行、毫秒,按 ASIN 认身份,见 amazonlibrary.go),享受同源加权。processName 12 字节。
    case amazonMusic = "amazon_music"
    /// YouTube Music 的原生客户端:Swift 外壳加一个隐藏的 WKWebView 跑 YouTube Music 网页版放歌,有 AppleScript 字典(`get player info` 回一段 JSON:曲目、时长、位置、播放状态、videoId),没有沙盒。系统 Now Playing 里它那份靠不住:播放中把会话交给 WebKit(那份只有时长和进度、歌名歌手是空的,bundle id 报成 com.apple.WebKit.GPU),自己只在暂停、加载的空档发一份只有歌名歌手的,所以连播换歌后常停在上一首,换歌加载时整个撤掉、放起来也不一定补回。曲目与位置因此整份换成 AppleScript 那份(KasetPlayerInfo),系统那边只用来认是不是它在放,一拍都没有它时它开着就直接问。位置是网页 video.currentTime 每 0.5 秒推一次的值,读到的只会比真值晚 0~0.5 秒、不会早,跟 QQ 音乐、网易云的整秒下取整同一类,归 noisyFloored。广告与开播缓冲时报在放、位置停在 0,曲尾偶尔卡住(报在放、位置不动),都按没在走算。署名是逐个艺人用 `, ` 连起来的,界面语言是中文时会把「、」「和」这类连接词也当成艺人;专辑一栏放歌单时填的是歌单名,不用。media-control 的播放、暂停、切歌、跳转它都响应,快进 15 秒不响应。nativeLyricSource 填 lyricfind:它放的是 YouTube Music 曲库,显示的是 YouTube Music 自己的歌词(这一源只收 LyricFind 那部分)。processName 5 字节。
    case kaset = "kaset"
    /// YouTube Music 的开源桌面客户端(原名 th-ch/youtube-music,安装包和 bundle id 仍叫 YouTube Music):Electron 外壳跑 YouTube Music 网页版,没有 AppleScript 字典、没有沙盒,走 media-control。系统会话由 Chromium 的媒体会话发:歌名、歌手、时长、封面齐全,歌曲版带专辑,MV 的专辑为空;锚点只在开播、暂停、恢复、跳转时发,播放中不刷新,跟 Arc、汽水音乐同一类,归 cleanExtrapolated。换歌时先撤掉会话约 0.9 秒,再发一份在放、速率 0、时长 0、歌手为空的占位,约半秒后才发速率 1、带歌手和时长的开播锚点,后一份才是起播点;占位那一帧按 artistArrivesLate 不采纳。开播锚点之后常在 0.5~0.8 秒内再发一份位置为 0 的,第一份才对得上出声(第二份晚约 0.8 秒),按 republishesZeroAnchor 不采信重发的那份。网页播放器音量为 0 或静音时不申请音频焦点,整段不出现在系统会话里;从静音恢复时会话从那一刻按 0 秒报起,直到下一次暂停或跳转才对上。播客单集歌手一栏报节目名、专辑为空,系统会话分不出来。media-control 的播放、暂停、切歌、跳转它都响应。启动时会自己跳到前台。另有一个默认关着的本机 HTTP 接口插件(api-server,端口 26538),用户打开后当第二条腿用(PearDesktopAPI):videoId、MV / 播客 / 广告判别、队列、循环档和音量。nativeLyricSource 填 lyricfind:放的是 YouTube Music 曲库。processName 13 字节。
    case pearDesktop = "pear_desktop"
    /// 仿 Winamp 的本地文件播放器,走 media-control,没有 AppleScript 字典、没有 URL scheme。1.x 的 App 文件名是 reAMP.app,2.x 是 Reamp.app,bundle id 和可执行文件名没变。系统会话里不报歌手和专辑:有歌手标签时标题是「歌手 - 歌名」,只有歌名时是歌名,没有标签时是带扩展名的文件名;App 侧按进程号找到它开着的当前文件读标签,读不到再按第一个「 - 」拆(PlayerTitleSplit)。nativeLyricSource 填 localfile:不是歌词源,是正在放的文件同目录同名的 .lrc(localfilelyrics.go)。时长只报整数秒。开播、自动连播、跳转的锚点对真实出声在 0.01 秒以内,归 cleanExtrapolated。暂停那一拍先报旧锚点、约 1 秒后才补上停住的位置,恢复那一拍先报进度 0 的锚点,暂停时 playbackRate 仍是 1。processName 5 字节。
    case reamp = "reamp"
    /// 开源的 Electron 播放器(lx-music-desktop),走 media-control,没有 AppleScript 字典、没有沙盒。系统会话由网页的 MediaSession 填:歌名、歌手、专辑、封面齐全,进度在开播、恢复、跳转时按音频元素的 currentTime 写一次(带播放速度),之后不重发。换歌先发一帧新歌名、时长 0、不在放,约 0.6 秒后才补上时长和在放;上一首偶尔先发一帧新歌名配上一首的时长和位置。自然连播时先把会话撤掉约 0.5 秒,系统会落回别家暂停着的会话,所以 dropsSessionBetweenTracks。暂停那一拍报的是系统按上一个锚点外推的值,比停住的位置多出暂停事件那几十毫秒。nativeLyricSource 填 lxmusic:不是歌词源,是洛雪放过的歌它自己存下的原版歌词(按平台曲目 id,lxmusic.go)。按客户端单问时它报的 bundle id 是 Electron(ad-hoc 签名的标识),系统当选的那份是 cn.toside.music.desktop。processName 16 字节。
    case lxMusic = "lx_music"
    /// Coppertino 出的本地音乐播放器,有 AppleScript 字典(Vox.sdef:歌名、歌手、专辑、专辑歌手、当前文件地址 trackUrl、位置、总时长、播放状态、音量、循环),带沙盒。免费版只放本地文件,电台和在线来源要会员。系统 Now Playing 里它那份字段不全:歌手和专辑拼成一栏「歌手 — 专辑」、专辑那栏空着,播放中不报位置和时长,只在暂停时报一次;恢复时报在放、速率却是 0。曲目与位置因此整份换成 AppleScript 那份(VoxPlayerInfo),系统那边只用来认是不是它在放。AppleScript 的位置跟真实出声差几毫秒,总时长只到整秒,精确时长按 trackUrl 读文件。没写标签的文件,歌名报成全小写、带扩展名的文件名。nativeLyricSource 填 localfile:正在放的文件同目录同名的 .lrc 与内嵌歌词(localfilelyrics.go)。processName 3 字节。
    case vox = "vox"
    /// DigiPine 出的本地音乐播放器(Mac App Store 版,带沙盒),没有 AppleScript 字典,走 media-control。系统会话里歌手和专辑拼成一栏「歌手∙专辑」(U+2219,两边不空格)、专辑那栏空着;只有歌名时歌手一栏填的也是歌名,没写标签时歌名是带扩展名的文件名、歌手是一个空格。App 侧按进程号在它开着的音频文件里找标签对得上的那个,换回歌手、专辑和精确时长,找不到再拆这一栏(PinePlayerInfo)。位置锚点只到整秒(下取整),开播连发两份 0 秒锚点、后一份才是真起播点;位置换成 PinePlayhead 那块表:跳转、恢复之后按界面进度条跳秒的时刻补回小数(要辅助功能权限),读不到时按暂停前的位置接上或补半秒,所以归 precise。nativeLyricSource 填 localfile:正在放的文件同目录同名的 .lrc 与内嵌歌词(localfilelyrics.go)。processName 11 字节。
    case pinePlayer = "pine_player"
    /// foobar2000 的 Mac 版,本地音乐播放器,不带沙盒,没有 AppleScript 字典、没有 URL scheme,走 media-control。系统会话字段齐全:歌名、歌手、专辑分开报,时长精确到毫秒,没写标签时歌名是不带扩展名的文件名、歌手和专辑不报;GBK / Big5 标签照 Latin-1 读成乱码。锚点只在开播、暂停、恢复、跳转、换歌时发,跟真实出声差 0.02~0.06 秒,归 precise。文件有封面时开播先报它自己的光盘占位图(KnownPlaceholderArtwork),约 0.5 秒后换上真封面,同时把开播锚点重报一遍(位置 0 或零点几秒、时刻换成那一刻),这一份晚了约半秒,第一份才准,所以 republishesZeroAnchor 为 true,不为 0 的那种另按 MediaControlClient.isFoobarArtworkRepublish 认。列表放完、停住时整个撤掉会话。App 侧按进程号找它开着的当前文件(PlayerOpenFile),没写标签时按不带扩展名的文件名拆歌手歌名;随机、循环读写菜单 Playback › Order 的勾(FoobarMenuControl),音量读写窗口里的滑块(FoobarVolume),焦点被别的 App 占着时按 Playback 菜单的 Pause / Next / Previous,都要辅助功能权限;播放列表由 App 代读给预解析(FoobarPlaylist)。nativeLyricSource 填 localfile:正在放的文件同目录同名的 .lrc 与内嵌歌词(localfilelyrics.go)。processName 10 字节。iPad 版(com.foobar2000.mobile,iPhone / iPad 应用,可执行文件同名)按它认:会话字段和锚点一样,菜单、滑块、播放列表文件不是它的,放的文件在它自己的容器里、不读(FoobarMobileNowPlaying)。
    case foobar2000 = "foobar2000"
    /// Swinsian 的本地音乐播放器(官网 / Homebrew 分发,不带沙盒),有 AppleScript 字典。系统会话报歌名、歌手、专辑、带小数的时长和微秒级锚点;开播、暂停、恢复、换到元数据不同的一首、系统远程指令跳转都重发,锚点准。不重发的三种:播放中经脚本(可能也包括界面进度条)跳转、元数据完全相同的下一首、单曲循环第二次起的绕回,系统那份会一直往下推。它另发三条分布式通知 com.swinsian.Swinsian-Track-Playing / -Track-Paused / -Track-Stopped,userInfo 带精确的 currentTime、文件路径和封面缓存路径,开播、恢复、暂停、换曲、每次循环绕回都发,跳转不发。脚本的 player position 是下取整的整秒。没写标签的文件歌名报成文件名去扩展名、歌手和专辑空。processName 8 字节。
    case swinsian = "swinsian"
    /// Plex 的音乐播放器(官网 / Homebrew 分发),播放 Plex Media Server 上的曲库,歌不在本机文件里。桌面版 4.13 是 Electron,4.50 起换成 Tauri;两版的 bundle id 都是 tv.plex.plexamp,系统会话由主进程报。字段:歌名、歌手、专辑、时长、封面(jpeg)、微秒级锚点;开播、跳转、暂停、恢复、换歌各发一条,播放中不重发,换歌时不撤会话。锚点比真实出声早 0.09~0.17 秒,暂停那条比实际停下处少约 0.3 秒、恢复时补回。系统远程跳转指令生效。没有 AppleScript 字典;它在 32500 端口开着 Plex 播放器接口(不要令牌),时间线约每秒更新一次。processName 7 字节。
    case plexamp = "plexamp"
    /// 开源的多音源播放器,本地文件与插件音源共用系统媒体会话。曲目信息、封面、状态和进度走 media-control,播放、暂停、上下首和跳转响应系统命令;位置沿用 cleanExtrapolated,开始出声那一刻报的锚点按它的混音缓冲和设备延迟往后挪(MyGoSessionAnchor)。失焦时通过自身主菜单的播放/暂停、下一首、上一首控制(PlaybackMenuControl),需要辅助功能权限,不接失焦跳转。菜单标题不报告随机或循环状态,不提供这两项扩展控制;本机曲目的喜欢读写它的本地库(MyGoFavoriteControl,按「控制」菜单的喜欢/取消喜欢切换),插件音源的曲目不显示喜欢;系统会话不报当前音源和歌曲 id。放本机文件时 App 按进程号找它开着的当前文件(PlayerOpenFile,插件音源在缓存目录里的不算),没写标签时按不带扩展名的文件名拆歌手歌名;nativeLyricSource 填 localfile:正在放的文件同目录同名的 .lrc 与内嵌歌词(它自己显示的也是这一份)。插件流的系统会话不报时长,按它界面进度条的最大值补(durationFromProgressBar,换歌后进度条会停在上一首、界面会整个停住,这两种不认)。
    case mygoMusic = "mygo_music"
    /// Audirvana 的本地与流媒体播放器(官网分发,新版要登录 Audirvana 账号;订阅版 Studio、买断版 Origin、用授权码激活的旧版 3.5 脚本字典逐字相同,三个都认,读数都记在 Studio 这个 bundle id 名下,另两个的进程名在 otherProcessNames),不往系统 Now Playing 报,曲目、状态、位置全靠 AppleScript 字典(Audirvana.sdef):歌名、歌手、专辑、整秒时长、当前地址、播放状态和带小数的位置,位置跟真实出声差 0.01~0.03 秒,开播、恢复、跳转、自动连播都量过。系统那边没人在放时直接问它(MediaControlClient.preferringPlayingAudirvana),播放控制也发它自己的脚本。把 event types reported 设成 TrackChanged 后它发分布式通知 com.audirvana.audirvana-plus.playerStatus(开播、恢复、暂停、换歌、放完停住),只当提前读一次的信号:换歌那一条报的状态可能是 Paused,播放中跳转、按上一首回到开头都不发。当前地址的斜杠也被百分号编码(file://%2FUsers%2F…)。随机、循环(三档:不循环 / 列表 / 单曲)和音量脚本里没有,读写它主窗口播放条上的控件(AudirvanaControls),要辅助功能权限;循环档只认控件描述,它的值不跟档位走。没写标签的文件歌名是去掉扩展名的文件名、歌手和专辑空。nativeLyricSource 填 localfile:当前文件同目录同名的 .lrc 与内嵌歌词。processName、Origin 的进程名都是 16 字节,3.5 的进程名是 Audirvana。
    case audirvana = "audirvana"
    /// Cog(losnoco/Cog,开源、带沙盒的本地文件播放器,官网与 GitHub 分发)。往系统 Now Playing 报歌名、歌手、专辑、封面、时长和进度,不报速率(暂停着也是 1,在不在放只认 playing);没写标签的文件歌名是带扩展名的文件名。自动连播、跳转的锚点准(差 0.03~0.1 秒);恢复那份的进度是暂停那一刻 0.2 秒定时器的旧值,比实际接着放的位置少约 0.33 秒;点播(上一首、下一首、停止后再播)的锚点比出声晚 0~0.5 秒;冷启动连发两份 0 秒锚点,第一份早、第二份晚。位置换成按它主窗口进度条对时的那块表(CogPlayhead,进度条的值就是它听到的位置,每 0.2 秒刷新一次)。播放中每放够 10 秒重发一次锚点。按停止会撤掉系统会话。脚本字典只有曲目字段和播放控制,没有位置、状态、音量,不用它;当前文件按它开着的那个认(PlayerOpenFile),nativeLyricSource 填 localfile;播放列表、插队列表和随机顺序在容器里的 CoreData 库,引擎只读它做预解析,要完全磁盘访问。
    case cog = "cog"
    /// 微信读书的 iPad 版(Apple 芯片的 Mac 上从 App Store 装,Wrapper 包),没有 AppleScript 字典,走 media-control。听书时系统会话的歌名是这一集(AI 朗读是章节名,真人有声书是「16 雪国 第16集」这类集名),专辑是书名,歌手一栏装的是正在念的那一小段原文(AI 朗读按标点切、每段十几个字;真人有声书是自动生成的字幕,带错字),每换一段就带着新锚点重发一次,锚点就是这段的起点(真人有声书按 0.25 秒取整),按 subtitlesInArtist 收成字幕、不进身份。没有作者一栏。时长是这一集的,锚点在每段开头刷新,属 cleanExtrapolated。整段是有声内容,不记收听、不搜歌词。media-control 的播放、暂停它都响应,跳转不理;上一首 / 下一首是后退 / 快进约 15 秒、不换集。窗口最小化、被挡住时照样往系统会话里推字幕。processName 6 字节。
    case weread = "weread"
    /// Serato 的 DJ 软件(官网分发,要登录 Serato 账号;Lite 免费,不接控制器时是练习模式),Qt 自绘界面:不往系统 Now Playing 报(主程序没链 MediaPlayer,只有内嵌的 QtWebEngine 链着,那是网页媒体用的),没有脚本字典,辅助功能树里只有窗口和应用菜单,后台点击、按键都不收。主数据源是它的遥控协议(Serato Remote,SeratoRemote):Lyrimuse 在它开着时本机发布 _SeratoIOSRemote._tcp、只听回环,Serato 自己连上来,认证配对后按台推歌名、歌手、文件路径和播放头(位置、倍率),暂停、拖波形、按 cue、重新载入都跟得上;连不上、断开超过 5 秒退回读历史库 ~/Library/Application Support/Serato/Library/master.sqlite(WAL):当前场次是 history_session 里 end_time = -1 的那条,每台(history_entry.deck)取 start_time 最新的一条,played = 1(推子推上去才置)且 end_time 没写的算在台上,几台都在台上时认最后上台的那台(SeratoPlayerInfo)。历史库里没有位置、没有暂停,退路上位置从上台那一刻按 1 倍速自己计时:DJ 从 cue 点起播、变速都会让它跟真实位置差开,按同一首的歌词偏移纠。系统那边没人在放时才读它(MediaControlClient.preferringSerato);播放控制没有通路,一律不发(媒体键会落到别的播放器上),跳转同样不动。nativeLyricSource 填 localfile:history_entry.portable_id 是去掉开头斜杠的文件路径,同目录同名 .lrc 与内嵌歌词、封面都按它读。待播预取读同一个库里的 Prepare 面板(seratoqueue.go)。Pro 跟 Lite 是同一个 bundle id,processName 是 Lite 的,Pro 的进程名在 otherProcessNames,都是 13~14 字节。Lite、Pro 能同开:两个都连遥控、各推各的台,按连接各存一份台面、挑屏上那一份,配对时按连接端口认出是哪一个;运行日志按进程各读最新一份。Pro 没接 Serato 硬件时没有 MIDI 页,MIDI 学习也走不通。
    case seratoDJ = "serato_dj"
    /// IINA(iina/iina,开源、不带沙盒的 mpv 播放器,官网与 GitHub 分发,Homebrew cask 同一份),主要放视频,也放本地音频。往系统 Now Playing 报歌名、歌手、专辑、时长、带小数的位置和速率(暂停报 0、倍速照报),另带媒体类型:音频报 Audio,视频报 Video,视频只报标题(有标题标签用标签,否则是带扩展名的文件名)、不报歌手专辑。没写标签的音频歌名是带扩展名的文件名、歌手和专辑是空串。锚点只在开播、暂停、恢复、跳转、改速和曲目信息变化时发,取的是它界面定时器缓存的位置:暂停、恢复、跳转准(差 0.02 秒内),开播那份比出声晚 0.13~0.8 秒、每次不同,之后常把同一个位置原样再报一次(republishesZeroAnchor),改速那一拍可能差约 0.3 秒。换文件时先发一帧过渡:类型 Video、标题是上一首的或去掉扩展名的路径、位置和时长还是上一首的,约 0.55 秒后才是新的一份,这一帧按在加载留住上一首(IINAPlayerInfo)。视频一律不当歌。位置按它窗口进度条(值是百分比,音乐模式下每 0.1 秒刷新)校准开播、改速那一拍(IINAPlayhead),要辅助功能权限;读不到时开播锚点补固定一截。脚本接口没有(没有 sdef;mpv 的 IPC 默认关),菜单项在它不在前台时都灰着、按不动,但勾和标题读得到。焦点被别的 App 占着时播放 / 暂停、上一首、下一首按音乐模式窗口里的键,只开着视频窗口时按不到、三键画灰;循环读「回放」菜单两项的勾、写按音乐模式窗口的循环键(IINAControls)。当前文件按它开着的那个认(PlayerOpenFile),标签里存了几份值时它用「;」连成一串报,几份一样的收成一份(IINAPlayerInfo);nativeLyricSource 填 localfile。播放列表只在内存里,待播预解析读菜单栏「播放列表」子菜单(IINAPlaylist),问不到退回同专辑预取。processName 4 字节。
    case iina = "iina"
    /// 开源的私人音乐播放器(Electron,桌面版与网页版同源),走 media-control,没有 AppleScript 字典、没有沙盒;URL scheme anylisten:// 只把地址转给界面,没有播放指令。系统当选的那份会话报它真实的 bundle id(cn.toside.anylisten.desktop),全部会话列表里那份报成 Electron,按 bundle id 单问回 null,登记进 NowPlayingClientsProbe.genericClientApps 按进程认回。歌名、歌手、专辑、时长齐全,elapsedTime 是音频元素的小数秒,归 cleanExtrapolated。锚点在开播、暂停、恢复、跳转时发;更新曲目信息时(封面补到、标题栏歌词换句)也带着当前位置重发,跳转后约 3 秒还会补一份位置不变、只换时间戳的,按陈旧重发丢掉。换歌(手动、自然连播、启动时自动续播)先撤会话约 0.5 秒,再一拍报齐新歌,开播锚点比出声晚约 0.45~0.52 秒;暂停那一份报的是真实停住的位置(差 0.05 秒内),晚的那一截由锚点滞后学习补、补上的跟着开播锚点保持。恢复、跳转的锚点准(差 0.03~0.08 秒)。暂停中跳转不发新锚点、也不自己开播,恢复那一拍才报新位置;暂停中按下一首换歌但不开播。media-control 的播放、暂停、跳转、上下首都接。放过的歌它把取到的歌词(原文、译文、音译、逐字)存进 AnyListenDatas/anylisten.data.db 的 lyric 表,用它放歌时引擎只读那一份(anylistenlyrics.go)。放本机文件时它不让系统开着这个文件(音频经内嵌网页按 file:// 分段读),App 按它库里的播放队列认出这一条、把 meta.filePath 写进播放状态 local_file(App 没报时引擎自己读这份队列兜底),文件旁的 .lrc、文件里的歌词按本地文件那套读,这时不读 lyric 表;待播预解析同样读这份队列(稍后播放在前,跟它的播放顺序设置走,anylistenqueue.go)。没有脚本接口:焦点被别的 App 占着时的播放 / 暂停、上下首,收藏和播放顺序都按它网页播放条上的键(AnyListenControls,要辅助功能权限);播放顺序、音量、倍速读它的 config.json,喜欢读库。processName 10 字节,pgrep -x 命中。它设置里的「标题栏歌词」(player.isShowMediaSessionLyric,默认关)打开后会把 Now Playing 的 title 换成歌词行、artist 换成歌名,这边认不出这首歌。
    case anyListen = "any_listen"
    /// VLC media player(VideoLAN,开源、不带沙盒,官网与 Homebrew cask 分发),放视频、音频和网络流。往系统 Now Playing 报歌名、歌手、专辑、整秒时长、速率和位置,不报媒体类型;位置是下取整的整秒,放着时每 0.56~1.7 秒整份重报一次(每次换一个 contentItemIdentifier),暂停不发新锚点、暂停时速率仍报 1。位置换成 VLCPlayhead 那块表:每份整秒读数把起点夹进一秒宽的区间,逐份取交集收窄。没写标签的文件歌名是带扩展名的文件名、歌手专辑空,App 按开着的文件拆「歌手 - 歌名」(PlayerOpenFile)。随机、两种循环读写它菜单栏「播放」里三项的勾(VLCMenuControl),播放列表由 App 读它主窗口那张表交给预解析(VLCPlaylist):都要辅助功能权限,needsAccessibilityPermission 却是 false,已授权才有、没授权不显示、不弹框。processName 3 字节。
    case vlc = "vlc"
    /// macOS 自带的「播客」(Mac Catalyst,带沙盒,没有 AppleScript 字典),走 media-control。系统会话的歌名是单集名、歌手是节目名、专辑是按界面语言写的发布日期(「2026年7月8日」),媒体类型报 MRMediaRemoteMediaTypePodcast,uniqueIdentifier 是单集的商店 id;换单集先发一帧「正在加载…」占位(歌手空、没有时长)。放的是播客单集,不当歌:本机缓存里有「播客」自己下载的文字稿(逐词 TTML)的单集当有声内容,显示文字稿、逐词高亮(引擎读,要完全磁盘访问,见 applepodcaststranscript.go、ApplePodcastTranscripts);没有的整个当没在放音乐(MediaControlClient.playerContentNotMusic)。两种都不搜歌词、不记收听、不推 Discord。锚点带小数、倍速照报(0.8~2 倍),暂停后 0.07～0.16 秒补一份带位置的锚点;下一首 / 上一首是前进 30 秒 / 后退 15 秒、不换集。processName 8 字节。
    case applePodcasts = "apple_podcasts"
    /// YouTube Music 的原生桌面客户端(Rust、egui 界面,GitHub 发行、ad-hoc 签名,没有 AppleScript 字典、没有沙盒),走 media-control。系统会话报歌名、歌手、时长、封面,歌曲版带专辑;锚点只在开播、暂停、恢复、跳转时发,播放中只在偏差过 1 秒时重发,归 cleanExtrapolated。换歌不撤会话,先报新歌名(在放、没有位置),约半秒后才发 0 秒锚点,紧接着常原样重发一次 0 秒锚点。它自带一个默认关着的本机遥控接口(WebSocket,127.0.0.1:26540,在它「设置 › 连接 › Stream Deck」里开),开着时 YtmRsRemote 当第二条腿:报在放 / 加载中、整秒位置(用来校准系统锚点)、随机 / 循环 / 喜欢 / 音量(都可写),视频封面地址里带 videoId;没有跳转和倍速命令。nativeLyricSource 填 ytmrs:不是歌词源,是用它放、认得出 videoId 时读它给下载过的歌存在本机的那份歌词(lyrics/<videoId>.json,见 ytmrslyrics.go),享受同源加权。
    case ytmRs = "ytm_rs"
    /// Spotube 6(Kotlin Compose,开源、ad-hoc 签名、不带沙盒),桌面版经 VLC 放音:放本机文件,也按用户装的插件放在线曲目。没有脚本接口,只有系统会话:换歌先整份换歌名歌手专辑时长、约 0.5 秒后补一份带进度的锚点,之后整首不再重报;恢复、拖进度各发一份新锚点。播放队列读它存在本机的 spotube_audio_player_queue.preferences_pb(引擎 spotubequeue.go)。5.x(Flutter,oss.krtirtho.spotube)和每夜构建按别名认,5.x 换歌时歌名都跟着换,不套 6.x 的纠正,队列读它本机库里的 audio_player_state_table。
    case spotube = "spotube"
    /// 不是一个具体 App——把「谁在报 Now Playing」交给系统仲裁。bundleID 空字符串是刻意的,调用方据此 no-op 掉需要具体 App 的联动。
    case auto = "auto"

    public var id: Self { self }

    /// 对应的 App bundle id。`.auto` 是空字符串 —— 它没有唯一目标,调用方据此
    /// 自然地 no-op 掉「打开 Lyrimuse 时唤起播放器」这类需要具体 App 才成立的联动。
    public var bundleIdentifier: String {
        switch self {
        case .appleMusic: return "com.apple.Music"
        case .qqMusic: return "com.tencent.QQMusicMac"
        case .netease: return "com.netease.163music"
        case .kugou: return "com.kugou.mac.Music"
        case .kuwo: return "com.wenyu.kwplayermac"
        case .bodian: return "cn.wenyu.bodian.bodianPc"
        case .soda: return "com.soda.music"
        case .kkbox: return "com.kkbox.electron-app"
        case .streetVoiceCN: return "streetvoice.streetvoice.streetvoicecn"
        case .spotify: return "com.spotify.client"
        case .amazonMusic: return "com.amazon.music"
        case .kaset: return "com.sertacozercan.Kaset"
        case .pearDesktop: return "com.github.th-ch.youtube-music"
        case .reamp: return "ru.alexfreud.ReAmp"
        case .lxMusic: return "cn.toside.music.desktop"
        case .vox: return "com.coppertino.Vox"
        case .pinePlayer: return "com.digipine.pineplayer"
        case .foobar2000: return "com.foobar2000.mac"
        case .swinsian: return "com.swinsian.Swinsian"
        case .plexamp: return "tv.plex.plexamp"
        case .mygoMusic: return "dev.egoist.music"
        case .audirvana: return "com.audirvana.Audirvana-Studio"
        case .cog: return "org.cogx.cog"
        case .weread: return "com.tencent.weread"
        case .seratoDJ: return "com.serato.seratodj"
        case .iina: return "com.colliderli.iina"
        case .anyListen: return "cn.toside.anylisten.desktop"
        case .vlc: return "org.videolan.vlc"
        case .applePodcasts: return "com.apple.podcasts"
        case .ytmRs: return "io.github.grapedjuice.ytm-rs"
        case .spotube: return "org.spotube.spotube"
        case .auto: return ""
        }
    }

    /// 这个播放器自家的歌词源(同源加权)。Go 侧 playerNativeLyricSources 同源。
    public var nativeLyricSource: String? {
        switch self {
        case .appleMusic: return "applemusic"
        case .qqMusic: return "qq"
        case .netease: return "netease"
        case .kugou: return "kugou"
        case .kuwo: return "kuwo"
        case .bodian: return "kuwo"
        case .soda: return "soda"
        case .kkbox: return "kkbox"
        case .streetVoiceCN: return "streetvoice"
        case .amazonMusic: return "amazon"
        case .kaset: return "lyricfind"
        case .pearDesktop: return "lyricfind"
        case .reamp: return "localfile"
        case .lxMusic: return "lxmusic"
        case .vox: return "localfile"
        case .pinePlayer: return "localfile"
        case .foobar2000: return "localfile"
        case .swinsian: return "localfile"
        case .mygoMusic: return "localfile"
        case .audirvana: return "localfile"
        case .cog: return "localfile"
        case .seratoDJ: return "localfile"
        case .iina: return "localfile"
        case .anyListen: return "anylisten"
        case .vlc: return "localfile"
        case .ytmRs: return "ytmrs"
        case .spotube: return "localfile"
        default: return nil
        }
    }

    /// 位置读数画像的标识(precise / cleanExtrapolated / noisyFloored)。
    /// 映射成 `LocalPlaybackSource.PositionSourceTier` 在那边做 —— 那个枚举连同
    /// 每一档的实测依据都属于伺服逻辑,不该跟着这张表走。
    public var positionTierID: String? {
        switch self {
        case .appleMusic: return "precise"
        case .qqMusic: return "noisyFloored"
        case .netease: return "noisyFloored"
        case .kugou: return "cleanExtrapolated"
        case .kuwo: return "cleanExtrapolated"
        case .bodian: return "precise"
        case .soda: return "cleanExtrapolated"
        case .kkbox: return "cleanExtrapolated"
        case .streetVoiceCN: return "cleanExtrapolated"
        case .spotify: return "precise"
        case .amazonMusic: return "cleanExtrapolated"
        case .kaset: return "noisyFloored"
        case .pearDesktop: return "cleanExtrapolated"
        case .reamp: return "cleanExtrapolated"
        case .lxMusic: return "cleanExtrapolated"
        case .vox: return "precise"
        case .pinePlayer: return "precise"
        case .foobar2000: return "precise"
        case .swinsian: return "precise"
        case .plexamp: return "precise"
        case .mygoMusic: return "cleanExtrapolated"
        case .audirvana: return "precise"
        case .cog: return "precise"
        case .weread: return "cleanExtrapolated"
        case .seratoDJ: return "precise"
        case .iina: return "precise"
        case .anyListen: return "cleanExtrapolated"
        case .vlc: return "precise"
        case .applePodcasts: return "precise"
        case .ytmRs: return "cleanExtrapolated"
        case .spotube: return "cleanExtrapolated"
        default: return nil
        }
    }

    /// 向这个播放器发 Apple Event 要不要 macOS 的「自动化」权限。
    /// = 它有 AppleScript 字典、且本仓真的在用(读播放头 / 播放控制 / 取图床地址)。
    /// 只覆盖 Lyrimuse 自己这一份身份;引擎不向播放器发 Apple Event(预解析那几样由 App 代跑)。
    /// 消费点见 `Set<PlaybackPlayer>.playersNeedingAutomation`。
    public var needsAutomationPermission: Bool {
        switch self {
        case .appleMusic: return true
        case .spotify: return true
        case .kaset: return true
        case .vox: return true
        case .swinsian: return true
        case .audirvana: return true
        case .vlc: return true
        default: return false
        }
    }

    /// 引擎读这个播放器的客户端文件(歌词缓存 / 播放队列)要不要「完全磁盘访问」。
    /// = 那些文件在 `~/Library/Containers/` 下;引擎侧有测试按真实路径对账。
    /// 消费点见 `Set<PlaybackPlayer>.playersNeedingFullDiskAccess`。
    public var needsFullDiskAccess: Bool {
        switch self {
        case .qqMusic: return true
        case .netease: return true
        case .kugou: return true
        case .kuwo: return true
        case .soda: return true
        case .streetVoiceCN: return true
        case .vox: return true
        case .cog: return true
        case .applePodcasts: return true
        default: return false
        }
    }

    /// Lyrimuse 要不要「辅助功能」权限来读这个播放器的界面(读的是 App,不是引擎)。
    /// = 本仓真的在读它的辅助功能树。消费点见 `Set<PlaybackPlayer>.playersNeedingAccessibility`。
    public var needsAccessibilityPermission: Bool {
        switch self {
        case .qqMusic: return true
        case .netease: return true
        case .kugou: return true
        case .kuwo: return true
        case .bodian: return true
        case .soda: return true
        case .amazonMusic: return true
        case .reamp: return true
        case .pinePlayer: return true
        case .foobar2000: return true
        case .mygoMusic: return true
        case .audirvana: return true
        case .cog: return true
        case .iina: return true
        case .anyListen: return true
        default: return false
        }
    }

    /// 开播那个 `elapsed == 0` 的锚点会不会被这个播放器原样重发一次。
    /// 只有**实测见过**的播放器为 true:真起播点是连发里的哪一个,各家相反
    /// (汽水音乐/网易云是第一个,Apple Music 是最后一个),判反 = 整首歌恒定偏移。
    /// 判定本身在 `MediaControlClient.isStaleAnchorRepublish`。
    public var republishesZeroAnchor: Bool {
        switch self {
        case .netease: return true
        case .soda: return true
        case .spotify: return true
        case .pearDesktop: return true
        case .foobar2000: return true
        case .iina: return true
        case .vlc: return true
        case .ytmRs: return true
        default: return false
        }
    }

    /// 这个播放器报的 `playing:false` 不可信、要按 `playbackRate > 0` 判在不在播。
    /// 只有**实测见过**的播放器为 true。判定本身在 `MediaControlClient.effectivePlaying`。
    public var playingFromRate: Bool {
        switch self {
        case .kugou: return true
        default: return false
        }
    }

    /// 开播先发一帧只有歌名、歌手还空着的,过一会儿才补齐。只有**实测见过**的播放器为 true。
    /// 那一帧当作还没准备好,判定在 `TrustedPlayers.notASong`。
    public var artistArrivesLate: Bool {
        switch self {
        case .kkbox: return true
        case .pearDesktop: return true
        default: return false
        }
    }

    /// 歌手空、时长 > 0、在放的快照是非歌曲内容(播客单集)。只有**实测见过**的播放器为 true。
    /// 判定在 `TrustedPlayers.artistlessContent`;Go 侧 playerArtistlessNotMusic 同源(歌词解析入口用)。
    public var artistlessNotMusic: Bool {
        switch self {
        case .kkbox: return true
        case .amazonMusic: return true
        default: return false
        }
    }

    /// 系统会话的歌手栏装的是正在念的那句字幕(听书)。只有**实测见过**的播放器为 true。
    /// 字幕收集和身份见 `PlayerSubtitles`;Go 侧 playerSubtitlesInArtist 同源(换集时不搜歌词)。
    public var subtitlesInArtist: Bool {
        switch self {
        case .weread: return true
        default: return false
        }
    }

    /// 外部的跳转指令它不响应。只有**实测见过**的播放器为 true。进度条只显示不能拖,
    /// 见 `LocalPlaybackSource.acceptsSeek`。
    public var ignoresSeekCommand: Bool {
        switch self {
        case .amazonMusic: return true
        case .weread: return true
        case .seratoDJ: return true
        default: return false
        }
    }

    /// 系统会话在放却不报时长时,从它界面上的进度条补时长。只有**实测见过**的播放器为 true。
    /// 读取和闸在 `ProgressBarDuration`,接线在 `MediaControlClient.progressBarFilled`。
    public var durationFromProgressBar: Bool {
        switch self {
        case .mygoMusic: return true
        default: return false
        }
    }

    /// 切歌时先撤掉 Now Playing、隔几秒才发下一首。只有**实测见过**的播放器为 true。
    /// 判定在 `PlayerGapHold`。
    public var dropsSessionBetweenTracks: Bool {
        switch self {
        case .kkbox: return true
        case .pearDesktop: return true
        case .lxMusic: return true
        case .anyListen: return true
        default: return false
        }
    }

    /// 在放的时候会把 Now Playing 撤掉、声音照放,直到暂停或换歌才重新登记。只有**实测见过**的播放器为 true。
    /// 判定在 `PlayerGapHold.shouldHoldWhileOutputting`。
    public var dropsSessionWhilePlaying: Bool {
        switch self {
        case .netease: return true
        default: return false
        }
    }

    /// 这个 bundle id 属于哪个内置播放器 —— 认不出来(第三方 / 信任列表里的 App /
    /// 空值)返回 nil。`.auto` 永远不会被返回:它不对应任何 App。
    public static func builtin(forBundleID bundleID: String?) -> PlaybackPlayer? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        return allCases.first { $0 != .auto && $0.bundleIdentifier == bundleID }
    }
}

extension TrustedPlayers {
    /// 「媒体进程 bundle id → 宿主 App bundle id」:Safari 报 Now Playing 用的是 WebKit GPU 进程,
    /// 查信任列表之前先换回宿主(判法见 `mediaProxyOwner(of:)`)。Go 侧 mediaProxyOwners 同源。
    public static let mediaProxyOwners: [String: String] = [
        "com.apple.WebKit.GPU": "com.apple.Safari",
    ]
}

extension BrowserWebApp {
    /// 「Chromium 网页应用的应用 id → 网页平台 id」:只有登记在这里的网页应用默认就认(拆法见 `parse(_:)`)。
    /// Go 侧 browserWebAppPlatforms 同源。
    public static let platformByAppID: [String: String] = [
        "cinhimbnkkaeohfgghhklpknlkffjgod": "youtubeMusic",
        "pjibgclleladliembfgfagdaldikeohf": "spotifyWeb",
    ]
}
