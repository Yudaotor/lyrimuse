package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

func newSingleFileAlbumPollerTest(t *testing.T) *poller {
	t.Helper()
	oldPath := enrichPath
	oldPlaying := enrichPlayingKey.Load()
	oldRecognize := recognizeSingleFileAlbumForPoller
	oldSearch := searchSingleFileAlbumLyricsForPoller
	enrichPath = filepath.Join(t.TempDir(), clientName+"-enrich.json")
	enrichPlayingKey.Store(nil)
	clearSingleFileAlbumSuppression()
	t.Cleanup(func() {
		enrichPath = oldPath
		enrichPlayingKey.Store(oldPlaying)
		recognizeSingleFileAlbumForPoller = oldRecognize
		searchSingleFileAlbumLyricsForPoller = oldSearch
		clearSingleFileAlbumSuppression()
	})
	return &poller{
		ctx:                            context.Background(),
		singleFileAlbumRecognizeDoneCh: make(chan singleFileAlbumRecognitionResult, 4),
		singleFileAlbumLyricsDoneCh:    make(chan singleFileAlbumLyricsResult, 16),
	}
}

func singleFileAlbumTestPlan() singleFileAlbumPlan {
	return singleFileAlbumPlan{
		IsAlbum: true,
		Artist:  "任贤齐",
		Album:   "认真 精选集",
		Disc:    1,
		Tracks: []singleFileAlbumTrack{
			{Index: 1, Title: "依靠", DurationSecs: 500},
			{Index: 2, Title: "心太软", DurationSecs: 700},
		},
		TotalDurationSecs: 1200,
	}
}

func readSingleFileAlbumPlayingEntry(t *testing.T) playingEntryFile {
	t.Helper()
	b, err := os.ReadFile(playingEntryPath())
	if err != nil {
		t.Fatal(err)
	}
	var f playingEntryFile
	if err := json.Unmarshal(b, &f); err != nil {
		t.Fatal(err)
	}
	return f
}

func waitSingleFileAlbumLyricsResult(t *testing.T, ch <-chan singleFileAlbumLyricsResult) singleFileAlbumLyricsResult {
	t.Helper()
	select {
	case result := <-ch:
		return result
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for single-file album lyrics result")
		return singleFileAlbumLyricsResult{}
	}
}

func TestSingleFileAlbumTrackSwitchClearsAndStaleResultIsIgnored(t *testing.T) {
	p := newSingleFileAlbumPollerTest(t)
	identity := singleFileAlbumIdentity{Bundle: "player", Artist: normLoose("任贤齐"), Duration: 1200}
	p.cur = snapshot{
		Title: "依靠", Artist: "任贤齐", Album: "认真 精选集", Bundle: "player",
		Duration: 1200, Position: 10,
	}
	p.singleFileAlbum = singleFileAlbumPollerState{
		generation:  7,
		identity:    identity,
		hasIdentity: true,
		phase:       singleFileAlbumReady,
		plan:        singleFileAlbumTestPlan(),
		trackIndex:  -1,
	}
	searchSingleFileAlbumLyricsForPoller = func(_ context.Context, _ string, _ singleFileAlbumPlan, index int, _ float64) enrichEntry {
		return enrichEntry{Lyrics: bt(fmt.Sprintf("[00:01.00]track-%d", index))}
	}

	p.syncSingleFileAlbumTrack(time.Unix(100, 0))
	first := waitSingleFileAlbumLyricsResult(t, p.singleFileAlbumLyricsDoneCh)
	if first.trackIndex != 0 || first.searchID != 1 {
		t.Fatalf("first search = index %d id %d, want 0/1", first.trackIndex, first.searchID)
	}
	if f := readSingleFileAlbumPlayingEntry(t); !f.Entry.Lyrics.EqualString("") ||
		f.Entry.DisplayTitle != "依靠" || f.Entry.DisplayArtist != "任贤齐" || f.Entry.DisplayAlbum != "认真 精选集" {
		t.Fatalf("new sub-track snapshot = title %q artist %q album %q lyrics %q",
			f.Entry.DisplayTitle, f.Entry.DisplayArtist, f.Entry.DisplayAlbum, f.Entry.Lyrics)
	}

	p.cur.Title = "心太软"
	p.cur.Position = 550
	p.syncSingleFileAlbumTrack(time.Unix(101, 0))
	second := waitSingleFileAlbumLyricsResult(t, p.singleFileAlbumLyricsDoneCh)
	if second.trackIndex != 1 || second.searchID != 2 {
		t.Fatalf("second search = index %d id %d, want 1/2", second.trackIndex, second.searchID)
	}
	expectedKey := enrichKey(p.cur.Artist, p.cur.Title, p.cur.Album)
	if f := readSingleFileAlbumPlayingEntry(t); f.Key != expectedKey || !f.Entry.Lyrics.EqualString("") ||
		f.Entry.DisplayTitle != "心太软" || f.Entry.DisplayArtist != "任贤齐" || f.Entry.DisplayAlbum != "认真 精选集" {
		t.Fatalf("sub-track switch snapshot = key %q title %q artist %q album %q lyrics %q",
			f.Key, f.Entry.DisplayTitle, f.Entry.DisplayArtist, f.Entry.DisplayAlbum, f.Entry.Lyrics)
	}

	p.applySingleFileAlbumLyrics(first, time.Unix(102, 0))
	if f := readSingleFileAlbumPlayingEntry(t); !f.Entry.Lyrics.EqualString("") {
		t.Fatalf("stale result leaked into current track: %q", f.Entry.Lyrics)
	}
	p.applySingleFileAlbumLyrics(second, time.Unix(103, 0))
	if f := readSingleFileAlbumPlayingEntry(t); f.Key != expectedKey || !f.Entry.Lyrics.EqualString("[00:01.00]track-1") ||
		f.Entry.DisplayTitle != "心太软" || f.Entry.DisplayArtist != "任贤齐" || f.Entry.DisplayAlbum != "认真 精选集" {
		t.Fatalf("current result not written: key %q title %q album %q lyrics %q",
			f.Key, f.Entry.DisplayTitle, f.Entry.DisplayAlbum, f.Entry.Lyrics)
	}
}

func TestSingleFileAlbumStaleRecognitionAndDecline(t *testing.T) {
	p := newSingleFileAlbumPollerTest(t)
	identity := singleFileAlbumIdentity{Bundle: "player", Artist: normLoose("任贤齐"), Duration: 1200}
	p.cur = snapshot{Title: "合集", Artist: "任贤齐", Bundle: "player", Duration: 1200}
	p.singleFileAlbum = singleFileAlbumPollerState{
		generation:  3,
		identity:    identity,
		hasIdentity: true,
		phase:       singleFileAlbumRecognizing,
		trackIndex:  -1,
		attempts:    1,
	}
	setSingleFileAlbumSuppression(identity)

	p.applySingleFileAlbumRecognition(singleFileAlbumRecognitionResult{
		generation: 2,
		identity:   identity,
		isAlbum:    false,
	}, time.Unix(100, 0))
	if p.singleFileAlbum.phase != singleFileAlbumRecognizing {
		t.Fatalf("stale generation changed phase to %v", p.singleFileAlbum.phase)
	}

	p.applySingleFileAlbumRecognition(singleFileAlbumRecognitionResult{
		generation: 3,
		identity:   identity,
		isAlbum:    false,
	}, time.Unix(101, 0))
	if p.singleFileAlbum.phase != singleFileAlbumDeclined {
		t.Fatalf("negative recognition phase = %v, want declined", p.singleFileAlbum.phase)
	}
	if singleFileAlbumSuppressesEnrichment("player", "任贤齐", 1200) {
		t.Fatal("declined recognition must release normal enrichment")
	}
}

func TestSingleFileAlbumSuppressesParentCacheButNotOrdinaryTrack(t *testing.T) {
	p := newSingleFileAlbumPollerTest(t)
	identity := singleFileAlbumIdentity{Bundle: "player", Artist: normLoose("任贤齐"), Duration: 1200}
	p.cur = snapshot{
		Title: "合集", Artist: "任贤齐", Album: "", Bundle: "player",
		Duration: 1200, Position: 10,
	}
	p.singleFileAlbum = singleFileAlbumPollerState{
		generation:  4,
		identity:    identity,
		hasIdentity: true,
		phase:       singleFileAlbumRecognizing,
		trackIndex:  -1,
		attempts:    1,
	}
	searchSingleFileAlbumLyricsForPoller = func(_ context.Context, _ string, _ singleFileAlbumPlan, _ int, _ float64) enrichEntry {
		return enrichEntry{Lyrics: bt("[00:01.00]child")}
	}

	p.applySingleFileAlbumRecognition(singleFileAlbumRecognitionResult{
		generation: 4,
		identity:   identity,
		plan:       singleFileAlbumTestPlan(),
		isAlbum:    true,
	}, time.Unix(100, 0))
	if p.singleFileAlbum.phase != singleFileAlbumReady {
		t.Fatalf("phase = %v, want ready", p.singleFileAlbum.phase)
	}
	_ = waitSingleFileAlbumLyricsResult(t, p.singleFileAlbumLyricsDoneCh)
	if !singleFileAlbumSuppressesEnrichment("player", "任贤齐", 1200) {
		t.Fatal("identified album must suppress parent enrichment")
	}
	if singleFileAlbumSuppressesEnrichment("player", "另一位歌手", 1200) {
		t.Fatal("unrelated track must not be suppressed")
	}

	enrichMu.Lock()
	oldCache := enrichCache
	enrichCache = map[string]enrichEntry{}
	enrichMu.Unlock()
	t.Cleanup(func() {
		enrichMu.Lock()
		enrichCache = oldCache
		enrichMu.Unlock()
	})
	if fields := trackEnrichment("任贤齐", "合集", "", "player", 1200, true, false); fields != nil {
		t.Fatalf("suppressed parent returned fields: %v", fields)
	}
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if len(enrichCache) != 0 {
		t.Fatalf("parent entered permanent cache: %+v", enrichCache)
	}
}

func TestSingleFileAlbumWithoutLLMLeavesOrdinaryFlowAlone(t *testing.T) {
	p := newSingleFileAlbumPollerTest(t)
	savedFeatures := features()
	setFeatures(featureFlags{LyricsSingleFileAlbum: true})
	t.Cleanup(func() { setFeatures(savedFeatures) })
	oldAccount := userKeyTranslateAccount
	userKeyTranslateAccount = func(string) (userKeyAccount, bool) { return userKeyAccount{}, false }
	t.Cleanup(func() { userKeyTranslateAccount = oldAccount })
	p.cur = snapshot{Title: "合集", Artist: "任贤齐", Bundle: "player", Duration: 1200}

	p.advanceSingleFileAlbum(time.Unix(100, 0))
	if p.singleFileAlbumActive() || singleFileAlbumSuppressesEnrichment("player", "任贤齐", 1200) {
		t.Fatal("without an LLM the ordinary single-track path must remain active")
	}
}

func TestSingleFileAlbumFeatureGateIsOffByDefault(t *testing.T) {
	if buildFeatureFlags(featureFlagsFile{}).LyricsSingleFileAlbum {
		t.Fatal("missing lyrics_single_file_album must default to off")
	}
	enabled := true
	if !buildFeatureFlags(featureFlagsFile{LyricsSingleFileAlbum: &enabled}).LyricsSingleFileAlbum {
		t.Fatal("lyrics_single_file_album=true must enable the feature")
	}
}

func TestSingleFileAlbumFeatureGateDisableCancelsRecognitionAndRestoresNormalFlow(t *testing.T) {
	p := newSingleFileAlbumPollerTest(t)
	savedFeatures := features()
	setFeatures(featureFlags{LyricsSingleFileAlbum: true})
	t.Cleanup(func() { setFeatures(savedFeatures) })
	oldAccount := userKeyTranslateAccount
	userKeyTranslateAccount = func(string) (userKeyAccount, bool) {
		return userKeyAccount{service: userKeyServiceLLM, endpoint: "http://127.0.0.1:11434/v1"}, true
	}
	t.Cleanup(func() { userKeyTranslateAccount = oldAccount })
	oldRecognize := recognizeSingleFileAlbumForPoller
	var calls atomic.Int32
	recognizeSingleFileAlbumForPoller = func(context.Context, *http.Client, userKeyAccount, singleFileAlbumPromptInput) (singleFileAlbumPlan, bool, error) {
		calls.Add(1)
		return singleFileAlbumTestPlan(), true, nil
	}
	t.Cleanup(func() { recognizeSingleFileAlbumForPoller = oldRecognize })
	p.cur = snapshot{Title: "认真 精选集 CD1", Artist: "任贤齐", Bundle: "player", Duration: 1200}
	waitCalls := func(want int32) {
		t.Helper()
		deadline := time.Now().Add(2 * time.Second)
		for calls.Load() != want && time.Now().Before(deadline) {
			time.Sleep(time.Millisecond)
		}
	}

	p.advanceSingleFileAlbum(time.Unix(100, 0))
	waitCalls(1)
	if calls.Load() != 1 || p.singleFileAlbum.phase != singleFileAlbumRecognizing {
		t.Fatalf("enabled feature did not start recognition: calls=%d phase=%v", calls.Load(), p.singleFileAlbum.phase)
	}

	setFeatures(featureFlags{LyricsSingleFileAlbum: false})
	p.advanceSingleFileAlbum(time.Unix(101, 0))
	if p.singleFileAlbumActive() || p.singleFileAlbum.phase != singleFileAlbumIdle {
		t.Fatalf("disabled feature left recognition state active: %+v", p.singleFileAlbum)
	}
	if singleFileAlbumSuppressesEnrichment("player", "任贤齐", 1200) {
		t.Fatal("disabled feature left parent enrichment suppressed")
	}

	setFeatures(featureFlags{LyricsSingleFileAlbum: true})
	p.advanceSingleFileAlbum(time.Unix(102, 0))
	waitCalls(2)
	if calls.Load() != 2 || p.singleFileAlbum.phase != singleFileAlbumRecognizing {
		t.Fatalf("re-enabled feature did not restart recognition: calls=%d phase=%v", calls.Load(), p.singleFileAlbum.phase)
	}
}

func TestSingleFileAlbumRecognitionFailureRetriesThenDeclines(t *testing.T) {
	p := newSingleFileAlbumPollerTest(t)
	identity := singleFileAlbumIdentity{Bundle: "player", Artist: normLoose("任贤齐"), Duration: 1200}
	p.cur = snapshot{Title: "认真 精选集 CD1", Artist: "任贤齐", Bundle: "player", Duration: 1200}
	p.singleFileAlbum = singleFileAlbumPollerState{
		generation:  9,
		identity:    identity,
		hasIdentity: true,
		phase:       singleFileAlbumRecognizing,
		trackIndex:  -1,
		attempts:    1,
	}
	setSingleFileAlbumSuppression(identity)
	now := time.Unix(100, 0)

	p.applySingleFileAlbumRecognition(singleFileAlbumRecognitionResult{
		generation: 9,
		identity:   identity,
		err:        fmt.Errorf("temporary failure"),
	}, now)
	if p.singleFileAlbum.phase != singleFileAlbumRecognizing {
		t.Fatalf("first transient failure phase = %v, want recognizing", p.singleFileAlbum.phase)
	}
	if !p.singleFileAlbum.retryAt.Equal(now.Add(singleFileAlbumRetryDelay)) {
		t.Fatalf("retryAt = %s, want %s", p.singleFileAlbum.retryAt, now.Add(singleFileAlbumRetryDelay))
	}
	if !singleFileAlbumSuppressesEnrichment("player", "任贤齐", 1200) {
		t.Fatal("transient failure must keep suppressing the parent while retrying")
	}

	p.singleFileAlbum.attempts = singleFileAlbumRecognitionRetries
	p.applySingleFileAlbumRecognition(singleFileAlbumRecognitionResult{
		generation: 9,
		identity:   identity,
		err:        fmt.Errorf("still failing"),
	}, now.Add(singleFileAlbumRetryDelay))
	if p.singleFileAlbum.phase != singleFileAlbumDeclined {
		t.Fatalf("final failure phase = %v, want declined", p.singleFileAlbum.phase)
	}
	if singleFileAlbumSuppressesEnrichment("player", "任贤齐", 1200) {
		t.Fatal("exhausted retries must release the ordinary single-track path")
	}
}

func TestSingleFileAlbumLateResultFromPreviousFileIsIgnored(t *testing.T) {
	p := newSingleFileAlbumPollerTest(t)
	identity := singleFileAlbumIdentity{Bundle: "player", Artist: normLoose("任贤齐"), Duration: 1200}
	p.cur = snapshot{
		Title: "心太软", Artist: "任贤齐", Album: "认真 精选集", Bundle: "player",
		Duration: 1200, Position: 600,
	}
	p.singleFileAlbum = singleFileAlbumPollerState{
		generation:  12,
		identity:    identity,
		hasIdentity: true,
		phase:       singleFileAlbumReady,
		plan:        singleFileAlbumTestPlan(),
		trackIndex:  0,
		searchID:    3,
		entry:       enrichEntry{Lyrics: bt("[00:01.00]current")},
	}
	p.writeSingleFileAlbumSnapshot(p.singleFileAlbum.entry)

	p.applySingleFileAlbumLyrics(singleFileAlbumLyricsResult{
		generation: 11,
		identity:   identity,
		searchID:   2,
		trackIndex: 1,
		entry:      enrichEntry{Lyrics: bt("[00:01.00]previous-file")},
	}, time.Unix(100, 0))
	if f := readSingleFileAlbumPlayingEntry(t); !f.Entry.Lyrics.EqualString("[00:01.00]current") {
		t.Fatalf("late result from previous file overwrote current snapshot: %q", f.Entry.Lyrics)
	}
}

func TestSingleFileAlbumSeekWithinTrackKeepsLoadedLyrics(t *testing.T) {
	p := newSingleFileAlbumPollerTest(t)
	identity := singleFileAlbumIdentity{Bundle: "player", Artist: normLoose("任贤齐"), Duration: 1200}
	p.cur = snapshot{
		Title: "依靠", Artist: "任贤齐", Album: "认真 精选集", Bundle: "player",
		Duration: 1200, Position: 10,
	}
	p.singleFileAlbum = singleFileAlbumPollerState{
		generation:  5,
		identity:    identity,
		hasIdentity: true,
		phase:       singleFileAlbumReady,
		plan:        singleFileAlbumTestPlan(),
		trackIndex:  -1,
	}
	calls := 0
	searchSingleFileAlbumLyricsForPoller = func(_ context.Context, _ string, _ singleFileAlbumPlan, index int, _ float64) enrichEntry {
		calls++
		return enrichEntry{Lyrics: bt(fmt.Sprintf("[00:01.00]track-%d", index))}
	}

	p.syncSingleFileAlbumTrack(time.Unix(100, 0))
	result := waitSingleFileAlbumLyricsResult(t, p.singleFileAlbumLyricsDoneCh)
	p.applySingleFileAlbumLyrics(result, time.Unix(101, 0))

	p.cur.Position = 400
	p.syncSingleFileAlbumTrack(time.Unix(102, 0))
	if calls != 1 {
		t.Fatalf("seek within the same sub-track started %d searches, want 1", calls)
	}
	if f := readSingleFileAlbumPlayingEntry(t); !f.Entry.Lyrics.EqualString("[00:01.00]track-0") {
		t.Fatalf("seek within the same sub-track cleared lyrics: %q", f.Entry.Lyrics)
	}
}
