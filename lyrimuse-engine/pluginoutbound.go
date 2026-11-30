package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"time"
)

// 歌词源插件的网络出口和记账闸在生产里的那一份。一个插件一个 pluginOutbound,它同时是这个插件的 pluginHTTPDoer 和
// pluginFetchGate:
//   - 发请求走引擎统一的出站口 doHTTPTracked,ctx 上带这个插件的源标签:审计、在途名额、小时额度、熔断、后台暂停、
//     接口熔断都记在 `plugin:<id>` 名下,同一个主机上的内置源和别的插件不受它连累,它也不被别人的冷却拦;按主机的令牌桶
//     跟打同一个主机的所有来源共用。
//   - 冷却放在共享熔断器里这个来源的那一份状态上(进程内),小时额度放在出站闸的额度文件里(几个引擎进程共用),跟内置
//     联网源同一套存法;这个插件自己的令牌桶只在本进程里。
//   - 对方用应答头报每日额度时,剩得不多(pluginDayQuotaReserve)就只留给前台:后台请求不发,前台照发;记录跟内置来源
//     放在同一份每日额度文件里(sourcedayquota.go)。剩余为 0 时照旧由冷却停到重置时刻。
//   - 建立连接时拿真正要连的地址问清单那条规则许不许(pluginDialContext),不靠预先解析。
//
// 见 09 章决策 406。

// pluginDefaultUserAgent:插件没自己设 User-Agent 时用的。不带插件名。
func pluginDefaultUserAgent() string { return "Lyrimuse/" + clientVersion + " (custom source)" }

type pluginOutbound struct {
	// source:这个插件的源名(`plugin:<id>`)。
	source string
	// bucket:这个插件自己的令牌桶。只用 pluginLocalFetchGate 的令牌那一部分,它的冷却和额度不用。
	bucket *pluginLocalFetchGate
	// dayQuotaLogged:上一次为「每日额度剩得不多」打日志时的重置时刻(unix 秒):同一天的额度只打一行。
	dayQuotaLogged atomic.Int64
}

func newPluginOutbound(source string, limits pluginLimits) *pluginOutbound {
	return &pluginOutbound{source: source, bucket: newPluginLocalFetchGate(limits)}
}

// Admit:冷却读共享熔断器里这个来源的那一份;后台请求再看出站闸里它的小时额度、它的每日额度是不是剩得不多;最后取它
// 自己的令牌。小时额度在请求真的发出去时才扣(出站闸按跳数记)。
func (o *pluginOutbound) Admit(now time.Time, background bool, maxWait time.Duration) (time.Duration, *pluginThrottledError) {
	if left, cooling := sharedLyricSourceBreaker().coolingDown(o.source); cooling {
		return 0, &pluginThrottledError{Reason: pluginThrottleCooldown, RetryAfter: left}
	}
	if background {
		if wait := sharedHostGuard().sourceBudgetFreesIn(o.source); wait > 0 {
			return 0, &pluginThrottledError{Reason: pluginThrottleBudget, RetryAfter: wait}
		}
		if wait := o.dayQuotaFreesIn(now); wait > 0 {
			return 0, &pluginThrottledError{Reason: pluginThrottleBudget, RetryAfter: wait}
		}
	}
	return o.bucket.Admit(now, false, maxWait)
}

// dayQuotaFreesIn:这个插件的每日额度剩得不多、只留给前台时,离重置还有多久;够用、对方没报每日额度时返回 0。
func (o *pluginOutbound) dayQuotaFreesIn(now time.Time) time.Duration {
	resetAt, low := sourceDayQuotaLowUntil(o.source, pluginDayQuotaReserve, now)
	if !low {
		return 0
	}
	if o.dayQuotaLogged.Swap(resetAt.Unix()) != resetAt.Unix() {
		log.Printf("lyrics: source %s has little of its daily quota left, keeping it for foreground requests until %s", o.source, logClock(resetAt))
	}
	return resetAt.Sub(now)
}

func (o *pluginOutbound) Observe(now time.Time, status int, header http.Header) {
	if d, cool := pluginAnswerCooldown(status, header, now); cool {
		o.Cooldown(now, d)
	}
	if remaining, resetAt, ok := pluginDayQuotaLeft(header, now); ok {
		noteSourceDayQuotaLeft(o.source, remaining, resetAt, now, pluginDayQuotaReserve)
	}
}

func (o *pluginOutbound) Cooldown(_ time.Time, d time.Duration) {
	sharedLyricSourceBreaker().coolSource(o.source, pluginCooldownFor(d))
}

// Do 发一跳。请求算在这个出口自己的来源名下(req.Source 不另看)。出站闸没让它发出去时返回 *pluginThrottledError。
func (o *pluginOutbound) Do(ctx context.Context, req *pluginHTTPRequest) (*pluginHTTPResponse, error) {
	if req.AllowAddr == nil {
		return nil, errPluginAddressNotAllowed
	}
	// 主机写成 IP 字面量的(含 inet_aton 认的十进制、十六进制、八进制、缺段写法)当场按地址判:经代理发的请求由代理
	// 解析,拨号那一层看不到目标地址。
	if addr, literal := pluginLiteralAddr(req.URL.Hostname()); literal && !req.AllowAddr(addr) {
		return nil, errPluginAddressNotAllowed
	}
	ctx = withOutboundSourceTag(ctx, o.source)
	if req.Background {
		ctx = withBackgroundOutbound(ctx)
	}
	ctx = context.WithValue(ctx, pluginDialPolicyKey{}, &pluginDialPolicy{allow: req.AllowAddr, private: req.Private})
	var body io.Reader
	if len(req.Body) > 0 {
		body = bytes.NewReader(req.Body)
	}
	out, err := http.NewRequestWithContext(ctx, req.Method, req.URL.String(), body)
	if err != nil {
		return nil, err
	}
	for name, values := range req.Header {
		out.Header[name] = append([]string(nil), values...)
	}
	if out.Header.Get("User-Agent") == "" {
		out.Header.Set("User-Agent", pluginDefaultUserAgent())
	}
	// 凭据占位符到这一步才换成值:上面各层、任务的请求记录里看到的都只有占位符。
	if req.FillSecrets != nil {
		out.Header = req.FillSecrets(out.Header)
	}
	resp, err := doHTTPTracked(pluginHTTPClient, out)
	if err != nil {
		if ctx.Err() == nil && errors.Is(err, errHostGuarded) {
			return nil, o.heldBack(req, err)
		}
		return nil, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, int64(req.MaxBodyBytes)+1))
	if err != nil {
		return nil, err
	}
	if len(data) > req.MaxBodyBytes {
		return nil, errPluginResponseTooLarge
	}
	return &pluginHTTPResponse{Status: resp.StatusCode, Header: resp.Header, Body: data}, nil
}

// heldBack:出站闸没让这个请求发出去(err)时,告诉插件是哪一种、多久之后再试。按出站闸判的先后找还在生效的那一道。
func (o *pluginOutbound) heldBack(req *pluginHTTPRequest, err error) *pluginThrottledError {
	if errors.Is(err, errHostRateLimited) {
		return &pluginThrottledError{Reason: pluginThrottleRate, RetryAfter: hostGuardSourceHold}
	}
	guard, scope := sharedHostGuard(), o.source+" "
	held := func(until time.Time) *pluginThrottledError {
		return &pluginThrottledError{Reason: pluginThrottleCooldown, RetryAfter: until.Sub(guard.now())}
	}
	if until, open := guard.endpointOpenUntil(scope + guardEndpointKey(req.URL)); open {
		return held(until)
	}
	if left, cooling := sharedLyricSourceBreaker().coolingDown(o.source); cooling {
		return &pluginThrottledError{Reason: pluginThrottleCooldown, RetryAfter: left}
	}
	if req.Background {
		if until, paused := guard.backgroundPausedUntil(scope + guardHost(req.URL)); paused {
			return held(until)
		}
		if wait := guard.sourceBudgetFreesIn(o.source); wait > 0 {
			return &pluginThrottledError{Reason: pluginThrottleBudget, RetryAfter: wait}
		}
		if wait := o.dayQuotaFreesIn(guard.now()); wait > 0 {
			return &pluginThrottledError{Reason: pluginThrottleBudget, RetryAfter: wait}
		}
	}
	return &pluginThrottledError{Reason: pluginThrottleCooldown, RetryAfter: hostGuardSourceHold}
}

// pluginLiteralAddr:host 写的是不是一个 IP 地址。除了标准写法,也认 inet_aton 那几种 IPv4 写法(一到四段,每段十进制、
// 0x 开头的十六进制或 0 开头的八进制,最后一段填满剩下的字节):系统解析器和代理都会把它们当地址连。
func pluginLiteralAddr(host string) (netip.Addr, bool) {
	if addr, err := netip.ParseAddr(host); err == nil {
		return addr, true
	}
	parts := strings.Split(host, ".")
	if len(parts) > 4 {
		return netip.Addr{}, false
	}
	var value uint32
	for i, part := range parts {
		lower := strings.ToLower(part)
		if strings.Contains(part, "_") || strings.HasPrefix(lower, "0b") || strings.HasPrefix(lower, "0o") {
			return netip.Addr{}, false
		}
		n, err := strconv.ParseUint(part, 0, 32)
		if err != nil {
			return netip.Addr{}, false
		}
		// 前几段各占一个字节,最后一段占剩下的全部。
		if i < len(parts)-1 {
			if n > 0xff {
				return netip.Addr{}, false
			}
			value |= uint32(n) << (8 * (3 - i))
			continue
		}
		if n >= uint64(1)<<(8*(4-i)) {
			return netip.Addr{}, false
		}
		value |= uint32(n)
	}
	return netip.AddrFrom4([4]byte{byte(value >> 24), byte(value >> 16), byte(value >> 8), byte(value)}), true
}

type pluginDialPolicyKey struct{}

// pluginDialPolicy 是一跳请求建立连接时的规矩,挂在请求的 ctx 上,代理选择和拨号那两层读它。
type pluginDialPolicy struct {
	// allow:真正要连的那个地址许不许连。
	allow func(netip.Addr) bool
	// private:目标是清单里声明的本机 / 内网主机,只直连。
	private bool
	// proxied:这一跳经代理发。目标地址由代理解析,拨号那一层连的是代理,不拿 allow 判它。
	proxied atomic.Bool
}

func pluginDialPolicyFrom(ctx context.Context) *pluginDialPolicy {
	p, _ := ctx.Value(pluginDialPolicyKey{}).(*pluginDialPolicy)
	return p
}

// pluginHTTPTransport 是插件请求专用的传输层:连接池不跟内置源的共用(那边的连接建立时没过地址这一关),拨号换成
// pluginDialContext,别的照 DefaultTransport(连接池、HTTP/2、自己加 Accept-Encoding: gzip 并透明解压)。
var pluginHTTPTransport = func() *http.Transport {
	t := http.DefaultTransport.(*http.Transport).Clone()
	t.Proxy = pluginProxy
	t.DialContext = pluginDialContext
	return t
}()

// pluginHTTPClient:不跟随重定向(每一跳由 pluginFetcher 过了白名单再发),没有 cookie 罐,时限由请求的 ctx 管。
var pluginHTTPClient = &http.Client{
	Transport:     pluginHTTPTransport,
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
}

// pluginEnvProxy:环境变量里的代理设置。写成变量只为单测可换。
var pluginEnvProxy = http.ProxyFromEnvironment

// pluginProxy:声明成本机 / 内网的主机只直连;别的照环境变量里的代理设置,跟内置源直连那一路相同。
func pluginProxy(req *http.Request) (*url.URL, error) {
	policy := pluginDialPolicyFrom(req.Context())
	if policy == nil || policy.private {
		return nil, nil
	}
	proxy, err := pluginEnvProxy(req)
	if proxy != nil {
		policy.proxied.Store(true)
	}
	return proxy, err
}

// pluginDialContext 给插件的请求建立连接。解析照内置源那一套(系统 DNS 优先,不答才退到 DoH;声明成本机 / 内网的主机
// 只问系统),每个真正要连的地址在连之前先问这一跳的规矩许不许:解析出来的地址中途换了(DNS 重绑定)也照样拦得住。
// ctx 上没有规矩的请求不许从这里出去。
func pluginDialContext(ctx context.Context, network, addr string) (net.Conn, error) {
	policy := pluginDialPolicyFrom(ctx)
	if policy == nil {
		return nil, errPluginAddressNotAllowed
	}
	control := func(_, address string) error {
		target, err := netip.ParseAddrPort(address)
		if err != nil || !policy.allow(target.Addr()) {
			return errPluginAddressNotAllowed
		}
		return nil
	}
	if policy.proxied.Load() {
		control = nil
	}
	connect := func(ctx context.Context, network, addr string) (net.Conn, error) {
		return pluginDialConnect(ctx, network, addr, control)
	}
	if policy.private {
		return connect(ctx, network, addr)
	}
	return lyricSourceDialVia(ctx, network, addr, connect)
}

// pluginDialConnect 真正建立连接:addr 里是域名时由拨号器自己解析,每个要连的地址在连之前先过 control(nil 时不查)。
// 写成变量只为单测可换。
var pluginDialConnect = func(ctx context.Context, network, addr string, control func(network, address string) error) (net.Conn, error) {
	dialer := dohDialer()
	if control != nil {
		dialer.Control = func(network, address string, _ syscall.RawConn) error { return control(network, address) }
	}
	return dialer.DialContext(ctx, network, addr)
}
