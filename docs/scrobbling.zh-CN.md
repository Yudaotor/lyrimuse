# Lyrimuse 往 Last.fm 和 ListenBrainz 打卡（scrobble）的规则

*[English](scrobbling.md) · **简体中文** · [日本語](scrobbling.ja.md) · [한국어](scrobbling.ko.md) · [Español](scrobbling.es.md) · [Français](scrobbling.fr.md) · [Deutsch](scrobbling.de.md) · [Italiano](scrobbling.it.md) · [Português (Brasil)](scrobbling.pt-BR.md) · [Tiếng Việt](scrobbling.vi.md) · [Русский](scrobbling.ru.md) · [Українська](scrobbling.uk.md) · [ไทย](scrobbling.th.md) · [Türkçe](scrobbling.tr.md) · [हिन्दी](scrobbling.hi.md)*

Lyrimuse 可以把播放提交到 Last.fm、ListenBrainz，或者两边都交。一次播放算不算数，两边都按 §1 的规则判，
用的是同一份读到的播放状态。Scrobble 时机、短曲目开关、播放器名单和匹配模式，两边各有一份。§2、§4、§5
只讲 Last.fm，§7 讲 ListenBrainz。

## 1. 什么时候算一次收听

同时满足这几条才提交：

| 判据 | 取值 |
|---|---|
| 播够时长 | 曲长的一半，上限 240 秒；曲长未知则固定 240 秒。两边都可以各自调得更严，见 §1b |
| 曲子够长 | `≥ 30 秒`（时长未知也放行）。可以关掉，见 §1a |
| 不是广告 | 会识别并跳过 Spotify 的广告时段 |

每 5 秒采样一次，播放时长按墙钟累加，所以暂停就停止计数、拖进度条也不会灌水。如果两次采样
之间隔了 60 秒以上——机器睡了，或者采集器重启了——这一段间隔会被直接丢弃，不计入。

这套阈值对齐 [Last.fm 官方打卡规范](https://www.last.fm/api/scrobbling)。

### 1a. 短于 30 秒的曲目

设置 → Last.fm → *规则* → **Scrobble 短于 30 秒的曲目**（`scrobble_short_tracks`，默认**关**）。
Last.fm 的规则 *"The track must be longer than 30 seconds"* 是给客户端的——服务端不拒收短曲目、也没有
「太短」这一个 ignore 码——但所有主流 scrobbler 都照做，所以 Lyrimuse 默认也照做。打开后，短曲目只要
过了「听过一半」这条就记一次（20 秒的歌要听满 10 秒）。这个开关只管 Last.fm。ListenBrainz 有自己的
**提交短于 30 秒的曲目**（§7b），默认同样是关。

### 1b. Scrobble 时机

设置 → Last.fm → *规则* → **Scrobble 时机**（`lastfm_scrobble_point`，默认 **50%**）。决定一次收听
要听到哪里才记到 Last.fm：

| 档位 | 值 | 什么时候记 |
|---|---|---|
| **50%**（默认） | `50` | 上面那条官方规则：曲长一半，最多 4 分钟 |
| 75% / 90% | `75` / `90` | 听满曲长的 75% / 90%——纯按已播时长算，不套 4 分钟上限 |
| 曲终 | `end` | 一直放到结尾；中途切歌不算 |

官方规则是下限，所以没有低于 50% 的档。这个设置只管 Last.fm：ListenBrainz 有自己的**提交时机**，档位相同
（§7b）；网页中继始终在 50% 那一刻提交。没到点就切歌的，那一边什么都不会收到——这正是这个设置该起的作用，
不是丢了一条。曲长未知的曲目按默认规则。

「曲终」按换曲时最近一次观察到的播放位置判定：离曲尾不到 12 秒（短曲目按曲长的 10%）就算放完，所以播放器的
淡入淡出、无缝切歌不会让这条记不上。

## 2. 发给 Last.fm 的字段

`track.scrobble` 是往历史里写永久记录的；`track.updateNowPlaying` 只点亮"正在听"，不存任何东西。

| 字段 | `track.scrobble` | `track.updateNowPlaying` |
|---|---|---|
| `artist` | ✅ | ✅ |
| `track` | ✅ | ✅ |
| `timestamp` | ✅ | — |
| `album` | 非空才发 | 非空才发 |
| `duration` | 拿得到才发 | 拿得到才发 |

到 Last.fm 的就这些。他们的接口在一次 scrobble 里还接受 `mbid`、`albumArtist`、`trackNumber`、
`chosenByUser`、`streamId`、`context`，我们一个都不发。

## 3. 不做改写的部分

两边的「原始」档，歌手名、歌名、专辑名都按播放器报的原样提交。（两边的「智能」「自定义」档都会改名字，见 §4 和 §7c。）
唯一经过的处理是**不可见字符清洗**：不换行空格和全角空格换成普通空格、删掉零宽字符和 BOM、
连续空白折成一个、去掉首尾空白。不洗的话，一个肉眼看不见的不换行空格会在 Last.fm 上建出一个
独立的艺人实体。

任何**看得见**的内容都不动——不动大小写、不做繁简转换、不剥括号副题、不拆合唱串。`PRINCE`
还是 `PRINCE`，`無所謂` 还是 `無所謂`，`一口 (The Day You Left Me)` 的副题原样保留。

老机器默认「原始」、智能档只认编目里已收录的条目（§4），依据是：

- Lyrimuse 以前就是这么做的。对一份约 2500 首的真实曲库做审计，查出约 200 条艺人名被改写，
  其中包括 `USA for Africa` → `Xtc Planet`、`LBI利比` → `Safehse`。而已经写进 Last.fm 公共
  艺人页的打卡记录事后改不回来：他们的纠错库已经冻结。
- Last.fm 的打卡指南里这句话出现了两次：*"Do not use the corrections returned by the now
  playing service as input for the scrobble request, unless they have been explicitly approved by
  the user."*（除非用户明确批准，否则不要把 now playing 接口返回的纠正结果用作打卡请求的输入。）
  他们自家的 `autocorrect` 开关也已
  [标注为遗留功能](https://support.last.fm/t/scrobbles-of-japanese-artists-getting-separated-by-romanization-of-their-name/119906)。
- 调研过的九个开源 scrobbler（Web Scrobbler、Pano Scrobbler、Navidrome、Maloja、rescrobbled、
  mpdscribble、mpdas、Koito、multi-scrobbler），没有一个默认拿外部查询去改写艺人名。

## 4. 匹配模式

这一节讲 Last.fm。ListenBrainz 用同样的档位、同一套编目匹配，发出去的写法一样，见 §7c。
设置 → Last.fm → *规则* → **匹配模式**
（`~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-features.json` 里的 `lastfm_match_mode`）：

| 档位 | 值 | 效果 |
|---|---|---|
| **智能**（全新装机默认） | `smart` | 到 Last.fm 编目里找这首歌对应的条目，歌手和曲名都按那条发（见下） |
| 自定义 | `custom` | 自己选改哪些部分，见下表 |
| **原始**（老机器默认） | `raw` | 原样发播放器报的标签，一个字都不动，不联网 |

选了**自定义**才多出两行，歌名、歌手各一行：

| 行 | 选项 | 效果 |
|---|---|---|
| **歌名** | 匹配条目 | 曲名换成编目条目的写法，专辑名去掉「 - Single」「 - EP」（`lastfm_match_track`） |
| | 原始 | 曲名原样发 |
| **歌手** | 匹配条目 | 歌手换成编目条目的写法（`lastfm_match_artist`） |
| | 仅第一位 | 合唱串截成第一位歌手（`Khalil Fong & Fiona Sit` → `Khalil Fong`）——纯字符串处理，不联网（`lastfm_match_first_artist_only`） |
| | 原始 | 歌手原样发 |

两行里只有一行选「匹配条目」时，**另一个字段必须与原样一致才会采纳候选**——否则会拼出一个编目里根本
不存在的组合，又落回只有你一个听众的影子条目。

「仅第一位」跟「匹配条目」不同：它**只在没匹配到编目条目时才生效**。匹配到的写法已经是
编目认的那一条，再截一刀就把它变成一个不存在的条目——`Hall & Oates / Maneater`（80 万听众）
会被截成 `Hall`。所以歌名「原始」、歌手「仅第一位」跟旧版的「只发第一位」逐字等价，照旧不联网。

老机器默认「原始」，因为无条件截断不可逆——截了，Fiona Sit（薛凯琪）就从你的历史里消失了。
Navidrome 同名的开关（`Lastfm.ScrobbleFirstArtistOnly`）默认同样是关。

切分是保守的：`/` 跟 `,`、`&` 分档处理，所以 `K/DA`、`AC/DC` 不会被切成 `K` 和 `AC`。

### 智能档

播放器报的标签和 Last.fm 编目里的写法经常不是同一套字，原样提交就落进一个「影子」条目——没有
MBID、没有专辑、时长 0、听众只有你一个。实测陶喆《那个女孩》：播放器报的
`陶喆, 卢广仲 / 那个女孩` 在 Last.fm 上查无此条，简体的 `陶喆 / 那个女孩` 只有 126 个听众，而这
首歌真正的条目是繁体的 **`陶喆 / 那個女孩`：889 个听众、4580 次播放、有编目时长**。Last.fm 自家的
`autocorrect` 帮不上——它不做繁简映射。

智能档因此在上送前先查一次编目：

1. 按原样查一次 `track.getInfo`。**有 MBID** → 一个字都不动，永久沿用。MBID 是编目正规身份最硬的
   信号，Hall & Oates 这类正规合体署名靠这一步保住，不会被「听众更多」挪到单人页去。
2. 否则收集候选——**只**有三处来源：原样、第一位歌手、以及**该歌手在编目里曲名对得上的条目**
   （`artist.getTopTracks`，本身就按听众降序）。
3. 在已被编目收录的候选（有 MBID、或听众 ≥ 500、或有编目时长——影子条目三样都没有）里取听众
   最多的一条，复核时长后按它的歌手 + 曲名提交，永久沿用。一条够格的都没有 → 原样发，90 天后再查。

它**不**用 `track.search`：那个按字面串搜，既找不到繁体那条，又会把 `张泽熙 / 那个女孩` 这种同名
不同歌带进来。曲名只折「同一份录音的写法差异」——繁简、异体字、变音符号、客串署名（`(feat. X)`）、
再版标记（`(Remastered 2014)` / `(Bonus Track)`）；**Live、Remix、伴奏、钢琴版这类真版本标记一律
保留**，它们是另一份录音。选中的条目还要过时长闸（两边都有时长且差超过 8 秒就不认）。

对 240 首真实曲目实测：改写 33 首、原样 162 首、判不了 45 首。改写的例子：

| 播放器报的 | 发出去的 | 听众 |
|---|---|---|
| `周杰倫 / 手写的从前` | `周杰倫 / 手寫的從前` | 100 → 4,515 |
| `Wang Leehom / 奇遇的起点` | `王力宏 / 奇遇的起點` | 1 → 144 |
| `SZA & Phoebe Bridgers / Ghost in the Machine` | `SZA / Ghost in the Machine (feat. Phoebe Bridgers)` | 175 → 856,376 |
| `PRINCE / Walk Don't Walk (2023 Remaster)` | `Prince / Walk Don't Walk` | 231 → 16,178 |

查询失败（网络、限流、应答不对、曲目表拉不动）一律原样发、不写缓存，一次抽风不会变成永久决定。
判定结果连同依据存在 `~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-lastfm-catalog.json`，删掉这个文件就全部重判。

旧的键仍然会读、但不再写，迁移后行为逐字不变：`lastfm_scrobble_artist_mode` 的
`smart`→智能、`all`→原始、`first`→自定义、歌名「原始」、歌手「仅第一位」；更早的布尔开关
`lastfm_scrobble_first_artist_only=true` 等同于 `first`。

## 5. Last.fm 打卡失败了怎么办

失败会分类处理，因为正确的应对方式本来就不同。下表里的"留痕"指写进本地日志，之后可以靠
**回填**补上——回填要点「最近播放」下面「N 首待补交」旁的「补交」手动发起，不会自动跑。

| 发生了什么 | 我们怎么做 |
|---|---|
| 能证明请求根本没离开你的电脑（DNS、连接失败） | 留痕，回填可以补 |
| 服务端拒了，但那个理由意味着它**确定没落库**（凭据失效、限流） | 留痕，回填可以补 |
| 发出去了，但结果未知（超时、连接中断、语义不明的服务端错误） | 留痕，但回填**绝不**自动重试它 |
| 服务端收到了曲目、拒绝的是内容本身 | 不留痕，把服务端给的真实原因暴露出来 |

第三行单列，是因为超时也可能意味着 Last.fm 其实已经存下了这次播放、只是回执丢了。重试会造出
一条得手动删掉的重复记录，所以结果不明的失败一律不自动重试。

回填只往回够 **13 天**。一次播放只要尝试过提交，实时路径就永远不会再发它：标记"已尝试"发生在
请求**发出之前**、而不是成功之后，所以请求中途崩溃也造不出第二次提交。

## 6. 归并发生在哪一层

Last.fm 收到的是播放器报的内容，所以曲库里同一个人被报成 `Khalil Fong` 和 `方大同` 两种写法时，
Last.fm 上就会显示两个艺人。

**在 Lyrimuse 里面**，播放次数、榜单、"第 N 次听"这些数字是合并的——靠繁简折叠、罗马字艺名
别名、剥掉 `(Remastered 2014)`、`(feat. …)`、`(Explicit)` 这类目录学噪音，以及按歌手分层的
别名表。归并放在本地而不是放在提交前，是因为本地归并错了刷新一次就好，而打卡打错了是在一个
公开页面上留下一处改不回来的编辑。

## 7. ListenBrainz

设置 → 关联平台 → ListenBrainz。粘贴 ListenBrainz 的用户 Token 来连接，Lyrimuse 先拿它去 ListenBrainz
校验，通过了才保存。一次播放算不算数按 §1。下面这些设置只管 ListenBrainz，改了不影响 Last.fm。

### 7a. 发出去的字段

放完的一次播放按 `single` 提交，带 `listened_at` 时刻；`playing_now` 只点亮个人页上的"正在播放"，
不存任何东西。

| 字段 | 什么时候发 |
|---|---|
| `artist_name`、`track_name` | 总是 |
| `release_name` | 播放器报了专辑，或者在 Apple Music 目录里查到了专辑 |
| `duration_ms` | 拿得到才发 |
| `media_player`、`submission_client`、`submission_client_version`、`source` | 总是；`source` 是 `mac`，从 iPhone 转来的是 `iphone` |
| `isrc` | 播放器报了 ISRC，或者 ISRC 核对过 |
| `recording_mbid` | 这个 ISRC 在 MusicBrainz 里只对上一条录音时；或者「智能」「自定义」档查到了录音（§7c） |
| `artist_mbids`、`release_mbid` | 「智能」「自定义」档查到时（§7c） |
| `spotify_id`、`origin_url`、`music_service` | 只在这次是在 Spotify 上放的时候（客户端或网页版） |
| `lyrics`、`lyrics_tr`、`lyrics_roma`、`lyrics_yrc` | 有缓存时：歌词原文、翻译、罗马音、逐字时间轴。一条收听最多 10 KB，超了就从这串的末尾往前丢，直到放得下 |
| `cover_url`、`accent_color`、各平台歌曲链接（`apple_music_url`、`spotify_url` 等）、`cover_source`、`lyrics_source` | 拿得到才发。自定义歌词来源给的封面不发，自定义来源的名字只写 `plugin` |
| `progress_ms`、`progress_ts`、`playback_rate` | 播放位置，给实时进度条用 |

### 7b. 规则

都在 ListenBrainz 页：第一个开关在页面顶部账号下面，其余在「规则」段。键在 `lyrimuse-features.json` 里。

| 设置 | 键 | 默认 | 作用 |
|---|---|---|---|
| **提交收听到 ListenBrainz** | `listenbrainz_submit` | 开 | 关掉后什么都不发，"正在播放"也不发，待重发队列停着。每次播放到了提交时机就改记进本地收听日志；随时可用**补交本机记录**（§7e）交上去，开关关着也行 |
| **提交时机** | `listenbrainz_scrobble_point` | 50% | 50% / 75% / 90% / 曲终，判法同 §1b |
| **提交短于 30 秒的曲目** | `listenbrainz_short_tracks` | 关 | 同 §1a |
| **提交收听的播放器** | `listenbrainz_excluded_bundles` | 全部播放器 | 在这里关掉的播放器不往 ListenBrainz 发任何东西。跟 Last.fm 的「Scrobble 的播放器」各管各的 |
| **匹配模式** | `listenbrainz_write_mode` | 智能 | 见 §7c |

没有 Token 时，播放同样记进本地收听日志，跟暂停提交时一样。

### 7c. 匹配模式

| 档位 | 值 | 作用 |
|---|---|---|
| **智能**（默认） | `smart` | 歌手名、歌名、专辑名跟 Last.fm 的「智能」同一种写法（§4）：歌手和歌名按 Last.fm 编目条目的写法，专辑名去掉 ` - Single` / ` - EP`；没连 Last.fm 也照样查编目。按原样的标签在 ListenBrainz 查到的录音附上 `recording_mbid` 和 `artist_mbids`，专辑名对得上时再附 `release_mbid`；歌手或歌名改过时，录音还得跟改后的写法对得上才附 || 自定义 | `custom` | 「歌名」「歌手」分别设置，选项和结果跟 Last.fm 的「自定义」一样（§4）；MusicBrainz ID 同「智能」 || 原始 | `raw` | 播放器报什么交什么，不查 |

查的是 ListenBrainz 自己的 `GET /1/metadata/lookup/`，带 Token，最多等 3 秒。查到的结果缓存 7 天，查不到的
缓存 1 天。超时、出错、查不到，或者查到的歌手和歌名跟原样两样都对不上，这条就按原样交。ISRC 已经指向另一条
录音时，以 ISRC 为准。档位在真正发出去的那一刻才套，所以待重发队列里的和补交的都按那一刻选的档。已经提交的
收听不会改。已有的安装同样默认「智能」。

### 7d. 提交失败了怎么办

| 发生了什么 | 我们怎么做 |
|---|---|
| 歌还在放 | 隔 15 秒、30 秒、1 分钟重试，之后每 2 分钟一次 |
| 歌已经放完 | 这条进待重发队列（`lyrimuse-lb-retry.json`），每 5 分钟按顺序重发一轮 |
| 队列超过 1000 条 | 最老的挪进留档（`lyrimuse-lb-unsent.jsonl`），队列空了再每次挪回 200 条 |
| ListenBrainz 拒收内容本身（400 / 413） | 不重试，原样载荷留在留档里 |
| Token 被拒（401 / 403） | 收听在队列里等着，弹一条通知，侧栏 ListenBrainz 那一行变红。换上新 Token 就接着发 |
| 被限流（429） | 所有提交共用一段冷却：30 秒，之后 1、2、4、8 分钟 |

重发是安全的：ListenBrainz 对同一用户、同一时刻、同一曲名只存一条，一条收听其实已经送到、只是回执丢了，
重发也不会多出一条。队列里最早那条等满 30 分钟时，侧栏那一行变橙。

### 7e. 补交本机记录

**补交本机记录**（页面顶部账号下面）：把本地收听日志里 ListenBrainz 还没有的播放交上去，包括暂停提交或没有 Token 时
记下的，以及没连 Last.fm 或打卡失败时记下的。测试曲、短于 30 秒的曲目（打开了**提交短于 30 秒的曲目**的除外）、
在「提交收听的播放器」里关掉的播放器、还在待重发队列或留档里的，都不交。交之前先读你同一段时间在
ListenBrainz 上公开的收听，同一秒的、或者差 10 秒以内且歌名或歌手相同的，算已经有了。其余的按 `import`
提交，每次最多 1000 条。账号下面那颗胶囊写着有几次收听待补交，点开列出这些收听（时刻、歌手、歌名、播放器）和日期范围，
不想交的可以删掉（只是不再交到 ListenBrainz）。点旁边的**补交**才真的发。

**从文件导入**（「规则」卡片里）对你自己导出的 Last.fm 历史做同样的事：选 lastfm.ghan.nl 或 lastfmstats.com 导出的 JSON 或 CSV 文件（Last.fm 官方的数据导出暂不支持），文件只在本机读取。Lyrimuse 读你在文件那段时间里 ListenBrainz 上公开的收听，按上面同样的口径判断已经有了的，然后显示有几次收听不在 ListenBrainz 上和日期范围，可以展开逐条看。点**补交**才真的发：按 `import` 提交，每次最多 1000 条，可以停下、之后继续，交过的不会再交。账号在 ListenBrainz 网站上开着 Last.fm 导入时，这一行不可用，因为那样同一批收听会记两次。

### 7f. 删除一条收听

在 ListenBrainz 页的最近记录里右键一条收听，选**删除这条收听…**。Lyrimuse 带 Token 发 `POST /1/delete-listen`，
带上这条的时刻和 `recording_msid`。ListenBrainz 整点后才真的删；Lyrimuse 自己的计数当场就减掉。Last.fm
没有删除打卡的公开接口，所以 Last.fm 页没有这一项。

### 7g. 从 Last.fm 过来

ListenBrainz 连上时是空的，只有连上之后发给它的收听。之前只用 Last.fm 的话：

1. 连上 ListenBrainz。之后每次播放两边都会收到。
2. 用 lastfm.ghan.nl 或 lastfmstats.com 把 Last.fm 历史导出成 JSON 或 CSV。「从文件导入」那一行的 **打开导出页…** 列着这两家，都是个人开发的第三方工具。lastfmstats.com 要等页面加载完再下载，不然文件不全。
3. 在 **从文件导入** 里选这个文件，点 **补交**（§7e）。ListenBrainz 上已有的会跳过。

连着 Last.fm、还没导入过时，ListenBrainz 页「建议」里会提示这几步，用不上了可以在那里隐藏。

ListenBrainz 上收听不超过 200 条时，同一个下拉里还有「ListenBrainz 网站导入…」：用 ListenBrainz 自己的 Last.fm 导入器，不用下载文件。导入器会一直抓 Last.fm 上的新收听，每首会记两次，所以「建议」里分五步带你做：暂停提交到 ListenBrainz（收听照样记在本机）；在网站关联 Last.fm，「Start import from」留空；等网站显示「Synced」（那一行显示导入进度）；在网站断开 Last.fm；恢复提交并补交（§7e）。网站在从 Last.fm 导入、Lyrimuse 又还在提交时，重复提示里有「暂停提交到 ListenBrainz」。

两个账号都连着时，「规则」卡片里的 **从 Last.fm 同步** 会补上最近 30 天只在 Last.fm 上的收听，判重规则同 §7e；更早的用从文件导入。它要读取 Last.fm 上的记录，所以需要 Last.fm Pro；没有 Pro 时这一行改为指向从文件导入。**自动同步** 每小时跑一次，只同步开启之后的收听。

Lyrimuse 通过 ListenBrainz 的导出读取完整收听历史：第一次读，以及 ListenBrainz 上多出很多 Lyrimuse 没见过的收听（比如刚导入过）时会再导出一次，最多一天一次。每次导出完成 ListenBrainz 会发一封邮件，不用处理；导出期间页头显示「正在导出收听历史」。

## 8. 常见问题

**能不打卡、只用 Lyrimuse 吗？**
能，这就是默认状态——在设置里连上 Last.fm 或 ListenBrainz 之前，不会打卡任何东西。解析歌词
和封面是另一回事：不管有没有连账号，歌名和歌手名都会被发给公开歌词源（网易云、QQ、酷狗、
LRCLIB、AMLL）。这些来源可以在设置里收窄或关掉。

**为什么我的 Last.fm 上同一个歌手出现了两次？**
你的播放器报了两个不同的名字，两次都按报的原样提交了。Lyrimuse 自己的统计里它们是合并的；想在
Last.fm 那边也合并，需要去那边编辑那些打卡记录。

**能在发送前把名字清理一下吗？**
能，按编目里的写法改，不是按你自己写的规则。Last.fm 的「智能」档（全新装机默认）把歌手和曲名
换成 Last.fm 编目里这首歌的写法，「自定义」档可以单独选改曲名、改歌手，或只发合唱串的第一位（§4）。
老机器默认「原始」，要改去设置 → Last.fm → *规则* → **匹配模式**。ListenBrainz 的档位和发出去的写法跟 Last.fm 一样（§7c）。没有自己写替换规则的表。

**iPhone 上听的怎么算？**
Lyrimuse 不会把它们提交给 Last.fm，那些记录是经 Apple 自己的打卡链路进去的。Lyrimuse 会把它们
读回来，好让它们和 Mac 上的播放一起出现在统计里。连着 ListenBrainz 时，还会把它们转进 ListenBrainz，
`source` 写 `iphone`。这两件都要读 Last.fm 上的记录，所以需要 Last.fm Pro；没有 Pro 时 iPhone 上的播放只留在 Last.fm 上。

**有没有办法在 Last.fm 上归并艺人、又不改写名字？**
通过 API 做不到。Last.fm 的 `mbid` 参数标识的是**曲目**、不是艺人，没有任何字段可以在保留两个
名字的前提下表达"这两个是同一个人"。

**本地那份收听日志会跟打卡记录重复吗？**
不会。只有在没连 Last.fm 或往 Last.fm 打卡失败时，或者播放到了提交时机而 ListenBrainz 暂停着、没连上时，
才会往里记一条。这些记录留在本机，点「补交」才会发出去。两边都连着且正常工作时，这份日志是空的。

---

*实现位置：[`lyrimuse-engine/lastfm.go`](../lyrimuse-engine/lastfm.go)
（`resolveScrobbleArtist`、`scrobble`、`updateNowPlaying`）、
[`lyrimuse-engine/poller.go`](../lyrimuse-engine/poller.go)
（`listenThreshold`、`recordFailedMirror`）、
[`lyrimuse-engine/lb.go`](../lyrimuse-engine/lb.go)（`lbMetaWith`、`submit`）、
[`lyrimuse-engine/lbwritemode.go`](../lyrimuse-engine/lbwritemode.go)（`applyLBWriteMode`）、
[`lyrimuse-engine/lbpending.go`](../lyrimuse-engine/lbpending.go)（`settleLBPending`）、
[`lyrimuse-engine/lbretry.go`](../lyrimuse-engine/lbretry.go)、
[`lyrimuse-engine/lbbackfill.go`](../lyrimuse-engine/lbbackfill.go)。*
