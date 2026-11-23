package main

import (
	"bytes"
	"compress/gzip"
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// pluginFakeNet 是插件请求那条传输层底下的假网络:域名每次解析给哪些地址、哪个地址连到哪台测试服务器都照表来,
// 真正的连接只连回环上的 httptest 服务器。过不过地址那一关照生产的写法:每个要连的地址连之前先问 control。
type pluginFakeNet struct {
	mu sync.Mutex
	// answers:域名 → 第几次解析给哪些地址;用完之后一直给最后一组。
	answers map[string][][]string
	// routes:地址 → 连到哪台测试服务器(它监听的「主机:端口」)。
	routes map[string]string
	// doh:DoH 对各域名答什么(系统 DNS 答不出时才会被问);dohAsked:被问过的域名。
	doh      map[string][]string
	dohAsked []string
	// lookups / connected / refused:各域名被解析了几次;放行并连上的地址;被 control 拒掉的地址。
	lookups            map[string]int
	connected, refused []string
}

func (n *pluginFakeNet) resolve(host string) []string {
	n.mu.Lock()
	defer n.mu.Unlock()
	seq := n.answers[host]
	if len(seq) == 0 {
		return nil
	}
	i := min(n.lookups[host], len(seq)-1)
	n.lookups[host]++
	return seq[i]
}

func (n *pluginFakeNet) note(list *[]string, addr string) {
	n.mu.Lock()
	*list = append(*list, addr)
	n.mu.Unlock()
}

func (n *pluginFakeNet) snapshot() (connected, refused []string) {
	n.mu.Lock()
	defer n.mu.Unlock()
	return slices.Clone(n.connected), slices.Clone(n.refused)
}

// usePluginFakeNet 把系统 DNS、DoH、插件传输层的拨号都换成假网络,测完换回,并关掉传输层里留着的连接。
func usePluginFakeNet(t *testing.T) *pluginFakeNet {
	t.Helper()
	n := &pluginFakeNet{answers: map[string][][]string{}, routes: map[string]string{}, lookups: map[string]int{}, doh: map[string][]string{}}
	sysLookup, doh, connect := lyricSourceSystemLookup, lyricSourceDoHLookup, pluginDialConnect
	lyricSourceSystemLookup = func(_ context.Context, host string) ([]net.IPAddr, error) {
		ips := n.resolve(host)
		if len(ips) == 0 {
			return nil, &net.DNSError{Err: "no such host", Name: host, IsNotFound: true}
		}
		out := make([]net.IPAddr, 0, len(ips))
		for _, ip := range ips {
			out = append(out, net.IPAddr{IP: net.ParseIP(ip)})
		}
		return out, nil
	}
	lyricSourceDoHLookup = func(_ context.Context, host string) []string {
		n.mu.Lock()
		defer n.mu.Unlock()
		n.dohAsked = append(n.dohAsked, host)
		return n.doh[host]
	}
	pluginDialConnect = func(ctx context.Context, network, addr string, control func(network, address string) error) (net.Conn, error) {
		host, port, err := net.SplitHostPort(addr)
		if err != nil {
			return nil, err
		}
		ips := []string{host}
		if net.ParseIP(host) == nil {
			ips = n.resolve(host)
		}
		var last error = &net.DNSError{Err: "no such host", Name: host, IsNotFound: true}
		for _, ip := range ips {
			target := net.JoinHostPort(ip, port)
			if control != nil {
				if err := control(network, target); err != nil {
					n.note(&n.refused, ip)
					last = &net.OpError{Op: "dial", Net: network, Err: err}
					continue
				}
			}
			n.mu.Lock()
			real := n.routes[ip]
			n.mu.Unlock()
			if real == "" {
				last = &net.OpError{Op: "dial", Net: network, Err: errors.New("connection refused")}
				continue
			}
			n.note(&n.connected, ip)
			return (&net.Dialer{}).DialContext(ctx, network, real)
		}
		return nil, last
	}
	t.Cleanup(func() {
		lyricSourceSystemLookup, lyricSourceDoHLookup, pluginDialConnect = sysLookup, doh, connect
		pluginHTTPTransport.CloseIdleConnections()
	})
	return n
}

// serve 起一台测试服务器,把 host 解析到 ip、ip 连到它。
func (n *pluginFakeNet) serve(t *testing.T, host, ip string, handler http.HandlerFunc) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)
	n.mu.Lock()
	if host != "" {
		n.answers[host] = [][]string{{ip}}
	}
	n.routes[ip] = srv.Listener.Addr().String()
	n.mu.Unlock()
	return srv
}

// counting 包一层,数这台服务器收到了几个请求。
func counting(hits *atomic.Int32, handler http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		handler(w, r)
	}
}

func (n *pluginFakeNet) askedDoH() []string {
	n.mu.Lock()
	defer n.mu.Unlock()
	return slices.Clone(n.dohAsked)
}

func (n *pluginFakeNet) lookupCount(host string) int {
	n.mu.Lock()
	defer n.mu.Unlock()
	return n.lookups[host]
}

func (n *pluginFakeNet) answer(host string, rounds ...[]string) {
	n.mu.Lock()
	n.answers[host] = rounds
	n.mu.Unlock()
}

const pluginTestSource = "plugin:org.example.net"

// pluginHop 造一跳请求,地址那一关照 hosts 里命中的那条清单规则判。
func pluginHop(t *testing.T, method, rawURL string, hosts ...string) *pluginHTTPRequest {
	t.Helper()
	u, err := url.Parse(rawURL)
	if err != nil {
		t.Fatal(err)
	}
	var rules pluginHostRules
	for _, h := range hosts {
		rule, bad := parsePluginHostRule(h)
		if bad != nil {
			t.Fatalf("清单规则 %q: %v", h, bad)
		}
		rules = append(rules, rule)
	}
	rule, listed := rules.match(u)
	if !listed {
		t.Fatalf("%s 不在白名单 %v 里", rawURL, hosts)
	}
	return &pluginHTTPRequest{
		Method: method, URL: u, Header: http.Header{}, MaxBodyBytes: 1 << 20,
		AllowAddr: rule.allowsAddr, Private: rule.Private, Source: pluginTestSource,
	}
}

func pluginTestLimits() pluginLimits {
	return pluginLimits{MaxResponseBytes: 1 << 20, MaxRequestsPerCall: 8, FetchTop: 3, RatePerSec: 1}
}

// 一跳请求的样子:只发这一跳、不跟随重定向;不存也不带 cookie;没设 User-Agent 时用不带插件名的默认值;自己加
// Accept-Encoding 并解压;请求头、方法、正文照给的发。
func TestPluginOutboundSendsOneHopWithoutCookiesOrRedirects(t *testing.T) {
	useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	fake := usePluginFakeNet(t)
	var mu sync.Mutex
	var seen []*http.Request
	var bodies []string
	fake.serve(t, "lyrics.example.test", "203.0.113.10", func(w http.ResponseWriter, r *http.Request) {
		var body bytes.Buffer
		body.ReadFrom(r.Body)
		mu.Lock()
		seen, bodies = append(seen, r), append(bodies, body.String())
		mu.Unlock()
		w.Header().Add("Set-Cookie", "session=abc")
		w.Header().Add("Set-Cookie", "theme=dark")
		if r.URL.Path == "/start" {
			w.Header().Set("Location", "/next")
			w.WriteHeader(http.StatusFound)
			fmt.Fprint(w, "moved")
			return
		}
		if strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
			w.Header().Set("Content-Encoding", "gzip")
			zw := gzip.NewWriter(w)
			fmt.Fprint(zw, "hello, plain text")
			zw.Close()
			return
		}
		fmt.Fprint(w, "not compressed")
	})
	out := newPluginOutbound(pluginTestSource, pluginTestLimits())

	first, err := out.Do(context.Background(), pluginHop(t, http.MethodGet, "http://lyrics.example.test/start", "http://lyrics.example.test"))
	if err != nil {
		t.Fatal(err)
	}
	if first.Status != http.StatusFound || first.Header.Get("Location") != "/next" || string(first.Body) != "moved" {
		t.Errorf("3xx 该原样交回、不跟随:%d %q %q", first.Status, first.Header.Get("Location"), first.Body)
	}
	if got := first.Header.Values("Set-Cookie"); !slices.Equal(got, []string{"session=abc", "theme=dark"}) {
		t.Errorf("Set-Cookie 的每个值都该交回:%v", got)
	}
	post := pluginHop(t, http.MethodPost, "http://lyrics.example.test/lyrics?id=7", "http://lyrics.example.test")
	post.Header.Set("User-Agent", "fixture/1")
	post.Header.Set("X-Token", "t-1")
	post.Body = []byte(`{"q":1}`)
	second, err := out.Do(context.Background(), post)
	if err != nil {
		t.Fatal(err)
	}
	if string(second.Body) != "hello, plain text" || second.Header.Get("Content-Encoding") != "" {
		t.Errorf("压缩的应答该解开再交回:%q,Content-Encoding %q", second.Body, second.Header.Get("Content-Encoding"))
	}
	mu.Lock()
	defer mu.Unlock()
	if len(seen) != 2 {
		t.Fatalf("两跳各发一次、重定向不跟,服务器该收到 2 个请求,收到 %d 个", len(seen))
	}
	if got := seen[0].Header.Get("User-Agent"); got != "Lyrimuse/"+clientVersion+" (custom source)" || strings.Contains(got, "org.example") {
		t.Errorf("默认的 User-Agent = %q", got)
	}
	if got := seen[0].Header.Get("Accept-Encoding"); got != "gzip" {
		t.Errorf("Accept-Encoding 该由出口自己加:%q", got)
	}
	for i, r := range seen {
		if c := r.Header.Get("Cookie"); c != "" {
			t.Errorf("第 %d 个请求带了 cookie %q:上一个应答的 Set-Cookie 不该被存下来再带上", i+1, c)
		}
	}
	if r := seen[1]; r.Method != http.MethodPost || r.URL.RequestURI() != "/lyrics?id=7" || r.Header.Get("User-Agent") != "fixture/1" ||
		r.Header.Get("X-Token") != "t-1" || bodies[1] != `{"q":1}` {
		t.Errorf("方法、地址、请求头、正文该照给的发:%s %s %v %q", r.Method, r.URL.RequestURI(), r.Header, bodies[1])
	}
	if pluginHTTPClient.Jar != nil || pluginHTTPClient.Transport != pluginHTTPTransport || pluginHTTPTransport.DisableCompression {
		t.Error("插件的 http.Client 不该有 cookie 罐,传输层要自己处理压缩")
	}
	if pluginHTTPTransport == sharedLyricSourceTransport() || pluginHTTPTransport == http.DefaultTransport {
		t.Error("插件的传输层(连接池)不跟内置源的共用")
	}
}

// 应答体的上限按解压后的字节算:正好到上限照收,多一个字节就是 errPluginResponseTooLarge。
func TestPluginOutboundCapsTheDecompressedBody(t *testing.T) {
	useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	fake := usePluginFakeNet(t)
	fake.serve(t, "lyrics.example.test", "203.0.113.10", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Encoding", "gzip")
		zw := gzip.NewWriter(w)
		zw.Write(bytes.Repeat([]byte("a"), 4096))
		zw.Close()
	})
	out := newPluginOutbound(pluginTestSource, pluginTestLimits())
	for limit, wantErr := range map[int]error{4096: nil, 4095: errPluginResponseTooLarge, 100: errPluginResponseTooLarge} {
		req := pluginHop(t, http.MethodGet, fmt.Sprintf("http://lyrics.example.test/big?limit=%d", limit), "http://lyrics.example.test")
		req.MaxBodyBytes = limit
		resp, err := out.Do(context.Background(), req)
		if !errors.Is(err, wantErr) || (wantErr == nil && len(resp.Body) != 4096) {
			t.Errorf("上限 %d:得到 %v(期望 %v)", limit, err, wantErr)
		}
	}
}

// ctx 结束时请求中止,返回的是 ctx 的错误;熔断器不把取消记成这个来源的失败。
func TestPluginOutboundAbortsWhenTheContextEnds(t *testing.T) {
	useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	fake := usePluginFakeNet(t)
	arrived, release := make(chan struct{}, 4), make(chan struct{})
	fake.serve(t, "lyrics.example.test", "203.0.113.10", func(w http.ResponseWriter, r *http.Request) {
		arrived <- struct{}{}
		select {
		case <-release:
		case <-r.Context().Done():
		}
	})
	defer close(release)
	out := newPluginOutbound(pluginTestSource, pluginTestLimits())
	for range lyricSourceBreakerTripAfter + 1 {
		ctx, cancel := context.WithCancel(context.Background())
		done := make(chan error, 1)
		go func() {
			_, err := out.Do(ctx, pluginHop(t, http.MethodGet, "http://lyrics.example.test/slow", "http://lyrics.example.test"))
			done <- err
		}()
		<-arrived
		cancel()
		if err := <-done; !errors.Is(err, context.Canceled) {
			t.Fatalf("ctx 取消之后该返回它的错误:%v", err)
		}
	}
	if _, cooling := sharedLyricSourceBreaker().coolingDown(pluginTestSource); cooling {
		t.Error("被取消的请求不算这个来源的失败")
	}
}

// 建立连接时判地址:声明成公网的主机,解析到本机 / 内网的任何一类地址都不连;解析到公网地址(含代理 fake-ip 用的
// 198.18.0.0/15)照连。声明成本机 / 内网的主机反过来。被拒的地址一个字节都不发。
func TestPluginOutboundChecksEveryAddressItWouldConnectTo(t *testing.T) {
	useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	var hits atomic.Int32
	ok := counting(&hits, func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "ok") })
	for _, tc := range []struct {
		name, rule, url string
		resolvesTo      []string
		allowed         bool
	}{
		{"公网域名解析到公网", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"203.0.113.10"}, true},
		{"公网域名解析到代理的 fake-ip 段", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"198.18.0.7"}, true},
		{"公网域名解析到公网 IPv6", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"2001:db8::10"}, true},
		{"回环", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"127.0.0.1"}, false},
		{"回环段里别的地址", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"127.8.9.10"}, false},
		{"IPv6 回环", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"::1"}, false},
		{"未指定地址", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"0.0.0.0"}, false},
		{"IPv6 未指定地址", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"::"}, false},
		{"私网 10/8", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"10.1.2.3"}, false},
		{"私网 172.16/12", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"172.31.255.1"}, false},
		{"私网 192.168/16", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"192.168.1.1"}, false},
		{"链路本地(云主机的元数据地址)", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"169.254.169.254"}, false},
		{"IPv6 链路本地", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"fe80::1"}, false},
		{"唯一本地", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"fd12:3456::1"}, false},
		{"运营商级 NAT", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"100.64.0.1"}, false},
		{"组播", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"224.0.0.251"}, false},
		{"IPv6 组播", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"ff02::fb"}, false},
		{"受限广播", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"255.255.255.255"}, false},
		{"IPv4 映射的 IPv6 回环", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"::ffff:127.0.0.1"}, false},
		{"IPv4 映射的 IPv6 私网", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"::ffff:10.0.0.1"}, false},
		{"IPv4 兼容写法的回环", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"::127.0.0.1"}, false},
		{"NAT64 前缀里的私网", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"64:ff9b::c0a8:101"}, false},
		{"NAT64 前缀里的公网", "http://lyrics.example.test", "http://lyrics.example.test/x", []string{"64:ff9b::cb00:710a"}, true},
		{"公网的 IP 字面量", "http://203.0.113.10", "http://203.0.113.10/x", nil, true},
		{"本机规则解析到回环", "http://localhost:8080", "http://localhost:8080/x", []string{"127.0.0.1"}, true},
		{"本机规则的字面量", "http://192.168.1.5:8080", "http://192.168.1.5:8080/x", nil, true},
		{"内网域名解析到私网", "http://nas.local:8080", "http://nas.local:8080/x", []string{"192.168.1.9"}, true},
		{"内网域名解析到公网", "http://nas.local:8080", "http://nas.local:8080/x", []string{"203.0.113.10"}, false},
	} {
		fake := usePluginFakeNet(t)
		u, _ := url.Parse(tc.url)
		ip := u.Hostname()
		if len(tc.resolvesTo) > 0 {
			ip = tc.resolvesTo[0]
		}
		fake.serve(t, "", ip, ok)
		if len(tc.resolvesTo) > 0 {
			fake.answer(u.Hostname(), tc.resolvesTo)
		}
		before := hits.Load()
		out := newPluginOutbound(pluginTestSource, pluginTestLimits())
		resp, err := out.Do(context.Background(), pluginHop(t, http.MethodGet, tc.url, tc.rule))
		connected, refused := fake.snapshot()
		switch {
		case tc.allowed && (err != nil || resp.Status != 200 || hits.Load() != before+1 || len(refused) != 0):
			t.Errorf("%s:该连上,得到 err=%v,服务器多收到 %d 个请求,被拒的地址 %v", tc.name, err, hits.Load()-before, refused)
		case !tc.allowed && (!errors.Is(err, errPluginAddressNotAllowed) || hits.Load() != before || len(connected) != 0):
			t.Errorf("%s:该在建立连接时被拒(errPluginAddressNotAllowed),得到 %v;连上的地址 %v,服务器多收到 %d 个请求", tc.name, err, connected, hits.Load()-before)
		}
		pluginHTTPTransport.CloseIdleConnections()
		// 换下一组之前把这个来源的失败计数清掉,免得连着两次被拒让它进冷却。
		setSharedLyricSourceBreaker(newLyricSourceBreaker(time.Now))
	}
}

// 主机写成 inet_aton 认的十进制、十六进制、八进制、缺段的 IPv4:当场按那个地址判,不去解析、不去连。
func TestPluginOutboundJudgesLegacyIPv4Literals(t *testing.T) {
	for host, want := range map[string]string{
		"2130706433": "127.0.0.1", "0x7f000001": "127.0.0.1", "017700000001": "127.0.0.1", "127.1": "127.0.0.1",
		"0x7f.0.0.1": "127.0.0.1", "0177.0.0.01": "127.0.0.1", "10.0x10.513": "10.16.2.1", "3232235777": "192.168.1.1",
		"0xC0A80101": "192.168.1.1", "134744072": "8.8.8.8", "192.168.1.1": "192.168.1.1", "::1": "::1", "0": "0.0.0.0",
	} {
		if got, ok := pluginLiteralAddr(host); !ok || got.String() != want {
			t.Errorf("%q 该读成 %s,得到 %v %v", host, want, got, ok)
		}
	}
	for _, host := range []string{"lyrics.example.test", "localhost", "256.1.1.1", "1.2.3.4.5", "1.2.3.4.0", "1..2", "", "4294967296", "1.16777216",
		"1.2.65536", "0b11", "0o17", "1_0", "+1", "-1", "1.2.3.x", "0x", "999999999999999999999"} {
		if got, ok := pluginLiteralAddr(host); ok {
			t.Errorf("%q 不是地址,却读成了 %v", host, got)
		}
	}

	useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	fake := usePluginFakeNet(t)
	var hits atomic.Int32
	fake.serve(t, "", "127.0.0.1", counting(&hits, func(w http.ResponseWriter, r *http.Request) {}))
	out := newPluginOutbound(pluginTestSource, pluginTestLimits())
	for _, host := range []string{"2130706433", "0x7f000001", "017700000001", "127.1", "3232235777"} {
		// 清单把这几个名字当普通主机名收,规则是公网规则;系统解析器会把它们当回环 / 内网地址连。
		fake.answer(host, []string{"127.0.0.1"})
		_, err := out.Do(context.Background(), pluginHop(t, http.MethodGet, "http://"+host+"/x", "http://"+host))
		if !errors.Is(err, errPluginAddressNotAllowed) {
			t.Errorf("%s:该被拒,得到 %v", host, err)
		}
	}
	if connected, refused := fake.snapshot(); hits.Load() != 0 || len(connected) != 0 || len(refused) != 0 || fake.lookupCount("2130706433")+fake.lookupCount("127.1") != 0 {
		t.Errorf("字面量当场就拒,不解析也不拨号:连上 %v,拨号时被拒 %v,服务器收到 %d 个请求", connected, refused, hits.Load())
	}
	// 公网地址的这种写法照发。
	fake.serve(t, "", "8.8.8.8", counting(&hits, func(w http.ResponseWriter, r *http.Request) {}))
	fake.answer("134744072", []string{"8.8.8.8"})
	if _, err := out.Do(context.Background(), pluginHop(t, http.MethodGet, "http://134744072/x", "http://134744072")); err != nil || hits.Load() != 1 {
		t.Errorf("公网地址的十进制写法该照发:%v,服务器收到 %d 个请求", err, hits.Load())
	}
}

// DNS 重绑定:预先解析时是公网地址、真正去连的时候换成了内网地址,照样在连之前拦下;同一个域名先答公网、过一会儿改答
// 内网,后一次也拦。几个地址里混着内网的,只连公网的那个。
func TestPluginOutboundStopsDNSRebinding(t *testing.T) {
	useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	fake := usePluginFakeNet(t)
	var public, internal atomic.Int32
	fake.serve(t, "", "203.0.113.10", counting(&public, func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "public") }))
	fake.serve(t, "", "192.168.1.1", counting(&internal, func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "router admin") }))
	fake.serve(t, "", "127.0.0.1", counting(&internal, func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "local service") }))
	out := newPluginOutbound(pluginTestSource, pluginTestLimits())
	get := func(host string) (*pluginHTTPResponse, error) {
		t.Helper()
		defer pluginHTTPTransport.CloseIdleConnections()
		return out.Do(context.Background(), pluginHop(t, http.MethodGet, "http://"+host+"/x", "http://"+host))
	}

	// 一次请求之内:第一次解析(拨号之前先看系统 DNS 通不通)答公网,拨号器自己再解析时答内网。
	fake.answer("flip.example.test", []string{"203.0.113.10"}, []string{"192.168.1.1"})
	if _, err := get("flip.example.test"); !errors.Is(err, errPluginAddressNotAllowed) {
		t.Errorf("两次解析之间换成内网地址:该被拒,得到 %v", err)
	}
	if n := fake.lookupCount("flip.example.test"); n != 2 {
		t.Fatalf("前提:这个域名在一次请求里被解析了两次,实际 %d 次", n)
	}
	// 两次请求之间:头一个请求连公网,之后同一个域名改答回环。
	fake.answer("later.example.test", []string{"203.0.113.10"}, []string{"203.0.113.10"}, []string{"127.0.0.1"})
	if resp, err := get("later.example.test"); err != nil || string(resp.Body) != "public" {
		t.Fatalf("头一个请求该连上公网那台:%v", err)
	}
	if _, err := get("later.example.test"); !errors.Is(err, errPluginAddressNotAllowed) {
		t.Errorf("之后改答回环:该被拒,得到 %v", err)
	}
	// 一组地址里混着内网的:内网的那个不连,公网的照连。
	setSharedLyricSourceBreaker(newLyricSourceBreaker(time.Now))
	fake.answer("mixed.example.test", []string{"192.168.1.1", "203.0.113.10"})
	if resp, err := get("mixed.example.test"); err != nil || string(resp.Body) != "public" {
		t.Errorf("混着内网地址的一组:该连上公网的那个,得到 %v", err)
	}
	if _, refused := fake.snapshot(); !slices.Equal(refused, []string{"192.168.1.1", "127.0.0.1", "192.168.1.1"}) {
		t.Errorf("拨号时被拒的地址 %v", refused)
	}
	if internal.Load() != 0 || public.Load() != 2 {
		t.Errorf("内网那两台服务器不该收到任何请求(收到 %d 个),公网那台该收到 2 个(收到 %d 个)", internal.Load(), public.Load())
	}
}

// 系统 DNS 答不出时退到 DoH(跟内置源同一套),DoH 给的地址照样在连之前过地址那一关;声明成本机 / 内网的主机只问
// 系统解析,不拿它的名字去问 DoH。
func TestPluginOutboundFallsBackToDoHOnlyForPublicHosts(t *testing.T) {
	useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	fake := usePluginFakeNet(t)
	var public, internal atomic.Int32
	fake.serve(t, "", "203.0.113.10", counting(&public, func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "public") }))
	fake.serve(t, "", "10.0.0.5", counting(&internal, func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "internal") }))
	fake.doh["vpn-only.example.test"] = []string{"203.0.113.10"}
	fake.doh["poisoned.example.test"] = []string{"10.0.0.5"}
	fake.doh["printer.local"] = []string{"203.0.113.10"}
	out := newPluginOutbound(pluginTestSource, pluginTestLimits())
	get := func(host, rule string) (*pluginHTTPResponse, error) {
		t.Helper()
		defer pluginHTTPTransport.CloseIdleConnections()
		return out.Do(context.Background(), pluginHop(t, http.MethodGet, "http://"+host+"/x", rule))
	}
	if resp, err := get("vpn-only.example.test", "http://vpn-only.example.test"); err != nil || string(resp.Body) != "public" {
		t.Errorf("系统 DNS 答不出、DoH 答了公网地址:该连上,得到 %v", err)
	}
	if _, err := get("poisoned.example.test", "http://poisoned.example.test"); !errors.Is(err, errPluginAddressNotAllowed) {
		t.Errorf("DoH 答的是内网地址:该被拒,得到 %v", err)
	}
	if _, err := get("printer.local:8080", "http://printer.local:8080"); err == nil || errors.Is(err, errPluginAddressNotAllowed) {
		t.Errorf("内网主机系统解析不出来就是连不上,得到 %v", err)
	}
	if got := fake.askedDoH(); !slices.Equal(got, []string{"vpn-only.example.test", "poisoned.example.test"}) {
		t.Errorf("问过 DoH 的域名 %v:内网主机的名字不该拿去问", got)
	}
	if internal.Load() != 0 || public.Load() != 1 {
		t.Errorf("内网那台不该收到请求(%d 个),公网那台该收到 1 个(%d 个)", internal.Load(), public.Load())
	}
}

// 跟随重定向跳到一个解析到内网的主机:白名单过了,建立连接时照样被拒,插件拿到的是 addressNotAllowed。
func TestPluginFetchRedirectIntoPrivateAddressIsRefused(t *testing.T) {
	useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	fake := usePluginFakeNet(t)
	var internal atomic.Int32
	fake.serve(t, "lyrics.example.test", "203.0.113.10", func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "http://internal.example.test/admin", http.StatusFound)
	})
	fake.serve(t, "internal.example.test", "10.0.0.5", counting(&internal, func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "secret") }))
	m := rpcTestManifest(t, map[string]any{"hosts": []string{"http://lyrics.example.test", "http://internal.example.test"}})
	out := newPluginOutbound(m.sourceName(), m.Limits)
	f := &pluginFetcher{source: m.sourceName(), hosts: m.Hosts, maxResponseBytes: m.Limits.MaxResponseBytes, doer: out, gate: out}
	req := fetchGET(t, "http://lyrics.example.test/start")
	if _, fault := f.fetch(context.Background(), req, false, time.Now().Add(time.Minute)); !wireErrorIs(fault, rpcDenied, "reason", "addressNotAllowed") {
		t.Errorf("重定向到解析成内网的主机:该回 addressNotAllowed,得到 %+v", fault)
	}
	if internal.Load() != 0 {
		t.Errorf("内网那台服务器收到了 %d 个请求", internal.Load())
	}
}

// 真的拨号器:地址那一关挂在连接建立之前(net.Dialer.Control)。声明成公网的主机落到回环地址,连接没有建立;声明成
// 本机的照连。
func TestPluginDialConnectRefusesBeforeConnecting(t *testing.T) {
	useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	accepted := make(chan struct{}, 8)
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	srv := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "local") }),
		ConnState: func(_ net.Conn, state http.ConnState) {
			if state == http.StateNew {
				accepted <- struct{}{}
			}
		}}
	go srv.Serve(ln)
	t.Cleanup(func() {
		srv.Close()
		pluginHTTPTransport.CloseIdleConnections()
	})
	_, port, _ := net.SplitHostPort(ln.Addr().String())
	local := "http://localhost:" + port + "/x"
	u, _ := url.Parse(local)
	out := newPluginOutbound(pluginTestSource, pluginTestLimits())
	asPublic := &pluginHTTPRequest{Method: http.MethodGet, URL: u, Header: http.Header{}, MaxBodyBytes: 1 << 20, Source: pluginTestSource,
		AllowAddr: func(addr netip.Addr) bool { return !pluginAddrIsLocal(addr) }}
	if _, err := out.Do(context.Background(), asPublic); !errors.Is(err, errPluginAddressNotAllowed) {
		t.Fatalf("公网规则落到回环地址:该被拒,得到 %v", err)
	}
	select {
	case <-accepted:
		t.Fatal("被拒的地址不该建立连接")
	default:
	}
	resp, err := out.Do(context.Background(), pluginHop(t, http.MethodGet, local, "http://localhost:"+port))
	if err != nil || string(resp.Body) != "local" {
		t.Fatalf("本机规则连回环地址该连上:%v", err)
	}
	<-accepted
	// ctx 上没有规矩的请求不许从这条传输层出去。
	pluginHTTPTransport.CloseIdleConnections()
	bare, _ := http.NewRequest(http.MethodGet, local, nil)
	if _, err := pluginHTTPClient.Do(bare); !errors.Is(err, errPluginAddressNotAllowed) {
		t.Errorf("没带规矩的请求该被拒:%v", err)
	}
	if _, err := out.Do(context.Background(), &pluginHTTPRequest{Method: http.MethodGet, URL: u, Header: http.Header{}, Source: pluginTestSource}); !errors.Is(err, errPluginAddressNotAllowed) {
		t.Errorf("没给 AllowAddr 的一跳该被拒:%v", err)
	}
}

// 代理:声明成本机 / 内网的主机只直连;别的主机照环境变量里的代理设置,经代理时拨号那一层连的是代理、不拿地址规矩判它。
func TestPluginProxyOnlyForPublicHosts(t *testing.T) {
	saved := pluginEnvProxy
	t.Cleanup(func() { pluginEnvProxy = saved })
	configured, _ := url.Parse("http://proxy.example.test:3128")
	asked := 0
	pluginEnvProxy = func(*http.Request) (*url.URL, error) {
		asked++
		return configured, nil
	}
	public, _ := http.NewRequest(http.MethodGet, "http://lyrics.example.test/x", nil)
	withPolicy := func(p *pluginDialPolicy) *http.Request {
		return public.WithContext(context.WithValue(context.Background(), pluginDialPolicyKey{}, p))
	}
	private := &pluginDialPolicy{allow: pluginAddrIsLocal, private: true}
	if proxy, err := pluginProxy(withPolicy(private)); proxy != nil || err != nil || private.proxied.Load() || asked != 0 {
		t.Errorf("本机 / 内网主机不经代理、也不去问代理设置:%v %v", proxy, err)
	}
	if proxy, err := pluginProxy(public); proxy != nil || err != nil || asked != 0 {
		t.Errorf("没带规矩的请求不给代理:%v %v", proxy, err)
	}
	open := &pluginDialPolicy{allow: func(netip.Addr) bool { return true }}
	if proxy, _ := pluginProxy(withPolicy(open)); proxy != configured || !open.proxied.Load() {
		t.Errorf("公网主机照代理设置,并记下这一跳经代理:%v %v", proxy, open.proxied.Load())
	}
	pluginEnvProxy = func(*http.Request) (*url.URL, error) { return nil, nil }
	direct := &pluginDialPolicy{allow: func(netip.Addr) bool { return true }}
	if proxy, _ := pluginProxy(withPolicy(direct)); proxy != nil || direct.proxied.Load() {
		t.Errorf("没配代理时直连、不记经代理:%v %v", proxy, direct.proxied.Load())
	}
	if pluginHTTPTransport.Proxy == nil || saved == nil {
		t.Error("插件的传输层要接上代理选择")
	}

	// 整条走一遍:配了代理时,公网主机的请求发给代理(代理在本机也照连),本机 / 内网主机的请求直连、不经代理。
	useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	net := usePluginFakeNet(t)
	var viaProxyHits, directHits atomic.Int32
	var proxied atomic.Value
	net.serve(t, "proxy.example.test", "127.0.0.1", counting(&viaProxyHits, func(w http.ResponseWriter, r *http.Request) {
		proxied.Store(r.RequestURI)
		fmt.Fprint(w, "from proxy")
	}))
	net.serve(t, "nas.local", "192.168.1.9", counting(&directHits, func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "from nas") }))
	pluginEnvProxy = func(*http.Request) (*url.URL, error) { return configured, nil }
	out := newPluginOutbound(pluginTestSource, pluginTestLimits())
	resp, err := out.Do(context.Background(), pluginHop(t, http.MethodGet, "http://lyrics.example.test/x", "http://lyrics.example.test"))
	if err != nil || string(resp.Body) != "from proxy" || proxied.Load() != "http://lyrics.example.test/x" {
		t.Errorf("公网主机的请求该发给代理:%v,代理收到的请求行 %v", err, proxied.Load())
	}
	resp, err = out.Do(context.Background(), pluginHop(t, http.MethodGet, "http://nas.local:8080/x", "http://nas.local:8080"))
	if err != nil || string(resp.Body) != "from nas" || viaProxyHits.Load() != 1 || directHits.Load() != 1 {
		t.Errorf("本机 / 内网主机的请求该直连:%v(代理收到 %d 个、内网那台收到 %d 个)", err, viaProxyHits.Load(), directHits.Load())
	}
	pluginHTTPTransport.CloseIdleConnections()
	pluginEnvProxy = func(*http.Request) (*url.URL, error) { return nil, nil }

	// 经代理的一跳:拨号连的是代理的地址,哪怕它在本机也照连;没经代理的同一个地址被拒。
	fake := usePluginFakeNet(t)
	var hits atomic.Int32
	fake.serve(t, "proxy.example.test", "127.0.0.1", counting(&hits, func(w http.ResponseWriter, r *http.Request) {}))
	deny := func(addr netip.Addr) bool { return !pluginAddrIsLocal(addr) }
	viaProxy := &pluginDialPolicy{allow: deny}
	viaProxy.proxied.Store(true)
	conn, err := pluginDialContext(context.WithValue(context.Background(), pluginDialPolicyKey{}, viaProxy), "tcp", "proxy.example.test:3128")
	if err != nil {
		t.Fatalf("经代理时连代理的地址不过地址那一关:%v", err)
	}
	conn.Close()
	straight := context.WithValue(context.Background(), pluginDialPolicyKey{}, &pluginDialPolicy{allow: deny})
	if _, err := pluginDialContext(straight, "tcp", "proxy.example.test:3128"); !errors.Is(err, errPluginAddressNotAllowed) {
		t.Errorf("直连时同一个本机地址该被拒:%v", err)
	}
}

// 出站带源标签:请求归在这个插件名下(小时额度、在途名额、审计分组),后台请求带后台档;这一轮的 ctx 值(连上记录)
// 跟着请求走。
func TestPluginOutboundTagsRequestsWithItsSource(t *testing.T) {
	guard, _ := useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	guard.sourceBudget = func(source string) int {
		if source == pluginTestSource || source == "lrclib" {
			return 5
		}
		return 0
	}
	fake := usePluginFakeNet(t)
	var seenTag, seenLane []string
	var inflight atomic.Int32
	fake.serve(t, "lrclib.net", "203.0.113.10", func(w http.ResponseWriter, r *http.Request) {
		inflight.Store(int32(len(lyricSourceSlotsFor(pluginTestSource))*10 + len(lyricSourceSlotsFor("lrclib"))))
		fmt.Fprint(w, "ok")
	})
	// 传输层那一头读到的归源:包一层 RoundTripper 看请求的 ctx。
	inner := pluginHTTPClient.Transport
	pluginHTTPClient.Transport = roundTripFunc(func(r *http.Request) (*http.Response, error) {
		tag, _ := outboundSourceTag(r.Context())
		seenTag = append(seenTag, tag+"|"+outboundSourceFor(r.Context(), guardHost(r.URL)))
		seenLane = append(seenLane, fmt.Sprint(outboundLaneOf(r.Context())))
		return inner.RoundTrip(r)
	})
	t.Cleanup(func() { pluginHTTPClient.Transport = inner })
	flushAPICallSummaries(time.Now(), true)
	out := newPluginOutbound(pluginTestSource, pluginTestLimits())
	roundCtx, round := withLyricSourceRound(context.Background())
	if _, err := out.Do(roundCtx, pluginHop(t, http.MethodGet, "http://lrclib.net/api/get", "http://lrclib.net")); err != nil {
		t.Fatal(err)
	}
	bg := pluginHop(t, http.MethodPost, "http://lrclib.net/api/search", "http://lrclib.net")
	bg.Background = true
	if _, err := out.Do(roundCtx, bg); err != nil {
		t.Fatal(err)
	}
	if want := []string{pluginTestSource + "|" + pluginTestSource, pluginTestSource + "|" + pluginTestSource}; !slices.Equal(seenTag, want) {
		t.Errorf("出站的源标签 %v,期望 %v", seenTag, want)
	}
	if want := []string{fmt.Sprint(laneForeground), fmt.Sprint(laneBackground)}; !slices.Equal(seenLane, want) {
		t.Errorf("出站档位 %v,期望 %v", seenLane, want)
	}
	if left, _ := guard.sourceBudgetLeft(pluginTestSource); left != 3 {
		t.Errorf("两跳(含一个 POST)都该扣这个插件的小时额度,还剩 %d", left)
	}
	if left, _ := guard.sourceBudgetLeft("lrclib"); left != 5 {
		t.Errorf("插件打 lrclib.net 不该扣 lrclib 的小时额度,还剩 %d", left)
	}
	if inflight.Load() != 10 {
		t.Errorf("在途名额占的该是这个插件自己的(编码 10),得到 %d", inflight.Load())
	}
	if !round.reachedSource(pluginTestSource) || round.reachedSource("lrclib") {
		t.Errorf("这一轮连上的记在插件头上:插件 %v、lrclib %v", round.reachedSource(pluginTestSource), round.reachedSource("lrclib"))
	}
	apiCallAgg.mu.Lock()
	mine, owners := apiCallAgg.windows["["+pluginTestSource+"] GET lrclib.net/api/get"], apiCallAgg.windows["GET lrclib.net/api/get"]
	apiCallAgg.mu.Unlock()
	if mine == nil || mine.count != 1 || owners != nil {
		t.Errorf("审计汇总里这一跳该记在带来源前缀的键下:%+v %+v", mine, owners)
	}
	flushAPICallSummaries(time.Now(), true)
}

// 冷却和熔断记在发起的来源头上(Q16):插件在 lrclib.net 上连着失败、被限流,进冷却的是这个插件,内置的 lrclib 和别的
// 插件照常;反过来 lrclib 自己进了冷却,插件照发。
func TestPluginOutboundCooldownAndBreakerStayWithTheSource(t *testing.T) {
	guard, clock := useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	fake := usePluginFakeNet(t)
	var mu sync.Mutex
	var hits atomic.Int32
	status, header := http.StatusInternalServerError, http.Header{}
	answerWith := func(code int, h http.Header) {
		mu.Lock()
		status, header = code, h
		mu.Unlock()
	}
	fake.serve(t, "lrclib.net", "203.0.113.10", counting(&hits, func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		code, h := status, header
		mu.Unlock()
		for name, values := range h {
			w.Header()[name] = values
		}
		w.WriteHeader(code)
	}))
	breaker := sharedLyricSourceBreaker()
	out, other := newPluginOutbound(pluginTestSource, pluginTestLimits()), newPluginOutbound("plugin:org.example.other", pluginTestLimits())
	hop := func() *pluginHTTPRequest {
		return pluginHop(t, http.MethodGet, "http://lrclib.net/api/get", "http://lrclib.net")
	}
	admit := func(o *pluginOutbound) *pluginThrottledError {
		_, denied := o.Admit(clock.now(), false, time.Minute)
		return denied
	}

	// 连着两次 5xx:这个插件进熔断冷却,闸在发请求之前就挡下,并说得出还要等多久。
	for range lyricSourceBreakerTripAfter {
		if resp, err := out.Do(context.Background(), hop()); err != nil || resp.Status != 500 {
			t.Fatalf("5xx 该原样交回:%v", err)
		}
	}
	if denied := admit(out); denied == nil || denied.Reason != pluginThrottleCooldown || denied.RetryAfter != lyricSourceBreakerSchedule[0] {
		t.Fatalf("连着失败之后闸该回 cooldown、带剩余时长:%+v", denied)
	}
	if _, cooling := breaker.coolingDown("lrclib"); cooling {
		t.Error("插件在 lrclib.net 上的失败不该让内置的 lrclib 进冷却")
	}
	if denied := admit(other); denied != nil {
		t.Errorf("别的插件不受连累:%+v", denied)
	}
	if err := guard.admit(mustReq(t, context.Background(), http.MethodGet, "http://lrclib.net/api/get")); err != nil {
		t.Errorf("内置的 lrclib 照发:%v", err)
	}
	// 闸放行之后才进冷却的(同一批在途的请求):出站闸拦下,插件拿到的仍是 cooldown。
	before := hits.Load()
	_, err := out.Do(context.Background(), hop())
	var throttled *pluginThrottledError
	if !errors.As(err, &throttled) || throttled.Reason != pluginThrottleCooldown || throttled.RetryAfter != lyricSourceBreakerSchedule[0] || hits.Load() != before {
		t.Errorf("冷却中的请求不发,回 cooldown:%v(服务器多收到 %d 个)", err, hits.Load()-before)
	}
	clock.add(lyricSourceBreakerSchedule[0] + time.Second)

	// 对方答 429 带 Retry-After:冷却到它说的时刻,同样只记在这个插件头上。
	answerWith(http.StatusTooManyRequests, http.Header{"Retry-After": {"120"}})
	resp, err := out.Do(context.Background(), hop())
	if err != nil {
		t.Fatal(err)
	}
	out.Observe(clock.now(), resp.Status, resp.Header)
	if denied := admit(out); denied == nil || denied.Reason != pluginThrottleCooldown || denied.RetryAfter != 2*time.Minute {
		t.Errorf("429 之后该冷却到 Retry-After:%+v", denied)
	}
	if _, cooling := breaker.coolingDown("lrclib"); cooling {
		t.Error("插件被限流不该让内置的 lrclib 进冷却")
	}
	if _, paused := guard.backgroundPausedUntil("lrclib.net"); paused {
		t.Error("插件被限流不该暂停 lrclib.net 上别人的后台请求")
	}
	if plan := breaker.planRound([]string{pluginTestSource, "lrclib", "plugin:org.example.other"}); len(plan) != 1 || plan[pluginTestSource] != 2*time.Minute {
		t.Errorf("下一轮只跳过这个插件:%v", plan)
	}
	clock.add(2*time.Minute + time.Second)
	if denied := admit(out); denied != nil {
		t.Errorf("冷却到点之后放行:%+v", denied)
	}

	// 反过来:内置的 lrclib 自己连着失败进了冷却,插件照发。
	boom := &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) { return nil, errors.New("connection refused") })}
	for range lyricSourceBreakerTripAfter {
		doHTTPTracked(boom, mustReq(t, context.Background(), http.MethodGet, "http://lrclib.net/api/get"))
	}
	if _, cooling := breaker.coolingDown("lrclib"); !cooling {
		t.Fatal("前提:内置的 lrclib 该进冷却")
	}
	answerWith(http.StatusOK, http.Header{})
	before = hits.Load()
	if denied := admit(out); denied != nil {
		t.Errorf("内置源的冷却不该挡插件的闸:%+v", denied)
	}
	if resp, err := out.Do(context.Background(), hop()); err != nil || resp.Status != 200 || hits.Load() != before+1 {
		t.Errorf("内置源冷却时插件打同一个主机照发:%v", err)
	}
	// 插件自己报被限流(任务结论是 RATE_LIMITED):同一份冷却,没说多久用默认时长,再长也有封顶。
	out.Cooldown(clock.now(), 0)
	if denied := admit(out); denied == nil || denied.RetryAfter != pluginDefaultCooldown {
		t.Errorf("没说多久的冷却用默认时长:%+v", denied)
	}
	out.Cooldown(clock.now(), 1000*time.Hour)
	if denied := admit(out); denied == nil || denied.RetryAfter != pluginMaxCooldown {
		t.Errorf("冷却有封顶:%+v", denied)
	}
}

// 小时额度:记在这个插件名下、存在出站闸的额度文件里(几个引擎进程共用),前台后台的请求都算,用完之后只挡后台。
func TestPluginOutboundHourlyBudgetIsSharedAcrossProcesses(t *testing.T) {
	guard, clock := useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	budgets := func(source string) int {
		if source == pluginTestSource {
			return 3
		}
		return 0
	}
	guard.sourceBudget = budgets
	path := filepath.Join(t.TempDir(), "source-budget.json")
	guard.useSourceBudgetFile(path)
	fake := usePluginFakeNet(t)
	var hits atomic.Int32
	fake.serve(t, "lyrics.example.test", "203.0.113.10", counting(&hits, func(w http.ResponseWriter, r *http.Request) {}))
	out := newPluginOutbound(pluginTestSource, pluginLimits{RatePerSec: 1000})
	out.bucket.burst, out.bucket.tokens = 1000, 1000
	hop := func(background bool) *pluginHTTPRequest {
		req := pluginHop(t, http.MethodGet, "http://lyrics.example.test/x", "http://lyrics.example.test")
		req.Background = background
		return req
	}
	for i, background := range []bool{false, true, true} {
		if _, denied := out.Admit(clock.now(), background, time.Minute); denied != nil {
			t.Fatalf("第 %d 个请求额度还够:%+v", i+1, denied)
		}
		if _, err := out.Do(context.Background(), hop(background)); err != nil {
			t.Fatal(err)
		}
		clock.add(10 * time.Minute)
	}
	// 三个额度用完(前台那一个也算):后台挡下,多久之后再试是最早那个请求满一小时的时刻;前台照发。
	_, denied := out.Admit(clock.now(), true, time.Minute)
	if denied == nil || denied.Reason != pluginThrottleBudget || denied.RetryAfter != 30*time.Minute {
		t.Fatalf("额度用完后台该回 budget、30 分钟后再试:%+v", denied)
	}
	if _, denied := out.Admit(clock.now(), false, time.Minute); denied != nil {
		t.Errorf("额度只挡后台:%+v", denied)
	}
	before := hits.Load()
	var throttled *pluginThrottledError
	if _, err := out.Do(context.Background(), hop(true)); !errors.As(err, &throttled) || throttled.Reason != pluginThrottleBudget ||
		throttled.RetryAfter != 30*time.Minute || hits.Load() != before {
		t.Errorf("绕过闸直接发的后台请求由出站闸挡下,回的也是 budget:%v", err)
	}
	// 额度用完之后前台照发、照记:窗口里的请求比额度多两个时,要等到第三早的那个请求满一小时才腾得出一个。
	for range 2 {
		if _, err := out.Do(context.Background(), hop(false)); err != nil {
			t.Fatal(err)
		}
	}
	if _, denied := out.Admit(clock.now(), true, time.Minute); denied == nil || denied.Reason != pluginThrottleBudget || denied.RetryAfter != 50*time.Minute {
		t.Fatalf("窗口里比额度多两个请求:后台该等 50 分钟,得到 %+v", denied)
	}
	// 另一个进程(另一份出站闸)读同一份文件,看到的是同一个窗口。
	second, _ := newTestGuard(hostRate{perSec: 1000, burst: 1000})
	second.now = guard.now
	second.sourceBudget = budgets
	second.useSourceBudgetFile(path)
	if left, limited := second.sourceBudgetLeft(pluginTestSource); !limited || left != -2 {
		t.Errorf("另一个进程该读到这个插件的额度已经用完:剩 %d", left)
	}
	if got := second.sourceBudgetFreesIn(pluginTestSource); got != 50*time.Minute {
		t.Errorf("另一个进程算出来的再试时刻该一样:%s", got)
	}
	clock.add(50*time.Minute + time.Second)
	if _, denied := out.Admit(clock.now(), true, time.Minute); denied != nil {
		t.Errorf("窗口里只剩两个请求,后台又放得进一个:%+v", denied)
	}
	// 没登记额度的来源不限:额度只有出站闸那一份,令牌那只桶不另记一份后台额度。
	if got := guard.sourceBudgetFreesIn("plugin:org.example.unlimited"); got != 0 {
		t.Errorf("不限额的来源:%s", got)
	}
	free := newPluginOutbound("plugin:org.example.unlimited", pluginLimits{RatePerSec: 1000})
	free.bucket.burst, free.bucket.tokens = 1000, 1000
	for i := range pluginHourlyBudget + 1 {
		if _, denied := free.Admit(clock.now(), true, time.Minute); denied != nil {
			t.Fatalf("不限额的来源第 %d 个后台请求被挡下:%+v", i+1, denied)
		}
	}
}

// 清单生成的描述符登记之后,出站闸读到的就是每个插件一小时 60 个请求的额度。
func TestPluginDescriptorCarriesTheHourlyBudget(t *testing.T) {
	m := rpcTestManifest(t, nil)
	source := newPluginSource(m, "// plugin text", nil, pluginHostServices{}, pluginEngineLimits{})
	if err := setDynamicLyricProviders([]LyricProvider{newPluginLyricProvider(source)}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { setDynamicLyricProviders(nil) })
	if got := lyricSourceBudgetPerHour(m.sourceName()); got != 60 || pluginHourlyBudget != 60 {
		t.Errorf("登记之后这个插件的小时额度 = %d", got)
	}
	if got := lyricSourceMaxInflight(m.sourceName()); got != lyricSourceInflightDefault {
		t.Errorf("在途上限 = %d", got)
	}
}

// 令牌桶:每个插件自己一只(只在本进程里),两个插件互不相干;按主机的那一只跟打同一个主机的内置源共用,排不上时拦的
// 是这个插件自己。
func TestPluginOutboundTokenBuckets(t *testing.T) {
	_, clock := useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	a, b := newPluginOutbound(pluginTestSource, pluginTestLimits()), newPluginOutbound("plugin:org.example.other", pluginTestLimits())
	for i := range pluginRateBurst {
		if wait, denied := a.Admit(clock.now(), false, time.Minute); wait != 0 || denied != nil {
			t.Fatalf("攒着的第 %d 个令牌该直接放行:%v %+v", i+1, wait, denied)
		}
	}
	if wait, denied := a.Admit(clock.now(), false, time.Minute); wait != time.Second || denied != nil {
		t.Errorf("桶空了该排队等一个令牌:%v %+v", wait, denied)
	}
	if _, denied := a.Admit(clock.now(), false, 500*time.Millisecond); denied == nil || denied.Reason != pluginThrottleRate {
		t.Errorf("等到有令牌就过了截止的回 rate:%+v", denied)
	}
	if wait, denied := b.Admit(clock.now(), false, time.Minute); wait != 0 || denied != nil {
		t.Errorf("另一个插件有自己的桶:%v %+v", wait, denied)
	}

	// 按主机的令牌桶:主机只有两个令牌,插件用一个、内置源用一个,下一个插件请求排不上。
	guard, _ := newTestGuard(hostRate{perSec: 0.01, burst: 2})
	guard.maxWait = time.Second
	saved := sharedHostGuard()
	setSharedHostGuard(guard)
	t.Cleanup(func() { setSharedHostGuard(saved) })
	fake := usePluginFakeNet(t)
	var hits atomic.Int32
	fake.serve(t, "lrclib.net", "203.0.113.10", counting(&hits, func(w http.ResponseWriter, r *http.Request) {}))
	hop := func() *pluginHTTPRequest {
		return pluginHop(t, http.MethodGet, "http://lrclib.net/api/get", "http://lrclib.net")
	}
	if _, err := b.Do(context.Background(), hop()); err != nil {
		t.Fatal(err)
	}
	if err := guard.admit(mustReq(t, context.Background(), http.MethodGet, "http://lrclib.net/api/search")); err != nil {
		t.Fatalf("主机的桶里还有一个,内置源照发:%v", err)
	}
	var throttled *pluginThrottledError
	if _, err := b.Do(context.Background(), hop()); !errors.As(err, &throttled) || throttled.Reason != pluginThrottleRate || throttled.RetryAfter != hostGuardSourceHold || hits.Load() != 1 {
		t.Errorf("主机的令牌被两边用完,插件的下一个请求回 rate、不发:%v(服务器收到 %d 个)", err, hits.Load())
	}
	if !guard.sourceHeldNow("plugin:org.example.other", laneForeground) || guard.sourceHeldNow("lrclib", laneForeground) {
		t.Error("排不上队拦的是这个插件自己,不是主机的主人")
	}
}

// 出站闸没让请求发出去时回给插件的是哪一种:后台暂停和接口熔断回 cooldown、带到点还有多久。
func TestPluginOutboundHeldBackReasons(t *testing.T) {
	guard, _ := useFreshOutboundState(t)
	useFreshLyricSourceSlots(t)
	fake := usePluginFakeNet(t)
	var status atomic.Int32
	status.Store(http.StatusServiceUnavailable)
	fake.serve(t, "lyrics.example.test", "203.0.113.10", func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(int(status.Load())) })
	out := newPluginOutbound(pluginTestSource, pluginTestLimits())
	roundCtx, round := withLyricSourceRound(context.Background())
	hop := func(path string, background bool) *pluginHTTPRequest {
		req := pluginHop(t, http.MethodGet, "http://lyrics.example.test"+path, "http://lyrics.example.test")
		req.Background = background
		return req
	}
	// 后台请求吃到 503:它在这个主机上的后台请求暂停一档;前台照发。
	if _, err := out.Do(roundCtx, hop("/a", true)); err != nil {
		t.Fatal(err)
	}
	var throttled *pluginThrottledError
	if _, err := out.Do(roundCtx, hop("/b", true)); !errors.As(err, &throttled) || throttled.Reason != pluginThrottleCooldown ||
		throttled.RetryAfter != lyricSourceBackgroundPauseSchedule[0] {
		t.Errorf("后台暂停期里的后台请求回 cooldown、带暂停还剩多久:%v", err)
	}
	if got := round.statsSkips()[pluginTestSource]; got != lyricSourceSkipReasonPaused {
		t.Errorf("这一轮记下的跳过原因 = %q", got)
	}
	status.Store(http.StatusOK)
	if _, err := out.Do(roundCtx, hop("/b", false)); err != nil {
		t.Errorf("后台暂停不挡前台:%v", err)
	}
	// 一个端点连着 5 次 5xx(一轮之内熔断器不拦):这个端点停用一档,回 cooldown。
	status.Store(http.StatusInternalServerError)
	for range endpointTripAfter {
		if _, err := out.Do(roundCtx, hop("/broken", false)); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := out.Do(roundCtx, hop("/broken", false)); !errors.As(err, &throttled) || throttled.Reason != pluginThrottleCooldown ||
		throttled.RetryAfter != endpointCooldownSchedule[0] {
		t.Errorf("端点停用期间回 cooldown、带还剩多久:%v", err)
	}
	if _, open := guard.endpointOpenUntil("lyrics.example.test/broken"); open {
		t.Error("插件的失败不该停用不带来源前缀的那个端点")
	}
}
