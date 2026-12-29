package main

import (
	"context"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// 纯音乐结论只有 LRCLIB、酷狗或咪咕一家时才算:别的源附和、播放器说的、标记记在别的源头上、两家各有一条、本地就是伴奏版的都不算。
func TestInstrumentalRestsOnOneSource(t *testing.T) {
	marker := func(src string) scoredLyricCandidateResult {
		return scoredLyricCandidateResult{Source: src, Score: -1, Instrumental: true}
	}
	seconded := marker(lyricSourceLRCLIB)
	seconded.instrumentalSeconded = true
	player := marker(lyricSourceLRCLIB)
	player.PlayerInstrumental = true
	other := scoredLyricCandidateResult{Source: "deezer", Score: -1, Lyrics: "x"}
	for _, c := range []struct {
		name         string
		scored       []scoredLyricCandidateResult
		title, album string
		want         bool
	}{
		{"只有 LRCLIB 说", []scoredLyricCandidateResult{other, marker(lyricSourceLRCLIB)}, "Song", "Album", true},
		{"别的源附和", []scoredLyricCandidateResult{seconded}, "Song", "Album", false},
		{"播放器说的", []scoredLyricCandidateResult{player}, "Song", "Album", false},
		{"记在 QQ 头上", []scoredLyricCandidateResult{marker("qq")}, "Song", "Album", false},
		{"合并轮里还有 QQ 的标记", []scoredLyricCandidateResult{marker(lyricSourceLRCLIB), marker("qq")}, "Song", "Album", false},
		{"本地就是伴奏版", []scoredLyricCandidateResult{marker(lyricSourceLRCLIB)}, "Song (Instrumental)", "Album", false},
		{"没有纯音乐标记", []scoredLyricCandidateResult{other}, "Song", "Album", false},
		{"只有酷狗说", []scoredLyricCandidateResult{other, marker(lyricSourceKugou)}, "Song", "Album", true},
		{"LRCLIB 和酷狗各有一条标记", []scoredLyricCandidateResult{marker(lyricSourceLRCLIB), marker(lyricSourceKugou)}, "Song", "Album", false},
		{"只有咪咕说", []scoredLyricCandidateResult{other, marker(lyricSourceMigu)}, "Song", "Album", true},
	} {
		if got := instrumentalRestsOnOneSource(c.scored, c.title, c.album); got != c.want {
			t.Errorf("%s:得到 %v,期望 %v", c.name, got, c.want)
		}
	}
}

// 几个源都说纯音乐时标记仍记在 LRCLIB 头上,但带上「有别的源附和」;只有 LRCLIB 说时不带。
func TestInstrumentalMarkerSecondedByOtherSource(t *testing.T) {
	find := func(rs []scoredLyricCandidateResult) scoredLyricCandidateResult {
		for _, r := range rs {
			if r.Instrumental {
				return r
			}
		}
		t.Fatal("没有纯音乐标记")
		return scoredLyricCandidateResult{}
	}
	both := find(rankLyricSourceResults("A", "Song", "Album", 200, map[string]lyricSourceResult{
		lyricSourceLRCLIB: {source: lyricSourceLRCLIB, instrumental: true, matchTitle: "Song", matchArtist: "A"},
		"qq":              {source: "qq", instrumental: true, matchTitle: "Song", matchArtist: "A"},
	}))
	if both.Source != lyricSourceLRCLIB || !both.instrumentalSeconded {
		t.Errorf("两家都说:标记应记在 LRCLIB 头上、带附和:%+v seconded=%v", both.Source, both.instrumentalSeconded)
	}
	alone := find(rankLyricSourceResults("A", "Song", "Album", 200, map[string]lyricSourceResult{
		lyricSourceLRCLIB: {source: lyricSourceLRCLIB, instrumental: true, matchTitle: "Song", matchArtist: "A"},
	}))
	if alone.instrumentalSeconded {
		t.Error("只有 LRCLIB 说:不该带附和")
	}
}

// 补搜的节奏:7 天一次(起算点取当初解析和上次补空里更晚的),最多 3 次;没记号、有词、手改的不补。
func TestInstrumentalRecheckDue(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	week := int64(7 * 24 * 3600)
	base := enrichEntry{Instrumental: true, InstrumentalOneSource: true, TS: now.Unix() - week}
	for _, c := range []struct {
		name string
		edit func(*enrichEntry)
		want bool
	}{
		{"满 7 天", func(*enrichEntry) {}, true},
		{"差 1 秒", func(e *enrichEntry) { e.TS++ }, false},
		{"上次补空才过 1 天", func(e *enrichEntry) { e.LyricsFillTS = now.Unix() - 24*3600 }, false},
		{"补过 2 次", func(e *enrichEntry) { e.InstrumentalRecheckCount = 2 }, true},
		{"补满 3 次", func(e *enrichEntry) { e.InstrumentalRecheckCount = 3 }, false},
		{"没有记号", func(e *enrichEntry) { e.InstrumentalOneSource = false }, false},
		{"不是纯音乐", func(e *enrichEntry) { e.Instrumental = false }, false},
		{"有词", func(e *enrichEntry) { e.Lyrics = bt("[00:01.00]a") }, false},
		{"手改过", func(e *enrichEntry) { e.ManualLyrics = true }, false},
	} {
		e := base
		c.edit(&e)
		if got := instrumentalRecheckDue(e, now); got != c.want {
			t.Errorf("%s:得到 %v,期望 %v", c.name, got, c.want)
		}
	}
	// 补空的判定接上了它:到期的进补空,别的纯音乐照旧不进。
	due := enrichEntry{Instrumental: true, InstrumentalOneSource: true, TS: time.Now().Unix() - week - 1}
	if !needsLyricsFirstFill(due) || lyricsFirstFillOnly(due) != nil {
		t.Error("到期的应进补空,而且是全源补一轮")
	}
	plain := due
	plain.InstrumentalOneSource = false
	if needsLyricsFirstFill(plain) {
		t.Error("依据不只 LRCLIB 的纯音乐不该补空")
	}
}

// 补空扫描(自动那一轮)收到期的那种纯音乐条目;用户点的「重试无歌词条目」不收纯音乐。
func TestLyricsFillSweepTakesDueOneSourceInstrumental(t *testing.T) {
	old := time.Now().Unix() - 8*24*3600
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"a|到期|b":    {Instrumental: true, InstrumentalOneSource: true, TS: old},
		"a|没到期|b":   {Instrumental: true, InstrumentalOneSource: true, TS: time.Now().Unix()},
		"a|别的纯音乐|b": {Instrumental: true, TS: old},
	}))
	got := lyricsFillSweepCandidates(lyricsFillRequest{})
	if len(got) != 1 || got[0] != "a|到期|b" {
		t.Errorf("自动那一轮应只收到期的那条,实际 %v", got)
	}
	if got := lyricsFillSweepCandidates(lyricsFillRequest{manual: true}); len(got) != 0 {
		t.Errorf("手动那一轮不收纯音乐,实际 %v", got)
	}
}

// 用户标、撤纯音乐都清掉记号和次数:那是用户的结论,不再补搜。
func TestSetInstrumentalClearsOneSourceMark(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{"a|s|b": {Instrumental: true, InstrumentalOneSource: true, InstrumentalRecheckCount: 2}}))
	for _, v := range []bool{true, false} {
		enrichMu.Lock()
		e := enrichCache.at("a|s|b")
		e.InstrumentalOneSource, e.InstrumentalRecheckCount = true, 2
		enrichCache.set("a|s|b", e)
		out := applyEnrichEditLocked(enrichEditRequest{Op: "set_instrumental", Key: "a|s|b", Value: v})
		e = enrichCache.at("a|s|b")
		enrichMu.Unlock()
		if out.err != nil {
			t.Fatal(out.err)
		}
		if e.InstrumentalOneSource || e.InstrumentalRecheckCount != 0 {
			t.Errorf("set_instrumental %v:应清掉记号和次数:%+v", v, e)
		}
	}
}

// 补搜那一轮:别的源有了能用的词就换上、撤掉纯音乐;还是只有 LRCLIB 说纯音乐就留着标记、计一次。
func TestInstrumentalRecheckRound(t *testing.T) {
	setupRescoreTest(t, []string{"deezer", lyricSourceLRCLIB}, nil)
	withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
		if r.URL.Path == "/api/get" {
			return http.StatusOK, nil, `{"trackName":"Recheck Song","artistName":"` + rescoreTestArtist + `","duration":180,"instrumental":true}`
		}
		return http.StatusOK, nil, `[]`
	})
	const title, album = "Recheck Song", "Some Album"
	key := enrichKey(rescoreTestArtist, title, album)
	run := func() enrichEntry {
		enrichMu.Lock()
		enrichCache = enrichMapOf(map[string]enrichEntry{key: {Instrumental: true, InstrumentalOneSource: true, InstrumentalRecheckCount: 1, TS: 1}})
		enrichMu.Unlock()
		retryLyricsUpgrade(context.Background(), key, rescoreTestArtist, title, album, 180, true)
		enrichMu.Lock()
		defer enrichMu.Unlock()
		return enrichCache.at(key)
	}
	e := run()
	if e.Instrumental || e.InstrumentalOneSource || e.InstrumentalRecheckCount != 0 || !e.Lyrics.EqualString(rescoreTestNewBody) || e.LyricsSource != "deezer" {
		t.Fatalf("deezer 有词:应换上、撤掉纯音乐:instrumental=%v only=%v count=%d source=%q", e.Instrumental, e.InstrumentalOneSource,
			e.InstrumentalRecheckCount, e.LyricsSource)
	}
	deezerResolve = func(context.Context, string, string, string, float64, string) deezerResult { return deezerResult{} }
	resetDeezerCacheForTest(t)
	// LRCLIB 上一轮的结果也清掉:这一轮要真问到一个源才计一次。
	resetSourceCachesForTest(t)
	e = run()
	if !e.Instrumental || !e.InstrumentalOneSource || e.InstrumentalRecheckCount != 2 || !e.Lyrics.IsZero() {
		t.Errorf("还是只有 LRCLIB 说纯音乐:标记留着、计一次:instrumental=%v only=%v count=%d", e.Instrumental, e.InstrumentalOneSource, e.InstrumentalRecheckCount)
	}
}

// 首次解析标纯音乐时记下依据是不是只有 LRCLIB。
func TestFirstResolveMarksOneSourceInstrumental(t *testing.T) {
	setupRescoreTest(t, []string{"deezer", lyricSourceLRCLIB}, nil)
	deezerResolve = func(context.Context, string, string, string, float64, string) deezerResult { return deezerResult{} }
	withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
		if r.URL.Path == "/api/get" {
			return http.StatusOK, nil, `{"trackName":"First Song","artistName":"` + rescoreTestArtist + `","duration":180,"instrumental":true}`
		}
		return http.StatusOK, nil, `[]`
	})
	for _, c := range []struct {
		title string
		want  bool
	}{{"First Song", true}, {"First Song (Instrumental)", false}} {
		e := resolveTrackEnrichment(context.Background(), "", rescoreTestArtist, c.title, "Some Album", 180, "", nil, lyricsDecisionPathFirstResolve)
		if !e.Instrumental || e.InstrumentalOneSource != c.want {
			t.Errorf("%s:instrumental=%v lrclibOnly=%v,期望 lrclibOnly=%v", c.title, e.Instrumental, e.InstrumentalOneSource, c.want)
		}
	}
}

// 存量修复:按判决明细(含挪到旁路文件的)补记号。只有 LRCLIB 标记、没胜者的记;别的源也说、播放器说、选出了胜者、用户撤过、
// 本地就是伴奏版、没有判决的不记;纯音乐标记本身一条都不动。
func TestMigrateInstrumentalRecheck(t *testing.T) {
	withTempMigrationState(t)
	withEnrichCache(t, enrichMap{})
	dir := t.TempDir()
	savedPath := enrichPath
	enrichPath = filepath.Join(dir, "lyrimuse-enrich-cache.json")
	t.Cleanup(func() { enrichPath = savedPath })

	lr := lyricsDecisionCandidate{Source: lyricSourceLRCLIB, Score: -1, Instrumental: true}
	dec := func(cands ...lyricsDecisionCandidate) *lyricsDecision {
		return &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 1, Candidates: cands}
	}
	qq := lyricsDecisionCandidate{Source: "qq", Score: -1, Instrumental: true}
	kg := lyricsDecisionCandidate{Source: lyricSourceKugou, Score: -1, Instrumental: true}
	mg := lyricsDecisionCandidate{Source: lyricSourceMigu, Score: -1, Instrumental: true, Title: "Buttercup ft. The Notorious B.I.G.纯音乐"}
	playerLR := lr
	playerLR.PlayerInstrumental = true
	won := dec(lr)
	won.Winner = "deezer"
	external := dec(lr, lyricsDecisionCandidate{Source: "deezer", Score: -1})
	if err := os.MkdirAll(decisionSidecarDir(), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := writeDecisionSidecarFile(filepath.Join(decisionSidecarDir(), decisionSidecarName("a|旁路|b")),
		decisionSidecar{Key: "a|旁路|b", Latest: detailsOf(external)}); err != nil {
		t.Fatal(err)
	}
	inst := func(d *lyricsDecision) enrichEntry { return enrichEntry{Instrumental: true, LyricsDecision: d} }
	cleared := inst(dec(lr))
	cleared.InstrumentalCleared = true
	rechecked := inst(dec(lr))
	rechecked.InstrumentalRecheckCount = 1
	entries := enrichMapOf(map[string]enrichEntry{
		"a|只有LRCLIB|b": inst(dec(lr)), "a|旁路|b": inst(stripDecision(external)),
		"a|QQ也说|b": inst(dec(qq)), "a|播放器|b": inst(dec(playerLR)), "a|有胜者|b": inst(won), "a|撤过|b": cleared, "a|补搜过|b": rechecked,
		"a|Song (Instrumental)|b": inst(dec(lr)), "a|没判决|b": {Instrumental: true}, "a|不是纯音乐|b": {LyricsDecision: dec(lr)},
		"a|只有酷狗|b": inst(dec(kg)), "a|LRCLIB 和酷狗|b": inst(dec(lr, kg)), "a|只有咪咕|b": inst(dec(mg)), "a|咪咕和 QQ|b": inst(dec(mg, qq)),
	})
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichMu.Unlock()

	migrateInstrumentalRecheck()

	enrichMu.Lock()
	defer enrichMu.Unlock()
	for k, before := range entries.all() {
		e := enrichCache.at(k)
		want := k == "a|只有LRCLIB|b" || k == "a|旁路|b" || k == "a|只有酷狗|b" || k == "a|只有咪咕|b"
		if e.InstrumentalOneSource != want || e.Instrumental != before.Instrumental {
			t.Errorf("%s:lrclibOnly=%v(期望 %v),instrumental %v → %v", k, e.InstrumentalOneSource, want, before.Instrumental, e.Instrumental)
		}
	}
	if !migrationDone(migrationInstrumentalRecheck, migrationInstrumentalRecheckVersion) {
		t.Error("跑完应记上水位")
	}
	_ = os.Remove(enrichPath)
}
