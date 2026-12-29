package main

import (
	"bytes"
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// 自定义歌词来源交的封面不写进交给 ListenBrainz 的 additional_info:来路表记着的、条目自己记的封面来源是 plugin: 开头的
// 都不写;内置来源和设备封面照旧。
func TestPluginCoverStaysOffListenBrainz(t *testing.T) {
	useFreshPluginCovers(t)
	resetArtworkRelayState(t)
	const plugin = "https://lyrics.example/cover/1.png"
	const borrowed = "https://lyrics.example/cover/2.png"
	const builtin = "https://p1.music.126.net/abc.jpg"
	pluginCovers.note("plugin:org.example.lyrics", borrowed)
	s := snapshot{Title: "歌名", Artist: "歌手"}
	for _, c := range []struct {
		name   string
		enr    map[string]string
		want   string
		absent bool
	}{
		{"条目的封面来源是插件", map[string]string{"cover_url": plugin, "cover_source": "plugin:org.example.lyrics"}, "", true},
		{"来路表记着(封面来源写的不是插件)", map[string]string{"cover_url": borrowed, "cover_source": "netease"}, "", true},
		{"内置来源照旧", map[string]string{"cover_url": builtin, "cover_source": "netease"}, builtin, false},
	} {
		info := lbMetaWith(s, c.enr).AdditionalInfo
		got, present := info["cover_url"]
		if present == c.absent || (!c.absent && got != c.want) {
			t.Errorf("%s:cover_url = %v(有这个键 %v)", c.name, got, present)
		}
		for k, v := range info {
			if str, _ := v.(string); strings.Contains(str, "lyrics.example") {
				t.Errorf("%s:%s 带出了插件的地址 %q", c.name, k, str)
			}
		}
	}
}

// 发到 ListenBrainz 的请求体里没有插件封面:重发队列里更早排进去、还带着它的那份,提交时剥掉;内置来源的封面照发。
func TestListenBrainzSubmissionDropsQueuedPluginCover(t *testing.T) {
	useFreshPluginCovers(t)
	var mu sync.Mutex
	var bodies []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		mu.Lock()
		bodies = append(bodies, string(b))
		mu.Unlock()
		w.WriteHeader(http.StatusOK)
	}))
	defer srv.Close()
	c := &lbClient{root: srv.URL, token: "tok", hc: srv.Client()}
	const plugin, builtin = "https://lyrics.example/cover/8.png", "https://p1.music.126.net/8.jpg"
	queued := lbTrackMeta{ArtistName: "歌手", TrackName: "歌名", AdditionalInfo: map[string]any{"cover_url": plugin, "cover_source": "plugin:org.example.lyrics"}}
	if err := c.submit(context.Background(), "single", 1_700_000_000, queued); err != nil {
		t.Fatal(err)
	}
	kept := lbTrackMeta{ArtistName: "歌手", TrackName: "歌名", AdditionalInfo: map[string]any{"cover_url": builtin, "cover_source": "netease"}}
	if err := c.submit(context.Background(), "playing_now", 0, kept); err != nil {
		t.Fatal(err)
	}
	mu.Lock()
	defer mu.Unlock()
	if len(bodies) != 2 || strings.Contains(bodies[0], "lyrics.example") || !strings.Contains(bodies[1], builtin) {
		t.Errorf("请求体:%q", bodies)
	}
}

// pluginRelayFixture:一个记下每次上传的假中继、一个登记着的假来源(交 picture),封面目录用临时目录。
func pluginRelayFixture(t *testing.T, picture []byte) (relay *httptest.Server, posts func() [][]byte, fetcher *pluginFetcher, sent func() []*pluginHTTPRequest) {
	t.Helper()
	useFreshPluginCovers(t)
	resetArtworkRelayState(t)
	usePluginCoverDirs(t)
	savedRefs := pluginRelayCovers.refs
	pluginRelayCovers.mu.Lock()
	pluginRelayCovers.refs, pluginRelayCovers.inflight, pluginRelayCovers.nextRetry =
		map[string]pluginRelayRef{}, map[string]bool{}, map[string]time.Time{}
	pluginRelayCovers.mu.Unlock()
	t.Cleanup(func() {
		waitArtworkIdle(t)
		pluginRelayCovers.mu.Lock()
		pluginRelayCovers.refs = savedRefs
		pluginRelayCovers.mu.Unlock()
	})
	var mu sync.Mutex
	var bodies [][]byte
	relay = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost {
			b, _ := io.ReadAll(r.Body)
			mu.Lock()
			bodies = append(bodies, b)
			mu.Unlock()
			w.WriteHeader(http.StatusOK)
			return
		}
		w.WriteHeader(http.StatusNotFound)
	}))
	t.Cleanup(relay.Close)
	setStateRelay(relay.URL, "tok")
	posts = func() [][]byte { mu.Lock(); defer mu.Unlock(); return append([][]byte(nil), bodies...) }
	fetcher, doer, _ := fetchFixture(t, nil, func(context.Context, *pluginHTTPRequest) (*pluginHTTPResponse, error) {
		return &pluginHTTPResponse{Status: http.StatusOK, Header: http.Header{}, Body: picture}, nil
	})
	sent = func() []*pluginHTTPRequest {
		doer.mu.Lock()
		defer doer.mu.Unlock()
		return append([]*pluginHTTPRequest(nil), doer.seen...)
	}
	return relay, posts, fetcher, sent
}

// 推给网页的插件封面是中继上托管的那张:引擎经来源的出口取(后台)、写进 App 也读的封面目录、传上中继,之后推中继上的
// 地址;传上去之前不推;任何时候都不推插件的原地址。
func TestRelayHostsPluginCoverFetchedByTheEngine(t *testing.T) {
	picture := tinyPNG(t, 12)
	relay, posts, fetcher, sent := pluginRelayFixture(t, picture)
	const cover = "https://lyrics.example/cover/3.png"
	source := fetcher.source
	enr := map[string]string{"cover_url": cover, "cover_source": source}

	if got := relayArtwork(cover, enr); got != nil {
		t.Fatalf("来源没登记着、封面目录里没有:不推,得到 %v", got)
	}
	waitArtworkIdle(t)
	if len(sent()) != 0 || len(posts()) != 0 {
		t.Fatalf("来源没登记着:不取不传,取了 %d 次、传了 %d 次", len(sent()), len(posts()))
	}

	pluginCovers.setFetchers(map[string]*pluginFetcher{source: fetcher})
	pluginRelayCovers.mu.Lock()
	pluginRelayCovers.nextRetry = map[string]time.Time{}
	pluginRelayCovers.mu.Unlock()
	if got := relayArtwork(cover, enr); got != nil {
		t.Fatalf("还没传上去:这一拍不推,得到 %v", got)
	}
	waitArtworkIdle(t)
	reqs := sent()
	if len(reqs) != 1 || !reqs[0].Background || reqs[0].Source != source {
		t.Fatalf("经它的出口取一次、标成后台、记在它名下:%d 次 %+v", len(reqs), reqs)
	}
	if p := posts(); len(p) != 1 || !bytes.Equal(p[0], picture) {
		t.Fatalf("传上中继的是取到的那张图:%d 次", len(p))
	}
	img := filepath.Join(pluginCoverSourceDir(source), pluginCoverKey(cover)+".img")
	if data, err := os.ReadFile(img); err != nil || !bytes.Equal(data, picture) {
		t.Errorf("取到的图写进 App 也读的封面目录:%v", err)
	}
	got, _ := relayArtwork(cover, enr).(string)
	if !strings.HasPrefix(got, relay.URL+artworkRelayPath) || !strings.HasSuffix(got, ".png") {
		t.Fatalf("传上去之后推中继上的地址,得到 %q", got)
	}
	waitArtworkIdle(t)
	if len(sent()) != 1 || len(posts()) != 1 {
		t.Errorf("传上去之后不再取不再传:取了 %d 次、传了 %d 次", len(sent()), len(posts()))
	}

	// 别的来源交的、内置的封面不归这里:原样用 lbMeta 那份。
	if got := relayArtwork("https://p1.music.126.net/x.jpg", map[string]string{"cover_url": "https://p1.music.126.net/x.jpg", "cover_source": "netease"}); got != "https://p1.music.126.net/x.jpg" {
		t.Errorf("内置来源的封面照旧,得到 %v", got)
	}

	// 没配中继:不推,也不取。
	setStateRelay("", "")
	const other = "https://lyrics.example/cover/4.png"
	if got := relayArtwork(nil, map[string]string{"cover_url": other, "cover_source": source}); got != nil {
		t.Errorf("没配中继:不推,得到 %v", got)
	}
	waitArtworkIdle(t)
	if len(sent()) != 1 {
		t.Errorf("没配中继:不取,多取了 %d 次", len(sent())-1)
	}
}

// 封面目录里已有 App 显示时取下的那份:直接传它,不再经来源取;取到的不是 jpg / png 的不传、不推。
func TestRelayPluginCoverReusesTheAppCopyAndSkipsOtherFormats(t *testing.T) {
	picture := tinyPNG(t, 10)
	relay, posts, fetcher, sent := pluginRelayFixture(t, []byte("GIF89a-not-a-cover"))
	source := fetcher.source
	pluginCovers.setFetchers(map[string]*pluginFetcher{source: fetcher})

	const cached = "https://lyrics.example/cover/5.png"
	dir := pluginCoverSourceDir(source)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, pluginCoverKey(cached)+".img"), picture, 0o600); err != nil {
		t.Fatal(err)
	}
	enr := map[string]string{"cover_url": cached, "cover_source": source}
	relayArtwork(nil, enr)
	waitArtworkIdle(t)
	if len(sent()) != 0 {
		t.Errorf("封面目录里已有:不再经来源取,取了 %d 次", len(sent()))
	}
	if p := posts(); len(p) != 1 || !bytes.Equal(p[0], picture) {
		t.Errorf("传的是封面目录里那份:%d 次", len(p))
	}
	if got, _ := relayArtwork(nil, enr).(string); !strings.HasPrefix(got, relay.URL) {
		t.Errorf("传上去之后推中继上的地址,得到 %q", got)
	}

	const gif = "https://lyrics.example/cover/6.gif"
	enr = map[string]string{"cover_url": gif, "cover_source": source}
	relayArtwork(nil, enr)
	waitArtworkIdle(t)
	if len(posts()) != 1 {
		t.Errorf("不是 jpg / png:不传,传了 %d 次", len(posts())-1)
	}
	n := len(sent())
	if got := relayArtwork(nil, enr); got != nil {
		t.Errorf("不是 jpg / png:不推,得到 %v", got)
	}
	waitArtworkIdle(t)
	if len(sent()) != n {
		t.Errorf("不是 jpg / png 的进长冷却,不再取,多取了 %d 次", len(sent())-n)
	}
}

// relayState 推给网页的 artwork 走 relayArtwork,不直接用 lbMeta 那份(那份已经不带插件封面)。
func TestRelayStateArtworkGoesThroughPluginHosting(t *testing.T) {
	_, _, fetcher, _ := pluginRelayFixture(t, tinyPNG(t, 8))
	const cover = "https://lyrics.example/cover/7.png"
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{enrichKey("歌手", "歌名", "专辑"): {CoverURL: cover, CoverSource: fetcher.source}}))
	st := relayState(snapshot{Artist: "歌手", Title: "歌名", Album: "专辑", Remote: true}, true, "", 0, true)
	waitArtworkIdle(t)
	if got := st["artwork"]; got != nil {
		t.Errorf("插件封面没托管上去之前 artwork 为空,得到 %v", got)
	}
}
