package main

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/netip"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

// 插件的网络请求(脚本里的 ctx.fetch,线上的 host/fetch)在引擎这一头的策略:白名单、禁设的请求头、重定向每一跳的
// 核对、应答大小、单个请求的时限、这个插件自己的冷却 / 额度 / 令牌桶。真正发请求的那一步是注入的 pluginHTTPDoer,
// 放不放行问注入的 pluginFetchGate;生产用的那一份是 pluginOutbound(pluginoutbound.go),这里的 pluginLocalFetchGate
// 只在本进程里记账。见 09 章决策 402。

const (
	// pluginFetchDefaultTimeout / pluginFetchMaxTimeout:单个 host/fetch 的默认时限和最长时限。
	pluginFetchDefaultTimeout = 6000 * time.Millisecond
	pluginFetchMaxTimeout     = 10000 * time.Millisecond
	// pluginFetchMaxRedirects:跟随重定向最多几跳。
	pluginFetchMaxRedirects = 5
	// pluginDefaultCooldown:对方限流却没说等多久时,这个插件冷却多久。
	pluginDefaultCooldown = 30 * time.Second
	// pluginMaxCooldown:照对方说的冷却,最长多久。够盖住按天算的额度到重置为止。
	pluginMaxCooldown = sourceDayQuotaMaxPause
)

// 冷却、额度、令牌这三种挡下请求的原因(-32805 的 data.reason)。
const (
	pluginThrottleCooldown = "cooldown"
	pluginThrottleBudget   = "budget"
	pluginThrottleRate     = "rate"
)

var (
	// errPluginAddressNotAllowed:建立连接时落到了这条白名单规则不许连的地址段。pluginHTTPDoer 返回它。
	errPluginAddressNotAllowed = errors.New("plugin fetch: address not allowed")
	// errPluginResponseTooLarge:应答体(解压后)超过了 MaxBodyBytes。pluginHTTPDoer 可以返回它,也可以把读到的交回来。
	errPluginResponseTooLarge = errors.New("plugin fetch: response too large")
	// errPluginFetchTimeout:这一个 host/fetch 自己的时限到了(ctx 的取消原因)。
	errPluginFetchTimeout = errors.New("plugin fetch: request timed out")
)

// pluginForbiddenHeaders:不许插件设的请求头(小写),另加所有 `proxy-` 开头的。
var pluginForbiddenHeaders = []string{"host", "content-length", "transfer-encoding", "connection", "accept-encoding"}

// pluginThrottledError:请求被这个来源自己的冷却、额度或令牌桶挡下了,没发出去。pluginHTTPDoer 也可以返回它。
type pluginThrottledError struct {
	// Reason:pluginThrottle* 之一。
	Reason     string
	RetryAfter time.Duration
}

func (e *pluginThrottledError) Error() string {
	return fmt.Sprintf("plugin fetch throttled (%s), retry after %s", e.Reason, e.RetryAfter)
}

// pluginHTTPRequest 是策略放行之后要发的一跳。
type pluginHTTPRequest struct {
	Method string
	URL    *url.URL
	Header http.Header
	Body   []byte
	// MaxBodyBytes:应答体(解压后)的上限。实现读到 MaxBodyBytes+1 字节就该停。
	MaxBodyBytes int
	// AllowAddr:建立连接时拿真正要连的那个地址来问;返回 false 就不许连,Do 返回 errPluginAddressNotAllowed。
	AllowAddr func(netip.Addr) bool
	// Private:目标是清单里声明的本机 / 内网主机。这类请求只直连,不经代理。
	Private bool
	// Source:这个请求算在哪个来源名下(出站的源标签)。
	Source string
	// Background:后台轮次(预取、补空、扫库)发的请求。
	Background bool
	// FillSecrets:非 nil 时,Header 的值里有凭据占位符(pluginsecrets.go),真正发出去的那一步用它换成值;换之前的
	// Header 里只有占位符。
	FillSecrets func(http.Header) http.Header
}

// pluginHTTPResponse:一跳的应答。Body 是解压后的字节。
type pluginHTTPResponse struct {
	Status int
	Header http.Header
	Body   []byte
}

// pluginHTTPDoer 真正发一个请求:只发这一跳,不跟随重定向,不存也不带 cookie,自己加 Accept-Encoding 并解压。ctx 结束时
// 中止并返回 ctx 的错误。
type pluginHTTPDoer interface {
	Do(ctx context.Context, req *pluginHTTPRequest) (*pluginHTTPResponse, error)
}

// pluginFetchGate 管一个插件的请求放不放行:冷却、后台小时额度、令牌桶。状态只属于这个插件,不跟同主机的别的来源共用。
type pluginFetchGate interface {
	// Admit:发一个 host/fetch 之前问一次。maxWait 是离任务截止还有多久。返回 wait > 0 是要先等这么久再发(令牌已经
	// 留给它了);denied 非 nil 是不发。
	Admit(now time.Time, background bool, maxWait time.Duration) (wait time.Duration, denied *pluginThrottledError)
	// Observe:一跳的应答回来了。
	Observe(now time.Time, status int, header http.Header)
	// Cooldown:这个插件要冷却 d(它自己报了被限流);d 不是正数时用默认的冷却时长。
	Cooldown(now time.Time, d time.Duration)
}

// pluginLocalFetchGate 是只在这个引擎进程里记账的 pluginFetchGate。
type pluginLocalFetchGate struct {
	mu sync.Mutex
	// perSec / burst:令牌桶每秒补几个、最多攒几个。
	perSec, burst float64
	// tokens:refilled 那一刻桶里的令牌数,借出去留给排队请求的记成负数。
	tokens   float64
	refilled time.Time
	// coolUntil:冷却到什么时候。
	coolUntil time.Time
	// budget:后台一小时的请求额度;used 是 windowStart 起的这一个小时里用掉的。
	budget, used int
	windowStart  time.Time
}

func newPluginLocalFetchGate(limits pluginLimits) *pluginLocalFetchGate {
	return &pluginLocalFetchGate{perSec: limits.RatePerSec, burst: pluginRateBurst, tokens: pluginRateBurst, budget: pluginHourlyBudget}
}

func (g *pluginLocalFetchGate) Admit(now time.Time, background bool, maxWait time.Duration) (time.Duration, *pluginThrottledError) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if now.Before(g.coolUntil) {
		return 0, &pluginThrottledError{Reason: pluginThrottleCooldown, RetryAfter: g.coolUntil.Sub(now)}
	}
	if background {
		if g.windowStart.IsZero() || now.Sub(g.windowStart) >= time.Hour {
			g.windowStart, g.used = now, 0
		}
		if g.used >= g.budget {
			return 0, &pluginThrottledError{Reason: pluginThrottleBudget, RetryAfter: g.windowStart.Add(time.Hour).Sub(now)}
		}
	}
	if !g.refilled.IsZero() {
		g.tokens = min(g.burst, g.tokens+now.Sub(g.refilled).Seconds()*g.perSec)
	}
	g.refilled = now
	var wait time.Duration
	if g.tokens < 1 {
		wait = time.Duration((1 - g.tokens) / g.perSec * float64(time.Second))
		if wait > maxWait {
			return 0, &pluginThrottledError{Reason: pluginThrottleRate, RetryAfter: wait}
		}
	}
	g.tokens--
	if background {
		g.used++
	}
	return wait, nil
}

func (g *pluginLocalFetchGate) Observe(now time.Time, status int, header http.Header) {
	if d, cool := pluginAnswerCooldown(status, header, now); cool {
		g.Cooldown(now, d)
	}
}

func (g *pluginLocalFetchGate) Cooldown(now time.Time, d time.Duration) {
	d = pluginCooldownFor(d)
	g.mu.Lock()
	defer g.mu.Unlock()
	if until := now.Add(d); until.After(g.coolUntil) {
		g.coolUntil = until
	}
}

// pluginRetryAfter 读 Retry-After:秒数或 HTTP 日期。没有、读不懂、不是往后的时刻时 ok 为 false。
func pluginRetryAfter(header http.Header, now time.Time) (wait time.Duration, ok bool) {
	raw := header.Get("Retry-After")
	if d, ok := retryAfterSeconds(raw); ok {
		return d, true
	}
	if at, err := http.ParseTime(raw); err == nil && at.After(now) {
		return at.Sub(now), true
	}
	return 0, false
}

// pluginCooldownFor:要冷却 d 时实际冷却多久:不是正数用 pluginDefaultCooldown,再长也不超过 pluginMaxCooldown。
func pluginCooldownFor(d time.Duration) time.Duration {
	if d <= 0 {
		d = pluginDefaultCooldown
	}
	return min(d, pluginMaxCooldown)
}

// pluginAnswerCooldown:一跳的应答要不要让这个来源冷却、冷却多久。要冷却的三种:对方答 429;答 503 并带 Retry-After;
// 额度头说剩余为 0(状态码是什么都算,2xx 也是)。多久取对方说的里最长的那个(Retry-After、额度的重置时刻),都没说时
// 返回 0,由 pluginCooldownFor 换成默认时长。
func pluginAnswerCooldown(status int, header http.Header, now time.Time) (d time.Duration, cool bool) {
	retry, said := pluginRetryAfter(header, now)
	reset, exhausted := pluginQuotaExhausted(header, now)
	if status != http.StatusTooManyRequests && !(status == http.StatusServiceUnavailable && said) && !exhausted {
		return 0, false
	}
	return max(retry, reset), true
}

// pluginQuotaExhausted 读应答里的额度头:哪一组说剩余为 0,exhausted 就是 true,wait 是离它重置还有多久(几组都说用完
// 取最长的;没说、或者说的不是往后的时刻为 0)。认的头:RateLimit-Remaining / RateLimit-Reset;RateLimit 一个头里的
// `r=` / `remaining=` 和 `t=` / `reset=`;X-RateLimit-Remaining / X-RateLimit-Reset;按天的 X-RateLimit-Remaining-Day /
// X-RateLimit-Reset-Day。
func pluginQuotaExhausted(header http.Header, now time.Time) (wait time.Duration, exhausted bool) {
	pairs := [][2]string{
		{header.Get("RateLimit-Remaining"), header.Get("RateLimit-Reset")},
		{header.Get("X-RateLimit-Remaining"), header.Get("X-RateLimit-Reset")},
		{header.Get("X-RateLimit-Remaining-Day"), header.Get("X-RateLimit-Reset-Day")},
	}
	var combined [2]string
	for _, part := range strings.FieldsFunc(header.Get("RateLimit"), func(r rune) bool { return r == ',' || r == ';' }) {
		key, value, _ := strings.Cut(part, "=")
		switch strings.ToLower(strings.TrimSpace(key)) {
		case "r", "remaining":
			combined[0] = value
		case "t", "reset":
			combined[1] = value
		}
	}
	for _, pair := range append(pairs, combined) {
		if left, err := strconv.ParseFloat(strings.TrimSpace(pair[0]), 64); err != nil || !(left <= 0) {
			continue
		}
		exhausted = true
		wait = max(wait, pluginQuotaResetIn(pair[1], now))
	}
	return wait, exhausted
}

// pluginDayQuotaLeft 读应答里按天的那一组额度头:这一天还剩几次(X-RateLimit-Remaining-Day,负数按 0)、几点重置
// (X-RateLimit-Reset-Day,写法同 pluginQuotaResetIn;没写、读不懂、已经过了、比 sourceDayQuotaMaxPause 还远的按下一个
// UTC 零点,跟内置来源同一种取法)。没报剩余、或者读不懂时 ok 为 false。
func pluginDayQuotaLeft(header http.Header, now time.Time) (remaining int, resetAt time.Time, ok bool) {
	left, err := strconv.ParseFloat(strings.TrimSpace(header.Get("X-RateLimit-Remaining-Day")), 64)
	if err != nil || left != left {
		return 0, time.Time{}, false
	}
	resetAt = nextUTCMidnight(now)
	if wait := pluginQuotaResetIn(header.Get("X-RateLimit-Reset-Day"), now); wait > 0 && wait <= sourceDayQuotaMaxPause {
		resetAt = now.Add(wait)
	}
	return int(min(max(left, 0), 1<<30)), resetAt, true
}

// pluginQuotaResetIn 读额度的重置时刻,返回离它还有多久;读不懂、已经过了返回 0。写的是离现在多少秒;数字大到只能是
// unix 时刻的按时刻读(秒,再大的按毫秒)。
func pluginQuotaResetIn(v string, now time.Time) time.Duration {
	n, err := strconv.ParseFloat(strings.TrimSpace(v), 64)
	if err != nil || !(n > 0) {
		return 0
	}
	const epochSecsFloor, epochMillisFloor = 1e9, 1e11
	switch {
	case n >= epochMillisFloor:
		return max(time.UnixMilli(int64(n)).Sub(now), 0)
	case n >= epochSecsFloor:
		return max(time.Unix(int64(n), 0).Sub(now), 0)
	}
	return time.Duration(n * float64(time.Second))
}

// pluginFetchRequest 是一个参数都校验过的 host/fetch。
type pluginFetchRequest struct {
	URL    *url.URL
	Method string
	Header http.Header
	Body   []byte
	// Timeout:这一个请求的时限,连同它跟随的重定向。
	Timeout time.Duration
	// ManualRedirect:3xx 原样交回,不跟随。
	ManualRedirect bool
}

// pluginFetchResult 是交回 plugin-host 的应答。
type pluginFetchResult struct {
	Status int
	Header http.Header
	// URL:最终地址;Redirected:有没有跟随过重定向。
	URL        string
	Redirected bool
	Body       []byte
}

// pluginFetcher 按一份清单的白名单和限额替它的插件发请求。
type pluginFetcher struct {
	source           string
	hosts            pluginHostRules
	maxResponseBytes int
	doer             pluginHTTPDoer
	gate             pluginFetchGate
	// secrets:这个插件的凭据;nil = 没有,请求头里写了占位符的请求一律拒。
	secrets *pluginSecrets
}

// pluginForbiddenHeader:请求头里第一个不许设的名字(小写),没有时为空。
func pluginForbiddenHeader(header http.Header) string {
	names := make([]string, 0, len(header))
	for name := range header {
		names = append(names, strings.ToLower(name))
	}
	slices.Sort(names)
	for _, name := range names {
		if slices.Contains(pluginForbiddenHeaders, name) || strings.HasPrefix(name, "proxy-") {
			return name
		}
	}
	return ""
}

// fetch 发一个 host/fetch。先后:禁设的请求头 → 白名单 → 凭据占位符 → 这个插件的冷却 / 额度 / 令牌 → 发请求,跟随
// 重定向时每一跳都要过白名单、再核一遍凭据占位符。ctx 是这个 host/fetch 请求的:它所属的调用被取消、到了截止,或者 plugin-host 自己取消了它,ctx 就结束,
// 结束的原因由 pluginContextError 换成错误码。
func (f *pluginFetcher) fetch(ctx context.Context, req *pluginFetchRequest, background bool, taskDeadline time.Time) (*pluginFetchResult, *pluginWireError) {
	if name := pluginForbiddenHeader(req.Header); name != "" {
		return nil, newPluginWireError(rpcDenied, "request header "+name+" cannot be set by a plugin", "reason", "forbiddenHeader", "header", name)
	}
	rule, listed := f.hosts.match(req.URL)
	if !listed {
		return nil, newPluginWireError(rpcDenied, "host is not in manifest.hosts", "reason", "hostNotAllowed")
	}
	secretNames, denied := f.secrets.vet(req.URL, req.Header, req.Body, rule)
	if denied != nil {
		return nil, denied
	}
	now := time.Now()
	wait, held := f.gate.Admit(now, background, taskDeadline.Sub(now))
	if held != nil {
		return nil, pluginThrottledWireError(held)
	}
	if wait > 0 {
		timer := time.NewTimer(wait)
		defer timer.Stop()
		select {
		case <-timer.C:
		case <-ctx.Done():
			return nil, pluginContextError(ctx)
		}
	}
	ctx, cancel := context.WithTimeoutCause(ctx, req.Timeout, errPluginFetchTimeout)
	defer cancel()
	target, method, body, header := req.URL, req.Method, req.Body, req.Header.Clone()
	// filled:这个请求各跳里换过值的凭据的名字。
	filled, hopSecrets := secretNames, secretNames
	for hops := 0; ; hops++ {
		hop := &pluginHTTPRequest{
			Method: method, URL: target, Header: header.Clone(), Body: body, MaxBodyBytes: f.maxResponseBytes,
			AllowAddr: rule.allowsAddr, Private: rule.Private, Source: f.source, Background: background,
		}
		if len(hopSecrets) > 0 {
			hop.FillSecrets = f.secrets.fill
		}
		resp, err := f.doer.Do(ctx, hop)
		if err != nil {
			return nil, pluginFetchFailure(ctx, err)
		}
		f.gate.Observe(time.Now(), resp.Status, resp.Header)
		location := resp.Header.Get("Location")
		if req.ManualRedirect || !pluginIsRedirect(resp.Status) || location == "" {
			if len(resp.Body) > f.maxResponseBytes {
				return nil, newPluginWireError(rpcResourceExhausted, "response body is larger than limits.maxResponseBytes", "limit", "responseBytes")
			}
			result := &pluginFetchResult{Status: resp.Status, Header: resp.Header, URL: target.String(), Redirected: hops > 0, Body: resp.Body}
			f.secrets.scrub(filled, result)
			return result, nil
		}
		if hops == pluginFetchMaxRedirects {
			return nil, newPluginWireError(rpcTransportFailed, "too many redirects", "reason", "tooManyRedirects")
		}
		next, err := target.Parse(location)
		if err != nil {
			return nil, newPluginWireError(rpcDenied, "redirect target is not a valid URL", "reason", "redirectNotAllowed")
		}
		if rule, listed = f.hosts.match(next); !listed {
			return nil, newPluginWireError(rpcDenied, "redirect leaves manifest.hosts", "reason", "redirectNotAllowed")
		}
		// 303 一律改成 GET;301 / 302 只有 POST 改。改成 GET 时不带正文。
		if resp.Status == http.StatusSeeOther || (method == http.MethodPost && (resp.Status == http.StatusMovedPermanently || resp.Status == http.StatusFound)) {
			method, body = http.MethodGet, nil
			header.Del("Content-Type")
		}
		// 跳到另一个主机时不把凭据带过去。
		if next.Host != target.Host {
			header.Del("Authorization")
			header.Del("Cookie")
		}
		// 带凭据占位符的请求头只跟着留在同一个源里的跳转走:协议、主机、端口有一样变了就不带。
		if next.Scheme != target.Scheme || next.Host != target.Host {
			for name, values := range header {
				if pluginHeaderCarriesSecret(values) {
					delete(header, name)
				}
			}
		}
		if hopSecrets, denied = f.secrets.vet(next, header, body, rule); denied != nil {
			return nil, denied
		}
		for _, name := range hopSecrets {
			if !slices.Contains(filled, name) {
				filled = append(filled, name)
			}
		}
		target = next
	}
}

func pluginIsRedirect(status int) bool {
	switch status {
	case http.StatusMovedPermanently, http.StatusFound, http.StatusSeeOther, http.StatusTemporaryRedirect, http.StatusPermanentRedirect:
		return true
	}
	return false
}

func pluginThrottledWireError(e *pluginThrottledError) *pluginWireError {
	return newPluginWireError(rpcThrottled, "this source is throttled", "reason", e.Reason, "retryAfterMs", max(e.RetryAfter.Milliseconds(), 1))
}

// pluginFetchFailure 把发请求那一步的错误换成错误码:ctx 先结束的按它结束的原因;地址段不许连、被挡下、应答太大各有
// 自己的码;别的都是连不上。
func pluginFetchFailure(ctx context.Context, err error) *pluginWireError {
	var throttled *pluginThrottledError
	switch {
	case ctx.Err() != nil:
		return pluginContextError(ctx)
	case errors.Is(err, errPluginAddressNotAllowed):
		return newPluginWireError(rpcDenied, "connection would reach an address this host may not use", "reason", "addressNotAllowed")
	case errors.Is(err, errPluginResponseTooLarge):
		return newPluginWireError(rpcResourceExhausted, "response body is larger than limits.maxResponseBytes", "limit", "responseBytes")
	case errors.As(err, &throttled):
		return pluginThrottledWireError(throttled)
	}
	return newPluginWireError(rpcTransportFailed, "request failed", "reason", "network")
}

// pluginContextError:一个 host/* 请求的 ctx 结束了,回哪个错误码。这一个请求自己超时是传输失败;所属任务到了截止是
// 过了截止;别的(调用被取消、连接收尾、plugin-host 自己取消)都是已取消。
func pluginContextError(ctx context.Context) *pluginWireError {
	switch cause := context.Cause(ctx); {
	case errors.Is(cause, errPluginFetchTimeout):
		return newPluginWireError(rpcTransportFailed, "request timed out", "reason", "timeout")
	case errors.Is(cause, errPluginCallDeadline):
		return newPluginWireError(rpcDeadlineExceeded, "task deadline exceeded")
	}
	return newPluginWireError(rpcCancelled, "cancelled")
}
