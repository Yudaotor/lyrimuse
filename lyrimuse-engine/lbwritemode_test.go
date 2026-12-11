package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"
)

// ListenBrainz 写法三档(lbwritemode.go)。假服务器同时当 metadata/lookup 和 submit-listens。

type fakeLBLookup struct {
	mu      sync.Mutex
	gets    []string // 每次 GET 的 recording_name
	posts   int      // POST 批量查询次数
	auth    []string
	answer  func(artist, recording, release string) map[string]any
	status  int // 非 0:lookup 一律回这个状态码
	delay   time.Duration
	submits []lbTrackMeta
}

func (f *fakeLBLookup) serve(t *testing.T) *httptest.Server {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/1/metadata/lookup/" && r.Method == http.MethodGet:
			q := r.URL.Query()
			f.mu.Lock()
			f.gets = append(f.gets, q.Get("recording_name"))
			f.auth = append(f.auth, r.Header.Get("Authorization"))
			status, delay := f.status, f.delay
			f.mu.Unlock()
			if delay > 0 {
				select {
				case <-time.After(delay):
				case <-r.Context().Done():
					return
				}
			}
			if status != 0 {
				w.WriteHeader(status)
				return
			}
			_ = json.NewEncoder(w).Encode(f.answer(q.Get("artist_name"), q.Get("recording_name"), q.Get("release_name")))
		case r.URL.Path == "/1/metadata/lookup/" && r.Method == http.MethodPost:
			var body struct {
				Recordings []map[string]string `json:"recordings"`
			}
			_ = json.NewDecoder(r.Body).Decode(&body)
			f.mu.Lock()
			f.posts++
			f.mu.Unlock()
			out := make([]map[string]any, 0, len(body.Recordings))
			for _, rec := range body.Recordings {
				out = append(out, f.answer(rec["artist_name"], rec["recording_name"], rec["release_name"]))
			}
			_ = json.NewEncoder(w).Encode(out)
		case r.URL.Path == "/1/submit-listens":
			var body struct {
				Payload []struct {
					TrackMetadata lbTrackMeta `json:"track_metadata"`
				} `json:"payload"`
			}
			b, _ := io.ReadAll(r.Body)
			_ = json.Unmarshal(b, &body)
			f.mu.Lock()
			for _, p := range body.Payload {
				f.submits = append(f.submits, p.TrackMetadata)
			}
			f.mu.Unlock()
			_, _ = w.Write([]byte(`{"status":"ok"}`))
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)
	return srv
}

func (f *fakeLBLookup) lastSubmit(t *testing.T) lbTrackMeta {
	t.Helper()
	f.mu.Lock()
	defer f.mu.Unlock()
	if len(f.submits) == 0 {
		t.Fatal("没收到提交")
	}
	return f.submits[len(f.submits)-1]
}

func (f *fakeLBLookup) getCount() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.gets)
}

// MusicBrainz 上「陳奕迅 - 浮誇」(繁体写法)、专辑 U87。
func eason(artist, recording, release string) map[string]any {
	if normLoose(recording) != normLoose("浮夸") {
		return map[string]any{}
	}
	return map[string]any{"artist_credit_name": "陳奕迅", "artist_mbids": []string{"a-1"}, "recording_mbid": "rec-1",
		"recording_name": "浮誇", "release_mbid": "rel-1", "release_name": "U87"}
}

func resetLBLookupForTest(t *testing.T) {
	t.Helper()
	reset := func() {
		lbLookupInflightWG.Wait()
		lbISRCInflightWG.Wait()
		lbISRCBackoffTill.Store(0)
		lbLookupFound.reset()
		lbLookupMiss.reset()
		lbLookupBackoffUntil.Store(0)
	}
	reset()
	t.Cleanup(reset)
}

// withLBWriteMode 换 ListenBrainz 的档位(智能 / 原始;自定义的子选项用 withLBCustom)。
func withLBWriteMode(t *testing.T, mode string) {
	t.Helper()
	m := resolveMatchSettings("listenbrainz_write_mode", mode, lastfmMatchSmart, nil, nil, nil)
	setFeatureForTest(t, func(f *featureFlags) { f.ListenBrainzWriteMode, f.ListenBrainzMatch = m.Mode, m })
}

// withLBCustom:「自定义」档,歌名、歌手各自的子选项。
func withLBCustom(t *testing.T, artist, track, firstOnly bool) {
	t.Helper()
	m := lastfmMatchSettings{Mode: lastfmMatchCustom, Artist: artist, Track: track, FirstArtistOnly: firstOnly}
	setFeatureForTest(t, func(f *featureFlags) { f.ListenBrainzWriteMode, f.ListenBrainzMatch = m.Mode, m })
}

// withLBCatalog 换 ListenBrainz 用的编目匹配器(nil = 没有编目,歌手、歌名按原样),测完还原。
func withLBCatalog(t *testing.T, c *lastfmCatalogMatcher) {
	t.Helper()
	saved := lbCatalog.Load()
	lbCatalog.Store(c)
	t.Cleanup(func() { lbCatalog.Store(saved) })
}

func newWriteModeClient(t *testing.T, f *fakeLBLookup) *lbClient {
	t.Helper()
	resetLiveConfigForTest(t)
	withLBReceiptsFile(t)
	withLBStatusFiles(t)
	resetLBLookupForTest(t)
	withLBCatalog(t, nil)
	srv := f.serve(t)
	return &lbClient{root: srv.URL, token: "tok", hc: srv.Client()}
}

func easonMeta() lbTrackMeta {
	return lbTrackMeta{ArtistName: "陈奕迅", TrackName: "浮夸", ReleaseName: "U87 - Single",
		AdditionalInfo: map[string]any{"submission_client": clientName}}
}

// features.json → 写法:缺省、非法都兜底成「智能」;档位跟 Last.fm 同一套字符串(Swift 侧 LastfmMatchMode.rawValue 是契约);
// 自定义读三个子键;旧值 "match" 读成「自定义、歌名歌手都匹配条目」(跟 App 的迁移结果一样)。
func TestLBWriteModeFlagRoundTrip(t *testing.T) {
	const key = "listenbrainz_write_mode"
	smart := lastfmMatchSettings{Mode: lastfmMatchSmart, Artist: true, Track: true}
	for body, want := range map[string]lastfmMatchSettings{
		`{}`:                        smart,
		`{"` + key + `":"raw"}`:     {Mode: lastfmMatchRaw},
		`{"` + key + `":"smart"}`:   smart,
		`{"` + key + `":"strict"}`:  smart,
		`{"listenbrainz_submit":1}`: smart,
		`{"` + key + `":"match"}`:   {Mode: lastfmMatchCustom, Artist: true, Track: true},
		`{"` + key + `":"custom"}`:  {Mode: lastfmMatchCustom},
		`{"` + key + `":"custom","listenbrainz_match_track":true,"listenbrainz_match_first_artist_only":true}`: {
			Mode: lastfmMatchCustom, Track: true, FirstArtistOnly: true},
		`{"` + key + `":"smart","listenbrainz_match_artist":false,"listenbrainz_match_first_artist_only":true}`: smart,
	} {
		got := loadFeatureFlagsFromJSON(t, body)
		if got.ListenBrainzMatch != want || got.ListenBrainzWriteMode != want.Mode {
			t.Errorf("%s → %+v (%q), want %+v", body, got.ListenBrainzMatch, got.ListenBrainzWriteMode, want)
		}
	}
	if lastfmMatchSmart+lastfmMatchCustom+lastfmMatchRaw+lbWriteLegacyMatch != "smartcustomrawmatch" {
		t.Error("档位字符串跟 Swift 侧 LastfmMatchMode.rawValue、迁移前的旧值是契约,变了两边一起改")
	}
	f := loadFeatureFlagsFromJSON(t, `{}`)
	if f.ListenBrainzPaused || f.ListenBrainzShortTracks || f.ListenBrainzScrobblePoint != scrobblePointHalf {
		t.Errorf("缺省:提交开着、短曲目不交、时点官方规则,got %+v", f)
	}
	f = loadFeatureFlagsFromJSON(t, `{"listenbrainz_submit":false,"listenbrainz_short_tracks":true,"listenbrainz_scrobble_point":"end"}`)
	if !f.ListenBrainzPaused || !f.ListenBrainzShortTracks || f.ListenBrainzScrobblePoint != scrobblePointEnd {
		t.Errorf("显式值没读进来,got %+v", f)
	}
}

// 原样:不查、不改。
func TestLBWriteRawSendsAsIs(t *testing.T) {
	f := &fakeLBLookup{answer: eason}
	c := newWriteModeClient(t, f)
	withLBWriteMode(t, lastfmMatchRaw)
	if err := c.submit(context.Background(), "single", 1790000000, easonMeta()); err != nil {
		t.Fatal(err)
	}
	got := f.lastSubmit(t)
	if got.ArtistName != "陈奕迅" || got.TrackName != "浮夸" || got.ReleaseName != "U87 - Single" || got.AdditionalInfo["recording_mbid"] != nil {
		t.Fatalf("原样档不该改:%+v", got)
	}
	if f.getCount() != 0 {
		t.Fatal("原样档不该查")
	}
}

// 智能:歌手、曲名照原样,专辑去尾巴,附上三样 MBID;同一写法第二次走缓存。入参不被改。
func TestLBWriteSmartAttachesMBIDs(t *testing.T) {
	f := &fakeLBLookup{answer: eason}
	c := newWriteModeClient(t, f)
	withLBWriteMode(t, lastfmMatchSmart)
	meta := easonMeta()
	for i := 0; i < 2; i++ {
		if err := c.submit(context.Background(), "single", 1790000000+int64(i), meta); err != nil {
			t.Fatal(err)
		}
	}
	got := f.lastSubmit(t)
	if got.ArtistName != "陈奕迅" || got.TrackName != "浮夸" || got.ReleaseName != "U87" {
		t.Fatalf("智能档:歌手曲名不改、专辑去尾巴,got %+v", got)
	}
	if got.AdditionalInfo["recording_mbid"] != "rec-1" || got.AdditionalInfo["release_mbid"] != "rel-1" ||
		!reflect.DeepEqual(got.AdditionalInfo["artist_mbids"], []any{"a-1"}) || got.AdditionalInfo["submission_client"] != clientName {
		t.Fatalf("智能档该附上 MBID、原有字段保留,got %+v", got.AdditionalInfo)
	}
	if n := f.getCount(); n != 1 {
		t.Fatalf("同一写法只查一次,查了 %d 次", n)
	}
	if f.auth[0] != "Token tok" {
		t.Fatalf("查询要带令牌,got %q", f.auth[0])
	}
	if meta.ReleaseName != "U87 - Single" || meta.AdditionalInfo["recording_mbid"] != nil {
		t.Fatal("不该改调用方的载荷(挂起、待重发队列里存的是原样)")
	}
}

// 查不到、对不上、跟 ISRC 认的录音不是同一条:不附 MBID(智能档专辑照样去尾巴);查不到的也缓存。
func TestLBWriteSmartFallsBack(t *testing.T) {
	f := &fakeLBLookup{answer: func(artist, recording, release string) map[string]any {
		switch recording {
		case "认错":
			return map[string]any{"artist_credit_name": "别人", "recording_mbid": "rec-x", "recording_name": "别的歌"}
		case "有 ISRC":
			return map[string]any{"artist_credit_name": "歌手", "recording_mbid": "rec-y", "recording_name": "有 ISRC"}
		case "别的专辑":
			return map[string]any{"artist_credit_name": "歌手", "recording_mbid": "rec-z", "recording_name": "别的专辑",
				"release_mbid": "rel-z", "release_name": "精选集"}
		}
		return map[string]any{}
	}}
	c := newWriteModeClient(t, f)
	withLBWriteMode(t, lastfmMatchSmart)
	send := func(title, album string, info map[string]any) lbTrackMeta {
		t.Helper()
		if info == nil {
			info = map[string]any{}
		}
		m := lbTrackMeta{ArtistName: "歌手", TrackName: title, ReleaseName: album, AdditionalInfo: info}
		if err := c.submit(context.Background(), "single", 1790000000, m); err != nil {
			t.Fatal(err)
		}
		return f.lastSubmit(t)
	}
	if got := send("没有", "碟 - EP", nil); got.ReleaseName != "碟" || got.AdditionalInfo["recording_mbid"] != nil {
		t.Fatalf("查不到:按原样交、专辑去尾巴,got %+v", got)
	}
	send("没有", "碟 - EP", nil)
	if n := f.getCount(); n != 1 {
		t.Fatalf("查不到的也缓存,查了 %d 次", n)
	}
	if got := send("认错", "碟", nil); got.AdditionalInfo["recording_mbid"] != nil {
		t.Fatalf("歌手曲名都对不上的不用,got %+v", got.AdditionalInfo)
	}
	if got := send("有 ISRC", "碟", map[string]any{"recording_mbid": "rec-isrc"}); got.AdditionalInfo["recording_mbid"] != "rec-isrc" {
		t.Fatalf("ISRC 认的录音为准,got %+v", got.AdditionalInfo)
	}
	got := send("别的专辑", "碟", nil)
	if got.AdditionalInfo["recording_mbid"] != "rec-z" || got.AdditionalInfo["release_mbid"] != nil || got.ReleaseName != "碟" {
		t.Fatalf("专辑名对不上时不附发行,got %+v", got)
	}
}

// 查询出错:当场按原样交(不卡提交),之后一段时间不再查。没等到(超时)见 TestLBLookupOutlivesSubmitBudget。
func TestLBWriteLookupFailureDoesNotBlockSubmit(t *testing.T) {
	for _, c := range []struct {
		name   string
		status int
		delay  time.Duration
	}{{"5xx", http.StatusBadGateway, 0}, {"令牌被拒", http.StatusUnauthorized, 0}} {
		t.Run(c.name, func(t *testing.T) {
			f := &fakeLBLookup{answer: eason, status: c.status, delay: c.delay}
			cl := newWriteModeClient(t, f)
			withLBWriteMode(t, lastfmMatchSmart)
			saved := lbLookupTimeout
			lbLookupTimeout = 50 * time.Millisecond
			t.Cleanup(func() { lbLookupTimeout = saved })
			start := time.Now()
			if err := cl.submit(context.Background(), "single", 1790000000, easonMeta()); err != nil {
				t.Fatal(err)
			}
			if d := time.Since(start); d > 500*time.Millisecond {
				t.Fatalf("查询拖慢了提交:%v", d)
			}
			if got := f.lastSubmit(t); got.ReleaseName != "U87" || got.AdditionalInfo["recording_mbid"] != nil {
				t.Fatalf("查不成按原样交(专辑照样去尾巴),got %+v", got)
			}
			if err := cl.submit(context.Background(), "single", 1790000001, easonMeta()); err != nil {
				t.Fatal(err)
			}
			if n := f.getCount(); n != 1 {
				t.Fatalf("出错之后退避期内不再查,查了 %d 次", n)
			}
		})
	}
}

// 查询参数:专辑去尾巴;三样超过 250 字符就不带专辑,歌手加曲名还超就不查。
func TestLBLookupQueryLimits(t *testing.T) {
	q, ok := newLBLookupQuery(lbTrackMeta{ArtistName: " A ", TrackName: "T", ReleaseName: "R - Single"})
	if !ok || q.artist != "A" || q.release != "R" {
		t.Fatalf("got %+v ok=%v", q, ok)
	}
	long := strings.Repeat("长", 125)
	if q, ok := newLBLookupQuery(lbTrackMeta{ArtistName: long, TrackName: long, ReleaseName: "R"}); !ok || q.release != "" {
		t.Fatalf("正好 250 字的歌手加曲名该查、不带专辑,got %+v ok=%v", q, ok)
	}
	if _, ok := newLBLookupQuery(lbTrackMeta{ArtistName: long, TrackName: long + "x"}); ok {
		t.Fatal("歌手加曲名超过 250 字不该查")
	}
	if _, ok := newLBLookupQuery(lbTrackMeta{ArtistName: "A"}); ok {
		t.Fatal("没曲名不该查")
	}
}

// 补交:先按批(POST)查好,导入载荷按写法改写。
func TestLBBackfillAppliesWriteMode(t *testing.T) {
	setUpLBBackfill(t)
	f := &fakeLBLookup{answer: eason}
	c := newWriteModeClient(t, f)
	withLBWriteMode(t, lastfmMatchSmart)
	base := time.Now().Add(-48 * time.Hour).Unix()
	appendListen("", "陈奕迅", "浮夸", "U87 - Single", base, 200)
	appendListen("", "陈奕迅", "浮夸", "U87 - Single", base+600, 200)
	appendListen("", "某人", "查不到", "碟 - EP", base+1200, 200)
	out := runLBBackfill(context.Background(), lbBackfillTarget{root: c.root, token: "tok", user: "me", hc: c.hc}, false)
	if out.Accepted != 3 {
		t.Fatalf("outcome: %+v", out)
	}
	if f.posts != 1 || f.getCount() != 0 {
		t.Fatalf("补交按批查一次(去重),POST %d 次、GET %d 次", f.posts, f.getCount())
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if len(f.submits) != 3 {
		t.Fatalf("submits: %+v", f.submits)
	}
	for _, s := range f.submits {
		switch s.TrackName {
		case "浮夸":
			if s.ReleaseName != "U87" || s.AdditionalInfo["recording_mbid"] != "rec-1" {
				t.Errorf("查到的该附 MBID:%+v", s)
			}
		case "查不到":
			if s.ReleaseName != "碟" || s.AdditionalInfo["recording_mbid"] != nil {
				t.Errorf("查不到的按原样、专辑去尾巴:%+v", s)
			}
		}
	}
}

// ISRC 认的录音跟查到的不是同一条:录音、发行信 ISRC;查到的署名对得上原样歌手时照样附 artist_mbids(合唱署名含原样歌手也算),
// 对不上的不附。
func TestLBWriteSmartISRCMismatchKeepsArtistMBIDs(t *testing.T) {
	f := &fakeLBLookup{answer: func(artist, recording, release string) map[string]any {
		switch recording {
		case "When Doves Cry":
			return map[string]any{"artist_credit_name": "Prince and The Revolution", "artist_mbids": []string{"mb-prince", "mb-rev"},
				"recording_mbid": "rec-single", "recording_name": "When Doves Cry", "release_mbid": "rel-single", "release_name": "Purple Rain"}
		case "同名":
			return map[string]any{"artist_credit_name": "另一位", "artist_mbids": []string{"mb-other"},
				"recording_mbid": "rec-other", "recording_name": "同名"}
		}
		return map[string]any{}
	}}
	c := newWriteModeClient(t, f)
	withLBWriteMode(t, lastfmMatchSmart)
	send := func(artist, title string) lbTrackMeta {
		t.Helper()
		m := lbTrackMeta{ArtistName: artist, TrackName: title, ReleaseName: "Purple Rain",
			AdditionalInfo: map[string]any{"recording_mbid": "rec-isrc"}}
		if err := c.submit(context.Background(), "single", 1790000000, m); err != nil {
			t.Fatal(err)
		}
		return f.lastSubmit(t)
	}
	got := send("Prince", "When Doves Cry")
	if got.AdditionalInfo["recording_mbid"] != "rec-isrc" || got.AdditionalInfo["release_mbid"] != nil {
		t.Fatalf("录音、发行信 ISRC,got %+v", got.AdditionalInfo)
	}
	if !reflect.DeepEqual(got.AdditionalInfo["artist_mbids"], []any{"mb-prince", "mb-rev"}) {
		t.Fatalf("署名对得上原样歌手时照样附 artist_mbids,got %+v", got.AdditionalInfo)
	}
	if got := send("Prince", "同名"); got.AdditionalInfo["artist_mbids"] != nil {
		t.Fatalf("署名对不上的不附 artist_mbids,got %+v", got.AdditionalInfo)
	}
}

// 按编目改了歌手或曲名时,把「播放器写法 → 上送写法」记进 lyrimuse-listenbrainz-rewrites.json(App 读它算「第 N 次」);
// 没改写法的不记;同一条不重复写盘。
func TestLBWriteMatchRecordsRewrite(t *testing.T) {
	f := &fakeLBLookup{answer: eason}
	c := newWriteModeClient(t, f)
	path := filepath.Join(t.TempDir(), "lyrimuse"+lbRewritesFileName)
	savedPath := lbRewritesPath
	lbRewritesPath = path
	lbRewritesMu.Lock()
	lbRewritesSeen = map[string]lbRewriteEntry{}
	lbRewritesMu.Unlock()
	t.Cleanup(func() {
		lbRewritesMu.Lock()
		lbRewritesPath, lbRewritesSeen = savedPath, map[string]lbRewriteEntry{}
		lbRewritesMu.Unlock()
	})

	withLBWriteMode(t, lastfmMatchSmart)
	if err := c.submit(context.Background(), "single", 1790000000, easonMeta()); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path); err == nil {
		t.Fatal("编目里没有结论、写法没改,不该记")
	}
	withLBCatalog(t, seededCatalog(t, "陈奕迅\n浮夸", lastfmCatalogDecision{Verdict: verdictMatch, Artist: "陳奕迅", Track: "浮誇"}))
	if err := c.submit(context.Background(), "single", 1790000001, easonMeta()); err != nil {
		t.Fatal(err)
	}
	var got map[string]lbRewriteEntry
	data, err := os.ReadFile(path)
	if err != nil || json.Unmarshal(data, &got) != nil {
		t.Fatalf("按编目改了写法该记下: %v", err)
	}
	e, ok := got["陈奕迅\n浮夸"]
	if len(got) != 1 || !ok || e.Verdict != "match" || e.Artist != "陳奕迅" || e.Track != "浮誇" || e.TS == 0 {
		t.Fatalf("记的对应不对: %+v", got)
	}
	st, _ := os.Stat(path)
	if err := c.submit(context.Background(), "single", 1790000002, easonMeta()); err != nil {
		t.Fatal(err)
	}
	if st2, _ := os.Stat(path); !st2.ModTime().Equal(st.ModTime()) {
		t.Error("同一条对应不重复写盘")
	}
	// 共用样例:App 侧 selftest 用同一份内容核对 ScrobbleRewriteFamilies 读得懂。
	sample, err := os.ReadFile("../shared/testdata/listenbrainz-rewrites.json")
	if err != nil {
		t.Fatal(err)
	}
	var s map[string]lbRewriteEntry
	if json.Unmarshal(sample, &s) != nil || s["陈奕迅\n浮夸"].Artist != "陳奕迅" || s["陈奕迅\n浮夸"].Verdict != "match" {
		t.Fatalf("共用样例跟引擎写出的形状对不上: %s", sample)
	}
}

// 超过上限按 ts 删最旧的。
// 只改了曲名、歌手没变的也要记;两样都没变的不记。
func TestLBRewritesTitleOnlyChange(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rw.json")
	savedPath := lbRewritesPath
	lbRewritesPath = path
	t.Cleanup(func() {
		lbRewritesMu.Lock()
		lbRewritesPath, lbRewritesSeen = savedPath, map[string]lbRewriteEntry{}
		lbRewritesMu.Unlock()
	})
	noteLBRewrite(lbTrackMeta{ArtistName: "Prince", TrackName: "Purple Rain"}, lbTrackMeta{ArtistName: "Prince", TrackName: "Purple Rain"})
	if _, err := os.Stat(path); err == nil {
		t.Fatal("写法没变不该写盘")
	}
	noteLBRewrite(lbTrackMeta{ArtistName: "Prince", TrackName: "purple rain"}, lbTrackMeta{ArtistName: "Prince", TrackName: "Purple Rain"})
	var got map[string]lbRewriteEntry
	data, _ := os.ReadFile(path)
	if json.Unmarshal(data, &got) != nil || got["Prince\npurple rain"].Track != "Purple Rain" {
		t.Fatalf("只改了曲名也该记,got %v", got)
	}
}

func TestLBRewritesPruneOldest(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rw.json")
	all := map[string]lbRewriteEntry{}
	for i := 0; i < lbRewritesMax; i++ {
		all[fmt.Sprintf("a\n%d", i)] = lbRewriteEntry{Verdict: "match", Artist: "A", Track: "T", TS: int64(1000 + i)}
	}
	data, _ := json.Marshal(all)
	if err := os.WriteFile(path, data, 0o644); err != nil {
		t.Fatal(err)
	}
	savedPath := lbRewritesPath
	lbRewritesPath = path
	t.Cleanup(func() {
		lbRewritesMu.Lock()
		lbRewritesPath, lbRewritesSeen = savedPath, map[string]lbRewriteEntry{}
		lbRewritesMu.Unlock()
	})
	noteLBRewrite(lbTrackMeta{ArtistName: "x", TrackName: "y"}, lbTrackMeta{ArtistName: "X", TrackName: "Y"})
	var got map[string]lbRewriteEntry
	data, _ = os.ReadFile(path)
	if json.Unmarshal(data, &got) != nil || len(got) != lbRewritesMax {
		t.Fatalf("应留 %d 条,got %d", lbRewritesMax, len(got))
	}
	if _, ok := got["a\n0"]; ok {
		t.Error("最旧的那条该删掉")
	}
	if got["x\ny"].Artist != "X" {
		t.Error("新的一条该留下")
	}
}

// 查匹配条目报进度:开查前报 (0, 要查的首数),一组录音查完报只差录音的那几首,之后每判完一首编目报一次;编目、录音都查过的
// 和同一首第二次出现的不算。报的时候看假服务器已收到的请求,对得上「查完几首」。
func TestPrefetchLBLookupsReportsEachSongAsItIsLookedUp(t *testing.T) {
	f := &fakeLBLookup{answer: eason}
	c := newWriteModeClient(t, f)
	withLBWriteMode(t, lastfmMatchSmart)
	responses := map[string]probeResp{}
	for _, s := range []string{"S0", "S1", "S2"} {
		responses[infoKey("A", s)] = probeResp{body: notFoundJSON}
	}
	col, cs := newCatalogServer(t, responses)
	for _, s := range []string{"S3", "S4"} {
		d := lastfmCatalogDecision{Verdict: verdictKeep, Artist: "A", Track: s, Scope: scopeAll.id(), TS: time.Now().Unix(),
			V: lastfmCatalogDecisionVersion, Ext: lastfmCatalogExtVersion, Tail: lastfmCatalogTailVersion}
		col.cache[infoKey("A", s)] = d
	}
	withLBCatalog(t, col)
	known, _ := newLBLookupQuery(lbTrackMeta{ArtistName: "A", TrackName: "S4"})
	storeLBLookup(known, lbMBMatch{})
	metas := []lbTrackMeta{{ArtistName: "A", TrackName: "S0"}, {ArtistName: "A", TrackName: "S1"}, {ArtistName: "A", TrackName: "S0"},
		{ArtistName: "A", TrackName: "S2"}, {ArtistName: "A", TrackName: "S3"}, {ArtistName: "A", TrackName: "S4"}}
	type seen struct{ done, total, catalogSongs, lookupPosts int }
	var got []seen
	prefetchLBLookups(context.Background(), c.hc, c.root, "tok", metas, func(done, total int) {
		cs.mu.Lock()
		songs := 0
		for k := range cs.calls {
			if strings.HasPrefix(k, "A\n") {
				songs++
			}
		}
		cs.mu.Unlock()
		f.mu.Lock()
		posts := f.posts
		f.mu.Unlock()
		got = append(got, seen{done, total, songs, posts})
	})
	want := []seen{{0, 4, 0, 0}, {1, 4, 0, 1}, {2, 4, 1, 1}, {3, 4, 2, 1}, {4, 4, 3, 1}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("progress = %+v, want %+v", got, want)
	}
	var none []seen
	prefetchLBLookups(context.Background(), c.hc, c.root, "tok", metas, func(done, total int) { none = append(none, seen{done, total, 0, 0}) })
	if len(none) != 0 || f.posts != 1 {
		t.Fatalf("都查过了不该再报、再查:%+v posts=%d", none, f.posts)
	}
}
