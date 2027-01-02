# 2026 年 macOS 桌面歌词软件对比：Lyrimuse vs LyricsX vs Lyric Fever

**语言：** [English](lyrics-apps-comparison.md) | **简体中文**

> **利益相关声明**：本页由 Lyrimuse 作者维护，请带着这一点来读。
> 下表所有事实均于 **2026-12-24** 逐项对照各项目自己的公开仓库、README 与发布说明核实；"—" 表示该项目
> 自己的公开资料中**未标称**此能力（截至核实日期），不代表一定没有。欢迎指正——
> [提 issue](https://github.com/Yudaotor/lyrimuse/issues)。

**LyricsX 还在维护吗？** 不活跃了：[LyricsX](https://github.com/ddddxxx/LyricsX) 的最后一个
发布版是 **2022 年 4 月的 v1.6.3**，主分支最后一次改动在 2022 年 5 月，之后只有同步社区翻译的
分支还在更新。搜「LyricsX 替代」的人多半是带着这个
问题来的，所以这里给一份基于事实的、当下仍在活跃维护的开源选择对比：

- **[Lyric Fever](https://github.com/aviwad/LyricFever)**（MIT）——Spotify + Apple Music
  的歌词体验，要求 macOS 15+，自称 "spiritual successor to LyricsX"。
- **[Lyrimuse](https://github.com/Yudaotor/lyrimuse)**（GPL-3.0，即本项目）——逐字同步歌词，
  除 Apple Music、Spotify、Amazon Music 外**原生支持国内播放器（QQ 音乐、网易云音乐、酷狗、酷我、波点音乐、汽水音乐、洛雪音乐）和 KKBOX**，还支持
  YouTube Music 客户端 Kaset，以及浏览器里播放的 YouTube Music / Spotify 网页版
  （Firefox、Zen 等 Firefox 内核的浏览器先装 [Lyrimuse 扩展](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/)）；国内外歌词源自动查证，**全部候选统一打分、择优胜出**
  （每首歌的决策过程可查）；翻译，日语、韩语、普通话、粤语都能标读音；Last.fm 与 ListenBrainz 打卡（scrobble）
  加本地听歌统计；歌词还能显示在触控栏上，Discord 状态也能显示正在听的歌。macOS 14+，Apple Silicon 与 Intel 都有构建。

## 逐项对比（2026-12-24 核实）

| | **Lyrimuse** | **LyricsX** | **Lyric Fever** |
|---|---|---|---|
| 许可证 · 价格 | GPL-3.0 · 免费 | MPL-2.0 · 免费 | MIT · 免费 |
| 最新发布 | v1.16.0（2026-12） | v1.6.3（2022-04） | v3.3（2025-11） |
| 最低 macOS | 14（Sonoma） | 10.11 | 15（Sequoia） |
| 支持的播放器 | Apple Music、Spotify、QQ 音乐、网易云音乐、酷狗、酷我、波点音乐、汽水音乐、洛雪音乐、KKBOX、街声、Amazon Music、Kaset（YouTube Music）、Pear Desktop（YouTube Music）、ytm-rs（YouTube Music）、reAMP、VOX、Pine Player、foobar2000、Cog、Swinsian、Plexamp、MyGo Music、Audirvana、Serato DJ、IINA、Any Listen、VLC、微信读书（听书）、Apple Podcasts（播客单集不当歌，但缓存了文字稿的单集会逐词显示文字稿，Spotify 的播客单集也一样）——可任意组合 | Apple Music、Spotify、Vox、Audirvana、Swinsian（经其 MusicPlayer 组件） | Spotify、Apple Music |
| 浏览器网页播放器 | YouTube Music 与 Spotify 网页版，跟随页面自身进度同步 | — | — |
| 自动查证的歌词源 | 网易云、QQ 音乐、酷狗、酷我、咪咕、LRCLIB、LyricFind、Deezer、AMLL、汽水音乐、VIBE、Genie、PetitLyrics、Zing MP3、Megalobiz、Better Lyrics、Unison、Apple Music（官方源，需连账号） | 多个（经其 LyricsKit 组件） | 3 个：Spotify、LRCLIB、网易云 |
| 匹配选择 | 所有源的全部候选统一打分（歌名/歌手/专辑/上报时长吻合度 + 逐字时间轴等质量信号）；每首歌都有决策面板，列出各候选得分与胜出原因；手动选定的歌词会被锁定、绝不被自动覆盖 | — | — |
| 逐字同步 | 是，跨源支持（含 Apple Music 官方逐字、人工整理的 AMLL 逐字库） | 经 LRCX 逐字时间标签，取决于源是否提供 | — |
| 翻译 | 优先源自带的社区翻译，否则设备端 Apple 翻译（20 种目标语言）+ 在线兜底；还可以加上在本机翻译的 Bergamot，用自己 API Key 的 Microsoft、DeepL、小牛翻译或 Google，或者大模型，顺序自己排 | 显示源自带的翻译 | Apple 设备端翻译，可以按歌设定原文语言 |
| 读音 | 日语标罗马音或只给汉字标平假名、韩语标罗马音、普通话标拼音、**粤语标粤拼**、闽南语标台罗，俄语、泰语、希腊语、印地语等十八种语言按各语言的官方体系或 ISO 标准标；逐行判断，每种语言可以分别开关 | — | 日语罗马音 |
| 简繁转换 | 支持，独立于界面语言 | 支持 | 支持，另有香港、台湾两种繁体 |
| 对唱/多歌手分行 | 支持（源标注了演唱者时） | — | — |
| 打卡与听歌统计 | Last.fm + ListenBrainz 打卡、补传、两边互相同步、本地历史、榜单、听歌热力图 | — | — |
| 展示形态 | 桌面悬浮歌词、灵动岛胶囊、菜单栏歌词、触控栏歌词、完整歌词窗口、手机或平板上的网页歌词、OBS 浏览器源 | 桌面 + 菜单栏 + 触控栏 | 菜单栏、全屏视图、卡拉 OK 弹窗 |
| Discord 状态 | 在你的 Discord 资料卡上显示正在听的歌名、歌手、专辑、封面、进度，还可以显示正在唱的这句歌词（默认关闭，只和本机的 Discord 桌面版通信） | — | — |
| 界面语言 | 16 种：英文、简体中文、繁体中文、日文、韩文、西班牙文、法文、德文、意大利文、巴西葡萄牙文、越南文、俄文、乌克兰文、泰文、土耳其文、印地文 | 多语言（Crowdin） | 英文、简体中文、繁体中文 |

Lyric Fever 按已发布的 v3.3 比。它的主分支之后又加了 QQ 音乐、酷狗、Spicy Lyrics 和 PetitLyrics 四个歌词源，
也能读逐字歌词，但还没有随版本发布。

## Lyrimuse 的定位

Lyrimuse 面向另外两家没有完全覆盖的听歌方式：你用 **QQ 音乐、网易云音乐、酷狗、酷我、波点音乐、汽水音乐、洛雪音乐、KKBOX、街声、Amazon Music 或 Kaset** 听歌
（不只是 Apple Music / Spotify）；你在**浏览器里开 YouTube Music 或 Spotify 网页版**、
也想要跟着页面进度精确同步的桌面歌词；你想在原文旁边看到**普通话拼音、粤拼或韩语罗马音**；或者你想让
**Last.fm / ListenBrainz 打卡和听歌统计**与歌词在同一个应用里完成——全部免费、开源、
持续维护中。

匹配这件事也是**打分决策，不是「谁先返回用谁」**：用过多源歌词软件的人都体会过匹配到错误
版本的痛。Lyrimuse 把所有源的全部候选按歌名/歌手/专辑/上报时长的吻合度加逐字时间轴等质量
信号统一排名，每首歌的决策连同各候选得分都摆给你看；之后某个源出现更干净的版本还能自动升级
换上——而你手动选定的歌词会被锁定，绝不被自动覆盖。

<p align="center"><img src="images/app-resolution-decision.png" width="560" alt="解析决策面板——每个候选的得分与胜出原因"><br><sub>每首歌的解析决策面板：各候选得分逐项列出，赢家为什么赢一目了然。</sub></p>

**安装：** `brew install --cask yudaotor/lyrimuse/lyrimuse`
（Apple Silicon 与 Intel 都支持），或到 [Releases 页面](https://github.com/Yudaotor/lyrimuse/releases/latest)
下载——完整安装方式见[快速开始](https://github.com/Yudaotor/lyrimuse/blob/main/README.zh-CN.md#快速开始)。

**分步说明：** [Apple Music 悬浮歌词](apple-music-floating-lyrics.zh-CN.md) · [Spotify 菜单栏歌词](spotify-menu-bar-lyrics.zh-CN.md) · [浏览器里的 YouTube Music](youtube-music-browser-lyrics.zh-CN.md)
