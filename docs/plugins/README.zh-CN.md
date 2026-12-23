# 编写自定义歌词来源脚本

*[English](README.md) · **简体中文***

自定义歌词来源是一个 JavaScript 文件，告诉 Lyrimuse 怎么向某个服务器要歌词。文件由你自己在「设置 › 实验室 › 自定义歌词来源」里添加，之后 Lyrimuse 找歌词时会连同内置来源一起问它。

这份说明写给想为自己的服务器写这样一个脚本的人。

> **实验性功能。** 脚本接口的版本是 `0.1`，后续的 Lyrimuse 版本里可能变。见[实验期说明](#实验期说明)。

## 示例脚本与支持范围

- 仓库附带两个脚本，都在 [`examples/lyric-plugins`](../../examples/lyric-plugins)：
  - [`self-hosted.js`](../../examples/lyric-plugins/self-hosted.js)：连你自己的服务器的模板。从它开始改。
  - [`lrclib.js`](../../examples/lyric-plugins/lrclib.js)：连 [LRCLIB](https://lrclib.net) 公开接口的来源，是一个完整的实例。
- 其他脚本由使用者自行选择和添加，Lyrimuse 不对其进行审核，也不提供脚本目录。
- 写脚本、添加脚本之前，请确认你有权使用它连接的服务。
- 欢迎报告脚本运行环境本身的问题，请用上面两个脚本，或者一个只连你自己服务器的最小脚本来复现。针对某个具体服务的脚本不在本项目的支持范围内。

## 该声明什么

脚本要什么，都写在文件开头的[清单](#清单)里。按你的情况找要读的那一节：

- **每个脚本都要的**：`id`、`name`、`version`、`apiVersion`、`hosts`、`provides` 这 6 个字段，见[清单](#清单)。
- **服务器地址、访问令牌每个人不一样**：声明 `settings`，由用户在 Lyrimuse 里填，见[设置项](#设置项)。
- **歌词是这台 Mac 上一个文件夹里的文件**：声明 `folder`，见[读取文件夹](#读取文件夹)。
- **服务器能按曲目 ID 或 ISRC 直接找到一首歌**：声明 `externalIds`、`peerIds`、`isrcLookup`，见[曲目 ID](#曲目-id)、[其他来源找到的 ID](#其他来源找到的-id)和 [ISRC](#isrc)。
- **脚本要发布给别人用**：写 `updateURL` 和 `publicKey`，见[发布与更新](#发布与更新)和[给更新签名](#给更新签名)。

## 五分钟上手

需要装好 Lyrimuse 和 Python 3（Xcode 命令行工具自带）。下面用的是模板和它旁边那个小服务器。

**1. 启动示例服务器。** 它从一个放 `.lrc`、`.txt` 文件的文件夹里提供两首虚构的歌。

```sh
cd examples/lyric-plugins
python3 self-hosted-server/server.py
```

**2. 核对脚本。** 另开一个终端，在同一个目录里：

```sh
ENGINE=/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine
"$ENGINE" plugin-validate self-hosted.js
```

它打印一份 JSON 报告。`"ok": true`，`errors` 和 `warnings` 都是空的，说明清单合规、脚本能加载。

**3. 拿一首歌问它。**

```sh
"$ENGINE" plugin-test self-hosted.js --title "Paper Lanterns" --artist "Lyrimuse Test Band" --duration 214
```

报告里先看这几项：

```json
{
  "ok": true,
  "outcome": { "status": "FOUND", "corrected": false },
  "picked": { "id": "1", "title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "album": "Fixtures", "durationSecs": 214 },
  "lyrics": { "synced": true, "plain": false, "lines": 8 }
}
```

把服务器停掉再跑一遍，结论变成 `UNAVAILABLE`。

**4. 改成你自己的。** 打开 `self-hosted.js`，改清单里的三项：`"hosts"` 里的那一项、`"id"` 和 `"name"`。服务器地址和访问令牌不写在文件里：模板把它们声明成[设置项](#设置项)，添加之后在来源里填。

**5. 添加到 Lyrimuse。**

- 打开「设置 › 实验室」，点「自定义歌词来源」。在打开的页面里点「选择文件…」（已经有来源时在「添加…」里），选这个 `.js` 文件。
- Lyrimuse 会显示这个脚本声明的内容：「此脚本将访问以下主机」、名称和版本、「提供的歌词类型」、它声明的「设置」和「校验值」。声明得更多的脚本列得更多，全部见[清单](#清单)。勾选确认项，点「添加」。
- 然后在列表里点这个来源，填它的设置项，再填一个歌名点「测试」：跑的是跟第 3 步同样的一次查询。
- 添加后，它跟内置来源一起出现在「设置 › 歌词 › 来源」的格子里，勾选就是启用。

从地址添加脚本、更新和签名见[发布与更新](#发布与更新)。

## 脚本长什么样

脚本是一个 UTF-8 的 `.js` 文件，不超过 512 KB。开头是一段清单注释，导出一个带 `lyrics` 命名空间的对象。下面是对着示例服务器能跑通的最小脚本：

```js
/* @lyrimuse-plugin
{
  "id": "com.example.minimal",
  "name": "Minimal Example",
  "version": "1.0.0",
  "apiVersion": "0.1",
  "hosts": ["http://127.0.0.1:8765"],
  "provides": ["line"]
}
*/

module.exports = {
  lyrics: {
    async search(q, ctx) {
      const res = await ctx.fetch("http://127.0.0.1:8765/api/search", {
        query: { track_name: q.search.title, artist_name: q.search.artist },
        responseType: "json",
      });
      return res.body.map((record) => ({
        id: String(record.id),
        title: record.trackName,
        artist: record.artistName,
        durationSecs: record.duration,
        lyrics: { lines: record.syncedLyrics },
      }));
    },
  },
};
```

- 用 CommonJS 写法（`module.exports`）。ES 模块语法（`export default`）是语法错误。
- `lyrics.search` 必须有。`lyrics.getLyrics` 可以不写：像这里一样，搜索结果已经带着歌词时就不用它。
- 这个脚本没有处理错误：服务器没开时，这次查询会记成脚本出错。怎么正确地报告失败见[错误](#错误)，模板里已经写好了。

## 清单

文件必须以一段注释开头，注释以 `/* @lyrimuse-plugin` 起头，里面是一个 JSON 对象。它前面只能有空白。注释在第一个 `*/` 处结束，所以 JSON 里不能出现这两个字符。

必填的只有表里标「是」的 6 个字段。只带它们的清单是这样，[脚本长什么样](#脚本长什么样)里那个脚本用的就是它：

```js
/* @lyrimuse-plugin
{
  "id": "com.example.minimal",
  "name": "Minimal Example",
  "version": "1.0.0",
  "apiVersion": "0.1",
  "hosts": ["http://127.0.0.1:8765"],
  "provides": ["line"]
}
*/
```

| 字段 | 必填 | 说明 |
|---|---|---|
| `id` | 是 | 你自己的小写反向域名，比如 `com.example.my-lyrics-server`：字母、数字和连字符，至少两段，最长 100 个字符。它在这台 Mac 上标识这个来源，添加 `id` 相同的文件就是更新它 |
| `name` | 是 | 在 Lyrimuse 里显示的名字，1 到 80 个字符 |
| `version` | 是 | 脚本自己的版本，semver 写法（`1.2.0`）。更新后主版本号变了的，这个来源以前没找到歌词的歌 Lyrimuse 会再问它一次 |
| `apiVersion` | 是 | 这个文件是按哪一版脚本接口写的。必须是字符串 `"0.1"` |
| `hosts` | 是 | 脚本可以连的主机，1 到 32 项。见[主机](#主机) |
| `provides` | 是 | 这个来源能给什么，添加时显示在「提供的歌词类型」里。从 `word`、`line`、`plain`、`translation`、`romanization`、`instrumental`、`background`、`duet`、`songwriters` 里选，不能为空 |
| `minLyrimuse` | 否 | 脚本要求的最低 Lyrimuse 版本，semver 写法。更旧的 Lyrimuse 会拒绝添加 |
| `author`、`description`、`homepage` | 否 | 只在这台 Mac 上显示。各不超过 500 字节；`homepage` 是 http(s) 地址 |
| `rounds` | 否 | `"all"`（默认）：Lyrimuse 每次找歌词都问它，包括后台的活，比如给没有歌词的歌重新找一遍。`"onDemand"`：只为正在播放的歌、排在它后面的待播歌曲、你自己发起的搜索问它，服务不适合被批量查询时选这一档 |
| `requery` | 否 | 交回来的条目一条都没通过核对时谁来换写法再搜：`"host"`（默认）由 Lyrimuse 换一种写法再调 `search`，`"self"` 由脚本自己决定。见[换写法重搜](#换写法重搜) |
| `isrcLookup` | 否 | `true`：脚本会按 `query.isrc` 直接找这条录音，Lyrimuse 可能带着查找中得知的 ISRC 再问它一次。默认 `false`。见 [ISRC](#isrc) |
| `lyricsRevision` | 否 | 1 到 1000000 的整数。脚本对已经交过歌词的歌能给的内容变多了（比如开始给背景人声、词曲作者），就把它调大，Lyrimuse 会为这些歌再调一次 `getLyrics`。见[再取一次](#再取一次) |
| `limits` | 否 | 见[限额、超时与冷却](#限额超时与冷却) |
| `probe` | 否 | 一首这个来源肯定有的歌：`title` 和 `artist`，可选 `album`、`durationSecs`。Lyrimuse 检查各个来源连不连得上时用它。你的服务器只覆盖一部分音乐时，写上一首 |
| `updateURL` | 否 | Lyrimuse 从哪里找这个脚本的新版本：一个 `https://` 地址，主机要在 `hosts` 里，或者就是添加这个脚本时用的那个主机。见[更新](#更新) |
| `publicKey` | 否 | Ed25519 公钥：32 个原始字节的标准 base64（44 个字符）。声明了它的脚本必须以一行签名结尾，之后 Lyrimuse 只接受用同一把密钥签名的更新。见[给更新签名](#给更新签名) |
| `externalIds` | 否 | 脚本想接收的、播放器提供的曲目 ID，写成键的列表。有哪些键见[曲目 ID](#曲目-id)。Lyrimuse 不认识的键会给一条警告并忽略 |
| `peerIds` | 否 | 脚本想接收的、其他歌词来源为这首歌找到的曲目 ID，写成键的列表。有哪些键见[其他来源找到的 ID](#其他来源找到的-id)。Lyrimuse 不认识的键会给一条警告并忽略 |
| `settings` | 否 | 要用户为这个来源填的设置项，最多 8 项：脚本读得到的文本，和脚本只能随请求发出去的凭据。见[设置项](#设置项) |
| `folder` | 否 | 声明这个来源要读用户选的一个文件夹里的歌词文件。见[读取文件夹](#读取文件夹) |

Lyrimuse 不认识的字段会给一条警告，然后忽略。

`plugin-validate` 还会把 `provides` 跟代码对一遍：清单声明了 `plain`，脚本里却从没出现过 `plain` 这个词，会得到一条 `provides_unbacked` 警告。

**添加脚本时 Lyrimuse 列出什么。** 按这个先后：

| 列出的内容 | 什么时候有 |
|---|---|
| 「此脚本将访问以下主机」 | 总是有。明文的标「未加密连接」，本机和局域网的标「本机或局域网」 |
| 名称和版本 | 总是有 |
| 「作者」 | 写了 `author` 时 |
| 「提供的歌词类型」 | 总是有 |
| 「使用时机」 | `rounds` 是 `"onDemand"` 时 |
| 「曲目 ID」 | 声明了 `externalIds` 时 |
| 「其他来源的 ID」 | 声明了 `peerIds` 时 |
| 「设置」 | 声明了 `settings` 时 |
| 「文件夹」 | 声明了 `folder` 时 |
| 「限额」 | 有声明得比默认高的时 |
| 「签名」 | 声明了 `publicKey` 时 |
| 「校验值」 | 总是有。文件 SHA-256 的头尾各四位，对得上 `plugin-validate` 报告里的 `sha256` |

**全部字段放在一起的样子。** 下面这个文件存成 `.js` 能过 `plugin-validate`。真实的脚本用不到这么多。它声明了 `publicKey`，所以结尾有一行签名，文件每改一个字节都要重新签，见[给更新签名](#给更新签名)。

```js
/* @lyrimuse-plugin
{
  "id": "com.example.my-lyrics-server",
  "name": "My Lyrics Server",
  "version": "1.2.0",
  "apiVersion": "0.1",
  "minLyrimuse": "1.15.0",
  "author": "Your Name",
  "description": "Lyrics from a server I run myself",
  "homepage": "https://lyrics.example.com",
  "hosts": ["lyrics.example.com", "*.cdn.example.com", "http://127.0.0.1:8765"],
  "provides": ["line", "plain", "instrumental"],
  "rounds": "onDemand",
  "requery": "host",
  "isrcLookup": true,
  "lyricsRevision": 2,
  "limits": { "fetchTop": 2, "maxRequestsPerCall": 4, "maxResponseBytes": 1048576, "ratePerSec": 0.5 },
  "probe": { "title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "album": "Fixtures", "durationSecs": 214 },
  "updateURL": "https://lyrics.example.com/my-lyrics-server.js",
  "publicKey": "pcnkUCdbMzOUpb8ezGx1AOqykHh3nX+5djG2eXVi/h4=",
  "externalIds": ["appleMusic", "spotify"],
  "peerIds": ["netease"],
  "settings": [
    { "name": "server", "type": "text", "label": "Server address", "placeholder": "https://lyrics.example.com", "required": true },
    { "name": "token", "type": "secret", "label": "Access token", "description": "From your server's admin page" }
  ],
  "folder": { "description": "The folder with your .lrc files" }
}
*/

module.exports = { lyrics: { async search() { return []; } } };
// @lyrimuse-signature ed25519:2WbK+2qRxBeqQv0ud9ZsIZ0Bv4dxfnBRP0RYdRp03k43Go4XbxxIgGK+7aUB81Or3eCmuAKl4T4yXMOBYWifCA==
```

### 主机

脚本只能连 `hosts` 里列出的「协议、主机、端口」组合，别的请求在发出去之前就被拒绝。

| 写法 | 允许 |
|---|---|
| `"lyrics.example.com"` | `https://lyrics.example.com`，端口 443 |
| `"lyrics.example.com:8443"` | https，端口 8443 |
| `"http://lyrics.example.com"` | 明文 http，端口 80。添加脚本时会标成未加密连接 |
| `"*.example.com"` | `example.com` 下面一层的任何主机，走 https：`a.example.com` 算，`example.com` 和 `a.b.example.com` 不算 |
| `"http://127.0.0.1:8765"` | 这台 Mac 上的服务器 |
| `"http://192.168.1.20:8080"`、`"https://nas.local:8443"` | 局域网里的服务器 |

- 不写协议就是 https。明文 http 要显式写出来。
- **本机或局域网的主机必须写端口。** 包括 `localhost`、以 `.local` 或 `.localhost` 结尾的名字，以及回环、私有、链路本地的 IP 地址。IPv6 地址写在方括号里：`"http://[::1]:8765"`。
- 通配写法是 `*.` 加至少两段的域名。`*` 和 `*.com` 会被拒绝。
- `localhost` 和 `127.0.0.1` 是两个不同的主机。`hosts` 里和你请求的地址里要用同一种写法。
- 声明成公网的主机不能解析到本机或内网地址，声明成本机的主机也不能解析到公网地址。这一条在建立连接时核对。
- 只有每一跳都还在 `hosts` 里时才跟随重定向。

## `lyrics.search(query, ctx)`

为一首歌找候选时调用。返回一个[条目](#条目)数组（或它的 Promise）。空数组的意思是「服务器上没有这首歌」。

### `query`

| 字段 | 类型 | 说明 |
|---|---|---|
| `title`、`artist`、`album` | 字符串 | 播放器报的歌曲标签，原样。`artist` 和 `album` 可能是空的 |
| `durationSecs` | 数字 | 时长，秒。不知道时是 `0` |
| `cleanTitle` | 字符串 | 去掉括号部分（比如「(Remastered 2011)」）的 `title` |
| `primaryArtist` | 字符串 | 署名里的第一位歌手 |
| `artists` | 字符串数组 | 拆开的全部歌手 |
| `search` | `{ title, artist }` | **这一次调用该用的检索词。** `artist` 可能是空串 |
| `attempt` | `{ index, count, variant }` | 这是这次查询里的第几次调用：`index` 从 1 起，`count` 是最多会有几次，`variant` 是 `search` 用的哪种写法。见[换写法重搜](#换写法重搜) |
| `round` | 字符串 | Lyrimuse 为什么问：`"playing"`、`"queue"`、`"manual"` 或 `"background"`。不认识的值按 `"background"` 对待 |
| `uiLanguage` | 字符串 | App 的界面语言（BCP 47） |
| `translationTarget` | 字符串，可无 | 用户想要的译文语言 |
| `isrc` | 字符串，可无 | 这条录音的 ISRC，Lyrimuse 知道时才有。见 [ISRC](#isrc) |
| `externalIds` | 对象，可无 | 播放器为这首歌报的曲目 ID，键是清单 `externalIds` 里声明的那几种。只在查正在播放的那首和排在它后面的歌时才发。见[曲目 ID](#曲目-id) |
| `peerIds` | 对象，可无 | 其他歌词来源在这一次查找里为这首歌找到的曲目 ID，键是清单 `peerIds` 里声明的那几种。发的时机同 `externalIds`。见[其他来源找到的 ID](#其他来源找到的-id) |
| `language` | 字符串，可无 | 这首歌的语种，Lyrimuse 已经知道时才有：`cmn` 国语、`yue` 粤语、`nan` 闽南语。只有已经有歌词、并且判出是这三种之一的歌，再次查找时才带；第一次查一首歌时没有，`plugin-test` 也不带。别依赖它 |

除了脚本自己声明要的两类曲目 ID，Lyrimuse 不会告诉脚本正在用哪个播放器，脚本也永远拿不到文件路径、账号，以及任何能标识这台 Mac 的东西。不过它收到的东西仍可能透露播放器：播放器报的是哪一种曲目 ID；ISRC 也可能透露这一点，播放器这边只有 Spotify 和 Amazon Music 会提供它。

### 曲目 ID

播放器报了这首歌的 ID 时，脚本可以收到它，直接按 ID 取这首歌，不用按名字搜。在清单的 `externalIds` 里列出想要的键。添加脚本时，「曲目 ID」一行会列出这些键；没有声明这个字段的脚本永远收不到任何 ID。

| 键 | 是什么 | 什么时候有 |
|---|---|---|
| `appleMusic` | 这首歌在 Apple Music 目录里的曲目 ID（一串数字） | 用 Apple Music 放目录里的歌，并且 Lyrimuse 已经拿这个 ID 跟目录核对过。导入资料库的本地文件没有。核对要在开播后花几秒，所以一首歌第一次查找时常常还没有 |
| `spotify` | Spotify 的曲目 ID（22 位字母数字） | 用 Spotify 放 |
| `youtube` | YouTube 的视频 ID（11 个字符） | 用会报这个 ID 的 YouTube Music 客户端放 |
| `netease` | 网易云音乐的歌曲 ID（一串数字） | 用网易云音乐客户端放，并且在它本机的播放队列里找到了这首 |
| `qqMusic` | QQ 音乐的 `songmid` | 用 QQ 音乐客户端放，并且在它本机的播放队列里找到了这首 |
| `amazonMusic` | Amazon Music 的 ASIN（10 位大写字母和数字） | 用 Amazon Music 放，并且认出了正在放的这一首。排在后面的歌没有 |
| `sodaMusic` | 汽水音乐的曲目 ID（一串数字） | 用汽水音乐客户端放，并且在它本机的数据里找到了这首 |
| `kugou` | 酷狗音乐的歌曲 ID（一串数字） | 用酷狗音乐客户端放，并且在它本机的播放队列里找到了正在放的这一首 |
| `kuwo` | 酷我音乐的歌曲 ID（一串数字） | 用酷我音乐客户端放，并且它已经为这首歌在本机存了歌词；或者用波点音乐放 |
| `kkbox` | KKBOX 的曲目 ID | 用 KKBOX 客户端放，并且它本机的缓存里有这首歌的详情 |

- `query.externalIds` 里只有你声明过的键，其中又只有 Lyrimuse 此刻知道的那几种。一种都不知道时没有这个字段。按名字搜的那条路要留着当后备。
- 只有 Lyrimuse 按播放器报的标签查正在播放的那首、或排在它后面的歌时才发（`round` 是 `"playing"` 或 `"queue"`）。后台工作、用户自己发起的搜索、「测试」按钮，以及 Lyrimuse 换一个歌手名或歌名重查的时候都不发：换了叫法之后，这个 ID 可能已经不是同一条录音。
- 这个字段里的 ID 只来自播放器。其他歌词来源找到的 ID 走另一个字段，见[其他来源找到的 ID](#其他来源找到的-id)。脚本交回的内容里的曲目 ID 不会被采用。
- 形状跟表里写的不一样的 ID 不发。
- 曲目 ID 会让你的服务器知道用户在听什么、用的是哪个服务。服务器用得上才声明。
- `plugin-test` 没有播放器。要试某个键，给 `--external-id <键>=<ID>`（可以给几次）；只有清单声明过的键才会交给脚本。ID 的形状跟表里的对不上时，按用法错误报。

### 其他来源找到的 ID

Lyrimuse 查一首歌时会同时问好几个歌词来源。其中有的来源在自己的曲库里找到这首歌之后，会把它在那个曲库里的曲目 ID 告诉 Lyrimuse。脚本在清单的 `peerIds` 里列出想要的键，就能在 `query.peerIds` 里收到这些 ID，用来直接按 ID 取这首歌。添加脚本时，「其他来源的 ID」一行会列出这些键；没有声明这个字段的脚本收不到，查找的先后也跟原来完全一样。

| 键 | 是什么 |
|---|---|
| `netease` | 网易云音乐的歌曲 ID（一串数字） |
| `qqMusic` | QQ 音乐的 `songmid` |

- **它跟 `externalIds` 是两回事。** `externalIds` 是播放器报的，对着正在放的这条录音。`peerIds` 是别的来源按歌名和歌手搜出来的，偶尔会配到同名的另一版。Lyrimuse 只转交时长跟这首歌对得上的；拿它取回来的歌词，条目里照常填曲库记的歌名、歌手和时长，交给 Lyrimuse 核对。
- **要等一下。** 声明了 `peerIds` 的脚本，Lyrimuse 会先等那几个来源报出 ID，再调 `search`，最多等 3 秒，这段时间算在这次查询的时限里。到点还没报出来的键这一次没有。那个来源被用户关掉、正在冷却、或者没找到这首歌时不用等，那个键也没有。
- `query.peerIds` 里只有你声明过的键，其中又只有这一次报出来的那几种。一种都没有时没有这个字段。按名字搜的那条路要留着当后备。
- 发的时机同 `externalIds`：只在 Lyrimuse 按播放器报的标签查正在播放的那首、或排在它后面的歌时。后台工作、用户自己发起的搜索、「测试」按钮，以及换一个歌手名或歌名重查的时候都不发。
- 形状跟表里写的不一样的 ID 不发。脚本自己交回的曲目 ID 不会转给别的来源。
- 这些 ID 会让你的服务器知道用户在听什么。服务器用得上才声明。
- `plugin-test` 用 `--peer-id <键>=<ID>` 试（可以给几次）；只有清单声明过的键才会交给脚本。ID 的形状跟表里的对不上时，按用法错误报。

### ISRC

ISRC 是一条录音的国际标准编码，同一条录音在各个曲库里是同一个号。Lyrimuse 知道这首歌的 ISRC 时把它放进 `query.isrc`：12 位大写字母和数字，不带连字符，比如 `QZES12600001`。这个字段不用声明。

- **什么时候有**：播放器报了这首歌的 ISRC 时（只有 Spotify 和 Amazon Music 会报，所以 ISRC 也可能让你的服务器知道这首歌是用哪个服务播放的）；或者清单写了 `"isrcLookup": true`、Lyrimuse 带着查找过程中得知的 ISRC 再问一次时。多数查询里没有这个字段，按名字搜的那条路要留着。
- **怎么用**：服务器能按 ISRC 查时先按它查，查到的曲目照常当条目交回来，条目的 `isrc` 填服务器记的那个号。
- **核对**：条目的 `isrc` 跟 `query.isrc` 相同时，Lyrimuse 认它就是这条录音，歌名、歌手、版本不再比，时长照比。同一条录音在服务器上登记的是另一种文字的歌名时，靠这一条通过核对。
- **`isrcLookup`**：服务器真能按 ISRC 查才写。写了之后，前面几次查找都没有交出可用的歌词、Lyrimuse 又在这期间得知了这首歌的 ISRC 时，会带着它再问这个来源一次。不读 `query.isrc` 的脚本写了它，多出来的那一次只是把同样的搜索再发一遍。再问的这一次没有 `query.externalIds`。
- `plugin-test` 用 `--isrc <编码>` 试。

### 条目

一个条目描述你服务器上的一首曲目：

```js
({
  id: "101",
  title: "Paper Lanterns",
  artist: "Lyrimuse Test Band",
  album: "Fixtures",
  durationSecs: 214,
  hasSynced: true,
  lyrics: { lines: "[00:12.00]Paper lanterns in the rain\n[00:17.50]Drifting slowly down the lane\n[00:23.25]Every light a small refrain\n" },
})
```

| 字段 | 必填 | 说明 |
|---|---|---|
| `id` | 是 | 你自己定的非空字符串。数字不收，写成 `String(record.id)` |
| `title` | 是 | 非空字符串 |
| `artist` | 是 | 字符串，可以是空的 |
| `album` | 否 | 字符串 |
| `durationSecs` | 否 | 大于 0 的数字 |
| `isrc` | 否 | 字符串。跟 `query.isrc` 相同时，这个条目按同一条录音通过核对，见 [ISRC](#isrc) |
| `language` | 否 | 这首歌用什么语言唱的。见下面的说明 |
| `hasSynced` | 否 | 布尔值。只在搜索应答已经说明这首有没有同步歌词时才填。标成 `false` 的条目只在没有别的条目通过核对时才用 |
| `lyrics` | 否 | 一份[歌词结果](#歌词结果)。搜索应答已经带着歌词时填上，Lyrimuse 就不再为这一条调 `getLyrics` |

- `id`、`title`、`artist` 缺了或类型不对的条目会被丢掉。可选字段类型不对的，当作没给。
- 最多读 50 条，按你返回的顺序。顺序有用：把最有把握的放在最前面。
- 可以加自己的字段，它们会原样带回 `getLyrics`。一个条目不算 `lyrics` 最多 64 KB。
- **`language`**：Lyrimuse 只拿它做一件事，区分一首歌的国语版和粤语版。`cmn`、`zh-cmn`、`zh-Hans` 算国语；`yue`、`zh-yue` 算粤语。其它取值，包括不带地区的 `zh` 和 `zh-Hant`，都按没给处理。

### Lyrimuse 拿条目做什么

哪一条才是对的那首歌，由 Lyrimuse 判断。脚本绕不过这些核对，它只负责提供候选。

1. **核对。** 每个条目跟正在找的那首歌比。先卡在哪一项，`plugin-test` 里这个条目的 `reason` 就是哪一项：
   - `title`：歌名要相同，大小写、标点、结尾的括号部分可以有出入。只是包含对方的歌名不算。
   - `artist`：歌手要对得上这首歌署名里的某一位。名字写法不同（另一种文字、译名）时，歌名和专辑对得上、时长又几乎相同也能通过。
   - `version`：歌名或专辑里的现场、混音、不插电、伴奏这类标记不能跟这首歌相反。
   - `language`：两边都知道语种时才比。这一版 Lyrimuse 核对时不带这首歌的语种，所以不会卡在这一项；条目的 `language` 用在后面，Lyrimuse 在各个来源交回的歌词之间区分国语版和粤语版的时候。
   - `duration`：两边时长都知道时，最多差 8 秒，并且最多差 25%。

   `query.isrc` 有值、条目的 `isrc` 跟它相同时，`title`、`artist`、`version` 三项不比，见 [ISRC](#isrc)。
2. **取词。** 通过核对的条目里，Lyrimuse 取前 `fetchTop` 条（默认 3）。标了 `hasSynced: false` 的先放一边，没有别的条目通过时才用它们。其中没带 `lyrics` 的，同时调 `getLyrics`。
3. **挑选。** 第一条带同步歌词的胜出；都没有就取第一条有纯文本的；一份歌词都没有，而且**第一条**标了 `instrumental` 或 `noLyrics`，就以它为准。

服务器知道 `album` 和 `durationSecs` 时都填上：它们能让更多对的条目通过，也能把同一首歌的其它版本挡在外面。

### 换写法重搜

`"requery": "host"`（默认）时，一次调用交回来的条目一条都没通过核对，Lyrimuse 就换一组 `query.search` 再调 `search`，一次查询最多调四次：

| `attempt.variant` | `search.title` | `search.artist` |
|---|---|---|
| `primary` | `cleanTitle` | `primaryArtist` |
| `titleOnly` | `cleanTitle` | 空 |
| `rawTitle` | `title` | 空 |
| `normalized` | Lyrimuse 自己归一之后的歌名，比如繁体转成简体 | 第一位歌手，同样归一 |

跟前面某一次完全相同的写法会跳过，所以多数查询只调一两次。以错误结束的调用不会换写法再试。只要照 `query.search` 拼请求，这些都不用你操心。

另外，所有来源都没给出可用的结果时，Lyrimuse 可能换一个歌手或歌名的叫法（别名、原文歌名这类）把整个查询重来一遍。这时脚本拿到的是一份新的 `query`，`attempt.index` 从 1 重新数。`plugin-test` 不做这一步：它只按你给的标签查一次。

`"requery": "self"` 时，一次查询只调一次 `search`，由脚本自己决定。`ctx.match(items)` 告诉你哪些条目能通过核对：

```js
async search(q, ctx) {
  let items = await searchServer(ctx, q.cleanTitle, q.primaryArtist);
  const verdicts = await ctx.match(items);
  if (!verdicts.some((verdict) => verdict.accepted)) {
    items = await searchServer(ctx, q.cleanTitle, "");
  }
  return items;
}
```

每条裁决是 `{ item, accepted, reason }`，`reason` 是没通过的那一项。`ctx.match` 只是参考：你返回的条目还会再核对一遍。

## `lyrics.getLyrics(item, ctx)`

通过了核对、又没带 `lyrics` 的条目会调它。`item` 就是 `search` 返回的那个对象，你自己加的字段都在。返回一份[歌词结果](#歌词结果)（或它的 Promise）。

```js
async search(q, ctx) {
  const res = await ctx.fetch(SERVER + "/api/search", {
    query: { track_name: q.search.title, artist_name: q.search.artist },
    responseType: "json",
  });
  return res.body.map((record) => ({
    id: String(record.id),
    title: record.trackName,
    artist: record.artistName,
    album: record.albumName,
    durationSecs: record.duration,
  }));
},

async getLyrics(item, ctx) {
  const res = await ctx.fetch(SERVER + "/api/get/" + encodeURIComponent(item.id), { responseType: "json" });
  if (res.status === 404) throw ctx.error("NOT_FOUND");
  return { lines: res.body.syncedLyrics || undefined, plain: res.body.plainLyrics || undefined };
}
```

- `ctx.query` 是搜出这个条目的那次 `search` 的查询，[再取一次](#再取一次)时除外。
- 同一次查询里的几个 `getLyrics` 调用是同时跑的。其中一个失败、另一个拿到了歌词，拿到的照用。
- 脚本没有 `getLyrics` 时，没带 `lyrics` 的条目会被丢掉。

### 再取一次

清单写了 `lyricsRevision`、Lyrimuse 为一首歌选中的歌词又是这个脚本的 `getLyrics` 取回来的，Lyrimuse 会把当时的条目跟这首歌一起留着。之后播放到这首歌、清单的 `lyricsRevision` 比留着的数大时，Lyrimuse 拿这个条目再调一次 `getLyrics`，不调 `search`。Lyrimuse 自己解析背景人声的办法更新之后，也会这样再取一次。

- **用应答里的什么**：背景人声和 `songwriters`。屏幕上的歌词不换，背景人声要跟现有的歌词行对得上才加进去。应答里别的内容不用，但应答里仍要有歌词，否则当作没取到。
- **`item`** 是脚本当时返回的那个对象，你自己加的字段都在。`getLyrics` 以后要用的东西放在条目里；放进去的短期令牌到那时已经过期。
- **`ctx.query`** 是照这首歌重新拼的：`round` 是 `"background"`，`attempt` 是第 1 次、共 1 次，没有 `externalIds` 和 `peerIds`。
- 一次只取一首，在播放到这首歌的时候，不会成批地取。这次调用跟别的调用一样计入来源的请求限额；来源在冷却、被关掉或被移除时不调。调用失败的，下次启动 Lyrimuse 后再播放到这首歌时重试。
- 以下情况不留条目，也就没有再取：搜索结果里的条目自带 `lyrics`；条目去掉 `lyrics` 后超过 4 KB；当时清单没有 `lyricsRevision`。用户手改过这首歌的歌词、或把它标成纯音乐之后也不再取。

### 歌词结果

一个普通对象。每个字段都可以不给，某个字段类型不对只是这个字段不算。

| 字段 | 类型 | 说明 |
|---|---|---|
| `lines` | 字符串 | 逐行同步的歌词，LRC 文本：每行前面是 `[mm:ss.xx]`。**至少要有三行带时间**（三个不同的时间，并且带时间的行不少于一半），否则不算同步歌词 |
| `plain` | 字符串 | 不带时间的歌词，一行一句 |
| `words` | 对象 | 逐字同步的歌词，见下 |
| `translation` | `{ lang, lrc }` | 译文，LRC 文本，时间戳跟原文各行相同。`lang` 是 BCP 47 标签 |
| `romanization` | `{ lrc }` | 读音，LRC 文本 |
| `instrumental` | 布尔值 | 这首没有人声 |
| `noLyrics` | 布尔值 | 服务器上有这首，但没有它的歌词 |
| `songwriters` | 字符串数组 | 词曲作者 |
| `pageURL` | 字符串 | 这首歌（或这份歌词）在你服务器上的页面。用着这份歌词时，Lyrimuse 在来源名旁边把它做成链接 |
| `coverURL` | 字符串 | 这首歌的封面。Lyrimuse 自己没找到这首歌的封面时用它；播放器给的封面太小、它是同一张图的更清晰版本时也用它 |
| `canonicalArtist` | 字符串 | 你的服务器对这位歌手名字的规范写法，只在单一歌手的歌上填。Lyrimuse 用别的办法没找到这位歌手的统一写法时才用它 |

带译文的同步歌词：

```js
({
  lines: "[00:12.00]Paper lanterns in the rain\n[00:17.50]Drifting slowly down the lane\n[00:23.25]Every light a small refrain\n",
  translation: { lang: "zh-Hans", lrc: "[00:12.00]雨中的纸灯笼\n[00:17.50]沿着小巷慢慢漂\n[00:23.25]每盏灯是一句小小的副歌\n" },
  songwriters: ["A. Writer"],
})
```

里面没有任何可用内容的结果，比如 `{}`，或者 `lines` 不足三行带时间、又没有 `plain`，算「这一条没有歌词」。

**页面、封面和歌手名**是跟着歌词一起交的可选项：

- `pageURL` 和 `coverURL` 必须是 `https` 地址，不超过 2048 字节，不带用户名和密码，主机要列在 `hosts` 里。放页面或图片的主机即使脚本从不请求它，也要列进去。不合规的地址会被丢掉，歌词照常使用。
- `coverURL` 和 `canonicalArtist` 是补位用的。Lyrimuse 先用自己的办法找封面和歌手的统一写法，没找到时用你给的。封面另有一种情况：播放器给的封面太小时，Lyrimuse 会下载你给的这张来比对，是同一张图的更清晰版本就改用它。这张封面都由引擎下载，包括 App 显示它的时候（比如在歌词管理里显示在你的来源的结果旁）：请求走你这个来源的主机名单，计入它的限额，来源停用时不下载。这个地址本身不离开用户的 Mac：不发给 ListenBrainz 和 Discord，网页中继显示的是引擎传到用户中继上的那一份。
- `canonicalArtist` 是纯文本，不超过 100 个字符，不能有换行。只在单一歌手的歌上填，并且这一条的 `artist` 要填这首歌署名的歌手：Lyrimuse 只从歌手对得上的那一条里取这个名字。

**逐字同步的歌词**放在 `words` 里，三种格式选一种：

- `{ format: "timeline", lines: [...] }`：Lyrimuse 自己定义的 JSON 格式，优先用它。时间是整数毫秒。
- `{ format: "ttml", text }`：一份 TTML 文档。
- `{ format: "lrc-a2", text }`：增强 LRC，词前面带 `<mm:ss.xx>` 标记。它只有每个词的起点，手头有词的终点时优先用前两种。

```js
({
  words: {
    format: "timeline",
    lines: [
      {
        start: 12000,
        end: 16800,
        words: [
          { start: 12000, end: 12900, text: "Paper " },
          { start: 12900, end: 14100, text: "lanterns " },
          { start: 14100, end: 14500, text: "in " },
          { start: 14500, end: 14900, text: "the " },
          { start: 14900, end: 16800, text: "rain" },
        ],
      },
      { start: 17500, end: 22000, text: "Drifting slowly down the lane", translation: "沿着小巷慢慢漂" },
      { start: 23250, end: 28000, text: "Every light a small refrain" },
    ],
  },
})
```

timeline 的一行有 `start` 和 `end`，外加 `words` 或 `text`。还可以带：

- `background`：跟 `words` 一样的数组，放背景人声。
- `agent`：对唱里是谁唱的；同一个人用同一个标记。
- `translation` 和 `romanization`：字符串；译文的语言写在 `format` 旁边的 `translationLang` 里。

各行按 `start` 升序，最多 5000 行。某个词超出所在行起止 50 毫秒以上时，Lyrimuse 丢掉这一行的逐字时间；这一行同时带了 `text` 才会留下。

`words` 给出了可用的行时，不用另外再给 `lines`。

## `ctx`

| 成员 | 说明 |
|---|---|
| `ctx.fetch(url, init)` | 联网的唯一办法，见下 |
| `ctx.error(code, data)` | 造一个用来 `throw` 的错误，见[错误](#错误) |
| `ctx.match(items)` | 哪些条目能通过核对，见[换写法重搜](#换写法重搜)。一次最多 50 条 |
| `ctx.storage` | 一个小的持久键值存储，见下 |
| `ctx.settings` | 用户填的设置项：`get(name)` 和 `has(name)`。见[设置项](#设置项) |
| `ctx.folder` | 用户选的文件夹里的歌词文件：`list()` 和 `read(name)`。见[读取文件夹](#读取文件夹) |
| `ctx.log(...args)` | 写一行日志。`console.log`、`.info`、`.debug`、`.warn`、`.error` 也能用 |
| `ctx.query` | 这次查询的 `query`，`getLyrics` 里也读得到 |
| `ctx.signal` | 一个 `AbortSignal`，这次调用被取消时触发 |
| `ctx.deadline` | 整个查询必须做完的时刻，毫秒时间戳，跟 `Date.now()` 同一种 |
| `ctx.host` | `{ apiVersion, experimental, version, features }`，`version` 是 Lyrimuse 的版本 |
| `ctx.zlib.inflate(bytes, { format })` | 解压一个 `Uint8Array`。`format` 是 `"gzip"`、`"zlib"` 或 `"deflate-raw"`。结果是 `Uint8Array`，最大 8 MB |
| `ctx.xml.parse(text)` | 把 XML 解析成一棵只读的树：`documentElement`，每个元素上有 `tagName`、`localName`、`attributes`、`getAttribute(name)`、`children`、`textContent`、`getElementsByTagName(name)` |

### `ctx.fetch(url, init)`

`url` 必须是绝对的 http(s) 地址，主机在 `hosts` 里。

| `init` 字段 | 默认 | 说明 |
|---|---|---|
| `method` | `"GET"` | |
| `headers` | 无 | 请求头，名字到值的对象 |
| `query` | 无 | 一个对象，拼到地址后面当查询参数。值是 `undefined`、`null` 的不带 |
| `body` | 无 | 字符串、`Uint8Array`，或者 `URLSearchParams`（按表单发） |
| `responseType` | `"text"` | `"text"`、`"json"` 或 `"bytes"` |
| `timeoutMs` | 6000 | 最长 10000 |
| `redirect` | `"follow"` | `"manual"` 时不跟随，把 3xx 应答原样交给你 |
| `signal` | `ctx.signal` | 你自己的 `AbortSignal` |

**不管 HTTP 状态码是多少**，包括 404 和 500，Promise 都是成功的。应答上有：

- `status`：HTTP 状态码。
- `headers`：`get(name)`、`has(name)`、`getSetCookie()`、`entries()`。名字不分大小写。
- `url` 和 `redirected`：最终地址，以及有没有跟随过重定向。
- `body`：按 `responseType`，是字符串、解析好的 JSON，或者 `Uint8Array`。

值得知道的几点：

- 文本已经替你解码好，GBK、Big5 也认。压缩过的应答已经替你解压。
- `responseType: "json"` 时，正文不是 JSON 会让这次调用以 `BAD_RESPONSE` 失败，不管状态码是什么。你的服务器的错误页不是 JSON 的话，按文本取，先看 `status`，再 `JSON.parse`。
- 默认的 `User-Agent` 是 `Lyrimuse/<版本> (custom source)`。请求头可以自己设，`Host`、`Content-Length`、`Transfer-Encoding`、`Connection`、`Accept-Encoding`、`Proxy-*` 除外。
- 重定向最多跟 5 跳。跳到另一个主机或端口时，`Authorization` 和 `Cookie` 头不带过去。
- 没有 Cookie 罐。要用 cookie 就从 `headers.getSetCookie()` 读，下次自己放进 `Cookie` 头。

没拿到应答，或者请求根本没发出去时，Promise 会**失败**。错误上有数字的 `code`，通常还有 `reason` 或 `limit`：

- `-32803`：不允许。
- `-32804`：没拿到应答。
- `-32805`：被这个来源自己的冷却、额度或限速挡下，什么都没发。
- `-32802`：超出限额。
- `-32602`：参数不对（比如地址不是绝对的 http(s) 地址）。

每个原因什么时候出现见[拒绝原因总表](#拒绝原因总表)。

调用被取消时，错误叫 `AbortError`；整个查询超时了，叫 `TimeoutError`。

**要接住这些失败。** 从 `search` 或 `getLyrics` 里漏出去的错误算脚本出错，服务器没开不该是这个结果。只有 `-32805` 例外：它漏出去时，Lyrimuse 把这次查询记成被限流。两个示例脚本都把 `ctx.fetch` 包在一个小函数里处理这件事：

```js
async function request(ctx, url, query) {
  let res;
  try {
    res = await ctx.fetch(url, { query });
  } catch (e) {
    if (e && e.code === -32803) throw ctx.error("NEEDS_SETUP");
    if (e && e.code === -32804) throw ctx.error("UNAVAILABLE");
    if (e && e.code === -32805) throw ctx.error("SKIPPED");
    throw e;
  }
  if (res.status === 404) return null;
  if (res.status === 401 || res.status === 403) throw ctx.error("AUTH_FAILED");
  if (res.status === 429) {
    const retryAfter = Number(res.headers.get("retry-after"));
    throw ctx.error("RATE_LIMITED", retryAfter > 0 ? { retryAfter } : undefined);
  }
  if (res.status >= 500) throw ctx.error("UNAVAILABLE");
  if (res.status !== 200) throw ctx.error("BAD_RESPONSE");
  try {
    return JSON.parse(res.body);
  } catch (e) {
    throw ctx.error("BAD_RESPONSE");
  }
}
```

### `ctx.storage`

一个重启之后还在的键值存储，放会话令牌这类东西。每个来源 256 KB，键和值都算。值可以是任何能写成 JSON 的东西。

```js
async function sessionToken(ctx) {
  let token = await ctx.storage.get("token");
  if (token === undefined) {
    const res = await ctx.fetch(SERVER + "/api/session", { method: "POST", responseType: "json" });
    token = res.body.token;
    await ctx.storage.set("token", token, { ttlSecs: 3600 });
  }
  return token;
}
```

- `get(key)` 得到存的值；键不存在或已过期时是 `undefined`。
- `set(key, value, { ttlSecs })` 存进去，`ttlSecs` 可以不给。存了会超过 256 KB 时失败。
- `delete(key)` 得到这个键原来在不在。`keys()` 得到全部的键。
- 键是 1 到 256 字节的字符串。
- 更新脚本时存储保留，删除来源时一起删。`plugin-test` 测文件时存储只在内存里。

模块顶层的变量在两次调用之间也还在，但只在脚本的进程活着的时候：进程在第一次用到时启动，闲置十分钟、脚本更新、Lyrimuse 重启它时都会结束。调用可能交叠着跑，共用的东西要自己看好。

### 设置项

每个用户不一样的东西（服务器地址、访问令牌）不写在文件里。在 `settings` 里声明，由用户在 Lyrimuse 里填：添加脚本时会列出这些设置项，来源的详情里每项有一个输入框。

```js
"settings": [
  { "name": "server", "type": "text", "label": "Server address", "placeholder": "https://lyrics.example.com", "required": true },
  { "name": "token", "type": "secret", "label": "Access token", "description": "From your server's admin page" }
]
```

| 键 | 必填 | 说明 |
|---|---|---|
| `name` | 是 | 脚本读这一项用的名字：字母开头，后面是字母、数字、`-`、`_`，最多 32 个字符 |
| `type` | 是 | `"text"` 或 `"secret"`，见下 |
| `label` | 是 | 输入框的标题，1 到 60 个字符 |
| `description` | 否 | 标题下面的一行说明，最多 200 个字符 |
| `placeholder` | 否 | 输入框空着时的占位文字，最多 100 个字符 |
| `required` | 否 | 没有它来源就没法用时写 `true`。用户填之前，Lyrimuse 不调用脚本，来源上标「需要完成设置」 |

**`text`** 是脚本要读的值。`await ctx.settings.get("server")` 得到用户填的内容（最多 1024 字节，去掉首尾空白），没填是 `undefined`。值跟来源一起存在这台 Mac 上，是明文。

**`secret`** 是凭据。Lyrimuse 把值存进钥匙串，不交给脚本：对 `secret` 项，`ctx.settings.get` 永远是 `undefined`，`ctx.settings.has("token")` 告诉你它填没填。要把它发出去，就在请求头的值里写占位符 `{{secret:<名字>}}`，Lyrimuse 在请求发出去的那一步换成值：

```js
const headers = {};
if (await ctx.settings.has("token")) headers.Authorization = "Bearer {{secret:token}}";
const res = await ctx.fetch(server + "/api/search", { query, headers });
```

- 占位符只在请求头的值里有效。写在地址或正文里的请求会被拒绝（`-32803`，`secretPlacement`）。
- 只有发往 `hosts` 里的主机、并且走 https 或者发往这台 Mac、局域网主机的请求才会换上值。明文发往公网主机的请求会被拒绝（`secretInsecure`）。
- 名字要是清单里声明的 `secret` 项（`secretUnknown`），而且用户填过（`secretNotSet`）。`secretNotSet` 这个拒绝漏出 `search` 或 `getLyrics` 时，Lyrimuse 把这次查询记成 `NEEDS_SETUP`。
- 跟随重定向离开原来的源（协议、主机、端口有一样不同）时，带占位符的请求头不会带过去。
- 服务器的应答里原样带着这个值时，Lyrimuse 先把它换回占位符再交给脚本。不足 4 个字节的值不换。
- 一个凭据最多 1024 字节。`hosts` 里的每台主机都收得到它，所以只声明你信得过的主机。
- 上面几个原因什么时候出现、漏出去记成什么，汇总在[拒绝原因总表](#拒绝原因总表)。

改一个设置项会重启脚本的进程，模块级变量从头开始。更新脚本时设置项保留；新版本多声明了 `secret` 项时要重新确认。移除来源时，它的设置项和钥匙串里的条目一起删除。

### 读取文件夹

脚本打不开文件。歌词是用户这台 Mac 上的文件时，声明 `folder`：用户在 Lyrimuse 里选一个文件夹，Lyrimuse 替脚本列出、读取里面的歌词文件。

```js
"folder": { "description": "The folder with your .lrc files", "required": true }
```

| 键 | 必填 | 说明 |
|---|---|---|
| `description` | 否 | Lyrimuse 里文件夹那一项旁边的一行说明，最多 200 个字符 |
| `required` | 否 | 没有文件夹来源就没法用时写 `true`。用户选之前，Lyrimuse 不调用脚本，来源上标「需要完成设置」 |

写一个空对象 `"folder": {}` 就够。添加脚本时用户会看到它要一个文件夹，可以当场选，也可以之后在来源的详情里选。

```js
async search(query, ctx) {
  const { entries } = await ctx.folder.list();
  // entries: [{ name: "Paper Lanterns.lrc", size: 1482, modifiedMs: 1764489600000 }, …]
  const wanted = (query.cleanTitle + ".lrc").toLowerCase();
  const hit = entries.find((e) => e.name.split("/").pop().toLowerCase() === wanted);
  return hit ? [{ id: hit.name, title: query.title, artist: query.artist }] : [];
},

async getLyrics(item, ctx) {
  const text = await ctx.folder.read(item.id);
  if (text === null) throw ctx.error("NOT_FOUND");
  return /^\[\d+:\d+/m.test(text) ? { lines: text } : { plain: text };
},
```

- `ctx.folder.list()` 得到 `{ entries, truncated }`。
  - 只列扩展名是 `.lrc`、`.ttml`、`.txt` 的文件（不分大小写），范围是这个文件夹本身和往下两层子文件夹。隐藏的文件和文件夹（名字以 `.` 开头）、符号链接都跳过。
  - `name` 是相对所选文件夹的路径，用 `/` 分段；脚本不知道这个文件夹在哪。
  - 最多交 2000 条，还有更多时 `truncated` 是 `true`。
- `ctx.folder.read(name)` 得到文件的文本，没有这个文件是 `null`。`name` 用列出来的那个。Lyrimuse 替你解码：UTF-8、带字节序标记的 UTF-16、中日韩的老编码，到脚本手里都是普通字符串。
- 超过 2 MB 的文件会被拒绝（`-32802`，`fileBytes`）。名字不是列得出来的那类文件（比如带 `..`）会被拒绝（`-32803`，`nameNotAllowed`）。
- 一次调用里 `list` 和 `read` 合起来最多 32 个，之后的会被拒绝（`-32802`，`folderRequestsPerCall`）。列一次、挑出来，只读要交的那几个。两次调用之间的索引可以放在 `ctx.storage` 里，`modifiedMs` 和 `size` 看得出文件变没变。
- 用户还没选文件夹时请求被拒绝，原因是 `folderNotSet`；文件夹被移走、删掉、macOS 不让 Lyrimuse 读它，或者选的是 Lyrimuse 不接受的位置，原因是 `folderUnavailable`（都是 `-32803`）。
- 这两种拒绝漏出 `search` 或 `getLyrics` 时，Lyrimuse 把这次查询记成 `NEEDS_SETUP`，来源的详情里会提示文件夹要处理。原因码汇总在[拒绝原因总表](#拒绝原因总表)。
- 清单没声明 `folder` 时，两个方法都被拒绝，原因是 `folderNotDeclared`（`-32803`）。漏出去算脚本出错。

换一个文件夹会重启脚本的进程。更新脚本时文件夹保留；原来不要文件夹的脚本更新后要了，需要重新确认。Lyrimuse 不接受家目录本身、它上面的文件夹、磁盘的根，以及 Lyrimuse 自己的数据文件夹：选一个放歌词文件的文件夹。

脚本从文件夹里读到的内容，它也能发给 `hosts` 里的主机。所以添加脚本时会列出它要文件夹这件事。

## 全局对象

有的：

- `console`、`setTimeout` / `clearTimeout`
- `AbortController` / `AbortSignal`
- `URL` / `URLSearchParams`
- `TextEncoder`（UTF-8）和 `TextDecoder`（`utf-8`、`utf-16le`、`gbk`、`big5`）
- `atob` / `btoa`
- `crypto.getRandomValues`、`crypto.randomUUID`，以及 `crypto.subtle` 的 `digest`（SHA-1、SHA-256、SHA-384、SHA-512）、HMAC 的 `sign` / `verify`、AES-GCM / AES-CBC / AES-CTR 的 `encrypt` / `decrypt`（密钥按 `raw` 格式导入）

没有的：

- `require`、`process`、`Buffer`，以及任何读写文件、读环境变量、起子进程的办法
- 全局的 `fetch`、`XMLHttpRequest`：用 `ctx.fetch`
- `setInterval`、`queueMicrotask`、`structuredClone`、`Intl`、`WeakRef`、DOM
- ES 模块语法、异步生成器
- `ctx.secrets`：凭据的值不交给脚本，只能在请求头里写占位符，见[设置项](#设置项)
- 上面那份清单之外的加解密：不能生成、派生、导出密钥，没有非对称算法。脚本要用别的算法，得自己带实现

定时器只在调用期间有效。写在文件顶层的定时器不会触发，调用返回时还没到点的定时器会被取消，所以脚本没法在后台干活。

## 限额、超时与冷却

写在清单 `limits` 里的：

| 限额 | 默认 | 可以声明 | 管什么 |
|---|---|---|---|
| `fetchTop` | 3 | 1 到 5 | 每次搜索，Lyrimuse 给前几个条目取歌词 |
| `maxRequestsPerCall` | 8 | 1 到 16 | 一次 `search` 或 `getLyrics` 调用里的请求数。被拒掉的请求也算 |
| `maxResponseBytes` | 2 MB | 最高 16 MB | 单个应答解压之后的大小 |
| `ratePerSec` | 1 | 0.05 到 1 | 持续的请求速度。一口气最多能连发 5 个 |

前三项声明得比默认高时，添加脚本的时候会单独列出来。

固定的：

| 管什么 | 上限 |
|---|---|
| 一次查询（各次 `search` 调用加上随后的 `getLyrics` 调用） | 20 秒，等待的时间也算 |
| 一个请求 | 默认 6 秒，最长 10 秒 |
| 每次调用的 JavaScript 执行时间 | 1 秒。等请求、等定时器的时间不算 |
| 内存 | 约 200 MB。超了这次调用结束，脚本的状态清空 |
| 每个来源的后台请求 | 每小时 60 个。为正在播放的歌和用户自己发起的搜索发的请求不受这一条限制 |
| 服务器报的每日额度 | 剩到 100 个请求及以下时，只留给正在播放的歌和用户自己发起的搜索 |
| 每个来源同时进行的查询 | 2 个，其中 1 个留给正在播放的歌和用户自己发起的搜索 |
| 每个来源同时没做完的请求（`ctx.fetch`、`ctx.match`、`ctx.storage`、`ctx.settings`、`ctx.folder` 合计） | 64 个 |
| 一个请求跟随的重定向 | 5 跳 |
| 一次调用能交回的内容 | 50 个条目；每个文本字段 2 MB；总共 8 MB |
| 每次调用的定时器 | 256 个 |
| 每次调用的日志 | 100 行，每行 4096 字节。一秒里超过 20 行的丢掉 |

**冷却。** 来源什么时候暂停，暂停时怎样：

- 服务器回 429，或者回 503 并带 `Retry-After` 头时，这个来源暂停它说的那么久（没说就是 30 秒，最长 25 小时）。
- `RateLimit-*`、`X-RateLimit-*` 头说额度用完了也一样，暂停到重置的时刻。
- 连接接连失败、接连回 5xx 也会短暂暂停。
- 暂停期间 Lyrimuse 不调用这个来源，这时还发出的 `ctx.fetch` 会以 `-32805` 失败。
- `X-RateLimit-Remaining-Day` 说这一天只剩 100 个请求及以下时，后台请求（预取待播的歌、给曲库补歌词）会以 `-32805`（`budget`）失败，直到重置；为正在播放的歌、为用户自己发起的搜索发的请求照发。
- 一次搜索什么都没找到、它发的请求里又有吃到 429 或被挡下的，Lyrimuse 不再换下一种写法去问，这次查询记成 `RATE_LIMITED`。
- 冷却只落在引起它的那个来源头上。

不用自己等、自己重试。抛 `RATE_LIMITED`（见[错误](#错误)）就行，等待由 Lyrimuse 来做：为正在播放的歌或用户自己发起的搜索查询、要等的时间不超过 2 秒时，它会重试一次。

## 沙箱

每个来源跑在自己的进程里，外面套着一层什么都不许的 macOS 沙箱：不能读写文件，不能联网，不能起别的进程。脚本自己从不建立连接：`ctx.fetch` 把请求交给 Lyrimuse，Lyrimuse 对照 `hosts` 和各项限额核对之后再发出去。

所以脚本只能连它声明的主机，读不到你的文件和钥匙串：

- `secret` 设置项的值留在 Lyrimuse 这一边，脚本经手的只有占位符。
- 声明了 `folder` 的脚本同样打不开文件：由 Lyrimuse 读你选的那一个文件夹里的 `.lrc`、`.ttml`、`.txt` 文件，把文件名和文本交给脚本，脚本可以再把它们发给自己的主机。

它能拿到的是 [`query`](#query) 里的那些：

- 被问到的那首歌的歌名、歌手、专辑和时长
- Lyrimuse 知道时的 ISRC 和语种
- 界面语言和译文语言
- 它声明过、用户确认过的两类曲目 ID（[播放器报的](#曲目-id)和[其他来源找到的](#其他来源找到的-id)）

它把什么发给自己的主机，由脚本决定。

Lyrimuse 和这个进程之间的协议写在 [protocol.md](protocol.md)（英文）里。它写给想实现另一种脚本运行环境的人，写脚本用不到。

## 错误

要报告失败，就抛 `ctx.error(code)`：

```js
async getLyrics(item, ctx) {
  const res = await ctx.fetch(SERVER + "/api/get/" + encodeURIComponent(item.id));
  if (res.status === 404) throw ctx.error("NOT_FOUND");
  if (res.status === 401) throw ctx.error("AUTH_FAILED");
  if (res.status === 429) throw ctx.error("RATE_LIMITED", { retryAfter: 30 });
  if (res.status !== 200) throw ctx.error("UNAVAILABLE");
  const record = JSON.parse(res.body);
  return { lines: record.syncedLyrics || undefined, plain: record.plainLyrics || undefined };
}
```

| 代码 | 什么时候用 | Lyrimuse 怎么处理 |
|---|---|---|
| `NOT_FOUND` | 服务器答了，没有这首歌。`search` 返回 `[]` 是同一个意思 | 跟别的来源答「没有歌词」一样记下来；还有别的写法就再试 |
| `SKIPPED` | 脚本这一次决定不问 | 什么都不记，下次照常问它 |
| `RATE_LIMITED` | 服务器在限你的流。知道要等多久就带上 `{ retryAfter: 秒数 }` | 暂停这个来源，见[冷却](#限额超时与冷却) |
| `UNAVAILABLE` | 服务器连不上，或者回了 5xx | 不记。接连失败会让这个来源短暂暂停 |
| `AUTH_FAILED` | 服务器拒绝了你的凭据 | 显示给用户（见下） |
| `NEEDS_SETUP` | 脚本还没配置好，比如它要的设置项还空着 | 显示给用户（见下） |
| `BAD_RESPONSE` | 服务器回的东西解析不了 | 算脚本出错 |

抛了别的错误、用了表外的代码、交回来的结果形状不对、用完了 1 秒的执行时间、`ctx.fetch` 这类请求的失败没接住，都算**脚本出错**（`plugin-test` 里是 `PLUGIN_ERROR`）。

两种没接住的失败例外：`-32805` 记成 `RATE_LIMITED`；因为凭据没填、文件夹没选或打不开被拒的，记成 `NEEDS_SETUP`。每种失败漏出去记成什么见[拒绝原因总表](#拒绝原因总表)。

**接连出错会让来源被停用。**

- **什么会让它被停用**：10 分钟里有超过 5 次查询脚本出了错，或者连着两次内存超限。查一首歌时 Lyrimuse 可能调用脚本好几次，这几次里出的错只算一次。一次查询到 20 秒还没交出结果，也算一次出错。
- **哪些出错不计**：
  - 同一次查询里有请求没拿到应答、对方回了 5xx 或 429、或者被 `-32805` 挡下的，这次出错不计，所以服务器没开不会让来源被停用；执行时间用完、内存超限的那种出错照计。
  - 「测试」按钮、`plugin-test`、`plugin-validate` 里出的错也不计。
- **怎么恢复**：设置里会写明原因，要等用户把它再打开，或者装了脚本的更新才恢复。

**用户看到什么。** 一个来源没给出结果时，「搜索歌词…」窗口会在三种情况下显示原因：

| 结论 | 显示为 |
|---|---|
| `NEEDS_SETUP` | 「脚本尚未完成配置（地址或令牌），请按脚本说明填写」 |
| `AUTH_FAILED` | 「服务拒绝了脚本的凭据，请检查令牌或账号」 |
| `BAD_RESPONSE` 或脚本出错 | 「脚本运行出错，本次未能查询，可在「实验室 › 自定义歌词来源」中测试」 |

**「没有」的结论 Lyrimuse 会再核一遍。** 一次查询以没有歌词结束时（`[]`、`NOT_FOUND`、空的结果、`noLyrics`），Lyrimuse 会看脚本实际发出去的请求：

- 至少有一个得到了确实的应答（2xx、3xx、404 或 410）：照你说的记。
- 一个请求都没发：记成 `SKIPPED`。
- 没有确实的应答，而且见过 429，或者有请求被 `-32805` 挡下：记成 `RATE_LIMITED`。
- 其余（只有 5xx 或没发成的请求）：记成 `UNAVAILABLE`。

这样网络问题不会被记成「这首歌没有歌词」。发生这种纠正时，`plugin-test` 里的 `outcome.corrected` 是 `true`。

### 拒绝原因总表

`ctx.fetch`、`ctx.folder`、`ctx.storage`、`ctx.match` 的 Promise 失败时，错误上有数字的 `code`：

- `-32803`、`-32804`、`-32805` 的原因在 `reason` 里。`-32805` 另有 `retryAfterMs`（还要等多久）。
- `-32802` 超出的那一项在 `limit` 里。

最后一列是脚本没接住、让它漏出 `search` 或 `getLyrics` 时 Lyrimuse 把这次查询记成什么；脚本接住之后改抛 `ctx.error(…)` 的，照它抛的记。

| `reason` / `limit` | `code` | 什么时候出现 | 漏出去时记成 |
|---|---|---|---|
| `hostNotAllowed` | `-32803` | 请求地址的协议、主机、端口不在 `hosts` 里 | 脚本出错 |
| `addressNotAllowed` | `-32803` | 建立连接时，声明成公网的主机落到了本机或内网地址，或者反过来 | 脚本出错 |
| `forbiddenHeader` | `-32803` | 设了不许设的请求头：`Host`、`Content-Length`、`Transfer-Encoding`、`Connection`、`Accept-Encoding`、`Proxy-*` | 脚本出错 |
| `redirectNotAllowed` | `-32803` | 重定向的下一跳不在 `hosts` 里，或者不是合法的地址 | 脚本出错 |
| `secretPlacement` | `-32803` | `{{secret:…}}` 占位符写在了地址或正文里 | 脚本出错 |
| `secretInsecure` | `-32803` | 带占位符的请求要明文发往公网主机 | 脚本出错 |
| `secretUnknown` | `-32803` | 占位符里的名字不是清单声明的 `secret` 项，或者占位符写得不对 | 脚本出错 |
| `secretNotSet` | `-32803` | 占位符指的凭据用户还没填，或者从钥匙串里读不出来 | `NEEDS_SETUP` |
| `folderNotDeclared` | `-32803` | `ctx.folder`：清单没声明 `folder` | 脚本出错 |
| `folderNotSet` | `-32803` | `ctx.folder`：清单声明了 `folder`，用户还没选文件夹 | `NEEDS_SETUP` |
| `folderUnavailable` | `-32803` | `ctx.folder`：选的文件夹打不开（被移走、删掉、macOS 不让读），或者是 Lyrimuse 不接受的位置 | `NEEDS_SETUP` |
| `nameNotAllowed` | `-32803` | `ctx.folder.read`：名字不是这个文件夹里列得出来的那类文件 | 脚本出错 |
| `network` | `-32804` | 连不上，或者连接中途断了 | 脚本出错 |
| `timeout` | `-32804` | 这个请求自己的时限（`timeoutMs`）到了 | 脚本出错 |
| `tooManyRedirects` | `-32804` | 跟随重定向超过 5 跳 | 脚本出错 |
| `cooldown` | `-32805` | 这个来源正在冷却 | `RATE_LIMITED` |
| `budget` | `-32805` | 后台请求的小时额度用完了，或者服务器报的每日额度只剩留给前台的那些 | `RATE_LIMITED` |
| `rate` | `-32805` | 请求发得比 `ratePerSec` 快，轮到它要等到这次查询的时限之后 | `RATE_LIMITED` |
| `requestsPerCall` | `-32802` | 这次调用里的 `ctx.fetch` 超过了 `maxRequestsPerCall` | 脚本出错 |
| `responseBytes` | `-32802` | 应答解压之后超过了 `maxResponseBytes` | 脚本出错 |
| `folderRequestsPerCall` | `-32802` | 这次调用里的 `ctx.folder.list` 和 `read` 合起来超过了 32 个 | 脚本出错 |
| `fileBytes` | `-32802` | `ctx.folder.read`：文件超过 2 MB | 脚本出错 |
| `storageQuota` | `-32802` | `ctx.storage.set`：存进去会超过 256 KB | 脚本出错 |
| `inFlightHostRequests` | `-32802` | 这个来源同时没做完的请求超过了 64 个 | 脚本出错 |
| `lineBytes` | `-32802` | 应答太大，放不进 Lyrimuse 交给脚本进程的一条消息 | 脚本出错 |
| 无 | `-32602` | 参数不对：地址不是绝对的 http(s) 地址或带着用户名密码，请求头、`method`、存储的键、`ttlSecs` 不合规 | 脚本出错 |
| 无 | `-32603` | Lyrimuse 自己这一头出了错，比如存储写不进去 | 脚本出错 |
| 无 | `-32601` | 这一版 Lyrimuse 不提供被调用的能力 | 脚本出错 |
| 无 | `-32800` | 这次调用被取消了。错误的 `name` 是 `AbortError` | 这次查询按取消结束，不算出错 |
| 无 | `-32801` | 整个查询到了时限。错误的 `name` 是 `TimeoutError` | `TIMEOUT` |

- 记成脚本出错或 `TIMEOUT` 的，计不计入上面说的停用，看同一次查询里有没有请求没问成。`-32804` 的三种本身就是没问成，所以不计。
- 有几种超限不会以失败的 Promise 交给脚本，这次调用直接结束，算脚本出错：执行时间用完、内存超限、交回的内容超过 8 MB。

## 调试

**`plugin-validate <文件>`** 核对清单，并在沙箱里、不给网络地把脚本加载一次。加 `--no-load` 只核对清单。清单带 `publicKey` 的脚本还会核对签名，结果在报告的 `signature` 里。`updateURL` 的主机不在 `hosts` 里、而是脚本的下载地址所在的主机时，加 `--source-url <下载地址>`，否则这一项通不过。

**`plugin-test <文件> --title … [--artist …] [--album …] [--duration <秒>] [--isrc <编码>] [--external-id <键>=<ID>] [--peer-id <键>=<ID>] [--setting <名字>=<值>] [--secret <名字>=<环境变量名>] [--folder <路径>]`** 真的查一次，真的发请求，跟 Lyrimuse 平时做的完全一样，但不会写进你的歌词。报告里：

- `outcome.status`：`FOUND`、`INSTRUMENTAL`、`NO_LYRICS`、`NOT_FOUND`、上面那些错误代码之一、`PLUGIN_ERROR`（脚本出错）、`TIMEOUT` 或 `CANCELLED`。
- `searches`：每一次 `search` 调用，它拿到的检索词，它返回的每个条目，条目有没有通过核对（`accepted`），没通过时的 `reason`。
- `requests`：每一个 `ctx.fetch`，它的地址、状态码和错误。
- `logs`：脚本写的日志。
- `picked` 和 `lyrics`：挑中的条目，它有哪几类歌词，以及开头几行。

设置项、凭据和文件夹用参数给：

- `--setting` 给一个 `text` 设置项。
- `--secret` 给的是放着凭据的环境变量的名字，值不出现在命令行上：`TOKEN=… "$ENGINE" plugin-test self-hosted.js --secret token=TOKEN --title …`。
- `--folder` 给声明了 `folder` 的脚本指定文件夹。
- 给的不是文件、而是已添加的来源的 `id` 时，用的是在 Lyrimuse 里填的设置项和选的文件夹，这几个参数盖在上面。

**`plugin-test <文件> --batch <曲目.jsonl>`** 拿很多首歌挨个问一遍，打出合计：找到几首，其余是为什么没找到，一共发了多少请求。

- 文件每行一个 JSON 对象，比如 `{"title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "durationSecs": 214}`，只有 `title` 必填，还可以写 `album`、`isrc`、`externalIds`、`peerIds`。
- 一个文件最多 5000 首。
- 有一行写错整批都不跑，报出是哪一行。
- 来源进了冷却时，这一批会提前停下。

**`plugin-sign --new-key <密钥文件>`** 生成一把签名密钥，**`plugin-sign --key <密钥文件> [--out <文件>] <文件>`** 用它给脚本签名。见[给更新签名](#给更新签名)。

这几个命令的退出码：`0` 核对通过、查询跑完了（结果看 `outcome.status`）或者签好了；`1` 脚本的问题，比如清单不合规、语法错误、签名对不上；`2` 工具这一头的问题，比如参数写错、文件读不了。

**在 App 里**，来源的详情里有「测试」按钮，跑的是同一次查询，显示结论、各个条目、开头几行歌词、脚本的日志和请求。

报告里有脚本请求的完整地址和它写的全部日志。脚本要是把令牌拼在地址里，分享报告或截图之前先遮住。`secret` 设置项只会以占位符的样子出现。

## 发布与更新

脚本写好之后怎么交到别人手里，之后怎么更新。只给自己用的脚本可以跳过这一节。一台 Mac 上最多同时启用 10 个来源。

### 从地址添加

放在某个 `https://` 地址上的脚本不用先存到本机：点「粘贴地址…」（已经有来源时在「添加…」里），填上地址。Lyrimuse 把文件下载下来，显示跟选文件时同样的确认内容。下载只发一个请求、不带 Cookie，文件最大 512 KB，应答必须是 200，跳转只跟留在同一主机、同一端口上的 https 地址。

脚本放在 GitHub 上时，填原始文件的地址 `https://raw.githubusercontent.com/<作者>/<仓库>/<分支>/<路径>.js`。`github.com` 上查看文件的页面（地址里带 `/blob/`）是网页，添加不了；`github.com/<作者>/<仓库>/raw/…` 和 Releases 附件的下载地址都会跳转到别的主机，Lyrimuse 不跟。地址里写分支名，作者推送新版本后，「检查更新」和每天的自动检查都能发现，但 GitHub 会把这个地址的内容缓存约 5 分钟，刚推送的几分钟里可能还取到旧版本；写成提交号，内容就固定在那一版，不会再有更新。

### 更新

列表里每个来源行尾的「⋯」和右键菜单里是同样几项：「详情…」「检查更新」（已经查到新版本时写「更新…」）「在访达中显示」「删除…」。详情面板底部的「⋯」也是这几项，只是没有「详情…」。

- **换文件。** 再点一次「添加…」，选新文件或粘贴地址：`id` 相同的文件会替换旧的。走这条路每次都要重新勾选确认项。
- **检查更新。** 从地址添加的来源，或者清单里写了 `updateURL` 的来源，「⋯」菜单里还有「检查更新」：Lyrimuse 重新下载一次脚本，内容变了就先显示新旧版本和校验值，由你决定换不换。
  - 检查的地址是清单的 `updateURL`，你点「检查更新」时和每天的自动检查都用它。不写的话，从地址添加的来源按那个地址检查，从文件添加的来源没有「检查更新」。
  - 走这条路，只有新版本要的比你确认过的多时才要重新勾选确认：主机变多、歌词类型变多、限额调高、`rounds` 从 `"onDemand"` 改成 `"all"`、`externalIds` 变多、`peerIds` 变多、多了 `secret` 设置项、原来不要文件夹现在要了。
  - 更新地址上的脚本 `id` 跟这个来源不一样时不更新。
- 脚本存的数据、它的开关、填好的设置项、选好的文件夹和它取到的歌词都不受更新影响。

### 自动检查更新

Lyrimuse 也会自己检查更新：「自定义歌词来源」页的「自动检查更新」开着时（默认开着），每个有更新地址、启用着或被自动停用的来源（更新可能正是修它的）每天最多查一次，手动点的「检查更新」也算一次。

- 发的请求跟「检查更新」是同一个。
- 那个地址上的脚本变了，Lyrimuse 只核对它的清单和签名、不运行它，然后在列表里给这个来源标上「有新版本」。在你打开更新面板、点「立即更新」之前，什么都不会被替换。
- 没查成的那一次要到第二天才会再查；来源的详情里看得到上次检查的时间和结果。
- 不想要自动检查，就关掉「自动检查更新」，「检查更新」照常能用。

脚本还可以签名，让更新只在出自同一个作者时才被接受，见下一小节。

### 给更新签名

签名是可选的。它让用你脚本的人知道一次更新确实出自你：来源带着公钥添加之后，Lyrimuse 只会把它换成用同一把密钥签名的脚本，不管新版本是怎么来的（「检查更新」、自动检查，还是用「添加…」选的文件）。

**规则**

- 清单的 `publicKey` 写你的公钥：Ed25519 公钥的 32 个原始字节，标准 base64（44 个字符）。
- 文件的最后一行是签名：`// @lyrimuse-signature ed25519:<签名>`，`<签名>` 是 64 字节 Ed25519 签名的标准 base64（88 个字符）。被签名的是这一行之前的全部字节，包括它前面那个换行。这一行要顶格写，后面最多跟一个换行，不能再有别的内容。
- 声明了 `publicKey` 的脚本必须带着对得上的签名才能添加。`plugin-validate` 的报告里是 `"signature": "valid"`；没有签名或签名不对是错误（`signature_missing`、`signature_invalid`）。没有 `publicKey` 的脚本带着签名行时只给一条 `signature_unused` 警告，签名不验。
- 第一次添加来源时 Lyrimuse 记下这把公钥。之后的每个版本：

| 新版本 | Lyrimuse 怎么办 |
|---|---|
| `publicKey` 没变，签名对得上 | 可以更新 |
| 没有签名，或签名对不上 | 拒绝 |
| 换了 `publicKey` | 拒绝，哪怕签名跟新公钥对得上 |
| 去掉了 `publicKey` | 拒绝 |
| 原来没有 `publicKey`，这一版加上了 | 签名对得上就可以更新，从这一版起记下公钥 |

- 没有 `publicKey` 的来源跟以前一样：更新时显示新旧校验值，由用户决定换不换。
- 已经装上的来源换不了公钥。私钥丢了或者必须更换时，用你脚本的人只能删除这个来源再重新添加，请在发布脚本的地方写明。私钥不要放进托管脚本的仓库。
- 来源的详情里有「签名」一行：「已签名」和公钥指纹的前 16 位，或者「未签名」。指纹是 32 个公钥字节的 SHA-256；`plugin-sign` 和 `plugin-validate` 会打出完整的指纹，你可以把它公布出来供用户比对。

**用 `plugin-sign` 签名。** 它随 Lyrimuse 一起安装。

```sh
ENGINE=/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine

# 1. 只做一次：生成密钥。这个文件是你的私钥，报告里有公钥。
"$ENGINE" plugin-sign --new-key my-source.key

# 2. 把报告里的公钥写进清单：   "publicKey": "…"

# 3. 签名。放在最后做：文件每改一次（包括改版本号）都要重新签。
"$ENGINE" plugin-sign --key my-source.key my-source.js

# 4. 核对。
"$ENGINE" plugin-validate my-source.js
```

第 1 步打出要写进清单的公钥：

```json
{
  "ok": true,
  "publicKey": "pcnkUCdbMzOUpb8ezGx1AOqykHh3nX+5djG2eXVi/h4=",
  "fingerprint": "21c8aecc93dc3e3fb2d5b7a5b8cc56ad8a9a0bfdeb1c3514a417f5e7986989f5",
  "file": "my-source.key",
  "errors": []
}
```

第 1 步不会覆盖已有的同名文件。第 3 步把签名写回脚本文件（加 `--out <文件>` 就把签好的那份写到别处），文件里已有的签名行会被换掉。清单的 `publicKey` 不是这把密钥的公钥时它不签，报错里给出该贴进清单的那一行。第 4 步的报告里是 `"signature": "valid"`，文件的结尾是这样（[清单](#清单)一节那个全字段的例子就是用这把密钥签的）：

```js
// @lyrimuse-signature ed25519:2WbK+2qRxBeqQv0ud9ZsIZ0Bv4dxfnBRP0RYdRp03k43Go4XbxxIgGK+7aUB81Or3eCmuAKl4T4yXMOBYWifCA==
```

**用 OpenSSL 签名。** 需要 OpenSSL 3.0 或更高版本；macOS 自带的 `openssl` 是 LibreSSL，生成不了 Ed25519 密钥。

```sh
# 只做一次：生成密钥，算出 "publicKey" 的值。
openssl genpkey -algorithm ed25519 -out my-source.key
openssl pkey -in my-source.key -pubout -outform DER | tail -c 32 | base64

# 把 "publicKey" 写进清单之后。文件要以换行结尾，而且还没有签名行。
SIG=$(openssl pkeyutl -sign -inkey my-source.key -rawin -in my-source.js | base64 | tr -d '\n')
printf '// @lyrimuse-signature ed25519:%s\n' "$SIG" >> my-source.js
```

两种工具用的是同一种密钥文件（PEM 格式的 PKCS #8）；同一把密钥对同样的字节签出的 Ed25519 签名总是同一个，所以两种工具签出来的是同一行。

**哪些情况会让签名失效**：签名之后又改了文件；文件到用户手里之前字节被改过，比如某个工具或 Git 设置转换了换行符。发布时让签好的文件逐字节原样提供。

## 常见问题

**请求被拒绝，原因是 `hostNotAllowed`，可服务器就在本机。** `localhost` 和 `127.0.0.1` 是两个主机。`hosts` 里和请求的地址里要用同一种写法，见[主机](#主机)。

**清单没过，错误是 `hosts_private_port`。** 本机和局域网的主机必须写端口，比如 `"http://127.0.0.1:8765"`、`"https://nas.local:8443"`，见[主机](#主机)。

**`search` 返回了条目，`plugin-test` 的 `searches` 里却少了几条。** 条目的 `id` 必须是字符串，写成数字的整条被丢掉。写成 `String(record.id)`，见[条目](#条目)。

**交了 `lines`，结论却是没有歌词。** `lines` 至少要有三行带时间才算同步歌词，见[歌词结果](#歌词结果)。

**`plugin-validate` 报 `SYNTAX_ERROR`。** 脚本要用 CommonJS 写法（`module.exports`），`export default` 这类 ES 模块语法是语法错误，见[脚本长什么样](#脚本长什么样)。

**服务器没开，结论却是 `PLUGIN_ERROR`。** `ctx.fetch` 的失败没有接住。把它包起来，没拿到应答时抛 `ctx.error("UNAVAILABLE")`，见 [`ctx.fetch`](#ctxfetchurl-init) 末尾的 `request` 函数。

**服务器回了错误页，结论是 `BAD_RESPONSE`。** `responseType: "json"` 遇到不是 JSON 的正文就失败，不管状态码是什么。按文本取，先看 `status`，再 `JSON.parse`，见 [`ctx.fetch`](#ctxfetchurl-init)。

**`pageURL` 或 `coverURL` 没有生效。** 地址必须是 `https`，主机要列在 `hosts` 里，脚本从不请求它也要列，见[歌词结果](#歌词结果)。

**写在文件顶层的定时器没有触发。** 定时器只在调用期间有效，调用返回时还没到点的会被取消，见[全局对象](#全局对象)。

**签名之后 `plugin-validate` 报 `signature_invalid`。** 签名之后文件又变过：改了内容或版本号，或者换行符被某个工具转换了。每次改完重新签，发布时让文件逐字节原样提供，见[给更新签名](#给更新签名)。

## 类型声明

[`lyrimuse-plugin.d.ts`](lyrimuse-plugin.d.ts)（注释为英文）用 TypeScript 声明了脚本接口：清单、`query`、条目、歌词结果、`ctx` 的全部成员和错误类型。想在编辑器里得到补全和检查，把这个文件拷到脚本旁边，给两个函数加上标注：

```js
// @ts-check
module.exports = {
  lyrics: {
    /** @type {import("./lyrimuse-plugin").Search} */
    async search(q, ctx) {
      return [];
    },
    /** @type {import("./lyrimuse-plugin").GetLyrics} */
    async getLyrics(item, ctx) {
      return {};
    },
  },
};
```

- 这几行都是注释，不改变脚本的行为。`// @ts-check` 写在清单注释下面，清单注释必须是文件里的第一样东西。
- 接收 `ctx` 的辅助函数可以写 `/** @param {import("./lyrimuse-plugin").Context} ctx */`。
- 两个示例脚本都是这样标注的。在命令行里检查脚本：`tsc --noEmit --allowJs --checkJs --target es2020 my-script.js`。

## 实验期说明

- 这个功能在「实验室」里，添加来源之前不会运行任何脚本。这份说明讲的接口是 `0.1` 版。
- 脚本必须一字不差地声明 `"apiVersion": "0.1"`。接口变了，版本号跟着变，按旧版本写的脚本在更新之前不再加载。它们不会被删掉，取到的歌词也都留着。
- 下面的表按接口版本记改动：版本号变一次，加一行。`0.1` 是第一版，它定稿之前的调整不单列。

| 版本 | 改动 |
|---|---|
| `0.1` | 第一个实验版本 |
