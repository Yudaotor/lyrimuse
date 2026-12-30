package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"log/slog"
	"maps"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// ---- 出站读请求的本地闸:接口熔断、按主机限速、429 窗口、歌词源冷却 ----
//
// doHTTPTracked 真正发请求之前先过 sharedHostGuard().admit,依次四道:
//
//  0. 接口熔断:同一个端点(键同下)连续 endpointTripAfter 次回 5xx,或调用方从响应体认出拒绝
//     (reportEndpointRejected),就停用 endpointCooldownSchedule 一档;到期放请求试探,再失败升
//     一档,拿到一次 5xx 以外的响应全部清零。所有主机都管,一轮歌词搜索之内也管。503 / 429 带着不超过
//     endpointShortRetryMax 的 Retry-After 时两头都不算(briefOverloadAnswer):对方只让等一下,接口没坏,也没证明好了。
//     sourcebreaker.go 按**源**计数,同源另一个端点成功一次就清零,一个端点单独挂掉(其余端点
//     正常)时它永远跳不了闸,这一道补的就是这个。只数 5xx 和响应体拒绝,不数传输层失败:
//     连不上是网络或整个源的事,归 sourcebreaker 和 roundLooksNetworkDown。被这一道拦下时**不**
//     记进 lyricSourceRound.skipped —— 源的其它端点照常在查,各源自己有备用端点的退路。
//  1. 端点限流窗口:非歌词源主机的某个端点(主机 + 归一化路径,同审计汇总的分组键)回了 429,
//     或调用方从响应体认出限流(reportEndpointRateLimited),在 Retry-After 窗口内不再发往这个
//     端点(没给默认 1 分钟、封顶 5 分钟,同 parseLyricSourceRetryAfter)。拿到 2xx/3xx/404 当场
//     解除。歌词源主机的 429 由 sourcebreaker.go 按源管,这里不重复记。
//  2. 歌词源冷却:ctx 里**没有** lyricSourceRound(不在一轮歌词搜索里)时,访问正在冷却的歌词源
//     主机直接不发。一轮之内由 planRound 决定 —— 那边有「启用的源全部冷却时照常跑」的护栏,
//     这里不能越过它。
//  3. 按主机限速:每个主机一个令牌桶(hostRateFor)。桶空了排队;要等的时间超过 hostGuardMaxWait
//     或请求自己的截止时间,就不发。批量路径(补空、全量扫库、专辑 / 待播预取)的 ctx 带
//     withBackgroundOutbound 标记:后台请求只在桶里还剩超过 reserve 个令牌时才取,不预支、不排进
//     前台的队列,所以正在播的那首永远不会排在批量请求后面;后台最多等 hostGuardBackgroundMaxWait。
//
// 只管 GET / HEAD,外加 guardReadOnlyPOST 认出的只读 POST(几个歌词源的查询接口、自填密钥的翻译服务)。上送类请求
// (scrobble、ListenBrainz、中继、推送、Google 翻译的 POST 表单)各自有退避,而且本地拦下一条
// 上送,调用方分不清「没发出去」和「发出去没回执」,有的会因此把这条收听记成永不自动重试。
//
// 本地拦下的请求返回 errHostGuarded:不计入 networkAttemptCount、不喂熔断、不进审计汇总 —— 它
// 没发出去,既不是网络状态也不是对方的状态。一轮歌词搜索里被拦下的源记进 lyricSourceRound 的
// skipped,跟熔断跳过走同一套后续(补空间隔缩短、rescoreDecidable 不降级)。
// 回环地址(单测的 httptest 服务器)不经过这里。
//
// 「是不是歌词源的请求、算在哪个源名下」读入口统一算的归源(outboundSourceFor):按源记的冷却、排队拦截、小时额度、每日额度、
// 这一轮的跳过名单都记在归到的那个源头上。令牌桶、后台暂停、接口熔断、端点限流窗口的状态按实际主机 / 端点记。
// 带显式源标签的请求(歌词源插件)有三处不同:不分方法、不分是不是回环地址都过闸;后台暂停和接口熔断记在标签名下
// (键前面加 outboundStateScope),不读也不写同一个主机上别人的那一份;令牌桶照旧按主机共用。见 09 章决策 406。

var errHostGuarded = errors.New("held back by local outbound guard")

// errHostRateLimited:本地限速排不上队(是 errHostGuarded 的一种,errors.Is 两个都认)。
var errHostRateLimited = fmt.Errorf("%w: local rate limit queue is full", errHostGuarded)

// hostGuardSourceHold:一个歌词源的请求因本地排队已满被拦下后,同一个源、同一类(前台 / 后台分开计)的请求
// 在这段时间里一律拦下。限速按主机计,各源的备用链会换到同服务的另一个主机或另一个接口,只拦单个主机挡不住,
// 见决策 94。
const hostGuardSourceHold = 3 * time.Second

// hostRate 是一个主机的令牌桶参数:每秒补充 perSec 个,最多攒 burst 个。
type hostRate struct {
	perSec float64
	burst  float64
	// reserve:给前台留的令牌数,后台请求取完之后桶里至少还剩这么多。
	reserve float64
}

// 默认档要高于正常播放时各主机的请求速率,只削全量扫库 / 批量补全的尖峰。
// 数字的依据见 docs/features/15「对外请求的本地出站闸」。
var hostRateDefault = hostRate{perSec: 3, burst: 10, reserve: 3}

// hostRateFor 按主机给令牌桶参数:不是歌词源的主机写在这里,歌词源的主机读登记表(描述符的 HostRates),都没列的用
// hostRateDefault。host 是小写、不带端口的主机名(guardHost)。改数字之前先按日志里的 api call summary 重新量一遍
// (逐接口那一行没失败、不慢时落 Debug,要 log_level=debug 才有;docs/features/15 有分档统计的做法)。iTunes 的 search 和 lookup 共用一个主机的额度;
// Last.fm 与 App 侧 LastfmRateLimiter(4 次/秒)共用出口 IP,两边加起来别超过它按 IP 的限速。
func hostRateFor(host string) hostRate {
	switch host {
	case "itunes.apple.com":
		// Search API 文档写的是每分钟约 20 次,不要调到它之上。见 09 章决策 385。
		return hostRate{perSec: 20.0 / 60, burst: 10, reserve: 3}
	case "ws.audioscrobbler.com":
		return hostRate{perSec: 1, burst: 5, reserve: 2}
	case "api.niutrans.com":
		// 免费版每秒最多 5 次。
		return hostRate{perSec: 3, burst: 4, reserve: 1}
	}
	if rate, ok := lyricProviders().hostRates[host]; ok {
		return rate
	}
	return hostRateDefault
}

// hostGuardMaxWait:排队最多等这么久,再久就不发。请求自己的截止时间更早时按截止时间。
const hostGuardMaxWait = 10 * time.Second

// hostGuardBackgroundMaxWait:后台请求最多等这么久。没人在等它,可以比前台耐心,但仍受请求自己的
// 截止时间约束(一轮歌词搜索 20 秒)。
const hostGuardBackgroundMaxWait = 30 * time.Second

type backgroundOutboundKey struct{}

// withBackgroundOutbound 把 ctx 标成批量后台请求,见文件头第 3 道。
func withBackgroundOutbound(ctx context.Context) context.Context {
	return context.WithValue(ctx, backgroundOutboundKey{}, true)
}

func isBackgroundOutbound(ctx context.Context) bool {
	v, _ := ctx.Value(backgroundOutboundKey{}).(bool)
	return v
}

// outboundLane:出站请求的优先档。
//   - laneForeground:正在播那首的首轮(以及一切不在歌词检索里的前台请求),可以透支排队,见 reserve。
//   - laneSecondary:歌词检索里首轮之后的补查轮(别名 / 标题拆分 / 主唱变体 / 标题反查,ctx 上的查询原因不是首轮)。
//     取令牌时给首轮留 secondaryReserve 个:救急别名并发(rescuefanout.go)打满时,换歌后新一首的首轮不排在它们后面。
//   - laneBackground:批量路径(预取、补空、全量扫库),见 withBackgroundOutbound。
type outboundLane int

const (
	laneForeground outboundLane = iota
	laneSecondary
	laneBackground
)

func outboundLaneOf(ctx context.Context) outboundLane {
	switch {
	case isBackgroundOutbound(ctx):
		return laneBackground
	case lyricQueryReasonFrom(ctx) != lyricQueryReasonPrimary:
		return laneSecondary
	}
	return laneForeground
}

// secondaryReserve:补查档取令牌后桶里至少还剩几个(留给首轮)。比后台档少留一个:补查还是在为正在播的那首服务。
func secondaryReserve(rate hostRate) float64 {
	return max(rate.reserve-1, 1)
}

// hostGuardHeldLogEvery:同一个主机被拦下时多久最多记一行日志。
const hostGuardHeldLogEvery = time.Minute

type hostBucket struct {
	tokens float64
	last   time.Time
}

type hostGuard struct {
	mu      sync.Mutex
	now     func() time.Time
	rateFor func(host string) hostRate
	maxWait time.Duration
	// backgroundMaxWait:后台请求的等待上限,见 hostGuardBackgroundMaxWait。
	backgroundMaxWait time.Duration
	buckets           map[string]*hostBucket
	// blocked:端点键 → 窗口截止时刻。
	blocked map[string]time.Time
	// heldLogged:主机 → 上一次记「被拦下」日志的时刻。
	heldLogged map[string]time.Time
	// health:端点键 → 接口熔断状态。
	health map[string]*endpointHealth
	// sourceHeld:"歌词源|bg" 或 "歌词源|fg" → 暂停放行到的时刻,见 hostGuardSourceHold。
	sourceHeld map[string]time.Time
	// bgPause:歌词源主机 → 后台请求暂停到的时刻与已升到的级数,见 noteLyricSourceThrottled。
	bgPause map[string]*lyricSourceBackgroundPause
	// sourceBudget / sourceHits / budgetPath:歌词源的小时额度、窗口里发出去的请求时刻和存盘的位置,见 sourcebudget.go。
	sourceBudget func(source string) int
	sourceHits   map[string][]time.Time
	budgetPath   string
	// budgetMtime:上一次读写额度文件时它的修改时刻,变了说明别的进程记过请求。
	budgetMtime time.Time
	// budgetSaveMu:额度存盘串行。取快照和写文件都在它里面,后取的快照不会被先取的那份盖掉。
	budgetSaveMu sync.Mutex
}

type lyricSourceBackgroundPause struct {
	until time.Time
	level int
}

// lyricSourceBackgroundPauseSchedule:歌词源回 503 / 429 后,这个主机的后台请求停多久;暂停期过后再被限流升一档。
// 接口熔断(endpointTripAfter)只数**连续**的 5xx,而限流常常是成功和 503 交替(批量补歌词时请求量翻几倍、
// 一部分被拒),熔断攒不满;这一道只管后台档,正在播的那首照常查。
var lyricSourceBackgroundPauseSchedule = []time.Duration{time.Minute, 2 * time.Minute, 5 * time.Minute, 10 * time.Minute}

// endpointHealth 是一个端点的熔断状态。两种失败分开计:fails 数 5xx,被这个端点的任何非 5xx
// 响应清零;rejects 数响应体拒绝,只被调用方的 reportEndpointAccepted 清零 —— 拒绝码是装在 200
// 里回来的,出站闸看到 200 那一刻还不知道响应体是拒绝,要是也清 rejects,它永远攒不满。
// 两个计数在跳闸后都不清零:到期后放进来的第一个请求再失败就直接升一档。
type endpointHealth struct {
	fails   int
	rejects int
	trips   int
	until   time.Time
}

const endpointTripAfter = 5

// endpointShortRetryMax:503 / 429 的 Retry-After 不超过这么久,是对方一时忙不过来、让等一下再来。接口熔断不数它
// (停一档是 1~30 分钟),MusicBrainz 按它等完重问(mbGetBody)。见 15 章决策 205。
const endpointShortRetryMax = 3 * time.Second

// briefOverloadAnswer:这次应答是不是「等一下再来」,是的话要等多久。没给 Retry-After、写成日期或更长的都不是。
func briefOverloadAnswer(status int, retryAfter string) (time.Duration, bool) {
	if status != http.StatusServiceUnavailable && status != http.StatusTooManyRequests {
		return 0, false
	}
	d, ok := retryAfterSeconds(retryAfter)
	if !ok || d > endpointShortRetryMax {
		return 0, false
	}
	return d, true
}

// endpointCooldownSchedule:第 N 次跳闸停用多久,超出表长按最后一档。
var endpointCooldownSchedule = []time.Duration{time.Minute, 5 * time.Minute, 15 * time.Minute, 30 * time.Minute}

// newHostGuardRateFor:newHostGuard 建出来的闸按哪张速率表放行。单测在 TestMain 里换成令牌给足的,专测限速的用例自己设 rateFor。
var newHostGuardRateFor = hostRateFor

// 时刻一律按墙钟(Round(0) 去掉单调读数):macOS 上单调时钟在睡眠时不走,合盖前跳闸的端点、用光的小时额度醒来后
// 还要再停满一整段清醒时间。令牌桶按两次读数的差回填,墙钟往回调时差是负的,那里已经挡了。
func newHostGuard(now func() time.Time) *hostGuard {
	return &hostGuard{
		now:               func() time.Time { return now().Round(0) },
		rateFor:           newHostGuardRateFor,
		maxWait:           hostGuardMaxWait,
		backgroundMaxWait: hostGuardBackgroundMaxWait,
		buckets:           map[string]*hostBucket{},
		blocked:           map[string]time.Time{},
		heldLogged:        map[string]time.Time{},
		health:            map[string]*endpointHealth{},
		sourceHeld:        map[string]time.Time{},
		bgPause:           map[string]*lyricSourceBackgroundPause{},
		sourceBudget:      newHostGuardSourceBudget,
		sourceHits:        map[string][]time.Time{},
	}
}

// sourceHoldKey:拦源按档分开记 —— 补查档排不上队不该连累首轮,后台档同理。
func sourceHoldKey(source string, lane outboundLane) string {
	switch lane {
	case laneBackground:
		return source + "|bg"
	case laneSecondary:
		return source + "|2nd"
	}
	return source + "|fg"
}

// sourceHeldNow:这个源这一档请求此刻是不是在 hostGuardSourceHold 里。
func (g *hostGuard) sourceHeldNow(source string, lane outboundLane) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	until, ok := g.sourceHeld[sourceHoldKey(source, lane)]
	return ok && g.now().Before(until)
}

func (g *hostGuard) holdSource(source string, lane outboundLane) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.sourceHeld[sourceHoldKey(source, lane)] = g.now().Add(hostGuardSourceHold)
}

// hostGuardSharedPtr 是常驻采集器用的那一份出站闸。经 sharedHostGuard / setSharedHostGuard 读写(原子指针):单测会整份换掉它,
// 而前一个用例留下的后台歌词解析可能还在用 —— 裸的包级变量在那一刻就是数据竞争(`go test -race` 全量跑会报,
// 连带把新建对象的构造写入跟别的 goroutine 的加锁报成竞争)。换成原子指针之后,旧任务拿到哪一份就用哪一份。
var hostGuardSharedPtr atomic.Pointer[hostGuard]

func init() { hostGuardSharedPtr.Store(newHostGuard(time.Now)) }

func sharedHostGuard() *hostGuard { return hostGuardSharedPtr.Load() }

// setSharedHostGuard 只给单测换掉整份出站闸。
func setSharedHostGuard(g *hostGuard) { hostGuardSharedPtr.Store(g) }

// guardHost 取请求的主机名(小写、去端口)。
func guardHost(u *url.URL) string {
	return strings.ToLower(u.Hostname())
}

// guardEndpointKey 是限流窗口的键:主机 + 归一化路径。同一主机上不同端点分开记 —— iTunes 的
// /search 被限流时 /lookup 常常还是好的。
func guardEndpointKey(u *url.URL) string {
	return guardHost(u) + normalizeAuditPath(u.Path)
}

func guardIsLoopback(host string) bool {
	if host == "localhost" {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

func guardApplies(req *http.Request) bool {
	if _, tagged := outboundSourceTag(req.Context()); tagged {
		return true
	}
	if req.Method != http.MethodGet && req.Method != http.MethodHead && !guardReadOnlyPOST(req) {
		return false
	}
	return !guardIsLoopback(guardHost(req.URL))
}

// guardReadOnlyPOST:用 POST 发的只读查询,跟 GET 一样过这道闸(接口熔断、按主机限速、冷却)。歌词源里这几种是 POST:
//   - QQ 客户端网关 musicu.fcg(搜索 / 详情 / 歌词)和网页的 lyric_download.fcg(qqfallback.go 的备用链靠接口熔断不白打,
//     lyric_download 回拒绝时调的 reportEndpointRejected 也只有过闸才拦得住下一次);
//   - 网易云的 eapi(neteasefallback.go 把 /eapi/ 路径改写成加密表单 POST);
//   - Deezer 的 GraphQL(pipe.deezer.com/api);
//   - YouTube Music 的 InnerTube(/youtubei/v1/,lyricfind 的全部请求);
//   - PetitLyrics 的 GetPetitLyricsData.php(三台主机,petitlyrics.go 的全部请求);
//   - 自填密钥的翻译服务(translate_userkey.go):额度是用户自己的,对方回 429 / 连续 5xx 时别接着打。大模型那一家的主机是用户填的,
//     按路径认(OpenAI 兼容接口的 /chat/completions,translate_llm.go)。
//
// 上送类 POST 不在这里,理由见文件头注。
func guardReadOnlyPOST(req *http.Request) bool {
	if req.Method != http.MethodPost {
		return false
	}
	host, path := guardHost(req.URL), req.URL.Path
	switch {
	case strings.HasSuffix(host, ".y.qq.com"):
		return path == "/cgi-bin/musicu.fcg" || path == "/qqmusic/fcgi-bin/lyric_download.fcg"
	case host == "music.163.com" || strings.HasSuffix(host, ".music.163.com"):
		return strings.HasPrefix(path, "/eapi/")
	case host == "pipe.deezer.com":
		return path == "/api"
	case host == "music.youtube.com" || host == "www.youtube.com" || host == "youtubei.googleapis.com":
		return strings.HasPrefix(path, "/youtubei/v1/")
	case host == "p1.petitlyrics.com" || host == "p0.petitlyrics.com" || host == "on.petitlyrics.com":
		return path == "/api/GetPetitLyricsData.php"
	case host == "api.cognitive.microsofttranslator.com":
		return path == "/translate"
	case host == "api-free.deepl.com" || host == "api.deepl.com":
		return path == "/v2/translate"
	case host == "api.niutrans.com":
		return path == "/NiuTransServer/translationArray"
	case host == "translation.googleapis.com":
		return path == "/language/translate/v2"
	}
	return strings.HasSuffix(path, "/chat/completions")
}

// admit 决定这个请求现在能不能发;不能发返回 errHostGuarded(或排队时 ctx 的错误)。
func (g *hostGuard) admit(req *http.Request) error {
	if !guardApplies(req) {
		return nil
	}
	ctx := req.Context()
	host := guardHost(req.URL)
	source := outboundSourceFor(ctx, host)
	round := lyricSourceRoundFrom(ctx)
	scope := outboundStateScope(ctx)
	key := scope + guardEndpointKey(req.URL)

	if until, open := g.endpointOpenUntil(key); open {
		g.logHeld(host, "endpoint "+key+" failing, circuit open until "+logClock(until))
		return errHostGuarded
	}
	if sharedCooldownHosts[host] {
		if until := sharedCooldownUntil(key, time.Now()); !until.IsZero() {
			g.logHeld(host, "shared cooldown for "+key+" until "+logClock(until))
			return errHostGuarded
		}
	}
	if source == "" {
		if until, ok := g.endpointBlockedUntil(key); ok {
			g.logHeld(host, "rate-limited by the server until "+logClock(until))
			return errHostGuarded
		}
	} else if round == nil {
		if left, cooling := sharedLyricSourceBreaker().coolingDown(source); cooling {
			g.logHeld(host, "lyric source "+source+" cooling down for another "+left.Round(time.Second).String())
			return errHostGuarded
		}
	}

	lane := outboundLaneOf(ctx)
	if source != "" && lane == laneBackground {
		if until, paused := g.backgroundPausedUntil(scope + host); paused {
			g.logHeld(host, "background requests paused after "+source+" rate-limited us, until "+logClock(until))
			round.markSkippedBecause(source, lyricSourceSkipReasonPaused)
			return errHostGuarded
		}
		if left, limited := g.sourceBudgetLeft(source); limited && left <= 0 {
			g.logHeld(host, "background requests to "+source+" used up the hourly budget")
			round.markSkippedBecause(source, lyricSourceSkipReasonBudget)
			return errHostGuarded
		}
		if sourceDayQuotaLow(source, g.now()) {
			g.logHeld(host, "background requests to "+source+" held back, little of the daily quota left")
			round.markSkippedBecause(source, lyricSourceSkipReasonBudget)
			return errHostGuarded
		}
	}
	if source != "" && g.sourceHeldNow(source, lane) {
		round.markSkippedBecause(source, lyricSourceSkipReasonQueued)
		return errHostRateLimited
	}
	if err := g.acquire(ctx, host); err != nil {
		if errors.Is(err, errHostRateLimited) {
			g.logHeld(host, "local rate limit queue is full")
			if source != "" {
				g.holdSource(source, lane)
				round.markSkippedBecause(source, lyricSourceSkipReasonQueued)
			}
		}
		return err
	}
	if source != "" {
		g.noteSourceHit(source)
	}
	return nil
}

func (g *hostGuard) endpointBlockedUntil(key string) (time.Time, bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	until, ok := g.blocked[key]
	if !ok {
		return time.Time{}, false
	}
	if !g.now().Before(until) {
		delete(g.blocked, key)
		return time.Time{}, false
	}
	return until, true
}

// bucketLocked 取主机的桶并按流逝时间补令牌。调用方持有 g.mu。
func (g *hostGuard) bucketLocked(host string, now time.Time) (*hostBucket, hostRate) {
	rate := g.rateFor(host)
	b := g.buckets[host]
	if b == nil {
		b = &hostBucket{tokens: rate.burst, last: now}
		g.buckets[host] = b
	}
	if elapsed := now.Sub(b.last).Seconds(); elapsed > 0 {
		b.tokens += elapsed * rate.perSec
		if b.tokens > rate.burst {
			b.tokens = rate.burst
		}
	}
	b.last = now
	return b, rate
}

// tryTakeAbove:桶里取完一个之后至少还剩 keep(rate) 个才取;取不到时返回大约还要等多久。
func (g *hostGuard) tryTakeAbove(host string, keep func(hostRate) float64) (time.Duration, bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	b, rate := g.bucketLocked(host, g.now())
	need := keep(rate) + 1
	if b.tokens >= need {
		b.tokens--
		return 0, true
	}
	return time.Duration((need - b.tokens) / rate.perSec * float64(time.Second)), false
}

func (g *hostGuard) acquireBackground(ctx context.Context, host string) error {
	return g.acquireAbove(ctx, host, func(r hostRate) float64 { return r.reserve }, g.backgroundMaxWait)
}

// acquireSecondary:补查档,给首轮留 secondaryReserve 个,排队上限同前台(hostGuardMaxWait)。
func (g *hostGuard) acquireSecondary(ctx context.Context, host string) error {
	return g.acquireAbove(ctx, host, secondaryReserve, g.maxWait)
}

func (g *hostGuard) acquireAbove(ctx context.Context, host string, keep func(hostRate) float64, maxWait time.Duration) error {
	limitAt := time.Now().Add(maxWait)
	if deadline, ok := ctx.Deadline(); ok && deadline.Before(limitAt) {
		limitAt = deadline
	}
	for {
		wait, ok := g.tryTakeAbove(host, keep)
		if ok {
			return nil
		}
		if time.Now().Add(wait).After(limitAt) {
			return errHostRateLimited
		}
		t := time.NewTimer(wait)
		select {
		case <-t.C:
		case <-ctx.Done():
			t.Stop()
			return ctx.Err()
		}
	}
}

// reserve 从主机的桶里预订一个令牌,返回要等多久。等待会超过 maxWait 或 deadline 时不预订、
// ok=false。桶可以透支成负数:那表示前面已经排了几个在等。
func (g *hostGuard) reserve(host string, deadline time.Time) (wait time.Duration, ok bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	now := g.now()
	b, rate := g.bucketLocked(host, now)
	if b.tokens >= 1 {
		b.tokens--
		return 0, true
	}
	wait = time.Duration((1 - b.tokens) / rate.perSec * float64(time.Second))
	limit := g.maxWait
	if !deadline.IsZero() {
		if left := deadline.Sub(now); left < limit {
			limit = left
		}
	}
	if wait > limit {
		return wait, false
	}
	b.tokens--
	return wait, true
}

// release 退还一个预订了却没用上的令牌(排队期间 ctx 被取消)。
func (g *hostGuard) release(host string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if b := g.buckets[host]; b != nil {
		b.tokens++
		if burst := g.rateFor(host).burst; b.tokens > burst {
			b.tokens = burst
		}
	}
}

func (g *hostGuard) acquire(ctx context.Context, host string) error {
	switch outboundLaneOf(ctx) {
	case laneBackground:
		return g.acquireBackground(ctx, host)
	case laneSecondary:
		return g.acquireSecondary(ctx, host)
	}
	deadline, _ := ctx.Deadline()
	wait, ok := g.reserve(host, deadline)
	if !ok {
		return errHostRateLimited
	}
	if wait <= 0 {
		return nil
	}
	t := time.NewTimer(wait)
	defer t.Stop()
	select {
	case <-t.C:
		return nil
	case <-ctx.Done():
		g.release(host)
		return ctx.Err()
	}
}

// observe 按一次真实响应更新端点限流窗口。归到歌词源的请求不在这里记(sourcebreaker.go 管),它回 503 / 429 时暂停这个
// 主机的后台请求。
func (g *hostGuard) observe(req *http.Request, status int, retryAfter string) {
	if !guardApplies(req) {
		return
	}
	scope := outboundStateScope(req.Context())
	if _, brief := briefOverloadAnswer(status, retryAfter); brief {
		// 接口熔断两头都不算。
	} else if status >= 500 {
		g.noteEndpointFailure(scope + guardEndpointKey(req.URL))
	} else {
		g.noteEndpointHealthy(scope + guardEndpointKey(req.URL))
	}
	if outboundSourceFor(req.Context(), guardHost(req.URL)) != "" {
		if status == http.StatusServiceUnavailable || status == http.StatusTooManyRequests {
			g.noteLyricSourceThrottled(scope+guardHost(req.URL), retryAfter)
		}
		return
	}
	switch {
	case status == http.StatusTooManyRequests:
		g.block(guardHost(req.URL), guardEndpointKey(req.URL), parseLyricSourceRetryAfter(retryAfter))
	case status < 400 || status == http.StatusNotFound:
		g.mu.Lock()
		delete(g.blocked, guardEndpointKey(req.URL))
		g.mu.Unlock()
	}
}

// noteLyricSourceThrottled:歌词源主机回了 503 / 429,暂停它的后台请求一档(见 lyricSourceBackgroundPauseSchedule)。
// 已经在暂停期里就不动(同一批在途请求一起被拒只算一次);上一次暂停结束后又安静了超过最长一档,从第一档重新算。
//
// 应答带了 Retry-After(秒数)就按它停,不走阶梯:lrclib 忙不过来时回 503 + Retry-After: 1,停整分钟等于扫库时
// 这个源长时间缺席,见 09 章决策 137。上一次暂停结束后 lyricSourceRetryAfterStreakWindow 之内又被拒,停的时间逐次翻倍,
// 封顶在阶梯最长一档。
func (g *hostGuard) noteLyricSourceThrottled(host, retryAfter string) {
	now := g.now()
	g.mu.Lock()
	defer g.mu.Unlock()
	p := g.bgPause[host]
	if p == nil {
		p = &lyricSourceBackgroundPause{}
		g.bgPause[host] = p
	}
	if now.Before(p.until) {
		return
	}
	longest := lyricSourceBackgroundPauseSchedule[len(lyricSourceBackgroundPauseSchedule)-1]
	if !p.until.IsZero() && now.Sub(p.until) > longest {
		p.level = 0
	}
	d := lyricSourceBackgroundPauseSchedule[min(p.level, len(lyricSourceBackgroundPauseSchedule)-1)]
	if ra, ok := retryAfterSeconds(retryAfter); ok {
		if !p.until.IsZero() && now.Sub(p.until) > lyricSourceRetryAfterStreakWindow {
			p.level = 0
		}
		// 先比再移位:ra 很大时左移会溢出成负数。
		if shift := min(p.level, 16); ra <= longest>>shift {
			d = ra << shift
		} else {
			d = longest
		}
	}
	p.level++
	p.until = now.Add(d)
	// Info 不是 Warn:按对方的要求暂停是设计内的常态(09 章决策 137),一天几百次,记成 Warn 会把真故障淹掉。
	slog.Info("lyric source rate-limited, pausing background requests", "host", host, "for", d.String())
}

// lyricSourceRetryAfterStreakWindow:按 Retry-After 暂停时,上一次暂停结束后多久之内再被拒算「接着被拒」(停的时间翻倍)。
const lyricSourceRetryAfterStreakWindow = 30 * time.Second

// retryAfterSeconds 只认秒数写法的 Retry-After;没给、写成日期或不是正数时 ok 为 false。
func retryAfterSeconds(v string) (time.Duration, bool) {
	secs, err := strconv.Atoi(strings.TrimSpace(v))
	if err != nil || secs <= 0 {
		return 0, false
	}
	// 一天以上的值都当一天:乘成纳秒之前封顶,离谱的大数才不会溢出成负数。调用方另有自己的上限。
	return time.Duration(min(secs, 24*60*60)) * time.Second, true
}

// backgroundPausedUntil:这个主机的后台请求此刻是不是在暂停期里。
func (g *hostGuard) backgroundPausedUntil(host string) (time.Time, bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	p := g.bgPause[host]
	if p == nil || !g.now().Before(p.until) {
		return time.Time{}, false
	}
	return p.until, true
}

// block 把端点窗口延到 now+d;已经在更晚的窗口里就不缩短。共享名单里的主机顺带写进
// App 也读的共享文件(sharedcooldown.go)。
func (g *hostGuard) block(host, key string, d time.Duration) {
	g.mu.Lock()
	until := g.now().Add(d)
	if cur, ok := g.blocked[key]; ok && !until.After(cur) {
		g.mu.Unlock()
		return
	}
	g.blocked[key] = until
	g.mu.Unlock()
	publishSharedCooldown(host, key, until)
}

func (g *hostGuard) logHeld(host, why string) {
	g.mu.Lock()
	now := g.now()
	last, ok := g.heldLogged[host]
	if ok && now.Sub(last) < hostGuardHeldLogEvery {
		g.mu.Unlock()
		return
	}
	g.heldLogged[host] = now
	g.mu.Unlock()
	log.Printf("outbound guard: holding back requests to %s (%s)", host, why)
}

func (g *hostGuard) endpointOpenUntil(key string) (time.Time, bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	h := g.health[key]
	if h == nil || !g.now().Before(h.until) {
		return time.Time{}, false
	}
	return h.until, true
}

func (g *hostGuard) noteEndpointFailure(key string) { g.noteEndpointBad(key, false) }

func (g *hostGuard) noteEndpointBad(key string, rejected bool) {
	g.mu.Lock()
	now := g.now()
	h := g.health[key]
	if h == nil {
		h = &endpointHealth{}
		g.health[key] = h
	}
	if rejected {
		h.rejects++
	} else {
		h.fails++
	}
	consecutive := max(h.fails, h.rejects)
	if consecutive < endpointTripAfter || now.Before(h.until) {
		g.mu.Unlock()
		return
	}
	idx := h.trips
	if idx >= len(endpointCooldownSchedule) {
		idx = len(endpointCooldownSchedule) - 1
	}
	h.trips++
	h.until = now.Add(endpointCooldownSchedule[idx])
	trips, d := h.trips, endpointCooldownSchedule[idx]
	g.mu.Unlock()
	// 只有第一次跳闸要人看;到期试探又失败的续跳落 Info,一直坏着的接口不会每隔几分钟刷一条 Warn。恢复之后重新从第一次数。
	report := warnf
	if trips > 1 {
		report = infoFailf
	}
	report("outbound guard: endpoint %s tripped (trip %d, %d consecutive failures), holding for %s", key, trips, consecutive, d)
}

// noteEndpointHealthy:这个端点回了非 5xx(rejected=false)或调用方确认响应体正常(true)。
// 两个计数都归零才算恢复、清掉整个状态。
func (g *hostGuard) noteEndpointHealthy(key string) { g.noteEndpointGood(key, false) }

func (g *hostGuard) noteEndpointGood(key string, bodyAccepted bool) {
	g.mu.Lock()
	h := g.health[key]
	if h == nil {
		g.mu.Unlock()
		return
	}
	if bodyAccepted {
		h.rejects = 0
	} else {
		h.fails = 0
	}
	if h.fails > 0 || h.rejects > 0 {
		g.mu.Unlock()
		return
	}
	delete(g.health, key)
	trips := h.trips
	g.mu.Unlock()
	if trips > 0 {
		log.Printf("outbound guard: endpoint %s recovered after %d trips", key, trips)
	}
}

// reportEndpointRejected:调用方从 200 的响应体里认出了拒绝(风控 / 限流 / 业务错误码),按一次
// 失败记进接口熔断。只在确认过「查无结果时仍回成功码」的接口上调用,别拿它报「没查到」。
func reportEndpointRejected(u *url.URL) {
	if u == nil {
		return
	}
	sharedHostGuard().noteEndpointBad(guardEndpointKey(u), true)
}

// reportEndpointAccepted:调用方确认响应体不是拒绝(包括正常的查无结果),清掉拒绝计数。
// 调 reportEndpointRejected 的接口必须在成功路径上配一次这个,否则一次偶发拒绝会一直记着、
// 跟之后隔了很久的拒绝凑成「连续」。
func reportEndpointAccepted(u *url.URL) {
	if u == nil {
		return
	}
	sharedHostGuard().noteEndpointGood(guardEndpointKey(u), true)
}

// reportEndpointRateLimited:调用方从响应体里认出了限流(比如 Last.fm 的 200 + error 29),
// 让这个端点按 retryAfter(可空)进入窗口。只对非歌词源主机生效(手里只有地址、没有请求,按主机的主人判)。回环地址也照记,
// 反正 admit 不查它们。
func reportEndpointRateLimited(u *url.URL, retryAfter string) {
	if u == nil || lyricSourceOwningHost(guardHost(u)) != "" {
		return
	}
	sharedHostGuard().block(guardHost(u), guardEndpointKey(u), parseLyricSourceRetryAfter(retryAfter))
}

// forgetTaggedSource 丢掉带 source 标签的请求在这只闸里留下的状态:接口熔断、限流窗口、后台暂停(这三样的键是
// 「来源名 + 空格」开头,outboundStateScope)和按档的排队拦截。小时额度见 forgetSourceBudget。
func (g *hostGuard) forgetTaggedSource(source string) {
	scope := source + " "
	g.mu.Lock()
	defer g.mu.Unlock()
	maps.DeleteFunc(g.health, func(key string, _ *endpointHealth) bool { return strings.HasPrefix(key, scope) })
	maps.DeleteFunc(g.blocked, func(key string, _ time.Time) bool { return strings.HasPrefix(key, scope) })
	maps.DeleteFunc(g.bgPause, func(key string, _ *lyricSourceBackgroundPause) bool { return strings.HasPrefix(key, scope) })
	for _, lane := range []outboundLane{laneForeground, laneSecondary, laneBackground} {
		delete(g.sourceHeld, sourceHoldKey(source, lane))
	}
}
