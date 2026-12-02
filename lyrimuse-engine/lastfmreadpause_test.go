package main

import (
	"context"
	"errors"
	"io"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"
)

// 只读请求没有能用的 key 时歇到 lastfmKeyRecheck 再试:桥接拉取、lastfmAPIGetTimeout、编目查询、隔离核对都不发请求;
// 写入那组(scrobble、正在播放、auth.getToken 探测)照常发。

// countingLastfmClient 回 set 设好的应答,数一共收到几次请求、各是什么方法。
type countingLastfmClient struct {
	mu      sync.Mutex
	methods []string
	status  int
	body    string
}

func (c *countingLastfmClient) set(status int, body string) {
	c.mu.Lock()
	c.status, c.body = status, body
	c.mu.Unlock()
}

func (c *countingLastfmClient) count() int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.methods)
}

func (c *countingLastfmClient) client() *http.Client {
	return &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		method := r.URL.Query().Get("method")
		if r.Method == http.MethodPost {
			_ = r.ParseForm()
			method = r.PostForm.Get("method")
		}
		c.mu.Lock()
		c.methods = append(c.methods, method)
		status, body := c.status, c.body
		c.mu.Unlock()
		h := http.Header{}
		h.Set("Content-Type", "application/json")
		return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: h}, nil
	})}
}

var lastfmProRequiredBody = `{"message":"` + lastfmProRequiredMessage + `","error":33}`

const lastfmEmptyRecentBody = `{"recenttracks":{"@attr":{"total":"0"},"track":[]}}`

// 桥接:403 + 33 之后到 lastfmKeyRecheck 之前周期拉取、提前拉取都不发、不算失败;到点探一次,还被拒再歇一轮;
// 探通之后回到 lastfmFeedInterval 的节奏。
func TestBridgePausesWhileReadsRejectedAndResumes(t *testing.T) {
	useMirrorFiles(t)
	useUnthrottledGuard(t)
	resetLastfmKeyState(t)
	clock := useLastfmKeys(t, "")
	t.Setenv("LYRIMUSE_CONFIG_DIR", t.TempDir())
	savedClient, savedNudge := lastfmReadClient, lastfmFeedNudgeAt.Load()
	t.Cleanup(func() { lastfmReadClient = savedClient; lastfmFeedNudgeAt.Store(savedNudge) })
	fake := &countingLastfmClient{status: 403, body: lastfmProRequiredBody}
	lastfmReadClient = fake.client()

	start := *clock
	p := &poller{ctx: context.Background(), cfg: &config{LastfmUser: "u", LastfmAPIKey: "k"},
		bridgeDoneCh: make(chan bridgeFetchResult, 1)}
	tick := func(after time.Duration) bool {
		at := start.Add(after)
		*clock = at
		p.bridge(at)
		if !p.bridgeFetching {
			return false
		}
		p.applyBridgeResult(<-p.bridgeDoneCh)
		return true
	}

	if !tick(0) || fake.count() != 1 {
		t.Fatalf("first pull should go out, requests = %d", fake.count())
	}
	if p.bridgeFailures != 1 {
		t.Fatalf("bridgeFailures = %d, want 1 after the rejected pull", p.bridgeFailures)
	}
	for _, after := range []time.Duration{2 * time.Minute, 5 * time.Minute, 30 * time.Minute, lastfmKeyRecheck - time.Second} {
		if tick(after) {
			t.Fatalf("pulled again %v after the rejection, want a pause until the recheck", after)
		}
	}
	requestLastfmFeedRefresh(0)
	if tick(lastfmKeyRecheck - time.Second) {
		t.Fatal("a nudge must not pull while reads are paused")
	}
	if want := start.Add(lastfmKeyRecheck); !p.bridgePausedUntil.Equal(want) {
		t.Fatalf("bridgePausedUntil = %v, want %v", p.bridgePausedUntil, want)
	}
	if fake.count() != 1 || p.bridgeFailures != 1 {
		t.Fatalf("while paused: requests = %d, failures = %d, want 1 and 1", fake.count(), p.bridgeFailures)
	}

	probe := lastfmKeyRecheck + time.Second
	if !tick(probe) || fake.count() != 2 {
		t.Fatalf("the recheck should pull once, requests = %d", fake.count())
	}
	if tick(probe + 10*time.Minute) {
		t.Fatal("still rejected at the recheck: pause another round")
	}
	if want := start.Add(probe).Add(lastfmKeyRecheck); !p.bridgePausedUntil.Equal(want) {
		t.Fatalf("bridgePausedUntil after the second rejection = %v, want %v", p.bridgePausedUntil, want)
	}

	fake.set(200, lastfmEmptyRecentBody)
	probe2 := probe + lastfmKeyRecheck + time.Second
	if !tick(probe2) || fake.count() != 3 {
		t.Fatalf("the second recheck should pull, requests = %d", fake.count())
	}
	if p.bridgeFailures != 0 {
		t.Fatalf("bridgeFailures = %d after a successful pull, want 0", p.bridgeFailures)
	}
	if !tick(probe2+feedIntervalIdle+time.Second) || fake.count() != 4 {
		t.Fatalf("after recovery the pull is back on the normal interval, requests = %d", fake.count())
	}
}

// 歇着期间:只读请求不发、回的错误照真的被拒归类(码和 HTTP 状态是上一次的),结论的 checked 不被刷新(到点才能再试);
// 有另一把 key 可换时不歇。写入那组照常发。
func TestLastfmReadsPausedSkipsReadsNotWrites(t *testing.T) {
	useMirrorFiles(t)
	useUnthrottledGuard(t)
	resetLastfmKeyState(t)
	withLfmRetryFile(t)
	clock := useLastfmKeys(t, "")
	saved := lastfmReadClient
	t.Cleanup(func() { lastfmReadClient = saved })
	fake := &countingLastfmClient{status: 403, body: lastfmProRequiredBody}
	lastfmReadClient = fake.client()
	ctx := context.Background()

	var out struct{}
	if err := lastfmAPIGet(ctx, map[string][]string{"method": {"user.getTopArtists"}, "user": {"u"}, "api_key": {"k"}}, &out); err == nil {
		t.Fatal("first read should hit the rejection")
	}
	checked := readKeysFile(t)[lastfmKeyRoleOwn].Checked
	*clock = clock.Add(10 * time.Minute)

	err := lastfmAPIGet(ctx, map[string][]string{"method": {"user.getWeeklyChartList"}, "user": {"u"}, "api_key": {"k"}}, &out)
	var apiErr *lastfmAPIError
	if !errors.As(err, &apiErr) || apiErr.class() != lastfmErrKeyRejected || apiErr.Code != 33 || apiErr.Status != 403 {
		t.Fatalf("paused read err = %v, want a key rejection carrying 33 / 403", err)
	}
	col := &lastfmCatalogMatcher{apiKey: "k", baseURL: "http://catalog.test/2.0/", hc: fake.client(),
		cache: map[string]lastfmCatalogDecision{}, tops: map[string][]lastfmTopTrack{}}
	if _, err := col.probe(ctx, "Artist", "Title"); err == nil {
		t.Fatal("catalog probe should report not-checked while reads are paused")
	}
	if _, err := col.searchTracks(ctx, "Title"); err == nil {
		t.Fatal("catalog search should report not-checked while reads are paused")
	}
	s := newLastfmScrobbler("k", "secret", "sk")
	s.user = "u"
	s.hc = fake.client()
	if _, err := s.lastfmHasScrobbleAt(ctx, "k", 1_700_000_000); err == nil {
		t.Fatal("quarantine check should stop while reads are paused")
	}
	if fake.count() != 1 {
		t.Fatalf("requests = %d (%v), want only the first read", fake.count(), fake.methods)
	}
	if h := readKeysFile(t)[lastfmKeyRoleOwn]; h.Checked != checked {
		t.Fatalf("checked moved from %d to %d: skipped reads must not refresh the verdict", checked, h.Checked)
	}

	fake.set(200, `{"scrobbles":{"@attr":{"accepted":"1","ignored":"0"},"scrobble":{"timestamp":"0","ignoredMessage":{"code":"0","#text":""}}}}`)
	if err := s.scrobble(ctx, "Artist", "Title", "", time.Now().Add(-time.Minute).Unix(), 200); err != nil {
		t.Fatalf("scrobble while reads are paused: %v", err)
	}
	fake.set(200, `{"nowplaying":{"artist":{"#text":"Artist"},"track":{"#text":"Title"}}}`)
	if err := s.updateNowPlaying(ctx, "Artist", "Title", "", 200); err != nil {
		t.Fatalf("now playing while reads are paused: %v", err)
	}
	fake.set(200, `{"token":"t"}`)
	if err := probeLastfmWriteKey(ctx, "k"); err != nil {
		t.Fatalf("auth.getToken probe while reads are paused: %v", err)
	}
	if got := strings.Join(fake.methods[1:], ","); got != "track.scrobble,track.updateNowPlaying,auth.getToken" {
		t.Fatalf("write-side requests = %q, want scrobble, now playing and auth.getToken all sent", got)
	}

	*clock = time.Unix(checked, 0).Add(lastfmKeyRecheck)
	if _, paused := lastfmReadsPausedUntil("k"); paused {
		t.Fatal("at the recheck time reads are no longer paused")
	}
}

// 自己的 key 被拒、内置的还能用:只读请求换内置的,不歇。
func TestLastfmReadsNotPausedWithFallbackKey(t *testing.T) {
	resetLastfmKeyState(t)
	useLastfmKeys(t, "bk")
	noteLastfmKeyVerdict("own", true, &lastfmAPIError{Code: 33, Status: 403})
	if _, paused := lastfmReadsPausedUntil("own"); paused {
		t.Fatal("own key rejected but the built-in one is usable: reads must not pause")
	}
	if lastfmReadsPausedError("user.getrecenttracks", "own") != nil {
		t.Fatal("no paused error while a fallback key exists")
	}
	noteLastfmKeyVerdict("bk", true, &lastfmAPIError{Code: 33, Status: 403})
	if _, paused := lastfmReadsPausedUntil(lastfmReadKey("own")); !paused {
		t.Fatal("both keys rejected: reads pause")
	}
}
