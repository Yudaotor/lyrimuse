import LyrimuseCore
import Foundation

// lyrimuse-selftest 的入口:只放「注册表 + 参数 + 汇总」。断言本身按领域放在同目录的
// XxxTests.swift 里,每个文件一个 runXxxTests(),由下面的 groups 表调用;断言函数与
// 计数器在 Harness.swift。默认各组各起一个子进程同时跑,输出按表里的顺序打出(见 runInParallel)。
//
// 加断言:
//   - 已有领域 → 写进对应文件的 runXxxTests() 函数体里(顺序执行,失败只计数不中断),
//     用 `// ---- 小节标题 ----` 分节,跟原来一样。
//   - 新领域   → 新建 XxxTests.swift(平铺在本目录,别建子目录:好几条守卫靠 #filePath 往上数
//     目录层数定位仓库文件),写 func runXxxTests() { … },再在 groups 里加一行。
//     忘了加会被下面的「注册表守卫」当场 FAIL:它扫本目录所有 run…Tests() 定义,逐个核对
//     本文件有没有引用。
//   - 本文件不放断言:放在这里的断言不属于任何一组,--filter 选不到、汇总里也没它的名字。
//
// 用法:
//   lyrimuse-selftest                    全部组,每条断言一行 ok/FAIL
//   lyrimuse-selftest --filter lastfm    只跑组名含 lastfm 的组(可重复给多个;不区分大小写)
//   lyrimuse-selftest --quiet            不打 ok 行,只留 FAIL + 每组一行汇总
//   lyrimuse-selftest --serial           所有组在本进程里一组接一组跑
//   lyrimuse-selftest --list             列出所有组
// 退出码:0 全部通过;1 有 FAIL;2 参数错误,或 --filter 一组都没匹配上(手滑拼错不能拿到假绿)。

struct TestGroup {
    /// --filter 匹配的对象,小写短横线。
    let name: String
    /// --list 里的一句话说明。
    let summary: String
    /// 默认各组各起一个子进程同时跑。一组要碰跨进程共享的东西 —— 固定路径的文件、别的组也读写的
    /// UserDefaults 键、真实的 App / 服务 —— 就设成 true:等并行那批跑完,再单独跑。
    var exclusive = false
    /// 标成 @MainActor:原先这些断言是 main.swift 的顶层语句、天然跑在主 actor 上,拆进函数后
    /// 要显式保住这层隔离,否则引用 Core 里 @MainActor 的属性会报「nonisolated context」。
    let run: @MainActor () -> Void
}

let groups: [TestGroup] = [
    TestGroup(name: "parsing", summary: "歌词解析:LRC / YRC / 逐字时间轴归一化", run: runLyricsParsingTests),
    TestGroup(name: "sync-engine", summary: "歌词同步引擎:当前行 / 滚动 / 填色 / 提前量 / 对唱分栏", run: runSyncEngineTests),
    TestGroup(name: "line-seek", summary: "按句跳与快退快进:跳到哪一句、边界、偏移、连着按", run: runLyricLineSeekTests),
    TestGroup(name: "credit-lines", summary: "署名行 / 噪声行过滤(含全库语料回归)", run: runCreditLineTests),
    TestGroup(name: "romanization", summary: "罗马音 / 分词 / 繁简与异体字", run: runRomanizationTests),
    TestGroup(name: "reading-position", summary: "注音位置:逐词读音标在上方 / 下方的默认值、落点与各展示面接线", run: runReadingPositionTests),
    TestGroup(name: "cache-keys", summary: "缓存 key 归一化(与引擎逐字节一致)/ 合唱 credit 归并", run: runCacheKeyTests),
    TestGroup(name: "key-parity-sweep", summary: "逐码点跨语言对拍:缓存 key / 宽松 key / 文件名 / 手动选词指纹与引擎生成的对照文件逐窗比对", run: runKeyParitySweepTests),
    TestGroup(name: "lyrics-offset", summary: "歌词时间轴偏移:基准 + 单曲微调 / 作用域 / 已校准名单", run: runLyricsOffsetTests),
    TestGroup(name: "song-versions", summary: "歌词管理「同一首歌的其他写法」:列表 / 证据 / 拆开过的写法 / 跟引擎的接线", run: runSongVersionsTests),
    TestGroup(name: "editorial-cache", summary: "简介结论落盘:期限 / 过期 / 坏文件 / 读盘期间取到的 / 上限 / 各张表都走落盘 / Last.fm 没问成歇一阵", run: runEditorialCacheTests),
    TestGroup(name: "source-borrow", summary: "App 借歌词来源的接口取简介跟着来源开关走:统一入口 / 关着不发、开着照发、记着的照用、不记成明确没有(假传输层)/ 接线契约", run: runLyricSourceBorrowTests),
    TestGroup(name: "lyrics-credit", summary: "社区歌词的署名:地址只认核过的 / 收尾那一行的显示时段 / 存取一字段不少 / 各显示处接线", run: runLyricsCreditTests),
    TestGroup(name: "lyrics-search-review", summary: "搜索小窗:逐句时间差和小结 / 候选行数 / 来源配色 / 空状态按钮 / 「采用」的说法", run: runLyricsSearchReviewTests),
    TestGroup(name: "lyrics-manager", summary: "歌词管理:列宽 / 写回合并 / 备份归档 / 重匹配 / 锁定 / 排序", run: runLyricsManagerTests),
    TestGroup(name: "lyrics-manager-review", summary: "歌词管理:读不出来和真没有记录 / 导入文件夹的计数、去重和说法 / 删除清理确认框 / 菜单项说明", run: runLyricsManagerReviewTests),
    TestGroup(name: "lyrics-edit", summary: "逐字歌词只改字 / 歌词窗口外部编辑器:摊开的文本 / 套回逐字 / 整行歌词跟着改 / 工作副本与存回来的判定", run: runLyricsEditTests),
    TestGroup(name: "playback-position", summary: "播放位置:外推伺服 / 锚点 / seek / 浏览器探针", run: runPlaybackPositionTests),
    TestGroup(name: "playback-source", summary: "播放源加固:轮询单飞 / 停播清理 / 焦点宽限归类 / 最近记录计次与拼页 / 广告探针与跳过复核 / 资料库删除 / 缓存读取与退避", run: runPlaybackSourceHardeningTests),
    TestGroup(name: "position-replay", summary: "位置状态机回放:一串快照 + 暂停 / 恢复通知 → 屏上位置 / 暂停残差 / 偏置 / 学习表", run: runPositionReplayTests),
    TestGroup(name: "resume-anchor", summary: "恢复播放的锚点:录到的事件流从原始标识走完整条路,暂停的时长不算进位置 / 没登记的照旧 / Spotube 三版从头再放", run: runResumeAnchorTests),
    TestGroup(name: "players", summary: "播放器身份 / 信任列表 / 播放模式 / 多选 / 广告判据 / 健康徽标", run: runPlayerIdentityTests),
    TestGroup(name: "player-commands", summary: "播放器把上一首 / 下一首 / 跳转标成不可用:解析 / 只管内置表以外 / 没登记当能用 / 换歌防抖与过期 / 内置播放器不变 / 各展示面接线", run: runPlayerCommandTests),
    TestGroup(name: "browser-extension", summary: "Firefox 系浏览器扩展通道:消息解析 / 源判定 / 挑标签页 / 报告当探针读数 / 存取 / 扩展源码契约", run: runBrowserExtensionTests),
    TestGroup(name: "player-variants", summary: "播放器版本角标:版本目录跟别名表对得上 / 排除表 / 拨开关与关掉最后一个 / 空表等价 / 门控 / 读设置 / 接线契约", run: runPlayerVariantsTests),
    TestGroup(name: "player-version-prompt", summary: "装的大版本比实测新的提示:只比主版本 / 读不出不提示 / 0.x 边界 / 按 bundle id 各记 / 忽略到更高才再提示 / 没在识别和关掉的版本不提示 / 登记表无本机路径 / 邮件正文 / 接线契约", run: runPlayerVersionPromptTests),
    TestGroup(name: "amazon-music", summary: "Amazon Music 位置:日志重放 / 自记时 / 开播校准 / 陈旧元数据(样例与引擎共用)", run: runAmazonMusicTests),
    TestGroup(name: "netease-ipad", summary: "iPad 版网易云:按 Mac 版认 / 锁屏歌词占掉的歌名还原 / 换歌那一帧的撕裂 / 🅴 / 接线契约", run: runNetEaseIPadTests),
    TestGroup(name: "qq-ipad", summary: "iPad 版 QQ 音乐:按 Mac 版认 / 「歌名 — 歌手」改写帧还原 / Mac 版位置修正不套 / 两版都开着不按本体菜单 / 接线契约", run: runQQIPadTests),
    TestGroup(name: "kugou-ipad", summary: "iPad 版酷狗:按 Mac 版认 / 「播放」恢复只换时间戳补成在放、晚锚点前挪 / 两个版本单曲循环回绕后挪 / 跳转帧按自己发的指令或界面上点的分别后挪 / 两家暂停时刻取暂停帧 / 事件流逐行回放 / 单问 / 接线契约", run: runKugouIPadTests),
    TestGroup(name: "own-seek-pause", summary: "同类位置毛病:网易云 / 汽水 / 酷狗 Mac 版、QQ 交回焦点后暂停取暂停帧时刻 / 自己跳转后网易云 / 汽水 / 酷狗 Mac 版跳转帧对齐、QQ 扣起播延迟", run: runOwnSeekPauseTests),
    TestGroup(name: "kugou-lite", summary: "酷狗概念版:按 Mac 版认 / 拆「歌手 - 歌名」/ 换歌晚锚点前挪 / 放着歌跳转后挪 / 静默恢复按输出重开或自己发的指令补成在放 / 接线契约", run: runKugouLiteTests),
    TestGroup(name: "netease-podcast", summary: "网易云播客单集:按引擎写的单集名单认出当前这一条 / 名单缓存 / 接线契约 / App 不读别家容器", run: runNeteasePodcastTests),
    TestGroup(name: "kaset", summary: "Kaset:AppleScript 读数解读 / 广告·加载·卡住 / 署名清理 / 跟系统那份的取舍 / 接线契约", run: runKasetTests),
    TestGroup(name: "vox", summary: "VOX:AppleScript 读数解读 / 没写标签的文件名·乱码·精确时长 / 换歌撕裂 / 系统那份的歌手专辑 / 循环音量 / 接线契约", run: runVoxTests),
    TestGroup(name: "pine", summary: "Pine Player:系统那份歌手一栏的拆法 / 按开着的文件认曲目 / 整秒锚点换成准的位置 / 失焦时的菜单项 / 接线契约", run: runPineTests),
    TestGroup(name: "pear", summary: "Pear Desktop 本机接口:配置 / 歌曲应答 / 对曲 / 队列整理成 Kaset 回包 / MV 与播客 / 接线契约", run: runPearDesktopTests),
    TestGroup(name: "weread", summary: "微信读书听书:歌手栏的字幕收成歌词 / 身份换成书名 / 并句规则 / LRC / 接线契约", run: runWeReadTests),
    TestGroup(name: "cog", summary: "Cog:位置那块表(开播 / 跳转 / 恢复补偿 / 暂停接上 / 重发续接 / 滑块校准与速率)/ 认滑块 / 随机循环菜单的读写计划 / 音量滑块 / 失焦菜单标题 / 接线契约", run: runCogTests),
    TestGroup(name: "iina", summary: "IINA:视频与换文件过渡帧 / 位置那块表(开播补量、旧位置重报、改速接续、暂停恢复跳转)/ 进度滑块校准 / 媒体类型 / 回放 / 登记与接线契约", run: runIINATests),
    TestGroup(name: "vlc", summary: "VLC:整秒锚点的起点区间与位置那块表(开播沿用文件名那一帧、暂停恢复、改速接续、循环回到开头)/ 视频与文件名那一帧 / 脚本控制与音量 / 菜单里的随机与循环 / 播放列表待播 / 回放 / 登记与接线契约", run: runVLCTests),
    TestGroup(name: "bodian", summary: "波点音乐:整秒读数的起点区间与位置那块表(开播、恢复、暂停、跳转、换歌带旧进度)/ 歌手里的零宽空格 / 事件流回放对真声 / 登记与接线契约", run: runBodianTests),
    TestGroup(name: "spotube", summary: "Spotube:三种锚点(没报速率的、换歌带旧进度的、在走的)/ 去掉「- Topic」/ 本机文件自然连播时按开着的文件认 / 登记与接线契约", run: runSpotubeTests),
    TestGroup(name: "anylisten", summary: "any-listen:config.json 的播放顺序、音量、速度 / 队列里认出当前这首(队列行没解析时按列表行)/ 本机文件与我喜欢(临时库)/ 网页播放条认键 / 能力与失焦通路 / 接线契约", run: runAnyListenTests),
    TestGroup(name: "tag-repeats", summary: "本机文件多值标签:「;」连着的乱码和正常文字收成一份 / 正常含「;」的歌名、多歌手不误伤 / 只接在本机文件那几条路(流媒体、在线音源原样)/ MyGo、网易云报的不是标签原样时收过再认开着的文件 / MyGo、Cog 用「, 」连多位歌手时拆开再认 / 封面载荷同一个身份 / 接线契约", run: runRepeatedTagValuesTests),
    TestGroup(name: "swinsian", summary: "Swinsian:通知与脚本读数 / 两份锚点取最新、整秒核对出跳转、盯跳变对时(真机录到的一段回放)/ 按开着的文件认曲目 / 接线契约", run: runSwinsianTests),
    TestGroup(name: "audirvana", summary: "Audirvana:脚本读数(斜杠也编码的地址、没写标签的文件、精确位置、文件时长)/ 封面归属 / 播放控制脚本与通路 / 接线契约", run: runAudirvanaTests),
    TestGroup(name: "serato", summary: "Serato DJ:历史库读法(真机表结构)/ 文件路径 / 上台时刻 / 挑哪一台 / 合成快照 / 控制不发 / Lite 与 Pro 一律用 Pro 图标、名字不带版本 / 接线契约", run: runSeratoTests),
    TestGroup(name: "serato-remote", summary: "Serato DJ 遥控协议:OSC 编解码与切帧 / 认证摘要 / 真机报文回放(放停、曲尾、重新载入、心跳、只在转折处报变化)/ Pro 与 Lite 同开的真机回放(按连接各存台面、推子选台)/ 断开撑 5 秒退回历史库、重连切回 / 两台怎么挑 / 接线契约", run: runSeratoRemoteTests),
    TestGroup(name: "reamp-anchor", summary: "Reamp:补报时位置没跟上的锚点往前挪(翻在放那一刻 / 停住位置 / 没翻在放的固定值)/ 准的、拖动的不动 / 解码与单问接线契约", run: runReampSessionAnchorTests),
    TestGroup(name: "reamp-stream", summary: "Reamp 2.x 放网络电台:挂着的上一首时长去掉、换标题不归零的进度按标题起算 / 没看见连接那一拍的怎么认 / 本地歌不误判 / 单问那条路到屏上 / 接线契约", run: runReampStreamSessionTests),
    TestGroup(name: "start-gap", summary: "媒体事件流漏了换歌那几行:foobar2000、MyGo 带着真封面的晚锚点往前挪 / Aeri 没见过换会话那一帧的往前挪 / 电台取两拍中点 / Pear 跳到没缓冲的位置停住等", run: runStartGapTests),
    TestGroup(name: "ytm-rs", summary: "ytm-rs:换歌、循环回到开头晚到的开播锚点挪回换会话那一帧 / 原样重发的 0 秒锚点沿用 / MV 换歌曲版带过来的旧钟不当位置 / 遥控接口的帧解析、开播时刻、加载中、倍速(按进格的节奏量速度、调慢时下一格逾期落到最慢一档、回到 1 倍重夹)、模式命令 / 接线契约", run: runYtmRsTests),
    TestGroup(name: "soda-anchor", summary: "汽水音乐:换歌分几份报的开播锚点挪回真起点 / 重报沿用 / 单曲循环绕回 / 跳回 0 秒、暂停、拖动不挪 / 重启接着挪 / 解码与单问接线契约", run: runSodaAnchorTests),
    TestGroup(name: "aeri-name", summary: "Aeri(旧名 ytm-rs)写哪个名字:按装着的那份的 CFBundleName / 没装写 Aeri / 原地升级后跟着变 / 设置搜索两个名字都认 / 接线契约", run: runYtmRsEditionTests),
    TestGroup(name: "mygo", summary: "MyGo Music:开播锚点按混音缓冲和设备延迟后挪 / 封面锚点沿用开播那份 / 接线契约", run: runMyGoTests),
    TestGroup(name: "progress-bar-duration", summary: "系统会话不报时长时按播放器界面进度条补:认哪根滑块 / 换歌头一秒不读 / 界面停住或长度没更新不认 / 只对开了开关的播放器 / 接线契约", run: runProgressBarDurationTests),
    TestGroup(name: "plexamp", summary: "Plexamp:本机播放器接口的时间线解析 / 循环档 / 失焦控制路径 / 接线契约", run: runPlexampTests),
    TestGroup(name: "foobar", summary: "foobar2000:开播锚点随封面重报那一份不采信 / 按开着的文件认当前文件 / 光盘占位图 / 播放顺序与音量 / 失焦时的菜单 / 播放列表 / 接线契约", run: runFoobarTests),
    TestGroup(name: "ipad-foobar", summary: "iPad 版 foobar2000:按 Mac 版认 / 冷恢复不等设备、不带变速 / 没标签按文件名拆、不读它容器里的文件 / 占位图", run: runFoobarMobileTests),
    TestGroup(name: "playback-state", summary: "播放状态文件(App 写、引擎读):契约样例(与引擎共用)/ 序号与位置 / 撕裂快照守卫 / 封面标识", run: runPlaybackStateTests),
    TestGroup(name: "plugin-cover", summary: "自定义歌词来源的封面请引擎代取:来路 / 跟引擎的文件约定 / 只读引擎写下的文件 / 换尺寸档不碰它 / Discord 不用它 / 接线契约", run: runPluginCoverFetchTests),
    TestGroup(name: "player-query", summary: "App 代引擎跑的播放器查询:请求判定 / 固定脚本的守卫 / 网页队列 JS / 契约键名", run: runPlayerQueryTests),
    TestGroup(name: "player-picker", summary: "选择播放器网格:摆哪几张卡 / 「更多播放器」", run: runPlayerPickerTests),
    TestGroup(name: "lastfm", summary: "Last.fm:第 N 次听 / 写法族 / 分页 / 计次规则 / 最近记录 feed", run: runLastfmTests),
    TestGroup(name: "menu-icons", summary: "动作类右键菜单与「⋯」菜单每一项都带图标 / 取值类菜单名单", run: runMenuIconTests),
    TestGroup(name: "listenbrainz", summary: "ListenBrainz 收听统计:解析 / 限速闸 / 今天与近 7 天 / 翻页 / 统计来源自动档 / 积压 / 共用展示面只经数据源", run: runListenBrainzStatsTests),
    TestGroup(name: "listenbrainz-cache", summary: "ListenBrainz 缓存与请求量:重定向图片按原地址另存(本机服务器) / 限速队列前台优先 / 三请求基线 / 没人看只刷尾段 / Token 校验与记忆 / 最近收听页缓存 / 快照恢复卡头", run: runListenBrainzCacheTests),
    TestGroup(name: "listenbrainz-charts", summary: "ListenBrainz 榜单与足迹:各档范围 / 统计解析与 204 / 名次升降 / 落后提示与重取 / 歌手地区 / 自然月年 / 收听合计 / 写法合并 / 歌手展开 / 共用展示面与右键切换来源", run: runListenBrainzChartsTests),
    TestGroup(name: "listenbrainz-rules", summary: "ListenBrainz 补交、规则、提示:services 解析与重复提示 / 两份播放器名单接线 / 补交子命令 / 底栏与首启引导", run: runListenBrainzRulesTests),
    TestGroup(name: "listenbrainz-web-import", summary: "ListenBrainz 网站 Last.fm 导入:latest-import 解析 / 下拉第三项门槛 / 五步引导换步 / 重复提示带暂停", run: runListenBrainzWebImportTests),
    TestGroup(name: "listen-sync", summary: "Last.fm 与 ListenBrainz 收听同步:那一行的状态 / 能不能点 / 确认框 / 按来源勾选 / 规则卡接线 / 只在假服务器上真跑", run: runListenSyncTests),
    TestGroup(name: "listenbrainz-history", summary: "ListenBrainz 喜欢与收听历史:喜欢降级链 / 打哪边 / 导出包 / 翻页断点 / 尾段定账 / 写法族 / 第 N 次 / 热力图", run: runListenBrainzHistoryTests),
    TestGroup(name: "web-lyrics", summary: "网页歌词:HTTP / WebSocket / 谁能打开 / 副屏尺寸 / OBS 消息 / 离屏拼图层树 / 接线", run: runWebLyricsTests),
    TestGroup(name: "web-lyrics-ui", summary: "网页歌词界面:停播底色 / 断线提示 / OBS 竖版比例 / 端口填错 / 二维码单独一组", run: runWebLyricsUITests),
    TestGroup(name: "discord", summary: "Discord「正在听」:帧编解码 / activity 组装 / 暂停宽限 / 节流去重 / 假 Discord 走一遍握手、发送、断线重连", run: runDiscordPresenceTests),
    TestGroup(name: "cover-art", summary: "封面取图 / 取色 / 专辑简介", run: runCoverArtTests),
    TestGroup(name: "spotify-native", summary: "Spotify 原生客户端本机数据:图床换档 / 通知广告分类 / 位置探针输出解析", run: runSpotifyNativeTests),
    TestGroup(name: "transcript-align", summary: "播客文字稿按声音对时:词流匹配 / 响静节奏 / 偏移分段 / 开听停听 / 录音环", run: runTranscriptAlignTests),
    TestGroup(name: "podcast-timeline", summary: "「播客」文字稿跟插了广告的声音对时:分段 / 去假匹配 / 换算 / 怎么显示 / 要材料的节奏 / 指纹比对", run: runPodcastTimelineTests),
    TestGroup(name: "song-align", summary: "听声音对齐歌词:唱词匹配 / 两窗一致与门槛 / 行首作证 / 分段复核 / 什么时候听 / 自动那一层不碰手调 / 接线", run: runSongAlignTests),
    TestGroup(name: "spotify-web-probe", summary: "网页版 Spotify:浏览器位置探针输出的封面地址段", run: runSpotifyWebProbeReadingTests),
    TestGroup(name: "browser-tabs", summary: "给浏览器发事件:中途退出就停、按进程号发不启动对方 / 找标签页的次序 / 切标签页 / 三本脚本字典 / 不许用 osascript 的守卫", run: runBrowserTabDriverTests),
    TestGroup(name: "menu-bar", summary: "菜单栏跑马灯 / 逐字染色 / 进度图标", run: runMenuBarTests),
    TestGroup(name: "live-activity", summary: "实时活动:分行断句 / 内容帧 / 发起更新结束的判断 / 接线", run: runLiveActivityTests),
    TestGroup(name: "touch-bar", summary: "触控栏歌词:显示哪一档 / 私有入口收口 / 接线", run: runTouchBarTests),
    TestGroup(name: "menu-bar-center-fit", summary: "菜单栏正中的格宽、滚动时两头淡出、悬停提示和图标上色的接线", run: runMenuBarCenterFitTests),
    TestGroup(name: "overlay", summary: "桌面悬浮歌词 / 歌词窗口的几何与命中测试", run: runOverlayTests),
    TestGroup(name: "overlay-guides", summary: "悬浮歌词的描边圈、调宽和拖动的框线、把手,两处菜单的偏移行变灰", run: runOverlayGuideTests),
    TestGroup(name: "accessibility", summary: "读屏名字 / 键盘可按 / 降低透明度与增强对比度的卡片底 / 网页副屏分段 16 种语言", run: runAccessibilityTests),
    TestGroup(name: "info-panel", summary: "「显示简介」标签列宽:16 种语言 / 歌词窗口与网页歌词同一条规则", run: runInfoPanelLabelTests),
    TestGroup(name: "lyrics-window", summary: "歌词窗口:空状态优先级 / 字号 / 景深 / 迷你两行 / 窗口位置 / 文字色调 / vibrancy / Last.fm 喜欢 / 进度外推", run: runLyricsWindowTests),
    TestGroup(name: "lyrics-window-review", summary: "歌词窗口:面板锚点 / 迷你窗装得下 / 滚动条位置 / 没词可调放什么 / 旁白焦点框 / 纯文本渐隐 / 文案", run: runLyricsWindowReviewTests),
    TestGroup(name: "notch", summary: "灵动岛:展开区 / 音浪包络 / 换桌面后的恢复判定", run: runNotchTests),
    TestGroup(name: "notch-card-state", summary: "灵动岛卡片跟着状态走的几处:时间轴微调画不画 / 状态文字居中 / 微调的悬停说明 / 按钮排补格 / 多行歌词边上不露半行 / 偏移提示的写法", run: runNotchCardStateTests),
    TestGroup(name: "notch-ad-header", summary: "灵动岛广告卡:展开时状态进头部、歌词那一格不留、剩余时间只写一遍、横幅有地方落,窄卡放不下时先收什么", run: runNotchAdHeaderTests),
    TestGroup(name: "notch-island", summary: "灵动岛岛屏:判据 / 小牌子与接收条 / 点按展开收起 / 触屏自动收起 / 收起让位 / 假装岛屏", run: runNotchIslandTests),
    TestGroup(name: "notch-quick-edit", summary: "灵动岛快捷操作就地编辑:移除 / 添加 / 对调与边界 / 落格 / 手势与退出 / 同一入口 / 不收起 / 文案", run: runNotchQuickEditTests),
    TestGroup(name: "notch-sound-panel", summary: "灵动岛音浪点开的声音面板:开关与收回条件 / 点设备 / 摆位 / 滑杆取值 / 深链命令 / 同一入口 / 不收起 / 文案", run: runNotchSoundPanelTests),
    TestGroup(name: "notch-sound-quality", summary: "声音面板顶行的音质:Apple Music 档位 → 徽标 / 有损不显示 / 补读与记忆 / 来源 / 文件格式 / 采样率 / 真文件 / helper 与接线 / 文案", run: runNotchSoundQualityTests),
    TestGroup(name: "popover-columns", summary: "编辑台浮层一列放不下时分列:切法(顺序 / 最少列数 / 最矮的最高列 / 不出屏)/ 拆框 / 接线", run: runPopoverColumnsTests),
    TestGroup(name: "notch-presets", summary: "灵动岛预设:四套取值 / 只比看得见的项 / 套用时的宽度与示意卡宽窄 / 之前的自定义 / 我的预设存取 / 升级零写入 / 覆盖闸与接线", run: runNotchPresetTests),
    TestGroup(name: "notch-ear-width", summary: "灵动岛左右耳恒等宽:跟原公式一致 / Core 偏心几何 / 命中与进度线 / 开关与入口已删 / 深链 / 浮层排版", run: runNotchEarWidthTests),
    TestGroup(name: "real-audio", summary: "灵动岛音浪跟随音乐:频段 / 自适应归一化与快升慢落 / 输出延迟 / 退回判定 / 跟哪些进程 / 默认关与接线", run: runRealAudioTests),
    TestGroup(name: "idle-page", summary: "停播页:第 N 次听换算 / 收听总览 / 选句 / 平台链接", run: runIdlePageTests),
    TestGroup(name: "identity", summary: "变体身份与落盘路径:正式 / Dev 两套名字、配置目录、日志、传给引擎的环境变量", run: runIdentityTests),
    TestGroup(name: "whats-new", summary: "更新后的新功能提示:基准版本 / 挂哪些点 / 面板横条 / 名单在设置目录里 / 接线 / 各语言译文", run: runWhatsNewTests),
    TestGroup(name: "telemetry", summary: "匿名遥测:心跳判据 / 播放器写法 / 路径脱敏 / 崩溃摘要 / 每日活动记账 / 负载键名跟 Worker 对得上 / 接线", run: runTelemetryTests),
    TestGroup(name: "update-channel", summary: "更新频道:版本号 / 构建号(与 build-version.sh 交叉校验)/ Release 列表 / 测试版该读哪份 appcast", run: runUpdateChannelTests),
    TestGroup(name: "update-failure", summary: "软件更新没成时怎么说:阶段与原因分类 / 状态卡按钮换行 / 本版说明走 App 自己的窗口", run: runSoftwareUpdateFailureTests),
    TestGroup(name: "settings-ui", summary: "设置页交互纯逻辑:顺序优先列表拖拽排序(滞回 / 让位 / 写回)/ 导入字体 / 配置包自报信息 / 系统语言(样例与引擎共用)/ 设置深链 / 设置窗侧栏宽度与收不起 / 关窗放内容 / 连接 ListenBrainz", run: runSettingsInteractionTests),
    TestGroup(name: "lyrics-writeback", summary: "歌词写回:能不能写的判定、Apple Music 只写文字、错误码文案与引擎对拍", run: runLyricsWritebackTests),
    TestGroup(name: "lyric-plugins", summary: "自定义歌词来源:features 往返 / App 写的 meta.json 过引擎把关 / 来源名显示 / 失败原因跟引擎对拍 / 遥测和诊断包不带插件信息", run: runLyricPluginTests),
    TestGroup(name: "lyric-plugin-secrets", summary: "自定义歌词来源凭据:钥匙串条目名跟引擎一致 / 真起 security 读写临时钥匙串 / 读改写不互相盖掉 / 超长不存", run: runLyricPluginSecretTests),
    TestGroup(name: "lyric-plugin-remote", summary: "自定义歌词来源从网上取脚本:地址只认 https / 下载规矩(桩传输层)/ 检查更新从哪取、差在哪要重新确认 / 换目录保住旧的一份 / App 接线", run: runLyricPluginRemoteTests),
    TestGroup(name: "lyric-plugin-signing", summary: "自定义歌词来源的更新签名:签名行与公钥怎么认 / 验签 / 换钥、去钥、后来加钥 / 安装闸 / 跟引擎同一份样本对拍 / App 接线", run: runLyricPluginSigningTests),
    TestGroup(name: "lyric-plugin-auto-update", summary: "自定义歌词来源的自动检查更新:开关 / 一天一次与错开(给定时刻算)/ 失败不重试 / 结论记账与作废 / 记录文件跟着来源目录 / App 接线", run: runLyricPluginAutoUpdateTests),
    TestGroup(name: "bergamot-models", summary: "Bergamot 翻译模型:内置清单 / 一跳两跳 / 下载校验安放 / 坏包与取消不留东西 / 删除 / 默认关与接线", run: runBergamotModelTests),
    TestGroup(name: "deep-links", summary: "lyrimuse:// 路由表:老链接兼容 / 认不出不落进授权回调 / 往返 / 设置二级分段对得上 App 枚举", run: runDeepLinkTests),
    TestGroup(name: "settings-layout", summary: "设置页排法:分段小点 / 权限分到哪一处 / 翻译来源开着与没开两截 / 歌词窗口示例歌 / 悬浮歌词颜色分组 / 保存状态 / 网页歌词没开时 / 次数千位分隔", run: runSettingsLayoutTests),
    TestGroup(name: "settings-search", summary: "设置搜索:目录 ↔ 源码调用点 ↔ catalog 三方对账 / 匹配排序", run: runSettingsSearchTests),
    TestGroup(name: "seasonal-easter-egg", summary: "设置窗口节日彩蛋:圣诞 / 元旦 / 春节 / 情人节 / 万圣节 / 愚人节 / 中秋 / 世界音乐日日期边界(跨时区、非公历日历、腊月二十九的除夕、闰八月)/ 八节不重叠 / 调试覆盖 / 侧栏图标 / 减弱动态效果分支 / 连点计数 / 金色版两个分支 / 灵动岛彩蛋碎屑限流 / 接线契约", run: runSeasonalEasterEggTests),
    TestGroup(name: "sidebar-ornament", summary: "设置侧栏底部的节日摆件:让位三档边界 / 八张表读得懂 / 静止无动画 / 点击与连点上限 / 减弱动态效果只动明暗 / 播完与半路收干净 / 只有摆件接点击 / 换节日换档换可见性 / 接线", run: runSidebarOrnamentTests),
    TestGroup(name: "festival-pile", summary: "设置卡片边上的节日堆积:八张表读得懂 / 不超过卡片间距 / 成堆不成排 / 慢慢长满自停 / 减弱动态效果静止 / 看不见时停 / 不吃点击 / 只在设置窗口里、只画近的卡 / 接线", run: runFestivalPileTests),
    TestGroup(name: "app-icon", summary: "App 图标外轮廓:各档跟连续圆角方块对得上 / 不带 1x 小图 / 图案铺满画布(系统不套灰底板)", run: runAppIconShapeTests),
    TestGroup(name: "dock-progress", summary: "Dock 图标上的播放进度:画多长 / 何时重画 / 何时停 / 跟节日图标叠加 / 接线", run: runDockProgressTests),
    TestGroup(name: "festival-dock-icon", summary: "节日里的程序坞图标:什么时候读图 / 设 / 还原 / 不碰 / 程序坞显示重开 / 缺图 / 按日期逐天走 / 八张图随包 / 接线 / App 里跟着换的那几处画哪张、大小对齐、换与不换的名单", run: runFestivalDockIconTests),
    TestGroup(name: "menubar-app-icon", summary: "菜单栏图标「App 图标」:三档占位、位图对齐、节日图的配件不裁、旧设置值照读、换图时跟着换", run: runMenuBarAppIconTests),
    TestGroup(name: "onboarding", summary: "首启引导:步骤序列 / 翻页防越界 / 锁与收尾 / 体检清单 / 收尾页顺序 / 开场时间轴与月桂冠 / 撒花几何", run: runOnboardingTests),
    TestGroup(name: "contracts-core", summary: "跨文件契约(扫源码文本):歌词窗口 / 本地化 / 滑杆 / 封面口径 / Spotify / Last.fm 播放器排除", run: runSourceContractTests),
    TestGroup(name: "contracts-surfaces", summary: "跨文件契约(扫源码文本):灵动岛 / 菜单栏 / 歌词窗口 / 悬浮歌词 / 引导页 / 反馈 / 许可", run: runSourceContractSurfaceTests),
    TestGroup(name: "contracts-settings", summary: "跨文件契约(扫源码文本):设置页闸 / 玻璃门控 / 两侧镜像 / 歌词源名单 / 采纳候选 / 菜单栏 / 预发布", run: runSourceContractSettingsTests),
    TestGroup(name: "dialogs", summary: "弹窗:错误归类 / 按钮的键和语言 / 说明只有一段 / 日期跟界面语言走 / 各处接线", run: runDialogTests),
    TestGroup(name: "settings-surfaces", summary: "设置页各处小件:恢复默认之后的撤销 / 快捷键录制框量宽 / 撞键提示次序 / ⌘W / 足迹方块定高 / 浮层分列", run: runSettingsSurfaceTests),
    TestGroup(name: "contracts-identity", summary: "跨文件契约(扫源码文本):身份与路径 / 主题 / 诊断导出 / omitempty / 日志规范 / 设置页判定 / 排字语言", run: runSourceContractIdentityTests),
    TestGroup(name: "docs-local", summary: "只留本地的文档对得上:署名轮次计数 / 项目级 skill / releasing.md、AGENTS.md(CI 与提交校验里没有这些文件,整组跳过)", run: runLocalDocsTests),
    TestGroup(name: "ops-diagnostics", summary: "诊断脱敏 / 备份发现 / 导入策略 / 安全写文件 / launchd / 进程", run: runOpsDiagnosticsTests),
    TestGroup(name: "translation-engines", summary: "翻译来源列表:旧设置迁移(样例跟引擎共用)/ 存取 / 排序、开关 / 歌词去向 / 两侧对账", run: runTranslationEngineTests),
    TestGroup(name: "translation-service", summary: "自己的翻译服务:跟引擎对账 / 被拒状态(样例共用)/ 测试子进程往返 / 密钥只进钥匙串", run: runTranslationServiceTests),
    TestGroup(name: "credential-vault", summary: "凭据保险箱:叠法与引擎对拍 / 拆分 / 真起 security 读写临时钥匙串 / 限时与读不出来 / 钥匙串锁着", run: runCredentialVaultTests),
    TestGroup(name: "process-runner", summary: "ProcessRunner:真实子进程的退出码 / 环境变量 / 超时与 SIGKILL 宽限 / 管道读空不死锁", run: runProcessRunnerTests),
    TestGroup(name: "crash-hardening", summary: "崩溃防护:读管道 / 序列化 / 取子串不抛 Objective-C 异常,布局回调改尺寸加像素容差、回差、封顶", run: runCrashHardeningTests),
    TestGroup(name: "external-open", summary: "打开外部链接:App 侧不直接调同步的 NSWorkspace.open / 替身验当场返回、前台与否、失败回调、hold-opens", run: runExternalOpenTests),
    TestGroup(name: "window-ticker", summary: "跟着窗口走的轮询拍子:看得见才走 / 关窗、最小化、锁屏停 / 重新上屏补一拍 / 引导页接线 / 关窗定时拆", run: runWindowBoundTickerTests),
    TestGroup(name: "hidden-pollers", summary: "屏幕看不见时的常驻轮询:停表 / 60 秒一拍 / 恢复后错开补一次,停播页、遮挡、跟随窗口、循环动画的接线", run: runHiddenAwarePollerTests),
    TestGroup(name: "cold-lookup-indexes", summary: "冷启动后查歌词用的宽松索引在后台建:没精确命中的首帧有词 / 等不到时建好再来 / 封面索引 / 重解后索引在手(子进程 + 临时数据目录)", run: runColdLookupIndexTests),
    TestGroup(name: "han-script-transform", summary: "自带的简繁规则:词组 / 前后文 / 四字节字跟 ICU 一致、表排好序", run: runHanScriptTransformTests),
    TestGroup(name: "enrich-entries", summary: "缓存条目的紧凑存法:逐字段往返 / 映射表跟字典一致、写不下退回内存 / 连着增量刷新", run: runEnrichEntriesTests),
    TestGroup(name: "main-thread-io", summary: "主线程不碰磁盘:按 mtime 缓存的状态文件 / 单飞的后台读 / 播放状态写盘队列 / 各观察器与启动步骤只在后台读,异常守卫,App 所在卷卸载,发版闸门", run: runMainThreadIOTests),
]

// ---- 参数 ----

let usage = """
用法: lyrimuse-selftest [--filter <组名子串>]... [--quiet] [--serial] [--list]
  --filter, -f <子串>   只跑组名包含该子串的组(不区分大小写;可重复)
  --quiet,  -q          不打 ok 行,只留 FAIL 与每组一行汇总
  --serial              所有组在本进程里一组接一组跑(默认各组各起一个子进程同时跑)
  --list,   -l          列出所有组后退出
  --help,   -h          本说明
"""

var filters: [String] = []
var listOnly = false
var serial = false
/// 运行器给子进程传的:只跑这一组、不跑注册表守卫,最后一行报计数。
let childFlag = "--child-group"
/// 子进程最后一行:`<前缀> <断言数> <失败数>`,运行器靠它汇总。
let childCountsPrefix = "@@selftest-counts"
var childGroup: String?
var badArgument: String?
/// 系统认的语言 / 地区参数(`-AppleLanguages '(en-US)' -AppleLocale en_US`):Foundation 自己从命令行读,这里只放行、转给各组的
/// 子进程。scripts/ci-rehearsal.py 靠它在中文系统上照英文 runner 跑。
var localeArguments: [String] = []
var argIterator = CommandLine.arguments.dropFirst().makeIterator()
while let arg = argIterator.next() {
    switch arg {
    case "--quiet", "-q":
        quietOutput = true
    case "--list", "-l":
        listOnly = true
    case "--serial":
        serial = true
    case childFlag:
        if let value = argIterator.next(), !value.isEmpty {
            childGroup = value
        } else {
            badArgument = arg
        }
    case "-AppleLanguages", "-AppleLocale":
        if let value = argIterator.next(), !value.isEmpty {
            localeArguments += [arg, value]
        } else {
            badArgument = arg
        }
    case "--help", "-h":
        print(usage)
        exit(0)
    case "--filter", "-f":
        if let value = argIterator.next(), !value.isEmpty {
            filters.append(value)
        } else {
            badArgument = arg
        }
    default:
        if arg.hasPrefix("--filter="), arg.count > "--filter=".count {
            filters.append(String(arg.dropFirst("--filter=".count)))
        } else {
            badArgument = arg
        }
    }
}
if let bad = badArgument {
    fputs("lyrimuse-selftest: 参数不认识或缺值: \(bad)\n\(usage)\n", stderr)
    exit(2)
}
if listOnly {
    for group in groups {
        print("\(group.name)\t\(group.summary)")
    }
    exit(0)
}

if let name = childGroup {
    guard let group = groups.first(where: { $0.name == name }) else {
        fputs("lyrimuse-selftest: 没有叫 \(name) 的组\n", stderr)
        exit(2)
    }
    runGroup(group)
    print("\(childCountsPrefix) \(assertions) \(failures)")
    exit(failures == 0 ? 0 : 1)
}

let selected = filters.isEmpty
    ? groups
    : groups.filter { group in filters.contains { group.name.range(of: $0, options: .caseInsensitive) != nil } }
if selected.isEmpty {
    fputs("lyrimuse-selftest: --filter \(filters) 没有匹配到任何组;用 --list 看全部组名。\n", stderr)
    exit(2)
}

// ---- 注册表守卫 ----
//
// 目录里每一个 `func run…Tests()` 都必须在上面的 groups 里被引用。漏注册的组编译照过、
// 一条断言都不跑、输出里也看不出少了什么 —— 这是拆多文件之后唯一新增的坑,所以用文本扫描
// 钉死(跟本地化守卫同一路数:#filePath 定位本目录,读不到就 FAIL 而不是静默跳过)。
do {
    let selfPath = #filePath
    let dir = URL(fileURLWithPath: selfPath).deletingLastPathComponent()
    let definePattern = try! NSRegularExpression(pattern: #"func (run[A-Za-z0-9_]+Tests)\(\)"#)
    let referencePattern = try! NSRegularExpression(pattern: #"\brun[A-Z][A-Za-z0-9_]*Tests\b"#)
    func matches(_ pattern: NSRegularExpression, in text: String, group: Int) -> [String] {
        let ns = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: group)) }
    }
    var defined: [String] = []
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    for name in names where name.hasSuffix(".swift") && name != "main.swift" {
        guard let text = try? String(contentsOfFile: dir.appendingPathComponent(name).path, encoding: .utf8) else { continue }
        defined += matches(definePattern, in: text, group: 1)
    }
    let mainText = (try? String(contentsOfFile: selfPath, encoding: .utf8)) ?? ""
    let referenced = Set(matches(referencePattern, in: mainText, group: 0))
    expectEqual(defined.isEmpty, false, "注册表守卫: 本目录能扫到 run…Tests() 定义(扫不到 = 目录挪了或正则失效)")
    expectEqual(defined.filter { !referenced.contains($0) }, [], "注册表守卫: 每个 run…Tests() 都在 main.swift 的 groups 里注册了")
    expectEqual(groups.count, defined.count, "注册表守卫: 注册的组数等于定义的组数(重复注册会在这里露出来)")
}

// ---- 逐组运行 + 汇总 ----

let runStarted = Date()
if serial || selected.count == 1 {
    for group in selected { runGroup(group) }
} else {
    runInParallel(selected.filter { !$0.exclusive })
    for group in selected where group.exclusive { runGroup(group) }
}
let totalMs = Int(Date().timeIntervalSince(runStarted) * 1000)
let scope = filters.isEmpty ? "\(groups.count) 组" : "\(selected.count)/\(groups.count) 组(--filter \(filters.joined(separator: ",")))"
let passed = failures == 0
if passed {
    print("\n\(scope) · \(assertions) 条断言 · \(totalMs) ms · ALL PASS")
} else {
    print("\n\(scope) · \(assertions) 条断言 · \(failures) FAILURE(S)")
}
exit(passed ? 0 : 1)

/// 在本进程里跑一组,打一行这组的汇总。
func runGroup(_ group: TestGroup) {
    let assertionsBefore = assertions
    let failuresBefore = failures
    let started = Date()
    // 顶层代码在这个包的语言模式下不是主 actor 上下文,直接调 @MainActor 函数编不过;selftest
    // 只有主线程,所以在这里断言一次「就在主 actor 上」再调,跟各组里原有的 MainActor.assumeIsolated 同一路数。
    MainActor.assumeIsolated { group.run() }
    let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
    let failed = failures - failuresBefore
    print("## \(group.name): \(assertions - assertionsBefore) 条断言\(failed == 0 ? "" : ", \(failed) 条 FAIL"), \(elapsedMs) ms")
}

/// 每组起一个子进程(本程序 + `--child-group <组名>`),同时跑的不超过 CPU 核数(环境变量 LYRIMUSE_SELFTEST_JOBS 可以改少)。各组的输出收齐之后按表里的
/// 顺序原样打出,计数从子进程最后一行读出来加进总数。子进程起不来、超时、或没报计数,都记一条 FAIL 并打出它的输出。
///
/// 起子进程的顺序按上一次各组的用时从长到短(记在本程序旁边的 `lyrimuse-selftest-durations.tsv`,每次跑完更新;
/// 没记过的组当最长、排最前,一样长的按表序)。别按表序起:表尾的长组会最后才开跑,拖长整套。15 章决策 142。
func runInParallel(_ batch: [TestGroup]) {
    let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
    let passThrough = (quietOutput ? ["-q"] : []) + localeArguments
    let outputs = ParallelGroupOutputs(count: batch.count)
    let cores = ProcessInfo.processInfo.activeProcessorCount
    let jobs = ProcessInfo.processInfo.environment["LYRIMUSE_SELFTEST_JOBS"].flatMap(Int.init) ?? cores
    let slots = DispatchSemaphore(value: max(2, min(jobs, cores)))
    let done = DispatchGroup()
    let durationsFile = URL(fileURLWithPath: executable).deletingLastPathComponent()
        .appendingPathComponent("lyrimuse-selftest-durations.tsv")
    var durations = loadGroupDurations(durationsFile)
    for i in longestFirst(batch.map(\.name), durations: durations) {
        let group = batch[i]
        slots.wait()
        done.enter()
        DispatchQueue.global().async {
            let started = Date()
            outputs.slots[i] = ProcessRunner.run(executable, [childFlag, group.name] + passThrough,
                                                 timeout: 900, captureStderr: true)
            outputs.seconds[i] = Date().timeIntervalSince(started)
            slots.signal()
            done.leave()
        }
    }
    done.wait()
    for (i, group) in batch.enumerated() where outputs.seconds[i] > 0 {
        durations[group.name] = outputs.seconds[i]
    }
    saveGroupDurations(durations, to: durationsFile)
    for (i, group) in batch.enumerated() {
        guard let result = outputs.slots[i] else {
            failures += 1
            print("FAIL - \(group.name): 子进程起不来")
            continue
        }
        var lines = result.stdoutText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        let counts = lines.last.flatMap { last -> (Int, Int)? in
            let fields = last.split(separator: " ")
            guard fields.count == 3, fields[0] == childCountsPrefix,
                  let a = Int(fields[1]), let f = Int(fields[2]) else { return nil }
            return (a, f)
        }
        if counts != nil { lines.removeLast() }
        if !lines.isEmpty { print(lines.joined(separator: "\n")) }
        if !result.stderrText.isEmpty { fputs(result.stderrText, stderr) }
        if let (a, f) = counts, !result.timedOut {
            assertions += a
            failures += f
        } else {
            failures += 1
            let why = result.timedOut ? "超时被杀" : "没报计数就退出了(退出码 \(result.status))"
            print("FAIL - \(group.name): 子进程\(why)")
        }
    }
}

/// 并发跑子进程时各自写自己那一格,互不重叠。
final class ParallelGroupOutputs: @unchecked Sendable {
    let slots: UnsafeMutableBufferPointer<ProcessRunner.Result?>
    /// 这一组子进程从起到结束的秒数,没跑的是 0。
    let seconds: UnsafeMutableBufferPointer<Double>
    init(count: Int) {
        slots = .allocate(capacity: count)
        slots.initialize(repeating: nil)
        seconds = .allocate(capacity: count)
        seconds.initialize(repeating: 0)
    }
    deinit {
        slots.deinitialize()
        slots.deallocate()
        seconds.deinitialize()
        seconds.deallocate()
    }
}

/// 起子进程的顺序(下标):上一次用时从长到短,没记过的当最长,一样长的按表序。
func longestFirst(_ names: [String], durations: [String: Double]) -> [Int] {
    names.indices.sorted { a, b in
        let da = durations[names[a]] ?? .infinity
        let db = durations[names[b]] ?? .infinity
        return da != db ? da > db : a < b
    }
}

/// 读各组上一次的用时:每行「组名<TAB>秒数」。读不到、格式不对的行跳过(只影响起的顺序,不影响结果)。
func loadGroupDurations(_ file: URL) -> [String: Double] {
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [:] }
    var out: [String: Double] = [:]
    for line in text.split(separator: "\n") {
        let fields = line.split(separator: "\t")
        if fields.count == 2, let seconds = Double(fields[1]), seconds.isFinite, seconds >= 0 {
            out[String(fields[0])] = seconds
        }
    }
    return out
}

/// 写回各组用时(先写临时文件再改名,几个 selftest 同时跑也不会读到半份)。写不了就算了:下一次照表序起。
func saveGroupDurations(_ durations: [String: Double], to file: URL) {
    let text = durations.sorted { $0.key < $1.key }
        .map { "\($0.key)\t\(String(format: "%.2f", $0.value))" }.joined(separator: "\n") + "\n"
    try? text.write(to: file, atomically: true, encoding: .utf8)
}
