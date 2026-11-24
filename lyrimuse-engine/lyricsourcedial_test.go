package main

import (
	"context"
	"errors"
	"net"
	"net/http/httptrace"
	"os"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"
)

// 歌词源拨号:系统 DNS 优先、不答才退 DoH(lyricsourcedial.go)。真实网络里没有
// 可复现的"系统 DNS 不答",三个注入点全换成假的,连接用 net.Pipe 造。

type dialProbe struct {
	// mu 护 dialCalls / dialedAddrs / racing / settled:DoH 那条会对几个地址并发拨号,拨号桩跑在各自的 goroutine 上。
	mu                            sync.Mutex
	sysCalls, dohCalls, dialCalls int
	dialedAddrs                   []string
	// racing:DoH 桩交出去、拨号桩还没见到的地址各欠几次;settled 在欠的清零时关掉。并发拨号里输掉的那几路可能在调用
	// 返回之后才拨到,而三个注入点是包级变量:探针撤掉之后才到的那一次会数进下一条用例的探针,或者撞上出站守卫。
	// 所以撤探针之前先等它们拨完(installDialProbe 的收尾)。见 09 章决策 414。
	racing  map[string]int
	settled chan struct{}
	// holdDial:拨到这个 host:port 时先等这根管道关掉,用来造「调用返回了、输掉的那一路还没拨到」。装探针之后不改。
	holdDial map[string]chan struct{}
	sysErr   error
	sysAddrs []net.IPAddr
	dohIPs   []string
	dialErr  error
}

// dialProbeSettleWait:撤探针之前等输掉的那几路拨到的时限。正常是立刻;等满了说明有地址压根没拨。
const dialProbeSettleWait = 10 * time.Second

// racingDialsSettled:DoH 桩交出去的地址是不是都拨到了;还没有就最多等 wait。
func (p *dialProbe) racingDialsSettled(wait time.Duration) bool {
	p.mu.Lock()
	settled := p.settled
	p.mu.Unlock()
	if settled == nil {
		return true
	}
	select {
	case <-settled:
		return true
	default:
	}
	if wait <= 0 {
		return false
	}
	timer := time.NewTimer(wait)
	defer timer.Stop()
	select {
	case <-settled:
		return true
	case <-timer.C:
		return false
	}
}

func installDialProbe(t *testing.T, p *dialProbe) {
	t.Helper()
	savedSys, savedDoH, savedDial := lyricSourceSystemLookup, lyricSourceDoHLookup, lyricSourceDial
	lyricSourceSystemDNSFailMu.Lock()
	savedFail := lyricSourceSystemDNSFailUntil
	lyricSourceSystemDNSFailUntil = map[string]time.Time{}
	lyricSourceSystemDNSFailMu.Unlock()
	t.Cleanup(func() {
		if !p.racingDialsSettled(dialProbeSettleWait) {
			t.Error("DoH 桩交出去的地址没有全部拨到:撤掉探针之后才到的拨号会落到别的用例头上")
		}
		lyricSourceSystemLookup, lyricSourceDoHLookup, lyricSourceDial = savedSys, savedDoH, savedDial
		lyricSourceSystemDNSFailMu.Lock()
		lyricSourceSystemDNSFailUntil = savedFail
		lyricSourceSystemDNSFailMu.Unlock()
	})
	lyricSourceSystemLookup = func(context.Context, string) ([]net.IPAddr, error) {
		p.sysCalls++
		return p.sysAddrs, p.sysErr
	}
	lyricSourceDoHLookup = func(context.Context, string) []string {
		p.dohCalls++
		p.mu.Lock()
		for _, ip := range p.dohIPs {
			if p.racing == nil {
				p.racing = map[string]int{}
			}
			if p.settled == nil {
				p.settled = make(chan struct{})
			}
			p.racing[ip]++
		}
		p.mu.Unlock()
		return p.dohIPs
	}
	lyricSourceDial = func(_ context.Context, _, addr string) (net.Conn, error) {
		if gate := p.holdDial[addr]; gate != nil {
			<-gate
		}
		p.mu.Lock()
		p.dialCalls++
		p.dialedAddrs = append(p.dialedAddrs, addr)
		if host, _, err := net.SplitHostPort(addr); err == nil && p.racing[host] > 0 {
			if p.racing[host]--; p.racing[host] == 0 {
				delete(p.racing, host)
			}
			if len(p.racing) == 0 {
				close(p.settled)
				p.settled = nil
			}
		}
		p.mu.Unlock()
		if p.dialErr != nil {
			return nil, p.dialErr
		}
		c1, c2 := net.Pipe()
		go c2.Close()
		return c1, nil
	}
}

type traceProbe struct {
	starts, dones int
	lastDoneErr   error
	lastAddrs     int
}

func (tp *traceProbe) ctx() context.Context {
	return httptrace.WithClientTrace(context.Background(), &httptrace.ClientTrace{
		DNSStart: func(httptrace.DNSStartInfo) { tp.starts++ },
		DNSDone: func(i httptrace.DNSDoneInfo) {
			tp.dones++
			tp.lastDoneErr = i.Err
			tp.lastAddrs = len(i.Addrs)
		},
	})
}

// 系统 DNS 正常:走标准拨号(带域名),DoH 一次都不问 —— 改动前的路径逐位不变。
func TestLyricSourceDial_SystemDNSHealthyNeverTouchesDoH(t *testing.T) {
	p := &dialProbe{sysAddrs: []net.IPAddr{{IP: net.ParseIP("1.2.3.4")}}}
	installDialProbe(t, p)
	conn, err := lyricSourceDialContext(context.Background(), "tcp", "music.163.com:443")
	if err != nil {
		t.Fatal(err)
	}
	conn.Close()
	if p.sysCalls != 1 || p.dohCalls != 0 {
		t.Fatalf("sys=%d doh=%d,系统 DNS 正常时不该问 DoH", p.sysCalls, p.dohCalls)
	}
	if len(p.dialedAddrs) != 1 || p.dialedAddrs[0] != "music.163.com:443" {
		t.Fatalf("应按域名交给标准拨号器,实际 %v", p.dialedAddrs)
	}
}

// 系统 DNS NXDOMAIN → 问 DoH → 并发拨 DoH 给的地址;轨迹上 DNSDone 报成功(此后连不上是 connect 不是 dns)。
func TestLyricSourceDial_FallsBackToDoHWhenSystemDNSFails(t *testing.T) {
	p := &dialProbe{
		sysErr: &net.DNSError{Err: "no such host", Name: "c.y.qq.com", IsNotFound: true},
		dohIPs: []string{"129.226.103.212", "129.226.103.11"},
	}
	installDialProbe(t, p)
	tp := &traceProbe{}
	conn, err := lyricSourceDialContext(tp.ctx(), "tcp", "c.y.qq.com:443")
	if err != nil {
		t.Fatal(err)
	}
	conn.Close()
	if p.dohCalls != 1 {
		t.Fatalf("应问一次 DoH,实际 %d", p.dohCalls)
	}
	// 输掉的那路拨号可能还在收尾,读之前拿锁。
	p.mu.Lock()
	dialed := append([]string(nil), p.dialedAddrs...)
	p.mu.Unlock()
	for _, a := range dialed {
		if !strings.HasSuffix(a, ":443") || strings.Contains(a, "c.y.qq.com") {
			t.Fatalf("应拨 DoH 解析出的 IP:443,实际 %v", dialed)
		}
	}
	if tp.dones == 0 || tp.lastDoneErr != nil || tp.lastAddrs != 2 {
		t.Fatalf("DoH 解析成功应在轨迹上报 DNSDone(无错、2 个地址),实际 dones=%d err=%v addrs=%d", tp.dones, tp.lastDoneErr, tp.lastAddrs)
	}
	// 负缓存:60 秒内第二次不再问系统 DNS,但要补 DNSStart。
	tp2 := &traceProbe{}
	conn, err = lyricSourceDialContext(tp2.ctx(), "tcp", "c.y.qq.com:443")
	if err != nil {
		t.Fatal(err)
	}
	conn.Close()
	if p.sysCalls != 1 {
		t.Fatalf("负缓存期内不该再问系统 DNS,实际 sys=%d", p.sysCalls)
	}
	if tp2.starts != 1 || tp2.dones != 1 {
		t.Fatalf("跳过系统解析时要自己补 DNSStart/DNSDone,实际 starts=%d dones=%d", tp2.starts, tp2.dones)
	}
}

// 系统 DNS 失败、DoH 也空:返回的错误链里保留 *net.DNSError,轨迹 DNSDone 带错 → 传输层分类认成 dns_failed。
func TestLyricSourceDial_BothFailKeepsDNSError(t *testing.T) {
	sysErr := &net.DNSError{Err: "i/o timeout", Name: "lrclib.net", IsTimeout: true}
	p := &dialProbe{sysErr: sysErr}
	installDialProbe(t, p)
	tp := &traceProbe{}
	_, err := lyricSourceDialContext(tp.ctx(), "tcp", "lrclib.net:443")
	if err == nil {
		t.Fatal("两边都失败竟然成功")
	}
	var dnsErr *net.DNSError
	if !errors.As(err, &dnsErr) {
		t.Fatalf("错误链应保留 DNSError,实际 %v", err)
	}
	if tp.lastDoneErr == nil {
		t.Fatal("DoH 也失败时轨迹 DNSDone 应带错")
	}
	if p.dialCalls != 0 {
		t.Fatal("没有地址不该拨号")
	}
	if got := classifyLyricSourceTransportFailure(err, 0, transportTrace{dnsStarted: true, dnsDone: true, dnsErr: tp.lastDoneErr}); got != lyricFailureReasonDNSFailed {
		t.Fatalf("分类应为 dns_failed,实际 %q", got)
	}
}

// DoH 解析成功但地址拨不通:错误链**不**带 DNSError,轨迹 DNSDone 无错 → connect_failed,不是 dns_failed。
func TestLyricSourceDial_DoHResolvedButUnreachableIsConnectFailure(t *testing.T) {
	p := &dialProbe{
		sysErr:  &net.DNSError{Err: "no such host", Name: "mobilecdn.kugou.com", IsNotFound: true},
		dohIPs:  []string{"43.174.172.213"},
		dialErr: errors.New("connect: connection refused"),
	}
	installDialProbe(t, p)
	tp := &traceProbe{}
	_, err := lyricSourceDialContext(tp.ctx(), "tcp", "mobilecdn.kugou.com:80")
	if err == nil {
		t.Fatal("拨不通竟然成功")
	}
	var dnsErr *net.DNSError
	if errors.As(err, &dnsErr) {
		t.Fatalf("DoH 已解析成功,错误链不该再带 DNSError:%v", err)
	}
	if got := classifyLyricSourceTransportFailure(err, 0, transportTrace{dnsStarted: true, dnsDone: true, dnsErr: tp.lastDoneErr}); got != lyricFailureReasonConnectFailed {
		t.Fatalf("分类应为 connect_failed,实际 %q", got)
	}
}

// 并发拨号里输掉的那一路在调用返回之后才拨到时,探针知道还欠着一次;等它拨到才算收完。
func TestDialProbeWaitsForRacingDials(t *testing.T) {
	gate := make(chan struct{})
	p := &dialProbe{
		sysErr:   &net.DNSError{Err: "no such host", Name: "lyrics.example", IsNotFound: true},
		dohIPs:   []string{"192.0.2.1", "192.0.2.2"},
		holdDial: map[string]chan struct{}{"192.0.2.2:443": gate},
	}
	installDialProbe(t, p)
	release := sync.OnceFunc(func() { close(gate) })
	t.Cleanup(release)
	if !p.racingDialsSettled(0) {
		t.Fatal("还没问过 DoH,不欠拨号")
	}
	conn, err := lyricSourceDialContext(context.Background(), "tcp", "lyrics.example:443")
	if err != nil {
		t.Fatal(err)
	}
	conn.Close()
	if p.racingDialsSettled(0) || p.racingDialsSettled(time.Millisecond) {
		t.Fatal("输掉的那一路还没拨到,不该算收完")
	}
	release()
	if !p.racingDialsSettled(dialProbeSettleWait) {
		t.Fatal("放行之后输掉的那一路该拨到")
	}
	p.mu.Lock()
	calls, dialed := p.dialCalls, append([]string(nil), p.dialedAddrs...)
	p.mu.Unlock()
	if calls != 2 || len(dialed) != 2 || dialed[0] != "192.0.2.1:443" || dialed[1] != "192.0.2.2:443" {
		t.Fatalf("两个地址各拨一次、输掉的那一路在后:%d %v", calls, dialed)
	}
	// 同一个地址欠两次:拨到一次还不算收完。
	p2 := &dialProbe{dohIPs: []string{"192.0.2.3"}}
	installDialProbe(t, p2)
	lyricSourceDoHLookup(context.Background(), "a.example")
	lyricSourceDoHLookup(context.Background(), "b.example")
	if _, err := lyricSourceDial(context.Background(), "tcp", "192.0.2.3:443"); err != nil || p2.racingDialsSettled(0) {
		t.Fatalf("欠两次只拨到一次,不该算收完:%v", err)
	}
	// 不是 DoH 给的地址不抵账。
	if _, err := lyricSourceDial(context.Background(), "tcp", "192.0.2.9:443"); err != nil || p2.racingDialsSettled(0) {
		t.Fatalf("别的地址不抵账:%v", err)
	}
	if _, err := lyricSourceDial(context.Background(), "tcp", "192.0.2.3:443"); err != nil || !p2.racingDialsSettled(0) {
		t.Fatalf("两次都拨到才算收完:%v", err)
	}
}

// 目标本来就是 IP:不解析、不问 DoH,直接拨。
func TestLyricSourceDial_IPLiteralBypassesResolution(t *testing.T) {
	p := &dialProbe{}
	installDialProbe(t, p)
	conn, err := lyricSourceDialContext(context.Background(), "tcp", "127.0.0.1:9")
	if err != nil {
		t.Fatal(err)
	}
	conn.Close()
	if p.sysCalls != 0 || p.dohCalls != 0 || p.dialCalls != 1 {
		t.Fatalf("sys=%d doh=%d dial=%d", p.sysCalls, p.dohCalls, p.dialCalls)
	}
}

// 源码级守卫:下面这些歌词源文件里不许再出现裸的 `&http.Client{` —— 那样造出来的 client 走
// DefaultTransport,没有 DoH 兜底,VPN 那种 DNS 不答的场景下这个源就又"静默消失"了。
func TestLyricSourceFilesUseLyricHTTPClient(t *testing.T) {
	files := []string{"netease.go", "qq.go", "kugou.go", "lrclib.go", "kuwo.go", "migu.go", "amllttml.go", "ytmusic.go",
		"soda.go", "sodaalbum.go", "deezer.go", "qqfallback.go", "neteasefallback.go", "kugoufallback.go"}
	raw := regexp.MustCompile(`&http\.Client\{`)
	seen := 0
	for _, f := range files {
		src, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		if raw.Match(src) {
			t.Errorf("%s 里有裸的 &http.Client{ —— 改用 lyricHTTPClient(timeout)", f)
		}
		seen += strings.Count(string(src), "lyricHTTPClient(")
	}
	if seen == 0 {
		t.Fatal("一个 lyricHTTPClient( 都没扫到 —— 守卫失效")
	}
	// lyricHTTPClient 必须真的挂了自定义拨号器,否则等于没改。
	if sharedLyricSourceTransport().DialContext == nil {
		t.Fatal("lyricSourceTransport 没有自定义 DialContext")
	}
}

// 调用方取消导致的解析失败不记负缓存:下一次正常请求照旧先问系统 DNS,不绕去 DoH。
func TestLyricSourceDial_CancelledLookupDoesNotPoisonSystemDNS(t *testing.T) {
	p := &dialProbe{sysErr: context.Canceled, dohIPs: []string{"5.6.7.8"}}
	installDialProbe(t, p)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := lyricSourceDialContext(ctx, "tcp", "lyrics.example:443"); !errors.Is(err, context.Canceled) {
		t.Fatalf("取消的请求应当交回取消错误: %v", err)
	}
	if p.dohCalls != 0 {
		t.Fatalf("取消的请求不该再去问 DoH: %d", p.dohCalls)
	}
	if lyricSourceSystemDNSRecentlyFailed("lyrics.example", time.Now()) {
		t.Fatal("取消不该记成系统 DNS 失败")
	}
	p.sysErr, p.sysAddrs = nil, []net.IPAddr{{IP: net.ParseIP("1.2.3.4")}}
	conn, err := lyricSourceDialContext(context.Background(), "tcp", "lyrics.example:443")
	if err != nil || conn == nil {
		t.Fatalf("下一次正常请求应当走系统 DNS: %v", err)
	}
	conn.Close()
	if p.sysCalls != 2 || p.dohCalls != 0 {
		t.Fatalf("sys=%d doh=%d, want 2/0", p.sysCalls, p.dohCalls)
	}
}

// 真正的解析失败(调用方没取消)照旧记负缓存、退 DoH。
func TestLyricSourceDial_RealLookupFailureStillFallsBack(t *testing.T) {
	p := &dialProbe{sysErr: &net.DNSError{Err: "server misbehaving", Name: "lyrics.example"}, dohIPs: []string{"5.6.7.8"}}
	installDialProbe(t, p)
	conn, err := lyricSourceDialContext(context.Background(), "tcp", "lyrics.example:443")
	if err != nil || conn == nil {
		t.Fatalf("应当靠 DoH 连上: %v", err)
	}
	conn.Close()
	if !lyricSourceSystemDNSRecentlyFailed("lyrics.example", time.Now()) || p.dohCalls != 1 {
		t.Fatalf("真失败应当记负缓存并问 DoH: doh=%d", p.dohCalls)
	}
}
