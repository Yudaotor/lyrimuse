<div align="center">

<img src="docs/images/app-icon.png" width="120" alt="Lyrimuse 图标">

# Lyrimuse

**桌面歌词，为 Mac 全新构想。**

[![下载](https://img.shields.io/badge/%E4%B8%8B%E8%BD%BD-%E6%9C%80%E6%96%B0%E7%89%88-c9365c?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/Yudaotor/lyrimuse/releases/latest) [![Homebrew](https://img.shields.io/badge/Homebrew-%E4%B8%80%E8%A1%8C%E5%AE%89%E8%A3%85-555?style=for-the-badge&logo=homebrew&logoColor=white)](#快速开始) [![官网](https://img.shields.io/badge/%E5%AE%98%E7%BD%91-lyrimuse-555?style=for-the-badge)](https://yudaotor.github.io/lyrimuse/zh/)

**语言 / Language:** [English](README.md) | **简体中文** | [繁體中文](README.zh-Hant.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Español](README.es.md) | [Français](README.fr.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português (Brasil)](README.pt-BR.md) | [Tiếng Việt](README.vi.md) | [Русский](README.ru.md) | [Українська](README.uk.md) | [ไทย](README.th.md) | [Türkçe](README.tr.md) | [हिन्दी](README.hi.md) | [Bahasa Indonesia](README.id.md)

![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-blue)
![Architecture](https://img.shields.io/badge/arch-Apple%20Silicon%20%2B%20Intel-blue)
[![Latest release](https://img.shields.io/github/v/release/Yudaotor/lyrimuse)](https://github.com/Yudaotor/lyrimuse/releases/latest)
[![Last commit](https://img.shields.io/github/last-commit/Yudaotor/lyrimuse/dev)](https://github.com/Yudaotor/lyrimuse/commits/dev)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
[![Sponsor](https://img.shields.io/badge/Sponsor-%E2%9D%A4-ea4aaa?logo=githubsponsors&logoColor=white)](https://github.com/sponsors/Yudaotor)
[![Discord](https://img.shields.io/badge/Discord-Join-5865F2?logo=discord&logoColor=white)](https://discord.gg/N7gVy66Gp3)
[![Telegram](https://img.shields.io/badge/Telegram-Join-26A5E4?logo=telegram&logoColor=white)](https://t.me/lyrimuse)
[![QQ](https://img.shields.io/badge/QQ-Join-1EBAFC?logo=qq&logoColor=white)](https://qm.qq.com/q/Nb4TlwfnQy)

</div>

https://github.com/user-attachments/assets/56317c1c-3a60-4091-bea7-8f933832334c

<p align="center">喜欢 Lyrimuse 的话，欢迎点个 <a href="https://github.com/Yudaotor/lyrimuse">star</a> ⭐，让更多人发现它</p>

<p align="center"><a href="#功能特性">功能特性</a> · <a href="#快速开始">安装</a> · <a href="#常见问题">常见问题</a> · <a href="#排查">排查</a> · <a href="#卸载">卸载</a> · <a href="#许可与版权说明">隐私与版权</a></p>

Lyrimuse 是一款开源的 Mac 桌面歌词软件。它待在菜单栏里，跟随播放逐字高亮歌词，可以常驻置顶、悬浮在所有窗口之上，也可以放进菜单栏、刘海下的灵动岛胶囊、触控栏或完整的歌词窗口。支持 Apple Music、Spotify、QQ 音乐、网易云音乐、YouTube Music 客户端 Kaset 等三十一款播放器和浏览器里的网页播放器，并从十八个歌词源中打分挑选最合适的版本，还能显示翻译和读音。另外还内置 Last.fm 听歌档案和打卡。

**从 LyricsX 过来？** LyricsX 自 2022 年 4 月后就没有再发布新版本。Lyrimuse 覆盖了它的核心功能并持续更新，还补上了国内播放器、KKBOX、街声、Amazon Music、Kaset、Pear Desktop、Aeri、Spotube、Reamp、Pine Player、foobar2000、Cog、Plexamp、MyGo Music、Serato DJ、IINA、Any Listen、VLC、微信读书和网页播放器的支持。详细差异见这份逐项核实过的[与 LyricsX、Lyric Fever 的对比](docs/lyrics-apps-comparison.zh-CN.md)。

**安装：** 推荐用 Homebrew，Apple Silicon 和 Intel 通用，还会顺手处理首次打开时的 Gatekeeper 拦截。想手动安装，可以从[最新 Release](https://github.com/Yudaotor/lyrimuse/releases/latest) 下载，步骤见[快速开始](#快速开始)。

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-surfaces-dark.zh-CN.jpg">
  <img src="docs/images/hero-surfaces.zh-CN.jpg" alt="Lyrimuse 歌词展示形态——歌词窗口、灵动岛胶囊、桌面悬浮歌词（逐字染色）、菜单栏歌词、触控栏歌词">
</picture>

<p align="center"><sub>五种显示方式：歌词窗口、灵动岛胶囊、逐字染色的桌面悬浮歌词、菜单栏歌词、触控栏歌词</sub></p>

<img src="docs/images/hero-engine.jpg" alt="Lyrimuse 歌词引擎——歌词管理、逐首歌的解析决策面板（每个候选都有打分）">
<p align="center"><sub>歌词管理，还有一个面板告诉你这首歌为什么用了这份歌词，每个候选都有打分</sub></p>

<img src="docs/images/hero-profile.jpg" alt="Lyrimuse 听歌档案——Last.fm 统计、榜单、空闲听歌总览、全年热力图">
<p align="center"><sub>Last.fm 数据和榜单、没在放歌时的听歌总览，还有一张 GitHub 那样的全年热力图</sub></p>

<img src="docs/images/hero-customize.jpg" alt="Lyrimuse 设置——实时预览编辑台、播放器多选（含网页播放器）、触控栏歌词">
<p align="center"><sub>悬浮歌词和灵动岛都能边调边看预览，播放器可以多选，触控栏上也能看歌词</sub></p>

## 功能特性

> 每一项功能在设置的哪里、装好后默认开着还是关着，见 **[功能清单](docs/feature-list.zh-CN.md)**。

### 逐字同步歌词，自动匹配对的版本
- **逐字高亮**，跟着歌一起走。
- **十八个歌词源，自动帮你查**：网易云音乐、QQ 音乐、酷狗、酷我、咪咕、LRCLIB、LyricFind（经 YouTube Music）、Deezer、AMLL（人工校对的逐字歌词库）、汽水音乐（官方逐字）、VIBE 和 Genie（韩文歌多）、PetitLyrics（日文歌多）、Zing MP3（越南歌多）、Megalobiz（用户贡献的逐行歌词，只查你在听的歌）、Better Lyrics（开源浏览器扩展的公开歌词缓存）、Unison（Better Lyrics 运营的开放社区歌词库）、Apple Music 自己的歌词（在设置里连上账号才有）。Apple Music 的歌词需要订阅，很多歌还带逐字时间轴。你不用自己去搜。
- **翻译和读音**显示在原文下面。歌词源自带社区翻译就用它的；没有的话，可以在设置里打开「无译文时自动翻译」（默认关）：由你的 Mac 用 Apple 系统翻译来翻，歌词不出本机，本机翻不了再用联网翻译。用哪几家、按什么顺序在「翻译来源」里排，还可以加上在本机翻译的 Bergamot，用自己 API Key 的 Microsoft、DeepL、小牛翻译和 Google，或者自己接的大模型。译文有 20 种语言可选。读音是一行一行判断的：中文歌里夹了一句日文，就只给那一句标读音，不会给整首歌标上拼音；粤语歌会按词标粤拼；闽南语歌标歌词源给的闽南语读音，没有就标台罗；日语歌可以改成只给汉字标平假名，跟着歌学日语更顺手。俄语、泰语、希腊语、印地语等十八种语言也能标读音，按各语言的官方罗马化体系或 ISO 标准写。假名、拼音、粤拼这类逐字读音默认标在字的下方，「注音位置」选「上方」就标到字的上方。
- **对唱按歌手分开显示**。只要歌词源（或 AMLL）标了哪句是谁唱的，两个人的词就不会挤成一团。
- **歌词窗口里有 Apple Music 那些细节**：和声单独一行放在主句下面，对唱里重叠的两句一起亮到唱完，英文拖长音的词会像 Apple Music 那样放大、发光。
- **歌词可以单独切简体或繁体**，跟 App 界面用什么语言无关。
- **「歌词管理」窗口**，用来收拾歌词：浏览、手改、删除、重新搜索任意一首，可以多选批量删，广告、播客留下的空记录也能一次清掉。某首歌时间对不上，可以单独给它调偏移。还没找到歌词的歌可以一键全部重试，整个曲库也能按现在的匹配规则重新挑一遍，你手改过的不会被动。侧栏的「低可信」一项列出自动匹配里得分最低的那些歌词，方便逐首核对。也可以导入 .lrc 文件或整个文件夹（还没放过的歌也能先存着），或者让它监视一个文件夹。播放本地 MP3、M4A、FLAC 等文件时，还能把歌词写进文件，别的播放器也能显示。
- **同一首歌只用一份歌词。** 同一首歌在不同播放器里放、或者出自不同的专辑版本，都认作同一首：各条目共用歌词和你的手改，播放次数合在一起算。歌词管理里的「同曲条目」能逐行对比这几条，认错的可以拆出去。
- **在歌词窗口里直接修歌词**：搜别的歌词、重新自动匹配，或者用你自己的文本编辑器改。改逐字歌词时只改字，每个字的时间不动。
- **离线也能看**：缓存过的歌词不联网也能显示。

### 听歌档案与打卡：Last.fm 和 ListenBrainz
- **一份完整的听歌档案**。在设置侧栏顶部的「Last.fm 账号」一行一键连上 Last.fm（不用自己申请 API Key，也不用复制 token），或者粘贴 Token 连上 ListenBrainz，就能看到今天、近 7 天和一共听了多少，此刻正在放什么，还有带封面的最近播放，每一首都能点红心，在那一边标喜欢或者取消。歌词窗口、灵动岛和网页歌词能显示这首歌是第几次听。默认按 Last.fm 曲库里的正式条目上送，合唱署名、简繁写法、「- Single」「(Remastered)」这类尾巴都会对齐到真实的歌曲页；想完全原样发送，可以在设置里切到「原始」。ListenBrainz 的匹配模式跟它一样，歌手和歌名按同样的写法发送，另附 MusicBrainz ID（[打卡规则详解](docs/scrobbling.zh-CN.md)）。
- **歌手、专辑、歌曲榜单**，Last.fm 和 ListenBrainz 都能看近 7 天、近 30 天、近一年或全部，每一项都标出比上一期升了还是降了。ListenBrainz 的榜单由本机按你的收听历史算，口径跟 Last.fm 一样。点开一个歌手，能看到你最常听他的哪几首。
- **「足迹」**，两边的页面里都单独一个分页。最上面是一本总账：从第一次打卡算起的第几天、有记录的天数和日均、单日最多、当前和最长的连续天数、今年到现在跟往年同期比，还有离下一个整数里程碑差多少。下面依次是 GitHub 那样的全年热力图（点某一天能看当天听得最多的歌）、按小时和星期几统计的收听时段、常听歌手来自哪些国家和地区，最后是「那年今日」，看看往年的今天你在听什么。
- **每次播放都先记在本地**，还没连 Last.fm 也照记。以后连上，点一下「补交」就能把大约两周内的这些传上去（更早的 Last.fm 不收）。ListenBrainz 暂停提交或没连上时记下的播放，也能在 ListenBrainz 页补交。
- **听到多少才算一次，你来定**：按 Last.fm 默认的 50%，或者 75%、90%，或者整首放完才算；短于 30 秒的曲目算不算也能选。Last.fm 和 ListenBrainz 各设一份。也可以把某个播放器排除在其中一边外面，它放的歌就不会进那一边的记录。
- **这份记录在歌词窗口里也看得到**：没在放歌的时候，窗口会显示听歌总览，而不是一片空白（后面细说）。两边都连着时，用「统计来源」选读哪一边。

### 桌面悬浮歌词、菜单栏歌词、灵动岛、触控栏、完整歌词窗口
- **播放器可以多选，也可以自动识别**。Apple Music、Spotify 和 Kaset 通过「自动化」权限读取；QQ 音乐、网易云音乐、酷狗音乐（Apple 芯片 Mac 上的 iPad 版、概念版也行）、酷我音乐、波点音乐、汽水音乐、KKBOX、街声、Amazon Music、洛雪音乐走 macOS 的 MediaRemote，不需要权限。在设置里随便组合，或者留在自动识别，macOS 显示哪个在「正在播放」就跟哪个。
- **Apple Music 电台也能用**。电台里每首歌的歌词都跟得上；主播说话的时候显示电台名和台标，不会停在上一首。电台有自己的时间偏移，常听的台调一次就好。
- **浏览器里的播放器也能用**。把常用的浏览器配对一次，YouTube Music 或 Spotify 网页版就跟别的播放器一样，歌词按网页自己的进度条走。从 Chrome、Edge 或 Brave 装成 App 的 YouTube Music、Spotify 也一样。有个一键自检，能先告诉你这个浏览器到底能不能被控制。Firefox、Zen 等 Firefox 内核的浏览器也能用，先装上 [Lyrimuse 扩展](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/)就行。放广告时灵动岛会变黑，显示还剩多久、这是第几条广告；YouTube Music 的广告还会出一个跳过按钮，也可以设成自动跳过。
- **怎么显示，你来选**（可以同时开好几种，也可以都不开）：
  - 桌面悬浮歌词：拖到哪儿就停在哪儿，也可以固定在屏幕顶部居中，或者 Dock 上方居中，游戏无边框全屏时也盖得住；
  - 灵动岛胶囊：贴在屏幕顶部，可以从「默认」「极简」「贴顶」「完整」四套样式预设起步，也能存自己的；「歌词放在」可选下方、刘海两侧的两耳、菜单栏那一行正中，或者不显示。可以显示专辑封面，还能把封面模糊后铺在背景里，指针压上歌词行时可以变淡、让点击穿到下层，打开后还能在锁屏上显示。展开后顶部那排快捷按钮能自己排，长按或右键就能就地增删、换位，其中「打开菜单栏面板」会把面板弹在灵动岛正下方；点音浪能切输出设备、调音量；
  - 触控栏歌词：带触控栏的 MacBook Pro 上，当前这句跟着唱到的地方滚动，想要的话还能显示封面和播放控制，在输入框里打字时还能自动收起、露出输入法候选；
  - 歌词窗口：照着 Apple Music 歌词页做的，大小可调，左右两栏，模糊的封面铺底，整首歌词跟着滚到当前这句；Apple Music 有动态封面的专辑，封面也会动；在 Spotify 上有循环短片（Canvas）的歌，背景换成这段短片。歌词逐字填色，字重、已唱颜色和对齐方式都能自己调；在 HDR 屏幕上，「HDR 高亮」还能让已唱的部分亮过普通白色。字号缩放、间距、未唱变暗、模糊几根滑杆能调歌词多大、多疏，没在唱的那几行有多淡多糊；读音和译文还能各自设字体、粗细和颜色。
- **菜单栏歌词（文字模式）**：当前这句直接显示在菜单栏上。句子太长会滚动显示，不会截成半句（想截断也可以改回去）。还能多加一行，显示下一句、译文或读音，灵动岛胶囊也可以这样。
- **菜单栏面板，像「控制中心」一样自己排**：点菜单栏图标打开，里面是正在播放的歌、播放控制和一格格的组件。格子可以拖动、调大小、添加或移除，长按就能调对应的设置，底栏也能自己排，这些格子在设置窗口里也能排；还可以用快捷键打开面板、用键盘操作。
- **拖进度条就能跳**，歌词窗口和灵动岛上都行。
- **随机、循环、喜欢和音量**，在歌词窗口里就能调，播放器允许的都接上了：Apple Music、Spotify、Kaset、QQ 音乐、酷我音乐、波点音乐、Amazon Music 和浏览器里的 YouTube Music，各自支持其中几项或全部；网易云音乐、酷狗音乐、酷我音乐、波点音乐、汽水音乐和洛雪音乐支持喜欢。灵动岛展开后也有喜欢按钮，还能绑快捷键。
- **一键打开这首歌的页面**：在「⋯」菜单或简介面板里点一下。Apple Music 直接在 App 里打开，Spotify 跳到正在放的这首，KKBOX 在它自己的 App 里打开这首歌、专辑或歌手；QQ 音乐、汽水音乐、Spotify、Amazon Music 和 YouTube Music（用 Kaset 放的时候）打开歌曲、专辑或歌手的网页，网易云音乐打开歌曲的网页。链接是查歌词时找好的，或者是从播放器自己存在你 Mac 上的数据里读的，不用再搜。
- **没在放歌的时候**，歌词窗口会显示今天和本周听了多少、「那年今日」，还有一份带封面的最近播放，点一下就跳到 Apple Music 里对应的专辑或歌手页。
- **迷你歌词窗口**：一张小卡片，单行只放当前句、双行加上下一句、多行整页滚动；背景、文字颜色、字体、粗细和已唱颜色都单独调，逐字的卡拉OK效果也能单独关掉。
- **网页歌词：手机、平板当副屏，或者放进直播。** 在别的设备的浏览器里打开歌词窗口，当副屏用；允许的话还能在网页上控制播放、点歌词跳转。「OBS 输出」把悬浮歌词做成透明背景的浏览器源，叠到直播画面上。两样都只在这台 Mac 上能开，打开「允许局域网访问」后，别的设备扫二维码就能连上。
- **歌曲、专辑和歌手简介**：在歌词窗口或展开的灵动岛上点歌名、歌手名、专辑名就能看。专辑和歌手的内容来自 Apple Music，Apple Music 没有时依次用汽水音乐（用汽水放的歌，仅中文界面）、酷狗音乐（用酷狗放的歌，仅中文界面）、网易云音乐（仅中文界面）、YouTube Music 上的维基百科条目（按界面语言）或 Last.fm 的；歌曲简介来自 QQ 音乐（仅中文界面）或 Last.fm。
- **外观随你改**：字体（跟随系统，或者导入自己的 .ttf / .otf）、字号、文字 / 背景 / 阴影颜色（可以存成主题，也可以让文字颜色跟着专辑封面变）、悬浮窗宽度，还有沿着歌词流动的彩虹色。
- **截屏、录屏、共享屏幕时自动隐藏**，你自己照样看得见，别人看不到。
- **暂停时自动收起**，不会一直占着桌面。纯音乐、没有歌词或有 App 全屏时也可以让开，悬浮歌词还能跟着你正在用的那个窗口换到它所在的屏幕。

### 日常用起来的细节
- **简体中文、繁体中文、英文、日文、韩文、西班牙文、法文、德文、意大利文、巴西葡萄牙文、越南文、俄文、乌克兰文、泰文、土耳其文、印地文界面**，切换马上生效，不用重启。翻译有不顺的地方欢迎提 PR，各语言的翻译规范在 `lyrimuse/Localization/`。
- **macOS 26 上用液态玻璃。** 设置、菜单栏面板、歌词窗口、歌词管理和首次引导都换成了液态玻璃，其中大部分还能固定浅色或深色，不跟系统走。
- **全局快捷键**，从隐藏全部歌词到喜欢当前这首，每个常用操作都能绑，默认一个键都不占，用哪个你自己定。每个操作也有对应的 `lyrimuse://` 链接，快捷指令、Raycast、Alfred 都能调，快捷指令还能通过链接取回正在播放的歌（[URL Scheme 说明](docs/url-scheme.zh-CN.md)）。
- **设置可以搜**：在侧栏里打字，会直接滚到对应那一项并高亮，藏在折叠区里的也会自己展开。
- **自动更新**：它会自己检查（也可以在菜单栏里手动查），在设置的「软件更新」页里安装，更新说明和进度都在那一页。想尝鲜可以打开「接收测试版更新」。下好的更新会在你离开、没在放歌时自己装好；下好放满一天还没装，或者关了自动下载时查到新版本，菜单栏图标上会出现一个圆点，还会发一条通知。
- **跟播放器一起启动**，每个播放器单独设置，两个方向都行：打开 Lyrimuse 时顺便打开播放器，打开播放器时顺便打开 Lyrimuse；还可以在它跟着的播放器都退出以后，自己也退出。
- **静默启动**：不想一启动就弹出窗口的话，打开它，启动时只留菜单栏图标。
- **换新 Mac**：把整套设置导出，再到新机器上导入就行。出了问题还能一键导出诊断信息。

### 附加功能（可选）

<details>
<summary>ListenBrainz 同步、Discord 状态、可分享的「正在听什么」网页、日报 / 周报 / 月报 / 年度小结</summary>

下面这些默认都关着，想用哪个就在设置里打开哪个：

- **同时同步到 [ListenBrainz](https://listenbrainz.org)**。每次播放都用同一份读到的播放状态，分别发给 Last.fm 和 ListenBrainz，两边的记录不会对不上。有 Last.fm Pro 时，iPhone 上经 Last.fm 记下的播放也会自动转进 ListenBrainz，Mac 和 iPhone 的记录就合成了一份。以前的 Last.fm 历史也可以从导出的文件导入。ListenBrainz 页跟 Last.fm 页一样有统计、榜单和足迹，还能删掉一条收听，ListenBrainz 整点后生效。可以暂停提交，期间的播放记在本机，之后补交。没发出去的收听进待重发队列，稍后再发。ListenBrainz 有自己的一份「提交收听的播放器」（跟 Last.fm 那份分开）；ListenBrainz 网站上连着 Spotify 或正从 Last.fm 导入、每首会记两次时也会提醒你。
- **一个能分享出去的「正在听什么」网页**：实时播放、历史记录、留言墙、表情回应、访客计数、Top10 歌手榜、黑胶唱片效果、深浅色主题，发到聊天软件里还会展开成预览卡片。效果展示和从零搭建的步骤见 **[网页玩法教程](https://github.com/Yudaotor/nowplaying-workers#readme)**。
- **日报、周报、月报和年度听歌小结**，推送到你设置的渠道，可以同时设置多个（Bark、ntfy、Server酱、飞书、钉钉、企业微信、Telegram、Discord、Slack，或通用 Webhook）。每个渠道都能发送测试，推送记录里看得到是否送达。
- **在 Discord 上显示你正在听的歌**。资料卡和好友列表里显示你在用的播放器、歌名、歌手、专辑封面和进度条，点歌名、歌手打开这个播放器网站上对应的页面；专辑那一行可以换成正在唱的这句歌词，还能加最多两个按钮。封面角上可以带 Lyrimuse 或播放器的小图标，暂停时留着的话换成暂停图标。哪些播放器算、暂停时留不留、角标放什么，都可以自己选；也可以只显示播放器、不写是哪首歌，还能暂时隐藏一段时间。

ListenBrainz 和 Discord 在设置侧栏最上方 Last.fm 下面的「关联平台」里，网页推送在「实验室」里，推送提醒是侧栏里跟其他分类并列的一项。每张卡片都带分步说明：去哪申请 API Key 或 Token、怎么连账号、怎么拿到推送平台的 Webhook 地址。只有网页那项单独写了一份教程，而且也不是非搭不可：只配好 ListenBrainz，网页就已经能显示实时播放和历史，不用部署 Cloudflare Worker。想要留言墙、表情回应、访客计数、Top10 歌手榜和更快的刷新，再照着教程部署一个。

</details>

**自定义歌词来源（实验功能）。** 在「设置 › 实验室 › 自定义歌词来源」里，可以选择本机的一个 JavaScript 文件，或粘贴脚本的 https 地址，把它添加为歌词来源，之后 Lyrimuse 查找歌词时会连同内置来源一起查询它。添加前会列出脚本声明要访问的主机和它要接收的曲目 ID，确认后才会添加。每个来源在独立的受限进程中运行，只能访问这些主机；在它的详情面板里可以输入歌名测试。脚本可以带设置项（比如自建服务器的地址和访问令牌），由你在来源的详情面板里填写；其中的凭据保存在钥匙串中，由 Lyrimuse 填入发往脚本所声明主机的请求，不交给脚本。脚本也可以请你选择一个文件夹，读取其中的 .lrc、.ttml、.txt 歌词文件。这些同样在添加前列出。除了歌词，脚本还可以提供歌曲页面的链接、封面和歌手名的常用写法，其中封面和歌手名在 Lyrimuse 没有从别处取得时使用。匹配算法选「顺序优先」时，已启用的来源可以排在顺序中的任意位置。歌词由它自己提供、并非转发其他歌词来源的来源，可以在详情面板打开「独立来源」（默认关闭），让它与其他歌词来源互相印证。从地址添加或脚本自带更新地址的来源，启用期间、以及被自动停用后，每天最多自动检查一次更新（可以关闭「自动检查更新」），也可以随时点击「检查更新」；发现新版本只作提示，是否更新由你决定，新版本申请更多权限时需要重新确认。带签名的脚本，Lyrimuse 会记下它的公钥，之后只接受同一密钥签名的更新。来源连续出错或内存占用过高时会自动停用，并在列表中写明原因；已取到的歌词保留，在「歌词 › 来源」里重新勾选即可恢复，断网和对方服务器故障时的出错不计入。对方服务器告知当日只剩 100 次以内时，余下的次数留给正在播放的歌曲和手动搜索，后台查找暂停到额度重置。添加数量不限，最多同时启用 10 个。仓库附带两个示例脚本：LRCLIB 和自建服务器模板，可以直接使用，也可以作为编写的起点，写法见[编写说明](docs/plugins/README.zh-CN.md)。其他脚本由你自行选择和添加，Lyrimuse 不对其进行审核；脚本本身的问题请联系其作者。此功能仍在实验阶段，脚本接口可能在后续版本中变更。

## 快速开始

Lyrimuse 的发布包用的是项目自己的签名证书，不是 Apple 开发者 ID，所以下面哪种装法都用不到 Apple 开发者账号。代价是第一次打开时，Gatekeeper 会提示「来自身份不明的开发者」。用 Homebrew 装（方案 A）会自动处理掉；用其它方式装的话，看到这个提示是正常的，不是 bug，方案 B 里写了怎么一次性解决。

### 方案 A：用 Homebrew 安装（推荐）

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

安装过程中会自动清掉这次的 Gatekeeper 隔离标记，不需要额外操作。`brew install` 跑完，直接从 `/Applications`（或者 Spotlight）打开 Lyrimuse 就行。以后有新版本，`brew upgrade --cask lyrimuse` 同样能自动处理。

### 方案 B：手动下载预编译版本

1. 去 [Releases 页面](https://github.com/Yudaotor/lyrimuse/releases) 下载。**先看清自己是哪种 Mac**（左上角  → 关于本机 →「芯片」：`Apple M…` 是 Apple Silicon，`Intel Core…` 是 Intel）：

   | 你的 Mac | 下这份 |
   | --- | --- |
   | Apple Silicon（M1 及以后） | `Lyrimuse-*-macos-apple-silicon.dmg` 或 `.zip` |
   | Intel | `Lyrimuse-*-macos-intel.dmg` 或 `.zip` |
   | 两种都有，想用同一份装 | `Lyrimuse-*-macos-universal.dmg` |

   dmg 双击挂载后把 `Lyrimuse.app` 拖到旁边的 `Applications` 上；zip 解压后把 `Lyrimuse.app` 拖进 `/Applications`。两种格式装出来完全是同一个 App，zip 还附带一份 `.sha256`，想核对下载完整性就在同一目录里跑 `shasum -c Lyrimuse-*.zip.sha256`。

   前两份各自只含对应芯片的代码，按自己的 Mac 选一份就行。`-universal` 两种都有，一般不需要，适合给多台不同芯片的 Mac 统一安装。它的体积大约是前两份的两倍，在 Apple Silicon 的 macOS 27 及以后还可能因为含 Intel 代码而提示「需要更新 App」（Apple 要在 macOS 28 移除 Rosetta；App 本身没问题）。

   **两种架构都有 App 内自动更新。** 更新源里为同一个版本登记了两条，各自对应一种架构：Apple Silicon 收到 `-apple-silicon` 那份，Intel 收到 `-intel` 那份，Sparkle 按机器自己挑，你不用管。装了 `-universal` 的，下次自动更新会换成这台 Mac 对应芯片的那份。（v1.4.0 及更早只服务 Apple Silicon，Intel 用户当时得回这个页面手动下。）

   **中国大陆下载：** GitHub 直连慢或超时的话，从[官网中文页](https://yudaotor.github.io/lyrimuse/zh/)下载，那里的 dmg 走我自己的镜像 `dl.yudaotor.me`，跟 GitHub 上的是同一份文件。也可以把下载地址里的 `https://github.com/Yudaotor/lyrimuse/releases/download/` 换成 `https://dl.yudaotor.me/lyrimuse/`，后面的版本号和 dmg 文件名不变；镜像上只有 dmg 和最近几个版本，zip 与 `.sha256` 仍在 GitHub。
2. 第一次打开时 macOS 会拒绝运行，提示"Lyrimuse 已损坏，无法打开"或"来自身份不明的开发者"。用下面任意一种方式解锁一次即可：

   - **终端命令（推荐，永远有效）：**
     ```bash
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
     ```
     然后正常打开即可，每份下载只需要做一次。
   - **系统设置 → 隐私与安全性：** 先试着打开一次（会被拦下），再打开**系统设置 → 隐私与安全性**，滚到最底部，点 Lyrimuse 警告旁边的"仍要打开"，弹窗里再确认一次。
   - **右键 → 打开（只适用于 macOS 14）：** 在 Finder 里右键 `Lyrimuse.app`，选择「打开」，弹窗里再确认一次。macOS 15 起苹果取消了这个办法。

   只对你真正信任的构建版本执行这几条命令，比如这个仓库自己 Releases 页面下的，或者你自己构建的那份。

### 不管选哪种方案

从 `/Applications` 打开 Lyrimuse，首次启动的引导向导会带你完成：选一个播放器（Apple Music、QQ 音乐、网易云音乐、酷狗音乐、酷我音乐、波点音乐、汽水音乐、KKBOX、街声、Amazon Music、Spotify、Kaset、Pear Desktop、Aeri、Spotube、Reamp、VOX、Pine Player、foobar2000、Cog、Swinsian、Plexamp、MyGo Music、Audirvana、Serato DJ、IINA、Any Listen、VLC、洛雪音乐、微信读书、Apple 播客，或者自动识别），选了 Apple Music、Spotify、Kaset、VOX、Swinsian、Audirvana 或 VLC 的话再授予对它的「自动化」权限（其它几个读取基本曲目信息不需要权限），以及启用它的歌词引擎（在后台常驻，这样就算把窗口关掉，歌词/封面也会持续解析）。走完引导歌词马上就会显示出来（更多构建选项见 [lyrimuse/README.md](lyrimuse/README.md)）。

看歌词只需要这些。上面那些附加功能，以后想用了再去设置里打开就行。

<details>
<summary><b>把安装丢给 AI</b></summary>

如果你的 Mac 上跑着能执行终端命令的 AI 助手（Claude Code、Codex CLI、Gemini CLI 等），把下面这段话**原样**贴给它，方案 A/B 的所有步骤它都会替你做完。这段话只允许它装这一个应用，全程不用 `sudo`，也不碰系统级安全设置：

```text
请在这台 Mac 上安装 Lyrimuse——一个开源的 macOS 菜单栏歌词应用
（https://github.com/Yudaotor/lyrimuse），严格按以下规则执行：

1. 首选路径（如果有 `brew`）：
     brew tap yudaotor/lyrimuse
     brew trust --cask yudaotor/lyrimuse/lyrimuse
     brew install --cask lyrimuse
   如果这台机器的 Homebrew 没有 trust 子命令，跳过那一行——旧版本不需要。
2. 没装 Homebrew 的话，不要替我安装 Homebrew。改走手动路径：先用 `uname -m`
   确认芯片架构，去 https://github.com/Yudaotor/lyrimuse/releases 下载最新版本
   对应的文件——arm64 下 `Lyrimuse-v<版本>-macos-apple-silicon.zip`，x86_64 下
   `Lyrimuse-v<版本>-macos-intel.zip`——用同处提供的 `.sha256` 文件校验
   （`shasum -c`），解压后把 `Lyrimuse.app` 移进 /Applications，然后只对这
   一个 app 清除 Gatekeeper 隔离标记：
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
3. 安全红线：全程不用 `sudo`（这里没有任何一步需要它）；绝不执行
   `spctl --master-disable` 或任何全局关闭 Gatekeeper 的操作；除
   /Applications/Lyrimuse.app 外不得对任何东西清除隔离标记。
4. 除非我明确要求，不要从源码构建。
5. 启动它（`open -a Lyrimuse`），并确认在运行（`pgrep -x lyrimuse` 能打出 PID）。
6. 首次启动会弹出引导向导——那部分由我自己点：告诉我它会让我选播放器、
   （选了 Apple Music、Spotify、Kaset、VOX、Swinsian、Audirvana 或 VLC 时）
   授权对它们的「自动化」访问、以及启用
   歌词引擎，然后把控制权交还给我。
最后用中文汇报你做了什么、有没有失败的步骤。
```

</details>

<details>
<summary><b>自己构建</b></summary>

**一次性前置依赖**（已经装过的可以跳过）：

```bash
xcode-select --install
brew install go
```

第一条装 Xcode 的 Command Line Tools，`swift --version` 能跑就说明已经装过。第二条装 Go，任意 ≥1.21 的版本都行，`build.sh` 会自动切到 1.27.4。

装好之后，`build.sh` 会一次性把 App 和它的歌词引擎都构建好：

```bash
git clone https://github.com/Yudaotor/lyrimuse.git
cd lyrimuse/lyrimuse
./build.sh
```

默认只编当前这台机器的架构，`./build.sh --universal` 编 arm64 + x86_64 两种都有的包。

`build.sh` 最后会把包里每个二进制的架构列出来，跟目标不符（缺一半、或多带了一份）都会报出来。发布资产不要手工打，用 `./package.sh`，它自己会把两种架构各构建一次、各出一套 zip + sha256 + dmg，再出一个两种都有的 dmg，架构不符直接拒绝打包。

除了 Apple Music、Audirvana 和 Serato DJ，其他播放源（包括自动识别）都额外需要 [ungive/media-control](https://github.com/ungive/media-control)。本机没装的话 `build.sh` 会自动用 Homebrew 装一次，这一步也不需要你自己动手。

</details>

## 常见问题

### Mac 上怎么让 Apple Music 的歌词悬浮在桌面、一直置顶？
在设置里打开桌面悬浮歌词就行。它浮在所有窗口上面，切换桌面也跟着。可以拖到任意位置，也可以固定在屏幕顶部居中，或者 Dock 上方居中。歌词带逐字时间轴的话，唱到哪个字就亮到哪个字。截屏、录屏和共享屏幕时可以让它只有你自己看得见，暂停时也能自动收起。其他播放器和网页播放器都一样，支持哪些见[下面这一问](#只支持-apple-music-吗spotifyqq-音乐网易云音乐能用吗)。

### Spotify 的歌词能显示在 Mac 菜单栏上吗？
能。打开菜单栏文字模式，当前这句歌词就显示在菜单栏上，Spotify 和其它支持的播放器都可以。句子太长会滚动，不会被截断；还能多加一行，显示下一句、译文或读音。不用登录 Spotify 账号。Lyrimuse 会请求一次控制 Spotify 的「自动化」权限，有了它进度才精确，播放按钮也才能用；不给的话歌词照样显示，只是进度改从 macOS 的 MediaRemote 读，可能差一秒左右。

### QQ 音乐、网易云、酷狗、汽水音乐能显示逐字歌词吗？
能，只要歌词本身带逐字时间轴。网易云、QQ 音乐、酷狗、汽水音乐、AMLL 和 Apple Music 的歌词大多有，这些会一个字一个字地亮；只有逐行时间的就整行亮。用哪个播放器听，也不影响去哪儿找歌词：在汽水音乐里放的歌，如果 QQ 音乐那份逐字歌词分最高，最后用的就是它。

### 装这个需要 Apple 开发者账号吗？
不需要。发布包用的是项目自己的签名证书，不是 Apple 开发者 ID，你不需要开发者账号，这个项目也没有。第一次打开要过一下 Gatekeeper 也是这个原因，见上面的「快速开始」。

### Mac App Store 上有吗？
没有。用 Homebrew 装（上面的方案 A），或者去 [Releases 页面](https://github.com/Yudaotor/lyrimuse/releases) 下载（方案 B）。不管哪种，之后的更新都在 App 里完成。

### Lyrimuse 免费吗？
免费。它是 GPL-3.0 开源的，没有付费版，没有内购，也不用注册账号。Last.fm 这些账号连不连都随你。如果它帮到了你、想支持一下，可以在 [GitHub Sponsors](https://github.com/sponsors/Yudaotor) 上赞助，或者用支付宝、微信[请作者喝杯咖啡](https://yudaotor.github.io/donate/)。

### QQ 音乐、网易云音乐、汽水音乐失去系统媒体焦点时还能控制吗？
能。浏览器里的视频这类 App 占着系统的「正在播放」时，系统的播放键会落到它身上；这时 Lyrimuse 改按 QQ 音乐、网易云音乐、酷我音乐、MyGo Music、Cog 自己菜单栏里，汽水音乐、波点音乐播放栏上，IINA 音乐模式窗口里，或 Any Listen 播放条上的播放 / 暂停、上一首、下一首，播放器留在后台。这要「辅助功能」权限（设置 → 播放器），没授权时按这几颗键会打开那一页；这时拖进度条跳转不了。macOS 27.3 起这项权限在 **系统设置 → 隐私与安全 → 系统与App保护覆盖**，可以放行全部 App，也可以只放行选中的播放器；27.0～27.2 那一页叫 **设备控制和数据访问**，更早的版本叫 **辅助功能**。VLC 则改发它自己的 AppleScript，要「自动化」权限。

### 只支持 Apple Music 吗，Spotify、QQ 音乐、网易云音乐能用吗？
都能用，另外还有酷狗音乐、酷我音乐、波点音乐、汽水音乐、KKBOX、街声、Amazon Music、YouTube Music 客户端 Kaset、开源的 YouTube Music 桌面客户端 Pear Desktop、用 Rust 写的原生 YouTube Music 客户端 Aeri（原名 ytm-rs）、曲库由插件提供的开源音乐客户端 Spotube、仿 Winamp 的 Reamp、主打无损和高解析音质的本地播放器 VOX、免费且格式支持很全的本地播放器 Pine Player、从 Windows 移植来的老牌本地播放器 foobar2000、连游戏音乐和 tracker 模块格式都能放的开源本地播放器 Cog、为大曲库设计的本地播放器 Swinsian、播放自建 Plex 服务器曲库的 Plexamp、放本地文件并靠插件接入其它音源的开源播放器 MyGo Music、面向发烧友的高解析音频播放器 Audirvana、专业 DJ 常用的打碟软件 Serato DJ、基于 mpv 的开源影音播放器 IINA、开源的洛雪音乐、开源的私人音乐播放器 Any Listen、VideoLAN 出品的开源全能播放器 VLC、听书用的微信读书和 macOS 自带的 Apple 播客（单集不当歌，但「播客」缓存了文字稿的单集会逐词显示文字稿，需要完全磁盘访问），一共三十一个播放器；也可以交给自动识别，macOS 显示哪个在「正在播放」就跟哪个。Spotify 的播客单集显示单集名、节目名和封面，Spotify 有同步文字稿的单集还会逐词显示文字稿。Apple Music、Spotify、Kaset、VOX、Swinsian、Audirvana 和 VLC 需要「自动化」权限（Spotify、Kaset、VOX 和 Swinsian 用它拿精确进度、控制播放；Audirvana 不往系统「正在播放」报，曲目、进度和播放控制全靠它；VLC 只用它调音量，以及在别的 App 占着「正在播放」时控制播放），其它二十四个通过 macOS 的 MediaRemote 读取基本曲目信息，不需要权限；QQ 音乐、网易云音乐、酷狗音乐、酷我音乐、波点音乐、汽水音乐和 Amazon Music 的随机、循环、喜欢这类按键，以及 Reamp、foobar2000 和 Cog 的随机、循环和音量，要「辅助功能」权限；Pine Player 报的进度只到整秒，Lyrimuse 用这项权限读它界面上的进度条校准。IINA 开播时报的进度会慢零点几秒，同样用这项权限读它窗口里的进度条校准。它的音乐模式窗口开着时，循环按钮和失去系统媒体焦点时的播放 / 暂停、上一首、下一首也靠这项权限按窗口里的键。Any Listen 的随机、循环、喜欢按钮和失去系统媒体焦点时的播放 / 暂停、上一首、下一首，同样靠这项权限按它播放条上的键。VLC 的随机、循环按钮，以及读它的播放列表提前查好接下来几首的歌词，也用这项权限，只在 Lyrimuse 已有这项权限时才启用，不会为 VLC 另外请求授权。用 KKBOX、街声、Amazon Music、洛雪音乐或 Any Listen 放歌时，它们自己存下的这首歌词也会拿来比较，Lyrimuse 不会向这几家发任何请求。

### KKBOX、Amazon Music 在 Mac 上能显示桌面歌词吗？
能。这两家都通过 macOS 的 MediaRemote 读取，不用给权限，歌词和其它播放器一样能显示在桌面悬浮窗、菜单栏、灵动岛胶囊和歌词窗口里。如果 KKBOX 或 Amazon Music 自己已经存了这首歌的歌词，也会拿来一起比较，并且额外加分。Lyrimuse 不登录这两家的账号，也不向它们发请求。其它歌词源照样会查，哪家的版本更好（比如带逐字时间轴），就用哪家的。


### 能配合洛雪音乐用吗？
能。洛雪音乐通过 macOS 的 MediaRemote 读取，不用给权限。用它放歌时，它自己存下的这首歌词（平台有逐字的就带逐字）也会拿来比较，并且额外加分；正在放的列表里接下来那几首会提前查好歌词。Lyrimuse 只读它存在你 Mac 上的数据，不向它发任何请求。

### 有能用的 YouTube Music 桌面客户端吗？
有：[Kaset](https://github.com/sozercan/kaset)，一个开源的 Mac 原生 YouTube Music 客户端。Kaset 通过「自动化」权限读取，进度精确，也能控制播放，YouTube Music 自己的歌词也会列入候选。开源的桌面客户端 [Pear Desktop](https://github.com/pear-devs/pear-desktop) 也可以，通过 macOS 的「正在播放」读取，不需要额外权限。用 Rust 写的原生客户端 [Aeri](https://github.com/grapedjuice/ytm-rs)（原名 ytm-rs）同样可以。在浏览器里听 YouTube Music 同样可以，见下文。

### Mac 桌面歌词是什么效果？
就像桌面上的卡拉 OK。当前这句浮在所有窗口上面，歌词带逐字时间轴的话，唱到哪个字就亮到哪个字，需要的话译文或读音跟在原文旁边。字体、字号、文字 / 背景 / 阴影颜色和宽度都能调，文字颜色还可以跟着专辑封面变。同样的歌词也能放进菜单栏、刘海下的灵动岛胶囊，或者一个仿 Apple Music 的完整歌词窗口，几种可以同时开。

### 没有刘海的 Mac 也能用灵动岛胶囊吗？
能。在没有刘海的屏幕上（比如老款 MacBook 或外接显示器），胶囊会贴在屏幕顶部居中，跟菜单栏一样高。放在哪块屏幕上，可以在设置里选。

### 没有网络能看歌词吗？
找过一次歌词的歌就能看，歌词已经缓存在你的 Mac 上了。第一次给一首歌找歌词，还有联网翻译，都需要网络。

### 我的数据会传到外面吗？
找歌词时，得把正在放的这首歌拿去问各个歌词源：网易云、QQ、酷狗、酷我、咪咕、LRCLIB、LyricFind、Deezer、AMLL、汽水音乐、VIBE、Genie、PetitLyrics、Zing MP3、Megalobiz、Better Lyrics、Unison，连了账号的话还有 Apple Music。添加并启用自定义歌词来源后，查找歌词时这首歌的信息也会交给你添加的脚本，脚本声明并经你确认后还包括播放器提供的曲目 ID 和其他歌词来源为这首歌找到的曲目 ID；脚本只能访问它声明的主机。你为脚本填写的设置项和所选文件夹中的歌词文件，也可能被它发送到这些主机。封面、Apple Music 链接和歌曲的署名从 iTunes Search 查，歌手的其他写法从 MusicBrainz 查。少数歌的歌名在各平台写法不同、别的办法都对不上时，会从已找到的歌词里取最多两句，作为搜索词发给网易云；在「歌词来源」里关掉网易云就不会发。机器翻译默认关；打开「无译文时自动翻译」后先在本机翻译，本机翻不了的句子才会发给联网翻译（默认先 Google 网页翻译，再 MyMemory）。Microsoft、DeepL、小牛翻译、用你自己 API Key 的 Google 和大模型，只有你在「翻译来源」里设置好才会收到歌词。你的听歌记录、缓存的歌词和设置都存在你 Mac 上的文件里，除非你自己连上 Last.fm、ListenBrainz 或那个可选的网页中继。匿名使用数据（版本、开了哪些功能、崩溃摘要，不含歌名和账号）默认每天发送一次，可以在 设置 › 关于 里关掉。完整清单见下面的「[许可与版权说明](#许可与版权说明)」。

### 能标日语/韩语读音，或者翻中文吗？
能。读音是一行一行判断的，几种语言混着唱的歌，只会在该标的行上标；日语可以标罗马音，也可以只给汉字标平假名。翻译优先用歌词源自带的社区翻译，没有就用本机或联网的机器翻译，可以翻成 20 种语言。

### 支持哪些 macOS 版本？
macOS 14 Sonoma 及以上（Sequoia、Tahoe 以及更新的版本都行），Apple Silicon 和 Intel 都支持。Apple 系统翻译需要 macOS 15 Sequoia 及以上；macOS 14 要在本机翻译，在「翻译来源」里打开 Bergamot。

### 支持 Intel Mac 吗？
支持，有单独的安装包（见上面方案 B）。从 v1.5.0 起，Intel 版也能在 App 里自动更新，有新版本时跟 Apple Silicon 一样会提示你。

### 浏览器里放的 YouTube Music / Spotify 网页版能出歌词吗？
能。在设置里把常用的浏览器配对一次，YouTube Music 或 Spotify 网页版就能像别的播放器一样用。歌词跟着网页自己的进度条走，不是估出来的；配对之前还能一键自检，先看看这个浏览器能不能被控制。Firefox、Zen 等 Firefox 内核的浏览器要先装 [Lyrimuse 扩展](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/)。

### Mac 上能把 Apple Music 的听歌记录同步到 Last.fm 吗？
能，这是它除了歌词之外的另一半。在设置里一键连上 Last.fm，Apple Music（以及其它支持的播放器）的每次播放都会打卡，还会实时显示「正在播放」。每次播放都先记在本地，所以连上之前听的歌也不会丢，连上以后点「补交」就能把大约两周内的传上去。听到多少算一次可以选 50%、75%、90% 或者整首放完，某些播放器可以排除在外，也可以同时提交到 ListenBrainz。

### 怎么保证匹配到的歌词是对的？
它不会哪个源先返回就用哪个。所有源返回的结果放在一起，按同一套标准打分：歌名、歌手、专辑、时长对不对得上，再加上有没有逐字时间轴这类质量因素，分最高的胜出。每首歌都能看到这个过程：有个面板列出每份候选的得分，以及最后那份为什么胜出。之后要是某个源出了更干净、更完整的版本，Lyrimuse 可以自动换过去；你亲手选的歌词会被锁定，不会被自动替换。手动搜索里也显示同样的分数和标注，选错版本一眼就能看出来。

### 歌词不同步或者找错了怎么办？
时间对不上，就给这首歌调个偏移，以后再放这首都会记住。歌词不对或者版本不对，就打开手动搜索，所有歌词源的结果连同分数都列在那儿；你选中的那份会被锁定，自动匹配不会再换掉它。任何一首歌的歌词也都能在「歌词管理」里自己改。

### 能把歌词存成 .lrc 文件吗？
本来就存着。每首找到歌词的歌都有一份逐行时间的 `.lrc`；有译文、读音的，另外还有 `.tr.lrc` 和 `.roma.lrc`。逐字时间轴单独存一份，默认是 TTML；可以在设置里改成 `.yrc`（网易云的 YRC 格式）、增强 LRC、QRC 或 KRC，方便别的播放器读，也可以几种同时存。文件放在 `~/Library/Application Support/me.yudaotor.lyrimuse/lyrics/`，位置可以在设置里改。

### LyricsX 还在维护吗？Lyrimuse 和 LyricsX、Lyric Fever 有什么区别？
LyricsX 最后一个版本是 2022 年 4 月的 v1.6.3，支持 macOS 10.11 及以上，能配合 Apple Music、Spotify 和几个老牌播放器用。Lyric Fever 主要做 Spotify 和 Apple Music，需要 macOS 15 及以上。Lyrimuse 需要 macOS 14 及以上，另外支持 QQ 音乐、网易云音乐、酷狗、酷我、波点音乐、汽水音乐、KKBOX、街声、Amazon Music、Kaset、Pear Desktop、Aeri、Spotube、Reamp、Pine Player、foobar2000、Cog、Plexamp、MyGo Music、Serato DJ、IINA、Any Listen、VLC、微信读书、洛雪音乐和浏览器里的播放器，能逐行标拼音、粤拼、台罗、日文和韩文的罗马音，以及俄语、泰语等另外十八种语言的读音，还能打卡到 Last.fm / ListenBrainz，并在本地统计你的听歌数据。逐项核实过的对照表见[对比页](docs/lyrics-apps-comparison.zh-CN.md)。

## 排查

歌词不出来时，先在设置的「歌词来源」里点「测试」，看看是哪个源连不上。还解决不了的话，用「导出诊断」导出一份诊断信息，附在 [issue](https://github.com/Yudaotor/lyrimuse/issues) 里。诊断里已经带上了后台服务的完整自检结果。

<details>
<summary>命令行自检</summary>

同样的自检，也可以在终端里跑：

```sh
/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine healthcheck
```

加 `-local-only` 不联网，加 `-json` 输出 JSON。

</details>

## 反馈

- **问题和建议**：在 App 里打开设置 › 关于 › 反馈问题，或者右键点按菜单栏图标，选择「帮助」›「反馈问题…」。会打开 GitHub 的新建 issue 页面，版本、系统和正在用的播放器已经填好，选一类填写就行：问题反馈、歌词搜不到或不对、想支持一个播放器、功能建议。
- **某首歌的歌词不对**：在歌词管理里打开这首歌的「搜索候选歌词」，点左下角的「找不到对的歌词？在 GitHub 反馈」，歌名、歌手、专辑、现在用的歌词来源和有结果的来源会一起带上。
- **使用上的疑问**：到讨论区的[问答分类](https://github.com/Yudaotor/lyrimuse/discussions/categories/q-a)提问。
- **和其他用户交流**：加入 [Discord 服务器](https://discord.gg/N7gVy66Gp3)、[Telegram 群组](https://t.me/lyrimuse) 或 [QQ 群](https://qm.qq.com/q/Nb4TlwfnQy)（群号 791558369），也可以在里面提问、反馈问题和提建议。中文用户在 Discord 有单独的「中文交流」频道和「反馈」论坛。
- **没有 GitHub 账号**：发邮件到 yudaotor@qq.com。设置 › 关于 里「反馈问题」那一行的邮件图标会自动附上版本和系统信息，右键点按可拷贝地址。
- **安全问题**：按 [SECURITY.md](SECURITY.md) 里的方式私下报告，不要公开提 issue。

## 卸载

用 Homebrew 装的，一条命令就够，后台的歌词引擎会一起停掉：

```bash
brew uninstall --cask lyrimuse
```

设置、歌词缓存、日志和钥匙串里的凭据也想删掉，就用 `brew uninstall --zap --cask lyrimuse`。

手动装的，**光把 `Lyrimuse.app` 拖进废纸篓不算卸载干净**，后台的歌词引擎还注册在系统里。先下载卸载脚本看一眼装了什么：

```bash
curl -fsSLO https://raw.githubusercontent.com/Yudaotor/lyrimuse/main/lyrimuse/scripts/uninstall.sh
zsh uninstall.sh
```

- `zsh uninstall.sh --services`：停掉后台服务，数据留着
- `zsh uninstall.sh --purge`：连设置、缓存、日志一起删，删之前会列清单并要求输入 `yes`

最后把 `Lyrimuse.app` 拖进废纸篓。

## 许可与版权说明

- **Lyrimuse 本身以 [GPL-3.0](LICENSE) 授权。** 随 App 一起分发的开源组件与词典数据（media-control、Sparkle、KeyboardShortcuts、OpenCC、rime-cantonese 与 taibun 词典）各自保留原许可证，全文见 [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES)；这个文件也打进了 App 包里，**设置 → 关于 → 第三方许可**能直接打开。
- **歌词、封面与曲目信息的版权归各自的权利人所有。** Lyrimuse 只做检索、缓存与展示：公开歌词接口返回什么，就存在你自己 Mac 上的 `~/Library/Application Support/me.yudaotor.lyrimuse/` 里给你自己看，缓存随时可以在「歌词管理」里删，或者直接删掉那个文件夹。歌词只经你自己打开的功能离开这台 Mac：发往 ListenBrainz 的收听记录带着这首的歌词，网页中继把当前歌词推到你自己的正在播放页，Discord 状态可以显示正在唱的那句，在线兜底翻译把要翻的句子发给翻译服务。只有一种情况例外，它属于找歌词本身：网易云歌词来源开着、别的办法都对不上这首歌的歌名时，会从已找到的歌词里取最多两句，作为搜索词发给网易云。Megalobiz 的歌词经它的公开接口获取，接口只限个人、非商业使用：Lyrimuse 只查你在听或自己搜的歌，从不批量下载它的曲库；歌词窗口的歌曲信息、网页歌词、「歌词管理」和搜索歌词里，来源 Megalobiz 都链到这首歌在 megalobiz.com 上的歌词页。Better Lyrics 的歌词读自这款开源浏览器扩展的公开缓存，不带 API 密钥；它缓存的歌词大多原本来自 Apple Music。[Unison](https://unison.betterlyrics.org/) 的歌词来自它的公开接口，不带 API 密钥；显示它的歌词时都会注明「Lyrics from Unison」和提交者，它撤下某份歌词后，本机存的那份也会删掉。这些歌词不发往 ListenBrainz、网页中继和 Discord。
- **Lyrimuse 是独立的开源项目**，与 Apple、腾讯（QQ 音乐）、网易（网易云音乐）、酷狗、酷我、抖音（汽水音乐）、KKBOX、Amazon（Amazon Music）、中国移动（咪咕音乐）、Spotify、Kaset、洛雪音乐、Google（YouTube Music、Google 翻译）、Microsoft、DeepL、小牛翻译、Last.fm、ListenBrainz、MusicBrainz、LRCLIB、LyricFind、Deezer、Naver（VIBE）、KT（Genie）、SyncPower（PetitLyrics）、VNG（Zing MP3）、Megalobiz、Better Lyrics、Unison、AMLL、SponsorBlock 均无隶属、合作或背书关系。这些名称和商标归各自所有者，这里提到它们只是为了说明支持哪些播放器、歌词来源和用到的服务。
- **会离开你 Mac 的只有这些。** 每一条对外请求都记进本地审计日志（只记域名和操作名，不记参数和凭据），「导出诊断」里能看到。点开看每一类：

<details>
<summary>查歌词</summary>

解析歌词时把歌手、歌名、专辑（部分源还带时长）发给上面十八个歌词源；在「歌词来源」里关掉的来源不再用来找歌词，已经缓存的歌词照常使用。其中三家在开着时还有别的用途，关掉后同样不再发。网易云用来查这首歌所在专辑的曲目表；找到歌词的来源太少时，还会按歌手、专辑和歌名查这首歌在网易云登记的歌名，这样仍没查到、手上又已有歌词文本时，取其中最多两句作为搜索词发给网易云。QQ 音乐用来查歌手的常用写法（只发歌手名）、这首歌的 QQ 音乐页面链接和备用封面（发歌手和歌名，找到后按 QQ 音乐的歌曲 ID 取详情）；播放器没报歌手时只发歌名。Apple Music 的曲库用来查这首歌的原文歌名、署名和演唱语言，发的是歌曲的 ISRC 或 Apple Music 曲目 ID，用匿名身份，不需要连接账号。MusicBrainz 和 iTunes Search 不是歌词来源，没有开关。MusicBrainz 按歌手名查：每遇到一位名字里没有汉字的新歌手查一次中文名，歌词没找全时再查这位歌手登记的其他写法（Last.fm 智能匹配在 Last.fm 曲库里找不到这首歌的正式条目时也会这样查，同时把歌手和歌名发给 iTunes Search；歌手名是中文、日文或韩文时，还会发给 YouTube Music 搜索，找这位歌手的英文署名）；连上 Last.fm 后，榜单里的歌手还会按 MusicBrainz ID 查国家/地区和相关链接，榜单里的专辑按歌手的 MusicBrainz ID 加专辑名查这张专辑的 Spotify 链接。查到这张专辑后，为了给榜单里的歌曲配 Spotify 链接，还会按这个 Spotify 专辑 ID 请求 Spotify 公开的专辑嵌入页（open.spotify.com），不需要登录；这一项同样只在连上 Last.fm 后才有。

</details>

<details>
<summary>封面、歌手简介和曲目资料</summary>

Lyrimuse 还会在后台核对缓存里的歌，用来认出同一首歌的不同版本和写法：按 ISRC 问 MusicBrainz，按 Apple Music 曲目 ID 问 Apple Music 曲库，按网易云歌曲 ID 问网易云，发出去的只有这些编号，歌词来源关着时也照常进行。iTunes Search 收到的是歌手、歌名和专辑（已知 Apple Music 曲目或专辑 ID 时按 ID 查）：每首新歌查一次封面和 Apple Music 链接，播放器没报专辑时补专辑名，歌词没找全时再到几个地区的商店核对这首歌的署名和原文歌名；App 的封面与空闲页也把歌手加歌名发给它。用 Kaset 或 Pear Desktop 放歌时,它们报的封面从 YouTube Music 的图床(googleusercontent.com)下载,每条新的视频 ID 还会发给 YouTube Music 问一次是不是播客单集(播客不当成歌)。用 Aeri 放歌时，认得出的视频 ID 同样问一次；打开了它的 Stream Deck 连接时，Lyrimuse 只连这台 Mac 上 Aeri 自己的端口。打开了洛雪音乐的开放 API 时，Lyrimuse 只连这台 Mac 上洛雪自己的端口；系统那边没有这首的封面时，按洛雪给的地址下载一次。专辑介绍和歌手简介按 Apple Music 的专辑 ID、歌手 ID 请求它们的公开页面，不需要登录 Apple 账号；界面是中文、Apple Music 又没有歌手简介或专辑介绍时，还会按这首歌在网易云音乐的歌曲 ID 查它的署名和所在专辑，再按歌手 ID、专辑 ID 取网易云的歌手介绍、专辑介绍，同样不需要登录；界面是中文时，歌曲简介还会按这首歌在 QQ 音乐的歌曲 ID 请求它的歌曲详情，也不需要登录；用 QQ 音乐放歌时，不论界面语言，每首都会按同一个 ID 问一次歌曲详情，用来认出有声书、有声节目（它们照常显示字幕，但不记收听、不当成歌）。歌手的出生日期或成立时间、音乐类型按歌手 ID 向 Apple Music 的曲库查，用匿名身份。网易云的歌手介绍和专辑介绍、QQ 音乐的歌曲简介，还有 Apple Music 曲库的这一项，在对应的歌词来源关着时不再请求，已经取到的照常显示。Apple Music 没有这张专辑的动态封面时，会按这张专辑在 QQ 音乐的专辑 ID 问它有没有动态封面；有的话，歌词窗口开着时按视频 ID 请求视频地址，从 QQ 音乐的视频服务器（tencentmusic.com）下载这段视频，同样不需要登录。QQ 音乐也没有时，会按这首在网易云的歌曲 ID 问网易云，用的是网易云发给未登录访客的游客身份，不需要你的账号；视频从网易云的视频服务器（126.net）下载。用酷狗放歌时，还会把歌手和歌名发给酷狗网页版的搜索，找出这首的网页歌曲页，不需要登录。用酷我音乐放歌、它没报这首的专辑时，会把歌手和歌名发给酷我的搜索，再按搜到的专辑 ID 问一次这张专辑的信息，用来认出故事、有声书这类说话内容（它们不记收听、不当成歌），不需要登录。用波点音乐放歌时，出于同样的目的，会按这首歌所在专辑的酷我 ID 问一次，每张专辑只问一次，同样不需要登录。歌词窗口的 Spotify Canvas 背景只读 Spotify 存在你 Mac 上的缓存，不向 Spotify 要；找到的短片从 Spotify 的图床（canvaz.scdn.co）下载一次，发出去的只有短片地址。专辑介绍、歌手简介还会按歌手名加专辑名在 YouTube Music 搜这张专辑（用 Kaset 或 YouTube Music 网页版放的歌直接用播放器给的专辑、歌手 ID），再取它专辑页、歌手页上的维基百科介绍；用汽水音乐放的歌，按汽水给的专辑、歌手 ID 请求它们的公开分享页。这两处都不需要账号。界面是中文时，用波点音乐放的歌、洛雪音乐放的来自酷我的歌，会按这首歌在酷我的 ID 查出它的专辑、歌手 ID，再按这两个 ID 请求酷我的专辑介绍、歌手介绍，同样不需要登录。用酷狗音乐放的歌，引擎会按正在放的文件向酷狗问一次它属于哪张专辑；界面是中文时，再按这张专辑的 ID 请求酷狗的专辑介绍、按专辑歌手的 ID 请求歌手介绍，同样不需要登录。

</details>

<details>
<summary>翻译</summary>

机翻兜底（默认关，且只在端上 Apple 翻译不可用时）会把**歌词正文**分块先发给 Google 网页翻译，还没翻出来的再发给 MyMemory；发给 MyMemory 的请求附一个随机生成的邮箱参数，不是你的。下载 Bergamot 翻译模型（功能默认关）时从 Mozilla 的服务器取文件，对方看得到你的 IP 和选了哪种语言。以上是默认顺序：在「翻译来源」里可以调整顺序、逐个开关，联网的来源全部关掉后，歌词不会为翻译发出去。Microsoft Translator、DeepL 和小牛翻译也在这张列表里，默认关；打开后轮到它时，歌词正文也会发给它，同时带上你填的 API Key；Key 存在 macOS 钥匙串里。列表里的 Google 翻译也可以填你自己的 Google Cloud Translation API Key：填了以后轮到 Google 时，歌词正文和这把 Key 先发给 Cloud Translation API（translation.googleapis.com），Key 被拒或连不上时才改发 Google 网页翻译；这把 Key 同样存在钥匙串里。「大模型」那一行同样默认关：歌词正文（填了 API Key 时连同 Key）发给你填的 OpenAI 兼容地址，比如 OpenAI、Gemini、Claude、DeepSeek、OpenRouter、Groq；填的是这台 Mac 上跑的模型（Ollama、LM Studio）时，歌词不出你的 Mac。这把 Key 也存在钥匙串里。

</details>

<details>
<summary>MV 片段、域名解析和检查更新</summary>

YouTube Music 播 MV 时，会把视频 ID 的 SHA-256 哈希前 4 位发给 SponsorBlock，查出 MV 里不是音乐的片段、让歌词对上画面——SponsorBlock 凭这几位分辨不出是哪支视频。系统 DNS 解析不了歌词源的域名时改走 DNS over HTTPS，解析请求发给 Cloudflare（1.1.1.1）和 Google（8.8.8.8）。「关于」页最多每 6 小时向 GitHub API 查一次 Star 数，打开「测试版更新」后最多每小时查一次 Release 列表；检查更新只从 GitHub Releases 或作者的镜像 dl.yudaotor.me 拉 appcast 和更新包（软件更新 › 更新源；自动档在中国大陆先试镜像），不上报系统信息。用内置 API Key 连着 Last.fm、这把 key 开通了 Pro 时，Last.fm 页最多每 6 小时从同一个镜像读一个小文件来显示 Pro 到期日，请求里不带任何你的信息。

</details>

<details>
<summary>匿名使用数据</summary>

「发送匿名使用数据」默认开着（设置 › 关于 › 诊断与数据，首次启动的欢迎页上也能关）：每天最多一次，发给作者自己的服务器（telemetry.yudaotor.me，跑在 Cloudflare Worker 上），内容是本机随机生成的安装 ID、这台是新装的还是从旧版本升级上来的、Lyrimuse 和 macOS 的版本、芯片、Mac 机型标识（如 `Mac17,3`）、内建屏有刘海时刘海的尺寸、屏幕是否支持触控、刘海附近高于普通窗口的系统窗口的层级、位置和尺寸（只报苹果自带进程的名字）、界面语言和系统语言、系统设置里的地区、开着哪些功能（展示面、勾选的播放器、关掉了哪几个内置歌词源、匹配算法选的哪一种、译文和读音开关、「在 Dock 中显示」「开机启动」「测试版更新」开没开、连没连 Last.fm 这类账号、信任了哪些第三方播放器和浏览器（只发 bundle id）、网页版配了哪些平台、是用 Homebrew 装的还是直接下载的、逐字时间轴存成哪几种格式（TTML、YRC 这类）、改过默认值的设置项名字（不含改成了什么）、多选一的设置（如菜单栏图标样式）选的是哪一项、灵动岛的宽度、展开宽度和字号各落在哪一档、勾选的播放器缺哪些权限），软件更新的状态（自动检查和自动下载并安装开没开、已下好的更新等了多久、上次检查更新的结果、上次检查和上次下载各用了哪个更新源、更新源设的哪一档、Lyrimuse 是从「应用程序」文件夹、磁盘映像、被系统临时挪到别处的副本还是别的位置运行的（不含路径）、这次运行了多久），以及前几天在哪些播放器里放过歌、卡顿次数（每天前几次另带概况：卡了多久、启动或唤醒后多久、最近用的播放器、开着哪些 Lyrimuse 窗口、设置窗口开着时停在哪一页、卡住期间这页排了几次版、系统温度状态和内存压力、这期间 Lyrimuse 从磁盘读回内存页的次数、当时 Lyrimuse 占用内存的档位、主线程在卡顿期间用掉的 CPU 时间、当时在等什么还是排着队等处理器以及优先级是多少、Lyrimuse 自己的卡顿检查晚了多久、是不是用调试链接故意造的测试卡顿、当时是否锁屏、熄屏或被系统调低了优先级、离上次解锁多久，以及主线程调用栈：系统函数名和 Lyrimuse 内的代码偏移，还有正在运行的程序的构建 ID；没恢复的卡顿另带最多四条其他线程的调用栈，形式相同，附线程或队列名）及其中锁屏或被调低优先级时的次数，Lyrimuse 窗口布局反复重算被系统打断的次数（哪个窗口、窗口类名、布局阶段），打开歌词窗口、手动选用歌词、调时间偏移、分享歌词卡、写入歌曲文件、展开灵动岛各几次（展开灵动岛另发其中几次是手指点开的），放过的歌里拿到逐字、逐行、纯文本歌词，纯音乐和没找到歌词的各几首，没找到的里没有歌词源应答、有源收录但没有歌词、哪个源都没有这首的各几首，逐字、逐行、纯文本那几首各来自哪个歌词源，逐字和逐行的是读自本机还是联网取的，有歌词的按歌词判出的语言各几首；Lyrimuse 或歌词引擎崩溃时，还会发一份崩溃摘要（异常类型和信号、系统给出的终止原因（路径已去掉，里面可能有窗口的位置和尺寸）、崩溃发生在哪一天、调用栈上的函数名（路径已去掉）、崩溃程序的构建 ID、当时开着哪几种 Lyrimuse 窗口、设置窗口开着时停在哪一页，以及是不是用调试链接故意造的测试崩溃）。随前几天的活动一起，还会发 Lyrimuse 和歌词引擎每天用到的最高内存、平时常驻的内存、每运行一小时用掉的 CPU 时间，以及歌词窗口和设置窗口每天在屏幕上看得见多久，都只发档位（比如 200–400 MB），不发确切数字。还会按播放器发歌词时间偏移的档位：这个播放器上显示过带时间轴歌词的有几首，每首歌最后的偏移是当天手调的、沿用之前校准的还是电台那一档，往提前还是延后、落在哪一档（不到 0.3 秒、0.3–1 秒、1–3 秒、3 秒以上），以及设置里这个播放器用的时间轴偏移落在哪一档，同样不发确切数字。还会按天数写入歌曲文件的结果，「自动写入歌曲文件」和「写入歌曲文件…」分开数：写成了几次、几次换掉了别的软件写的歌词、几次跳过或没写成，原因只发类别（比如文件在云盘里、格式不支持），格式或标签写不了时另发文件后缀（比如 M4P），不发文件名和路径。新装的那天（升级上来的不算），另发一次当天的小结：引导走到了哪一步、有没有走完，有没有检测到播放器、放过歌、显示过歌词、打开过歌词窗口，放了几首歌、其中几首没找到歌词（只发档位），引导里要的每项权限是给了、拒了、问过还没结论，还是跳过了。不发歌名、歌手、专辑、本机路径、账号名和凭据；服务器不存 IP，只记 Cloudflare 按 IP 判断的国家或地区。关掉后什么都不发。

</details>

<details>
<summary>你连接的账号：Last.fm、ListenBrainz、Discord</summary>

除此之外只有你主动连接的 Last.fm、ListenBrainz、推送平台和网页中继（中继的 Top10 歌手页会向 Deezer 查歌手头像）。连上 ListenBrainz 后，Lyrimuse 按用户名从 ListenBrainz 读你公开的收听数、最近收听、它算好的榜单和歌手地区统计，以及「那年今日」和热力图上点开那几天的收听（都不带 Token），这些收听和榜单的封面来自 Cover Art Archive（coverartarchive.org），它只收到那张专辑在 MusicBrainz 上的 ID。为了数出每首歌听过几次、画出收听热力图，Lyrimuse 会请 ListenBrainz 导出一次你的收听历史（带 Token；导出完成时 ListenBrainz 会发邮件通知你，Lyrimuse 下载后删掉这份导出），导出不成时改为逐页读取你公开的收听；之后只读新增的收听。补交本机记下的播放时，Lyrimuse 先读你同一段时间在 ListenBrainz 上公开的收听（跳过已经有的），再带 Token 交其余的。从文件导入 Last.fm 历史时，选的文件（lastfm.ghan.nl 或 lastfmstats.com 导出的）只在本机读取、不上传：Lyrimuse 读你同一段时间在 ListenBrainz 上公开的收听，只把 ListenBrainz 上没有的那些带 Token 交过去。为了提醒重复记录，Lyrimuse 会带 Token 问 ListenBrainz 你的账号连了哪些音乐服务。网站在从 Last.fm 导入、或你在按步骤用网站导入时，还会不带 Token 问 ListenBrainz 这次导入到了哪里。匹配模式选「智能」或「自定义」时，每条收听发出去之前，会带 Token 拿歌手、歌名和专辑去 ListenBrainz 查它的 MusicBrainz ID；歌名或歌手设为按条目匹配时（「智能」即如此），还会像上面 Last.fm 智能匹配那样把歌手和歌名拿到 Last.fm 查它收录的写法，没连 Last.fm 也会查。删除一条收听时，带 Token 发送这条的时刻和 ListenBrainz 给它的 ID。在 ListenBrainz 上喜欢一首歌时，带 Token 发送这首歌的 MusicBrainz 录音 ID 或 ListenBrainz 为这组标签分配的 ID；两者都还没有时，先发一条带歌手、歌名和专辑的「正在播放」来取得。打开 Discord 设置里的「在 Discord 上显示」后，歌名、歌手、专辑、播放器名、播放进度、封面地址和这首歌、这位歌手的页面链接（开了的话，还有正在唱的这句歌词和你那几个按钮的链接）会交给你 Mac 上的 Discord，由它显示在你的个人资料上；封面优先用播放器自己给的地址、你自己网页中继上已有的那张，或网易云 / QQ 音乐 / Apple Music 上跟本机封面是同一张图的地址（引擎换上本机封面时下载一次那边的缩图来核对）；都没有时按 Apple Music 曲目或专辑 ID（没有就按歌手加歌名）向 iTunes 查一张；放的是视频、仍然没有时用这支视频在 YouTube 上的截图地址；用 Apple Music 放时，中继上已有封面也照样按曲目 ID 问一次，要的是歌手页；连上之后，设置里显示的 Discord 头像（戴着头像框时连同头像框，画在预览里）从 Discord 的图片服务器（cdn.discordapp.com）下载；打开设置里的 Discord 页时，预览按状态里那张封面的地址下载这张图来画。

</details>

<details>
<summary>封面太小时换清晰的</summary>

本机封面太小时，引擎会下载网易云 / QQ 音乐 / Apple Music 上的那张、播放器自己记着的那张（含 KKBOX、Amazon Music 的图床，以及洛雪音乐、波点音乐的封面所在的酷我、咪咕图床）、以及各歌词源结果里带的封面（如酷狗、汽水音乐、Deezer 的图床）的缩图，比对是不是同一张图；地址里没写尺寸的，还会取图片开头量一下尺寸——发出去的只有这张图的地址。

</details>

<details>
<summary>网页歌词和 OBS 输出</summary>

打开「网页歌词」或「OBS 输出」（都默认关）后，这台 Mac 上会提供一个网页（端口默认是 3939 和 3940）；不开「允许局域网访问」时只有这台 Mac 能打开，开了之后同一网络里拿到链接（带随机密钥）的设备能看到当前的歌词、封面和进度，开了「允许远程控制」还能控制播放。它不主动往外发任何东西。

</details>

<details>
<summary>自定义歌词来源</summary>

添加并启用自定义歌词来源（在实验室里，默认没有任何来源）后，查找歌词时会把这首歌的歌名、歌手、专辑、时长和已知的 ISRC，连同界面语言、你选的译文语言和已知的歌曲语言，交给你添加的每个脚本；脚本只能向它声明的主机发请求，发送哪些内容由脚本决定。脚本还可以声明要接收曲目 ID：添加前显示的「曲目 ID」一行会列出它要的种类，你确认后，Lyrimuse 查找正在播放的歌曲和排在它后面的歌曲的歌词时，会把播放器提供的对应 ID 一并交给这个脚本。共十种：Apple Music 曲库里的曲目 ID、Spotify 曲目 ID、YouTube 视频 ID、Amazon Music 的 ASIN，以及网易云音乐、QQ 音乐、汽水音乐、酷狗、酷我和 KKBOX 的歌曲 ID，只给脚本声明过、Lyrimuse 当时已知的那几种；它们来自播放器和它保存在本机的数据，Lyrimuse 不会为此联网查询。脚本收到哪一种 ID，也就知道这首歌是用哪个服务播放的。ISRC 也可能透露这一点：播放器这边只有 Spotify 和 Amazon Music 会提供它。脚本还可以声明要接收其他歌词来源找到的 ID，显示在「其他来源的 ID」一行：你确认后，在同样这些查找里，它还会收到内置的网易云、QQ 音乐来源这一次为这首歌找到的歌曲 ID。对应的来源关着或没找到这首歌时没有，Lyrimuse 也不会为此多发请求。其他查找（换用歌手名或歌名的其他写法重查、后台查找、手动搜索和「测试」按钮）仍只发上面那些歌曲信息；不想提供曲目 ID，可以不添加声明了它的脚本，或者关闭、删除这个来源。脚本可以要求为已经采用它歌词的歌曲重新取一次歌词（比如它开始提供更多内容时）：这样的歌曲再次播放时，Lyrimuse 会向它再取一次，发送上面那些歌曲信息和它当初为这首歌返回的搜索结果。脚本返回的歌词可以附带封面地址，地址须在它声明的主机上。Lyrimuse 会从这个地址下载图片：没有从别处找到封面、用它作封面时；本机封面太小时，下载它来比对是不是同一张图的更清晰版本，是的话改用它。歌词管理在脚本的结果旁显示封面时（比如搜索歌词）也会下载它。这些下载都只连它声明的主机，来源关着时不下载。这个地址本身不会发给 ListenBrainz 和 Discord，网页中继显示的是引擎下载后传到你的中继上的那一份。脚本可以声明设置项，由你在来源的详情面板里填写：文本类的值以明文保存在这台 Mac 上，脚本可以读取；凭据保存在登录钥匙串中，每个来源一个条目，移除来源时一并删除，Lyrimuse 不把它的值交给脚本，只按脚本的要求填入发往它所声明主机的请求头。脚本还可以声明要读取一个文件夹：你选定后，脚本可以读取这个文件夹及其两层以内子文件夹中 .lrc、.ttml、.txt 文件的名称（含子文件夹名）、大小、修改时间和内容，并可能把它们发送到它声明的主机；文件夹的位置和其中的其他文件不会交给它。用「粘贴地址…」添加来源时，Lyrimuse 按你填写的 https 地址下载脚本；检查更新时，向脚本指定的更新地址（未指定时为添加时的地址）再下载一次：在你点击「检查更新」或「更新…」时，以及「自动检查更新」开着（默认开启）时对每个已启用或被自动停用的来源每天最多一次。这几种请求只带 Lyrimuse 的版本号，不含 Cookie、账号、歌曲和设备信息，也不含已安装脚本的版本。匿名使用数据不含这些脚本的名称、地址和主机，它们取到的歌词只合并记为一类。

</details>

## 项目结构

本仓库就是 App 本身：

- [`lyrimuse/`](lyrimuse) —— App 本体（Swift，SwiftUI + AppKit）
- [`lyrimuse-engine/`](lyrimuse-engine) —— 后台引擎，负责解析歌词/封面并喂给 App（Go）；构建时自动打包进 App

<details>
<summary>可选的网页体验：两个兄弟仓库</summary>

可选的网页体验拆在两个独立的兄弟仓库里，想 fork 哪个都不用碰 App：

| 仓库 | 角色 |
|---|---|
| [`Yudaotor/nowplaying`](https://github.com/Yudaotor/nowplaying) | 可分享的"正在听什么"网页本体，外带一份可直接 fork 的模板 |
| [`Yudaotor/nowplaying-workers`](https://github.com/Yudaotor/nowplaying-workers) | 网页背后的 Cloudflare Worker 中继 + 实时 README 徽章，配完整的从零搭建教程 |

```
本仓库 (App + 歌词引擎)  ──推送──▶  nowplaying-workers (中继)  ◀──读取──  nowplaying (网页)
```

</details>

## 致谢

感谢 [LyricsX](https://github.com/ddddxxx/LyricsX)，它让人看到了 Mac 上的桌面歌词可以做成什么样。

<details>
<summary>Lyrimuse 用到的开源项目和社区数据</summary>

- [media-control](https://github.com/ungive/media-control) 与 [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter)：读取 macOS 的「正在播放」
- [Sparkle](https://github.com/sparkle-project/Sparkle)：App 内更新
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts)：全局快捷键
- [OpenCC](https://github.com/BYVoid/OpenCC)：简繁转换
- [rime-cantonese](https://github.com/rime/rime-cantonese)：粤拼
- [taibun](https://github.com/andreihar/taibun) 与 [ChhoeTaigi](https://github.com/ChhoeTaigi/ChhoeTaigiDatabase)：闽南语台罗
- [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db)：社区校对的逐字歌词
- [LRCLIB](https://lrclib.net)：开放的同步歌词库
- [Better Lyrics](https://better-lyrics.boidu.dev/)：开源浏览器扩展的公开歌词缓存
- [Unison](https://unison.betterlyrics.org/)：Better Lyrics 运营的开放社区歌词库，数据按 Unison Community License 1.0 使用
- [SponsorBlock](https://sponsor.ajay.app)：MV 里非音乐片段的标注

</details>

各自的许可证全文见 [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES)。
