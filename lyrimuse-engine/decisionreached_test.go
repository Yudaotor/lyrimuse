package main

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"
)

// 没找到歌词时,判决记下这一轮有没有哪个歌词源正常应答过(App 的遥测靠它把「没有任何源应答」跟「问过了,真没有」分开)。
// 光看 sources_responded 分不开:它只算给出过候选的源,两种情况都是空的。
func TestDecisionRecordsWhetherAnySourceAnswered(t *testing.T) {
	setupRescoreTest(t, []string{lyricSourceLRCLIB}, nil)
	const title, album = "Unanswered Song", "Some Album"
	for _, c := range []struct {
		name   string
		status int
		want   bool
	}{{"源应答了、没有这首", http.StatusOK, true}, {"源全出错", http.StatusServiceUnavailable, false}} {
		withLRCLIBFake(t, func(*http.Request) (int, http.Header, string) { return c.status, nil, `[]` })
		key := enrichKey(rescoreTestArtist, title, album)
		check := func(path string, d *lyricsDecision) {
			t.Helper()
			if d == nil || len(d.SourcesResponded) != 0 {
				t.Fatalf("%s / %s: 应有一份没有候选的判决:%+v", c.name, path, d)
			}
			if d.SourcesReached == nil || *d.SourcesReached != c.want {
				t.Errorf("%s / %s: SourcesReached = %v,期望 %v", c.name, path, d.SourcesReached, c.want)
			}
			raw, err := json.Marshal(d)
			if err != nil {
				t.Fatal(err)
			}
			if want := map[bool]string{true: `"sources_reached":true`, false: `"sources_reached":false`}[c.want]; !strings.Contains(string(raw), want) {
				t.Errorf("%s / %s: 落盘里没有 %s", c.name, path, want)
			}
		}
		resetSourceCachesForTest(t)
		check("首次解析", resolveTrackEnrichment(context.Background(), "", rescoreTestArtist, title, album, 180, "", nil, lyricsDecisionPathFirstResolve).LyricsDecision)

		resetSourceCachesForTest(t)
		enrichMu.Lock()
		enrichCache = enrichMapOf(map[string]enrichEntry{key: {TS: 1}})
		enrichMu.Unlock()
		retryLyricsUpgrade(context.Background(), key, rescoreTestArtist, title, album, 180, true)
		enrichMu.Lock()
		d := enrichCache.at(key).LyricsDecision
		enrichMu.Unlock()
		check("补空", d)
	}
}

// 没有这一项的老判决读回来仍是「不知道」,再写出去不会变成 false。
func TestDecisionReachedUnknownStaysAbsent(t *testing.T) {
	var d lyricsDecision
	if err := json.Unmarshal([]byte(`{"path":"refill"}`), &d); err != nil {
		t.Fatal(err)
	}
	raw, err := json.Marshal(&d)
	if err != nil {
		t.Fatal(err)
	}
	var none *lyricSourceRound
	if d.SourcesReached != nil || strings.Contains(string(raw), "sources_reached") || none.reachedRecord() != nil {
		t.Errorf("老判决该保持没有这一项:%s", raw)
	}
}
