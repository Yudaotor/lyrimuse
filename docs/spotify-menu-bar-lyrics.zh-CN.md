# 在 Mac 菜单栏显示 Spotify 歌词

**语言：** [English](spotify-menu-bar-lyrics.md) | **简体中文**

Lyrimuse 是一款免费开源的 Mac 歌词 App，能把 Spotify 正在唱的这句歌词显示在菜单栏上。需要 macOS 14 或更新的系统，不用登录 Spotify 账号。

<p align="center"><img src="images/app-menu-bar-lyrics.png" width="487" alt="Mac 菜单栏上的歌词：上面是当前这句，下面是下一句"></p>

## 安装

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

也可以到 [Releases 页面](https://github.com/Yudaotor/lyrimuse/releases/latest)下载，安装步骤见[快速开始](https://github.com/Yudaotor/lyrimuse/blob/main/README.zh-CN.md#快速开始)。

## 打开菜单栏歌词

1. 打开 Lyrimuse，在引导里选 Spotify，并启用歌词引擎。
2. 系统询问是否允许 Lyrimuse 控制 Spotify 时，点「允许」。
3. 到「选择歌词显示方式」这一步，选上「菜单栏歌词」，它默认是关的。
4. 在 Spotify 里放一首歌。

引导已经走完的，在「设置 › 歌词显示 › 菜单栏」里打开「菜单栏歌词」。桌面上的悬浮歌词默认开着，只想留菜单栏的话，在「设置 › 歌词显示 › 悬浮歌词」里关掉它。

## 主要功能

- 句子太长时滚动显示，不会截断
- 下面能多加一行，显示下一句、译文或读音
- 逐字高亮（歌词带逐字时间轴时）
- 桌面悬浮歌词、灵动岛歌词和触控栏歌词
- 同步听歌记录到 Last.fm 和 ListenBrainz
- 支持 30 款播放器，自动从 18 个歌词源里找歌词

在浏览器里听 Spotify 网页版也行，浏览器的设置方法跟 [YouTube Music](youtube-music-browser-lyrics.zh-CN.md) 一样。

## Spotify 自带的歌词

Spotify 的桌面版和网页版自带歌词，放歌时点底部的歌词按钮就能看，见 [Spotify 的说明（英文）](https://support.spotify.com/us/article/lyrics/)。

## 链接

- [官网的菜单栏歌词页](https://yudaotor.github.io/lyrimuse/zh/menu-bar-lyrics/)
- [在 Spotify 上用 Lyrimuse](https://yudaotor.github.io/lyrimuse/zh/players/spotify/)
- [下载最新版](https://github.com/Yudaotor/lyrimuse/releases/latest)
- [Lyrimuse 与 LyricsX、Lyric Fever 的对比](lyrics-apps-comparison.zh-CN.md)
