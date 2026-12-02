package main

import (
	"context"
	"io"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"
)

// 编目的只读请求(artist.getTopTracks、track.getInfo、track.search)和隔离核对跟别的只读请求同一套换 key:个人 key 被拒、
// 内置的能用时改用内置的;两把都被拒时不发。编目请求自己的结论也记进那把 key。

// keyedLastfmClient 按请求带的 api_key 回应答,记下每次请求的 method 和 api_key。
type keyedLastfmClient struct {
	mu      sync.Mutex
	calls   []string
	replies map[string]func(method string) (int, string)
}

func (c *keyedLastfmClient) set(key string, reply func(method string) (int, string)) {
	c.mu.Lock()
	c.replies[key] = reply
	c.mu.Unlock()
}

func (c *keyedLastfmClient) log() []string {
	c.mu.Lock()
	defer c.mu.Unlock()
	return append([]string(nil), c.calls...)
}

func (c *keyedLastfmClient) client() *http.Client {
	return &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		q := r.URL.Query()
		method, key := q.Get("method"), q.Get("api_key")
		c.mu.Lock()
		c.calls = append(c.calls, method+"@"+key)
		reply := c.replies[key]
		c.mu.Unlock()
		status, body := 500, `{}`
		if reply != nil {
			status, body = reply(method)
		}
		h := http.Header{}
		h.Set("Content-Type", "application/json")
		return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: h}, nil
	})}
}

func catalogReplyOK(method string) (int, string) {
	switch method {
	case "artist.getTopTracks":
		return 200, `{"toptracks":{"track":[{"name":"Title","listeners":"900","mbid":"","artist":{"name":"Artist"}}]}}`
	case "track.getInfo":
		return 200, `{"track":{"name":"Title","listeners":"900","duration":"200000","artist":{"name":"Artist"}}}`
	case "track.search":
		return 200, `{"results":{"trackmatches":{"track":[]}}}`
	case "user.getrecenttracks":
		return 200, lastfmEmptyRecentBody
	}
	return 500, `{}`
}

func catalogReplyProRequired(string) (int, string) { return 403, lastfmProRequiredBody }

func TestLastfmCatalogTopTracksSwitchesKeysLikeOtherReads(t *testing.T) {
	useUnthrottledGuard(t)
	resetLastfmKeyState(t)
	clock := useLastfmKeys(t, "bk")
	fake := &keyedLastfmClient{replies: map[string]func(string) (int, string){
		"own": catalogReplyProRequired, "bk": catalogReplyOK}}
	col := &lastfmCatalogMatcher{apiKey: "own", baseURL: "http://catalog.test/2.0/", hc: fake.client(),
		cache: map[string]lastfmCatalogDecision{}, tops: map[string][]lastfmTopTrack{}}
	ctx := context.Background()

	// 个人 key 第一次撞上 403 + 33:没查成、不缓存,结论记进个人 key。
	if _, err := col.topTracks(ctx, "Artist"); err == nil {
		t.Fatal("top tracks with a rejected own key should report not-checked")
	}
	if h := readKeysFile(t)[lastfmKeyRoleOwn]; h.State != lastfmKeyStateRejected || h.Error != 33 || h.Status != 403 {
		t.Fatalf("own verdict after artist.getTopTracks 403 + 33 = %+v, want rejected 33 / 403", h)
	}

	// 之后换内置的:查得到、缓存,内置 key 记成功。编目另外两种请求、隔离核对同样走内置的。
	rows, err := col.topTracks(ctx, "Artist")
	if err != nil || len(rows) != 1 || rows[0].Listeners != 900 {
		t.Fatalf("top tracks via the built-in key = %+v, %v", rows, err)
	}
	if h := readKeysFile(t)[lastfmKeyRoleBuiltin]; h.State != lastfmKeyStateOK {
		t.Fatalf("built-in verdict after a good artist.getTopTracks = %+v, want ok", h)
	}
	if _, err := col.probe(ctx, "Artist", "Title"); err != nil {
		t.Fatalf("probe via the built-in key: %v", err)
	}
	if _, err := col.searchTracks(ctx, "Title"); err != nil {
		t.Fatalf("search via the built-in key: %v", err)
	}
	s := newLastfmScrobbler("own", "secret", "sk")
	s.user = "u"
	s.hc = fake.client()
	s.catalog = col
	if _, err := s.lastfmHasScrobbleAt(ctx, lastfmReadKey(s.quarantineCheckPrimaryKey()), 1_700_000_000); err != nil {
		t.Fatalf("quarantine check via the built-in key: %v", err)
	}
	want := "artist.getTopTracks@own,artist.getTopTracks@bk,track.getInfo@bk,track.search@bk,user.getrecenttracks@bk"
	if got := strings.Join(fake.log(), ","); got != want {
		t.Fatalf("requests = %s, want %s", got, want)
	}

	// 内置的也被拒:记进内置 key,之后两把都在歇着,编目请求不发、当没查成。
	fake.set("bk", catalogReplyProRequired)
	if _, err := col.topTracks(ctx, "Other"); err == nil {
		t.Fatal("top tracks should fail once the built-in key is rejected too")
	}
	if h := readKeysFile(t)[lastfmKeyRoleBuiltin]; h.State != lastfmKeyStateRejected || h.Error != 33 {
		t.Fatalf("built-in verdict after 403 + 33 = %+v, want rejected", h)
	}
	before := len(fake.log())
	if _, err := col.topTracks(ctx, "Third"); err == nil {
		t.Fatal("top tracks must report not-checked while every key is rejected")
	}
	if _, err := col.probe(ctx, "Third", "Title"); err == nil {
		t.Fatal("probe must report not-checked while every key is rejected")
	}
	if n := len(fake.log()); n != before {
		t.Fatalf("requests while every key is rejected: %v", fake.log()[before:])
	}
	if _, cached := col.tops[lastfmCatalogArtistKey("Third")]; cached {
		t.Fatal("a skipped lookup must not be cached")
	}

	// 到点再试:个人 key 先到点,真实请求用回它。
	*clock = clock.Add(lastfmKeyRecheck + time.Second)
	fake.set("own", catalogReplyOK)
	if _, err := col.topTracks(ctx, "Third"); err != nil {
		t.Fatalf("top tracks after the recheck: %v", err)
	}
	if got := fake.log()[len(fake.log())-1]; got != "artist.getTopTracks@own" {
		t.Fatalf("first request after the recheck = %s, want the own key again", got)
	}
	if h := readKeysFile(t)[lastfmKeyRoleOwn]; h.State != lastfmKeyStateOK {
		t.Fatalf("own verdict after the recheck succeeded = %+v, want ok", h)
	}
}

// 编目请求只记两种结论:key 被拒、读通。查无此项(200 + 6)、限流、5xx 不碰结论。
func TestLastfmCatalogVerdictOnlyForRejectionOrSuccess(t *testing.T) {
	useUnthrottledGuard(t)
	resetLastfmKeyState(t)
	useLastfmKeys(t, "bk")
	replies := []func(string) (int, string){
		func(string) (int, string) {
			return 200, `{"error":6,"message":"The artist you supplied could not be found"}`
		},
		func(string) (int, string) { return 200, `{"error":29,"message":"Rate limit exceeded"}` },
		func(string) (int, string) { return 502, `<html>bad gateway</html>` },
	}
	for i, reply := range replies {
		fake := &keyedLastfmClient{replies: map[string]func(string) (int, string){"own": reply}}
		col := &lastfmCatalogMatcher{apiKey: "own", baseURL: "http://catalog.test/2.0/", hc: fake.client(),
			cache: map[string]lastfmCatalogDecision{}, tops: map[string][]lastfmTopTrack{}}
		_, _ = col.topTracks(context.Background(), "Artist")
		if _, ok := readKeysFile(t)[lastfmKeyRoleOwn]; ok {
			t.Fatalf("reply %d left a verdict on the own key", i)
		}
	}
}
