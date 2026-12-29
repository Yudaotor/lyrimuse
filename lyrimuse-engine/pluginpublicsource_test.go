package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
)

// 发出这台机器的封面 / 歌词来源字段里,自定义歌词来源只写 plugin、不带 id;内置来源照旧写自己的名字。
func TestPublicSourceNameHidesPluginID(t *testing.T) {
	for in, want := range map[string]string{
		"plugin:org.example.lyrics": "plugin",
		"plugin:":                   "plugin",
		"netease":                   "netease",
		"device":                    "device",
		"":                          "",
		"plugins":                   "plugins",
	} {
		if got := publicSourceName(in); got != want {
			t.Errorf("publicSourceName(%q) = %q,要 %q", in, got, want)
		}
	}
	src, err := os.ReadFile("../lyrimuse/Sources/LyrimuseCore/Lyrics/LyricPlugins.swift")
	if err != nil {
		t.Fatal(err)
	}
	if !containsCode(string(src), `public static let anonymousName = "`+pluginPublicSource+`"`) {
		t.Error("pluginPublicSource 跟 App 的 LyricPluginSource.anonymousName 不一致")
	}
}

// 交给 ListenBrainz 的 additional_info 里插件来源只写 plugin;重发队列里更早排进去、还带着 id 的那份,发出去的请求体里同样
// 没有 id。内置来源照旧。
func TestListenBrainzSubmissionCarriesGenericPluginSource(t *testing.T) {
	useFreshPluginCovers(t)
	resetArtworkRelayState(t)
	const id = "org.example.lyrics"
	info := lbMetaWith(snapshot{Title: "歌名", Artist: "歌手"},
		map[string]string{"cover_source": "netease", "lyrics_source": pluginSourcePrefix + id}).AdditionalInfo
	if info["lyrics_source"] != "plugin" || info["cover_source"] != "netease" {
		t.Errorf("lbMetaWith:lyrics_source = %v,cover_source = %v", info["lyrics_source"], info["cover_source"])
	}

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
	queued := lbTrackMeta{ArtistName: "歌手", TrackName: "歌名", AdditionalInfo: map[string]any{
		"cover_url": "https://lyrics.example/cover/9.png", "cover_source": pluginSourcePrefix + id, "lyrics_source": pluginSourcePrefix + id}}
	if err := c.submit(context.Background(), "single", 1_700_000_000, queued); err != nil {
		t.Fatal(err)
	}
	builtin := lbTrackMeta{ArtistName: "歌手", TrackName: "歌名", AdditionalInfo: map[string]any{"cover_source": "netease", "lyrics_source": "qq"}}
	if err := c.submit(context.Background(), "playing_now", 0, builtin); err != nil {
		t.Fatal(err)
	}
	mu.Lock()
	defer mu.Unlock()
	if len(bodies) != 2 {
		t.Fatalf("请求体:%q", bodies)
	}
	if strings.Contains(bodies[0], id) || strings.Contains(bodies[0], "lyrics.example") ||
		!strings.Contains(bodies[0], `"cover_source":"plugin"`) || !strings.Contains(bodies[0], `"lyrics_source":"plugin"`) {
		t.Errorf("队列里那份的请求体:%s", bodies[0])
	}
	if !strings.Contains(bodies[1], `"cover_source":"netease"`) || !strings.Contains(bodies[1], `"lyrics_source":"qq"`) {
		t.Errorf("内置来源的请求体:%s", bodies[1])
	}
}

// 推给网页中继的状态里插件来源只写 plugin:假中继收到的 /push 请求体里没有插件 id;内置来源照旧。
func TestRelayPushCarriesGenericPluginSource(t *testing.T) {
	useFreshPluginCovers(t)
	resetArtworkRelayState(t)
	const id = "org.example.lyrics"
	var mu sync.Mutex
	var bodies []string
	relay := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		mu.Lock()
		bodies = append(bodies, r.URL.Path+" "+string(b))
		mu.Unlock()
		w.WriteHeader(http.StatusOK)
	}))
	defer relay.Close()
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		enrichKey("歌手", "插件歌", "专辑"): {Lyrics: bt("[00:01.00]词"), LyricsSource: pluginSourcePrefix + id, CoverSource: pluginSourcePrefix + id},
		enrichKey("歌手", "内置歌", "专辑"): {Lyrics: bt("[00:01.00]词"), LyricsSource: "qq", CoverSource: "netease"},
	}))
	cfg := &config{StateRelayURL: relay.URL, StateRelayToken: "tok"}
	for _, title := range []string{"插件歌", "内置歌"} {
		st := relayState(snapshot{Artist: "歌手", Title: title, Album: "专辑", Remote: true}, true, "mac", 0, true)
		if err := postRelay(context.Background(), cfg, "/push", st); err != nil {
			t.Fatal(err)
		}
	}
	mu.Lock()
	defer mu.Unlock()
	if len(bodies) != 2 {
		t.Fatalf("请求体:%q", bodies)
	}
	if strings.Contains(bodies[0], id) || !strings.Contains(bodies[0], `"coverSource":"plugin"`) || !strings.Contains(bodies[0], `"lyricsSource":"plugin"`) {
		t.Errorf("插件来源的请求体:%s", bodies[0])
	}
	if !strings.Contains(bodies[1], `"coverSource":"netease"`) || !strings.Contains(bodies[1], `"lyricsSource":"qq"`) {
		t.Errorf("内置来源的请求体:%s", bodies[1])
	}
}

// outbound-preview 交回的两份跟真实发送同一条路:插件来源只写 plugin,内置原样。
func TestOutboundPreviewShowsGenericPluginSource(t *testing.T) {
	out, err := outboundPreview("netease", pluginSourcePrefix+"org.example.preview")
	if err != nil {
		t.Fatal(err)
	}
	var lb struct {
		Payload []struct {
			TrackMetadata lbTrackMeta `json:"track_metadata"`
		} `json:"payload"`
	}
	var relay map[string]any
	if json.Unmarshal(out["listenbrainz"], &lb) != nil || len(lb.Payload) != 1 || json.Unmarshal(out["relay"], &relay) != nil {
		t.Fatalf("输出:%s", out)
	}
	ai := lb.Payload[0].TrackMetadata.AdditionalInfo
	if ai["lyrics_source"] != "plugin" || ai["cover_source"] != "netease" || relay["lyricsSource"] != "plugin" || relay["coverSource"] != "netease" {
		t.Errorf("ListenBrainz %v,中继 %v / %v", ai, relay["lyricsSource"], relay["coverSource"])
	}
}
