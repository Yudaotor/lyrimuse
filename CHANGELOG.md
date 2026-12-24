# Changelog

Release notes for every published version, newest first. The same text is in
each version's git tag annotation and on its
[GitHub release page](https://github.com/Yudaotor/lyrimuse/releases).

发布日志，最新版在最上面。同一份正文也在对应 git tag 的注释里和
[GitHub Releases 页](https://github.com/Yudaotor/lyrimuse/releases)上。

<!--
  每节正文与对应 tag 注释**逐字一致**——这是 .github/scripts/check_release_tag.sh
  的第 5 条硬校验(正式版 tag),对不上就拒绝构建。v1.7.0 之前两边是各写各的,
  RELEASE_NOTES_v1.7.0.md 比 tag 正文多了一行「## Download / 下载」标题,谁也没发现。

  发版时不要手抄:写好本文件的新一节、提交,再用
      .github/scripts/changelog_section.sh v<版本> > <临时文件>
      git tag -a v<版本> <验证过的 commit> -F <临时文件>
  打 tag。节标题 `## v<版本>` 是抽取脚本的分节边界——正文里别写 `## v<数字>` 开头的行,
  别的 `##` 标题不影响。
  完整流程见 docs/releasing.md。
-->

## v1.16.0

New / 新功能
- Added VLC, ytm-rs, Apple Podcasts, StreetVoice and Bodian Music as
  built-in players, bringing the total to thirty
  新增内置播放器 VLC、ytm-rs、Apple Podcasts（播客）、街声与波点音乐，增至 30 款
- Added support for YouTube Music and Spotify in Firefox, Zen and
  similar browsers through the Lyrimuse Bridge extension
  Firefox、Zen 等火狐系浏览器装上 Lyrimuse 扩展后，也支持网页版的 YouTube Music 和 Spotify
- Added Spotify podcast episodes, in the app and on the web, with
  word-by-word transcripts when available
  支持 Spotify 播客单集（含网页版），有文字稿时逐词显示
- You can now follow Apple Podcasts transcripts word by word when
  Podcasts has saved one
  「播客」已存好文字稿的单集，现在可以逐词显示文字稿
- You can now turn off individual versions of players that come in
  several, such as QQ Music and Kugou
  有多个版本的播放器（如 QQ 音乐、酷狗）现在可以按版本单独关掉
- You can now use Kugou Concept on Apple silicon Macs
  现在支持 Apple 芯片 Mac 上的酷狗概念版
- Added Better Lyrics and Unison as lyrics sources, bringing the total
  to eighteen
  新增歌词来源 Better Lyrics 和 Unison，增至 18 个
- Added Translation Sources, a list where you turn each translator on or
  off and set the order
  新增「翻译来源」列表，每个翻译服务可单独开关、拖动排序
- Added Bergamot, a translator that runs on your Mac with models
  downloaded per language
  新增 Bergamot 本机翻译，模型按语言下载，歌词不出本机
- You can now use your own API key for Microsoft Translator, DeepL,
  Niutrans or Google Cloud Translation
  现在可以填自己的 API Key，使用 Microsoft、DeepL、小牛或 Google 翻译
- Added AI Model translation, with presets for OpenAI, Claude, DeepSeek,
  Qwen and more, plus local models
  新增「大模型」翻译，预设了 OpenAI、Claude、DeepSeek、通义千问等服务，也能用本机模型
- You can now translate Hokkien and colloquial Cantonese lyrics into
  Chinese with AI Model
  闽南语歌词和粤语口语歌词，现在可以用「大模型」翻成中文
- Added Traditional Chinese, Ukrainian and Hindi as translation
  languages, bringing the total to twenty
  译文语言新增繁体中文、乌克兰语和印地语，共 20 种
- Added Hokkien readings in Tâi-lô, taken from lyrics sources or
  generated on your Mac
  新增闽南语读音（台罗），优先用歌词来源自带的，没有时由本机标注
- You can now edit furigana for Japanese songs line by line in the
  Lyrics Manager
  歌词管理里现在可以给日文歌逐句改振假名
- You can now hover a candidate in Search Lyrics to see how it differs
  from the lyrics in use
  「搜索歌词…」里悬停候选，可看到它跟当前歌词差在哪
- Added Title Size to enlarge the song title and artist in the full-size
  lyrics window
  新增「歌名大小」，可放大完整尺寸歌词窗口里的歌名和歌手
- Added Translation Color to floating lyrics, so translations can have a
  color of their own
  悬浮歌词新增「译文颜色」，译文可以单独设颜色
- Added App Icon as a menu bar icon, shown in full color
  菜单栏图标新增彩色的「App 图标」
- You can now use the same quick actions on the notch's last-played card
  as while playing
  灵动岛「上次播放」卡片也能用放歌时的快捷操作
- Added Hide Collapse Button, giving Touch Bar lyrics more room when the
  Control Strip is hidden
  触控栏新增「隐藏收起键」，隐藏功能栏时歌词有更多空间
- You can now choose how long the Touch Bar waits before collapsing when
  paused
  触控栏「暂停时自动收起」可选等 10 秒到 1 分钟
- Added stats, charts, footprint and a listening heatmap to the
  ListenBrainz page, as on Last.fm
  ListenBrainz 页新增统计、榜单、足迹和收听热力图，与 Last.fm 页一致
- You can now love tracks on ListenBrainz, see play counts and delete
  listens
  现在可以在 ListenBrainz 上喜欢歌曲、查看第几次收听、删除收听
- Added Stats Source, so the idle page, notch and menu bar can show
  ListenBrainz stats
  新增「统计来源」，停播页、灵动岛和菜单栏可改读 ListenBrainz 的统计
- Added ListenBrainz's own submission rules: players, matching mode,
  timing and pausing
  ListenBrainz 有了自己的提交规则：播放器、匹配模式、提交时机，也能暂停提交
- You can now backfill this Mac's listens to ListenBrainz and import
  your Last.fm history from a file
  现在可以把本机记录补交到 ListenBrainz，也能从文件导入 Last.fm 历史
- You can now sync listens between Last.fm and ListenBrainz, by hand or
  automatically
  现在可以在 Last.fm 与 ListenBrainz 之间同步收听，手动或自动都行
- Added a warning on the Last.fm row in the sidebar when scrobbling
  stops or falls behind
  侧栏 Last.fm 那一行在 Scrobble 停止或积压时会提示
- Added the built-in API key's Pro end date to the Last.fm page, with a
  note on what Pro is for
  Last.fm 页显示内置 API Key 的 Pro 到期日，并说明 Pro 管什么
- Added keyboard shortcuts to copy the current lyric, skip ten seconds
  or move between lines
  快捷键新增六项：拷贝当前歌词、快退和快进 10 秒、重听这句、上一句、下一句
- Added Update Source to get updates from Cloudflare or GitHub, or
  switch between them automatically
  新增「更新源」：Cloudflare、GitHub，或自动切换

Improved / 改进
- Improved the wide idle page in the lyrics window with a record card, a
  stats card and an album wall
  歌词窗口的宽版停播页改版：唱片卡、统计卡和唱片墙
- Moved ListenBrainz out of Labs to Linked Platforms in the sidebar,
  next to Discord
  ListenBrainz 移出实验室，和 Discord 一起放进侧栏「关联平台」
- Improved lyrics matching to find lyrics for more DJ versions and
  covers
  改进歌词匹配：更多 DJ 版和翻唱歌曲能配到歌词
- Improved LRCLIB lyrics to come with word timing for more songs
  来自 LRCLIB 的歌词，有更多歌能逐字显示
- Improved translation to cover songs in the same alphabet, like German
  or Spanish lyrics into English
  改进翻译：德语、西班牙语等跟目标语言同一套字母的歌也会翻译
- Improved machine translations to be kept per language, so switching
  back needs no new translation
  机翻按语言保留，切回之前的译文语言不用重新翻译
- Improved Reading Position so whole-line romanization also goes above
  the lyrics when set to above
  「注音位置」选上方时，整行罗马音也排在原文上面
- Improved Japanese readings for kanji-only lines, lines mixed with
  English, and numbers with counters
  改进日文读音：纯汉字的行、夹着英文的行、数字接量词都读得更准
- Improved play counts and charts to combine titles that differ only by
  a film or TV credit
  歌名只差影视出处的，听歌次数和榜单里算同一首
- Improved the Last.fm page and idle page to list this Mac's scrobbles
  when Last.fm stats need Pro
  Last.fm 统计需要 Pro 时，Last.fm 页和停播页改列本机上传的记录
- Improved Listening Reports to use ListenBrainz when reading Last.fm
  data needs Pro
  读取 Last.fm 数据需要 Pro 时，听歌报告改用 ListenBrainz
- Improved software updates to download only what changed where
  possible, for smaller downloads
  软件更新尽量只下载有变化的部分，下载量更小
- Improved the Intel version to be more than a third smaller to download
  Intel 版安装包缩小三分之一以上
- Improved Lyrimuse to use less CPU while music is paused
  暂停播放时 Lyrimuse 占用的 CPU 更少
- Improved memory use by freeing the Lyrics Manager a minute after you
  close it
  关掉歌词管理一分钟后释放它占的内存
- Improved Lyrimuse to do less in the background, especially while the
  screen is locked or asleep
  减少后台活动，锁屏或熄屏时减得更多
- Improved Low Power Mode by pausing background lyrics and cover
  downloads until it is turned off
  低电量模式下暂停后台补歌词、补封面，关掉后接着补
- Improved Accessibility permission on macOS 27.3 to show which players
  Lyrimuse still can't access
  适配 macOS 27.3 的辅助功能按 App 授权，会列出还缺哪几款播放器
- Improved Center on the Touch Bar so lyrics line up with the middle of
  the Mac when expanded
  触控栏「居中」对准机身中线，不再被收起键和封面挤偏
- Improved Settings buttons to use Liquid Glass throughout on macOS 26
  and later
  设置里的按钮统一为液态玻璃样式（macOS 26 及以上）

Fixed / 修复
- Fixed several hangs, including at launch, when opening links, when
  music resumes and while lyrics scroll
  修复几处卡顿，包括启动时、打开链接时、恢复播放时和歌词滚动时
- Fixed a crash with the notch on macOS 27.2
  修复 macOS 27.2 上灵动岛导致的崩溃
- Fixed lyrics running ahead in Kugou, QQ Music, NetEase Cloud Music and
  Soda Music after pausing while another app played
  修复别的 App 在放声音时暂停酷狗、QQ 音乐、网易云或汽水音乐，之后歌词跑快
- Fixed Pine Player and Soda Music starting to play when you click a
  lyric while paused
  修复暂停时点歌词跳转，Pine Player 和汽水音乐会自己放起来
- Fixed progress and lyrics sometimes being off for a few seconds after
  skipping songs in QQ Music
  修复 QQ 音乐切到下一首后，进度和歌词偶尔错几秒
- Fixed wrong song titles and lyrics with the iPad versions of QQ Music
  and NetEase Cloud Music
  修复 iPad 版 QQ 音乐和网易云音乐的歌名、歌词跟正在放的歌对不上
- Fixed repeat modes and some playback controls not working with Pine
  Player 7
  修复 Pine Player 7 的循环模式和部分播放控制不起作用
- Fixed lyrics running one to two seconds late when Spotify plays on
  another device
  修复 Spotify 在别的设备上播放时，歌词晚 1 到 2 秒
- Fixed Spotify lyrics running slightly late on your Mac's built-in
  speakers
  修复用 Mac 内置扬声器放 Spotify 时，歌词略慢于声音
- Fixed the Timing Offset set for Safari having no effect
  修复单独给 Safari 设的「时间轴偏移」不生效
- Fixed menu bar lyrics staying icon-only on a second display with a
  shorter menu bar
  修复副屏菜单栏较矮时，菜单栏歌词一直只剩图标
- Fixed menu bar lyrics flashing when the line or song changes
  修复换句、换歌时菜单栏歌词闪一下
- Fixed the cover and app icon being cut off beside larger notches
  修复刘海较大的 Mac 上，灵动岛的封面和 App 图标被裁掉一截
- Fixed button names in the expanded notch overlapping the lyrics below
  修复灵动岛展开后，按钮名称和下方歌词叠在一起
- Fixed the lyrics window moving from an external display to the main
  screen at launch
  修复启动后歌词窗口从外接屏跑到主屏
- Fixed clicking the Dock icon opening the lyrics window while another
  Lyrimuse window is open
  修复设置等窗口开着时，点 Dock 图标总会弹出歌词窗口
- Fixed sung lines staying highlighted in the Lyrics Manager and Search
  Lyrics previews
  修复歌词管理和「搜索歌词…」预览里唱过的句子一直高亮
- Fixed floating lyrics showing the next line's readings and translation
  in intros with Next Line off
  修复关掉「下一句」后，悬浮歌词的前奏、间奏仍露出下一句的读音和译文
- Fixed rainbow lyrics drawing incorrectly on the OBS page when long
  lines scroll
  修复 OBS 页面上歌词滚动显示时，彩虹颜色画错
- Fixed lyrics matching and search for Apple Music songs playing in
  Dolby Atmos
  修复 Apple Music 放杜比全景声版本时，歌词匹配和搜索按错时长
- Fixed raw code showing as lyrics for local songs with TTML lyrics in
  their tags
  修复本地歌曲标签里存的是 TTML 歌词时，显示成一堆代码
- Fixed hand-edited romanization of Japanese songs being ignored in the
  lyrics
  修复日文歌手动改过的罗马音，歌词里仍显示自动生成的
- Fixed translations landing on the wrong line when a lyric repeats or
  its timing is edited
  修复歌词句重复出现或改过时间后，译文配错行
- Fixed the translation language pack count showing languages as
  downloaded when they weren't
  修复翻译语言包读数把没装的语言也算成已下载
- Fixed Favorite marking the next song when clicked just as the track
  changes
  修复换歌那一刻点「喜欢」，标到了下一首上
- Fixed Amazon Music songs showing as favorites when they are only in a
  playlist you follow
  修复 Amazon Music 里只是出现在关注歌单中的歌，也显示成已喜欢
- Fixed album notes often missing for Kuwo Music songs with Chinese
  titles
  修复酷我音乐的中文歌经常不显示专辑介绍
- Fixed Music, Safari and Spotify permissions showing as denied after
  Lyrimuse runs for a long time
  修复 Lyrimuse 长时间运行后，音乐、Safari 和 Spotify 的权限误报已拒绝
- Fixed Software Update saying you're up to date after a check or
  download failed
  修复检查或下载失败后，「软件更新」仍显示已是最新版本
- Fixed volume and progress missing from the Touch Bar's More page when
  the Control Strip is shown
  修复功能栏显示时，触控栏「更多」页的音量和进度条消失
- Fixed a gray frame around the app icon in large Finder icons and Quick
  Look
  修复访达大图标和快速查看里，App 图标外多出一圈灰框

| Chip / 芯片 | dmg | zip |
|---|---|---|
| **Apple Silicon** (M1 and later, recommended) / **Apple M 系列**（推荐） | [Lyrimuse-v1.16.0-macos.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.16.0/Lyrimuse-v1.16.0-macos.dmg) | [Lyrimuse-v1.16.0-macos.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.16.0/Lyrimuse-v1.16.0-macos.zip) |
| **Intel** / **Intel 芯片** | [Lyrimuse-v1.16.0-macos-intel.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.16.0/Lyrimuse-v1.16.0-macos-intel.dmg) | [Lyrimuse-v1.16.0-macos-intel.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.16.0/Lyrimuse-v1.16.0-macos-intel.zip) |
| Both, for installing on several different Macs. Most people don't need it: larger, and macOS 27 on Apple Silicon may show a compatibility warning / 两者兼容，给多台不同的 Mac 统一安装用。一般不需要：文件更大，Apple 芯片的 macOS 27 可能弹系统提示 | [Lyrimuse-v1.16.0-macos-universal.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.16.0/Lyrimuse-v1.16.0-macos-universal.dmg) | — |

Not sure which one? Check your chip under **About This Mac**.
不确定该下哪个？打开「关于本机」看芯片是 Apple M… 还是 Intel Core…

Contributors / 贡献者
- Thanks to @isaleafa for their first contribution, reducing CPU use
  while music is paused (#130)
  感谢 @isaleafa 的首次贡献，降低暂停播放时的 CPU 占用（#130）
- Thanks to @Zzgb for their first contribution, calibrating Touch Bar
  Center to the middle of the Mac (#132)
  感谢 @Zzgb 的首次贡献，按真机校准触控栏「居中」对准机身中线（#132）
- Thanks to @jayhbpbing95-commits for their first contribution, adding
  StreetVoice as a built-in player (#139)
  感谢 @jayhbpbing95-commits 的首次贡献，把街声接成内置播放器（#139）
- Thanks to @Maker-Wen for their first contribution, adding a custom
  translation color to floating lyrics (#145)
  感谢 @Maker-Wen 的首次贡献，给悬浮歌词加上自定义译文颜色（#145）

476 commits since v1.15.1.

**Full Changelog**: https://github.com/Yudaotor/lyrimuse/compare/v1.15.1...v1.16.0

## v1.15.1

Improved / 改进
- Updated Sparkle, the framework behind software updates, to 2.10.1
  负责软件更新的 Sparkle 升级到 2.10.1

Fixed / 修复
- Fixed the menu bar staying icon-only after briefly running out of room
  for lyrics
  修复菜单栏一时放不下歌词后，就一直只剩图标

| Chip / 芯片 | dmg | zip |
|---|---|---|
| **Apple Silicon** (M1 and later, recommended) / **Apple M 系列**（推荐） | [Lyrimuse-v1.15.1-macos.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.15.1/Lyrimuse-v1.15.1-macos.dmg) | [Lyrimuse-v1.15.1-macos.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.15.1/Lyrimuse-v1.15.1-macos.zip) |
| **Intel** / **Intel 芯片**（也能在 Apple Silicon 上跑，但体积更大、没必要） | [Lyrimuse-v1.15.1-macos-intel.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.15.1/Lyrimuse-v1.15.1-macos-intel.dmg) | [Lyrimuse-v1.15.1-macos-intel.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.15.1/Lyrimuse-v1.15.1-macos-intel.zip) |

Not sure which one? Check your chip under **About This Mac**.
不确定该下哪个？打开「关于本机」看芯片是 Apple M… 还是 Intel Core…

Contributors / 贡献者
- Thanks to @go1f for their first contribution, updating Sparkle to 2.10.1
  (#118)
  感谢 @go1f 的首次贡献，将 Sparkle 升级到 2.10.1（#118）

8 commits since v1.15.0.

## v1.15.0

New / 新功能
- Added Serato DJ, IINA and any-listen as built-in players, bringing the
  total to twenty-five
  新增内置播放器 Serato DJ、IINA 与 any-listen，增至 25 款
- Added Custom Lyrics Sources to Labs, letting you add scripts as lyrics
  sources
  实验室新增「自定义歌词来源」，可添加脚本作为歌词来源
- Added Show Lyrics In for the notch: below, in the ears beside the notch,
  in the middle or hidden
  灵动岛新增「歌词放在」：下方、两耳、中间或不显示
- Added Default, Minimal, Flush and Full style presets for the notch, plus
  your own
  灵动岛新增样式预设：默认、极简、贴顶、完整，也可保存自己的
- You can now click the audio wave in the expanded notch to switch output
  devices and change volume
  点灵动岛展开后的音浪，可切换输出设备、调节音量
- You can now edit the expanded notch's quick action buttons in place by
  long-pressing or right-clicking
  灵动岛展开后的快捷按钮可就地编辑，长按或右键即可增删、换位
- Added an Open Menu Bar Panel button to the notch, opening the panel
  right below it
  灵动岛新增「打开菜单栏面板」按钮，面板就在灵动岛下方弹出
- Added font scale, spacing, dimming and blur controls to the full-size
  lyrics window
  完整尺寸的歌词窗口新增字号缩放、间距、变暗与模糊调节
- You can now set the font, weight and color of romanization and
  translation in the lyrics window
  歌词窗口的读音与译文可单独设置字体、粗细和颜色
- Added Reading Position to show per-word readings such as furigana and
  pinyin above the text
  新增「注音位置」，假名、拼音等逐字读音可标在字的上方
- You can now arrange the menu bar panel's tiles in Settings
  设置里也能排列菜单栏面板的格子
- Added a Low Confidence status to the Lyrics Manager for auto-matched
  lyrics worth checking
  歌词管理新增「低可信」状态，方便核对自动匹配的低分歌词
- You can now use YouTube Music and Spotify installed as apps from Chrome,
  Edge or Brave
  从浏览器装成 App 的 YouTube Music 与 Spotify 现在能直接识别
- You can now use Kugou Music's iPad app on Apple silicon Macs
  现在支持 Apple 芯片 Mac 上的酷狗音乐 iPad 版
- You can now sign in to Last.fm without your own API key
  现在无需自己申请 API Key 即可登录 Last.fm
- Added a dot on the menu bar icon and a notification when an update is
  waiting
  有更新等着安装时，菜单栏图标显示红点并发送通知

Improved / 改进
- Improved software updates to install automatically when you're away and
  nothing is playing
  软件更新会在你离开、没在放歌时自动装好
- Improved lyrics matching, with fewer lyrics from another version or
  song; affected songs are rematched
  改进歌词匹配，更少配到别的版本或别的歌，受影响的歌会自动重配
- Improved songs in non-Latin scripts to prefer lyrics in their own script
  over romanized copies
  非拉丁文字的歌优先用原文歌词，而不是拉丁字母转写
- Improved switching off a lyrics source so it's no longer contacted for
  links, covers or notes
  关掉的歌词来源不再被用来查链接、封面和简介
- Improved floating lyrics and the pinned mini window to stay above
  borderless full-screen games
  悬浮歌词和置顶的迷你窗口会显示在无边框全屏游戏之上
- Improved the What's New card to appear in your interface language
  本次更新卡片改用你的界面语言显示

Fixed / 修复
- Fixed several hangs, mostly right after launch or after waking from
  sleep
  修复几处卡顿，多在刚启动或唤醒之后
- Fixed the notch disappearing after switching to another desktop
  修复切换桌面后灵动岛消失
- Fixed Lyrimuse disappearing from a crowded menu bar when lyrics are set
  to Beside Icon
  修复菜单栏较挤时，「图标旁」的歌词连同图标一起消失
- Fixed floating lyrics placed beside the Dock moving above it after a
  restart
  修复放在 Dock 旁的悬浮歌词重启后被挪到 Dock 上方
- Fixed text running into readings or the intro dots in floating lyrics
  and OBS with negative spacing
  修复负间距下悬浮歌词和 OBS 的文字压到读音或前奏圆点上
- Fixed lyrics running ahead while a web player is buffering
  修复网页播放器缓冲时歌词仍往前走
- Fixed lyrics timing for YouTube Music and Spotify on the web after their
  site updates
  修复 YouTube Music 与 Spotify 网页版改版后歌词时间不准
- Fixed Arabic, Hebrew, Hindi and emoji lyrics displaying incorrectly in
  some places
  修复阿拉伯语、希伯来语、印地语和 emoji 歌词显示错乱
- Fixed garbled text appearing next to titles and artists read from some
  local files
  修复部分本机歌曲的歌名、歌手旁多出一段乱码
- Fixed Last.fm showing scrobbling as paused when only its stats features
  need Pro
  修复 Last.fm 只是统计类功能需要 Pro 时，也显示 Scrobble 已暂停
- Fixed ListenBrainz still showing a token as invalid after you replace it
  修复更换 ListenBrainz Token 后仍提示已失效
- Fixed Check for Updates getting stuck when a new version had already
  been found
  修复已发现新版本时再点「检查更新」会一直卡住

| Chip / 芯片 | dmg | zip |
|---|---|---|
| **Apple Silicon** (M1 and later, recommended) / **Apple M 系列**（推荐） | [Lyrimuse-v1.15.0-macos.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.15.0/Lyrimuse-v1.15.0-macos.dmg) | [Lyrimuse-v1.15.0-macos.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.15.0/Lyrimuse-v1.15.0-macos.zip) |
| **Intel** / **Intel 芯片**（也能在 Apple Silicon 上跑，但体积更大、没必要） | [Lyrimuse-v1.15.0-macos-intel.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.15.0/Lyrimuse-v1.15.0-macos-intel.dmg) | [Lyrimuse-v1.15.0-macos-intel.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.15.0/Lyrimuse-v1.15.0-macos-intel.zip) |

Not sure which one? Check your chip under **About This Mac**.
不确定该下哪个？打开「关于本机」看芯片是 Apple M… 还是 Intel Core…

Contributors / 贡献者
- Thanks to @Wason-dev for their first contribution, fixing the notch
  disappearing after switching desktops (#108)
  感谢 @Wason-dev 的首次贡献，修复切换桌面后灵动岛消失（#108）
- Thanks to @yongchaowang17-ui for their first contribution, adding
  any-listen as a built-in player (#115)
  感谢 @yongchaowang17-ui 的首次贡献，新增内置播放器 any-listen（#115）

460 commits since v1.14.0.

**Full Changelog**: https://github.com/Yudaotor/lyrimuse/compare/v1.14.0...v1.15.0

## v1.14.0

New / 新功能
- Added Türkçe and हिन्दी as interface languages, bringing the total to
  sixteen
  新增土耳其语与印地语界面，界面语言增至 16 种
- Added Kuwo Music and Cog as built-in players, bringing the total to
  twenty-two
  新增内置播放器酷我音乐与 Cog，内置播放器增至 22 款
- Added Zing MP3 as a lyric source, with word-by-word lyrics for
  Vietnamese songs
  新增歌词源 Zing MP3，越南语歌可用上逐字歌词
- Added Megalobiz as a lyric source, bringing the total to sixteen
  新增歌词源 Megalobiz，歌词源增至 16 个
- You can now write lyrics into song files from the Lyrics Manager, or
  automatically through Labs
  歌词管理可以把歌词写进歌曲文件，也可在实验室里开启自动写入
- Added Undo after picking a search result, saving, rematching or marking
  songs as instrumental
  采用搜索到的歌词、保存修改、重新自动匹配或标为纯音乐后可撤销
- Added Move with the Music, letting the notch audio wave follow the
  music you hear
  灵动岛音浪新增「跟随音乐跳动」，随播放器真实的声音跳动
- You can now pick a custom lyrics color for the notch
  灵动岛的歌词颜色可以自定义
- You can now show the next line in the notch and menu bar when a song
  lacks translation or reading
  灵动岛与菜单栏的副行在这首没有译文或读音时，可改显示下一句
- Added Keep Lyrics When Paused, so the menu bar stays on the current line
  菜单栏新增「暂停时保留歌词」，暂停时停在当前这一句
- You can now scroll over the panel's Sound tile to change the volume
  在菜单栏面板的「声音」格上滚动即可调节音量
- Added a Text Opacity slider for floating lyrics
  悬浮歌词新增「文字不透明度」滑杆
- You can now set the floating lyrics outline to Thin, Standard or Thick
  悬浮歌词的描边粗细可选偏细、标准、偏粗
- Added Show Title When No Lyrics to floating lyrics
  悬浮歌词新增「无歌词时显示歌名」，没有歌词时显示歌名与歌手
- Added Hide in Screenshots and Hide During Ads to the mini lyrics window
  迷你歌词窗口新增「截屏时隐藏」与「广告时隐藏」
- You can now choose where the lyrics window's animated artwork comes
  from
  歌词窗口的动态封面可以选择来源
- Added a prompt to move Lyrimuse to Applications when it is opened from
  a disk image
  直接从磁盘映像打开时，会提示移到「应用程序」文件夹
- Added a notice pointing to the QQ Music setting to turn on when its
  songs aren't recognized
  QQ 音乐在放歌却识别不到时，会提示该打开它的哪个设置

Improved / 改进
- Removed Musixmatch as a lyric source; songs that used it, even
  hand-picked ones, switch to other sources automatically
  移除了歌词源 Musixmatch，用它的歌（含手动选定的）会自动改用其他来源
- Improved the Staggered layout to show each line's translation and
  reading
  悬浮歌词「交错」排法下也显示每句的译文与读音
- Improved Animate Icon so the menu bar icon also moves while lyrics are
  shown
  菜单栏「图标动画」在显示歌词时也会律动
- Improved local files to show their embedded cover when the player
  provides none
  播放器不给封面时，本机歌曲改用文件内嵌的封面
- Improved Lyrics Manager speed with large libraries when sorting,
  searching and switching songs
  歌词库很大时，歌词管理的排序、搜索与切换歌曲更快
- Improved Japanese songs to get word-by-word lyrics more often
  日语歌更多用上逐字歌词
- Improved the lyrics window's previous, play and next buttons so they
  are easier to click
  歌词窗口的上一首、播放、下一首按钮更容易点中
- Improved Last.fm: a rejected API key now explains that Last.fm Pro is
  required, and scrobbles are kept until the key works again
  Last.fm 拒收 API Key 时说明需订阅 Last.fm Pro，收听留到恢复后补发
- Improved the Korean and French translations of the interface
  修订韩语与法语界面译文

Fixed / 修复
- Fixed a crash and several hangs, including the menu bar panel freezing
  right after launch
  修复一处崩溃和几处卡顿，包括刚启动时打开菜单栏面板卡住
- Fixed memory use staying high after closing Settings and the Lyrics
  Manager
  修复关闭设置和歌词管理后内存占用不回落
- Fixed choppy lyrics scrolling in the Lyrics Manager and Search for
  Lyrics previews
  修复歌词管理与「搜索候选歌词」里的歌词预览滚动卡顿
- Fixed Settings pages being cut off on the right and the Settings
  window not resizing
  修复设置页右侧被裁掉、设置窗口拖不大
- Fixed the interface appearing in English when the system language is
  Cantonese
  修复系统语言是粤语时界面显示成英文
- Fixed lyrics staying on Searching for lyrics… when the lyrics engine
  isn't running
  修复歌词引擎没运行时一直停在「搜索歌词中…」
- Fixed the lyrics window's title bar not dragging and its window buttons
  jumping or flickering
  修复歌词窗口标题栏拖不动，以及左上角按钮跳动、闪烁
- Fixed Soda Music lyrics not being found, and NetEase Cloud Music
  searches failing in Japan, South Korea and Singapore
  修复搜不到汽水音乐歌词，以及在日韩与新加坡搜不到网易云歌词
- Fixed some Hindi and Thai songs getting the lyrics of a song with a
  similar title
  修复部分印地语、泰语歌匹配到歌名相近的另一首歌的歌词
- Fixed players opened along with Lyrimuse jumping to the front
  修复随 Lyrimuse 一起启动的播放器跳到前台
- Fixed the players' Auto-detect switch not turning off
  修复播放器的「自动识别」开关关不掉
- Fixed the expanded notch's progress bar not showing the played part
  修复灵动岛展开时进度条不显示已播部分

| Chip / 芯片 | dmg | zip |
|---|---|---|
| **Apple Silicon** (M1 and later, recommended) / **Apple M 系列**（推荐） | [Lyrimuse-v1.14.0-macos.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.14.0/Lyrimuse-v1.14.0-macos.dmg) | [Lyrimuse-v1.14.0-macos.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.14.0/Lyrimuse-v1.14.0-macos.zip) |
| **Intel** / **Intel 芯片**（也能在 Apple Silicon 上跑，但体积更大、没必要） | [Lyrimuse-v1.14.0-macos-intel.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.14.0/Lyrimuse-v1.14.0-macos-intel.dmg) | [Lyrimuse-v1.14.0-macos-intel.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.14.0/Lyrimuse-v1.14.0-macos-intel.zip) |

Not sure which one? Check your chip under **About This Mac**.
不确定该下哪个？打开「关于本机」看芯片是 Apple M… 还是 Intel Core…

Contributors / 贡献者
- Thanks to @HeizoFinds for their first contribution, fixing the
  Auto-detect switch and the notch progress bar (#83, #84)
  感谢 @HeizoFinds 的首次贡献，修复「自动识别」开关关不掉和灵动岛进度条不显示已播部分（#83、#84）

265 commits since v1.13.0.

**Full Changelog**: https://github.com/Yudaotor/lyrimuse/compare/v1.13.0...v1.14.0

## v1.13.0

New / 新功能
- Added Italiano, Português (Brasil), Tiếng Việt, Русский, Українська and
  ไทย as interface languages
  新增意大利语、巴西葡萄牙语、越南语、俄语、乌克兰语与泰语界面
- Added a prompt to switch when your system language becomes available,
  if you picked a language by hand
  手动选过界面语言的，升级后有了自己系统语言的界面时会提示改用
- Added Pear Desktop, Swinsian, Plexamp, MyGo Music and Audirvana Studio
  and Origin as built-in players
  内置播放器新增五款：Pear Desktop、Swinsian、Plexamp、MyGo Music，以及 Audirvana（含 Studio 与 Origin 两个版本）
- Added WeRead audiobooks, showing the passage being read as subtitles,
  bringing built-in players to twenty
  新增微信读书听书，正在朗读的段落作为字幕显示，内置播放器增至 20 款
- Added ad skipping, likes and shuffle for Pear Desktop, plus shuffle for
  YouTube Music on the web
  Pear Desktop 支持跳过广告和「喜欢」，它与网页版 YouTube Music 都支持随机播放
- Added lyrics from local files, likes and upcoming-song prefetching for
  MyGo Music
  MyGo Music 放本机文件时可用文件旁的 .lrc 与内嵌歌词，支持「喜欢」，并会预先解析接下来的歌
- You can now customize the menu bar panel like Control Center: arrange,
  resize, add and remove tiles
  菜单栏面板可以像「控制中心」一样自定义：拖动排列、调整大小、添加或移除格子，正在播放卡片也是其中一格
- Added more panel tiles, including Sound, Today, translation, readings,
  font size and lyrics window controls
  新增「声音」「今日收听」、显示译文、显示读音、字号、歌词窗口置顶与全屏等面板格子
- You can now customize the panel's bottom bar and long-press the newer
  tiles for quick settings
  面板底栏的项目可以增删、排序，新增的格子也能长按或右键翻面调整设置
- Added keyboard control to the panel, plus a global shortcut to open it
  面板里可以用键盘播放／暂停、切歌、调歌词偏移，并新增打开面板的全局快捷键
- You can now arrange the notch's quick-action buttons in two rows of
  slots, with many more to choose from
  灵动岛展开卡头部的快捷操作可以自己排：两行固定格子、可以留空，可选的按钮也多了很多
- Added an option to stop the keyboard volume keys from showing the notch
  volume banner
  新增「按音量键时提示」开关，关闭后按键盘音量键不再弹出灵动岛的音量横幅
- You can now adjust the size of readings, translations and the next line
  separately
  悬浮歌词的读音、译文与下一句字号可以分别调整
- Added a Staggered next-line layout, alternating the current and next
  line left and right
  悬浮歌词的下一句新增「交错」排法：两句同字号，一左一右轮流唱
- Added a Control Size slider from 100% to 200% to the full lyrics window
  and web lyrics
  歌词窗口完整尺寸新增「控件大小」（100%～200%），网页歌词跟着一起放大
- You can now show the next line on the Touch Bar when a song has no
  translation or reading
  触控栏副行选了译文或读音、这首歌却没有时，可改为显示下一句或只显示歌词
- Added Collapse While Typing, hiding Touch Bar lyrics to reveal typing
  suggestions in text fields
  触控栏新增「输入时收起」，在输入框里打字时收起歌词、露出输入法候选与输入建议
- Added a second search with a different length when no lyrics match the
  player's song length
  搜索候选歌词里没有一条与播放器时长相符时，会换个时长补搜，结果列在「不可用」里并注明时长不符
- Added Arc to the browser menu for web players
  网页播放器的浏览器菜单里重新默认列出 Arc

Improved / 改进
- Improved the panel when nothing is playing, showing the last song in
  the same layout as during playback
  没有在放歌时，菜单栏面板照常显示上一首的封面、歌名、歌词与走带键，并注明上次播放时间
- Improved the next-line preview with per-word readings and the same line
  breaks as when sung
  悬浮歌词的下一句预览也逐词标读音，折行位置与唱到这一句时一致
- Improved Spotify timing so lyrics stay in sync after pausing and when
  switching output devices
  改进 Spotify 的进度：暂停后恢复、切换输出设备后，歌词不再整体偏移
- Improved instrumental detection in Apple Music, QQ Music, Soda Music and
  other players
  改进纯音乐识别：Apple Music 的古典乐不再卡在「搜索中」或误报暂无歌词，QQ 音乐、汽水音乐等刚点播的歌也能认出
- Improved matching for titles in brackets, bilingual titles and concert
  recordings
  改进整串带括号的歌名、外文名在前的双语歌名，以及演唱会录音的歌词匹配
- Improved readings: one syllable per Chinese character, and borrowed
  Japanese kana aligned around digits
  中文与粤语逐字歌词的读音一字对一个音节；借用的日语假名遇到数字等字符也能对齐
- Improved lyric search to show which lyrics are actually in use for the
  playing song
  搜索候选歌词的「当前使用」照实标出正在放的这首实际用的是哪份
- Moved Import File… into the ⋯ menu in the lyric search title bar
  「导入文件…」移入搜索候选歌词标题栏的 ⋯ 菜单
- Improved the icon-only menu bar item to use the standard system width
  菜单栏只显示图标时改用系统标准宽度，不再两侧留空
- Improved Settings layout in longer languages so summaries and values are
  no longer cut off
  设置页在文字较长的语言下，工具栏摘要与数值读数不再被截断
- Moved the no-timestamp note in plain lyrics to the end, in a quieter
  style
  纯文本歌词的「此歌词无时间戳」提示移到末尾并调淡
- Improved responsiveness while dragging sliders and color pickers in
  Settings
  在设置里拖动滑杆和颜色选择器时不再卡顿

Fixed / 修复
- Fixed repeated prompts to access other apps' data, such as when playing
  new songs in QQ Music
  修复播放 QQ 音乐等播放器里没放过的歌时，反复弹窗请求读取其他 App 数据的问题
- Fixed a crash at launch on macOS 15 and earlier with HDR Highlight
  turned on in the lyrics window
  修复 macOS 15 及更早系统上，歌词窗口开着「HDR 高亮」时每次启动都崩溃的问题
- Fixed several rare crashes found through anonymous crash reports
  修复几处偶发崩溃
- Fixed hand-picked lyrics being replaced by the player's own lyrics
  修复手动选定的歌词被换成播放器自家歌词的问题
- Fixed Amazon Music lyrics drifting out of sync after playback stalls
  修复 Amazon Music 卡顿后歌词进度不准的问题
- Fixed lyrics running ahead after resuming on AirPods Max in foobar2000
  and LX Music
  修复在 AirPods Max 上恢复播放后，foobar2000 与洛雪音乐的歌词整体超前的问题
- Fixed songs with a brief second voice being laid out as duets
  修复第二声部只唱很少几句的歌被当成对唱、译文忽左忽中的问题
- Fixed rainbow word-by-word menu bar lyrics highlighting the whole line
  early
  修复菜单栏彩虹色逐字歌词换句时整句提前高亮的问题
- Fixed Fade on Hover dimming floating lyrics when the pointer was over
  blank space beside the text
  修复指针停在悬浮歌词文字两侧的空白处时，「悬停时淡化」就让歌词变淡的问题
- Fixed several lyric import issues, including garbled Japanese and Korean
  files and empty files
  修复歌词导入的几处问题，包括非 UTF-8 的日文、韩文文件乱码，以及空文件被当成歌词
- Fixed the notch shrinking on screens without a notch during ads
  修复没有刘海的屏幕上，广告期间灵动岛缩得很小的问题
- Fixed the pointer not reaching the notch card from below or when moved
  across it
  修复指针从下方移不进灵动岛、横向移过时直接滑过去的问题
- Fixed Settings shifting left when a scroll bar appears
  修复出现滚动条时设置页整体往左挤的问题

| Chip / 芯片 | dmg | zip |
|---|---|---|
| **Apple Silicon** (M1 and later, recommended) / **Apple M 系列**（推荐） | [Lyrimuse-v1.13.0-macos.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.13.0/Lyrimuse-v1.13.0-macos.dmg) | [Lyrimuse-v1.13.0-macos.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.13.0/Lyrimuse-v1.13.0-macos.zip) |
| **Intel** / **Intel 芯片**（也能在 Apple Silicon 上跑，但体积更大、没必要） | [Lyrimuse-v1.13.0-macos-intel.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.13.0/Lyrimuse-v1.13.0-macos-intel.dmg) | [Lyrimuse-v1.13.0-macos-intel.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.13.0/Lyrimuse-v1.13.0-macos-intel.zip) |

Not sure which one? Check your chip under **About This Mac**.
不确定该下哪个？打开「关于本机」看芯片是 Apple M… 还是 Intel Core…

Contributors / 贡献者
- Thanks to @youximi for their first contribution, fixing rainbow menu bar
  lyrics highlighting the whole line early (#69)
  感谢 @youximi 的首次贡献，修复菜单栏彩虹色逐字歌词换句时整句提前高亮的问题（#69）
- Thanks to @wutongyuonce for their contribution, adding MyGo Music and the
  standard icon-only menu bar width (#66, #74)
  感谢 @wutongyuonce 的贡献，接入 MyGo Music，并让只显示图标的菜单栏项改用系统标准宽度（#66、#74）

222 commits since v1.12.0.

**Full Changelog**: https://github.com/Yudaotor/lyrimuse/compare/v1.12.0...v1.13.0

## v1.12.0

New / 新功能
- Added Japanese, Korean, Spanish, French and German as interface
  languages
  新增日语、韩语、西班牙语、法语与德语界面
- Added a What's New card after updates, also available from the menu
  bar right-click menu
  更新后菜单栏面板会提示一次，点开可看本次更新内容；右键菜单里也能随时查看
- Added VOX, Pine Player and foobar2000 as built-in players, bringing the
  total to fourteen
  新增内置播放器 VOX、Pine Player 与 foobar2000，内置播放器增至 14 款
- Added support for the iPad versions of NetEase Cloud Music and QQ Music
  on Apple silicon Macs
  支持在 Apple 芯片 Mac 上运行的 iPad 版网易云音乐与 QQ 音乐
- Added PetitLyrics as the fifteenth lyric source, for word-by-word
  Japanese lyrics
  新增歌词源 PetitLyrics，补充日语歌的逐字歌词，歌词源增至 15 个
- Added readings for 18 more languages, including Russian, Greek, Thai,
  Hindi and Tamil, following each language's official romanization
  新增俄语、希腊语、泰语、印地语、泰米尔语等 18 种语言的读音，按各自的官方转写标准
- Added kana readings for Japanese: hiragana above kanji, in place of
  romaji
  日语读音可改为只给汉字标注平假名
- Added background-vocal lines split out of parentheses for every
  word-timed lyric source, with their own readings
  所有带逐字的歌词源，括号里的和声都会拆成单独的背景人声行，并标注读音
- Added a flowing rainbow lyric color for floating lyrics, the notch, menu
  bar, Touch Bar and OBS
  新增流动的「彩虹」歌词颜色，悬浮歌词、灵动岛、菜单栏、触控栏与 OBS 页都能用
- Added a menu bar center position for lyrics, with a choice of displays
  菜单栏歌词新增「菜单栏正中」位置，可选择显示在哪几块屏幕
- You can now show just the song title, just the translation, or lyrics
  and translation together in the menu bar
  菜单栏可以只显示歌名（可带歌手）、只显示译文，或把译文接在原文后排成一行
- You can now use the current album art as the menu bar icon and choose
  the icon size
  菜单栏图标可换成当前专辑封面，并可调整图标大小
- Added multi-line lyrics to the expanded notch; click a line to jump to it
  灵动岛展开时可显示多行歌词，点一句即可跳到这一句
- Added a notch progress line along the ear edges, play count and player
  modules, and a peek shortcut
  灵动岛新增沿两侧外沿走的进度线、「收听次数」「播放器」模块，以及临时展开灵动岛的快捷键
- Added trackpad gestures on the notch to skip and change volume, plus an
  output device banner
  在灵动岛上双指左右滑动切歌、上下滑动调音量；切换输出设备时显示设备横幅
- You can now show the notch on the active window's display, or on the
  Lock Screen
  灵动岛可以显示在当前窗口所在的屏幕上，也可以在锁屏上显示（默认关闭）
- Added Fade on Hover, a separate expanded background and a last-played
  idle panel to the notch
  灵动岛新增「悬浮淡化」（指针压上歌词行时整行变淡、点击落到下层）、展开时单独的背景，以及显示上次播放歌曲的空闲面板
- Added separate switches to hide floating lyrics and collapse the notch
  during ads
  悬浮歌词与灵动岛新增「广告时隐藏」「广告时收起」开关
- Added lyric sharing: pick up to four lines and save or share them as
  an image card
  新增分享歌词：选 1～4 句生成图片卡片，可拷贝、保存或分享
- Added animated covers from QQ Music, NetEase and Kugou, and an optional
  Spotify Canvas lyrics window background
  新增来自 QQ 音乐、网易云音乐与酷狗音乐的动态封面；歌词窗口可选用 Spotify Canvas 短片当背景（默认关闭，限在 Spotify 中放过的歌）
- Added artist bios from Spotify, and album notes and artist bios from
  Kuwo and Kugou
  新增 Spotify 的歌手简介，以及酷我、酷狗的专辑简介与歌手简介
- You can now use lyrics in or beside local song files in more players,
  and prefer them over online sources
  Apple Music、Spotify、QQ 音乐、网易云音乐、酷狗与洛雪音乐放本机文件时，可用文件旁的 .lrc 和内嵌歌词，并可设为优先使用
- You can now import lyric files or whole folders, keep an import
  library and watch a folder
  可以导入歌词文件或整个文件夹，对上歌词库里的歌；歌词库里还没有的歌先存进导入库，也可以监视一个文件夹
- You can now choose the word-timed lyric file format: TTML, YRC,
  Enhanced LRC, QRC or KRC
  歌词文件夹的逐字歌词可选存为 TTML、YRC、增强 LRC、QRC 或 KRC
- Added a proxy setting that retries overseas lyric sources when direct
  connections fail
  新增代理设置，直连失败时经系统代理、本机代理或指定代理重试海外歌词源
- Added an optional title card to the OBS page, and an IP link QR code
  for Android phones
  OBS 页新增可选的歌名卡（默认不显示）；网页歌词新增 IP 链接的二维码，方便安卓手机扫码
- You can now pick a full, brief or summary listening report per
  channel, or write your own with placeholders
  听歌报告可按渠道选完整、精简、概况三套内容，或用占位符自己写
- Added a Clean Up button in Settings to clear re-downloadable caches
  设置中新增清理缓存，删除可重新获取的封面与查询结果
- Added anonymous usage data, on by default, with no song titles or
  accounts; turn it off in Settings › About
  新增「发送匿名使用数据」（默认开启），用于改进 Lyrimuse，不含歌名和账号；可在 设置 › 关于 › 诊断与数据 中关闭
- Added a QQ group link and a Website button to the About page
  「关于」页新增 QQ 群入口和官网按钮

Improved / 改进
- Moved data, caches and logs into the standard Library folders, and
  account credentials into the Keychain
  数据、缓存与日志分别移至 ~/Library 下的 Application Support、Caches 与 Logs，账号凭据移入登录钥匙串
- Moved Push Alerts out of Labs, with a push time, per-report channels,
  and previews and tests using real data
  推送提醒移出「实验室」，可设推送时间、按档选渠道，预览和发送测试都用这一期的真实数据
- Improved listening reports with comparisons, new artists and listening
  time, in your language and each platform's style
  听歌报告新增与上期对比、新听的歌手、估算时长，随界面语言书写，并按各平台自带的格式排版
- Improved readings: borrowed kana for Japanese, standard Korean rules,
  and Cantonese for colloquial lyrics
  读音更准：日语借用其他源的假名标注，韩语一个音节一格并补齐标准发音规则，粤语口语歌词标粤拼，日文歌里的中文行按中文读
- Improved lyrics by borrowing missing translations and masked words
  from other sources, and removing credit lines
  选中的歌词缺译文或有打码的词时，用其他源中对得上的补回；开头的署名行与影视说明行会被去掉
- Improved exported .roma.lrc files to use the readings shown on screen
  导出的 .roma.lrc 读音文件与屏上显示的读音一致
- Improved matching for Spotify, QQ Music, titles with a version after a
  dash, and NetEase downloads
  改进 Spotify、QQ 音乐、歌名在「 - 」后注明版本的歌曲，以及网易云下载文件（按文件里的歌曲 ID）的歌词匹配
- Improved timing by using a player's own lyrics when other sources run
  offset from its recording
  其他源的时间轴与播放器的录音整体错开时，改用该播放器自家平台的歌词
- Re-search songs without lyrics right away when you turn on a lyric
  source
  开启新的歌词源后，没有歌词的歌曲会立即补搜
- Improved prefetching of upcoming songs for VOX, Pine Player, foobar2000,
  reAMP, KKBOX and QQ Music
  VOX、Pine Player、foobar2000、reAMP、KKBOX 与 QQ 音乐会按播放列表和循环模式预先解析接下来的歌
- Extended the idle page's Resume button to Kugou, QQ Music, NetEase,
  LX Music, Pine Player and foobar2000
  停播页的「继续播放」新增支持酷狗、QQ 音乐、网易云音乐、洛雪音乐、Pine Player 与 foobar2000
- Improved control of Kugou and reAMP while another app holds media
  focus, and added reAMP volume
  媒体焦点被其他 App 占用时也能控制酷狗与 reAMP，并可调节 reAMP 音量
- Improved Spotify Web playback position to millisecond precision
  Spotify 网页版的播放进度精确到毫秒
- Improved Kugou audiobooks and crosstalk so they are treated as spoken
  audio, not songs
  酷狗听书中的有声书和相声按语音内容处理，不再当作歌曲
- Improved web lyrics with a full-screen phone layout and smoother video
  in Firefox and Chrome
  网页歌词在手机上铺满全屏、竖放时播放器在上；Firefox 与 Chrome 从局域网打开时画面更流畅
- Improved Settings by warning when the firewall blocks other devices
  from web lyrics
  系统防火墙挡住其他设备打开网页歌词时，设置中会给出提示
- Improved wording, grouping and layout across Settings, with the Lyrics
  page reorganized by purpose
  设置各页的文案、分组与排版全面梳理，歌词设置页按用途重新分组，「语言」拆成译文、简繁与读音三张卡片
- Removed the lyric source health warnings from the sources grid
  歌词来源格上不再显示近况提醒
- Improved the lyrics window's album art background to match Apple
  Music's Now Playing look
  歌词窗口的封面背景改用 Apple Music 播放页的做法，层次更接近
- You can now hide the mini window's progress bar, or the whole window
  for instrumentals
  迷你歌词窗口可以隐藏底部的进度条，也可以在纯音乐或没有歌词时整个隐藏
- Improved the notch with smoother curved edges and better alignment in
  the expanded view
  灵动岛边缘的弧线更平滑，展开态的各块内容对齐
- Improved the lyrics manager preview with smoother scrolling and word
  fill from the first word
  歌词管理预览的滚动更平滑，逐字染色从第一个字开始
- Improved the menu bar editor: click the preview to open settings, and
  alignment in adaptive width
  菜单栏编辑台的预览可点开对应设置，自适应宽度下也能选对齐方式

Fixed / 修复
- Fixed a repeated prompt asking to access other apps' data after
  updating to 1.11.0
  修复升级到 1.11.0 后反复弹窗请求读取其他 App 数据的问题
- Fixed Launch with Player not recognizing players with Chinese names
  修复「跟随播放器启动」认不出中文名播放器的问题
- Fixed Lyrimuse not quitting with the player, and Spotify, Apple Music
  or Kaset reopening after you quit them
  修复开启「跟随播放器退出」后 Lyrimuse 不退出，以及退出 Spotify、Apple Music 或 Kaset 后又被重新打开的问题
- Fixed the website builds of NetEase, QQ Music and Soda Music not being
  read, and wrong disk access prompts
  修复读不到官网版网易云、QQ 音乐、汽水音乐，以及误报要开完全磁盘访问的问题
- Fixed the wrong player taking over when system focus sat on a paused
  player
  修复系统焦点停在暂停的播放器上时，正在播放的播放器反而被忽略的问题
- Fixed Apple Music library songs missing Apple Music's own lyrics, and
  Dolby Atmos timing
  修复 Apple Music 从资料库播放的歌曲用不上自家歌词，以及杜比全景声歌曲的歌词时间不准
- Fixed music videos in Spotify and NetEase Cloud Music being treated as
  songs
  修复 Spotify 与网易云音乐播放 MV 时被当成歌曲匹配歌词的问题
- Fixed Soda Music lyrics running about 0.4 seconds late in the first
  songs
  修复汽水音乐开头几首歌词整体晚约 0.4 秒的问题
- Fixed lyrics occasionally being swapped for a live or different
  version in the background
  修复歌词偶尔在后台被换成现场版等其他版本的问题
- Fixed lyrics running slightly late when several sources had the same
  text
  修复几个源歌词内容相同时，偶尔选中时间稍慢那份的问题
- Fixed title and artist header lines showing as the first lyric line
  修复「歌曲名」「歌手名」抬头行被显示成第一句歌词的问题
- Fixed right-to-left lyrics running backwards and Thai tone marks being
  clipped in word-by-word lines
  修复逐字歌词里阿拉伯语、希伯来语等从右往左的方向反了，以及泰文叠加的声调符号等字形被削掉
- Fixed per-word readings not lining up under the words, in the app and
  on the OBS page
  修复逐词读音在歌词与 OBS 页面上对不齐的问题
- Fixed local .lrc files showing only the translation, timestamps as
  text, or garbled Big5 characters
  修复本地 .lrc 文件中外双语只显示译文、逐字写法的时间标记显示成文字，以及 Big5 编码的繁体乱码
- Fixed a false unsaved-changes prompt in the lyrics manager
  修复歌词管理误报「有未保存的修改」
- Fixed menu bar lyrics pausing while a menu was open
  修复菜单打开时菜单栏歌词停住不换句
- Fixed the close button on other displays' notches and lines without
  word timing jumping back
  修复其他屏幕上的灵动岛关不掉，以及无逐字时间的长句跳回句首
- Fixed Touch Bar and web lyrics running on briefly after pausing
  修复暂停后触控栏和网页歌词还会多走一小段
- Fixed listen numbers disappearing on later pages of recent Last.fm
  scrobbles
  修复 Last.fm 最近记录翻到后面几页时「第 N 次听」不显示的问题
- Fixed Settings sometimes opening as an invisible window
  修复设置窗口偶尔打开后看不见的问题

| Chip / 芯片 | dmg | zip |
|---|---|---|
| **Apple Silicon** (M1 and later, recommended) / **Apple M 系列**（推荐） | [Lyrimuse-v1.12.0-macos.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.12.0/Lyrimuse-v1.12.0-macos.dmg) | [Lyrimuse-v1.12.0-macos.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.12.0/Lyrimuse-v1.12.0-macos.zip) |
| **Intel** / **Intel 芯片**（也能在 Apple Silicon 上跑，但体积更大、没必要） | [Lyrimuse-v1.12.0-macos-intel.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.12.0/Lyrimuse-v1.12.0-macos-intel.dmg) | [Lyrimuse-v1.12.0-macos-intel.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.12.0/Lyrimuse-v1.12.0-macos-intel.zip) |

Not sure which one? Check your chip under **About This Mac**.
不确定该下哪个？打开「关于本机」看芯片是 Apple M… 还是 Intel Core…

493 commits since v1.11.0.

**Full Changelog**: https://github.com/Yudaotor/lyrimuse/compare/v1.11.0...v1.12.0

## v1.11.0

New / 新功能
- Redesigned Settings, the menu bar panel, the lyrics window, the lyrics
  manager and onboarding with Liquid Glass on macOS 26
  在 macOS 26 上，设置、菜单栏面板、歌词窗口、歌词管理与首次引导全面改用液态玻璃设计
- Added web lyrics (Beta): use a phone or tablet as a second screen
  with controls, or show lyrics in OBS
  新增网页歌词（Beta）：手机、平板可当副屏显示歌词并控制播放，也能作为 OBS 浏览器源叠加到直播画面
- Lyrimuse now treats the same song across players and versions as
  one, sharing lyrics, corrections and play counts
  同一首歌在不同播放器、不同版本下会识别为同一首，共用歌词与人工修正，播放次数合并统计
- Added Entries for This Song to the lyrics manager, with line-by-line
  comparison and splitting
  歌词管理新增「同曲条目」，可逐行对比各条目的歌词，识别错的可以拆分
- Added LX Music and reAMP as built-in players
  新增内置播放器洛雪音乐与 reAMP
- Added Naver VIBE and Genie as lyric sources, filling gaps for Korean
  songs
  新增歌词源 Naver VIBE 与 Genie，补齐韩语歌曲的歌词，歌词源增至 14 个
- Added Favorite for NetEase Cloud Music, QQ Music, Kugou Music, Amazon
  Music and Soda Music
  网易云音乐、QQ 音乐、酷狗音乐、Amazon Music 与汽水音乐支持喜欢
- You can now control QQ Music, NetEase Cloud Music and Soda Music while
  another app holds media focus
  其他 App 占用媒体焦点时，也能控制 QQ 音乐、网易云音乐与汽水音乐的播放
- Added hotkeys to hide or restore all lyrics, favorite the current song
  and switch to the player
  新增全局快捷键：隐藏 / 恢复全部歌词、喜欢当前歌曲、切换到播放器
- The floating lyrics can now follow the screen of the active window
  悬浮歌词可以跟随当前窗口所在的屏幕
- Added options to hide the floating lyrics for instrumentals, songs
  without lyrics or full-screen apps
  悬浮歌词新增纯音乐 / 无歌词时隐藏、所在屏幕有 App 全屏时隐藏
- The Dynamic Island can collapse its lyric row for instrumentals, and
  its expanded view adds Favorite
  灵动岛新增「纯音乐 / 无歌词时收起歌词行」，展开后新增喜欢按钮
- You can now resize the floating lyrics with ⌘ and scroll, or with
  hotkeys
  现在可以按住 ⌘ 滚动，或用快捷键调整悬浮歌词字号
- Added karaoke, font weight, sung color, alignment and HDR Highlight to
  the full-size lyrics window
  完整尺寸的歌词窗口新增逐字卡拉OK、字重、已唱颜色、对齐方式与「HDR 高亮」
- The mini lyrics window can now hide when paused or in full screen,
  and let clicks through when faded
  迷你歌词窗口可在暂停或全屏时隐藏，淡化时点按可穿透到下方窗口
- Added auto expand and collapse, a More page, lyrics color and dimmed
  text brightness to Touch Bar lyrics
  触控栏歌词新增自动展开与收起、「更多」页面，以及歌词颜色与暗部亮度
- Discord can now show the current lyric line and buttons, with options
  for layout and hiding the song
  Discord 状态可显示当前这句歌词与按钮，排法可调，也可以不显示是哪首歌
- Pushes can now go to several channels, with Send Test, Delivery
  History and Resend, adding ntfy, Slack and webhooks
  推送可同时发往多个渠道，可发送测试、查看推送记录并重发失败的推送，新增 ntfy、Slack 与通用 Webhook
- Added a Light, Dark or Automatic appearance setting
  新增外观设置：浅色、深色或跟随系统
- Added a Deep Links card, and Shortcuts can now get the playing song
  through x-callback-url
  新增「深度链接」卡片，快捷指令可通过 x-callback-url 取回正在播放的歌曲
- Long-press or right-click the Lyrics Manager tile in the menu bar
  panel to search or re-match the song
  菜单栏面板的「歌词管理」那一格长按或右键，可直接为当前歌曲搜索歌词或重新匹配
- Added a feature list to About, plus links to the Discord and Telegram
  communities
  「关于」新增功能清单，以及 Discord 社区与 Telegram 群组入口
- Click a day in the Last.fm heatmap to see that day's most played songs
  点按 Last.fm 热力图中的某一天，可查看当天听得最多的歌曲
- Added a lyre intro animation to the first-run guide
  首次启动引导新增竖琴开场动画
- Settings now says which folder stops the lyrics engine from starting
  and how to fix it
  歌词引擎无法启动时，设置会指出是哪个文件夹的问题并给出修复命令

Improved / 改进
- Cut the dmg download to about half its size and updates by about a
  third
  安装包体积减半，自动更新的下载量减少约三分之一
- Entries of the same song share lyrics by default, which you can turn
  off in Settings
  同一首歌的各条目默认共用歌词，可在设置中关闭「同曲条目共用歌词」改为各自匹配
- The lyrics engine writes over 80% less to disk during playback and
  uses about a third less memory
  播放时歌词引擎的磁盘写入减少八成以上，内存占用减少约三分之一
- Reworked the menu bar right-click menu with a lyrics offset row, quick
  toggles and a Help submenu
  重做菜单栏右键菜单：顶部可直接调整歌词偏移，新增快捷开关，「反馈问题」与「重新运行设置引导」移进「帮助」子菜单
- The lyrics offset and font size can now be adjusted in the floating
  lyrics gear menu
  悬浮歌词的齿轮菜单中可直接调整歌词偏移与字号
- The menu bar panel now opens song, artist and album notes from its
  header
  菜单栏面板顶部可直接打开歌曲、歌手与专辑简介
- Search Lyrics now opens one window from every entry, showing the
  lyrics in use first for side-by-side comparison
  各处的「搜索歌词」都打开同一扇独立窗口，先显示正在使用的歌词，并可与候选逐行对比
- Improved lyrics matching for translated titles, character versions and
  off-vocal tracks
  提升歌词匹配：可找到以译名播放的歌曲，能区分角色版，并识别 Off Vocal 伴奏
- Improved original title lookup for Chinese songs from Taiwan and Hong
  Kong
  提升台湾、香港地区中文歌曲原名的查找
- More sources now find lyrics for songs few sources have, such as titles
  with guest credits
  少有来源收录的歌曲能从更多来源找到歌词，例如歌名带合唱嘉宾或数字写法不同的歌
- Lyrics stored by players now share one Player's Own Lyrics row in the
  source order
  各播放器自带的本机歌词合并为歌词源顺序中的一行「播放器自带歌词」，可拖动调整位置
- Lyric sources in Settings now show a description on hover and warn
  when their lyric quality drops
  设置中悬停歌词源可查看简介，某个源近期歌词质量下降时也会提示
- Lyrics now switch less often once a song already has good lyrics
  歌曲已有合适的歌词时，不再频繁换成其他版本
- Lyrics for upcoming songs in NetEase Private FM and Play Next are now
  ready in advance
  网易云私人 FM 与「下一首播放」中的歌曲会提前准备好歌词
- Each album now keeps one consistent cover, and motion artwork stays in
  step with it
  同一张专辑统一使用一张封面，动态封面与之保持一致
- The lyrics manager's scan interval is now adjustable and shows an
  estimated time for finding missing lyrics
  歌词管理可调整扫描间隔，补全缺失歌词时会显示预计用时
- Plays that may not have reached Last.fm are now checked and resent
  automatically
  可能没传到 Last.fm 的收听记录会自动核对并补交
- Reworked the play count breakdown, with a summary and plays grouped by
  month
  重做「第 N 次」收听明细，新增汇总，并按月份分组列出每次播放
- ListenBrainz now warns when your token is rejected and keeps plays it
  could not send
  ListenBrainz 令牌失效时会提醒，发送失败的收听记录会保留下来
- Song, album and artist notes now show right away after a restart
  歌曲、专辑与歌手简介在重启后可立即显示，无需重新联网获取
- The floating lyrics control bar now fits its buttons, taking up less
  space
  悬浮歌词的控制条缩到与按钮一样大，不再多占空间
- Double-click the lyrics window's title bar to zoom or minimize,
  following your system setting
  双击歌词窗口的标题栏可放大或最小化，跟随系统设置
- Added hover and press feedback to menu bar panel tiles, glass menus
  and other clickable items
  菜单栏面板的格子、玻璃菜单等可点按处新增悬停与按下反馈
- The Automation permission prompt now explains why it is needed in your
  system language
  「自动化」权限弹窗的用途说明改为跟随系统语言
- Settings now explains when Full Disk Access or Accessibility stops
  working and how to re-add Lyrimuse
  完全磁盘访问或辅助功能权限失效时，设置会说明原因与重新添加的方法
- Diagnostics exports now hide your Last.fm and ListenBrainz user names
  and relay address
  导出的诊断信息会隐去 Last.fm、ListenBrainz 用户名与中继地址
- Sped up the Settings window, especially the lyrics library page
  提升设置窗口的响应速度，歌词库页面尤为明显

Fixed / 修复
- Fixed credits, section markers and ISRC codes showing as lyrics in
  some songs
  修复部分歌曲把署名、段落标记与 ISRC 编码当作歌词显示的问题
- Fixed podcasts, DJ voiceovers and audiobooks in Spotify, NetEase Cloud
  Music and QQ Music being treated as songs
  修复 Spotify、网易云音乐与 QQ 音乐中的播客、DJ 口播与有声书被当作歌曲处理的问题
- Fixed lyrics timing in QQ Music, NetEase Cloud Music and Kugou Music at
  track starts and after pauses
  修复 QQ 音乐、网易云音乐与酷狗音乐在歌曲开头与暂停恢复后歌词时间不准的问题
- Fixed Apple Music lyrics not advancing when the song duration is
  unavailable
  修复 Apple Music 读不到歌曲时长时歌词不走的问题
- Fixed Dolby Atmos songs in Apple Music missing the spatial audio
  lyrics offset outside radio
  修复 Apple Music 播放杜比全景声歌曲时（电台除外），没有套用空间音频版歌词偏移的问题
- Fixed Amazon Music lyrics timing after seeking, switching output
  devices or playing a video in another app
  修复 Amazon Music 在跳转进度、切换输出设备或其他 App 播放视频后歌词时间不准的问题
- Fixed Amazon Music confusing versions with the same title and missing
  covers for its local lyrics
  修复 Amazon Music 混淆同名的不同版本，以及本机歌词缺少封面的问题
- Fixed a paused Kaset taking over between songs, and Other Apps players
  freezing during browser videos
  修复切歌间隙中暂停着的 Kaset 抢走显示或控制，以及浏览器视频占用焦点时「其他 App」中的播放器歌词停住的问题
- Fixed regular YouTube videos being shown as YouTube Music songs in the
  same browser
  修复同一浏览器中的普通 YouTube 视频被当作 YouTube Music 歌曲显示的问题
- Fixed wrong or missing lyrics with Soda Music 2.9 and later, and
  previews being detected as other songs
  修复汽水音乐 2.9 及以后版本歌词出错或缺失，以及试听片段被识别成别的歌的问题
- Fixed local libraries matching a version of the song from another album
  修复本机曲库匹配到其他专辑中同名版本的问题
- Fixed lyrics running about 30 seconds off when picked for another
  version of the song
  修复歌词按同一首歌的其他版本匹配、整首错开约 30 秒的问题
- Fixed some songs getting truncated lyrics or another track's lyrics
  from the same album
  修复部分歌曲拿到不完整的歌词，或同专辑另一首歌歌词的问题
- Fixed Priority Order picking the first source's lyrics even for the
  wrong version
  修复「顺序优先」模式下版本不对也选用排在最前的歌词源的问题
- Fixed romanization missing from many lines when the source covers only
  part of the song
  修复来源只提供部分罗马音时，许多行缺少罗马音的问题
- Fixed covers and song links coming from another album or version of
  the song
  修复封面与歌曲链接取自其他专辑或同名其他版本的问题
- Fixed lyrics staying on Searching after a follow-up search found nothing
  修复补搜没有结果后仍一直显示「搜索歌词中」的问题
- Fixed the expanded Dynamic Island repeating the current line, controls
  jumping on the last line and a text cursor
  修复灵动岛展开后「下一句」与当前句重复、最后一句时控制按钮跳动，以及指针显示为文本光标的问题
- Fixed duet lines sliding sideways during the floating lyrics line
  transition
  修复悬浮歌词换句动画中对唱歌词左右滑动的问题
- Fixed the lyrics window not returning to an external display after it
  reconnects
  修复外接显示器重新连接后，歌词窗口不回到该显示器的问题
- Fixed the menu bar panel reopening when closed from its icon, and
  needing a click before it became active
  修复点按菜单栏图标关闭面板时面板又重新打开，以及面板弹出后要先点一下才能操作的问题
- Fixed menu bar lyrics freezing while a menu is open or a window is
  being dragged
  修复打开菜单或拖动窗口时，菜单栏歌词停住不走的问题
- Fixed unsaved edits in the lyrics manager being lost when switching
  songs or using its menus
  修复歌词管理中切换歌曲或使用菜单时未保存的修改丢失的问题
- Fixed lyrics manager titles upside down, wrong sorting, split albums
  and new songs stuck on Searching
  修复歌词管理中歌名上下颠倒、更新时间排序不对、同一张专辑被拆成两组，以及新歌停在「搜索歌词中」的问题
- Fixed duplicate entries for the same recording with slightly different
  lengths
  修复同一段录音因时长略有差异被存成两条的问题
- Fixed lyrics of songs without an artist being left out of lyric
  backups
  修复没有歌手信息的歌曲，歌词没有进入歌词备份的问题
- Fixed Last.fm Now Playing lagging after quick skips, smart matching
  picking obscure entries and plays lost on restarts
  修复快速切歌后 Last.fm「正在听」显示成上一首、智能匹配改投到冷门条目，以及歌词引擎中途重启时收听没有记录的问题
- Fixed Discord and Web Push briefly showing the previous song when a new
  one starts from pause
  修复暂停状态下开始播放另一首时，Discord 与网页推送短暂显示上一首的问题
- Fixed ListenBrainz plays being dropped while the service was having
  problems
  修复 ListenBrainz 服务异常期间收听记录被丢弃的问题
- Fixed Discord briefly showing a playing card after pausing and keeping
  the last line too long
  修复 Discord 暂停后短暂显示为播放中，以及最后一句歌词一直挂到歌曲结束的问题
- Fixed missed daily reports never being sent and checks running late
  after the Mac slept
  修复每日听歌报告发送失败后不再补发，以及 Mac 睡眠后各项检查被推迟的问题
- Fixed beta updates showing up a day after they were released
  修复测试版更新晚一天才收到的问题
- Fixed the Touch Bar's Lyrimuse button being replaced by Now Playing
  after a song change
  修复换歌后触控栏上的 Lyrimuse 按钮被系统「正在播放」顶掉的问题

| Chip / 芯片 | dmg | zip |
|---|---|---|
| **Apple Silicon** (M1 and later, recommended) / **Apple M 系列**（推荐） | [Lyrimuse-v1.11.0-macos.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.11.0/Lyrimuse-v1.11.0-macos.dmg) | [Lyrimuse-v1.11.0-macos.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.11.0/Lyrimuse-v1.11.0-macos.zip) |
| **Intel** / **Intel 芯片**（也能在 Apple Silicon 上跑，但体积更大、没必要） | [Lyrimuse-v1.11.0-macos-intel.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.11.0/Lyrimuse-v1.11.0-macos-intel.dmg) | [Lyrimuse-v1.11.0-macos-intel.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.11.0/Lyrimuse-v1.11.0-macos-intel.zip) |

Not sure which one? Check your chip under **About This Mac**.
不确定该下哪个？打开「关于本机」看芯片是 Apple M… 还是 Intel Core…

Contributors / 贡献者
- Thanks to @wutongyuonce for their contribution, letting QQ Music and
  NetEase Cloud Music be controlled while another app holds media
  focus (#45, #46)
  感谢 @wutongyuonce 的贡献，实现其他 App 占用媒体焦点时控制 QQ 音乐与网易云音乐（#45、#46）
- Thanks to @Sowevo for their first contribution, fixing Apple Music
  lyrics when the duration is unavailable (#47)
  感谢 @Sowevo 的首次贡献，修复 Apple Music 读不到歌曲时长时歌词不走的问题（#47）
- Thanks to @renbaoshuo for their first contribution, fixing floating
  lyrics behavior switches not updating (#50)
  感谢 @renbaoshuo 的首次贡献，修复悬浮歌词行为开关点按后状态不更新的问题（#50）

488 commits since v1.10.0.

**Full Changelog**: https://github.com/Yudaotor/lyrimuse/compare/v1.10.0...v1.11.0

## v1.10.0

New / 新功能
- You can now edit and re-match lyrics from the lyrics window, and edit
  word-timed lyrics without losing timing
  现在可以在歌词窗口中编辑与重新匹配歌词，修改逐字歌词时每个字的时间保持不变
- Added Discord Rich Presence to show the current song on your Discord
  profile
  新增 Discord 状态显示，在 Discord 中展示正在播放的歌曲
- Added Kaset, a third-party YouTube Music client for Mac, as a built-in
  player
  新增内置播放器 Kaset（第三方 YouTube Music Mac 客户端）
- Added Touch Bar lyrics for MacBook Pro models equipped with a Touch Bar
  新增触控栏歌词，适用于配备触控栏的 MacBook Pro
- Added more playback controls for QQ Music, Amazon Music, Spotify and
  YouTube Music on the web
  QQ 音乐、Amazon Music、Spotify 与 YouTube Music 网页版新增更多播放控制（随机、循环、喜欢、音量）
- Added song notes, and more sources for album and artist notes
  新增歌曲简介，专辑与歌手简介新增更多来源
- Added an optional line transition and adjustable line spacing to the
  floating lyrics
  悬浮歌词新增可选的换句过渡动画，读音、译文与下一句的间距可调
- The floating lyrics and the lyrics window now each have their own
  romanization and translation settings
  悬浮歌词与歌词窗口可分别设置读音与译文
- Added a single-line layout, header size, font weight, sung color and hover
  fade to the mini lyrics window
  迷你歌词窗口新增单行布局，并可调整顶部信息区尺寸、字重、已唱颜色与悬停淡化
- Added a hotkey to switch between full and mini sizes, and the lyrics
  window now reopens at launch
  新增切换完整与迷你尺寸的全局快捷键，启动时会恢复歌词窗口上次的状态
- Added songwriter credits and Space and arrow key playback controls to the
  lyrics window
  歌词窗口末尾显示词曲作者，并支持用空格键与方向键控制播放
- Added a track change animation and play count milestone celebrations to
  the Dynamic Island
  灵动岛新增换歌动画与播放次数里程碑提示
- Added adjustable corner radius and lyric row height to the Dynamic Island
  灵动岛支持调整圆角与歌词行高
- Added an optional notification each time the song changes
  新增换歌通知（可选）
- Added lyrics source health status to Settings, with alerts when a source
  stops working
  设置中的歌词来源新增运行状态，来源异常时会提示
- Added Last.fm account suggestions, and Play in QQ Music for chart tracks
  only on QQ Music
  新增 Last.fm 账号建议，排行榜中仅 QQ 音乐收录的歌曲可直接在 QQ 音乐中播放
- Added a Launch Silently option that opens no windows at launch
  新增「静默启动」选项，启动时不打开任何窗口
- Added Report an Issue, which opens a GitHub issue form with your app and
  player details filled in
  新增「反馈问题」，打开已填好版本与播放器信息的 GitHub 问题表单
- You can now open any Settings page or the lyrics search through
  lyrimuse:// links
  现在可以通过 lyrimuse:// 链接打开任意设置页或歌词搜索

Improved / 改进
- Improved lyrics coverage, with word-level timing available for more songs
  提升歌词覆盖率，更多歌曲支持逐字歌词
- Sped up lyrics and artwork on song changes, with new songs showing lyrics
  before every source responds
  提升换歌时歌词与封面的更新速度，首次播放的歌曲无需等待所有来源返回即可显示歌词
- Improved lyrics matching to better distinguish between different
  recordings of a song
  提升歌词版本匹配的准确度，能更好地区分同一首歌的不同录音
- Reduced CPU and memory usage, especially with large lyrics libraries or
  when windows are hidden
  降低 CPU 与内存占用，尤其是歌词库较大或窗口不可见时
- Redesigned the lyrics manager and added Clean Up Invalid Entries for ads,
  podcasts and audiobooks
  重新设计歌词管理，并新增「清理无效记录」，可清除广告、播客与有声书等记录
- Redesigned the lyrics search panel, which can now also mark songs as
  instrumental
  重新设计歌词搜索面板，并可在其中将歌曲标记为纯音乐
- Improved translations, preferring YouTube Music's official ones and
  skipping lines that repeat the original or need none
  改进翻译：YouTube Music 歌曲优先使用官方译文，不再显示与原文相同的译文，也不再翻译无需翻译的行
- Improved line breaking to keep words intact and follow CJK punctuation
  rules
  优化歌词换行，不再拆开单词，并遵循中日文标点的避头尾规则
- Improved romanization for Korean, Japanese and Cantonese, and conversion
  between Simplified and Traditional Chinese
  提升韩文、日文与粤语罗马音及简繁转换的准确度
- Improved artwork coverage, including the player's own artwork and songs in
  your NetEase Cloud Music cloud drive
  提升封面覆盖率，必要时使用播放器自带的封面，网易云云盘中的歌曲也会显示歌手、专辑与封面
- Refined lyrics window animations to match Apple Music and added album and
  artist links for more players
  歌词窗口动画更接近 Apple Music，菜单中的专辑页、歌手页支持更多播放器
- The mini lyrics window no longer takes focus and can float over
  full-screen apps when pinned
  迷你歌词窗口不再抢占焦点，置顶时可浮在其他 App 的全屏画面之上
- Improved duet support, with singer labels in more songs
  改进对唱支持，更多歌曲可标注演唱者
- Redesigned onboarding with Liquid Glass and clearer permission notes, and
  rewrote the interface text
  首次引导改用液态玻璃设计并说明各项权限的用途，界面文案全部重写
- Tidied the floating lyrics by removing the duet singer marker and pinning
  top and bottom positions flush
  优化悬浮歌词版面：移除对唱演唱者标记，「顶部居中」「底部居中」紧贴菜单栏与程序坞
- The lyrics window now hides its buttons and scroll bar while the pointer
  is idle
  指针静止时，歌词窗口会自动隐藏按钮与滚动条
- Hotkey confirmations now also appear on the Touch Bar, menu bar lyrics and
  lyrics window
  快捷键操作提示现在也会显示在触控栏、菜单栏歌词和歌词窗口中
- Playback buttons now dim and explain why when another app holds playback
  focus
  其他 App 占用播放焦点时，播放按钮会变灰并说明原因
- Settings now flags missing permissions, explains Web Push failures and
  opens options when you click a preview
  设置会提示缺失的权限、说明网页推送失败的原因，点击预览即可打开对应设置
- Merged different spellings and translated titles of the same artist, track
  or album in Last.fm charts
  Last.fm 排行榜会合并同一歌手、歌曲或专辑的不同写法与译名
- Reduced animated cover downloads by about 20% and added cache management
  in Settings
  动态封面下载体积减少约 20%，并可在设置中管理缓存
- Added VoiceOver labels to every icon-only button in the lyrics window
  歌词窗口的所有纯图标按钮均支持 VoiceOver 朗读
- Lyrics search now labels results as identical only when their line timing
  also matches
  歌词搜索仅在逐行时间也一致时，才将结果标为「内容相同」
- Reduced ListenBrainz retries when the service cannot be reached
  ListenBrainz 无法连接时不再频繁重试
- Renamed the background process to lyrimuse-engine in Activity Monitor
  后台进程在「活动监视器」中更名为 lyrimuse-engine

Fixed / 修复
- Fixed the first lyric line briefly flipping back to the intro dots just
  after a song starts
  修复歌曲刚开始时第一句歌词短暂退回前奏圆点的问题
- Fixed credits, notes and titles showing as lyrics, including credits lists
  on instrumental versions
  修复署名、注释和歌名被当作歌词显示，以及伴奏版把职员表当作歌词的问题
- Fixed missing lyrics, wrong characters and Chinese glyph variants in some
  Japanese and Chinese songs
  修复部分日文、中文歌曲找不到歌词、出现错字或日文以中文字形显示的问题
- Fixed lyrics appearing during ads and radio breaks, and progress bars
  moving during ads
  修复播放广告和电台口播时仍显示歌词、广告期间进度条走动的问题
- Fixed paused players' lyrics moving on while a browser video holds
  playback focus
  修复浏览器视频占用播放焦点时，已暂停播放器的歌词仍在走的问题
- Fixed lyrics being out of sync for Dolby Atmos tracks in Apple Music
  修复 Apple Music 播放杜比全景声曲目时歌词不同步的问题
- Fixed Apple Music track changes occasionally being detected as the
  previous track
  修复 Apple Music 换歌时偶尔被识别为上一首的问题
- Fixed Spotify Web being detected as the desktop app, and Spotify lyrics
  drifting after resumes or replays
  修复 Spotify 网页版被识别为桌面版，以及 Spotify 恢复播放或重播后歌词偏移的问题
- Fixed NetEase Cloud Music sometimes missing the first song and treating
  previews as separate tracks
  修复网易云音乐有时识别不到第一首歌、试听片段被当成另一首歌的问题
- Fixed lyrics timing while KKBOX buffers and for Kugou Music previews that
  start mid-song
  修复 KKBOX 缓冲时歌词仍在走、酷狗音乐试听片段从中段开始时歌词时间不准的问题
- Fixed lyrics running slightly ahead of or behind Amazon Music playback
  修复 Amazon Music 歌词时间轴存在轻微偏差的问题
- Fixed word timing and translations occasionally being lost after lyrics
  updates
  修复歌词更新后逐字时间轴或翻译偶尔丢失的问题
- Fixed songs without lyrics staying on Searching for lyrics while a lyrics
  source was paused
  修复有歌词来源暂停时，没有歌词的歌曲一直显示「搜索歌词中」的问题
- Fixed Settings opening at every launch and window titles not following the
  interface language
  修复每次启动都打开设置、窗口标题不随界面语言更新的问题
- Fixed floating lyrics wrapping duet lines early, passing drags to the
  window below and not settling near the menu bar
  修复悬浮歌词对唱行末字折行、拖动时下方窗口被误操作、无法停在菜单栏附近的问题
- Fixed the lyrics window flashing white between tracks and its volume
  slider dragging the window
  修复歌词窗口换歌时闪白，以及拖动音量滑块时窗口跟着移动的问题
- Fixed the lyrics manager lagging when opened and while typing in its
  search field
  修复歌词管理在打开和输入搜索时卡顿的问题
- Fixed jumpy scrolling text, scroll position and mini intro translation
  issues in the lyrics window
  修复滚动文字跳动、歌词窗口滚动位置异常与迷你模式前奏不显示翻译的问题
- Fixed misaligned two-line menu bar lyrics when a custom font is selected
  修复使用自定义字体时菜单栏双行歌词错位的问题
- Fixed a misplaced black block appearing beside the notch when Lyrimuse
  launches
  修复启动时刘海旁出现错位黑块的问题
- Fixed wrong artwork and links for some singles and for Amazon Music tracks
  marked Explicit
  修复部分单曲封面与链接出错、Amazon Music 标有 Explicit 的曲目链接失效的问题
- Fixed Web Push failing behind a system proxy and briefly clearing at
  launch
  修复网页推送在系统代理下失败、启动时短暂清空的问题
- Fixed song titles with enclosing marks after Chinese or Japanese
  characters appearing smeared
  修复汉字或假名后带组合包围符号的歌名显示模糊的问题

| Chip / 芯片 | dmg | zip |
|---|---|---|
| **Apple Silicon** (M1 and later, recommended) / **Apple M 系列**（推荐） | [Lyrimuse-v1.10.0-macos.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.10.0/Lyrimuse-v1.10.0-macos.dmg) | [Lyrimuse-v1.10.0-macos.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.10.0/Lyrimuse-v1.10.0-macos.zip) |
| **Intel** / **Intel 芯片**（也能在 Apple Silicon 上跑，但体积更大、没必要） | [Lyrimuse-v1.10.0-macos-intel.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.10.0/Lyrimuse-v1.10.0-macos-intel.dmg) | [Lyrimuse-v1.10.0-macos-intel.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.10.0/Lyrimuse-v1.10.0-macos-intel.zip) |

Not sure which one? Check your chip under **About This Mac**.
不确定该下哪个？打开「关于本机」看芯片是 Apple M… 还是 Intel Core…

Contributors / 贡献者
- Thanks to @wutongyuonce for their first contribution, fixing paused
  players' lyrics while a browser video holds playback focus (#37)
  感谢 @wutongyuonce 的首次贡献，修复浏览器视频占用播放焦点时已暂停播放器歌词仍在走的问题（#37）

491 commits since v1.9.0.

**Full Changelog**: https://github.com/Yudaotor/lyrimuse/compare/v1.9.0...v1.10.0

## v1.9.0

New / 新功能
- Added Soda Music, KKBOX and Amazon Music as built-in players, bringing the
  total to eight
  新增汽水音乐、KKBOX 和 Amazon Music 三个内置播放器，一共支持八个
- Lyrics for the next songs in your queue are now ready before they play
  按播放队列提前准备好接下来几首的歌词和翻译
- Lyrics your players already saved on your Mac are now used directly,
  without a search
  播放器已经存在本机的歌词会直接拿来用，找得更快、更准
- The lyrics window now shows background vocals, overlapping duet lines and
  Apple Music-style word emphasis
  歌词窗口支持和声、对唱重叠句，以及 Apple Music 式的长音强调
- Added a mini size to the lyrics window, plus background, colour and font
  options
  歌词窗口新增迷你尺寸，背景、文字颜色和字体都能自己调
- Refreshed the desktop lyrics with a theme gallery, interlude dots and
  drag-to-resize
  悬浮歌词新增主题卡片墙、间奏提示，还能拖动边缘调宽度
- Long lines can now be split, and short ones joined, to fit the desktop
  lyrics, Dynamic Island and menu bar
  悬浮歌词、灵动岛和菜单栏可以把长句拆开、短句合并，让每行刚好放得下
- Added album notes and artist bios for the song that is playing
  新增正在播放歌曲的专辑简介和歌手介绍
- The Dynamic Island gains shuffle and repeat for Apple Music and steps aside
  for full-screen apps
  灵动岛新增 Apple Music 的随机和循环播放，遇到全屏 App 会自动隐藏
- Added optional ad skipping and better lyrics timing for YouTube Music
  videos
  YouTube Music 新增可选的广告自动跳过，MV 的歌词也对得更准
- Added new Last.fm stats: listening hours, artist regions, rank changes and
  loved tracks
  Last.fm 统计新增收听时段、歌手地区、名次升降和红心喜欢
- Scrobbles can now match Last.fm's own spelling of artists and song titles
  打卡可以自动对齐 Last.fm 上的歌手名和歌名写法
- Added monthly and yearly listening summaries, and Telegram as a push
  channel
  推送新增月度和年度听歌小结，并支持 Telegram
- You can now add any app as a player without waiting for it to play
  可以手动把任意 App 加成播放器，不用等它正在播放
- The lyrics manager can now fill in missing lyrics and tells you when it
  finishes
  歌词管理可以直接补搜缺失的歌词，完成后会发通知

Improved / 改进
- From this version on, updates keep Accessibility, Automation and Full Disk
  Access permissions
  从这个版本起，更新后不再需要重新授权辅助功能等系统权限
- Your lyrics library is now better protected against damaged files and
  failed saves
  歌词库更不容易因为文件损坏或保存失败而丢数据
- Lyrics appear noticeably faster, and more songs get word timing,
  translations and readings
  歌词出现得更快，更多歌曲有逐字时间轴、译文和读音
- Improved lyrics matching, so fewer songs get the wrong version or
  misaligned timing
  歌词匹配更准，选错版本、时间轴错位的情况更少
- Covers now load sharper from most sources, and faster in lists
  大多数来源的封面改为高清原图，列表里的小图也加载得更快
- Lyrimuse now uses much less CPU, memory and disk space
  整体更省 CPU、内存和磁盘空间
- Lyrimuse copes better with rate limits, outages and changes on the
  services it relies on
  遇到限流、断网或上游服务变动时，运行得更稳
- Renamed the background service to the lyrics engine, and settings now
  apply without restarting it
  后台服务改称「歌词引擎」，改设置不再需要重启它
- Streamlined the first-run guide and made permissions clearer throughout
  Settings
  首次引导更简洁，设置里的权限说明更清楚
- Last.fm stats are more accurate and sync faster, with missing covers
  filled in from your library
  Last.fm 统计更准、同步更快，缺的封面会用本机已有的补上
- Failed Last.fm scrobbles are now resent, and you are notified if the
  connection drops
  没发出去的 Last.fm 打卡会自动重发，授权失效时会弹通知提醒
- Export Diagnostics now includes the complete logs, with credentials
  removed
  「导出诊断」改为包含完整日志，并去掉账号凭据
- Polished the wording and layout across Settings and the lyrics manager
  打磨了设置和歌词管理里的文案与布局

Fixed / 修复
- Fixed lyrics and controls breaking when a browser video took over Now
  Playing
  修复浏览器视频抢走「正在播放」后，歌词消失、播放控制失灵的问题
- Fixed lyrics freezing while AppleScript or Spotify stopped responding for a
  moment
  修复 AppleScript 或 Spotify 一时没有响应时，歌词跟着停住不动的问题
- Fixed Apple Music links, covers and progress failing in some regions and
  languages
  修复部分地区和系统语言下，Apple Music 链接、封面和进度读不出来的问题
- Fixed several cases where songs found no lyrics or showed the wrong artist
  修复几类找不到歌词、或者歌手名显示错误的问题
- Fixed Last.fm issues with music video scrobbles, play counts and switching
  accounts
  修复 MV 不打卡、播放数不准、重新授权后统计被清空等 Last.fm 问题
- Fixed edits in the lyrics manager landing on the wrong song or going stale
  修复歌词管理里修改存错歌、列表不自动更新等问题
- Fixed lyrics export, timing offsets and translations falling out of sync
  in edge cases
  修复个别情况下歌词导出失败、时间轴校正和译文对不上的问题
- Fixed web players showing songs late or with the browser's icon
  修复网页播放器歌曲出现延迟、来源图标不对的问题
- Fixed cover flicker, stray clicks and display glitches in the desktop
  lyrics, lyrics window, Dynamic Island and menu bar
  修复切歌时封面闪烁、点击穿透到下层 App，以及悬浮歌词、歌词窗口、灵动岛、菜单栏的多处显示问题
- Fixed blurry or jagged lyrics on non-Retina displays and a menu bar that
  kept resizing
  修复普通分辨率显示器上歌词发虚、描边有锯齿，以及菜单栏宽度频繁跳动的问题
- Fixed custom fonts, light themes, shortcuts, update checks and Apple Music
  reconnect in Settings
  修复设置里自定义字体、浅色主题、快捷键、检查更新和 Apple Music 重新连接的问题

| Chip / 芯片 | dmg | zip |
|---|---|---|
| **Apple Silicon** (M1 and later, recommended) / **Apple M 系列**（推荐） | [Lyrimuse-v1.9.0-macos.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.9.0/Lyrimuse-v1.9.0-macos.dmg) | [Lyrimuse-v1.9.0-macos.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.9.0/Lyrimuse-v1.9.0-macos.zip) |
| **Intel** / **Intel 芯片**（也能在 Apple Silicon 上跑，但体积更大、没必要） | [Lyrimuse-v1.9.0-macos-intel.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.9.0/Lyrimuse-v1.9.0-macos-intel.dmg) | [Lyrimuse-v1.9.0-macos-intel.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.9.0/Lyrimuse-v1.9.0-macos-intel.zip) |

Not sure which one? Check your chip under **About This Mac**.
不确定该下哪个？打开「关于本机」看芯片是 Apple M… 还是 Intel Core…

245 commits since v1.8.0.

**Full Changelog**: https://github.com/Yudaotor/lyrimuse/compare/v1.8.0...v1.9.0

## v1.8.0

New / 新功能
- Added Apple Music as an eleventh lyrics source — the only one carrying
  Apple's own word-by-word timing, and the only one that asks you to
  connect the account in Settings, once every six months
  新增第十一个歌词源 Apple Music——唯一带官方逐字歌词的源，也是唯一需要在设置里
  连账号的源，六个月连一次
- Added a full rescan that re-picks every lyric in the library under
  today's matching rules
  新增「全库重新挑选」，用现在的匹配规则把整个曲库的歌词重挑一遍
- A full rescan skips hand-corrected lyrics, confirmed instrumentals and
  tracks whose timeline you tuned
  全库重挑会跳过手动改过的歌词、确认过的纯音乐和自己校过时间轴的歌
- You can now import your own .ttf and .otf fonts for the lyrics
  现在可以导入自己的 .ttf / .otf 字体给歌词用
- Split the karaoke fill into two independent colours, one sung and one
  unsung
  卡拉OK的已唱和未唱拆成了两个独立颜色
- Added a thickness setting for the frosted background behind the desktop
  lyrics
  悬浮歌词的毛玻璃背景可以调厚薄了
- Added a switch for the playback buttons that appear when you hover the
  desktop lyrics
  鼠标移到悬浮歌词上会出现的那排播放键，可以关掉了
- You can now pick a font family for the menu bar lyrics
  菜单栏歌词可以自己选字体了
- Added the second line and font size to the menu bar quick settings panel
  菜单栏快捷设置面板补上了「副行」和「字号」
- The menu bar panel now offers one button that starts the music again when
  nothing is playing
  什么都没在放的时候，菜单栏面板给一颗能把歌放起来的键
- Added back and forward keys to the Settings window
  设置窗口加了「后退 / 前进」两颗键
- Replaced the system colour panel with a smaller picker of our own
  选颜色改用自己的小面板，不再打开系统取色器
- The menu bar preview now draws the max-width limit
  菜单栏预览里画出了最大宽度那条线
- AMLL now looks a track up by the ID the system provides, instead of
  relying on NetEase and QQ being switched on
  AMLL 改用系统给出的曲目 ID 直接查，不再依赖网易云和 QQ 开着
- New installs now scrobble collaborations with smart credit; existing
  installs keep their setting
  新安装的打卡默认走「智能合作署名」，老用户的设置不变

Improved / 改进
- Moved the score breakdown into the expanded row in the lyrics manager
  歌词管理的评分明细移进了展开行
- Opening the lyrics manager is faster on a large library
  曲库很大时，歌词管理打开得更快
- Reworked the selected state of the player cards: the card lifts off the
  page, and the accent colour stays on the border and the checkmark
  重做了播放器卡片的选中样式：卡片提亮浮起，蓝色只留在描边和对号上
- Lined up both toolbar rows in the editor stages, column by column
  编辑台的两行工具栏改成逐列对齐
- The background service no longer does work nothing asked for: no web
  accent colour without a relay, no ListenBrainz without a token
  后台服务不再做白工：没配网页中继就不算配色，没填 ListenBrainz 令牌就完全不跑
- Removed the "N/9" badge and the "thin evidence only" filter; the full
  count is on the track's decision sheet
  移除了「N/9」徽章和「仅证据薄」筛选，完整数字在这首歌的「解析决策」里看

Fixed / 修复
- Fixed Apple Music lyrics stopping when another app took over the
  system's now-playing slot
  修复别的 App 抢走系统「正在播放」后，Apple Music 歌词停住的问题
- Fixed the menu bar lyrics flickering, disappearing, and rebuilding in the
  middle of a line
  修复菜单栏歌词闪烁、消失、唱到一半重建的问题
- Fixed three ways per-word romanisation came out wrong, including a blank
  word eating a syllable
  修复逐字罗马音的三处错误，包括空白词吃掉一个音节
- Fixed Chinese being read as Japanese in lines that splice kana into a
  Chinese clause
  修复中日混排的行里，中文被按日语读音标注的问题
- Fixed DJ mix segments borrowing the studio version's lyrics
  修复 DJ Mix 片段套用录音室版本歌词的问题
- The search sheet now says why a track has no usable lyrics
  搜索弹窗现在会说明这首歌为什么没有可用歌词
- Fixed a music video's length being taken as the song's length
  修复把音乐视频的时长当成歌曲时长的问题
- Fixed catalog matching ignoring the artist, crossing storefronts, and
  settling for the first album track within tolerance
  修复目录匹配不核对歌手、跨地区、以及在容差内直接取第一个专辑版本的问题
- Fixed parenthesised name lists and the 组曲 prefix derailing the search
  修复括号里用斜杠分隔的名字串、以及「组曲」前缀把搜索带偏的问题
- Fixed the Dynamic Island's black bar not matching the real notch height
  修复灵动岛黑条高度跟真实刘海对不上的问题
- Fixed the equalizer's position when it has an ear to itself and when the
  island is expanded
  修复均衡器独占一只耳朵时、以及灵动岛展开时的位置
- Fixed the desktop lyrics control bar opening from outside the lyrics text
  修复悬浮歌词的控制条从歌词文字之外也会打开的问题
- Fixed a Dock icon staying around for minimized and auxiliary windows
  修复最小化窗口和辅助窗口占着 Dock 图标不放的问题
- Fixed follow-the-cover blanking out the colour theme row
  修复打开「跟随封面」后「配色主题」那一行变空的问题
- Fixed the Apple Music automation card not showing on the default player
  setting
  修复播放器保持默认设置时，「Apple Music 自动化」卡片不出现的问题
- Fixed a motion cover that could not be checked being reported as a
  mismatch
  修复动态封面「没查成」被当成「对不上」的问题
- Fixed player chips not starting from the left on every row, a stray rule
  in front of sub-rows, and the decision sheet's inputs not lining up
  修复播放器芯片换行后不左对齐、子行前多一条竖线、「解析决策」输入区不对齐的问题

| Chip / 芯片 | dmg | zip |
|---|---|---|
| **Apple Silicon** (M1 and later, recommended) / **Apple M 系列**（推荐） | [Lyrimuse-v1.8.0-macos.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.8.0/Lyrimuse-v1.8.0-macos.dmg) | [Lyrimuse-v1.8.0-macos.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.8.0/Lyrimuse-v1.8.0-macos.zip) |
| **Intel** / **Intel 芯片**（也能在 Apple Silicon 上跑，但体积更大、没必要） | [Lyrimuse-v1.8.0-macos-intel.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.8.0/Lyrimuse-v1.8.0-macos-intel.dmg) | [Lyrimuse-v1.8.0-macos-intel.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.8.0/Lyrimuse-v1.8.0-macos-intel.zip) |

Not sure which one? Check your chip under **About This Mac**.
不确定该下哪个？打开「关于本机」看芯片是 Apple M… 还是 Intel Core…

70 commits since v1.7.0.

**Full Changelog**: https://github.com/Yudaotor/lyrimuse/compare/v1.7.0...v1.8.0

## v1.7.0

New / 新功能
- Deezer joins as a tenth lyrics source, and it covers a lot of ground
  the other nine were thin on: songs in French, Spanish, German,
  Italian, Portuguese, Japanese and Korean that used to come back with
  a poor match, or nothing at all, now have line-by-line lyrics
  新增第十个歌词源 Deezer，中文之外的语种补得最多：法语、西班牙语、德语、
  意大利语、葡萄牙语、日语、韩语的歌，原来搜不到词、或只能搜到一份对不上的，
  现在都能拿到逐行歌词
- Album art moves in the lyrics window when Apple Music has a motion
  cover for the record; there's a switch to turn it off
  Apple Music 提供动态封面的专辑，歌词窗口里那张大封面会动起来；不想要可以
  关掉
- Apple Music radio works properly: lyrics keep up with each track
  instead of drifting, and while the host is talking you see the
  station's name and logo rather than the last song
  Apple Music 电台能用了：每首歌的歌词都跟得上，不再越走越偏；主播说话的时
  候显示电台名和台标，而不是停在上一首歌
- Radio lyrics have their own timing offset, so a station you listen to
  often can be nudged once and stay right
  电台歌词有独立的时间偏移，常听的台校一次就一直对
- Settings can be searched: the matching row is highlighted and scrolled
  to, and a row tucked inside a collapsed group opens up on its own
  设置页可以搜索了：命中的那一行会高亮并滚到眼前，藏在折叠区里的也会自己
  展开
- Updates are installed from a Software Update page inside Settings,
  with the release notes and the progress in the same window
  更新改在设置窗口里的「软件更新」页完成，更新说明和进度都在同一扇窗里
- The desktop lyrics can be pinned to the top center or the bottom
  center above the Dock, or keep floating wherever you drag them
  悬浮歌词可以钉在顶部居中，或者底部居中（在 Dock 之上），也可以继续想拖
  哪儿拖哪儿
- Font, weight and size for the Dynamic Island's lyric text
  灵动岛的歌词可以选字体、粗细和字号
- During an ad the island goes black and tells you how long is left and
  which ad of how many this is; YouTube Music web ads get a skip button
  广告期间灵动岛整卡变黑，写出还剩多久、这是第几条广告；YouTube Music 网页
  广告还多一颗跳过的按钮
- Duet lines stay near the center, so widening the overlay gives long
  lines more room instead of pushing the two voices apart
  对唱的左右两句始终靠着中间，把悬浮窗拉宽是给长句留余地，不会把两句越推
  越远
- Last.fm can skip individual players, so plays from a player you'd
  rather not log stay out of your history; ListenBrainz is untouched
  Last.fm 可以按播放器排除，不想记录的那个播放器放的歌就不会进你的收听历史；
  ListenBrainz 的打卡不受影响
- When a player reports no album name, one is looked up and included in
  the scrobble, so those plays no longer land without an album
  播放器没报专辑名时会去查一个带进打卡，这些歌不会再以「没有专辑」的样子进
  收听历史
- "Show in Spotify" jumps to the track that's playing, and the shuffle
  button is hidden when Spotify says shuffling isn't allowed
  「在 Spotify 中显示」会跳到正在播的这首歌；Spotify 明确不允许随机时，随机
  键不再显示
- Lyrics Manager explains a pick in plain terms: what the runner-up was
  short on, which sources returned the same words, and what was actually
  searched for
  歌词管理会把「为什么挑了这一份」说清楚：落选的那份差在哪、哪几个源给的是
  同一份词、这一轮到底拿哪些词去搜的
- Lyrics Manager marks how many sources answered when a lyric was
  picked, and you can filter for the thin ones
  歌词管理会标出每份歌词当初是在几个源应答的情况下定下的，还能把证据薄的单
  独筛出来
- Buttons on the desktop lyrics and the island respond to hover and
  press, and the island's quick actions show what they do
  悬浮歌词和灵动岛上的按钮，鼠标移上去和按下都有反馈；灵动岛的快捷操作还会
  告诉你那颗键是干什么的
- A newly recognized player is announced on the Dynamic Island as well
  认出一个新播放器时，灵动岛也会提示一次

Improved / 改进
- The Settings sidebar was rebuilt to sit closer to System Settings
  设置侧栏重做，更接近系统「设置」的样子
- Every Settings page opens with its own title and a line saying what it
  is for, and the window is taller so the desktop-lyrics section fits
  without scrolling
  设置里每一页顶上都有页名和一句说明，窗口也加高了，「桌面悬浮歌词」那一整
  段不用滚就看得全
- The "Web" row in the lyrics window's info panel links to the current
  player's own page for the track instead of listing every platform
  歌词窗口「显示简介」里的「网页」只给当前播放器自己那个平台的歌曲页，不再
  把每个平台都列一遍
- The lyrics editor shows the words only; the tag lines no longer push
  them to a second screen
  歌词编辑框只显示歌词正文，不再被十几行标签挤到第二屏
- Tracks without lyrics are sorted more carefully: ones where no source
  answered at all are now told apart from ones that really have no
  lyrics, so a bad moment on the network stops looking like a verdict
  没有歌词的条目分得更细：那一次一个源都没应答的（多半是网络不好），跟确实
  没有歌词的分开了，不会再一律被判成「这首歌没有词」
- The onboarding ends with a little confetti
  引导页最后一页会撒花

Fixed / 修复
- A Japanese original is no longer displaced by an "(English ver.)"
  release
  日文原曲不会再被「(English ver.)」版本顶掉
- A Japanese song with a romanized title no longer comes back with a
  single candidate
  标题是罗马字的日文歌不再只搜出一个候选
- A space between a Japanese artist's family and given name no longer
  leaves every source empty-handed
  日文歌手「姓 名」之间的空格不会再让十个源全部落空
- A track no longer gets lyrics credited to a completely unrelated
  artist
  不会再有歌拿到完全不相干歌手的歌词
- "(Live)" and its Chinese equivalent count as the same version, so the
  right recording from that concert is no longer marked down
  「(Live)」和中文写法的「(现场)」算同一个版本，同一场演唱会的正确录音不会
  再被扣分
- Tracks uploaded by re-post channels, with the artist written into the
  title, can be found now
  搬运频道上传的条目（歌手写在标题里）现在能搜到歌词了
- The source that answered last had its words thrown away, so a song
  could end up with a worse match, or none at all, even though a source
  had found it
  十个源一起查的时候，最后回来的那个源找到的词一直被丢掉——有些歌明明有源
  查到了，最后却用了更差的一份，或者干脆没有
- A track that came up empty once no longer sits on "Searching for
  lyrics…" forever
  一时搜不到词的歌不会再永远停在「搜索歌词中…」
- A brief network problem is no longer recorded as "this track has no
  lyrics"
  网络抖一下不会再被记成「这首歌没有歌词」
- A failed lookup of an artist's other spellings is no longer taken for
  "this artist has none", which used to keep every later song by that
  artist from being searched under the name the sources actually use
  查歌手的其它写法失败时，不会再被当成「这位歌手没有别名」——以前一次失败就
  能让这位歌手后面的歌好几天都不换名字去搜
- Stray character codes that some sources leave in the lyric text
  (`they&apos;re`) are cleaned up, existing lyrics included
  个别源带进来的乱码（`they&apos;re` 这种）会被还原，已存的歌词一并修正
- A real song on YouTube Music is no longer labelled "Ad" for its whole
  duration
  YouTube Music 上的真歌不会再整首显示「广告中」
- After an ad on YouTube Music, the next song no longer starts with a
  few blank seconds where nothing is shown
  YouTube Music 放完广告之后，下一首歌开头不会再有几秒钟什么都不显示
- Spotify's progress no longer runs slow until you pause and resume
  Spotify 的进度不会再偏慢、非要暂停再播一下才准
- "Follow algorithm upgrades" no longer quietly stops working after a
  few upgrades — which also means a throttled background pass may move
  some tracks to a better match over the hours after you update
  「自动跟进算法升级」不会再在升级几次之后悄悄失效——也就是说，更新后的几个
  小时里后台会慢慢重查一部分歌，可能有歌换上更匹配的版本
- A track you're hearing for the first time no longer shows a listen
  count of 2
  第一次听的歌，歌词窗口不会再写着「收听次数 2」
- A Last.fm backfill that succeeded is no longer reported as failed, the
  recent plays refresh right after it, and it always says what it did
  Last.fm 补提交明明成功却报「失败」修了；补完最近记录会立刻刷新，而且一定
  会有一句结果告诉你
- The row of playback buttons under the desktop lyrics appears only when
  the pointer is over the words, not anywhere inside the window
  悬浮歌词下面那排播放按钮，只有鼠标移到歌词上才会出现，不再是指针一进窗口
  （包括两侧的留白）就弹出来
- The dark specks on the island's small cover art are gone
  灵动岛小封面上的黑斑没有了
- Word-level romanization stays under the right characters on every
  line, not only the one being sung
  逐词罗马音在每一行都对齐到对应的字底下，不再只有正在唱的那一行是对的
- Testing one lyrics source no longer keeps spinning after its result is
  already on screen
  单独测一个歌词源，那一格已经出结果了，右上角不会再继续转圈
- Clicking the Dock icon reliably brings the window back
  点 Dock 图标一定会把窗口唤回来

| Chip / 芯片 | dmg | zip |
|---|---|---|
| **Apple Silicon** (M1 and later, recommended) / **Apple M 系列**（推荐） | [Lyrimuse-v1.7.0-macos.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.7.0/Lyrimuse-v1.7.0-macos.dmg) | [Lyrimuse-v1.7.0-macos.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.7.0/Lyrimuse-v1.7.0-macos.zip) |
| **Intel** / **Intel 芯片**（也能在 Apple Silicon 上跑，但体积更大、没必要） | [Lyrimuse-v1.7.0-macos-intel.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.7.0/Lyrimuse-v1.7.0-macos-intel.dmg) | [Lyrimuse-v1.7.0-macos-intel.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.7.0/Lyrimuse-v1.7.0-macos-intel.zip) |

Not sure which one? Check your chip under **About This Mac**.
不确定该下哪个？打开「关于本机」看芯片是 Apple M… 还是 Intel Core…

41 commits since v1.6.0.

**Full Changelog**: https://github.com/Yudaotor/lyrimuse/compare/v1.6.0...v1.7.0

## v1.6.0

Spotify lyric sync got a precision overhaul — the constant slight
drift after resuming, the backwards jump when pausing, and the lag
after ads are all gone. The menu bar can now show two lyric lines
(next line, translation or romanization under the current one — the
Dynamic Island has the same option), Migu Music joins as the ninth
lyrics source, you can choose when a play scrobbles to Last.fm, and
the settings pages went through a full reorganization with trimmed
copy. Worth knowing before you upgrade: the matching algorithm is
stricter about Cantonese-vs-Mandarin versions, so a throttled
background pass may switch a few tracks to a better match over the
following hours (the "follow algorithm upgrades" toggle freezes picks
if you prefer); appearance settings you never touched now use
recalibrated defaults, so a few surfaces may look slightly different;
and the old global karaoke switch became three per-surface toggles
(your previous choice carries over).

Spotify 歌词同步做了一轮精度大修——恢复播放后恒偏快一点、一按暂停歌词倒退、
广告后整首偏慢，这些全修掉了。菜单栏歌词支持双排显示（当前句下面再排一行
下一句/译文/罗马音，灵动岛也有同一套副行）；新增咪咕音乐，歌词源达到九个；
Last.fm 什么时候记一次播放现在由你定；设置页整体重排、文案全面精简。升级前
值得知道：匹配算法对粤语/国语版本更严格了，后台会节流地重查一部分歌、接下
来几个小时里可能有歌换上更对的词（不想被换就关「自动跟进算法升级」）；你从
没动过的外观设置项会换上重新校准的默认值，个别界面观感可能略有变化；原来
全局的「卡拉OK染色」开关拆成了三个展示面各自的「卡拉OK效果」（原选择自动
迁移）。

New / 新功能
- The menu bar can show a second lyric row — next line, translation or
  romanization under the current line; the Dynamic Island capsule has
  the same option
  菜单栏歌词支持双排：当前句下面再排一行下一句、译文或罗马音；灵动岛胶囊
  也有同一套副行
- Migu Music joins as a lyrics source — nine in total now
  新增咪咕音乐歌词源，总数达到九个
- Choose when a play counts for Last.fm: the official 50% rule, 75%,
  90%, or only when the track plays to the end; ListenBrainz is
  unaffected
  Last.fm「Scrobble 时机」可选：官方规则（50%）、75%、90% 或播完才记；
  ListenBrainz 不受影响
- Player linkage is per-player now: pick which players launch with
  Lyrimuse, which ones launch Lyrimuse, and optionally quit Lyrimuse
  once the players it follows have all quit
  播放器联动改为逐播放器勾选：打开 Lyrimuse 时拉起哪些播放器、哪些播放器
  打开时拉起 Lyrimuse，都单独可选；还新增「跟随播放器退出」
- An opt-in beta channel: turn on "Receive beta updates" in Settings →
  About to try pre-release builds; turn it off to stay on stable
  新增「接收测试版更新」开关（设置 → 关于）：打开即可收到测试版，关掉回
  正式版通道
- The notch's expanded header gains a quick-actions row: search lyrics,
  toggle lyrics, open settings, or close the island — one hover away
  灵动岛展开态新增「快捷操作」按钮排：搜索歌词、显示歌词、设置、关闭，
  hover 即达
- The notch's expanded state can be wider than the resting capsule —
  set both widths with one dual-slider; lyrics alignment gains an
  automatic option that follows duet parts
  灵动岛展开态可以比稳态更宽（双滑块一次设好两个宽度）；对齐方式新增
  「自动」档，按对唱声部分边
- When nothing is playing, the notch shows the app icon and blends into
  the real notch; hovering opens a compact idle panel with resume /
  open-player / settings shortcuts — and the desktop overlay shows a
  "♪ Lyrimuse" mark instead of nothing
  没有歌在放时，灵动岛画上 App 图标、与真刘海融为一体，hover 展开一块小小
  的空闲面板（继续播放/打开播放器/设置）；悬浮歌词也不再空无一物，显示
  「♪ Lyrimuse」品牌标记
- Lyrics Manager: retry every track still missing lyrics in one click
  (all of them, or just the filtered ones), and mark a track as
  instrumental yourself; tracks without lyrics are now classified in
  four tiers instead of a blanket red "no lyrics"
  歌词管理：没搜到词的歌可以一键全部重试（也可只重试筛选出的那些），还能
  手动「标为纯音乐」；无词条目改为四档分级，不再一律红色「无歌词」
- A storage-style lyrics library panel in Settings: total count, a
  proportion bar of word-synced / line-synced / plain / instrumental,
  translation and romanization tallies
  设置页新增「歌词库」统计面板：总数、逐字/逐行/纯文本/纯音乐比例条、
  译文与罗马音统计，读法照系统设置的储存空间
- The manual lyrics search window is resizable and draggable, each
  candidate shows title / artist / album on separate lines, candidates
  with identical text are labeled, and sources that couldn't be reached
  are reported separately (DNS / connection / server) instead of
  counting as "no result"
  「搜索候选歌词」窗口可拖动、可改大小；每条候选的歌名/歌手/专辑分行显示；
  文字相同的候选带标注；连不上的源单独归因（DNS/连接/服务器），不再和
  「没搜到」混为一谈
- Picking lyrics from the overlay's quick-search keeps the window open,
  so you can switch sources and listen until one sounds right
  悬浮歌词的快捷搜索小窗采纳候选后不再关窗——边听边换源，点即切
- Source priority is reordered by dragging now (arrows stay for
  keyboard and VoiceOver)
  歌词源「顺序优先」列表支持拖拽排序（上下箭头保留给键盘和 VoiceOver）
- Japanese lyrics typed with simplified-Chinese glyphs by some sources
  are repaired back to proper kanji — rule-based, no lookup table
  日文歌里被源写成简体字的日文汉字自动修回（纯通用规则，不维护人工表）

Improved / 改进
- Spotify position accuracy: anchors are pinned at stream-event arrival
  (±20ms), stale anchor republishes are recognized and ignored, pauses
  freeze at the pause instant, and a one-shot probe corrects the late
  anchor after ads
  Spotify 位置精度：锚点按事件到达时刻钉住（±20ms）、识别并忽略陈旧锚点
  重发、暂停冻结在暂停那一刻、广告后用一次性探针校正晚发的开播锚点
- Lyrics matching v15: Cantonese and Mandarin versions of the same song
  are inferred and judged across the whole candidate batch, so a
  correctly tagged "(粤语)" candidate no longer loses to the
  wrong-language one
  歌词匹配 v15：同曲的粤语/国语版本改为批级推断加双向判决，标着「(粤语)」
  的正确候选不再输给另一个语种的
- Matching also got stricter along the way: bare "(Edit)" cuts no
  longer masquerade as the original, translations baked into the lyric
  body are split out, and candidates are ranked by how well their
  reported duration fits the track
  匹配还顺带更严了：裸「(Edit)」剪辑版不再冒充原版、混进正文的翻译行会被
  拆出来、候选按上报时长与歌曲的吻合度排序
- Lyric sources you disabled are no longer queried at all
  关掉的歌词源不再发出任何请求
- All lyric sources share a system-DNS-first, DoH-fallback connection
  path — fixes six sources being unreachable under VPN-pushed DNS
  九个歌词源统一走「系统 DNS 优先、失败退 DoH」的连接路径——修好 VPN 下发
  DNS 时六个源整体连不上的问题
- The alias retry round re-queries only the sources that are missing
  usable candidates, instead of all-or-nothing
  歌手别名重查改为只补查缺候选的那几个源，不再「全无候选才救急」
- Default source order re-ranked by measured adoption; trailing credit
  lines no longer inflate a candidate's duration score, and 指导/总监/
  策划/导演 credit lines are filtered too
  默认歌词源顺序按实测采用率重排；尾部署名行不再虚增候选的时长评分，
  「指导/总监/策划/导演」类署名行也会被过滤
- Karaoke word-fill is a per-surface toggle now (overlay / island /
  menu bar); the Lyrics Window always renders word-by-word
  卡拉OK逐字填色改为悬浮歌词/灵动岛/菜单栏各自的开关；歌词窗口始终逐字
- Launch at login is a standard system login item now (visible in
  System Settings), and restarts run the app at proper UI priority —
  animations no longer risk being throttled
  开机启动改为系统登录项（系统设置里可见），重启后以正常 UI 优先级运行，
  动画不再有被降速的风险
- Settings copy was trimmed across the board — shorter titles, fewer
  lecturing subtitles, tighter help bubbles
  设置页文案全面精简——标题更短、副标题更少、气泡说明更克制
- A corrupted config file is never silently overwritten anymore: it's
  quarantined with a banner and an explicit recovery path, and
  background-service restarts now report their result in the settings
  window
  配置文件损坏不再被静默覆盖：改为隔离保留、横幅提示、明确的恢复出口；
  功能开关保存后，后台服务重启的结果也会显示在设置窗口里

Fixed / 修复
- The notch no longer expands when the pointer is merely below it
  灵动岛不再在光标只是移到卡片下方透明区时就展开
- Notch animations: collapsing no longer undershoots and crawls back,
  expanded content crossfades in place instead of sliding, and the
  equalizer bars no longer flicker during size changes
  灵动岛动画：收回不再先缩过头再爬回来，展开内容原地淡入淡出而不是平移，
  音浪条在卡片变形时不再闪跳
- The menu bar preview in Settings no longer flashes when the status
  item is rebuilt
  设置页的菜单栏预览不再在状态栏项重建时闪一下
- Play counts Last.fm was slow to index are re-probed with backoff
  instead of being stuck at "no count"; tapping a count shows exactly
  which spellings were merged into it
  Last.fm 迟迟没计入的播放次数会按退避重探，不再被永久钉成「没有」；点开
  次数还能看到它由哪些写法合并而来
- "Back to current track" in Lyrics Manager scrolls to the right row on
  the first click
  歌词管理的「回到当前播放」第一次点就滚到位
- The search sheet's source counter is derived from the source list
  itself — no more "0/8" next to "nine sources"
  搜索弹窗的源计数直接读源清单，不会再出现「0/8」旁边写着「九个源」

| Chip / 芯片 | dmg | zip |
|---|---|---|
| **Apple Silicon** (M1 and later, recommended) / **Apple M 系列**（推荐） | [Lyrimuse-v1.6.0-macos.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.6.0/Lyrimuse-v1.6.0-macos.dmg) | [Lyrimuse-v1.6.0-macos.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.6.0/Lyrimuse-v1.6.0-macos.zip) |
| **Intel** / **Intel 芯片**（也能在 Apple Silicon 上跑，但体积更大、没必要） | [Lyrimuse-v1.6.0-macos-intel.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.6.0/Lyrimuse-v1.6.0-macos-intel.dmg) | [Lyrimuse-v1.6.0-macos-intel.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.6.0/Lyrimuse-v1.6.0-macos-intel.zip) |

Not sure which one? Check your chip under **About This Mac**.
不确定该下哪个？打开「关于本机」看芯片是 Apple M… 还是 Intel Core…

47 commits since v1.5.0.

**Full Changelog**: https://github.com/Yudaotor/lyrimuse/compare/v1.5.0...v1.6.0

## v1.5.0

The lyrics matching algorithm was overhauled — concert recordings should
stop getting studio lyrics, and vice versa. YouTube Music and Spotify
playing in a browser are now properly supported as players, and the UI
speaks Traditional Chinese now. Worth knowing before you upgrade: first
launch re-scores your library in a throttled background pass, so some
tracks will switch to a better match over the following hours (a new
"follow algorithm upgrades" toggle lets you freeze picks instead); the
player setting is now multi-select (your old choice carries over); the
notch's auto-hide switches are now separate from the desktop overlay's;
and Intel Macs get in-app auto-update from this version on — but v1.5.0
itself needs one last manual install.

歌词匹配算法做了一轮大修——演唱会现场歌曲不该再拿到录音室歌词，反过来也一样；
网页版 YouTube Music 和 Spotify 也正式当播放器支持了；界面新增繁体中文。升级
前值得知道：首次启动会在后台节流地给全库重新打分，接下来几个小时里会有一些歌
换上更对的歌词（新增「自动跟进算法升级」开关，不想被后台换的可以关掉）；播放
器设置改成多选（原单选值自动带过来）；灵动岛的自动隐藏开关跟悬浮歌词拆开了；
Intel 从本版起有 App 内自动更新——但 v1.5.0 本身还得手动安装最后一次。

New / 新功能
- Select several players at once instead of one
  播放器支持多选
- YouTube Music and Spotify in a browser are properly supported as
  players — in whichever browser you pick; lyrics sync precisely to the
  page's own progress, with a one-click self-test
  正式支持网页版 YouTube Music 和 Spotify 当播放器，浏览器可自选：歌词按页面
  自己的进度精确同步，可一键自检
- YouTube Music (LyricFind) and Kuwo join as lyrics sources — eight in
  total now
  新增 YouTube Music（LyricFind）和酷我两个歌词源，总数达到八个
- The UI is available in Traditional Chinese, as a third interface
  language alongside Simplified Chinese and English
  界面新增繁體中文，与简体中文、英文并列的第三种界面语言
- Cantonese songs get word-aware Jyutping readings; all four romanization
  languages now default to on
  粤语歌自动标注粤拼（按词消歧）；罗马音语言开关四项默认全开
- Hand-picked lyrics can be locked against automatic rematching (new
  toggle, applied retroactively)
  手动选定的歌词可以锁定，不再被自动匹配换掉（新开关，可追溯生效）
- Background lyric upgrades can be turned off entirely — settled picks
  then stay put until you re-search yourself
  新增「自动跟进算法升级」开关：关掉后已选定的歌词不再被后台换掉
- A first-time lyrics search can be stopped — the song settles as "no
  lyrics" instead of searching forever
  首次联网搜歌词可以「停止搜索」，停止后落定为「暂无歌词」，不再一直转
- Six new global hotkeys, with conflict detection and on-screen feedback
  六个新全局快捷键（歌词搜索、翻译、读音、灵动岛歌词、菜单栏歌词、偏移归零），
  带冲突检测和屏幕反馈
- The notch's expanded view is composable: track-info header, playback
  controls, next-line preview, lyric-offset control and per-row cover art
  are all toggleable
  灵动岛展开区可自由拼装：曲目信息头部、播放控制键、下一句预览、歌词微调、行
  尾封面都能开关
- The notch's top row is configurable too: each ear picks its module
  (title / artist / album / cover / controls / elapsed / remaining /
  none), the equalizer can be turned off or moved to either ear (and was
  redrawn), lyrics can be hidden entirely, pause-collapse is optional,
  and the minimum width is much lower
  灵动岛顶行也能拼：左右耳各自八选一（歌名/歌手/专辑/封面/播放控制/已播时长/
  剩余时长/不显示），音浪可关、可换边（样式也重画了），「显示歌词」可整个关
  掉，「暂停缩回」可选，最小宽度大幅放宽
- The notch animates in and out — pausing shrinks the card back into the
  notch instead of it vanishing — and gained its own lyrics alignment
  setting
  灵动岛有了出/收场动画（暂停时整卡缩回刘海，不再瞬间消失），并新增自己的
  歌词对齐方式
- The overlay, menu bar and notch settings pages are all editors now,
  with live preview and reset-to-defaults; menu-bar lyrics gained an
  alignment mode; a one-time tip shows that ⌘-dragging moves the icon
  悬浮歌词、菜单栏、灵动岛的设置页都改成带实时预览的编辑台，可一键恢复默认；
  菜单栏歌词新增对齐方式；首次启动提示 ⌘ 拖拽可挪图标
- Menu bar: a progress icon next to the lyrics (fills bottom-up with
  playback, Kugou-style), playback controls on hover, and adjustable
  lyric font weight and size
  菜单栏：歌词旁新增进度图标（随播放进度自下而上染色，仿酷狗）、悬停显示播放
  控制三键、歌词字重和字号可调
- Desktop overlay: a hover control row (expand to lyrics window /
  settings / close), a ⚙ quick-settings menu with a standalone
  lyric-search mini window, an unlock button right on the overlay, and an
  alignment setting; the control capsule is smaller and uses a
  liquid-glass look (macOS 26+)
  悬浮歌词新增悬停控制排（展开到歌词窗口/设置/关闭）、⚙ 快捷设置菜单和独立的
  「搜索歌词…」小窗、锁定后可在悬浮窗上直接解锁，还有对齐方式设置；控制胶囊
  整体缩小、换液态玻璃材质（macOS 26+）
- Desktop overlay: stroke color presets (white text + black stroke, black
  text + white stroke), with black text + white stroke + follow-cover as
  the new default look, and the settings preview now replicates the real
  word-by-word karaoke fill
  桌面悬浮歌词：新增描边配色预设（白字黑边、黑字白边），黑字白边+跟随封面成为
  新默认外观，设置页预览条现在会真实重放逐字卡拉OK填色
- Duet lyrics show a speaker indicator, so you can see who's singing
  对唱歌词显示声部指示（圆点+细竖线），一眼看出谁在唱
- The lyrics window's right pane is now Play History, replacing the play
  queue: day-grouped records with paging — or your local pending listens
  when Last.fm isn't connected
  歌词窗口右栏改成「播放记录」（取代播放队列）：按天分组、可翻页；未连
  Last.fm 时显示本地待提交的收听
- The Lyrics Manager gained sorting (11 orderings), an offset column,
  album search, a placeholder row while a song is being searched,
  candidate covers in the decision panel, and round labels on multi-round
  searches
  歌词管理新增排序（11 种）、「偏移」列、按专辑搜索、搜索中的歌也有占位行；
  决策面板显示候选封面；搜索进度标注轮次
- Settings shows lyrics-library stats, with translations split into
  source-provided vs machine-translated
  设置新增歌词库统计面板，译文按「源自带 / 机翻」分开统计
- The lyrics search shows each source's availability and failure reason,
  and Settings gained a one-click lyric-source test
  联网搜索能看到各歌词源的可用情况和失败原因；设置页新增歌词源一键测试
- The Dock icon has a right-click menu (Settings / Lyrics Manager /
  Lyrics Window / Last.fm), the lyrics window's title bar gained a
  settings button, and the "no lyrics" / "network failed" empty states
  offer a Search Lyrics button right there
  Dock 图标有了右键菜单（设置/歌词管理/歌词窗口/Last.fm）；歌词窗口标题栏加
  了设置按钮；「暂无歌词」「网络连接失败」两个空态页直接给出「搜索歌词…」按钮
- The About page was redesigned — live GitHub star count, usage and
  copyright notes, and a third-party licenses list
  关于页重新设计：显示仓库实时 star 数，新增「使用与版权说明」和「第三方许可」
- Every outbound network request is audit-logged, and the diagnostics
  export got much richer
  所有外发网络请求有审计日志；诊断导出的内容大幅扩充
- In-app auto-update now covers Intel Macs
  App 内自动更新对 Intel 生效
- The player picker is an icon grid; trusted players show their real icons
  播放器选择改成图标网格；信任列表显示各 App 真实图标

Lyrics matching & scoring / 歌词匹配与打分
- Different concerts of the same song are now told apart
  同一首歌的不同场演唱会能分开了
- QQ Music can find live-album tracks now
  QQ 音乐搜得到现场专辑曲目了
- QQ lyrics carry their official translation, romanization and Japanese
  furigana tracks now
  QQ 源歌词现在能带上官方译文、罗马音和日语假名标注
- Album names glued across scripts ("The One演唱会") tokenize correctly,
  and an album named 演唱会/现场/音乐会 counts as a live version
  中英文粘写的专辑名（「The One演唱会」）能正确分词；专辑名带「演唱会/现场/
  音乐会」的按现场版对待
- Variants with the right duration on the right album no longer lose over
  a version tag; NetEase picks anchor on duration + album, with the
  album's track list as a search fallback
  时长和专辑都对的变体不再因版本限定词落选；网易云按时长+专辑锚定，搜索不到
  时用专辑曲目单兜底
- "DJ remix" versions riding the original artist's name are no longer
  accepted as the original
  顶着原唱歌手名的「DJ 某某版」混音不再被当成原版收下
- Chinese-catalog matching got a batch of fixes: traditional/simplified
  artist spellings, bracketed aliases, Cantonese vs Mandarin versions of
  a song, mixed-script artist names, and variant Han characters (one
  variant glyph used to make every Chinese source miss the song)
  中文曲库匹配一批修正：繁简艺名、括号别名、同一首歌的粤语/国语版、中英混排
  艺名、汉字异体字（原来一个异体字就能让三家中文源全搜不到）现在都能对上
- Kugou candidates are ranked across the whole result page
  酷狗候选改成整页排序
- When a lyric's two timing tracks contradict each other, the bad one is
  dropped or repaired instead of trusted
  一份歌词的行级/逐字两套时间轴互相矛盾时，坏的那套会被弃用或修复，不再照单
  全收
- Word-timing bonuses no longer overrule a better title match; romanized
  stage names ("Khalil Fong") no longer get correct Chinese lyrics
  rejected as the wrong language
  逐字时间轴加分不再压过更对的标题吻合；罗马化艺名歌手的中文歌词不再被误判成
  「语言对不上」
- When no source has synced lyrics, plain-text lyrics are adopted
  automatically as a fallback
  全部源都只有纯文本歌词时会自动采纳兜底，不再必须手动采纳
- Blocked sources retry through the system proxy, and a failing source
  cools down on its own instead of slowing every search
  歌词源被网络屏蔽时自动经系统代理兜底；单个源故障会按原因自行冷却，不再拖慢
  整轮搜索
- NetEase lyrics no longer show literal \' artifacts
  网易云歌词不再出现字面的 \'

Last.fm & scrobbling / Last.fm 与打卡
- Paging through listening history is fast now
  翻听歌历史快了
- "On this day" reports failures and offers a retry instead of a blank
  page; the tab became "Footprint" — a local listening-footprint card
  plus a smarter look-back that widens to the whole week when the exact
  day is empty
  「那年今日」失败时不再空白，可重试；该段升级为「足迹」——本地收听足迹卡 +
  更会找料的「那年今日」（当天没记录会放宽到那一周）
- Ads on YouTube Music / Spotify web no longer enter the listening
  history
  YouTube Music / Spotify 网页版的广告不再混进收听历史
- Covers verified by your own library take precedence over Last.fm's
  wrongly matched art
  本机已核实的封面优先于 Last.fm 配错的图
- Failed scrobbles are no longer silently lost — they're logged locally
  and can be backfilled, and a backfill batch isn't permanently
  quarantined by one rate limit
  打卡失败不再默默丢失——本地留痕、可回填补交；回填批次不再因一次限流被永久
  隔离
- Play counts merge alternate spellings of the same song or artist
  (Chinese/English titles, traditional/simplified, romanized names)
  across stats, charts and digest notifications
  播放次数会合并同一首歌/同一歌手的不同写法（中英文歌名、繁简体、罗马字），
  统计、榜单和日报/周报推送同口径
- Scrobbles submit exactly what the player reported; multi-artist
  credits can go out as-is, first-artist-only, or via a smart mode that
  follows Last.fm's own catalog; scrobbling is now documented
  (docs/scrobbling.md)
  打卡按播放器上报的信息原样提交；合唱署名可选原样、只发第一位，或按 Last.fm
  自己的编目判断的智能档；打卡机制有了公开文档（docs/scrobbling.md）

Fixes / 修复
- Now-playing covers got a batch of accuracy fixes: artwork sent by the
  player itself is used first, wrong-edition album art is corrected, and
  Apple covers doubled in resolution
  正在播放的封面一批对版修复：优先用播放器自己送来的封面、同名不同版专辑不再
  配错图、Apple 封面分辨率翻倍；网页展示页遇到设备直送封面不再空白
- Searching lyric candidates dropped from minutes to seconds in the worst
  case
  「搜索候选歌词」最坏情况从两三分钟降到几秒
- NetEase rate limiting is handled properly now — exponential backoff, a
  steadier endpoint, and no more false "rate limited" labels on sources
  that simply had no match
  网易云限流治理：指数退避、换更稳的端点；「没给出候选」不再被误标成限流
- AMLL's embedded translations were never actually read; machine
  translation no longer skips repeated chorus lines
  AMLL 自带的译文此前一直没被读取，已修；机翻不再漏掉重复的副歌行
- Translation or romanization lines no longer vanish over whitespace
  variants
  翻译/罗马音不再因空格种类差异整行消失
- The LRC [offset:] tag now works end to end, including the web page
  LRC 的 [offset:] 标签全链路生效（含网页端）
- The overlay's playback buttons register clicks where they're drawn
  悬浮歌词的播放控制按钮点哪儿是哪儿（命中区不再偏移）
- Notch lyrics stay readable on bright covers
  灵动岛跟随封面时，亮色封面下歌词也看得清
- Adopting a search result from the lyrics window no longer permanently
  freezes that song's lyrics
  从歌词窗口采纳歌词不再被悄悄永久冻结
- Rematch shows its actual outcome instead of a generic "no conclusion"
  重新匹配能显示具体结论了
- The Lyrics Manager highlight follows track changes; its filter bar no
  longer reflows on selection
  歌词管理高亮行跟随切歌；筛选栏选中时不再跳动
- The menu-bar panel opens over fullscreen apps and dismisses on Space
  change
  菜单栏面板在全屏 App 上能弹出，切换空间自动收起
- Platform promo lines and credit/staff lines are filtered out of lyrics
  歌词里的平台宣传行和署名/职员表行会被过滤
- Lyrics-window polish: background tinting no longer over-saturates
  near-black covers, and the volume capsule doesn't linger after playback
  stops
  歌词窗口：纯黑封面的背景不再渲染得过艳；停播后音量胶囊不再残留
- The Settings window keeps a fixed title; windows are listed in the
  Window menu; Dock reopen only auto-opens lyrics when nothing else is open
  设置窗口标题固定；窗口注册进「窗口」菜单；Dock 重开仅在没有其它窗口时弹歌词
- Importing an iCloud backup actually downloads it and validates it first
  iCloud 导入备份会真的触发下载，并先校验文件
- The "now scrobbling" count no longer goes stale, and "Nth listen" no
  longer shows a frozen old count for songs you haven't played in a while
  「正在记录」计数不再和实际播放次数脱节；久未听的老歌再听时「第 N 次听」不再
  显示冻结的旧次数

Ops / 运维
- The release pipeline validates the update feed at tag time
  发布流水线在打 tag 时校验更新源结构
- build.sh installs atomically, so concurrent builds can't corrupt the app
  build.sh 改成原子安装，并发构建不再弄坏已装的 App
- The collector reports the app's own version, so Settings can no longer
  show two mismatched version numbers
  采集服务版本号与 App 同源，设置页不再出现两个对不上的版本号

| Chip / 芯片 | dmg | zip |
|---|---|---|
| **Apple Silicon** (M1 and later, recommended) / **Apple M 系列**（推荐） | [Lyrimuse-v1.5.0-macos.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.5.0/Lyrimuse-v1.5.0-macos.dmg) | [Lyrimuse-v1.5.0-macos.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.5.0/Lyrimuse-v1.5.0-macos.zip) |
| **Intel** / **Intel 芯片**（也能在 Apple Silicon 上跑，但体积更大、没必要） | [Lyrimuse-v1.5.0-macos-intel.dmg](https://github.com/Yudaotor/lyrimuse/releases/download/v1.5.0/Lyrimuse-v1.5.0-macos-intel.dmg) | [Lyrimuse-v1.5.0-macos-intel.zip](https://github.com/Yudaotor/lyrimuse/releases/download/v1.5.0/Lyrimuse-v1.5.0-macos-intel.zip) |

Not sure which one? Check your chip under **About This Mac**.
不确定该下哪个？打开「关于本机」看芯片是 Apple M… 还是 Intel Core…

26 commits since v1.4.0.

**Full Changelog**: https://github.com/Yudaotor/lyrimuse/compare/v1.4.0...v1.5.0
