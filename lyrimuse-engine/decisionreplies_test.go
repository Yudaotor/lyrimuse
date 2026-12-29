package main

import (
	"context"
	"net/http"
	"slices"
	"testing"
	"time"
)

// 没给候选的源在判决里分两份:正常答了没有这首的、没问成的。首次解析、补空、重评三条路都记;光看 sources_responded 两种一样是缺席。
func TestDecisionSplitsEmptyFromUnanswered(t *testing.T) {
	const title, album = "Split Song", "Some Album"
	const body = "[00:05.00]Line one\n[00:15.00]Line two\n[00:25.00]Line three"
	key := enrichKey(rescoreTestArtist, title, album)
	put := func(e enrichEntry) {
		enrichMu.Lock()
		enrichCache = enrichMapOf(map[string]enrichEntry{key: e})
		enrichMu.Unlock()
	}
	// 写回之后明细已经拆进旁路文件,补回来再看。
	stored := func() *lyricsDecision {
		flushEnrichSave()
		enrichMu.Lock()
		d := enrichCache.at(key).LyricsDecision
		enrichMu.Unlock()
		return withDecisionDetails(key, d)
	}
	paths := map[string]func() *lyricsDecision{
		"首次解析": func() *lyricsDecision {
			return resolveTrackEnrichment(context.Background(), "", rescoreTestArtist, title, album, 180, "", nil, lyricsDecisionPathFirstResolve).LyricsDecision
		},
		"补空": func() *lyricsDecision {
			put(enrichEntry{TS: 1})
			retryLyricsUpgrade(context.Background(), key, rescoreTestArtist, title, album, 180, true)
			return stored()
		},
		"重评": func() *lyricsDecision {
			put(enrichEntry{Lyrics: bt(body), LyricsSource: "deezer", LyricsScoringVersion: lyricsScoringVersion - 1})
			rescoreLyrics(context.Background(), key, rescoreTestArtist, title, album, 180)
			return stored()
		},
	}
	setupRescoreTest(t, []string{"deezer", lyricSourceLRCLIB}, nil)
	withTempDecisionCache(t)
	for _, c := range []struct {
		name              string
		status            int
		empty, unanswered []string
	}{
		{"答了没有这首", http.StatusOK, []string{lyricSourceLRCLIB}, nil},
		{"没问成", http.StatusServiceUnavailable, nil, []string{lyricSourceLRCLIB}},
	} {
		for path, run := range paths {
			withLRCLIBFake(t, func(*http.Request) (int, http.Header, string) { return c.status, nil, `[]` })
			resetSourceCachesForTest(t)
			d := run()
			if d == nil {
				t.Fatalf("%s / %s: 没有判决", c.name, path)
			}
			only := func(l []string) []string {
				return slices.DeleteFunc(slices.Clone(l), func(s string) bool { return s != lyricSourceLRCLIB })
			}
			if !slices.Equal(only(d.SourcesEmpty), c.empty) || !slices.Equal(only(d.SourcesUnanswered), c.unanswered) {
				t.Errorf("%s / %s: empty=%v unanswered=%v", c.name, path, d.SourcesEmpty, d.SourcesUnanswered)
			}
		}
	}
}

// 一个源算哪一份:被截止掐掉、取词断了、自己报了被拒的是没问成;从缓存里答的、别名轮才被跳过的算答了;原名那轮就没问成的留在跳过名单里。
func TestRoundRepliesClassification(t *testing.T) {
	savedBreaker := sharedLyricSourceBreaker()
	t.Cleanup(func() { setSharedLyricSourceBreaker(savedBreaker) })
	setSharedLyricSourceBreaker(newLyricSourceBreaker(time.Now))
	clearLyricSourceFailuresForTest(t)
	ctx, round := withLyricSourceRound(context.Background())
	for _, s := range []string{"qq", "netease", "kugou", "kuwo", "migu", "soda"} {
		round.markAsked(s)
	}
	round.markReached("netease")
	noteLyricSourceAnswer(withOutboundSource(mustReq(t, ctx, http.MethodGet, "https://music.163.com/api/lyric?id=1")),
		&http.Response{StatusCode: http.StatusBadGateway}, nil)
	noteLyricDeadlineMiss(ctx, "kugou")
	round.markReached("migu")
	round.markSkipped("migu")
	round.markSkipped("soda")
	empty, unanswered := round.replies([]string{"qq"})
	if want := []string{"kuwo", "migu"}; !slices.Equal(empty, want) {
		t.Errorf("答了没有 = %v,期望 %v", empty, want)
	}
	if want := []string{"kugou", "netease"}; !slices.Equal(unanswered, want) {
		t.Errorf("没问成 = %v,期望 %v", unanswered, want)
	}
	var none *lyricSourceRound
	if e, u := none.replies(nil); e != nil || u != nil {
		t.Error("没有 round 时该是不知道")
	}
}

// 下架一个源时两份名单也去掉它,原判决不动。
func TestScrubDropsSourceFromReplies(t *testing.T) {
	d := &lyricsDecision{SourcesEmpty: []string{"gone", "qq"}, SourcesUnanswered: []string{"gone"}}
	s := lyricSourceScrub{source: func(name string) bool { return name == "gone" }}
	got, changed := s.decision(d)
	if !changed || !slices.Equal(got.SourcesEmpty, []string{"qq"}) || got.SourcesUnanswered != nil || len(d.SourcesEmpty) != 2 {
		t.Errorf("got %+v changed=%v", got, changed)
	}
	rec := &decisionSidecar{Latest: detailsOf(d)}
	if !s.sidecar(rec) || !slices.Equal(rec.Latest.SourcesEmpty, []string{"qq"}) || rec.Latest.SourcesUnanswered != nil {
		t.Errorf("旁路文件: %+v", rec.Latest)
	}
}
