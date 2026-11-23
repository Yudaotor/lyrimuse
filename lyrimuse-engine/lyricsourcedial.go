package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/http/httptrace"
	"sync"
	"sync/atomic"
	"time"
)

// ---- 歌词源的拨号:系统 DNS 优先,不答 / 查不到才退到 DoH ----
//
// 治的是系统 DNS 对歌词源域名不答、按 IP 直连却是通的这种网络(公司 VPN 下发的 DNS 就是这样),
// 见 09 章「六个源死在 DNS 这一步」。
//
// 顺序:先正常走系统 DNS,它失败了才问 DoH,系统 DNS 正常时就不该多打一次 1.1.1.1。所以:系统 DNS 正常 → 一个包都不多发;系统 DNS 报错(NXDOMAIN /
// SERVFAIL / 超时)→ dohLookup 拿 IP → 并发拨号(dohDialRaceWith);DoH 也没辄 → 把系统解析那条错误原样交回去,
// 传输层分类照旧认成 dns_failed。
//
// 三个细节:
//   - 系统解析给一个独立预算(lyricSourceSystemDNSBudget,2s):DNS 挂住不答时不能让它把
//     整个 http.Client.Timeout(4–8s)吃光,否则 DoH 永远轮不到。秒答的 NXDOMAIN 不受影响。
//   - 系统解析失败后记一个短期负缓存(lyricSourceSystemDNSFailTTL,60s):同一首歌一轮里网易云要打 4 个变体、
//     酷狗搜完还要取词,每次都白等 2s 就是十几秒;60 秒内直接走 DoH,期满再试系统 DNS,网络恢复就自动回到正常路径。
//   - DNS 轨迹要自己补:sourcebreaker.go 的传输层分类靠 httptrace 的 DNSStart / DNSDone 判"是不是死在解析"。
//     系统解析那一步是标准库自己触发钩子的;走到 DoH 之后标准库不知道,这里手动调 trace.DNSDone:DoH 解析成功
//     就报成功(此后连不上算 connect_failed,不是 dns_failed),DoH 也失败就报失败。负缓存跳过系统解析时连
//     DNSStart 也补上。
//
// 只改拨号的目标地址,不碰 TLS:crypto/tls 的 ServerName 来自 URL 里的域名,证书照常按域名严格校验
// (跟 curl --resolve 是同一个机制)。绝不能为了"连得上"去关 InsecureSkipVerify。

const (
	lyricSourceSystemDNSBudget  = 2 * time.Second
	lyricSourceSystemDNSFailTTL = 60 * time.Second
)

// 三个可注入点,只为单测(真实网络里没有可复现的"系统 DNS 不答"):生产路径永远是默认值。
var (
	lyricSourceSystemLookup = func(ctx context.Context, host string) ([]net.IPAddr, error) {
		return net.DefaultResolver.LookupIPAddr(ctx, host)
	}
	lyricSourceDoHLookup = dohLookup
	lyricSourceDial      = func(ctx context.Context, network, addr string) (net.Conn, error) {
		return dohDialer().DialContext(ctx, network, addr)
	}
)

// lyricSourceTransport 是 lyricHTTPClient 那些歌词源共用的直连
// Transport:DefaultTransport 的克隆(代理环境变量、连接池、HTTP/2 等一律照旧),只换拨号器。
// 经 sharedLyricSourceTransport / setSharedLyricSourceTransport 读写(原子指针,理由同 hostGuardSharedPtr)。
var lyricSourceTransportPtr atomic.Pointer[http.Transport]

func init() {
	t := http.DefaultTransport.(*http.Transport).Clone()
	t.DialContext = lyricSourceDialContext
	lyricSourceTransportPtr.Store(t)
}

func sharedLyricSourceTransport() *http.Transport { return lyricSourceTransportPtr.Load() }

// setSharedLyricSourceTransport 只给单测换掉传输层。
func setSharedLyricSourceTransport(t *http.Transport) { lyricSourceTransportPtr.Store(t) }

// lyricHTTPClient 是歌词源文件里造 client 的唯一入口(lyricsourcedial_test.go 用源码扫描钉着:
// 名单里那些文件不许再出现裸的 `&http.Client{`)。Timeout 语义跟原来的 `&http.Client{Timeout: d}`
// 完全一样,只是多了上面那套拨号,海外源另有直连失败后的代理重试(lyricSourceRoundTripper)。
func lyricHTTPClient(timeout time.Duration) *http.Client {
	return &http.Client{Timeout: timeout, Transport: lyricSourceRoundTripper{}}
}

// ---- 海外歌词源直连失败时经代理重试 ----
//
// 按请求的归源(outboundSourceFor;跟随重定向跳到别的主机、又没有显式源标签的那一跳按它自己的主机归):描述符带 ProxyFallback 的源
// (lyricSourceUsesProxyFallback)走 proxyFallbackTransport(直连优先,
// 直连不通改走「代理」设置里的代理,networkproxy.go),每台主机一份,走代理的粘性互不牵连;国内源和不认识的主机只直连:
// 经代理出境可能拿不到有版权的歌词。见 09 章决策 321。

type lyricSourceRoundTripper struct{}

func (lyricSourceRoundTripper) RoundTrip(req *http.Request) (*http.Response, error) {
	host := req.URL.Hostname()
	if !lyricSourceUsesProxyFallback(outboundSourceFor(req.Context(), guardHost(req.URL))) {
		return sharedLyricSourceTransport().RoundTrip(req)
	}
	return lyricSourceFallbackFor(host).RoundTrip(req)
}

// lyricSourceDirect 把直连那一半交给当下的 sharedLyricSourceTransport(单测会换掉它)。
type lyricSourceDirect struct{}

func (lyricSourceDirect) RoundTrip(req *http.Request) (*http.Response, error) {
	return sharedLyricSourceTransport().RoundTrip(req)
}

var (
	lyricSourceFallbacks sync.Map // host -> *proxyFallbackTransport
	lyricSourceViaProxy  = newFallbackProxyTransport(10 * time.Second)
)

func lyricSourceFallbackFor(host string) *proxyFallbackTransport {
	if t, ok := lyricSourceFallbacks.Load(host); ok {
		return t.(*proxyFallbackTransport)
	}
	t, _ := lyricSourceFallbacks.LoadOrStore(host, &proxyFallbackTransport{direct: lyricSourceDirect{}, viaProxy: lyricSourceViaProxy})
	return t.(*proxyFallbackTransport)
}

var (
	lyricSourceSystemDNSFailMu    sync.Mutex
	lyricSourceSystemDNSFailUntil = map[string]time.Time{}
	// 上次为这个域名打过"退到 DoH"日志的时间:常驻引擎在 VPN 下每 60 秒负缓存一过期就会
	// 重新失败一次,九个域名每分钟各一行是噪音,按域名 10 分钟最多记一行。
	lyricSourceSystemDNSLogAt = map[string]time.Time{}
)

const lyricSourceSystemDNSLogEvery = 10 * time.Minute

func lyricSourceSystemDNSRecentlyFailed(host string, now time.Time) bool {
	lyricSourceSystemDNSFailMu.Lock()
	defer lyricSourceSystemDNSFailMu.Unlock()
	return lyricSourceSystemDNSFailUntil[host].After(now)
}

// markLyricSourceSystemDNSFailed 记负缓存,返回这次要不要打日志(限频)。
func markLyricSourceSystemDNSFailed(host string, now time.Time) (shouldLog bool) {
	lyricSourceSystemDNSFailMu.Lock()
	defer lyricSourceSystemDNSFailMu.Unlock()
	lyricSourceSystemDNSFailUntil[host] = now.Add(lyricSourceSystemDNSFailTTL)
	if now.Sub(lyricSourceSystemDNSLogAt[host]) < lyricSourceSystemDNSLogEvery {
		return false
	}
	lyricSourceSystemDNSLogAt[host] = now
	return true
}

func lyricSourceDialContext(ctx context.Context, network, addr string) (net.Conn, error) {
	return lyricSourceDialVia(ctx, network, addr, func(ctx context.Context, network, addr string) (net.Conn, error) {
		return lyricSourceDial(ctx, network, addr)
	})
}

// lyricSourceDialVia 是上面那套「系统 DNS 优先、不答才退到 DoH」的拨号,真正建立连接的那一步由 dial 做:addr 可能是
// 「域名:端口」(系统 DNS 正常时,由它自己再解析)或「IP:端口」。
func lyricSourceDialVia(ctx context.Context, network, addr string, dial func(ctx context.Context, network, addr string) (net.Conn, error)) (net.Conn, error) {
	host, port, err := net.SplitHostPort(addr)
	if err != nil || net.ParseIP(host) != nil {
		// 拆不开 / 本来就是 IP:没有解析这一步,原样交给标准拨号器。
		return dial(ctx, network, addr)
	}
	trace := httptrace.ContextClientTrace(ctx)
	now := time.Now()
	var sysErr error
	if !lyricSourceSystemDNSRecentlyFailed(host, now) {
		lookupCtx, cancel := context.WithTimeout(ctx, lyricSourceSystemDNSBudget)
		addrs, lerr := lyricSourceSystemLookup(lookupCtx, host)
		cancel()
		if lerr == nil && len(addrs) > 0 {
			// 系统 DNS 正常:走标准拨号器(它会再解析一次,命中系统缓存,并对多地址做 Happy
			// Eyeballs)—— 这就是改动之前的路径,一个字节都不多。
			return dial(ctx, network, addr)
		}
		// 调用方取消了(这一轮截止到了、用户停了、切歌了):解析没问完,不是系统 DNS 坏了。别记负缓存 ——
		// 记上的话接下来 60 秒这台主机的请求全都绕去 DoH,而 DoH 端点在国内常常不通。
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		if lerr == nil {
			lerr = &net.DNSError{Err: "no addresses", Name: host, IsNotFound: true}
		}
		sysErr = lerr
		if markLyricSourceSystemDNSFailed(host, now) {
			log.Printf("dns: system resolver failed for %s (%v), falling back to DoH for %s", host, lerr, lyricSourceSystemDNSFailTTL)
		}
	} else {
		// 负缓存命中、跳过了系统解析:标准库没机会触发 DNSStart,自己补上,否则传输层分类看不到
		// "这次有解析阶段"。
		sysErr = &net.DNSError{Err: "system resolver failed recently, using DoH", Name: host}
		if trace != nil && trace.DNSStart != nil {
			trace.DNSStart(httptrace.DNSStartInfo{Host: host})
		}
	}

	ips := lyricSourceDoHLookup(ctx, host)
	if len(ips) == 0 {
		if trace != nil && trace.DNSDone != nil {
			trace.DNSDone(httptrace.DNSDoneInfo{Err: sysErr})
		}
		return nil, fmt.Errorf("%w (DoH 也没解析出地址)", sysErr)
	}
	if trace != nil && trace.DNSDone != nil {
		addrs := make([]net.IPAddr, 0, len(ips))
		for _, ip := range ips {
			if parsed := net.ParseIP(ip); parsed != nil {
				addrs = append(addrs, net.IPAddr{IP: parsed})
			}
		}
		trace.DNSDone(httptrace.DNSDoneInfo{Addrs: addrs})
	}
	conn, raceErr := dohDialRaceWith(ctx, dial, network, ips, port)
	if conn != nil {
		return conn, nil
	}
	if raceErr == nil {
		raceErr = errors.New("no address dialed")
	}
	// 解析成功(靠 DoH)但地址连不上:这是连接层的失败,不再把系统解析那条错误包进来,
	// 免得传输层分类顺着错误链又认成 dns_failed。
	return nil, fmt.Errorf("dial %s via DoH-resolved %v: %w", host, ips, raceErr)
}
