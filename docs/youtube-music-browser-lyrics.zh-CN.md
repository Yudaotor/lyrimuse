# 在 Mac 浏览器里听 YouTube Music，怎么显示歌词

**语言：** [English](youtube-music-browser-lyrics.md) | **简体中文**

Lyrimuse 是一款免费开源的 Mac 歌词 App。浏览器里放着 YouTube Music 时，它能把歌词显示在桌面、菜单栏或灵动岛上。需要 macOS 14 或更新的系统。

<p align="center"><img src="images/hero-surfaces.zh-CN.jpg" width="720" alt="Lyrimuse 的歌词显示在桌面、菜单栏、灵动岛、歌词窗口和触控栏上"></p>

## 支持哪些浏览器

| 浏览器 | 需要做什么 |
|---|---|
| Safari、Chrome、Edge、Brave | 不用装扩展，在 Lyrimuse 里配对，再打开浏览器的一个选项 |
| Firefox、Zen 等 Firefox 内核的浏览器 | 装 [Lyrimuse 扩展](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/) |

## 安装

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

也可以到 [Releases 页面](https://github.com/Yudaotor/lyrimuse/releases/latest)下载，安装步骤见[快速开始](https://github.com/Yudaotor/lyrimuse/blob/main/README.zh-CN.md#快速开始)。

## Safari、Chrome、Edge、Brave

1. 打开 Lyrimuse，在引导里选 YouTube Music，再选你用的浏览器。引导已经走完的，到「设置 › 播放器 › 网页版」，点 YouTube Music 下面的「+」。
2. 在浏览器里打开「允许 Apple 事件中的 JavaScript」，Lyrimuse 靠它从网页读取播放进度。
   - Chrome、Brave：菜单栏「显示 › 开发者 › 允许 Apple 事件中的 JavaScript」
   - Edge：菜单栏「查看 › 开发人员 › 允许 Apple 事件中的 JavaScript」
   - Safari：先在「Safari 浏览器 › 设置 › 高级」里勾选「显示网页开发者功能」，再到「开发者」面板勾选「允许Apple事件中的JavaScript」
3. 退出浏览器，重新打开。
4. 系统询问是否允许 Lyrimuse 控制浏览器时，点「允许」。
5. 在 YouTube Music 里放一首歌。

没有歌词的话，在「设置 › 播放器 › 网页版」里点浏览器图标，再点「检测是否已生效」。

## Firefox、Zen

1. 打开 Lyrimuse，走完引导。
2. 在浏览器里装上 [Lyrimuse 扩展](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/)，它会自动连上 Lyrimuse。
3. 在 YouTube Music 里放一首歌。

## 主要功能

- 逐字高亮（歌词带逐字时间轴时）
- 歌词翻译和读音
- 悬浮歌词默认开着，菜单栏歌词和灵动岛歌词在「设置 › 歌词显示」里打开
- 同步听歌记录到 Last.fm 和 ListenBrainz
- 支持 30 款播放器，包括 YouTube Music 客户端 Kaset、Pear Desktop 和 ytm-rs

## 链接

- [在 YouTube Music 上用 Lyrimuse](https://yudaotor.github.io/lyrimuse/zh/players/youtube-music/)
- [下载最新版](https://github.com/Yudaotor/lyrimuse/releases/latest)
- [Lyrimuse 与 LyricsX、Lyric Fever 的对比](lyrics-apps-comparison.zh-CN.md)
