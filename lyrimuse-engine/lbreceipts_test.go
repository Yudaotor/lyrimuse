package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

// withLBReceiptsFile:回执文件指到临时目录,测试结束还原。
func withLBReceiptsFile(t *testing.T) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "lb-receipts.json")
	lbReceiptsMu.Lock()
	savedPath, savedState, savedSeq := lbReceiptsPath, lbReceipts, lbAnnounceSeq
	lbReceiptsMu.Unlock()
	setLBReceiptsPath(path)
	t.Cleanup(func() {
		lbReceiptsMu.Lock()
		lbReceiptsPath, lbReceipts, lbAnnounceSeq = savedPath, savedState, savedSeq
		lbReceiptsMu.Unlock()
	})
	return path
}

func readLBReceipts(t *testing.T, path string) (lbReceiptsFile, bool) {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		return lbReceiptsFile{}, false
	}
	var f lbReceiptsFile
	if err := json.Unmarshal(b, &f); err != nil {
		t.Fatalf("receipts file unreadable: %v", err)
	}
	return f, true
}

// 假 LB:记下每次提交的 query,playing_now 带 return_msid 时回 msid。
type fakeLBSubmit struct {
	mu      sync.Mutex
	queries []string
	types   []string
	msid    string
}

func (f *fakeLBSubmit) server(t *testing.T) *httptest.Server {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			ListenType string `json:"listen_type"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		f.mu.Lock()
		f.queries = append(f.queries, r.URL.RawQuery)
		f.types = append(f.types, body.ListenType)
		msid := f.msid
		f.mu.Unlock()
		if body.ListenType == "playing_now" && r.URL.Query().Get("return_msid") != "" && msid != "" {
			w.Write([]byte(`{"status":"ok","recording_msid":"` + msid + `"}`))
			return
		}
		w.Write([]byte(`{"status":"ok"}`))
	}))
	t.Cleanup(srv.Close)
	return srv
}

// playing_now 带 return_msid、回执里的 msid 交回来;single 不带。
func TestLBPlayingNowAsksForMSID(t *testing.T) {
	resetLiveConfigForTest(t)
	withLBReceiptsFile(t)
	fake := &fakeLBSubmit{msid: "d23f4719-9212-49f0-ad08-ddbfbfc50d6f"}
	srv := fake.server(t)
	c := &lbClient{root: srv.URL, token: "tok", hc: srv.Client()}
	meta := lbTrackMeta{ArtistName: "A", TrackName: "T", AdditionalInfo: map[string]any{}}
	msid, err := c.submitWithReceipt(context.Background(), "playing_now", 0, meta)
	if err != nil || msid != fake.msid {
		t.Fatalf("playing_now should return the receipt msid, got %q err=%v", msid, err)
	}
	if _, err := c.submitWithReceipt(context.Background(), "single", 1790000000, meta); err != nil {
		t.Fatal(err)
	}
	if len(fake.queries) != 2 || fake.queries[0] != "return_msid=true" || fake.queries[1] != "" {
		t.Fatalf("only playing_now carries return_msid: %q", fake.queries)
	}
}

// 回执文件:有 msid 写 now_playing(连同上报时带的 recording_mbid);回执缺 msid、也没带 mbid 不写;晚到的旧回执不盖新的;
// 同样的回执不重写。
func TestLBNowPlayingReceiptFile(t *testing.T) {
	path := withLBReceiptsFile(t)
	meta := lbTrackMeta{ArtistName: "A", TrackName: "T", ReleaseName: "R", AdditionalInfo: map[string]any{}}

	seq := nextLBAnnounceSeq()
	if noteLBNowPlayingReceipt(seq, meta, "") {
		t.Fatal("no msid and no mbid: nothing to write")
	}
	if _, ok := readLBReceipts(t, path); ok {
		t.Fatal("receipt without identity must not create the file")
	}
	if !noteLBNowPlayingReceipt(seq, meta, " msid-1 ") {
		t.Fatal("receipt with msid should be written")
	}
	f, _ := readLBReceipts(t, path)
	if f.Schema != lbReceiptsSchema || f.NowPlaying == nil || f.NowPlaying.RecordingMSID != "msid-1" ||
		f.NowPlaying.Artist != "A" || f.NowPlaying.Title != "T" || f.NowPlaying.Album != "R" || f.NowPlaying.At == 0 {
		t.Fatalf("unexpected receipt: %+v", f.NowPlaying)
	}
	if noteLBNowPlayingReceipt(seq, meta, "msid-1") {
		t.Fatal("same receipt should not be rewritten")
	}

	withMBID := lbTrackMeta{ArtistName: "B", TrackName: "U", AdditionalInfo: map[string]any{"recording_mbid": "mbid-2"}}
	older := nextLBAnnounceSeq()
	newer := nextLBAnnounceSeq()
	if !noteLBNowPlayingReceipt(newer, withMBID, "") {
		t.Fatal("mbid from the narrow path alone is enough")
	}
	if noteLBNowPlayingReceipt(older, meta, "msid-old") {
		t.Fatal("a late receipt for an earlier announce must not overwrite the newer song")
	}
	f, _ = readLBReceipts(t, path)
	if f.NowPlaying.Artist != "B" || f.NowPlaying.RecordingMBID != "mbid-2" || f.NowPlaying.RecordingMSID != "" {
		t.Fatalf("newer song should stay: %+v", f.NowPlaying)
	}
}

// 完成收听交成功写 last_listen;失败不写。now_playing 照留。
func TestLBListenSubmittedReceipt(t *testing.T) {
	resetLiveConfigForTest(t)
	path := withLBReceiptsFile(t)
	ok := true
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !ok {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		w.Write([]byte(`{"status":"ok"}`))
	}))
	t.Cleanup(srv.Close)
	c := &lbClient{root: srv.URL, token: "tok", hc: srv.Client()}
	np := lbTrackMeta{ArtistName: "A", TrackName: "T", AdditionalInfo: map[string]any{}}
	noteLBNowPlayingReceipt(nextLBAnnounceSeq(), np, "msid-1")

	ok = false
	_ = c.submit(context.Background(), "single", 1790000000, lbTrackMeta{ArtistName: "X", TrackName: "Y", AdditionalInfo: map[string]any{}})
	if f, _ := readLBReceipts(t, path); f.LastListen != nil {
		t.Fatalf("a rejected listen must not be recorded: %+v", f.LastListen)
	}
	ok = true
	if err := c.submit(context.Background(), "single", 1790000001, lbTrackMeta{ArtistName: "X", TrackName: "Y", AdditionalInfo: map[string]any{}}); err != nil {
		t.Fatal(err)
	}
	f, _ := readLBReceipts(t, path)
	if f.LastListen == nil || f.LastListen.ListenedAt != 1790000001 || f.LastListen.Artist != "X" || f.LastListen.SubmittedAt == 0 {
		t.Fatalf("accepted listen should be recorded: %+v", f.LastListen)
	}
	if f.NowPlaying == nil || f.NowPlaying.RecordingMSID != "msid-1" {
		t.Fatalf("now_playing should be kept: %+v", f.NowPlaying)
	}
}

// 回执里的字段读法:只认 recording_msid,读不出、空白当没有。
func TestParseLBSubmitReceipt(t *testing.T) {
	cases := map[string]string{
		`{"status":"ok","recording_msid":"abc"}`: "abc",
		`{"status":"ok"}`:                        "",
		`not json`:                               "",
		``:                                       "",
		`{"recording_msid":"  "}`:                "",
	}
	for in, want := range cases {
		if got := parseLBSubmitReceipt([]byte(in)); got != want {
			t.Errorf("parseLBSubmitReceipt(%q) = %q, want %q", in, got, want)
		}
	}
}

// 文件名、字段名跟 App 一致;本机正在播放走回执,桥接那一路不记。
func TestLBReceiptsFileMatchesSwift(t *testing.T) {
	raw, err := os.ReadFile("../lyrimuse/Sources/LyrimuseCore/Local/ListenBrainzReceipts.swift")
	if err != nil {
		t.Fatal(err)
	}
	swift := string(raw)
	for _, want := range []string{`"lyrimuse-lb-receipts.json"`, `case nowPlaying = "now_playing"`, `case lastListen = "last_listen"`,
		`case recordingMSID = "recording_msid"`, `case recordingMBID = "recording_mbid"`, `case listenedAt = "listened_at"`,
		`case submittedAt = "submitted_at"`, "currentSchema = 1"} {
		if !strings.Contains(swift, want) {
			t.Fatalf("ListenBrainzReceipts.swift is missing %s", want)
		}
	}
	main, err := os.ReadFile("main.go")
	if err != nil || !strings.Contains(string(main), `setLBReceiptsPath(filepath.Join(filepath.Dir(*cfgPath), clientName+"-lb-receipts.json"))`) {
		t.Fatal("main.go should register the receipts file")
	}
	poller, err := os.ReadFile("poller.go")
	if err != nil {
		t.Fatal(err)
	}
	if !containsCode(string(poller), `msid, err := p.lb.submitWithReceipt(p.ctx, "playing_now", 0, m)`) ||
		!containsCode(string(poller), `noteLBNowPlayingReceipt(receiptSeq, m, msid)`) {
		t.Fatal("announce should record the playing_now receipt")
	}
	if countCode(string(poller), "noteLBNowPlayingReceipt(") != 1 {
		t.Fatal("only the Mac's own playing_now records a receipt (the iPhone bridge must not)")
	}
}
