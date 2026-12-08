package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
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
		lbLookupFound.reset()
		lbLookupMiss.reset()
		lbLookupBackoffUntil.Store(0)
	}
	reset()
	t.Cleanup(reset)
}

func withLBWriteMode(t *testing.T, mode string) {
	t.Helper()
	setFeatureForTest(t, func(f *featureFlags) { f.ListenBrainzWriteMode = mode })
}

func newWriteModeClient(t *testing.T, f *fakeLBLookup) *lbClient {
	t.Helper()
	resetLiveConfigForTest(t)
	withLBReceiptsFile(t)
	withLBStatusFiles(t)
	resetLBLookupForTest(t)
	srv := f.serve(t)
	return &lbClient{root: srv.URL, token: "tok", hc: srv.Client()}
}

func easonMeta() lbTrackMeta {
	return lbTrackMeta{ArtistName: "陈奕迅", TrackName: "浮夸", ReleaseName: "U87 - Single",
		AdditionalInfo: map[string]any{"submission_client": clientName}}
}

// features.json → 写法:缺省、非法都兜底成「智能」;三个合法值原样过,字符串跟 Swift 侧 rawValue 是契约。
func TestLBWriteModeFlagRoundTrip(t *testing.T) {
	const key = "listenbrainz_write_mode"
	for body, want := range map[string]string{
		`{}`:                        lbWriteSmart,
		`{"` + key + `":"raw"}`:     lbWriteRaw,
		`{"` + key + `":"smart"}`:   lbWriteSmart,
		`{"` + key + `":"match"}`:   lbWriteMatch,
		`{"` + key + `":"strict"}`:  lbWriteSmart,
		`{"listenbrainz_submit":1}`: lbWriteSmart,
	} {
		if got := loadFeatureFlagsFromJSON(t, body).ListenBrainzWriteMode; got != want {
			t.Errorf("%s → %q, want %q", body, got, want)
		}
	}
	if lbWriteRaw+lbWriteSmart+lbWriteMatch != "rawsmartmatch" {
		t.Error("写法字符串跟 Swift 侧 ListenBrainzWriteMode.rawValue 是契约,变了两边一起改")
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
	withLBWriteMode(t, lbWriteRaw)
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
	withLBWriteMode(t, lbWriteSmart)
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

// 匹配:歌手、曲名、专辑换成 MusicBrainz 的写法。
func TestLBWriteMatchUsesMusicBrainzNames(t *testing.T) {
	f := &fakeLBLookup{answer: eason}
	c := newWriteModeClient(t, f)
	withLBWriteMode(t, lbWriteMatch)
	if err := c.submit(context.Background(), "playing_now", 0, easonMeta()); err != nil {
		t.Fatal(err)
	}
	got := f.lastSubmit(t)
	if got.ArtistName != "陳奕迅" || got.TrackName != "浮誇" || got.ReleaseName != "U87" || got.AdditionalInfo["recording_mbid"] != "rec-1" {
		t.Fatalf("匹配档该换成 MusicBrainz 写法(正在播放同样套),got %+v", got)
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
	withLBWriteMode(t, lbWriteSmart)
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

// 查询超时、出错:当场按原样交(不卡提交),之后一段时间不再查。
func TestLBWriteLookupFailureDoesNotBlockSubmit(t *testing.T) {
	for _, c := range []struct {
		name   string
		status int
		delay  time.Duration
	}{{"超时", 0, time.Second}, {"5xx", http.StatusBadGateway, 0}, {"令牌被拒", http.StatusUnauthorized, 0}} {
		t.Run(c.name, func(t *testing.T) {
			f := &fakeLBLookup{answer: eason, status: c.status, delay: c.delay}
			cl := newWriteModeClient(t, f)
			withLBWriteMode(t, lbWriteSmart)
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
	withLBWriteMode(t, lbWriteSmart)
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
