package main

import (
	"context"
	"errors"
	"net"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"
)

// 断网的测试替身:每次拨号都按 DNS 解析失败处理,数拨了几次。
func withQQDNSDown(t *testing.T) *atomic.Int64 {
	t.Helper()
	var dials atomic.Int64
	setSharedLyricSourceTransport(&http.Transport{
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			dials.Add(1)
			return nil, &net.DNSError{Err: "no such host", Name: addr, IsNotFound: true}
		},
	})
	return &dials
}

// 断网时一首歌一轮只拨 client_search_cp 两个主机(都解析不出就判断网),之后搜索、smartbox、网关、专辑路线都不发;
// 下一首(新的一轮)照常重试。改之前同一首要拨 37 次。
func TestQQResolveStopsAfterEveryHostFailsTransport(t *testing.T) {
	resetQQParityState(t)
	withQQFake(t, func(string) (int, string) { return http.StatusNotFound, "" })
	dials := withQQDNSDown(t)
	q := ProviderQuery{Artist: "Some Band", Title: "Unknown Song", SourceTitle: "Unknown Song", Album: "Unknown Album", DurationSecs: 200}
	r := qqProvider{}.Resolve(qqRoundCtx(), q, RoundEnv{})
	if r.lyr != "" || r.trackFoundNoLyrics {
		t.Fatalf("断网时不该有结论:%+v", r)
	}
	if n := dials.Load(); n != int64(len(qqClientSearchBases)) {
		t.Fatalf("一轮只该拨 %d 次,拨了 %d 次", len(qqClientSearchBases), n)
	}
	qqProvider{}.Resolve(qqRoundCtx(), q, RoundEnv{})
	if n := dials.Load(); n != 2*int64(len(qqClientSearchBases)) {
		t.Fatalf("下一轮该重新试,累计拨了 %d 次", n)
	}
}

// 取词那一段同样受这一轮的记录管:身份已缓存时,整行接口三个主机都解析不出,逐字、详情、会话都不再发。
func TestQQResolveLyricFetchStopsWhenOffline(t *testing.T) {
	resetQQParityState(t)
	withQQFake(t, func(string) (int, string) { return http.StatusNotFound, "" })
	qqURLMu.Lock()
	qqURLCache.put("周杰伦|晴天|叶惠美|269", qqMusicMatch{url: qqSongURL("m1"), title: "晴天", artist: "周杰伦", album: "叶惠美", interval: 269})
	qqURLMu.Unlock()
	dials := withQQDNSDown(t)
	q := ProviderQuery{Artist: "周杰伦", Title: "晴天", SourceTitle: "晴天", Album: "叶惠美", DurationSecs: 269}
	r := qqProvider{}.Resolve(qqRoundCtx(), q, RoundEnv{})
	if r.lyr != "" || r.trackFoundNoLyrics {
		t.Fatalf("断网时不该有结论:%+v", r)
	}
	// 整行(3 个网页主机)和详情(3 个网页主机)并发起跑,先判断网的那一个让另一个停在半路;网关、封面都不再发,合计最多 6 次。
	if n := dials.Load(); n < 3 || n > 6 {
		t.Fatalf("该在一个接口的三个主机都失败后停下,拨了 %d 次", n)
	}
}

// 这一轮判了断网、匿名会话那一趟没发出去,不算「拿不到会话」:不进 2 分钟的冷却,下一轮照常去拿。
func TestQQEnsureSessionOfflineRoundIsNotAFailure(t *testing.T) {
	resetQQParityState(t)
	f := withQQFake(t, func(string) (int, string) { return http.StatusNotFound, "" })
	ctx := withQQRound(qqRoundCtx())
	qqRoundNote(ctx, 1, 1)
	if s := qqEnsureSession(ctx); s.sid != "" {
		t.Fatalf("断网的这一轮拿不到会话:%+v", s)
	}
	qqSessionMu.Lock()
	failed := !qqSessionFailedAt.IsZero()
	qqSessionMu.Unlock()
	if failed || f.count("u.y.qq.com/musicu:GetSession") != 0 {
		t.Fatalf("没发请求、不该记失败:failed=%v hits=%d", failed, f.count("u.y.qq.com/musicu:GetSession"))
	}
}

func qqTransportErr() error {
	return loggedTransportError{errors.New("lookup c.y.qq.com: no such host")}
}

func TestQQTryHostsMarksRoundOfflineOnlyWhenEveryHostFailsTransport(t *testing.T) {
	hosts := []string{"a", "b", "c"}
	cases := []struct {
		name    string
		try     func(host string) error
		offline bool
	}{
		{"每个主机都是传输层失败", func(string) error { return qqTransportErr() }, true},
		{"一个主机答了非 200", func(h string) error {
			if h == "b" {
				return errQQNotReached
			}
			return qqTransportErr()
		}, false},
		{"首选主机连不上、别的主机答了", func(h string) error {
			if h == "a" {
				return qqTransportErr()
			}
			return nil
		}, false},
		{"出站闸拦下", func(string) error { return errHostGuarded }, false},
	}
	for _, c := range cases {
		ctx := withQQRound(context.Background())
		_ = qqTryHosts(ctx, hosts, c.try)
		if got := qqRoundSkip(ctx) != nil; got != c.offline {
			t.Errorf("%s:offline=%v,期望 %v", c.name, got, c.offline)
		}
	}
	// 判了断网之后同一轮的请求一个主机都不试。
	ctx := withQQRound(context.Background())
	_ = qqTryHosts(ctx, hosts, func(string) error { return qqTransportErr() })
	tried := 0
	if err := qqTryHosts(ctx, hosts, func(string) error { tried++; return nil }); !errors.Is(err, errQQRoundOffline) || tried != 0 {
		t.Fatalf("判了断网后不该再试:err=%v tried=%d", err, tried)
	}
	// 没挂这一轮的记录(封面兜底以外的老调用方)照旧每次都试。
	plain := context.Background()
	_ = qqTryHosts(plain, hosts, func(string) error { return qqTransportErr() })
	tried = 0
	_ = qqTryHosts(plain, hosts, func(string) error { tried++; return nil })
	if tried != 1 {
		t.Fatalf("没有这一轮的记录时照常发:tried=%d", tried)
	}
	// ctx 被取消不算断网。
	cctx, cancel := context.WithCancel(withQQRound(context.Background()))
	cancel()
	_ = qqTryHosts(cctx, []string{"a"}, func(string) error { return qqTransportErr() })
	if qqRoundSkip(cctx) != nil {
		t.Error("ctx 被取消不该记断网")
	}
	// 外层已挂的记录共用,不另起一份。
	outer := withQQRound(context.Background())
	if qqRoundFrom(withQQRound(outer)) != qqRoundFrom(outer) {
		t.Error("外层挂了就该共用")
	}
}

// 一个主机解析不出、另两个答了 502:不是断网,下一次照常发。
func TestQQRoundOneHostDownOthersRejectIsNotOffline(t *testing.T) {
	resetQQParityState(t)
	f := withQQFake(t, func(string) (int, string) { return http.StatusBadGateway, "" })
	inner := sharedLyricSourceTransport()
	setSharedLyricSourceTransport(&http.Transport{
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			if strings.HasPrefix(addr, "c.y.qq.com") {
				return nil, &net.DNSError{Err: "no such host", Name: addr, IsNotFound: true}
			}
			return inner.DialContext(ctx, network, addr)
		},
		TLSClientConfig: inner.TLSClientConfig,
	})
	ctx := withQQRound(qqRoundCtx())
	for i := 0; i < 2; i++ {
		qqSmartboxCache.reset()
		if _, err := qqSmartboxRaw(ctx, "晴天"); err == nil {
			t.Fatal("都没问成,该报错")
		}
	}
	if qqRoundSkip(ctx) != nil {
		t.Fatal("只有一个主机连不上,不是断网")
	}
	if n := f.count("shc.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg"); n != 2 {
		t.Fatalf("两次都该问到 shc,问了 %d 次", n)
	}
}

// 整行歌词三个网页主机都解析不出:记断网,网关那条不再发。
func TestQQLineLyricTransportFailuresMarkOffline(t *testing.T) {
	resetQQParityState(t)
	withQQFake(t, func(string) (int, string) { return http.StatusNotFound, "" })
	dials := withQQDNSDown(t)
	ctx := withQQRound(qqRoundCtx())
	if _, answered := resolveQQLyric(ctx, "m1"); answered {
		t.Fatal("断网不算答了")
	}
	if qqRoundSkip(ctx) == nil || dials.Load() != int64(len(qqWebHosts)) {
		t.Fatalf("三个网页主机都失败后该判断网、不再问网关:拨了 %d 次", dials.Load())
	}
}

// 封面、链接那条(qqMusicURL)不在歌词这一轮里,同样在一次查询里只拨到判断网为止。
func TestQQMusicURLStopsWhenOffline(t *testing.T) {
	resetQQParityState(t)
	withQQFake(t, func(string) (int, string) { return http.StatusNotFound, "" })
	dials := withQQDNSDown(t)
	if u := qqMusicURL(qqRoundCtx(), "Some Band", "Unknown Song", "Unknown Album", 200); !isQQSearchFallbackURL(u) {
		t.Fatalf("断网时退搜索链接:%q", u)
	}
	if n := dials.Load(); n != int64(len(qqClientSearchBases)) {
		t.Fatalf("只该拨 %d 次,拨了 %d 次", len(qqClientSearchBases), n)
	}
}
