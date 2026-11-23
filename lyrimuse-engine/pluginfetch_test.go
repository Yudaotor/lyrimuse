package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/netip"
	"net/url"
	"slices"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

// fetchFixture:一份清单的白名单和限额,接一个照 do 答的假上游。
func fetchFixture(t *testing.T, patch map[string]any, do func(ctx context.Context, req *pluginHTTPRequest) (*pluginHTTPResponse, error)) (*pluginFetcher, *rpcStubDoer, *pluginLocalFetchGate) {
	t.Helper()
	fields := map[string]any{"hosts": []string{"lyrics.example", "*.cdn.example", "https://lyrics.example:8443", "http://localhost:8080"}}
	for k, v := range patch {
		fields[k] = v
	}
	m := rpcTestManifest(t, fields)
	doer := &rpcStubDoer{do: do}
	gate := newPluginLocalFetchGate(m.Limits)
	return &pluginFetcher{source: m.sourceName(), hosts: m.Hosts, maxResponseBytes: m.Limits.MaxResponseBytes, doer: doer, gate: gate}, doer, gate
}

func fetchGET(t *testing.T, rawURL string) *pluginFetchRequest {
	t.Helper()
	u, err := url.Parse(rawURL)
	if err != nil {
		t.Fatal(err)
	}
	return &pluginFetchRequest{URL: u, Method: http.MethodGet, Header: http.Header{}, Timeout: pluginFetchDefaultTimeout}
}

func fetchOK(body string) func(context.Context, *pluginHTTPRequest) (*pluginHTTPResponse, error) {
	return func(context.Context, *pluginHTTPRequest) (*pluginHTTPResponse, error) {
		return &pluginHTTPResponse{Status: 200, Header: http.Header{}, Body: []byte(body)}, nil
	}
}

func fetchRedirect(status int, location string) *pluginHTTPResponse {
	return &pluginHTTPResponse{Status: status, Header: http.Header{"Location": {location}}}
}

// wireErrorIs:e 是不是这个码、data 里这个键是不是这个值。
func wireErrorIs(e *pluginWireError, code int, key string, value any) bool {
	return e != nil && e.Code == code && (key == "" || e.Data[key] == value)
}

// 不许插件设的请求头、不在白名单里的地址:请求不发、不占这个插件的令牌。
func TestPluginFetchRefusesBeforeSending(t *testing.T) {
	f, doer, gate := fetchFixture(t, nil, fetchOK("ok"))
	far := time.Now().Add(time.Hour)
	for _, name := range []string{"Host", "content-length", "Transfer-Encoding", "CONNECTION", "Accept-Encoding", "Proxy-Authorization", "proxy-anything"} {
		req := fetchGET(t, "https://lyrics.example/a")
		req.Header.Set("X-Fine", "1")
		req.Header[name] = []string{"x"}
		if _, fault := f.fetch(context.Background(), req, false, far); !wireErrorIs(fault, rpcDenied, "reason", "forbiddenHeader") || fault.Data["header"] != strings.ToLower(name) {
			t.Errorf("请求头 %s 该被拒,得到 %+v", name, fault)
		}
	}
	for _, target := range []string{
		"https://other.example/a", "http://lyrics.example/a", "https://lyrics.example:444/a", "https://sub.lyrics.example/a",
		"https://cdn.example/a", "https://a.b.cdn.example/a", "https://localhost:8080/a", "http://localhost/a", "http://127.0.0.1:8080/a",
		"https://lyrics.example.evil.test/a",
	} {
		if _, fault := f.fetch(context.Background(), fetchGET(t, target), false, far); !wireErrorIs(fault, rpcDenied, "reason", "hostNotAllowed") {
			t.Errorf("%s 不在白名单里,得到 %+v", target, fault)
		}
	}
	if len(doer.seen) != 0 || gate.tokens != pluginRateBurst {
		t.Errorf("被拒的请求不该发出去、不该占令牌:发了 %d 个,令牌 %v", len(doer.seen), gate.tokens)
	}
	// 禁设的请求头先于白名单判。
	req := fetchGET(t, "https://other.example/a")
	req.Header.Set("Host", "lyrics.example")
	if _, fault := f.fetch(context.Background(), req, false, far); !wireErrorIs(fault, rpcDenied, "reason", "forbiddenHeader") {
		t.Errorf("两样都犯时先报请求头,得到 %+v", fault)
	}
}

// 放行的请求原样交给发请求那一步:方法、地址、请求头、正文、应答上限、源标签、是不是后台;连接时许落到哪些地址跟着
// 命中的那条白名单规则走。
func TestPluginFetchHandsThePolicyToTheDoer(t *testing.T) {
	f, doer, gate := fetchFixture(t, map[string]any{"limits": map[string]any{"maxResponseBytes": 4096}}, fetchOK("ok"))
	far := time.Now().Add(time.Hour)
	public, loopback, private := netip.MustParseAddr("93.184.216.34"), netip.MustParseAddr("127.0.0.1"), netip.MustParseAddr("10.0.0.7")
	for _, tc := range []struct {
		target       string
		privateRule  bool
		wantBackgrnd bool
	}{
		{"https://lyrics.example/a?b=c", false, false},
		{"https://img.cdn.example/a", false, true},
		{"https://lyrics.example:8443/a", false, false},
		{"http://localhost:8080/a", true, false},
		{"HTTPS://LYRICS.EXAMPLE./a", false, false},
	} {
		req := fetchGET(t, tc.target)
		req.Method, req.Body = "PUT", []byte("payload")
		req.Header.Set("Authorization", "Bearer token")
		req.Header.Set("Cookie", "a=b")
		req.Header.Set("User-Agent", "fixture/1")
		result, fault := f.fetch(context.Background(), req, tc.wantBackgrnd, far)
		if fault != nil || result.Status != 200 || string(result.Body) != "ok" || result.Redirected || result.URL != req.URL.String() {
			t.Fatalf("%s 该放行:%+v %+v", tc.target, result, fault)
		}
		sent := doer.seen[len(doer.seen)-1]
		if sent.Method != "PUT" || sent.URL.String() != req.URL.String() || string(sent.Body) != "payload" || sent.MaxBodyBytes != 4096 ||
			sent.Source != "plugin:org.example.rpc" || sent.Background != tc.wantBackgrnd ||
			sent.Header.Get("Authorization") != "Bearer token" || sent.Header.Get("Cookie") != "a=b" || sent.Header.Get("User-Agent") != "fixture/1" {
			t.Errorf("%s 交给发请求那一步的不对:%+v", tc.target, sent)
		}
		if sent.AllowAddr(public) == tc.privateRule || sent.AllowAddr(loopback) != tc.privateRule || sent.AllowAddr(private) != tc.privateRule {
			t.Errorf("%s:连接时许落到的地址段不对(本机规则 %v):公网 %v、回环 %v、内网 %v", tc.target, tc.privateRule,
				sent.AllowAddr(public), sent.AllowAddr(loopback), sent.AllowAddr(private))
		}
	}
	if gate.tokens > 0.01 {
		t.Errorf("放行了 5 个请求,令牌该用完,还剩 %v", gate.tokens)
	}
}

// 发请求那一步的各种失败、太大的应答各换成哪个错误码。
func TestPluginFetchFailureCodes(t *testing.T) {
	far := time.Now().Add(time.Hour)
	for name, tc := range map[string]struct {
		err   error
		code  int
		key   string
		value any
	}{
		"落到不许连的地址段": {fmt.Errorf("dial: %w", errPluginAddressNotAllowed), rpcDenied, "reason", "addressNotAllowed"},
		"应答体太大":     {errPluginResponseTooLarge, rpcResourceExhausted, "limit", "responseBytes"},
		"被额度挡下":     {&pluginThrottledError{Reason: pluginThrottleBudget, RetryAfter: 90 * time.Second}, rpcThrottled, "retryAfterMs", int64(90000)},
		"被冷却挡下":     {fmt.Errorf("wrapped: %w", &pluginThrottledError{Reason: pluginThrottleCooldown}), rpcThrottled, "reason", "cooldown"},
		"连不上":       {errors.New("connection refused"), rpcTransportFailed, "reason", "network"},
		"对面掐了连接":    {context.Canceled, rpcTransportFailed, "reason", "network"},
	} {
		f, _, _ := fetchFixture(t, nil, func(context.Context, *pluginHTTPRequest) (*pluginHTTPResponse, error) { return nil, tc.err })
		if _, fault := f.fetch(context.Background(), fetchGET(t, "https://lyrics.example/a"), false, far); !wireErrorIs(fault, tc.code, tc.key, tc.value) {
			t.Errorf("%s:得到 %+v,期望 %d %s=%v", name, fault, tc.code, tc.key, tc.value)
		}
	}
	if e := pluginThrottledWireError(&pluginThrottledError{Reason: pluginThrottleRate}); e.Data["retryAfterMs"] != int64(1) || e.Data["reason"] != "rate" {
		t.Errorf("retryAfterMs 至少是 1:%+v", e)
	}
	for size, ok := range map[int]bool{4096: true, 4097: false} {
		f, _, _ := fetchFixture(t, map[string]any{"limits": map[string]any{"maxResponseBytes": 4096}}, fetchOK(strings.Repeat("x", size)))
		result, fault := f.fetch(context.Background(), fetchGET(t, "https://lyrics.example/a"), false, far)
		if ok != (fault == nil) || (ok && len(result.Body) != size) || (!ok && !wireErrorIs(fault, rpcResourceExhausted, "limit", "responseBytes")) {
			t.Errorf("上限 4096 字节,应答 %d 字节:%+v", size, fault)
		}
	}
}

// 跟随重定向:每一跳都要在白名单里,最多 5 跳;303 改成 GET,301 / 302 只有 POST 改,307 / 308 不改;跳到别的主机不带
// 凭据;连接时许落到的地址段跟着这一跳命中的规则走;redirect: manual 时 3xx 原样交回。
func TestPluginFetchRedirects(t *testing.T) {
	far := time.Now().Add(time.Hour)
	play := func(t *testing.T, req *pluginFetchRequest, hops ...*pluginHTTPResponse) (*pluginFetchResult, *pluginWireError, []*pluginHTTPRequest) {
		t.Helper()
		i := 0
		f, doer, _ := fetchFixture(t, nil, func(context.Context, *pluginHTTPRequest) (*pluginHTTPResponse, error) {
			if i >= len(hops) {
				return &pluginHTTPResponse{Status: 200, Header: http.Header{}, Body: []byte("landed")}, nil
			}
			i++
			return hops[i-1], nil
		})
		result, fault := f.fetch(context.Background(), req, false, far)
		return result, fault, doer.seen
	}
	post := func() *pluginFetchRequest {
		req := fetchGET(t, "https://lyrics.example/start")
		req.Method, req.Body = http.MethodPost, []byte("form")
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		req.Header.Set("Authorization", "Bearer token")
		req.Header.Set("Cookie", "a=b")
		req.Header.Set("X-Fixture", "1")
		return req
	}

	// 相对地址照当前这一跳解析;同主机带着凭据;跳到别的主机不带,之后跳回来也不再带。
	result, fault, seen := play(t, post(), fetchRedirect(307, "/next?x=1"), fetchRedirect(308, "https://img.cdn.example/far"), fetchRedirect(307, "https://lyrics.example/back"))
	if fault != nil || !result.Redirected || result.URL != "https://lyrics.example/back" || string(result.Body) != "landed" || len(seen) != 4 {
		t.Fatalf("三跳之后该落地:%+v %+v,发了 %d 个", result, fault, len(seen))
	}
	if seen[1].URL.String() != "https://lyrics.example/next?x=1" || seen[1].Header.Get("Authorization") == "" || seen[1].Header.Get("Cookie") == "" {
		t.Errorf("同主机的一跳该带着凭据:%s %v", seen[1].URL, seen[1].Header)
	}
	for _, hop := range seen[2:] {
		if hop.Header.Get("Authorization") != "" || hop.Header.Get("Cookie") != "" || hop.Header.Get("X-Fixture") != "1" {
			t.Errorf("跳到别的主机之后不带凭据、别的请求头照带:%s %v", hop.URL, hop.Header)
		}
	}
	for _, hop := range seen {
		if hop.Method != http.MethodPost || string(hop.Body) != "form" || hop.Header.Get("Content-Type") == "" {
			t.Errorf("307 / 308 不改方法和正文:%s %s %q", hop.URL, hop.Method, hop.Body)
		}
	}

	for _, tc := range []struct {
		status     int
		method     string
		wantMethod string
	}{
		{301, http.MethodPost, http.MethodGet}, {302, http.MethodPost, http.MethodGet}, {303, http.MethodPost, http.MethodGet},
		{303, http.MethodPut, http.MethodGet}, {301, http.MethodPut, http.MethodPut}, {302, http.MethodDelete, http.MethodDelete},
		{307, http.MethodPost, http.MethodPost}, {308, http.MethodPost, http.MethodPost}, {301, http.MethodGet, http.MethodGet},
	} {
		req := post()
		req.Method = tc.method
		_, fault, seen := play(t, req, fetchRedirect(tc.status, "/next"))
		if fault != nil || len(seen) != 2 {
			t.Fatalf("%d %s:%+v", tc.status, tc.method, fault)
		}
		changed := tc.method != tc.wantMethod
		if seen[1].Method != tc.wantMethod || (len(seen[1].Body) == 0) != changed || (seen[1].Header.Get("Content-Type") == "") != changed {
			t.Errorf("%d 之后 %s 该变成 %s(改成 GET 时不带正文):%s %q %v", tc.status, tc.method, tc.wantMethod, seen[1].Method, seen[1].Body, seen[1].Header)
		}
	}

	// 每一跳都要在白名单里。
	for _, location := range []string{"https://other.example/a", "http://lyrics.example/a", "https://lyrics.example:9/a", "ftp://lyrics.example/a", "https://%zz/"} {
		if _, fault, seen := play(t, fetchGET(t, "https://lyrics.example/start"), fetchRedirect(302, "/ok"), fetchRedirect(302, location)); !wireErrorIs(fault, rpcDenied, "reason", "redirectNotAllowed") || len(seen) != 2 {
			t.Errorf("跳到 %s 该被拒、不发那一跳:%+v,发了 %d 个", location, fault, len(seen))
		}
	}
	// 跳到本机规则名下的地址:连接时只许落到本机 / 内网。
	_, fault, seen = play(t, fetchGET(t, "https://lyrics.example/start"), fetchRedirect(302, "http://localhost:8080/local"))
	if fault != nil || seen[0].AllowAddr(netip.MustParseAddr("127.0.0.1")) || !seen[1].AllowAddr(netip.MustParseAddr("127.0.0.1")) || seen[1].AllowAddr(netip.MustParseAddr("93.184.216.34")) {
		t.Errorf("许落到的地址段该跟着这一跳命中的规则走:%+v", fault)
	}

	// 5 跳以内落地;第 6 次重定向不跟。
	loop := make([]*pluginHTTPResponse, 6)
	for i := range loop {
		loop[i] = fetchRedirect(302, fmt.Sprintf("/hop%d", i+1))
	}
	if result, fault, seen := play(t, fetchGET(t, "https://lyrics.example/start"), loop[:5]...); fault != nil || result.URL != "https://lyrics.example/hop5" || len(seen) != 6 {
		t.Errorf("5 跳该落地:%+v %+v,发了 %d 个", result, fault, len(seen))
	}
	if _, fault, seen := play(t, fetchGET(t, "https://lyrics.example/start"), loop...); !wireErrorIs(fault, rpcTransportFailed, "reason", "tooManyRedirects") || len(seen) != 6 {
		t.Errorf("第 6 次重定向该报 tooManyRedirects:%+v,发了 %d 个", fault, len(seen))
	}

	// 不是重定向的 3xx、没有 Location 的 3xx、redirect: manual:原样交回。
	for name, tc := range map[string]struct {
		manual bool
		hop    *pluginHTTPResponse
	}{
		"304":             {false, &pluginHTTPResponse{Status: 304, Header: http.Header{"Location": {"/x"}}}},
		"300":             {false, &pluginHTTPResponse{Status: 300, Header: http.Header{"Location": {"/x"}}}},
		"302 没有 Location": {false, &pluginHTTPResponse{Status: 302, Header: http.Header{}}},
		"manual":          {true, fetchRedirect(302, "https://other.example/outside")},
	} {
		req := fetchGET(t, "https://lyrics.example/start")
		req.ManualRedirect = tc.manual
		if result, fault, seen := play(t, req, tc.hop); fault != nil || result.Status != tc.hop.Status || result.Redirected || len(seen) != 1 || result.URL != "https://lyrics.example/start" {
			t.Errorf("%s 该原样交回:%+v %+v", name, result, fault)
		}
	}
}

// 一个请求的时限连同它跟随的重定向一起算;时限到了是传输失败 timeout,任务到了截止是过了截止,别的取消是已取消。
func TestPluginFetchTimeoutAndCancel(t *testing.T) {
	hang := func(ctx context.Context, _ *pluginHTTPRequest) (*pluginHTTPResponse, error) {
		<-ctx.Done()
		return nil, ctx.Err()
	}
	synctest.Test(t, func(t *testing.T) {
		hops := 0
		f, _, _ := fetchFixture(t, nil, func(ctx context.Context, req *pluginHTTPRequest) (*pluginHTTPResponse, error) {
			if hops++; hops == 1 {
				time.Sleep(4 * time.Second)
				return fetchRedirect(302, "/slow"), nil
			}
			return hang(ctx, req)
		})
		start := time.Now()
		_, fault := f.fetch(context.Background(), fetchGET(t, "https://lyrics.example/a"), false, start.Add(time.Hour))
		if !wireErrorIs(fault, rpcTransportFailed, "reason", "timeout") || time.Since(start) != pluginFetchDefaultTimeout {
			t.Errorf("时限连重定向一起算:%+v,用了 %s", fault, time.Since(start))
		}
	})
	for name, tc := range map[string]struct {
		cause error
		code  int
	}{
		"任务到了截止":           {errPluginCallDeadline, rpcDeadlineExceeded},
		"调用被取消":            {errPluginCallCancelled, rpcCancelled},
		"连接没了":             {errPluginConnectionLost, rpcCancelled},
		"plugin-host 自己取消": {nil, rpcCancelled},
	} {
		synctest.Test(t, func(t *testing.T) {
			f, _, _ := fetchFixture(t, nil, hang)
			ctx, cancel := context.WithCancelCause(context.Background())
			time.AfterFunc(time.Second, func() { cancel(tc.cause) })
			start := time.Now()
			if _, fault := f.fetch(ctx, fetchGET(t, "https://lyrics.example/a"), false, start.Add(time.Hour)); fault == nil || fault.Code != tc.code || time.Since(start) != time.Second {
				t.Errorf("%s:得到 %+v,用了 %s", name, fault, time.Since(start))
			}
		})
	}
}

// 令牌用完时排队等;等的时间超过任务还剩的就不发;排队时被取消就不发。冷却期里一律不发。
func TestPluginFetchWaitsForATokenWithinTheTaskDeadline(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		f, doer, gate := fetchFixture(t, map[string]any{"limits": map[string]any{"ratePerSec": 0.5}}, fetchOK("ok"))
		start := time.Now()
		for range pluginRateBurst {
			if _, fault := f.fetch(context.Background(), fetchGET(t, "https://lyrics.example/a"), false, start.Add(time.Minute)); fault != nil {
				t.Fatal(fault)
			}
		}
		if time.Since(start) != 0 {
			t.Errorf("头 %d 个请求不用等,用了 %s", pluginRateBurst, time.Since(start))
		}
		if _, fault := f.fetch(context.Background(), fetchGET(t, "https://lyrics.example/a"), false, start.Add(time.Minute)); fault != nil || time.Since(start) != 2*time.Second {
			t.Errorf("第 6 个请求该等 2 秒(每秒 0.5 个):%+v,用了 %s", fault, time.Since(start))
		}
		// 离截止只剩 1 秒,下一个令牌要 2 秒:不发,也不占位。
		if _, fault := f.fetch(context.Background(), fetchGET(t, "https://lyrics.example/a"), false, time.Now().Add(time.Second)); !wireErrorIs(fault, rpcThrottled, "reason", "rate") || fault.Data["retryAfterMs"] != int64(2000) {
			t.Errorf("等不到令牌该报 rate:%+v", fault)
		}
		// 排队时被取消。
		ctx, cancel := context.WithCancelCause(context.Background())
		time.AfterFunc(500*time.Millisecond, func() { cancel(errPluginCallCancelled) })
		sent := len(doer.seen)
		if _, fault := f.fetch(ctx, fetchGET(t, "https://lyrics.example/a"), false, time.Now().Add(time.Minute)); fault == nil || fault.Code != rpcCancelled || len(doer.seen) != sent {
			t.Errorf("排队时被取消该回已取消、不发:%+v", fault)
		}
		gate.Cooldown(time.Now(), 45*time.Second)
		if _, fault := f.fetch(context.Background(), fetchGET(t, "https://lyrics.example/a"), false, time.Now().Add(time.Minute)); !wireErrorIs(fault, rpcThrottled, "reason", "cooldown") || fault.Data["retryAfterMs"] != int64(45000) || len(doer.seen) != sent {
			t.Errorf("冷却期里不发:%+v", fault)
		}
	})
	// 对方答 429 之后这个插件进冷却,下一个请求不发。
	synctest.Test(t, func(t *testing.T) {
		f, doer, _ := fetchFixture(t, nil, func(context.Context, *pluginHTTPRequest) (*pluginHTTPResponse, error) {
			return &pluginHTTPResponse{Status: 429, Header: http.Header{"Retry-After": {"7"}}}, nil
		})
		far := time.Now().Add(time.Hour)
		if result, fault := f.fetch(context.Background(), fetchGET(t, "https://lyrics.example/a"), false, far); fault != nil || result.Status != 429 {
			t.Fatalf("429 原样交给插件:%+v %+v", result, fault)
		}
		if _, fault := f.fetch(context.Background(), fetchGET(t, "https://lyrics.example/a"), false, far); !wireErrorIs(fault, rpcThrottled, "retryAfterMs", int64(7000)) || len(doer.seen) != 1 {
			t.Errorf("429 之后冷却 Retry-After 说的 7 秒:%+v", fault)
		}
		time.Sleep(7 * time.Second)
		if _, fault := f.fetch(context.Background(), fetchGET(t, "https://lyrics.example/a"), false, far); fault != nil || len(doer.seen) != 2 {
			t.Errorf("冷却过了照常发:%+v", fault)
		}
	})
}

// 令牌桶、冷却、后台小时额度各自怎么记账。
func TestPluginLocalFetchGate(t *testing.T) {
	t0 := time.Date(2026, 1, 2, 3, 4, 5, 0, time.UTC)
	newGate := func(rate float64) *pluginLocalFetchGate {
		return newPluginLocalFetchGate(pluginLimits{RatePerSec: rate})
	}
	admit := func(g *pluginLocalFetchGate, now time.Time, background bool, maxWait time.Duration) (time.Duration, string) {
		wait, denied := g.Admit(now, background, maxWait)
		if denied != nil {
			return denied.RetryAfter, denied.Reason
		}
		return wait, ""
	}
	// 令牌桶:最多攒 5 个,每秒补 rate 个;排队的把令牌借走,后来的排在它后面。
	g := newGate(1)
	for i := range 5 {
		if wait, why := admit(g, t0, false, time.Minute); wait != 0 || why != "" {
			t.Errorf("第 %d 个该立刻放行:%s %s", i+1, wait, why)
		}
	}
	for i, want := range []time.Duration{time.Second, 2 * time.Second, 3 * time.Second} {
		if wait, why := admit(g, t0, false, time.Minute); wait != want || why != "" {
			t.Errorf("排队的第 %d 个该等 %s:%s %s", i+1, want, wait, why)
		}
	}
	if wait, why := admit(g, t0, false, 3*time.Second); wait != 4*time.Second || why != pluginThrottleRate {
		t.Errorf("要等 4 秒、只肯等 3 秒该被挡下:%s %s", wait, why)
	}
	if wait, why := admit(g, t0, false, 4*time.Second); wait != 4*time.Second || why != "" {
		t.Errorf("被挡下的不占位,肯等 4 秒的排上:%s %s", wait, why)
	}
	if wait, why := admit(g, t0.Add(4500*time.Millisecond), false, time.Minute); wait != 500*time.Millisecond || why != "" {
		t.Errorf("过了 4.5 秒补回 4.5 个,还差半个:%s %s", wait, why)
	}
	if wait, _ := admit(g, t0.Add(time.Hour), false, 0); wait != 0 || g.tokens != pluginRateBurst-1 {
		t.Errorf("歇了很久也只攒到 %d 个:等 %s、剩 %v", pluginRateBurst, wait, g.tokens)
	}
	slow := newGate(0.05)
	for range 5 {
		admit(slow, t0, true, time.Minute)
	}
	if wait, why := admit(slow, t0, true, time.Minute); wait != 20*time.Second || why != "" {
		t.Errorf("每秒 0.05 个时下一个要等 20 秒:%s %s", wait, why)
	}

	// 冷却:429 一律冷却,503 只有带 Retry-After 才冷却;没说多久用默认的;只延长不缩短。
	date := t0.Add(90 * time.Second).UTC().Format(http.TimeFormat)
	for name, tc := range map[string]struct {
		status int
		header string
		want   time.Duration
	}{
		"429 带秒数": {429, "12", 12 * time.Second}, "429 带日期": {429, date, 90 * time.Second}, "429 没说": {429, "", 30 * time.Second},
		"429 说的读不懂": {429, "soon", 30 * time.Second}, "429 说的是过去": {429, t0.Add(-time.Hour).Format(http.TimeFormat), 30 * time.Second},
		"429 说 0 秒": {429, "0", 30 * time.Second}, "429 说了一年": {429, "31536000", 24 * time.Hour},
		"503 带秒数": {503, "5", 5 * time.Second}, "503 没说": {503, "", 0}, "500": {500, "9", 0}, "200": {200, "9", 0}, "403": {403, "", 0},
	} {
		g := newGate(1)
		header := http.Header{}
		if tc.header != "" {
			header.Set("Retry-After", tc.header)
		}
		g.Observe(t0, tc.status, header)
		wait, why := admit(g, t0, false, time.Minute)
		if tc.want == 0 && (wait != 0 || why != "") || tc.want != 0 && (wait != tc.want || why != pluginThrottleCooldown) {
			t.Errorf("%s:期望冷却 %s,得到 %s %q", name, tc.want, wait, why)
		}
		if tc.want != 0 {
			if _, why := admit(g, t0.Add(tc.want), false, time.Minute); why != "" {
				t.Errorf("%s:冷却到点就放行,得到 %q", name, why)
			}
		}
	}
	g = newGate(1)
	g.Cooldown(t0, time.Minute)
	g.Cooldown(t0, time.Second)
	g.Cooldown(t0, -time.Second)
	if wait, why := admit(g, t0.Add(40*time.Second), true, time.Minute); wait != 20*time.Second || why != pluginThrottleCooldown || g.used != 0 || g.tokens != pluginRateBurst {
		t.Errorf("冷却只延长不缩短,冷却期里不记额度、不占令牌:%s %s used=%d tokens=%v", wait, why, g.used, g.tokens)
	}

	// 后台一小时 60 个;前台不算、不受限;窗口从这一小时的第一个后台请求起算。
	g = newGate(1)
	g.burst, g.tokens = 1000, 1000
	for i := range pluginHourlyBudget {
		if _, why := admit(g, t0.Add(time.Duration(i)*time.Second), true, 0); why != "" {
			t.Fatalf("后台第 %d 个该放行:%s", i+1, why)
		}
	}
	if wait, why := admit(g, t0.Add(10*time.Minute), true, time.Hour); wait != 50*time.Minute || why != pluginThrottleBudget {
		t.Errorf("后台第 61 个该被额度挡下、等到这一小时过完:%s %s", wait, why)
	}
	for range 30 {
		if _, why := admit(g, t0.Add(10*time.Minute), false, 0); why != "" {
			t.Fatalf("前台不受后台额度限:%s", why)
		}
	}
	if g.used != pluginHourlyBudget {
		t.Errorf("前台和被挡下的都不记额度:used=%d", g.used)
	}
	if _, why := admit(g, t0.Add(time.Hour-time.Second), true, 0); why != pluginThrottleBudget {
		t.Errorf("这一小时还差 1 秒,仍被挡:%q", why)
	}
	if _, why := admit(g, t0.Add(time.Hour), true, 0); why != "" || g.used != 1 || !g.windowStart.Equal(t0.Add(time.Hour)) {
		t.Errorf("满一小时重新计:%q used=%d", why, g.used)
	}
	// 被令牌桶挡下的后台请求不记额度。
	g = newGate(1)
	g.tokens = 0
	g.refilled = t0
	if _, why := admit(g, t0, true, 0); why != pluginThrottleRate || g.used != 0 || g.tokens != 0 {
		t.Errorf("被令牌桶挡下的不记额度、不借令牌:%q used=%d tokens=%v", why, g.used, g.tokens)
	}
}

// Retry-After 认秒数和 HTTP 日期。
func TestPluginRetryAfter(t *testing.T) {
	now := time.Date(2026, 1, 2, 3, 4, 5, 0, time.UTC)
	for raw, want := range map[string]time.Duration{
		"30": 30 * time.Second, " 30 ": 30 * time.Second, now.Add(time.Minute).Format(http.TimeFormat): time.Minute,
		"": 0, "0": 0, "-5": 0, "1.5": 0, "later": 0, now.Format(http.TimeFormat): 0, now.Add(-time.Minute).Format(http.TimeFormat): 0,
	} {
		header := http.Header{}
		header.Set("Retry-After", raw)
		if got, ok := pluginRetryAfter(header, now); got != want || ok != (want != 0) {
			t.Errorf("Retry-After %q:得到 %s %v,期望 %s", raw, got, ok, want)
		}
	}
}

// 应答头和应答体在线上的样子。
func TestPluginFetchWireShapes(t *testing.T) {
	header := http.Header{"Set-Cookie": {"b=2", "a=1"}, "Content-Type": {"text/plain"}, "X-Mixed-Case": {"v"}}
	header["etag"] = []string{"w"}
	want := [][2]string{{"content-type", "text/plain"}, {"etag", "w"}, {"set-cookie", "b=2"}, {"set-cookie", "a=1"}, {"x-mixed-case", "v"}}
	if got := pluginWireHeaders(header); !slices.Equal(got, want) {
		t.Errorf("应答头 %v\n期望 %v", got, want)
	}
	if raw, _ := json.Marshal(pluginWireHeaders(nil)); string(raw) != "[]" {
		t.Errorf("没有应答头时是空数组,得到 %s", raw)
	}
	gbk := []byte{0xc4, 0xe3, 0xba, 0xc3, 0xca, 0xc0, 0xbd, 0xe7}
	for name, tc := range map[string]struct {
		body    []byte
		asBytes bool
		want    pluginWireBody
	}{
		"UTF-8 文本原样":   {[]byte("你好 world"), false, pluginWireBody{"utf8", "你好 world"}},
		"GBK 文本转码":     {gbk, false, pluginWireBody{"utf8", "你好世界"}},
		"空的":           {nil, false, pluginWireBody{"utf8", ""}},
		"要字节的给 base64": {gbk, true, pluginWireBody{"base64", "xOO6w8rAvec="}},
		"要字节、空的":       {nil, true, pluginWireBody{"base64", ""}},
	} {
		if got := pluginResponseBody(tc.body, tc.asBytes); got != tc.want {
			t.Errorf("%s:得到 %+v,期望 %+v", name, got, tc.want)
		}
	}
	for name, tc := range map[string]struct {
		body pluginWireBody
		want string
		ok   bool
	}{
		"utf8": {pluginWireBody{"utf8", "a=1&b=你"}, "a=1&b=你", true}, "base64": {pluginWireBody{"base64", "AAEC"}, "\x00\x01\x02", true},
		"base64 坏了": {pluginWireBody{"base64", "A"}, "", false}, "没写编码": {pluginWireBody{"", "x"}, "", false}, "UTF8 大写": {pluginWireBody{"UTF8", "x"}, "", false},
	} {
		if got, ok := tc.body.bytes(); ok != tc.ok || string(got) != tc.want {
			t.Errorf("%s:得到 %q %v", name, got, ok)
		}
	}
}

// 经协议走一遍 host/fetch:每次调用的请求数上限连被拒掉的一起数,超了的不发;任务名下每个请求各得到了什么都记着
// (被拒的、没交出去的按没拿到应答算),宿主纠正读的就是这份记录。
func TestPluginRPCFetchCountsRequestsPerCallAndRecordsUpstreamAnswers(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		doer := &rpcStubDoer{do: func(_ context.Context, req *pluginHTTPRequest) (*pluginHTTPResponse, error) {
			switch req.URL.Path {
			case "/limited":
				return &pluginHTTPResponse{Status: 503, Header: http.Header{"Retry-After": {"3"}}}, nil
			case "/big":
				return &pluginHTTPResponse{Status: 200, Header: http.Header{}, Body: []byte(strings.Repeat("x", 70000))}, nil
			case "/down":
				return nil, errors.New("connection refused")
			}
			return &pluginHTTPResponse{Status: 200, Header: http.Header{"Content-Type": {"text/plain"}}, Body: []byte("ok")}, nil
		}}
		m := rpcTestManifest(t, map[string]any{"limits": map[string]any{"maxRequestsPerCall": 5}})
		c := p.startClient(m, pluginHostServices{HTTP: doer}, pluginEngineLimits{}, func(r map[string]any) {
			r["limits"] = map[string]any{"maxLineBytes": 65536, "maxInFlightCalls": 4}
		})
		task := c.beginTask(time.Now().Add(time.Minute), true)
		done, request := p.searchAsync(c, context.Background(), task, twoStageTrack{})
		fetch := func(call, target string) map[string]any {
			return p.ask("host/fetch", map[string]any{"call": call, "request": map[string]any{"url": "https://" + target}})
		}
		call := rpcCallID(request)
		first := fetch(call, "lyrics.example/ok")
		result, _ := first["result"].(map[string]any)
		body, _ := result["body"].(map[string]any)
		if result["status"] != float64(200) || result["url"] != "https://lyrics.example/ok" || result["redirected"] != false || body["encoding"] != "utf8" || body["data"] != "ok" ||
			fmt.Sprint(result["headers"]) != "[[content-type text/plain]]" {
			t.Errorf("host/fetch 的应答:%v", first)
		}
		if code, data := rpcErrorOf(fetch(call, "other.example/denied")); code != rpcDenied || data["reason"] != "hostNotAllowed" {
			t.Errorf("不在白名单里的:%d %v", code, data)
		}
		if code, data := rpcErrorOf(fetch(call, "lyrics.example/big")); code != rpcResourceExhausted || data["limit"] != "lineBytes" {
			t.Errorf("放不进对面行长上限的应答:%d %v", code, data)
		}
		if code, data := rpcErrorOf(fetch(call, "lyrics.example/down")); code != rpcTransportFailed || data["reason"] != "network" {
			t.Errorf("连不上的:%d %v", code, data)
		}
		if msg := fetch(call, "lyrics.example/limited"); msg["result"] == nil {
			t.Errorf("503 原样交给插件:%v", msg)
		}
		sent := len(doer.seen)
		for range 2 {
			if code, data := rpcErrorOf(fetch(call, "lyrics.example/ok")); code != rpcResourceExhausted || data["limit"] != "requestsPerCall" {
				t.Errorf("这次调用的第 6 个起该报 requestsPerCall:%d %v", code, data)
			}
		}
		if len(doer.seen) != sent || !doer.seen[0].Background {
			t.Errorf("超了上限的不发;后台任务的请求带着后台标记")
		}
		// 上限按调用数:同一个任务的下一次调用重新数。
		p.reply(request, map[string]any{"items": []any{}})
		<-done
		done, request = p.searchAsync(c, context.Background(), task, twoStageTrack{})
		// 503 带 Retry-After 让这个插件进了冷却:下一次调用的请求被挡下。
		if code, data := rpcErrorOf(fetch(rpcCallID(request), "lyrics.example/ok")); code != rpcThrottled || data["reason"] != "cooldown" || data["retryAfterMs"] != float64(3000) {
			t.Errorf("冷却期里的请求:%d %v", code, data)
		}
		time.Sleep(3 * time.Second)
		if msg := fetch(rpcCallID(request), "lyrics.example/ok"); msg["result"] == nil {
			t.Errorf("下一次调用的请求数重新数、冷却过了照常发:%v", msg)
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-done
		want := []UpstreamAnswer{{Status: 200}, {}, {}, {}, {Status: 503, RetryAfterSecs: 3}, {}, {}, {}, {Status: 200}}
		if got := task.answers(); !slices.Equal(got, want) {
			t.Errorf("任务名下各个请求得到的应答\n%+v\n期望\n%+v", got, want)
		}
	})
}

// host/fetch 没给 timeoutMs 时是 6 秒,给了的封顶在 10 秒。
func TestPluginRPCFetchTimeoutIsCapped(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		doer := &rpcStubDoer{do: func(ctx context.Context, _ *pluginHTTPRequest) (*pluginHTTPResponse, error) {
			<-ctx.Done()
			return nil, ctx.Err()
		}}
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{HTTP: doer}, pluginEngineLimits{}, nil)
		done, request := p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Hour), false), twoStageTrack{})
		for _, tc := range []struct {
			timeoutMs any
			want      time.Duration
		}{{nil, 6 * time.Second}, {99999, 10 * time.Second}, {10000, 10 * time.Second}, {250, 250 * time.Millisecond}} {
			fetch := map[string]any{"url": "https://lyrics.example/slow"}
			if tc.timeoutMs != nil {
				fetch["timeoutMs"] = tc.timeoutMs
			}
			start := time.Now()
			code, data := rpcErrorOf(p.ask("host/fetch", map[string]any{"call": rpcCallID(request), "request": fetch}))
			if code != rpcTransportFailed || data["reason"] != "timeout" || time.Since(start) != tc.want {
				t.Errorf("timeoutMs %v:得到 %d %v,等了 %s(期望 %s)", tc.timeoutMs, code, data, time.Since(start), tc.want)
			}
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-done
	})
}

// 在途的 host/* 请求数有上限,超了的回 -32802;在途的结束了就又放得进来。
func TestPluginRPCLimitsHostRequestsInFlight(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		release := make(chan struct{})
		doer := &rpcStubDoer{do: func(ctx context.Context, _ *pluginHTTPRequest) (*pluginHTTPResponse, error) {
			select {
			case <-release:
				return &pluginHTTPResponse{Status: 200, Header: http.Header{}}, nil
			case <-ctx.Done():
				return nil, ctx.Err()
			}
		}}
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{HTTP: doer}, pluginEngineLimits{MaxInFlightHostRequests: 2}, nil)
		task := c.beginTask(time.Now().Add(time.Minute), false)
		done, request := p.searchAsync(c, context.Background(), task, twoStageTrack{})
		call := rpcCallID(request)
		for _, id := range []string{"a", "b"} {
			p.send(map[string]any{"id": id, "method": "host/fetch", "params": map[string]any{"call": call, "request": map[string]any{"url": "https://lyrics.example/slow"}}})
		}
		if msg := p.ask("host/storage.keys", map[string]any{"call": call}); msg["id"] != float64(1) {
			t.Fatalf("先回来的该是第 3 个请求的错误:%v", msg)
		} else if code, data := rpcErrorOf(msg); code != rpcResourceExhausted || data["limit"] != "inFlightHostRequests" {
			t.Errorf("在途 2 个时第 3 个该报 inFlightHostRequests:%d %v", code, data)
		}
		close(release)
		for range 2 {
			if msg := p.recv(); msg["result"] == nil {
				t.Errorf("在途的两个该照常答:%v", msg)
			}
		}
		if msg := p.ask("host/storage.keys", map[string]any{"call": call}); msg["result"] == nil {
			t.Errorf("在途的结束之后又放得进来:%v", msg)
		}
		if len(task.answers()) != 2 {
			t.Errorf("没放进来的请求不记在任务名下:%+v", task.answers())
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-done
	})
}

// 进程内的存储:额度按全部键加值的字节数算,超了不写、原来的内容不变;过期的键读不到、不占额度。
func TestPluginMemoryStorage(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		s := newPluginMemoryStorage()
		value := json.RawMessage(`{"token":"abc","n":[1,2]}`)
		if err := s.Set("b", value, 0); err != nil {
			t.Fatal(err)
		}
		value[2] = 'X'
		if got, found, _ := s.Get("b"); !found || string(got) != `{"token":"abc","n":[1,2]}` {
			t.Errorf("存进去的是当时的值,不跟着调用方的切片变:%s %v", got, found)
		}
		_ = s.Set("a", json.RawMessage(`null`), 0)
		_ = s.Set("c", json.RawMessage(`"soon"`), 10*time.Second)
		_ = s.Set("d", json.RawMessage(`"later"`), time.Minute)
		if keys, _ := s.Keys(); !slices.Equal(keys, []string{"a", "b", "c", "d"}) {
			t.Errorf("键按字节序:%v", keys)
		}
		if got, found, _ := s.Get("a"); !found || string(got) != "null" {
			t.Errorf("存的 null 读得回来:%s %v", got, found)
		}
		if _, found, _ := s.Get("missing"); found {
			t.Error("没有的键")
		}
		time.Sleep(10*time.Second - time.Nanosecond)
		if _, found, _ := s.Get("c"); !found {
			t.Error("差 1 纳秒还没过期")
		}
		time.Sleep(time.Nanosecond)
		if _, found, _ := s.Get("c"); found {
			t.Error("到点就过期")
		}
		if existed, _ := s.Delete("c"); existed {
			t.Error("过期的键删的时候算没有")
		}
		if keys, _ := s.Keys(); !slices.Equal(keys, []string{"a", "b", "d"}) {
			t.Errorf("过期的键不列出来:%v", keys)
		}
		if existed, _ := s.Delete("a"); !existed {
			t.Error("删掉在的键")
		}
		if existed, _ := s.Delete("a"); existed {
			t.Error("再删一次就没有了")
		}
		// 重新 Set 换掉过期时间。
		_ = s.Set("d", json.RawMessage(`"kept"`), 0)
		time.Sleep(time.Hour)
		if got, found, _ := s.Get("d"); !found || string(got) != `"kept"` {
			t.Errorf("ttl 为 0 不过期:%s %v", got, found)
		}
	})
	synctest.Test(t, func(t *testing.T) {
		s := newPluginMemoryStorage()
		quoted := func(n int) json.RawMessage { return json.RawMessage(`"` + strings.Repeat("v", n-2) + `"`) }
		_ = s.Set("small", quoted(100), 0)
		room := pluginStorageQuotaBytes - len("small") - 100 - len("big")
		if err := s.Set("big", quoted(room+1), 0); !errors.Is(err, errPluginStorageQuota) {
			t.Errorf("多 1 字节就超额度:%v", err)
		}
		if keys, _ := s.Keys(); !slices.Equal(keys, []string{"small"}) {
			t.Errorf("超额度的不写:%v", keys)
		}
		if err := s.Set("big", quoted(room), 0); err != nil {
			t.Errorf("正好用满额度写得进:%v", err)
		}
		if err := s.Set("big", quoted(room), time.Minute); err != nil {
			t.Errorf("换掉同一个键不重复算它原来的大小:%v", err)
		}
		if err := s.Set("small", quoted(101), 0); !errors.Is(err, errPluginStorageQuota) {
			t.Errorf("换成大 1 字节的值就超:%v", err)
		}
		if got, _, _ := s.Get("small"); len(got) != 100 {
			t.Errorf("没写进去时原来的值不变:%d 字节", len(got))
		}
		if err := s.Set("x", quoted(2), 0); !errors.Is(err, errPluginStorageQuota) {
			t.Errorf("满了之后再小的也写不进:%v", err)
		}
		time.Sleep(time.Minute)
		if err := s.Set("x", quoted(room), 0); err != nil {
			t.Errorf("过期的键把额度让出来:%v", err)
		}
	})
}

// 经协议走一遍存储:读、写、删、列的应答各是什么样;带 ttlSecs 的到点过期;存储出了别的错回内部错误。
func TestPluginRPCStorage(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{}, pluginEngineLimits{}, nil)
		task := c.beginTask(time.Now().Add(time.Hour), false)
		done, request := p.searchAsync(c, context.Background(), task, twoStageTrack{})
		call := rpcCallID(request)
		ask := func(method string, params map[string]any) string {
			params["call"] = call
			msg := p.ask("host/storage."+method, params)
			if msg["result"] == nil {
				return fmt.Sprint(msg["error"])
			}
			return string(mustJSON(msg["result"]))
		}
		for _, step := range []struct{ method, params, want string }{
			{"get", `{"key":"token"}`, `{"found":false}`},
			{"set", `{"key":"token","value":{"access":"abc","at":[1,2]}}`, `{}`},
			{"set", `{"key":"brief","value":"x","ttlSecs":60}`, `{}`},
			{"set", `{"key":"nothing","value":null}`, `{}`},
			{"get", `{"key":"token"}`, `{"found":true,"value":{"access":"abc","at":[1,2]}}`},
			{"get", `{"key":"nothing"}`, `{"found":true,"value":null}`},
			{"keys", `{}`, `{"keys":["brief","nothing","token"]}`},
			{"delete", `{"key":"nothing"}`, `{"deleted":true}`},
			{"delete", `{"key":"nothing"}`, `{"deleted":false}`},
		} {
			var params map[string]any
			_ = json.Unmarshal([]byte(step.params), &params)
			if got := ask(step.method, params); got != step.want {
				t.Errorf("storage.%s %s:得到 %s,期望 %s", step.method, step.params, got, step.want)
			}
		}
		time.Sleep(59 * time.Second)
		if got := ask("keys", map[string]any{}); got != `{"keys":["brief","token"]}` {
			t.Errorf("ttlSecs 60 的键 59 秒时还在:%s", got)
		}
		time.Sleep(time.Second)
		if got := ask("keys", map[string]any{}); got != `{"keys":["token"]}` {
			t.Errorf("ttlSecs 60 的键一分钟后过期:%s", got)
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-done
	})
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		c := p.startClient(rpcTestManifest(t, nil), pluginHostServices{Storage: brokenStorage{}}, pluginEngineLimits{}, nil)
		done, request := p.searchAsync(c, context.Background(), c.beginTask(time.Now().Add(time.Hour), false), twoStageTrack{})
		for _, method := range []string{"get", "set", "delete", "keys"} {
			if code, data := rpcErrorOf(p.ask("host/storage."+method, map[string]any{"call": rpcCallID(request), "key": "k", "value": 1})); code != rpcInternalError || data != nil {
				t.Errorf("存储出错时 storage.%s 该回内部错误:%d %v", method, code, data)
			}
		}
		p.reply(request, map[string]any{"items": []any{}})
		<-done
	})
}

// brokenStorage:每个操作都出错的存储。
type brokenStorage struct{}

var errBrokenStorage = errors.New("disk on fire")

func (brokenStorage) Get(string) (json.RawMessage, bool, error) { return nil, false, errBrokenStorage }
func (brokenStorage) Set(string, json.RawMessage, time.Duration) error {
	return errBrokenStorage
}
func (brokenStorage) Delete(string) (bool, error) { return false, errBrokenStorage }
func (brokenStorage) Keys() ([]string, error)     { return nil, errBrokenStorage }
