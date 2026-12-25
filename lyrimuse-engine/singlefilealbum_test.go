package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func singleFileAlbumValidAnswer() string {
	return `{
  "is_album": true,
  "artist": "任贤齐",
  "album": "认真 精选集",
  "disc": "CD 1",
  "tracks": [
    {"index": 1, "title": "依靠", "duration_secs": 240},
    {"index": 2, "title": "心太软", "duration_secs": 300}
  ],
  "total_duration_secs": 540,
  "confidence": 0.96
}`
}

func TestParseSingleFileAlbumJSON(t *testing.T) {
	valid := singleFileAlbumValidAnswer()
	cases := []struct {
		name    string
		answer  string
		dur     float64
		album   bool
		wantErr bool
	}{
		{name: "plain JSON", answer: valid, dur: 540, album: true},
		{name: "fenced JSON", answer: "```json\n" + valid + "\n```", dur: 540, album: true},
		{name: "not an album", answer: `{"is_album":false,"tracks":[]}`, dur: 540},
		{name: "leading explanation", answer: "Here is the result:\n" + valid, dur: 540, wantErr: true},
		{name: "trailing explanation", answer: valid + "\nDone.", dur: 540, wantErr: true},
		{name: "wrong fence language", answer: "```JSON\n" + valid + "\n```", dur: 540, wantErr: true},
		{name: "multiple fences", answer: "```json\n" + valid + "\n```\n```json\n" + valid + "\n```", dur: 540, wantErr: true},
		{name: "missing is_album", answer: `{"artist":"a","album":"b","disc":1,"tracks":[],"total_duration_secs":540,"confidence":1}`, dur: 540, wantErr: true},
		{name: "wrong type", answer: strings.Replace(valid, `"disc": "CD 1"`, `"disc": true`, 1), dur: 540, wantErr: true},
		{name: "unknown top field", answer: strings.Replace(valid, `"confidence": 0.96`, `"confidence": 0.96, "extra": 1`, 1), dur: 540, wantErr: true},
		{name: "unknown track field", answer: strings.Replace(valid, `"title": "依靠"`, `"title": "依靠", "extra": 1`, 1), dur: 540, wantErr: true},
		{name: "truncated", answer: valid[:len(valid)-1], dur: 540, wantErr: true},
		{name: "false with tracks", answer: strings.Replace(valid, `"is_album": true`, `"is_album": false`, 1), dur: 540, wantErr: true},
		{name: "fewer than two tracks", answer: strings.Replace(valid, ",\n    {\"index\": 2, \"title\": \"心太软\", \"duration_secs\": 300}", "", 1), dur: 240, wantErr: true},
		{name: "zero duration", answer: strings.Replace(valid, `"duration_secs": 300`, `"duration_secs": 0`, 1), dur: 540, wantErr: true},
		{name: "file sum mismatch", answer: valid, dur: 550, wantErr: true},
		{name: "total mismatch", answer: strings.Replace(valid, `"total_duration_secs": 540`, `"total_duration_secs": 530`, 1), dur: 540, wantErr: true},
		{name: "confidence out of range", answer: strings.Replace(valid, `"confidence": 0.96`, `"confidence": 1.2`, 1), dur: 540, wantErr: true},
		{name: "non-increasing index", answer: strings.Replace(valid, `"index": 2`, `"index": 1`, 1), dur: 540, wantErr: true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			plan, err := parseSingleFileAlbumAnswer(tc.answer, tc.dur)
			if (err != nil) != tc.wantErr {
				t.Fatalf("parse error = %v, wantErr=%v", err, tc.wantErr)
			}
			if tc.wantErr {
				return
			}
			if plan.IsAlbum != tc.album {
				t.Fatalf("IsAlbum = %v, want %v", plan.IsAlbum, tc.album)
			}
			if tc.album && (plan.Disc != 1 || len(plan.Tracks) != 2 || plan.TotalDurationSecs != 540) {
				t.Fatalf("unexpected plan: %+v", plan)
			}
		})
	}
}

func TestNormalizeSingleFileAlbumDisc(t *testing.T) {
	for input, want := range map[string]int{
		"1": 1, "CD1": 1, "cd 2": 2, "Disc_3": 3, "第2碟": 2, "第 4 张": 4,
	} {
		got, ok := normalizeSingleFileAlbumDisc(input)
		if !ok || got != want {
			t.Errorf("normalizeSingleFileAlbumDisc(%q) = %d, %v; want %d", input, got, ok, want)
		}
	}
	for _, input := range []string{"", "0", "-1", "CD 0", "disc one", "第一碟"} {
		if got, ok := normalizeSingleFileAlbumDisc(input); ok {
			t.Errorf("normalizeSingleFileAlbumDisc(%q) = %d, want invalid", input, got)
		}
	}
}

func TestSingleFileAlbumDurationTolerance(t *testing.T) {
	if got := singleFileAlbumDurationTolerance(540); got != 2 {
		t.Fatalf("short long-file tolerance = %v, want 2", got)
	}
	if got := singleFileAlbumDurationTolerance(10000); got != 25 {
		t.Fatalf("long-file tolerance = %v, want 25", got)
	}
}

func TestSingleFileAlbumIdentityGate(t *testing.T) {
	ok := snapshot{Bundle: "player", Artist: "任贤齐", Duration: 3047}
	if _, yes := singleFileAlbumIdentityOf(ok); !yes {
		t.Fatal("long local file should be eligible")
	}
	for name, s := range map[string]snapshot{
		"short":   {Bundle: "player", Artist: "任贤齐", Duration: 899.999},
		"radio":   {Bundle: "player", Artist: "任贤齐", Duration: 3047, Radio: true},
		"stream":  {Bundle: "player", Artist: "任贤齐", Duration: 3047, Stream: true},
		"spoken":  {Bundle: "player", Artist: "任贤齐", Duration: 3047, Spoken: true},
		"preview": {Bundle: "player", Artist: "任贤齐", Duration: 3047, SodaPreviewPending: true},
		"video":   {Bundle: "player", Artist: "任贤齐", Duration: 3047, NotAudio: true},
		"remote":  {Bundle: "player", Artist: "任贤齐", Duration: 3047, Remote: true},
	} {
		if _, yes := singleFileAlbumIdentityOf(s); yes {
			t.Errorf("%s should be excluded", name)
		}
	}
	a, _ := singleFileAlbumIdentityOf(ok)
	b, _ := singleFileAlbumIdentityOf(snapshot{Bundle: "player", Artist: " 任贤齐 ", Duration: 3047.001})
	if !a.same(b) {
		t.Fatal("duration jitter should preserve file identity")
	}
}

func TestSingleFileAlbumIdentityIgnoresDisplayedTrackMetadata(t *testing.T) {
	a, ok := singleFileAlbumIdentityOf(snapshot{
		Title: "依靠", Album: "认真 精选集 CD1", Bundle: "player", Artist: "任贤齐", Duration: 3047,
	})
	if !ok {
		t.Fatal("first displayed track should be eligible")
	}
	b, ok := singleFileAlbumIdentityOf(snapshot{
		Title: "心太软", Album: "认真 精选集 CD2", Bundle: "player", Artist: " 任贤齐 ", Duration: 3047,
	})
	if !ok {
		t.Fatal("later displayed track should be eligible")
	}
	if !a.same(b) {
		t.Fatalf("displayed title/album changes reset the parent file identity: %+v vs %+v", a, b)
	}
}

func TestSingleFileAlbumTrackAt(t *testing.T) {
	plan := singleFileAlbumPlan{
		Artist: "任贤齐",
		Tracks: []singleFileAlbumTrack{
			{Index: 1, Title: "A", DurationSecs: 100},
			{Index: 2, Title: "B", DurationSecs: 200},
			{Index: 3, Title: "C", DurationSecs: 300},
		},
		TotalDurationSecs: 600,
	}
	cases := []struct {
		pos, start, dur float64
		index           int
		title           string
	}{
		{-1, 0, 100, 0, "A"},
		{0, 0, 100, 0, "A"},
		{99.999, 0, 100, 0, "A"},
		{100, 100, 200, 1, "B"},
		{299.999, 100, 200, 1, "B"},
		{300, 300, 300, 2, "C"},
		{600, 300, 300, 2, "C"},
		{999, 300, 300, 2, "C"},
	}
	for _, tc := range cases {
		index, artist, title, start, dur, ok := singleFileAlbumTrackAt(plan, tc.pos)
		if !ok || index != tc.index || artist != "任贤齐" || title != tc.title || start != tc.start || dur != tc.dur {
			t.Errorf("at %.3f = (%d, %q, %q, %.3f, %.3f, %v)", tc.pos, index, artist, title, start, dur, ok)
		}
	}
	if _, _, _, _, _, ok := singleFileAlbumTrackAt(singleFileAlbumPlan{}, 0); ok {
		t.Fatal("empty plan should not resolve a track")
	}
}

func TestShiftSingleFileAlbumLRCDoesNotRoundOverBoundary(t *testing.T) {
	in := "[ti:认真]\n[00:10.00]A\n[00:20.5][00:30.50]B\n[00:40.123]C"
	got := shiftSingleFileAlbumLRC(in, 1.2399)
	want := "[ti:认真]\n[00:11.23]A\n[00:21.7][00:31.73]B\n[00:41.362]C"
	if got != want {
		t.Fatalf("shifted LRC:\n%s\nwant:\n%s", got, want)
	}
	if clamped := shiftSingleFileAlbumLRC("[00:00.10]A", -5); clamped != "[00:00.00]A" {
		t.Fatalf("negative timestamp should clamp to zero: %q", clamped)
	}
	if same := shiftSingleFileAlbumLRC(in, 0); same != in {
		t.Fatal("zero offset should leave LRC byte-for-byte unchanged")
	}
}

func TestShiftSingleFileAlbumYRCAndEntryLyrics(t *testing.T) {
	in := "[1000,500](0,300,0)甲(500,200,1)乙\n[2000,500](0,100,0)丙"
	got := shiftSingleFileAlbumYRC(in, 2.3459)
	want := "[3345,500](2345,300,0)甲(2845,200,1)乙\n[4345,500](2345,100,0)丙"
	if got != want {
		t.Fatalf("shifted YRC:\n%s\nwant:\n%s", got, want)
	}
	e := enrichEntry{
		Lyrics:      bt("[00:10.00]line"),
		PlainLyrics: bt("[00:10.00]plain"),
		LyricsTr:    bt("[00:10.00]translation"),
		LyricsRoma:  bt("[00:10.00]roman"),
		LyricsYRC:   bt("[1000,300](0,100,0)word"),
		LyricsBG:    bt("[1200,200](0,100,0)bg"),
	}
	gotEntry := offsetSingleFileAlbumEntryLyrics(e, 2)
	if gotEntry.PlainLyrics.String() != "[00:10.00]plain" {
		t.Fatalf("plain lyrics must not be shifted: %q", gotEntry.PlainLyrics.String())
	}
	if gotEntry.Lyrics.String() != "[00:12.00]line" ||
		gotEntry.LyricsTr.String() != "[00:12.00]translation" ||
		gotEntry.LyricsRoma.String() != "[00:12.00]roman" {
		t.Fatalf("LRC fields were not shifted: %+v", gotEntry)
	}
	if gotEntry.LyricsYRC.String() != "[3000,300](2000,100,0)word" ||
		gotEntry.LyricsBG.String() != "[3200,200](2000,100,0)bg" {
		t.Fatalf("YRC fields were not shifted: yrc=%q bg=%q", gotEntry.LyricsYRC.String(), gotEntry.LyricsBG.String())
	}
}

func TestLLMPostChatRetriesWithoutReasoning(t *testing.T) {
	var calls atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		var req struct {
			Model           string `json:"model"`
			ReasoningEffort string `json:"reasoning_effort"`
			Stream          *bool  `json:"stream"`
		}
		if json.Unmarshal(body, &req) != nil {
			t.Errorf("bad request JSON")
			return
		}
		if r.Header.Get("Authorization") != "Bearer test-secret" || req.Model != "test-model" || req.Stream == nil || *req.Stream {
			t.Errorf("unexpected request: auth=%q model=%q stream=%v", r.Header.Get("Authorization"), req.Model, req.Stream)
		}
		switch calls.Add(1) {
		case 1:
			if req.ReasoningEffort != "none" {
				t.Errorf("first request reasoning_effort = %q", req.ReasoningEffort)
			}
			w.WriteHeader(http.StatusBadRequest)
			_, _ = io.WriteString(w, `{"error":{"message":"unknown parameter reasoning_effort"}}`)
		case 2:
			if req.ReasoningEffort != "" {
				t.Errorf("retry still had reasoning_effort = %q", req.ReasoningEffort)
			}
			_, _ = io.WriteString(w, `{"choices":[{"message":{"content":"{\"is_album\":false,\"tracks\":[]}"},"finish_reason":"stop"}]}`)
		default:
			t.Errorf("unexpected extra request")
		}
	}))
	defer srv.Close()

	a, ok := llmAccount(srv.URL+"/v1", "test-model", "test-secret")
	if !ok {
		t.Fatal("LLM account did not validate")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	body, err := llmPostChat(ctx, srv.Client(), a.endpoint, a, "system", `{"artist":"任贤齐"}`)
	if err != nil || calls.Load() != 2 || !strings.Contains(string(body), "choices") {
		t.Fatalf("llmPostChat: calls=%d err=%v body=%s", calls.Load(), err, body)
	}
}
