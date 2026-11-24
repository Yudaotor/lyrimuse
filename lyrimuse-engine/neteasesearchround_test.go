package main

import (
	"context"
	"net"
	"net/http"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// neSearchQueryFake:search/get 答 body,按顺序记下 type=1 搜歌用的检索词。
func neSearchQueryFake(t *testing.T, body string) *[]string {
	t.Helper()
	var mu sync.Mutex
	var queries []string
	withNeteaseFakeReq(t, func(r *http.Request, target string) (int, string) {
		if target == neSearchGet {
			if r.URL.Query().Get("type") == "1" {
				mu.Lock()
				queries = append(queries, r.URL.Query().Get("s"))
				mu.Unlock()
			}
			return http.StatusOK, body
		}
		return http.StatusNotFound, ""
	})
	return &queries
}

// 第一条检索词拼专辑名前去掉「 - Single」「 - EP」;去掉后跟歌名相同的整条不加。
func TestResolveNeteaseInfoAlbumQueryDropsSingleSuffix(t *testing.T) {
	const empty = `{"code":200,"result":{"songCount":0}}`
	cases := []struct {
		name, artist, title, album, first string
	}{
		{"单曲:去掉后跟歌名相同", "A-Lin", "删了一百遍", "删了一百遍 - Single", "A-Lin 删了一百遍"},
		{"EP:去掉后缀", "JustaTee", "She Neva Knows", "Nuba Nathi Lowaka - EP", "JustaTee She Neva Knows Nuba Nathi Lowaka"},
		{"专辑名跟歌名相同、本来没后缀", "Michael Jackson", "Thriller", "Thriller", "Michael Jackson Thriller"},
		{"普通专辑原样", "陈奕迅", "浮夸", "U87", "陈奕迅 浮夸 U87"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			queries := neSearchQueryFake(t, empty)
			resolveNeteaseInfo(qqRoundCtx(), c.artist, c.title, c.album, 0)
			if len(*queries) == 0 || (*queries)[0] != c.first {
				t.Fatalf("第一条检索词 = %q, want %q", *queries, c.first)
			}
			for _, q := range *queries {
				if strings.Contains(q, " - Single") || strings.Contains(q, " - EP") {
					t.Errorf("检索词不该带 Apple 的后缀: %q", q)
				}
			}
		})
	}
}

// 网易云确实没有的歌:search/get 答一批不沾边的歌、cloudsearch 答回同一批,判确实没有;后面的检索词只问 search/get。
const (
	neUnrelatedGet   = `{"code":200,"result":{"songs":[{"id":29450266,"name":"Apple","artists":[{"name":"TOWA TEI"}],"album":{"name":"94-14"},"duration":236518},{"id":22728975,"name":"14歳","artists":[{"name":"amazarashi"}],"album":{"name":"千年幸福論"},"duration":392092}]}}`
	neUnrelatedCloud = `{"code":200,"result":{"songs":[{"id":22728975,"name":"14歳","ar":[{"name":"amazarashi"}],"al":{"name":"千年幸福論"},"dt":392092},{"id":29450266,"name":"Apple","ar":[{"name":"TOWA TEI"}],"al":{"name":"94-14"},"dt":236518}]}}`
	neOtherCloud     = `{"code":200,"result":{"songs":[{"id":1371714108,"name":"85%","ar":[{"name":"Loote"}],"al":{"name":"lost"},"dt":174093}]}}`
)

func neMissingSongFake(t *testing.T, cloud string) *neFake {
	return withNeteaseFake(t, func(target string) (int, string) {
		switch target {
		case neSearchGet, neSearchWeb, neSearchEapi:
			return http.StatusOK, neUnrelatedGet
		case neSearchCloud:
			return http.StatusOK, cloud
		}
		return http.StatusNotFound, ""
	})
}

func TestResolveNeteaseInfoStopsFallingThroughForAMissingSong(t *testing.T) {
	f := neMissingSongFake(t, neUnrelatedCloud)
	info := resolveNeteaseInfo(qqRoundCtx(), "黄耀明", "罗命舞", "", 200)
	if info.SongID != 0 || info.Lyrics != "" {
		t.Fatalf("不该认出任何一首: %+v", info)
	}
	// 两条检索词:第一条四条路径都问,第二条只问 search/get。
	if f.count(neSearchGet) != 2 || f.count(neSearchWeb) != 1 || f.count(neSearchEapi) != 1 || f.count(neSearchCloud) != 1 {
		t.Errorf("请求次数 get=%d web=%d eapi=%d cloud=%d, want 2/1/1/1",
			f.count(neSearchGet), f.count(neSearchWeb), f.count(neSearchEapi), f.count(neSearchCloud))
	}
}

// cloudsearch 答的是另一批:不能断定网易云没有,后面的检索词照旧往下退。
func TestResolveNeteaseInfoKeepsFallingThroughWhenCloudDiffers(t *testing.T) {
	f := neMissingSongFake(t, neOtherCloud)
	resolveNeteaseInfo(qqRoundCtx(), "黄耀明", "罗命舞", "", 200)
	if f.count(neSearchGet) != 2 || f.count(neSearchWeb) != 2 || f.count(neSearchEapi) != 2 || f.count(neSearchCloud) != 2 {
		t.Errorf("请求次数 get=%d web=%d eapi=%d cloud=%d, want 2/2/2/2",
			f.count(neSearchGet), f.count(neSearchWeb), f.count(neSearchEapi), f.count(neSearchCloud))
	}
}

// 不带 round 的搜索(专辑搜索、歌手泛搜、单测直接调)不记确实没有,每次照旧问满四条。
func TestNeteaseSearchSongsWithoutRoundAlwaysFallsThrough(t *testing.T) {
	f := neMissingSongFake(t, neUnrelatedCloud)
	_, _ = neteaseSearchSongs(neteaseTestGet(), "黄耀明 罗命舞")
	_, _ = neteaseSearchSongs(neteaseTestGet(), "罗命舞 黄耀明")
	if f.count(neSearchCloud) != 2 {
		t.Errorf("没有 round 时每次都该问到 cloudsearch, got %d", f.count(neSearchCloud))
	}
}

func TestNeteaseSameIDs(t *testing.T) {
	cases := []struct {
		a, b []int64
		want bool
	}{
		{[]int64{1, 2}, []int64{2, 1}, true},
		{[]int64{1, 2, 2}, []int64{1, 2}, true},
		{[]int64{1, 2}, []int64{1, 3}, false},
		{[]int64{1, 2}, []int64{1, 2, 3}, false},
		{[]int64{1, 2, 3}, []int64{1, 2}, false},
		{nil, nil, false},
		{[]int64{1}, nil, false},
	}
	for _, c := range cases {
		if got := neteaseSameIDs(c.a, c.b); got != c.want {
			t.Errorf("neteaseSameIDs(%v, %v) = %v, want %v", c.a, c.b, got, c.want)
		}
	}
}

// 断网:第一个请求在三个主机上都是传输层失败,这一轮剩下的请求都不发;下一轮重新试。
func TestResolveNeteaseInfoStopsAfterEveryHostFailsTransport(t *testing.T) {
	withNeteaseFake(t, func(string) (int, string) { return http.StatusOK, neSearchOne })
	var dials atomic.Int32
	setSharedLyricSourceTransport(&http.Transport{
		DialContext: func(_ context.Context, _, addr string) (net.Conn, error) {
			dials.Add(1)
			return nil, &net.DNSError{Err: "no such host", Name: addr, IsNotFound: true}
		},
	})
	info := resolveNeteaseInfo(qqRoundCtx(), "陈奕迅", "浮夸", "U87", 283.5)
	if info.SongID != 0 {
		t.Fatalf("断网时不该有结果: %+v", info)
	}
	if got := dials.Load(); got != int32(len(neteaseHosts)) {
		t.Errorf("断网时一轮该只拨 %d 次(第一个请求的各个主机), got %d", len(neteaseHosts), got)
	}
	resolveNeteaseInfo(qqRoundCtx(), "陈奕迅", "浮夸", "U87", 283.5)
	if got := dials.Load(); got != int32(2*len(neteaseHosts)) {
		t.Errorf("下一轮该重新试, got %d", got)
	}
}

// 各主机都答了非 200(服务器连得上)不算断网,这一轮照旧往下问。
func TestNeteaseFetchBodyMixedFailuresDoNotMarkOffline(t *testing.T) {
	withNeteaseFake(t, func(target string) (int, string) { return http.StatusBadGateway, "" })
	ctx := withNeteaseRound(qqRoundCtx())
	if _, err := neteaseFetchBody(ctx, "https://music.163.com/api/song/detail?ids=[1]", "", 4*time.Second); err == nil {
		t.Fatal("502 该算没问成")
	}
	if neteaseRoundFrom(ctx).offline.Load() {
		t.Fatal("服务器答了非 200 不算断网")
	}
}

// 首选主机连不上、下一个主机答了:不算断网,这一轮后面的请求照常发。
func TestNeteaseFetchBodyOneHostDownIsNotOffline(t *testing.T) {
	withNeteaseFake(t, func(string) (int, string) { return http.StatusOK, `{"code":200}` })
	base := sharedLyricSourceTransport()
	setSharedLyricSourceTransport(&http.Transport{
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			if strings.HasPrefix(addr, neteaseHosts[0]+":") {
				return nil, &net.DNSError{Err: "no such host", Name: addr, IsNotFound: true}
			}
			return base.DialContext(ctx, network, addr)
		},
		TLSClientConfig: base.TLSClientConfig,
	})
	ctx := withNeteaseRound(qqRoundCtx())
	for i := 0; i < 2; i++ {
		if _, err := neteaseFetchBody(ctx, "https://music.163.com/api/song/detail?ids=[1]", "", 4*time.Second); err != nil {
			t.Fatalf("第 %d 次该从下一个主机拿到: %v", i+1, err)
		}
	}
	if neteaseRoundFrom(ctx).offline.Load() {
		t.Fatal("只有一个主机连不上不算断网")
	}
}

// 每个主机都连不上才算断网,记下之后同一轮的请求直接交 errNeteaseRoundOffline。
func TestNeteaseFetchBodyAllHostsTransportFailMarksOffline(t *testing.T) {
	withNeteaseFake(t, func(string) (int, string) { return http.StatusOK, `{"code":200}` })
	setSharedLyricSourceTransport(&http.Transport{
		DialContext: func(context.Context, string, string) (net.Conn, error) {
			return nil, &net.OpError{Op: "dial", Net: "tcp", Err: errorString("connection refused")}
		},
	})
	ctx := withNeteaseRound(qqRoundCtx())
	if _, err := neteaseFetchBody(ctx, "https://music.163.com/api/song/detail?ids=[1]", "", 4*time.Second); err == nil {
		t.Fatal("连不上该报错")
	}
	if !neteaseRoundFrom(ctx).offline.Load() {
		t.Fatal("每个主机都连不上该记断网")
	}
	if _, err := neteaseFetchBody(ctx, "https://music.163.com/api/song/lyric/v1?id=1", "", 4*time.Second); err != errNeteaseRoundOffline {
		t.Fatalf("记了断网之后该直接交 errNeteaseRoundOffline: %v", err)
	}
}

// 首选主机连不上、别的主机都答了 502:服务器连得上,不算断网。
func TestNeteaseFetchBodyOneHostDownOthersRejectIsNotOffline(t *testing.T) {
	withNeteaseFake(t, func(string) (int, string) { return http.StatusBadGateway, "" })
	base := sharedLyricSourceTransport()
	setSharedLyricSourceTransport(&http.Transport{
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			if strings.HasPrefix(addr, neteaseHosts[0]+":") {
				return nil, &net.DNSError{Err: "no such host", Name: addr, IsNotFound: true}
			}
			return base.DialContext(ctx, network, addr)
		},
		TLSClientConfig: base.TLSClientConfig,
	})
	ctx := withNeteaseRound(qqRoundCtx())
	if _, err := neteaseFetchBody(ctx, "https://music.163.com/api/song/detail?ids=[1]", "", 4*time.Second); err == nil {
		t.Fatal("都没拿到该报错")
	}
	if neteaseRoundFrom(ctx).offline.Load() {
		t.Fatal("只有一个主机是传输层失败不算断网")
	}
}
