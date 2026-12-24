package main

// 几个歌词源(netease/lyricfind/deezer/soda/zing/qq/lrclib)已经接了具体失败原因诊断(
// 分别见各自源文件头注),
// 三处消费:设置页"歌词来源"卡片的测试按钮(testlyricsourcescli.go)、"联网搜索候选歌词"
// 弹窗的"歌词源可用情况"明细(searchcli.go 的 lyricSourceFailureReasons)、健康检查(lyricsourcefailuretext.go,中文报告)。
//
// 从**自然语言文案**改成**稳定代码**:xxxSetLastFailureReason 原来写的是硬编码
// 中文句子,经共享 JSON 原样传到 Swift 侧直接显示,绕开了这个仓库其它地方统一走的
// L10n.t() 本地化机制。引擎只负责识别"是哪一种
// 已知失败模式",不负责把它组织成人话——人话(不管中文还是英文)交给 Swift 侧的
// LyricSourceFailureReason.text(forCode:) 按 App 界面语言翻译。两侧改动必须同步:
// 这里加一个新代码,Swift 那边的 switch 也要补一个 case,漏了的后果是界面显示一串
// 谁都看不懂的代码本身(兜底分支),比"忘了翻译"更难排查,所以两处都各自留了醒目的
// "两侧必须同步"提醒。
const (
	lyricFailureReasonLyricFindRegionRestricted = "lyricfind_region_restricted"
	// lyricfind_rejected:YouTube Music 的主机回了 401 / 403 / 451(歌词这一路的请求,见 ytmusicReportRejected),之后任何一台主机
	// 正常答了就清掉。文案按管道写 YouTube Music(决策 306)。
	lyricFailureReasonLyricFindRejected = "lyricfind_rejected"
	// lyricfind_endpoint_changed:搜歌、歌词页入口、取词有一个端点答了 200 却认不出形状(ytmusicNoteShape),那个端点正常答一次就撤掉。
	lyricFailureReasonLyricFindEndpointChanged = "lyricfind_endpoint_changed"
	lyricFailureReasonNeteaseRateLimited       = "netease_rate_limited"
	// deezer_auth_failed:取词要先从 auth.deezer.com 换一张**匿名 JWT**,
	// 这一步没换到(端点不答、非 200、或响应里没有 jwt 字段)。"这首歌没有歌词"(GraphQL 的
	// LyricsNotFoundError)是正常结果,不往这里记,报上去会让用户以为源坏了。见 deezer.go 头注。
	// 这里曾经有过一个 deezer_region_restricted,是**误判**:当时走的 gw-light.php
	// song.getLyrics 对任何歌都回 "No lyrics id ... and country XX",那句话里的国家极具
	// 误导性;换出口到 US 照样是同一句,song.getData 更显示 LYRICS_ID 对所有歌恒为 0 ——
	// 是那条旧接口废了,跟国家无关。整条取词路径已改走 pipe.deezer.com。
	lyricFailureReasonDeezerAuthFailed = "deezer_auth_failed"
	// deezer_rejected:Deezer 回了拒绝(401 / 403 / 451,或公开接口 200 应答里不是「查无」的 error,含配额用完,见
	// deezerReportRejected)。之后任何一个接口正常答了就清掉。
	lyricFailureReasonDeezerRejected = "deezer_rejected"
	// deezer_endpoint_changed:Deezer 的 GraphQL 搜索答了 200、data 却是空的或对不上我们认识的形状(网页客户端接口,可能随时变)。
	// 之后 GraphQL 搜索正常答了就清掉。
	lyricFailureReasonDeezerEndpointChanged = "deezer_endpoint_changed"
	// Apple Music 这一路的几种(见 applemusic.go 头注、applemusicround.go)。
	//
	// applemusic_not_connected 跟其余所有代码**不是一类**:它不代表"源坏了",而是
	// "用户还没在设置里连过 Apple Music"——这一路的取词端点只认订阅用户的
	// media-user-token,没连过就是没凭据可用。UI 侧据此该引导用户去连接,不是报故障。
	lyricFailureReasonAppleMusicNotConnected = "applemusic_not_connected"
	// 令牌被拒:Apple 的 media-user-token 固定 6 个月、**不发可续期令牌**,到期只能重登。
	// 表现是带着令牌打取词端点仍回 401/403(不带令牌时是 404,两者要分开看)。
	lyricFailureReasonAppleMusicTokenRejected = "applemusic_token_rejected"
	// 连 developer token 都没拿到(music.apple.com 的 JS bundle 拿不下来 / 里面的 JWT 全被拒)。
	// 这个跟用户的账号无关,是那条公开的白嫖通路本身出了问题。
	lyricFailureReasonAppleMusicNoDevToken = "applemusic_no_developer_token"
	// applemusic_rejected:Apple Music 的曲库接口(搜索、按目录 id、按 ISRC 直取)回了 401 / 403,排除了 developer token 的问题之后还是
	// 被拒,或者回 451;取词端点回 451 也算(401 / 403 归令牌被拒)。见 applemusicCatalogGet。之后任何一个曲库接口正常答了就清掉。
	lyricFailureReasonAppleMusicRejected = "applemusic_rejected"
	// applemusic_endpoint_changed:Apple Music 的搜索答了 200,应答里却没有 results 或解不开。之后搜索正常答了就清掉。
	lyricFailureReasonAppleMusicEndpointChanged = "applemusic_endpoint_changed"
	// soda_endpoint_changed:汽水那一路的取词端点不再是我们认识的形状(回了 200,但响应里
	// 连 seo_track.track.id 都没有)。这一路走的是给搜索引擎爬的 SEO 端点、不是稳定契约,
	// 同一客户端的 PC track_v2 已经整个下线过一次(实测现在回 200 + 0 字节)——所以"它哪天
	// 变了"必须能被说出来。
	//
	// 跟另外两种结局分清楚,两者都**不**往这里记:曲库里有这首歌但没词(正常结果,走
	// trackFoundNoLyrics)、这首没用汽水放过所以拿不到曲目 id(这一路的常态,见 soda.go 头注)。
	lyricFailureReasonSodaEndpointChanged = "soda_endpoint_changed"
	// zing_signature_rejected:Zing MP3 把轮换的几组签名密钥全拒了(err -104 / -116),多半是网页升级换了密钥,
	// 要跟着改 zing.go 的 zingKeys。没词的曲目回 err 0,不往这里记。
	lyricFailureReasonZingSignatureRejected = "zing_signature_rejected"
	// zing_rejected:Zing MP3 的接口回了 401 / 403 / 451,或 200 却是空应答体、不是 JSON,或 err 是别的非 0 值(含拿不到新会话 cookie
	// 的 -201,见 zingfailure.go)。之后任何一次答了 err 0 就清掉。
	lyricFailureReasonZingRejected = "zing_rejected"
	// zing_endpoint_changed:Zing MP3 答了 200,JSON 里却没有 err,或 data 不是认识的形状(搜索没有 items 也没有 correctKeyword,
	// 取词的 data 不是对象)。只有跟着改 zing.go 才好。之后任何一次答了 err 0 就清掉。
	lyricFailureReasonZingEndpointChanged = "zing_endpoint_changed"
	// qq_rejected:QQ 音乐某个接口回了 200、应答体里却是拒绝码(网页接口的 code / retcode / result,网关的 code /
	// request.code,查无类的那几个除外,见 qqReportRejected)。之后任何一个 QQ 接口正常答了就清掉。
	lyricFailureReasonQQRejected = "qq_rejected"
	// lrclib_rejected:LRCLIB 回了拒绝码(401 / 403 / 451,lrclibRejectedStatus),多半是所在网络或地区被挡。之后任何一次请求
	// 正常答了(含 404 没收录)就清掉。
	lyricFailureReasonLRCLIBRejected = "lrclib_rejected"
	// kugou_rejected:酷狗回了拒绝(401 / 403 / 451,或应答体里的拒绝码:搜索的 status / errcode,歌词库查询与下载的 status / errcode /
	// error_code,见 kugouReportRejected)。之后任何一个接口正常答了就清掉。
	lyricFailureReasonKugouRejected = "kugou_rejected"
	// kuwo_rejected:酷我回了拒绝(401 / 403 / 451,或 getlyric 应答体的 code 不是 200,见 kuwoReportRejected)。之后任何一个接口正常答了
	// 就清掉。
	lyricFailureReasonKuwoRejected = "kuwo_rejected"
	// migu_rejected:咪咕回了拒绝(401 / 403 / 451,或搜索、备用搜索应答体的 code 不是 000000,见 miguReportRejected)。之后任何一个接口
	// 正常答了就清掉。
	lyricFailureReasonMiguRejected = "migu_rejected"
	// amll_rejected:amll-ttml-db 的镜像、AMLL 官方接口或索引下载回了 401 / 403 / 451(amllReportRejected)。之后任何一处正常答了
	// (含 404 库里没有)就清掉。
	lyricFailureReasonAMLLRejected = "amll_rejected"
	// petitlyrics_rejected:PetitLyrics 的主机回了 401 / 403 / 451,或 200 应答里的 status 是别的错误码(petitReportRejected)。之后任何
	// 一次正常答了就清掉。
	lyricFailureReasonPetitLyricsRejected = "petitlyrics_rejected"
	// petitlyrics_endpoint_changed:借来的三组 clientAppId 在同一次请求里全被作废,或答了 200 却解不开、没有 status。两种都只有
	// 跟着改 petitlyrics.go 才好,文案同一条。之后任何一次正常答了就清掉。
	lyricFailureReasonPetitLyricsEndpointChanged = "petitlyrics_endpoint_changed"
	// vibe_rejected:VIBE 的搜索或取词回了 401 / 403 / 451(取词 403 带 NO_PERMISSON 的是 19 禁,算答了没有),或 200 却是空应答体
	// (vibeReportRejected)。之后任何一次正常答了就清掉。
	lyricFailureReasonVibeRejected = "vibe_rejected"
	// vibe_endpoint_changed:VIBE 答了 200,应答却解不开、或不是认识的形状(搜索没有 tracks 也没有 trackTotalCount,取词没有 lyric)。
	// 只有跟着改 vibe.go 才好。之后任何一次正常答了就清掉。
	lyricFailureReasonVibeEndpointChanged = "vibe_endpoint_changed"
	// genie_rejected:Genie 的搜索或取词回了 401 / 403 / 451,或 200 却是空应答体、网页(genieReportRejected)。之后任何一次正常答了
	// 就清掉。
	lyricFailureReasonGenieRejected = "genie_rejected"
	// genie_endpoint_changed:Genie 答了 200,应答却解不开、或不是认识的形状(搜索没有 songs、或 songs 里既没有 items 也没有 total,
	// 取词不是「NOT FOUND LYRICS」也不是 GenieCallback 对照表)。只有跟着改 genie.go 才好。之后任何一次正常答了就清掉。
	lyricFailureReasonGenieEndpointChanged = "genie_endpoint_changed"
	// megalobiz_rejected:Megalobiz 的搜索或取词回了 401 / 403 / 451,或 200 却是空应答体、网页(人机验证、网关页)
	// (megalobizReportRejected)。之后任何一次正常答了就清掉。
	lyricFailureReasonMegalobizRejected = "megalobiz_rejected"
	// megalobiz_endpoint_changed:Megalobiz 答了 200,应答却解不开、或不是认识的形状(搜索没有 results,取词既没有 lines 也没有 lrc)。
	// 只有跟着改 megalobiz.go 才好。之后任何一次正常答了就清掉。
	lyricFailureReasonMegalobizEndpointChanged = "megalobiz_endpoint_changed"
	// betterlyrics_rejected:Better Lyrics 回了 403 / 451,或 200 却是空应答体、网页(betterLyricsReportRejected)。之后任何一次
	// 正常答了就清掉。401 是没缓存,不在里面。
	lyricFailureReasonBetterLyricsRejected = "betterlyrics_rejected"
	// betterlyrics_endpoint_changed:Better Lyrics 答了 200,应答却解不开、或没有 ttml。只有跟着改 betterlyrics.go 才好。
	// 之后任何一次正常答了就清掉。
	lyricFailureReasonBetterLyricsEndpointChanged = "betterlyrics_endpoint_changed"
	// unison_rejected:Unison 回了 401 / 403 / 451,或 200 却是空应答体、网页(unisonReportRejected)。之后任何一次正常答了就清掉。
	lyricFailureReasonUnisonRejected = "unison_rejected"
	// unison_endpoint_changed:Unison 答了 200,应答却解不开、或缺了必有的字段。只有跟着改 unison.go 才好。之后任何一次正常答了
	// 就清掉。
	lyricFailureReasonUnisonEndpointChanged = "unison_endpoint_changed"
)

// 传输层通用代码。由 sourcebreaker.go
// 的 classifyLyricSourceTransportFailure 按 http.Client.Do 的错误 / 状态码分类、按请求主机归源
// (lyricSourceOwningHost),「搜索候选歌词」弹窗对**这一轮一个 HTTP 响应都没拿到**的源报出来
// (searchcli.go 的 lyricSourceFailureReasons)。跟上面几个"某源特有"的代码不同,这三个对任何源
// 都可能出现;具体代码(限流 / 地区限制 / 直连被堵)优先,这三个只填空。同样"稳定代码不是文案",
// Swift 侧的 switch 要同步补 case(守卫见 lyricsourcefailure_test.go)。
const (
	// 域名解析失败 —— 请求根本没发出去。两条判据任一命中:httptrace 的 DNS 阶段没走完 /
	// 带错(覆盖 DNS 挂住被 Client.Timeout 掐断、错误链已被换掉的情形),或错误链里有
	// *net.DNSError(秒答的 NXDOMAIN / SERVFAIL)。见 sourcebreaker.go 最后一节的 段。
	lyricFailureReasonDNSFailed = "dns_failed"
	// 连接 / TLS / 读响应失败或超时,没拿到任何响应。**不断言域名已解析**:复用连接和 DoH
	// 自定义拨号那两条路拿不到 DNS 轨迹,这一档兜的是"除 DNS 已确认失败之外的全部传输层失败"。
	lyricFailureReasonConnectFailed = "connect_failed"
	// 拿到了响应,但全是 5xx。4xx 不算:那是服务器在正经说话(404 = 没这首、403 = 反爬),
	// 各源自己判定,跟 sourcebreaker.go 的口径一致。
	lyricFailureReasonServerError = "server_error"
	// 上游没连上、这一轮根本没法查。目前只有 amll 会报:它不发搜索请求,按曲目 ID 去 raw.githubusercontent.com
	// 取词、按 ISRC / 歌名只在本地索引里找(amllttml.go amllLyric),索引不在手、ID 又都拿不到时一个
	// 请求都不发 —— 于是它在传输层表里没有条目、不是 dns_failed 也不是 connect_failed,却也
	// 绝不是"查过了没有"。评审时抓到的漏洞:不给它归因,弹窗会把它算进「其余 N 个源」,而
	// 「歌词源全都没连上」那一档在网易云 + QQ 一起死掉时永远触发不了(amll 默认开着)。
	// 由 searchcli.go 的 lyricSourceFailureReasons 派生(条件:amll 这轮为缺 ID 而跳过 +
	// 网易云和 QQ 都带传输层代码),不经 sourcebreaker.go。
	lyricFailureReasonUpstreamUnreachable = "upstream_unreachable"
)

// 下面两个是 testlyricsourcescli.go 自己的通用兜底(没有命中上面任何一条具体已知失败
// 信号时用)——跟上面那些代码同一套"稳定代码,不是文案"的约定,只是作用域窄一些
// (只有 test-lyric-sources 这条 CLI 用,不需要在多个源文件之间共享,但放在同一个文件里
// 方便一眼看全这一整套代码枚举)。
const (
	lyricTestReasonNoResponse  = "no_response"
	lyricTestReasonNetworkDown = "network_down"
	// daily_quota_exhausted:这个源用完了每日额度、停到重置时刻(sourcedayquota.go),这一轮不问它;
	// 结果行的 ResumeAt 带恢复时刻。见 09 章决策 387。
	lyricTestReasonDailyQuotaExhausted = "daily_quota_exhausted"
)
