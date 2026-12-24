package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	_ "image/jpeg" // 注册 JPEG 解码器
	_ "image/png"  // 网易云取色缩略图有时是 PNG(content-type 却谎报 jpg)
	"io"
	"log"
	"log/slog"
	"maps"
	"net/http"
	"sync"
	"time"
)

type lbClient struct {
	root    string
	token   string
	user    string
	hc      *http.Client
	dryRun  bool
	alerter *alerter

	// 429 的跨调用退避——这道闸补的缺口。submit 内部的 tries/退避(见下)
	// 只管**一次调用内**的几次重试,治不了"LB 持续 429 几个小时"这种情况——poller.go
	// 有 4 个调用点(Mac 原生 single/playing_now、桥接 iPhone single/playing_now)各自
	// 独立按自己的节奏(桥接 15s 一轮、Mac 侧每次 poll tick ~5s 只要歌还在放就重试)发起
	// 新一轮 submit,互相不知道对方也在被拒,合起来对一个持续故障的服务器反而是在加压。
	// 这里加一个所有调用点共用的冷却期:一次调用耗尽全部 tries 仍以 429 收尾就指数升级
	// 冷却,直到有一次成功才清零——冷却期内**直接跳过网络请求**,不是排队等,因为这不是
	// "发太快"的问题(单条调用链路本身请求率很低),是"这个服务持续不可用,该少烦它"。
	mu             sync.Mutex
	cooldownUntil  time.Time
	consecutive429 int
	// 令牌被拒(401/403)之后的冷却:这把令牌、到什么时候之前不再发。令牌换了(热重读)就自动失效。
	authRejectedToken string
	authRejectedUntil time.Time
}

// lbAuthRejectedHold:令牌被拒之后多久不再发。收听不会丢(会话结束的进待重发队列、桥接的不记已转发),
// 这段时间只是不再每拍白打一个注定 401 的请求;用户在设置里换了令牌,热重读之后立刻恢复。
const lbAuthRejectedHold = 10 * time.Minute

// authRejected:当前这把令牌还在「被拒」的冷却里。
func (c *lbClient) authRejected() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.authRejectedToken != "" && c.authRejectedToken == c.apiToken() && time.Now().Before(c.authRejectedUntil)
}

// noteAuthRejected 记下 tok(被拒的那次请求发送时用的令牌)被拒;返回是不是这一段冷却里的第一次(据此只打一行日志)。
func (c *lbClient) noteAuthRejected(tok string) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	first := c.authRejectedToken != tok || !time.Now().Before(c.authRejectedUntil)
	c.authRejectedToken, c.authRejectedUntil = tok, time.Now().Add(lbAuthRejectedHold)
	return first
}

// lbCooldownSchedule:第 N 次"一整轮调用全部以 429 收尾"后的冷却时长(N 从 1 起)。
// 超出表长就封顶在最后一档,不会无限增长到"几乎永远不重试"。
var lbCooldownSchedule = []time.Duration{
	30 * time.Second, time.Minute, 2 * time.Minute, 4 * time.Minute, 8 * time.Minute,
}

// coolingDown 返回冷却是否还没过——过了才允许真的发一次网络请求。
func (c *lbClient) coolingDown() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return time.Now().Before(c.cooldownUntil)
}

// noteOutcome 记录一次 submit 调用(耗尽全部 tries 后)的最终结果,推进/清零冷却状态。
// 只应该在"这一整轮调用的最后一次尝试"之后调一次——单次调用内部只要有一次成功就直接
// 在那里 return,根本不会走到这里。
func (c *lbClient) noteOutcome(success bool, lastStatus int) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if success {
		c.consecutive429 = 0
		c.cooldownUntil = time.Time{}
		return
	}
	if lastStatus != http.StatusTooManyRequests {
		// 非 429 的失败(超时/5xx/网络错误):不升级 429 专用的冷却——那是另一类问题,
		// 用 429 的退避去惩罚它治不了,也不该让"网络抖了一下"连累后面正常的请求。
		return
	}
	c.consecutive429++
	idx := c.consecutive429 - 1
	if idx >= len(lbCooldownSchedule) {
		idx = len(lbCooldownSchedule) - 1
	}
	c.cooldownUntil = time.Now().Add(lbCooldownSchedule[idx])
}

type lbTrackMeta struct {
	ArtistName     string         `json:"artist_name"`
	TrackName      string         `json:"track_name"`
	ReleaseName    string         `json:"release_name,omitempty"`
	AdditionalInfo map[string]any `json:"additional_info,omitempty"`
	// notAudio:这一首不是音乐音频(snapshot.NotAudio),编目判定按曲长未知(lbCatalogDuration)。不进载荷。
	notAudio bool
	// sent:这次收听发过、不能证明没送达的那份载荷,重发时原样用(lbsentpayload.go)。nil = 不记。不进载荷。
	sent *lbSentPayload
}

func lbMeta(s snapshot) lbTrackMeta {
	return lbMetaWith(s, enrichmentFor(s))
}

// lbMetaWith 同 lbMeta,enrichment 字段由调用方给:同一拍里还要用这份完整字段的调用方(relayState)只查一次。
// 封面/主色/各平台链接/歌词只跟 歌手|歌名|专辑 有关、且稳定不变，解析代价不小
// (多次外部搜索 + 封面主色解码)。统一缓存并落盘，同一首歌重播/重启后都不再重解析。
// 查询走 enrichmentFor:isNewTrack 传 false,只是再查一次已经解析好的缓存(或触发首次解析),不是
// poller.go handle() 那种"刚确认是新曲目"的现场时刻;桥接来的只查缓存。
func lbMetaWith(s snapshot, enr map[string]string) lbTrackMeta {
	player := s.MediaPlayer
	if player == "" {
		player = mediaPlayerLabel(s.Bundle)
	}
	info := map[string]any{
		"media_player":              player, // 按这条的本地播放器如实报告(见 mediaPlayerLabel);启动补种那条用 LB 记下的(snapshot.MediaPlayer)
		"source":                    "mac",  // 播放来源:mac 本地;桥接的 iPhone 由 bridge 覆盖为 iphone(连带覆盖 media_player,见 poller.go 两处 "source"]="iphone" 附近)
		"submission_client":         clientName,
		"submission_client_version": clientVersion,
	}
	if s.Duration > 0 {
		info["duration_ms"] = int64(s.Duration * 1000)
	}
	// 进度条锚点：发布这一拍的 Position + AnchorTS(App 播放状态外推到这一拍的位置与时刻)，网页据
	// progress_ms + (now - progress_ts) * playback_rate 只外推很短一段(到下次刷新)。
	if !s.AnchorTS.IsZero() {
		// rate 以 playing 为准：在播按 1，暂停按 0。
		rate := s.Rate
		if s.Playing && rate == 0 {
			rate = 1
		} else if !s.Playing {
			rate = 0
		}
		info["progress_ms"] = int64(s.Position * 1000)
		info["progress_ts"] = s.AnchorTS.UnixMilli()
		info["playback_rate"] = rate
	}
	for _, k := range []string{"cover_url", "accent_color", "netease_url", "apple_music_url", "qq_music_url", "spotify_url", "kkbox_url", "amazon_url", "youtube_music_url", "soda_url", "kugou_url", "kuwo_url", "streetvoice_url", "cover_source", "lyrics_source"} {
		v := enr[k]
		if k == "cover_url" {
			// 这份 info 是**要离开这台机器**的(ListenBrainz 的 additional_info,
			// 以及 relay.go relayState 推给网页的 artwork —— 它读的就是这里的 ai)。
			// 而 cover_url 可能是设备直送封面的 file:// 本地路径,别的
			// 机器根本读不到,发出去只会得到一张加载失败的图 + 把本机用户名公开出去。
			// webSafeCoverURL 把它换成中继上的 https 地址(或者干脆留空,让网页走它
			// 自己的兜底)。缓存里存的仍然是 file://——本机 App 要的就是那一份。
			// 改在这里是因为 relayState 和 LB 提交共用这一份 info,一处改到底。
			//
			// 自定义歌词来源交的封面不写:那是它的主机,ListenBrainz 和看提交记录的人不该去连。推给网页的那份由
			// relayState 另换成中继上托管的图(pluginrelaycover.go)。见 09 章决策 502。
			if pluginCoverOrigin(v, enr["cover_source"]) != "" {
				continue
			}
			v = webSafeCoverURL(v)
		}
		if k == "cover_source" || k == "lyrics_source" {
			// 插件来源只写 plugin,不带 id:ListenBrainz 的提交记录和网页中继(relayState 读的也是这份)都是公开的。见 09 章决策 503。
			v = publicSourceName(v)
		}
		if k == "lyrics_source" && !publicLyrics(enr) {
			continue
		}
		if v != "" {
			info[k] = v
		}
	}
	// 在 Spotify 上放的(原生客户端或网页版):按 ListenBrainz 的标准字段上送这次播放的曲目 —— spotify_id(官方定义
	// 就是这条录音的 Spotify 曲目 URL,LB 拿它做匹配与元数据补全)、origin_url、music_service=spotify.com,形状跟 LB
	// 自家的 Spotify 导入一致(见 spotifytrack.go)。ID 是录音级身份、缓存里跨播放器共用,但「在哪个服务听的」按当次
	// 播放算,所以只有这次是在 Spotify 上放的才写这三个键;上面那个非标准的 spotify_url 照旧发,网页中继读的是它。
	for k, v := range spotifyListenFields(s.Bundle, s.SpotifyTrackID, enr["spotify_track_id"]) {
		info[k] = v
	}
	// isrc / recording_mbid:ListenBrainz 拿来直接认录音,只报写入时记了级别的号和 MusicBrainz 唯一命中的录音(18 章决策 15)。
	if code := enr["isrc"]; code != "" {
		info["isrc"] = code
		if mbid := mbRecordingForISRC(code); mbid != "" {
			info["recording_mbid"] = mbid
		}
	}
	// 歌词受 LB「单条 listen ≤ 10240 字节」硬上限约束：按 原文>翻译>罗马音>逐字 优先级加入，
	// 累计超预算就丢后面的(逐字最大、最先被丢)——否则整条会被 LB 400 拒(含桥接的 iPhone 记录)。
	budget := lyricBudgetBytes
	for _, k := range []string{"lyrics", "lyrics_tr", "lyrics_roma", "lyrics_yrc"} {
		if v := enr[k]; v != "" && len(v) <= budget && publicLyrics(enr) {
			info[k] = v
			budget -= len(v)
		}
	}
	// 歌手/歌名/专辑一律原样上送播放器报的标签,不用 canonical_artist(网易云/QQ/MusicBrainz 查到的写法)替换:
	// Last.fm 的 scrobbling 指南明确要求不自动套用纠正,写进公共 artist 页的东西也基本收不回来。依据与审计数据见
	// 12 章「Last.fm 镜像」一节。同一个人中英文写法的合并在显示/统计层做(App 侧 PlayCountFold.canonicalArtist /
	// artistMergeNameKey),上送层只如实记录播放器当时报的是什么。
	//
	// canonical_artist 字段本身保留,给「歌词管理」窗口当展示名(EnrichCacheStore.swift),不参与上送。
	//
	// 这里不传 ListenBrainz 的 additional_info.artist_mbids:现有缓存对原始串的 mbid 覆盖率只有 16%(那份缓存的
	// 键是归一后的名字,给榜单用的)。Last.fm 没有艺人 mbid 字段(它的 mbid 参数是 Track ID)。
	return lbTrackMeta{
		ArtistName: s.Artist,
		TrackName:  s.Title,
		// 播放器没报专辑名时用 Apple 目录回填的(snapshot.albumForUpload);报了就原样。
		ReleaseName:    s.albumForUpload(),
		AdditionalInfo: info,
		notAudio:       s.NotAudio,
	}
}

// lbSubmitBackoff:一次 submit 里第一次重试之前等多久,之后翻倍。变量只为单测调成 0。
var lbSubmitBackoff = 500 * time.Millisecond

// lbErrorBodyMaxBytes:ListenBrainz 非 200 响应最多读多少字节来找错误原因。
const lbErrorBodyMaxBytes = 64 << 10

var errListenRejected = errors.New("listen rejected by server (400/413, non-retryable)")

// lbContentRejected:这个状态码说的是「这条内容 LB 不收」,重发多少次都一样。只有 400(内容不对,LB 文档里提交接口
// 唯一的拒收)和 413(请求体太大)。别的 4xx(404 / 405 / 410 这类网关路由问题,不带令牌也照样回)跟 5xx 一样
// 当暂时失败,进待重发队列;401 / 403 另算令牌被拒,429 另算冷却。见 12 章决策 70。纯函数,测试覆盖。
func lbContentRejected(status int) bool {
	return status == http.StatusBadRequest || status == http.StatusRequestEntityTooLarge
}

// errListenAuth:令牌被拒(401 / 403)。跟 errListenRejected 不同,这不是「这条内容发不进去」,是
// 「这把令牌现在不能用」—— 换好令牌之后同一条照样能收。调用方一律按瞬时失败处理:会话结束的进待重发队列、
// 桥接的不记已转发、待重发队列停在这一条。当成拒收的话,令牌失效到用户换好之间的收听会全部丢光。
var errListenAuth = errors.New("listenbrainz token rejected (401/403)")

// apiRoot / apiToken 取 ListenBrainz 的地址和令牌。常驻进程里跟着 config.json 热重读走
// (configreload.go),没登记热重读时(CLI 子命令、测试)用构造时给的那份。submit 跑在各自的
// goroutine 里,所以这两个字段不能在运行中改写,一律经这里读。
func (c *lbClient) apiRoot() string {
	if lc := liveConfig(); lc != nil {
		return lc.APIRoot
	}
	return c.root
}

func (c *lbClient) apiToken() string {
	if lc := liveConfig(); lc != nil {
		return lc.Token
	}
	return c.token
}

// apiUser:连着 ListenBrainz 时 config.json 里的用户名。它不算凭据、不进钥匙串,令牌读不出时靠它分辨「连着但读不到」和「没连」。
func (c *lbClient) apiUser() string {
	if lc := liveConfig(); lc != nil {
		return lc.User
	}
	return c.user
}

// errListenCredentialsUnavailable:连着 ListenBrainz,但令牌在钥匙串里这会儿读不出(锁着、超时)。是瞬时错误,完成的收听
// 照常走每拍重试和待重发队列,不能当成「没连」直接丢掉。见 15 章决策 102。
var errListenCredentialsUnavailable = errors.New("listenbrainz token unavailable: keychain unreadable")

// submit posts one listen. listenType is "playing_now" or "single"; listenedAt
// is only used for "single". LB(德国) is intermittently slow/down: playing_now
// fails fast (the next refresh re-sends within playingNowRefresh), while a
// "single" — a completed listen, losing which drops a scrobble for good — is
// retried a few times with backoff. A 4xx (non-429) is our own bad request, so
// it is never retried. LB is only the worker's fallback source now, so submit
// no longer drives alerts — the relay /push does (see run).
func (c *lbClient) submit(ctx context.Context, listenType string, listenedAt int64, meta lbTrackMeta) error {
	_, err := c.submitWithReceipt(ctx, listenType, listenedAt, meta)
	return err
}

// submitWithReceipt 同 submit,另外交回 playing_now 回执里的 `recording_msid`(请求带 `return_msid=true`;别的类型和没回时为空)。
// 完成收听交成功时记进回执文件(noteLBListenSubmitted)。
func (c *lbClient) submitWithReceipt(ctx context.Context, listenType string, listenedAt int64, meta lbTrackMeta) (string, error) {
	// 没配 token = 这条路整条不存在,一步准备工作都不做(前移:这道门原来开在
	// 下面 marshal 之后,于是没配 token 的用户每次 playing_now(播放中每几秒一拍)和每条
	// 完成收听,都会先剥一遍歌词字段、再 marshal 一份最大 10KB 的 JSON 然后原地丢掉)。
	// 纯本地 CPU/分配,不产生请求,但对"用不到这个功能的人应当完全无感"这条来说仍是多余的。
	//
	// dry-run 是例外:`-dry-run` 的全部用途就是"让我看看会发出去什么",没 token 也得照印。
	//
	// 「提交收听到 ListenBrainz」关着时一条都不发,排在令牌判断前面。各调用方在前面已经各自挡过,这里兜住
	// 请求排队期间刚关掉的那几条。
	if lbSubmitPaused() && !c.dryRun {
		return "", errLBSubmitPaused
	}
	if c.apiToken() == "" && !c.dryRun {
		if listenType == "single" && c.apiUser() != "" && credentialVaultUnreadable() {
			return "", errListenCredentialsUnavailable
		}
		// main.go 启动时已经打过一次提示,这里静默跳过,不逐条打日志刷屏。
		return "", nil
	}
	// 发过、结果不明的收听原样再发那一份,不查不改写(匹配模式中途换了也一样)。
	record := meta.sent
	sent, resend := record.load(listenedAt)
	if resend {
		meta = sent
	}
	// 下面剥歌词、lbSubmitBody 换来源名都会改 AdditionalInfo:先拷一份,不动调用方手里那张 map。退出兜底时同一条收听的 meta
	// 可能同时在后台那次提交(还没被取消)和 settleLBPendingSync 里用,原地改会 concurrent map writes。
	meta.AdditionalInfo = maps.Clone(meta.AdditionalInfo)
	if listenType == "single" {
		// 歌词只用于“正在播放”的同步显示；历史/完成收听不展示，剥掉全部歌词字段——既省
		// listens?count=100 历史请求体积，也避免逐字 yrc 让单条超 LB 10KB 上限被 400 拒。
		for _, k := range []string{"lyrics", "lyrics_tr", "lyrics_roma", "lyrics_yrc"} {
			delete(meta.AdditionalInfo, k)
		}
	}
	// 录音身份:带 ISRC 还没有 recording_mbid 的先按 ISRC 现查(lbisrc.go);再按写法(lbwritemode.go)判一次 Last.fm 编目写法、
	// 查一次 MusicBrainz 录音(限时,查不到按原样)并改写。三步并行查,各自限时。「原始」档三步都不做、不联网,
	// applyLBWriteMode 还会去掉载荷里已有的 MBID(12 章决策 165、199)。
	if !resend && (listenType == "single" || listenType == "playing_now") && lbAttachesMBIDs() {
		var wg sync.WaitGroup
		wg.Go(func() { prefetchISRCRecording(ctx, meta) })
		wg.Go(func() { prefetchLBCatalog(ctx, meta) })
		c.prefetchLBLookup(ctx, meta)
		wg.Wait()
		meta = withISRCRecording(meta)
	}
	if !resend {
		meta = applyLBWriteMode(meta)
	}
	body, err := lbSubmitBody(listenType, listenedAt, meta)
	if err != nil {
		return "", err
	}
	if c.dryRun {
		log.Printf("[dry-run] would POST %s: %s", listenType, body)
		return "", nil
	}
	if c.authRejected() {
		return "", fmt.Errorf("post %s: skipped, the ListenBrainz token was rejected recently: %w", listenType, errListenAuth)
	}
	if c.coolingDown() {
		// 冷却未过:不发出任何网络请求。这个 error 刻意**不**包 errListenRejected——
		// 调用方(poller.go 四个调用点)把 errListenRejected 当"LB 确实不收这条,别再试"
		// (桥接那处甚至会把它计入去重集合、永久跳过);冷却中的跳过是"这条还没试,
		// 下一轮再试",必须走调用方现有的"瞬时失败"分支,不能被当成永久拒绝而漏计。
		return "", fmt.Errorf("post %s: skipped, ListenBrainz still cooling down after repeated 429", listenType)
	}

	tries, perTry := 1, playingNowTimeout
	if listenType == "single" {
		tries, perTry = singleMaxTries, singleTimeout
	}
	// 查写法那几步期间已经取消(进程在退出):一个字节都不会发,别去动退出兜底那次提交记下的载荷。
	if err := ctx.Err(); err != nil {
		return "", fmt.Errorf("post %s: %w", listenType, err)
	}
	var lastErr error
	var lastStatus int
	// mayBeDelivered:发出去过、不能证明 ListenBrainz 没收下(收下了的也算:结果可能赶不上退出,那时还会再发)。
	mayBeDelivered := false
	if !resend {
		undo := record.noteSending(listenedAt, meta)
		defer func() {
			if !mayBeDelivered {
				undo()
			}
		}()
	}
	for attempt := 0; attempt < tries; attempt++ {
		if attempt > 0 { // 退避重试:第一次等 lbSubmitBackoff,之后翻倍
			select {
			case <-ctx.Done():
				return "", ctx.Err()
			case <-time.After(lbSubmitBackoff << (attempt - 1)):
			}
		}
		// 结论只算发送时那把令牌的:请求在路上时令牌换了(热重读),晚到的 401 不能记到新令牌头上(写状态文件、停发),
		// 晚到的成功也不能撤新令牌的被拒。
		tok := c.apiToken()
		tryCtx, wrote := withRequestWritten(ctx)
		status, msid, err := c.submitOnce(tryCtx, body, perTry, tok, listenType == "playing_now")
		if !lbNotDelivered(status, wrote.Load()) {
			mayBeDelivered = true
		}
		if err == nil {
			c.noteOutcome(true, status)
			if tok == c.apiToken() {
				noteLBSubmitOK()
			}
			if listenType == "single" {
				noteLBListenSubmitted(meta, listenedAt)
			}
			return msid, nil
		}
		lastStatus = status
		if status == http.StatusUnauthorized || status == http.StatusForbidden {
			if tok != c.apiToken() {
				slog.Debug("listenbrainz: rejection for a token replaced while the request was out, not recorded", "status", status)
				return "", fmt.Errorf("post %s: %v (token replaced since): %w", listenType, err, errListenAuth)
			}
			noteLBAuthRejected(status)
			if c.noteAuthRejected(tok) {
				slog.Warn("listenbrainz: token rejected, holding submissions until the token changes",
					"status", status, "hold", lbAuthRejectedHold)
			}
			return "", fmt.Errorf("post %s: %v: %w", listenType, err, errListenAuth)
		}
		if lbContentRejected(status) {
			return "", fmt.Errorf("post %s: %v: %w", listenType, err, errListenRejected)
		}
		lastErr = fmt.Errorf("post %s: %w", listenType, err)
	}
	c.noteOutcome(false, lastStatus)
	return "", lastErr
}

// lbHTTPClient:ListenBrainz 提交用的 client,先直连、不通再走 macOS 系统代理(proxyFallbackClient)。这台机器上
// api.listenbrainz.org 直连时常连不上(超时),经系统代理是通的;直连通的时候一个包都不经过代理。直连只限建连那几秒
// (proxyFallbackTransport.attemptDirect):LB 慢的时候三五秒才回,那不算直连不通,等满 submitOnce 自己的时限。
func lbHTTPClient() *http.Client { return proxyFallbackClient() }

// dropPluginCover 删掉 info 里自定义歌词来源交的 cover_url(pluginCoverOrigin)。
func dropPluginCover(info map[string]any) {
	cover, _ := info["cover_url"].(string)
	source, _ := info["cover_source"].(string)
	if pluginCoverOrigin(cover, source) != "" {
		delete(info, "cover_url")
	}
}

// genericPluginSources 把 info 里的 cover_source / lyrics_source 换成 publicSourceName。在 dropPluginCover 之后跑:它靠
// cover_source 里的插件 id 认封面。
func genericPluginSources(info map[string]any) {
	for _, k := range []string{"cover_source", "lyrics_source"} {
		if v, ok := info[k].(string); ok {
			info[k] = publicSourceName(v)
		}
	}
}

// lbSubmitBody:submit-listens 的请求体。自定义歌词来源交的封面不发、来源名不带插件 id:lbMeta 已经这样写,重发队列里
// 更早排进去的那份在这里再处理一次。见 09 章决策 502、503。
func lbSubmitBody(listenType string, listenedAt int64, meta lbTrackMeta) ([]byte, error) {
	dropPluginCover(meta.AdditionalInfo)
	genericPluginSources(meta.AdditionalInfo)
	item := map[string]any{"track_metadata": meta}
	if listenType == "single" {
		item["listened_at"] = listenedAt
	}
	body, err := json.Marshal(map[string]any{
		"listen_type": listenType,
		"payload":     []any{item},
	})
	if err != nil {
		return nil, fmt.Errorf("marshal %s: %w", listenType, err)
	}
	return body, nil
}

// submitOnce does one submit-listens POST with its own timeout, authorized with tok. It returns the
// HTTP status (0 on transport error), the `recording_msid` of the receipt when wantMSID (playing_now with
// `return_msid=true`), and a non-nil error on any non-200 outcome.
func (c *lbClient) submitOnce(ctx context.Context, body []byte, timeout time.Duration, tok string, wantMSID bool) (int, string, error) {
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	endpoint := c.apiRoot() + "/1/submit-listens"
	if wantMSID {
		endpoint += "?return_msid=true"
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(body))
	if err != nil {
		return 0, "", fmt.Errorf("build request: %w", err)
	}
	req.Header.Set("Authorization", "Token "+tok)
	req.Header.Set("Content-Type", "application/json")
	resp, err := doHTTPTracked(c.hc, req)
	if err != nil {
		return 0, "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		// 读整段(上限 64 KB):400 的正文先回显整条提交,读到一半解析不了,取不到后面的 "error"。
		b, _ := io.ReadAll(io.LimitReader(resp.Body, lbErrorBodyMaxBytes))
		return resp.StatusCode, "", fmt.Errorf("status %d: %s", resp.StatusCode, httpErrorBody(resp.Header.Get("Content-Type"), b))
	}
	if !wantMSID {
		io.Copy(io.Discard, io.LimitReader(resp.Body, 512))
		return http.StatusOK, "", nil
	}
	b, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
	return http.StatusOK, parseLBSubmitReceipt(b), nil
}
