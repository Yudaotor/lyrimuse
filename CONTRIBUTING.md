# Contributing to Lyrimuse

*English · [简体中文](#参与-lyrimuse)*

This file collects the conventions for contributing to Lyrimuse.

## Lyrics sources

- Built-in lyrics sources are limited to services whose own terms allow third-party apps to use them, such as public APIs and open datasets.
- Scripts for a particular service, links to such scripts, and changes to the script runtime made for one service (for example, a helper that decrypts or signs one platform's requests) are outside the scope of this project, and so are issues and pull requests about them.
- Reports of problems with the script runtime itself are welcome. Please reproduce them with the two example scripts in [`examples/lyric-plugins`](examples/lyric-plugins), or with a minimal script that talks only to a server you control.

# 参与 Lyrimuse

这里记录参与 Lyrimuse 的约定。

## 歌词源

- 内置歌词源只接入服务自身条款允许第三方应用使用的来源，例如公开 API 和开放数据集。
- 针对某个具体服务的脚本、这类脚本的链接，以及为某个服务定制的脚本运行环境改动（例如为某个平台增加解密或签名辅助函数），不在本项目的受理范围内，相关的 issue 和 PR 同样如此。
- 欢迎报告脚本运行环境本身的问题，请用 [`examples/lyric-plugins`](examples/lyric-plugins) 里的两个示例脚本，或者一个只连你自己服务器的最小脚本来复现。
