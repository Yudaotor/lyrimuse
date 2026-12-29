# Lyrimuse

原生 macOS 菜单栏 + 悬浮歌词窗口，跟着 Apple Music、QQ 音乐、网易云音乐或 Spotify 播放实时
显示逐字同步歌词（也可以选"自动识别"，跟随 macOS 当前系统级 Now Playing 焦点），显示成一个
常驻置顶、跨 Space 的小悬浮窗、灵动岛胶囊，或者一个正经的可缩放"歌词窗口"——类似网易云/
QQ音乐桌面客户端的"桌面歌词"。另外还有一个"歌词管理"窗口，可以查看/手改/删除/重新搜索每
首歌的歌词候选。

App 从本机播放器读取状态,从 `../lyrimuse-engine/` 写入的缓存读取歌词。Apple Music、Spotify、Kaset 和 VOX
可通过 AppleScript 读取和控制,需要「自动化」权限;其余内置播放器的基础曲目信息通过系统级 MediaRemote
读取,不需要权限。引擎随 `.app` 打包,负责联网查歌词和封面,常驻服务在引导或设置中启用。

QQ 音乐、网易云音乐、酷狗音乐、酷我音乐、波点音乐、汽水音乐和 Amazon Music 的随机、循环、喜欢这类按键,以及 Reamp、foobar2000、Cog 的随机、循环和音量,Any Listen 的随机、循环、喜欢,要读、按播放器
自己的界面,需要「辅助功能」权限(Any Listen 按它网页播放条上的键,`AnyListenControls`);Reamp 暂停着重新打开同一首时,读它的进度条认出是从头放,也用这份权限。Pine Player 报的进度只到整秒,
跳转、恢复之后读它界面上的进度条把位置补准(`PinePlayhead`),也用这份权限。Cog 每来一份新锚点就读它窗口里的 Position 滑块把位置补准(`CogPlayhead`),同样用这份权限。IINA 开播、改速之后读它窗口里的进度滑块把位置补准(`IINAPlayhead`),同样用这份权限。系统的「正在播放」被别的 App(浏览器视频)占着时,QQ 音乐 / 网易云 / 酷我 / Pine Player / foobar2000 / Cog 的播放 / 暂停、上一首、
下一首改按它们自己菜单栏里的项、IINA 改按它音乐模式窗口里的键、波点改按它播放条上的键(`BodianControls`)、Any Listen 改按它网页播放条上的键(`PlaybackMenuControl`),也用这份权限,IINA 只开着视频窗口时、
Any Listen 的网页树从没建好过而窗口又被盖满时三键画灰;
IINA 的循环读它菜单里的勾、按音乐模式窗口里的循环键(`IINAControls`),同样用这份权限;没授权时按这几颗键打开设置的播放器页。
VLC 的位置按系统那份整秒读数逐份收窄(`VLCPlayhead`),不读界面;随机、两种循环读写它菜单「播放」里三项的勾(`VLCMenuControl`)、
待播读它主窗口的播放列表(`VLCPlaylist`),也用这份权限,但只在已授权时读,没授权两颗键不显示、待播退回同专辑预取,不弹框。
音量、焦点被占时的播放 / 暂停、上一首、下一首和停播页「继续播放」发它自己的
AppleScript,要「自动化」权限;没授权时后台不读音量、不替用户弹授权框。
Spotify 的播客单集当有声内容显示单集名、节目名和封面,不搜歌词、不记收听;Spotify 自己下载到本机的同步文字稿逐词显示(`SpotifyEpisodes`,引擎读)。网页版同样:单集按页面播放器状态认(`SpotifyWebEpisodeProbe`),文字稿只读页面自己下载好的那份;Firefox 系浏览器要 1.0.4 起的扩展。
macOS 自带的「播客」(Apple Podcasts)只读系统会话、不要权限;它放的全是播客单集,整个当没在放音乐:不显示、不搜歌词、不记收听。
Aeri(原名 ytm-rs,Rust 写的 YouTube Music 客户端)读系统会话、不要权限;它「设置 › 连接」里的 Stream Deck 开着时再连它本机的遥控接口,读写随机、循环、喜欢、音量,进度按它报的校准、加载中不走字,认得出 videoId 的播客单集不当歌;换歌、循环回到开头时晚半秒才补的开播锚点挪回换会话那一刻
(`YtmRsSessionAnchor`),待播由引擎读它设置文件里的会话快照(`ytmrsqueue.go`)。
Spotube(曲库由插件提供的开源音乐客户端)只读系统会话、不要权限;加载和恢复时的旧锚点、换歌带过来的旧进度按 `SpotubeSessionAnchor` 换算,放本机文件自然连播时它的会话不换歌名,改按它此刻开着的文件认(`SpotubePlayerInfo`),待播由引擎读它的队列文件(`spotubequeue.go`)。

如果想要跨设备/跨房间同步展示（比如手机上也能看当前播放），或者想把"正在播放"做成一个
公开网页/飞书卡片分享出去，见独立仓库
[Yudaotor/nowplaying-workers](https://github.com/Yudaotor/nowplaying-workers)——那是一套
完全独立、可选的功能，Lyrimuse 只负责单向推送状态给它，不依赖它也能正常显示悬浮歌词。

## 依赖与运行方式

- Swift 工具链（Command Line Tools 自带即可，不需要装完整 Xcode——已实测确认，
  `Package.swift` 用的是纯 SwiftPM 可执行 target，不是 `.xcodeproj`）。
- 2026-07-21 起 `build.sh` 还会额外 `go build` 一份 `../lyrimuse-engine`（工具链取
  `lyrimuse-engine/go.mod` 的 toolchain 行，原因见 `lyrimuse-engine/build.sh` 顶部注释）塞进 `.app` 包里，所以也需要
  本机装了 Go 工具链——这样引擎不再要求用户单独构建/手动装 LaunchAgent，App 自己
  的 `EngineServiceManager.swift` 就能装/卸它（见首次启动引导，或设置的"通用"tab）。
- 2026-07-24 起，构建 QQ 音乐/网易云音乐/Spotify/自动识别这几个播放源的支持需要
  [ungive/media-control](https://github.com/ungive/media-control)（BSD-3-Clause，这几个
  播放源统一走它读取系统级 MediaRemote，不是各自独立集成）——`build.sh` 会把这份二进制
  拷进 `.app` 包（`Contents/Resources/media-control`），最终用户不需要自己装任何东西。
  **不需要提前手动 `brew install media-control`**：2026-07-27 起 `build.sh` 检测到本机
  没装会自动装一次（前提是本机已经装了 Homebrew——Go 工具链那条已经要求了）；如果自动
  安装失败（没网/没装 Homebrew 本身），会打个警告继续构建，只是这次构建出来的 App
  不支持切换到这几个播放源（Apple Music 不受影响）。
- 打包成正经的 `.app`（2026-07-18 起）：`build.sh` 把 release 构建的可执行文件+图标+
  `Info.plist`+引擎二进制组装安装到 `/Applications/Lyrimuse.app`，可以拖进 Dock 当
  启动器双击打开。`Info.plist` 里仍然设 `LSUIElement`，运行期间照旧不占 Dock/Cmd-Tab（跟
  改造前的 `NSApp.setActivationPolicy(.accessory)` 运行时调用双保险）。SwiftPM 给每个
  声明了 `resources` 的 target 生成的 `Bundle.module` 资源包（本地化文案等）按访问器的
  固定查找路径搬到了 `.app` 包根目录，不是常见的 `Contents/Resources/`，细节见 `build.sh`
  里的注释。

## 目录结构

- `Sources/LyrimuseCore/` —— 纯逻辑 library target（歌词解析/网络/进度外推/数据模型），
  不依赖 AppKit/SwiftUI，方便脱离 GUI 单独测试。
- `Sources/lyrimuse/` —— App 本体（菜单栏、悬浮窗、设置面板、开机启动管理）。
- `Sources/lyrimuse-selftest/` —— 手写的极简断言测试(`swift run lyrimuse-selftest`)。
  **这台机器没有完整 Xcode，`XCTest`/`Testing` 两个官方测试框架都用不了**(`swift test` 报
  "no such module")，所以用普通可执行 target + 手写比较代替。

## 构建 / 运行

```bash
./build.sh               # release 构建(本机架构) + 装到 /Applications/Lyrimuse.app + 重启(如果当前有实例在跑)
./build.sh --universal   # 编 arm64 + x86_64 两种都有的包
./build.sh --no-restart  # 只构建
./build.sh --dest <路径> # 组装到指定路径(隐含 --no-restart),package.sh 用
swift run lyrimuse-selftest   # 跑歌词解析器的合成字符串测试
```

发布资产由 `package.sh` 打(输出到 `lyrimuse/dist/`)。它**自己调 `build.sh --universal --dest` 编一次**,
不打包 `/Applications` 那份:

```bash
LYRIMUSE_VERSION=1.2.1 ./package.sh
```

出三个安装包:主包只含 arm64(`Lyrimuse-v*-macos-apple-silicon.*`)、Intel 包只含 x86_64(`Lyrimuse-v*-macos-intel.*`),
各有 zip + sha256 + tar.xz + dmg;兼容包两种都有,只有一个 dmg(`Lyrimuse-v*-macos-universal.dmg`),只给手动下载。
两个单架构包由 `scripts/thin-app.sh` 从兼容包切出来再重签,三个包是同一批机器码。为什么主包
必须彻底不含 x86_64(含了 macOS 27 就会对多数用户弹"需要更新 App"),见 `build.sh` 顶部注释。

打包前有两道**硬闸门**(不是警告):每个二进制的架构必须跟该变体的目标完全一致(缺一半、
或多带一份都拦),以及 `codesign --deep --strict` 必须通过。v1.0.0~v1.2.0 三个版本都在没人
察觉的情况下发成了 arm64-only,这两道闸门就是为此加的。

⚠️ appcast 里主包那条 item 必须带子元素 `<sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>`
——**是 `<item>` 的子元素,不是 `<enclosure>` 的属性**(写成属性解析不报错但匹配不到任何东西)。
少了它,Intel 用户会被自动更新推一个 arm64-only 的包、装上打不开。这一步现在由
`.github/workflows/release.yml` 在 tag push 时自动做;`package.sh` 只出资产、不签名不上传
(Sparkle 的私钥和 GitHub 凭据不该经过打包脚本),它结尾打印的手工步骤是给"不走 CI、在本机
手动发一版"时用的。

## 开机启动

菜单栏里的"开机启动"开关会把一份 LaunchAgent plist 装到 `~/Library/LaunchAgents/` 并
`launchctl bootstrap`（`LoginItemManager.swift` 里现场生成，不依赖仓库里任何模板文件）。
故意不用 `KeepAlive`——这是用户会主动 Cmd-Q 退出的前台 GUI 工具，不是无人值守后台服务，
`KeepAlive=true` 会导致退出后立刻被拉起，体验是错的。打包成 `.app` 之后其实已经满足
`SMAppService` 的前提（plist 放 `Contents/Library/LaunchAgents/`），但沿用已经跑得好好
的经典 LaunchAgent 方案，没有顺带迁移。
