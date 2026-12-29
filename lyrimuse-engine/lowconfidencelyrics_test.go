package main

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const lowConfidenceBody = "[00:05.00]First line of the cut\n[00:15.00]Second line of the cut\n[00:25.00]Third line of the cut\n[00:35.00]Fourth line of the cut"

func lowConfidenceCandidate(source string, score int, terms ...scoreTerm) scoredLyricCandidateResult {
	return scoredLyricCandidateResult{Source: source, Lyrics: lowConfidenceBody, Score: score,
		ScoreTerms: append([]scoreTerm{{Kind: scoreTermTitleMatch, Points: 120}}, terms...)}
}

// 只有夹底的 1 分、扣分里有另一段录音那几类的候选不当冠军,正文去掉时间戳当纯文本兜底;只吃了 durationOff 的 1 分候选照常当冠军。
func TestLowConfidenceOtherRecordingOnlyPlainText(t *testing.T) {
	setFeatureForTest(t, func(f *featureFlags) {
		f.LyricsSources = map[string]bool{"deezer": true, "lrclib": true, "qq": true}
		f.LyricsSourceMode = lyricsModeSmart
		f.PreferLocalFileLyrics = false
	})
	overshoot := scoreTerm{Kind: scoreTermDurationOvershoot, Points: -700}
	srcOff := scoreTerm{Kind: scoreTermSourceDurationOff, Points: -400}
	version := scoreTerm{Kind: scoreTermVersionTags, Points: -600}
	durOff := scoreTerm{Kind: scoreTermDurationOff, Points: -500}
	overrun := lowConfidenceCandidate("deezer", 282, overshoot)
	overrun.overrunsTrack = true
	plain := "First line of the cut\nSecond line of the cut\nThird line of the cut\nFourth line of the cut"
	cases := []struct {
		name       string
		scored     []scoredLyricCandidateResult
		wantPicked string
		wantPlain  string
		wantSource string
	}{
		{"末句超过曲长", []scoredLyricCandidateResult{lowConfidenceCandidate("deezer", 1, overshoot)}, "", plain, "deezer"},
		{"源自报时长对不上", []scoredLyricCandidateResult{lowConfidenceCandidate("deezer", 1, durOff, srcOff)}, "", plain, "deezer"},
		{"版本词对不上", []scoredLyricCandidateResult{lowConfidenceCandidate("deezer", 1, version)}, "", plain, "deezer"},
		{"只是尾奏长", []scoredLyricCandidateResult{lowConfidenceCandidate("deezer", 1, durOff)}, "deezer", "", ""},
		{"高过底分", []scoredLyricCandidateResult{lowConfidenceCandidate("deezer", 2, overshoot)}, "deezer", "", ""},
		{"别家有能用的", []scoredLyricCandidateResult{lowConfidenceCandidate("deezer", 1, overshoot), lowConfidenceCandidate("lrclib", 1, durOff)}, "lrclib", "", ""},
		{"低可信的正文排在只有纯文本的候选前面", []scoredLyricCandidateResult{
			lowConfidenceCandidate("deezer", 1, overshoot),
			{Source: "lrclib", Lyrics: "a\nb\nc", Score: -1, PlainTextOnly: true},
		}, "", plain, "deezer"},
		{"正文不到三行时退回只有纯文本的候选", []scoredLyricCandidateResult{
			{Source: "deezer", Lyrics: "[00:05.00]a\n[00:15.00]b", Score: 1, ScoreTerms: []scoreTerm{overshoot}},
			{Source: "lrclib", Lyrics: "x\ny\nz", Score: -1, PlainTextOnly: true},
		}, "", "x\ny\nz", "lrclib"},
		{"末句明显超出曲长,分数再高也只给纯文本", []scoredLyricCandidateResult{overrun}, "", plain, "deezer"},
		{"末句明显超出曲长,别家有能用的", []scoredLyricCandidateResult{overrun, lowConfidenceCandidate("lrclib", 1, durOff)}, "lrclib", "", ""},
		{"关掉的源不算", []scoredLyricCandidateResult{lowConfidenceCandidate("netease", 1, overshoot)}, "", "", ""},
	}
	for _, c := range cases {
		picked := pickLyricCandidate(c.scored)
		got := ""
		if picked != nil {
			got = picked.Source
		}
		if got != c.wantPicked {
			t.Errorf("%s: 冠军 %q,期望 %q", c.name, got, c.wantPicked)
		}
		if picked != nil {
			continue
		}
		lyrics, source := autoPlainTextFallback(c.scored, "", plainTextQuery{})
		if lyrics != c.wantPlain || source != c.wantSource {
			t.Errorf("%s: 纯文本兜底 %q/%q,期望 %q/%q", c.name, source, lyrics, c.wantSource, c.wantPlain)
		}
	}
	// 本该赢的那条不是低可信的(调用方的前提不成立):不拿它的正文,照旧挑只有纯文本的候选。
	normal := []scoredLyricCandidateResult{lowConfidenceCandidate("lrclib", 300), {Source: "qq", Lyrics: "x\ny\nz", Score: -1, PlainTextOnly: true}}
	if lyrics, source := autoPlainTextFallback(normal, "", plainTextQuery{}); lyrics != "x\ny\nz" || source != "qq" {
		t.Errorf("本该赢的不是低可信的,不该取它的正文,得到 %q/%q", source, lyrics)
	}
	// 用户选定过来源:只看那个源的。
	scored := []scoredLyricCandidateResult{lowConfidenceCandidate("deezer", 1, overshoot), lowConfidenceCandidate("qq", 1, overshoot)}
	if _, source := autoPlainTextFallback(scored, "qq", plainTextQuery{}); source != "qq" {
		t.Errorf("选定了 qq,纯文本应取 qq 那条,得到 %q", source)
	}
	if lyrics, _ := autoPlainTextFallback(scored, "lrclib", plainTextQuery{}); lyrics != "" {
		t.Errorf("选定的源没有候选,不该取别家的,得到 %q", lyrics)
	}
}

// 末句超出曲长 10% 以上、没有别家互证、自报曲长就是本地这一段的,不论分数都只给纯文本;差一条就照常滚动。两条流水线结论一样。
func TestOverrunLyricsOnlyPlainText(t *testing.T) {
	setFeatureForTest(t, func(f *featureFlags) {
		f.LyricsSources = nil
		f.LyricsSourceMode = lyricsModeSmart
		f.PreferLocalFileLyrics = false
	})
	lines := outroSong() // 末句 150 秒
	cases := []struct {
		name               string
		reported, duration float64
		scrolls            bool
	}{
		{"超出一成多", 130, 130, false},
		{"没超出一成", 138, 138, true},
		{"自报曲长跟本地差一截", 132, 130, true},
		{"没报曲长", 0, 130, true},
	}
	for _, c := range cases {
		raw := map[string]lyricSourceResult{"qq": outroRaw("qq", c.reported, true, lines)}
		r := raw["qq"]
		r.matchAlbum = "Same Album"
		raw["qq"] = r
		ranked := rankLyricSourceResults("Some Singer", "Long Outro", "Same Album", c.duration, raw)
		merged := mergeLyricCandidateRounds("Some Singer", "Long Outro", "Same Album", c.duration, ranked, nil)
		for i, scored := range [][]scoredLyricCandidateResult{ranked, merged} {
			if !scored[0].hasScoreTerm(scoreTermDurationOvershoot) {
				t.Fatalf("%s:用例前提是吃了 durationOvershoot,得到 %+v", c.name, scored[0].ScoreTerms)
			}
			// 分数压到底分的走原来那条规矩,这里只看分数抬上去之后。
			scored[0].Score = 282
			if got := pickLyricCandidate(scored) != nil; got != c.scrolls {
				t.Errorf("%s(流水线 %d):滚动显示=%v,期望 %v", c.name, i, got, c.scrolls)
			}
		}
	}
	terms := []scoreTerm{{Kind: scoreTermDurationOvershoot, Points: -700}}
	if !lyricsOverrunTrack(150, 130, 130, terms, nil) || lyricsOverrunTrack(150, 130, 130, terms, []string{"kugou"}) || lyricsOverrunTrack(150, 130, 130, nil, nil) {
		t.Error("有别家互证、没扣 durationOvershoot 的都不算")
	}
}

// 「顺序优先」同样跳过低可信的那条:排在后面的源有能用的就用它,都没有就当纯文本。
func TestLowConfidenceOtherRecordingPriorityMode(t *testing.T) {
	setFeatureForTest(t, func(f *featureFlags) {
		f.LyricsSources = map[string]bool{"deezer": true, "lrclib": true}
		f.LyricsSourceMode = lyricsModePriority
		f.LyricsSourceOrder = []string{"deezer", "lrclib"}
	})
	low := lowConfidenceCandidate("deezer", 1, scoreTerm{Kind: scoreTermDurationOvershoot, Points: -700})
	ok := lowConfidenceCandidate("lrclib", 1, scoreTerm{Kind: scoreTermDurationOff, Points: -500})
	if p := pickLyricCandidate([]scoredLyricCandidateResult{low, ok}); p == nil || p.Source != "lrclib" {
		t.Errorf("顺序优先应跳过低可信的 deezer、用 lrclib,得到 %+v", p)
	}
	if p := pickLyricCandidate([]scoredLyricCandidateResult{low}); p != nil {
		t.Errorf("只有低可信的那条时不该有冠军,得到 %s", p.Source)
	}
	if _, source := autoPlainTextFallback([]scoredLyricCandidateResult{low}, "", plainTextQuery{}); source != "deezer" {
		t.Errorf("顺序优先下同样当纯文本,得到 %q", source)
	}
}

// 首次解析和补空都走同一条:deezer 给的是另一段录音(自报 180 秒、本地 400 秒)的词,1 分 → 只有纯文本;自报时长相同、只是
// 末句离曲长远的 → 照常当冠军滚动。
func TestLowConfidenceOtherRecordingResolvePaths(t *testing.T) {
	setupRescoreTest(t, []string{"deezer"}, nil)
	report := 180.0
	deezerResolve = func(ctx context.Context, artist, title, album string, durationSecs float64, isrc string) deezerResult {
		return deezerResult{lyrics: rescoreTestNewBody, title: title, artist: artist, durationSecs: report}
	}
	plain := untimedLyricsText(rescoreTestNewBody)
	check := func(path string, e enrichEntry, wantTimed bool) {
		t.Helper()
		if wantTimed {
			if !e.Lyrics.EqualString(rescoreTestNewBody) || e.LyricsSource != "deezer" || !e.PlainLyrics.IsZero() {
				t.Errorf("%s: 应照常当冠军,得到 lyrics=%v source=%q plain=%v", path, !e.Lyrics.IsZero(), e.LyricsSource, !e.PlainLyrics.IsZero())
			}
			return
		}
		if !e.Lyrics.IsZero() || !e.PlainLyrics.EqualString(plain) || e.PlainLyricsSource != "deezer" {
			t.Errorf("%s: 应只有纯文本,得到 lyrics=%v plain=%q source=%q", path, !e.Lyrics.IsZero(), e.PlainLyrics.String(), e.PlainLyricsSource)
		}
	}
	for _, c := range []struct {
		report    float64
		wantTimed bool
	}{{180, false}, {400, true}} {
		report = c.report
		resetDeezerCacheForTest(t)
		e := resolveTrackEnrichment(context.Background(), "", rescoreTestArtist, "Cut Song", "Some Album", 400, "", nil, lyricsDecisionPathFirstResolve)
		check("首次解析", e, c.wantTimed)
		if !c.wantTimed {
			if d := e.LyricsDecision; d == nil || d.Winner != "" || len(d.Candidates) == 0 || d.Candidates[0].Score != lyricScoreFloor {
				t.Errorf("首次解析:判决应记下这条 1 分候选、没有冠军,得到 %+v", d)
			}
		}

		resetDeezerCacheForTest(t)
		key := enrichKey(rescoreTestArtist, "Cut Song", "Some Album")
		enrichMu.Lock()
		enrichCache = enrichMapOf(map[string]enrichEntry{key: {TS: 1}})
		enrichMu.Unlock()
		retryLyricsUpgrade(context.Background(), key, rescoreTestArtist, "Cut Song", "Some Album", 400, true)
		enrichMu.Lock()
		e = enrichCache.at(key)
		enrichMu.Unlock()
		check("补空", e, c.wantTimed)
	}
}

func TestDemoteLowConfidenceLyrics(t *testing.T) {
	withTempMigrationState(t)
	dir := withTempDecisionCache(t)
	withLyricsDir(t)
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	t.Setenv("LYRIMUSE_CACHE_DIR", t.TempDir())
	savedPins := lyricsPinsPath
	lyricsPinsPath = filepath.Join(dir, "pins.json")
	t.Cleanup(func() {
		lyricsPinsPath = savedPins
		lyricsPins, lyricsPinsRead = nil, false
	})
	if err := os.WriteFile(lyricsPinsPath, []byte(`{"version":1,"pins":{"a|校准过|b":1787650854}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	lyricsPins, lyricsPinsRead = nil, false

	other := []scoreTerm{{Kind: scoreTermDurationOff, Points: -500}, {Kind: scoreTermSourceDurationOff, Points: -400}}
	tail := []scoreTerm{{Kind: scoreTermDurationOff, Points: -500}}
	dec := func(winner string, score int, terms []scoreTerm) *lyricsDecision {
		return &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 1, Winner: winner, Applied: true, Candidates: []lyricsDecisionCandidate{
			{Source: "qq", Score: -1, ScoreTerms: []scoreTerm{{Kind: scoreRejectPlainTextOnly}}},
			{Source: winner, Score: score, ScoreTerms: terms},
		}}
	}
	entry := func(score int, d *lyricsDecision) enrichEntry {
		return enrichEntry{Lyrics: bt(lowConfidenceBody), LyricsSource: "lrclib", LyricsScore: score, LyricsDecision: d, LyricsDecisionApplied: d,
			LyricsScoringVersion: lyricsScoringVersion, LyricsSourcesSeen: []string{"lrclib"}, CoverURL: "https://example.com/c.jpg"}
	}
	manual := entry(1, dec("lrclib", 1, other))
	manual.ManualLyrics = true
	chosen := entry(1, dec("lrclib", 1, other))
	chosen.LyricsSourceChoice = "lrclib"
	inst := entry(1, dec("lrclib", 1, other))
	inst.Instrumental = true
	withPlain := entry(1, dec("lrclib", 1, other))
	withPlain.PlainLyrics, withPlain.PlainLyricsSource = bt("old\nplain\ntext"), "deezer"
	older := entry(1, dec("lrclib", 1, other))
	older.LyricsDecision = dec("qq", 900, nil)
	// 冠军带着 durationOvershoot、条目分数高过底分:看现在这份的末句(35 秒)超没超出那一轮的曲长 10%。
	overrunEntry := func(score int, dur, reported float64) enrichEntry {
		d := dec("lrclib", score, []scoreTerm{{Kind: scoreTermDurationOvershoot, Points: -700}})
		d.DurationSecs = dur
		for i := range d.Candidates {
			d.Candidates[i].SourceReportedDurationSecs = reported
		}
		return entry(score, d)
	}
	entries := enrichMapOf(map[string]enrichEntry{
		"a|超长高分|b": overrunEntry(282, 20, 20), "a|只超一点|b": overrunEntry(282, 33, 33), "a|超长自报不符|b": overrunEntry(282, 20, 25),
		"a|另一录音|b": entry(1, dec("lrclib", 1, other)), "a|早先那一轮|b": older, "a|原来有纯文本|b": withPlain,
		"a|尾奏长|b": entry(1, dec("lrclib", 1, tail)), "a|高分|b": entry(300, dec("lrclib", 300, other)),
		"a|条目分数高过底分|b": entry(300, dec("lrclib", 1, other)),
		"a|锁定|b":       manual, "a|选定来源|b": chosen, "a|纯音乐|b": inst, "a|校准过|b": entry(1, dec("lrclib", 1, other)),
		"a|没判决|b": entry(1, nil), "a|冠军是别家|b": entry(1, dec("deezer", 1, other)),
	})
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	exportLyricsFiles()
	if len(lyricsFilesOwnedBy("a|另一录音|b")) == 0 || len(lyricsFilesOwnedBy("a|尾奏长|b")) == 0 {
		t.Fatal("用例前提:导出了歌词文件")
	}

	demoteLowConfidenceLyrics()

	plain := untimedLyricsText(lowConfidenceBody)
	wantPlain := map[string]string{"a|另一录音|b": plain, "a|早先那一轮|b": plain, "a|原来有纯文本|b": "old\nplain\ntext", "a|超长高分|b": plain}
	enrichMu.Lock()
	for k, before := range entries.all() {
		e := enrichCache.at(k)
		if want, ok := wantPlain[k]; ok {
			if !e.Lyrics.IsZero() || e.LyricsSource != "" || e.LyricsDecision != nil || e.LyricsScore != 0 || !e.LyricsYRC.IsZero() {
				t.Errorf("%s 带时间轴的那一族应清掉,得到 source=%q lyrics=%v", k, e.LyricsSource, !e.Lyrics.IsZero())
			}
			if !e.PlainLyrics.EqualString(want) {
				t.Errorf("%s 纯文本 %q,期望 %q", k, e.PlainLyrics.String(), want)
			}
			if k != "a|原来有纯文本|b" && e.PlainLyricsSource != "lrclib" {
				t.Errorf("%s 纯文本来源 %q,期望 lrclib", k, e.PlainLyricsSource)
			}
			if e.CoverURL != before.CoverURL {
				t.Errorf("%s 封面不该动", k)
			}
			continue
		}
		if !e.Lyrics.EqualString(before.Lyrics.String()) || e.LyricsSource != before.LyricsSource || !e.PlainLyrics.Equal(before.PlainLyrics) {
			t.Errorf("%s 不该动", k)
		}
	}
	enrichMu.Unlock()
	if len(lyricsFilesOwnedBy("a|另一录音|b")) != 0 || len(lyricsFilesOwnedBy("a|尾奏长|b")) == 0 {
		t.Error("改成纯文本的条目导出过的歌词文件应删掉,别的留着")
	}
	if !migrationDone(migrationLowConfidenceLyrics, migrationLowConfidenceLyricsVersion) {
		t.Error("跑完应记上水位")
	}
	main := readTestdata(t, "main.go")
	step, prev := strings.Index(main, `startupStep("demoteLowConfidenceLyrics", demoteLowConfidenceLyrics)`), strings.Index(main, `startupStep("resetCreditOnlyLyrics"`)
	if step < 0 || prev < 0 || step < prev || step > strings.Index(main, `startupStep("exportLyricsFiles"`) {
		t.Error("main.go 应在 resetCreditOnlyLyrics 之后、exportLyricsFiles 之前跑 demoteLowConfidenceLyrics")
	}
	enrichMu.Lock()
	enrichCache.set("a|新来的|b", entry(1, dec("lrclib", 1, other)))
	enrichMu.Unlock()
	demoteLowConfidenceLyrics()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if enrichCache.at("a|新来的|b").LyricsSource != "lrclib" {
		t.Error("记了水位之后不该再改")
	}
}
