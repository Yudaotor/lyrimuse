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
)

type singleFileAlbumCatalogTestTrack struct {
	Name       string
	DurationMs float64
	Number     int
}

func withSingleFileAlbumCatalogServer(
	t *testing.T,
	storefronts []string,
	handler func(w http.ResponseWriter, r *http.Request),
) {
	t.Helper()
	resetITunesSearchBackoff(t)
	oldStorefronts := singleFileAlbumCatalogStorefronts
	singleFileAlbumCatalogStorefronts = storefronts
	t.Cleanup(func() { singleFileAlbumCatalogStorefronts = oldStorefronts })

	srv := httptest.NewServer(http.HandlerFunc(handler))
	t.Cleanup(srv.Close)
	oldSearch, oldLookup := itunesSearchBaseURL, itunesLookupTracksURL
	itunesSearchBaseURL, itunesLookupTracksURL = srv.URL, srv.URL+"/lookup"
	t.Cleanup(func() {
		itunesSearchBaseURL, itunesLookupTracksURL = oldSearch, oldLookup
	})
}

func writeSingleFileAlbumCatalogResponse(w http.ResponseWriter, value any) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(value)
}

func writeSingleFileAlbumCatalogTracks(
	w http.ResponseWriter,
	artist, album string,
	collectionID int64,
	tracks []singleFileAlbumCatalogTestTrack,
) {
	results := []map[string]any{{
		"wrapperType": "collection", "collectionType": "Album",
		"collectionId": collectionID, "collectionName": album, "artistName": artist,
		"trackCount": len(tracks),
	}}
	for index, track := range tracks {
		number := track.Number
		if number == 0 {
			number = index + 1
		}
		results = append(results, map[string]any{
			"wrapperType": "track", "collectionId": collectionID, "collectionName": album,
			"artistName": artist, "trackName": track.Name, "trackTimeMillis": track.DurationMs,
			"trackNumber": number, "discNumber": 1, "trackCount": len(tracks),
		})
	}
	writeSingleFileAlbumCatalogResponse(w, map[string]any{"results": results})
}

func TestSingleFileAlbumCatalogRecognizesEscapingAlbum(t *testing.T) {
	var lookups atomic.Int32
	tracks := []singleFileAlbumCatalogTestTrack{
		{"殘念", 279720, 1},
		{"逃生", 303936, 2},
		{"牡丹憂", 275593, 3},
		{"可愛美眉", 213395, 4},
		{"小木馬", 234972, 5},
		{"最好的時光", 309500, 6},
		{"牧羊人", 253624, 7},
		{"單車與跑車 (feat. MC HotDog)", 250541, 8},
		{"長途旅行", 246623, 9},
		{"天使的眼淚", 243123, 10},
	}
	withSingleFileAlbumCatalogServer(t, []string{"tw"}, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/lookup" {
			lookups.Add(1)
			writeSingleFileAlbumCatalogTracks(w, "張信哲", "逃生", 1154401533, tracks)
			return
		}
		if strings.EqualFold(r.URL.Query().Get("country"), "tw") &&
			r.URL.Query().Get("entity") == "album" &&
			strings.Contains(r.URL.Query().Get("term"), "逃生") {
			writeSingleFileAlbumCatalogResponse(w, map[string]any{"results": []map[string]any{{
				"wrapperType": "collection", "collectionType": "Album",
				"collectionId": 1154401533, "collectionName": "逃生",
				"artistName": "張信哲", "trackCount": len(tracks),
			}}})
			return
		}
		writeSingleFileAlbumCatalogResponse(w, map[string]any{"results": []any{}})
	})

	in := singleFileAlbumPromptInput{
		Artist: "张信哲", Title: "張信哲 - 逃生", Album: "[Unknown Album]",
		Duration: 2611.278, Position: 814,
	}
	plan, ok := recognizeSingleFileAlbumFromCatalog(context.Background(), in)
	if !ok || !plan.IsAlbum {
		t.Fatalf("catalog did not recognize the album: %+v", plan)
	}
	if plan.Source != "apple-catalog" || plan.Album != "逃生" || len(plan.Tracks) != len(tracks) {
		t.Fatalf("unexpected catalog plan: %+v", plan)
	}
	if plan.Tracks[0].Title != "殘念" || plan.Tracks[9].Title != "天使的眼淚" {
		t.Fatalf("catalog track order was not preserved: %+v", plan.Tracks)
	}
	index, artist, title, start, _, found := singleFileAlbumTrackAt(plan, in.Position)
	if !found || index != 2 || artist != "張信哲" || title != "牡丹憂" || start != 583.656 {
		t.Fatalf("position resolved to index=%d artist=%q title=%q start=%.3f ok=%v", index, artist, title, start, found)
	}
	if lookups.Load() != 1 {
		t.Fatalf("lookup calls = %d, want 1", lookups.Load())
	}
}

func TestSingleFileAlbumCatalogFallsBackFromAlbumToSongSearch(t *testing.T) {
	var albumSearch, songSearch, lookups atomic.Int32
	tracks := []singleFileAlbumCatalogTestTrack{
		{"依靠", 240000, 1},
		{"心太软", 300000, 2},
	}
	withSingleFileAlbumCatalogServer(t, []string{"tw"}, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/lookup" {
			lookups.Add(1)
			writeSingleFileAlbumCatalogTracks(w, "任贤齐", "认真 精选集", 7, tracks)
			return
		}
		if r.URL.Query().Get("entity") == "album" {
			albumSearch.Add(1)
			writeSingleFileAlbumCatalogResponse(w, map[string]any{"results": []any{}})
			return
		}
		songSearch.Add(1)
		writeSingleFileAlbumCatalogResponse(w, map[string]any{"results": []map[string]any{{
			"wrapperType": "track", "collectionId": 7, "collectionName": "认真 精选集",
			"artistName": "任贤齐", "trackName": "依靠", "trackCount": 2,
		}}})
	})

	in := singleFileAlbumPromptInput{
		Artist: "任贤齐", Title: "依靠", Album: "[Unknown Album]", Duration: 540,
	}
	plan, ok := recognizeSingleFileAlbumFromCatalog(context.Background(), in)
	if !ok || plan.Album != "认真 精选集" || len(plan.Tracks) != 2 {
		t.Fatalf("song fallback did not recover the album: %+v", plan)
	}
	if albumSearch.Load() == 0 || songSearch.Load() == 0 || lookups.Load() != 1 {
		t.Fatalf("requests: album=%d song=%d lookup=%d", albumSearch.Load(), songSearch.Load(), lookups.Load())
	}
}

func TestSingleFileAlbumCatalogFallsBackAcrossStorefronts(t *testing.T) {
	var countries []string
	tracks := []singleFileAlbumCatalogTestTrack{
		{"歌曲一", 240000, 1},
		{"歌曲二", 300000, 2},
	}
	withSingleFileAlbumCatalogServer(t, []string{"tw", "hk"}, func(w http.ResponseWriter, r *http.Request) {
		country := strings.ToLower(r.URL.Query().Get("country"))
		if r.URL.Path == "/lookup" {
			writeSingleFileAlbumCatalogTracks(w, "任贤齐", "认真 精选集", 7, tracks)
			return
		}
		countries = append(countries, country)
		if country == "hk" && r.URL.Query().Get("entity") == "album" {
			writeSingleFileAlbumCatalogResponse(w, map[string]any{"results": []map[string]any{{
				"wrapperType": "collection", "collectionType": "Album",
				"collectionId": 7, "collectionName": "认真 精选集",
				"artistName": "任贤齐", "trackCount": 2,
			}}})
			return
		}
		writeSingleFileAlbumCatalogResponse(w, map[string]any{"results": []any{}})
	})

	in := singleFileAlbumPromptInput{
		Artist: "任贤齐", Title: "任贤齐 - 认真 精选集", Album: "认真 精选集", Duration: 540,
	}
	plan, ok := recognizeSingleFileAlbumFromCatalog(context.Background(), in)
	if !ok || plan.Album != "认真 精选集" {
		t.Fatalf("storefront fallback did not recognize the album: %+v", plan)
	}
	if len(countries) < 3 || countries[0] != "tw" || !containsString(countries, "tw") || !containsString(countries, "hk") {
		t.Fatalf("storefront traversal order = %v", countries)
	}
}

func TestSingleFileAlbumCatalogRejectsDurationAndArtistMismatch(t *testing.T) {
	t.Run("duration mismatch", func(t *testing.T) {
		tracks := []singleFileAlbumCatalogTestTrack{
			{"歌曲一", 240000, 1},
			{"歌曲二", 300000, 2},
		}
		withSingleFileAlbumCatalogServer(t, []string{"tw"}, func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path == "/lookup" {
				writeSingleFileAlbumCatalogTracks(w, "张信哲", "逃生", 7, tracks)
				return
			}
			if r.URL.Query().Get("entity") == "album" {
				writeSingleFileAlbumCatalogResponse(w, map[string]any{"results": []map[string]any{{
					"wrapperType": "collection", "collectionType": "Album",
					"collectionId": 7, "collectionName": "逃生",
					"artistName": "张信哲", "trackCount": 2,
				}}})
				return
			}
			writeSingleFileAlbumCatalogResponse(w, map[string]any{"results": []any{}})
		})

		in := singleFileAlbumPromptInput{
			Artist: "张信哲", Title: "张信哲 - 逃生", Album: "[Unknown Album]", Duration: 900,
		}
		if plan, ok := recognizeSingleFileAlbumFromCatalog(context.Background(), in); ok {
			t.Fatalf("duration mismatch should be rejected: %+v", plan)
		}
	})

	t.Run("artist mismatch", func(t *testing.T) {
		var lookups atomic.Int32
		withSingleFileAlbumCatalogServer(t, []string{"tw"}, func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path == "/lookup" {
				lookups.Add(1)
				writeSingleFileAlbumCatalogTracks(w, "别人的歌手", "逃生", 7, nil)
				return
			}
			writeSingleFileAlbumCatalogResponse(w, map[string]any{"results": []map[string]any{{
				"wrapperType": "track", "collectionId": 7, "collectionName": "逃生",
				"artistName": "别人的歌手", "trackName": "逃生", "trackCount": 2,
			}}})
		})

		in := singleFileAlbumPromptInput{
			Artist: "张信哲", Title: "张信哲 - 逃生", Album: "逃生", Duration: 540,
		}
		if plan, ok := recognizeSingleFileAlbumFromCatalog(context.Background(), in); ok {
			t.Fatalf("artist mismatch should be rejected: %+v", plan)
		}
		if lookups.Load() != 0 {
			t.Fatalf("artist mismatch should be rejected before lookup; lookups=%d", lookups.Load())
		}
	})
}

func TestRecognizeSingleFileAlbumPrefersCatalogOverModel(t *testing.T) {
	tracks := []singleFileAlbumCatalogTestTrack{
		{"歌曲一", 240000, 1},
		{"歌曲二", 300000, 2},
	}
	withSingleFileAlbumCatalogServer(t, []string{"tw"}, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/lookup" {
			writeSingleFileAlbumCatalogTracks(w, "任贤齐", "认真 精选集", 7, tracks)
			return
		}
		if r.URL.Query().Get("entity") == "album" {
			writeSingleFileAlbumCatalogResponse(w, map[string]any{"results": []map[string]any{{
				"wrapperType": "collection", "collectionType": "Album",
				"collectionId": 7, "collectionName": "认真 精选集",
				"artistName": "任贤齐", "trackCount": 2,
			}}})
			return
		}
		writeSingleFileAlbumCatalogResponse(w, map[string]any{"results": []any{}})
	})

	var llmCalls atomic.Int32
	llm := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		llmCalls.Add(1)
		http.Error(w, "catalog should win", http.StatusInternalServerError)
	}))
	t.Cleanup(llm.Close)
	account, ok := llmAccount(llm.URL+"/v1", "test-model", "test-secret")
	if !ok {
		t.Fatal("test LLM account did not validate")
	}

	in := singleFileAlbumPromptInput{
		Artist: "任贤齐", Title: "任贤齐 - 认真 精选集", Album: "认真 精选集", Duration: 540,
	}
	plan, isAlbum, err := recognizeSingleFileAlbum(context.Background(), llm.Client(), account, in)
	if err != nil || !isAlbum || plan.Source != "apple-catalog" {
		t.Fatalf("recognition = source=%q isAlbum=%v err=%v", plan.Source, isAlbum, err)
	}
	if llmCalls.Load() != 0 {
		t.Fatalf("LLM called %d times even though catalog matched", llmCalls.Load())
	}
}

func TestRecognizeSingleFileAlbumUsesVerifiedModelFallback(t *testing.T) {
	withSingleFileAlbumCatalogServer(t, []string{"tw"}, func(w http.ResponseWriter, r *http.Request) {
		writeSingleFileAlbumCatalogResponse(w, map[string]any{"results": []any{}})
	})

	answer := `{
  "is_album": true,
  "artist": "張信哲",
  "album": "逃生",
  "disc": 1,
  "tracks": [
    {"index": 1, "title": "殘念", "duration_secs": 40},
    {"index": 2, "title": "逃生", "duration_secs": 60}
  ],
  "total_duration_secs": 100,
  "confidence": 0.96
}`
	llm := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		writeSingleFileAlbumCatalogResponse(w, map[string]any{
			"choices": []map[string]any{{
				"message":       map[string]any{"content": answer},
				"finish_reason": "stop",
			}},
		})
	}))
	t.Cleanup(llm.Close)
	account, ok := llmAccount(llm.URL+"/v1", "test-model", "test-secret")
	if !ok {
		t.Fatal("test LLM account did not validate")
	}

	in := singleFileAlbumPromptInput{
		Artist: "张信哲", Title: "張信哲 - 逃生", Album: "逃生", Duration: 100,
	}
	plan, isAlbum, err := recognizeSingleFileAlbum(context.Background(), llm.Client(), account, in)
	if err != nil || !isAlbum || plan.Source != "llm" || len(plan.Tracks) != 2 {
		t.Fatalf("verified fallback plan = %+v isAlbum=%v err=%v", plan, isAlbum, err)
	}
}

func TestVerifySingleFileAlbumModelPlanEvidenceGate(t *testing.T) {
	in := singleFileAlbumPromptInput{
		Artist: "张信哲", Title: "張信哲 - 逃生", Album: "[Unknown Album]", Duration: 100,
	}
	base := singleFileAlbumPlan{
		IsAlbum: true, Artist: "張信哲", Album: "逃生", Confidence: 0.96,
		Tracks: []singleFileAlbumTrack{
			{Index: 1, Title: "殘念", DurationSecs: 40},
			{Index: 2, Title: "逃生", DurationSecs: 60},
		},
		TotalDurationSecs: 100,
	}
	if !verifySingleFileAlbumModelPlan(in, base) {
		t.Fatal("direct track-title evidence at high confidence should pass")
	}

	tests := []struct {
		name   string
		mutate func(*singleFileAlbumPlan)
	}{
		{"low confidence", func(p *singleFileAlbumPlan) { p.Confidence = 0.94 }},
		{"artist mismatch", func(p *singleFileAlbumPlan) { p.Artist = "别人的歌手" }},
		{"no direct evidence", func(p *singleFileAlbumPlan) {
			p.Album = "虚构专辑"
			p.Tracks = []singleFileAlbumTrack{
				{Index: 1, Title: "虚构一", DurationSecs: 40},
				{Index: 2, Title: "虚构二", DurationSecs: 60},
			}
		}},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			plan := base
			plan.Tracks = append([]singleFileAlbumTrack(nil), base.Tracks...)
			tc.mutate(&plan)
			if verifySingleFileAlbumModelPlan(in, plan) {
				t.Fatalf("plan unexpectedly passed evidence gate: %+v", plan)
			}
		})
	}
}

func TestRecognizeSingleFileAlbumRejectsUnverifiedModelPlan(t *testing.T) {
	withSingleFileAlbumCatalogServer(t, []string{"tw"}, func(w http.ResponseWriter, r *http.Request) {
		writeSingleFileAlbumCatalogResponse(w, map[string]any{"results": []any{}})
	})

	answer := `{
  "is_album": true,
  "artist": "張信哲",
  "album": "虚构专辑",
  "disc": 1,
  "tracks": [
    {"index": 1, "title": "虚构一", "duration_secs": 40},
    {"index": 2, "title": "虚构二", "duration_secs": 60}
  ],
  "total_duration_secs": 100,
  "confidence": 0.99
}`
	llm := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		writeSingleFileAlbumCatalogResponse(w, map[string]any{
			"choices": []map[string]any{{
				"message":       map[string]any{"content": answer},
				"finish_reason": "stop",
			}},
		})
	}))
	t.Cleanup(llm.Close)
	account, ok := llmAccount(llm.URL+"/v1", "test-model", "test-secret")
	if !ok {
		t.Fatal("test LLM account did not validate")
	}

	in := singleFileAlbumPromptInput{
		Artist: "张信哲", Title: "張信哲 - 逃生", Album: "[Unknown Album]", Duration: 100,
	}
	plan, isAlbum, err := recognizeSingleFileAlbum(context.Background(), llm.Client(), account, in)
	if err == nil || isAlbum {
		t.Fatalf("unverified plan should fail: plan=%+v isAlbum=%v err=%v", plan, isAlbum, err)
	}
	if !strings.Contains(err.Error(), "evidence checks") {
		t.Fatalf("unexpected error: %v", err)
	}
}
