package main

import (
	"context"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// useTempScrobbledLog 把已收下清单指到临时文件,返回读回函数。
func useTempScrobbledLog(t *testing.T) func() []lastfmScrobbledItem {
	t.Helper()
	saved := lastfmScrobbledPath
	t.Cleanup(func() { lastfmScrobbledPath = saved })
	lastfmScrobbledPath = filepath.Join(t.TempDir(), "scrobbled.json")
	return func() []lastfmScrobbledItem {
		lastfmScrobbledMu.Lock()
		defer lastfmScrobbledMu.Unlock()
		return loadLastfmScrobbled()
	}
}

func TestMergeLastfmScrobbledKeepsNewestPerUser(t *testing.T) {
	var cur []lastfmScrobbledItem
	for i := 0; i < lastfmScrobbledPerUser+30; i++ {
		cur = append(cur, lastfmScrobbledItem{User: "alice", Timestamp: int64(1000 + i), Title: "A" + strconv.Itoa(i)})
	}
	cur = append(cur, lastfmScrobbledItem{User: "bob", Timestamp: 500, Title: "B"})
	got := mergeLastfmScrobbled(cur, []lastfmScrobbledItem{{User: " Alice ", Timestamp: 1000 + lastfmScrobbledPerUser + 29, Title: "newer copy"}})
	alice, bob := 0, 0
	for _, it := range got {
		switch strings.ToLower(strings.TrimSpace(it.User)) {
		case "alice":
			alice++
			if it.Timestamp < 1030 {
				t.Fatalf("kept an old alice entry %d, the oldest ones must go first", it.Timestamp)
			}
		case "bob":
			bob++
		}
	}
	if alice != lastfmScrobbledPerUser || bob != 1 {
		t.Fatalf("alice=%d bob=%d, want %d and 1: the cap is per account", alice, bob, lastfmScrobbledPerUser)
	}
	if got[0].Title != "newer copy" {
		t.Fatalf("same account + timestamp should keep the newer item, got %q", got[0].Title)
	}
	for i := 1; i < len(got); i++ {
		if got[i-1].Timestamp < got[i].Timestamp {
			t.Fatalf("not newest first at %d", i)
		}
	}
}

func TestNewLastfmScrobbledItemOnlyKeepsDifferingLocalSpelling(t *testing.T) {
	at := time.Unix(1_800_000_000, 0)
	same := newLastfmScrobbledItem("u", "Artist", "Song", "Album", "Artist", "Song", 42, at)
	if same.LocalArtist != "" || same.LocalTitle != "" || same.At != at.Unix() {
		t.Fatalf("unchanged spelling should not be stored twice: %+v", same)
	}
	diff := newLastfmScrobbledItem("u", "A", "Song", "", "A feat. B", "Song", 42, at)
	if diff.LocalArtist != "A feat. B" || diff.LocalTitle != "" {
		t.Fatalf("rewritten artist should keep the local spelling: %+v", diff)
	}
}

// scrobbleStub 让单条 track.scrobble 回一个固定的应答体。
func scrobbleStub(t *testing.T, body string, status int) *lastfmScrobbler {
	t.Helper()
	s := newLastfmScrobbler("key", "secret", "sk")
	s.user = "alice"
	s.hc = &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{}}, nil
	})}
	return s
}

func TestLastfmScrobbleRecordsOnlyAcceptedListens(t *testing.T) {
	read := useTempScrobbledLog(t)
	setMatch(t, lastfmMatchRaw, false, false, false)
	ctx := context.Background()

	accepted := `{"scrobbles":{"@attr":{"accepted":"1","ignored":"0"},"scrobble":{"timestamp":"100","ignoredMessage":{"code":"0","#text":""}}}}`
	if err := scrobbleStub(t, accepted, 200).scrobble(ctx, "Artist", "Song", "Album", 100, 200); err != nil {
		t.Fatalf("accepted scrobble failed: %v", err)
	}
	ignored := `{"scrobbles":{"@attr":{"accepted":"0","ignored":"1"},"scrobble":{"timestamp":"101","ignoredMessage":{"code":"1","#text":"Artist was ignored"}}}}`
	if err := scrobbleStub(t, ignored, 200).scrobble(ctx, "Artist", "Ignored", "", 101, 200); err == nil {
		t.Fatal("ignored scrobble should fail")
	}
	if err := scrobbleStub(t, `{"error":11,"message":"Service Offline"}`, 503).scrobble(ctx, "Artist", "Offline", "", 102, 200); err == nil {
		t.Fatal("service offline should fail")
	}
	if err := scrobbleStub(t, `<html>gateway</html>`, 200).scrobble(ctx, "Artist", "Unconfirmed", "", 103, 200); err == nil {
		t.Fatal("a 200 without a receipt should fail")
	}

	got := read()
	if len(got) != 1 {
		t.Fatalf("got %d entries %+v, want only the accepted one", len(got), got)
	}
	if it := got[0]; it.User != "alice" || it.Timestamp != 100 || it.Artist != "Artist" || it.Title != "Song" || it.Album != "Album" || it.At == 0 {
		t.Fatalf("recorded %+v", it)
	}
}

func TestBackfillBatchRecordsAcceptedEntriesOnly(t *testing.T) {
	read := useTempScrobbledLog(t)
	env := setUpBackfillRun(t, func(ts []string) (string, error) {
		return scrobblesBody(receipt(ts[0], "0"), receipt(ts[1], "1"), receipt(ts[2], "0")), nil
	})
	env.s.user = "alice"
	uts := seedListens(3)
	out := runBackfill(context.Background(), env.s, false)
	if out.Accepted != 2 {
		t.Fatalf("accepted=%d, want 2", out.Accepted)
	}
	got := map[int64]string{}
	for _, it := range read() {
		got[it.Timestamp] = it.Title
		if it.User != "alice" || it.At <= 0 {
			t.Fatalf("recorded %+v", it)
		}
	}
	if len(got) != 2 || got[uts[0]] != "Song 0" || got[uts[2]] != "Song 2" || got[uts[1]] != "" {
		t.Fatalf("recorded %v, want the two accepted listens only", got)
	}
}

func TestRecordLastfmScrobbledSurvivesUnreadableFile(t *testing.T) {
	read := useTempScrobbledLog(t)
	if err := os.WriteFile(lastfmScrobbledPath, []byte("not json"), 0o600); err != nil {
		t.Fatal(err)
	}
	recordLastfmScrobbled(lastfmScrobbledItem{User: "alice", Timestamp: 7, Artist: "A", Title: "T", At: 8})
	if got := read(); len(got) != 1 || got[0].Timestamp != 7 {
		t.Fatalf("got %+v", got)
	}
}

func TestLastfmScrobbledFileNameMatchesSwift(t *testing.T) {
	raw, err := os.ReadFile("../lyrimuse/Sources/LyrimuseCore/Local/LastfmLocalRecent.swift")
	if err != nil {
		t.Fatal(err)
	}
	swift := string(raw)
	for _, want := range []string{`"lyrimuse-lastfm-scrobbled.json"`, "perUserLimit = " + strconv.Itoa(lastfmScrobbledPerUser),
		`case localArtist = "local_artist"`, `case localTitle = "local_title"`} {
		if !strings.Contains(swift, want) {
			t.Fatalf("LastfmLocalRecent.swift is missing %s", want)
		}
	}
	for _, src := range []string{"main.go", "backfillcli.go"} {
		b, err := os.ReadFile(src)
		if err != nil || !strings.Contains(string(b), `clientName+"-lastfm-scrobbled.json"`) {
			t.Fatalf("%s should set lastfmScrobbledPath to the same file", src)
		}
	}
}
