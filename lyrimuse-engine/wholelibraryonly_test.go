package main

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"
)

// 用户拿文本编辑器改了 lyrics/ 里的文件(不带手改标记):启动导入后迁移补扫这几条,「冠军整类重选」那几道(决策 430 / 438 /
// 441 / 442 / 443 / 446 和身份对不上那道)不再判一次、不清掉用户改过的那份、不删文件,只把水位记回去;同一批条目全库那一遍照样清。
func TestWholeLibraryOnlyMigrationsKeepHandEditedLyricsFiles(t *testing.T) {
	dir := withLyricsFileStateEnv(t)
	withTempMigrationState(t)
	statePath := migrationStatePath
	saveEnrichLoadFlags(t)
	enrichSaveMu.Lock()
	savedCRCs, savedCRCDir := enrichBodyCRCs, enrichBodyCRCsDir
	enrichSaveMu.Unlock()
	t.Cleanup(func() {
		enrichSaveMu.Lock()
		enrichBodyCRCs, enrichBodyCRCsDir = savedCRCs, savedCRCDir
		enrichSaveMu.Unlock()
	})
	savedPins := lyricsPinsPath
	lyricsPinsPath = filepath.Join(t.TempDir(), "pins.json")
	t.Cleanup(func() {
		lyricsPinsPath = savedPins
		lyricsPins, lyricsPinsRead = nil, false
	})
	lyricsPins, lyricsPinsRead = nil, false
	t.Setenv("LYRIMUSE_CACHE_DIR", t.TempDir())

	dec := func(winner string, score int, local, src float64, terms []scoreTerm, peers ...string) *lyricsDecision {
		return &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 1, DurationSecs: local, Winner: winner, Applied: true,
			Candidates: []lyricsDecisionCandidate{{Source: winner, Score: score, ScoreTerms: terms, ConsensusPeers: peers, SourceReportedDurationSecs: src}}}
	}
	renamed := dec("netease", 300, 200, 200, nil)
	renamed.RetryMethod, renamed.CorrectedTitle = lyricQueryReasonTitleSearch, "Another Thing"
	entry := func(source, body string, score int, d *lyricsDecision) enrichEntry {
		return enrichEntry{Lyrics: bt(body), LyricsSource: source, LyricsScore: score, LyricsDecision: d, LyricsDecisionApplied: d,
			LyricsScoringVersion: lyricsScoringVersion, LyricsSourcesSeen: []string{source}}
	}
	const sung = "[00:01.00]原来这一句\n[00:02.00]第二句\n[00:03.00]第三句"
	// 每条只撞一道迁移;改文件时把「原来」换成「改过」,撞的判据不变。
	entries := enrichMapOf(map[string]enrichEntry{
		"Lyrimuse测试|机器转写|测试专辑": entry("qq", "[00:00.50]本歌词由AI语音识别生成\n"+sung, 300, dec("qq", 300, 200, 200, nil)),
		"Lyrimuse测试|酷我独家|测试专辑": entry("kuwo", sung, 300, dec("kuwo", 300, 200, 200, nil)),
		"Lyrimuse测试|酷我时长|测试专辑": entry("kuwo", sung, 300, dec("kuwo", 300, 255.133, 213, nil, "netease")),
		"Lyrimuse测试|只有署名|测试专辑": entry("netease", "[00:01.00]作词：原来\n[00:02.00]作曲：乙\n[00:03.00]编曲：丙", 300,
			dec("netease", 300, 200, 200, nil, "qq")),
		"Lyrimuse测试|底分另一版|测试专辑": entry("lrclib", sung, lyricScoreFloor, dec("lrclib", lyricScoreFloor, 200, 200,
			[]scoreTerm{{Kind: scoreTermVersionTags, Points: -300}}, "qq")),
		"Lyrimuse测试|名字检索时长|测试专辑":        entry("deezer", sung, 300, dec("deezer", 300, 376.853, 304, nil, "lrclib")),
		"Lyrimuse测试|酷狗汽水时长|测试专辑":        entry("kugou", sung, 300, dec("kugou", 300, 376.853, 305, nil, "lrclib")),
		"Lyrimuse测试|Original Song|测试专辑": entry("netease", sung, 300, renamed),
	})
	withEnrichCache(t, entries)
	for _, name := range []struct {
		n string
		v int
	}{
		{migrationMachineGeneratedLyrics, migrationMachineGeneratedLyricsVersion},
		{migrationKuwoUncorroboratedLyrics, migrationKuwoUncorroboratedLyricsVersion},
		{migrationKuwoDurationMismatch, migrationKuwoDurationMismatchVersion},
		{migrationCreditOnlyLyrics, migrationCreditOnlyLyricsVersion},
		{migrationLowConfidenceLyrics, migrationLowConfidenceLyricsVersion},
		{migrationNameSearchDurationMismatch, migrationNameSearchDurationMismatchVersion},
		{migrationKugouSodaDurationMismatch, migrationKugouSodaDurationMismatchVersion},
		{migrationContradictedIdentity, migrationContradictedIdentityVersion},
	} {
		markMigrationDone(name.n, name.v)
	}
	exportLyricsFiles()
	resetLyricsFileStateForTest()

	edited := map[string]string{}
	future := time.Now().Add(time.Minute)
	for k := range entries.keys() {
		path := filepath.Join(dir, sanitizeLyricsFilename(k)+".lrc")
		orig := string(mustRead(t, path))
		if !strings.Contains(orig, "原来") {
			t.Fatalf("用例前提:%s 导出的文件里有「原来」: %q", k, orig)
		}
		edited[k] = strings.Replace(orig, "原来", "改过", 1)
		if err := os.WriteFile(path, []byte(edited[k]), 0o644); err != nil {
			t.Fatal(err)
		}
		_ = os.Chtimes(path, future, future)
	}

	keys := importLyricsFromFilesForRecheck()
	if len(keys) != entries.size() {
		t.Fatalf("用例前提:改过的 %d 条都交给补扫,得到 %q", entries.size(), keys)
	}
	recheckMigrationsFor(keys, "test")
	runWholeLibraryOnlyMigrations := func() {
		resetMachineGeneratedLyrics()
		resetUncorroboratedKuwoLyrics()
		resetKuwoDurationMismatchLyrics()
		resetCreditOnlyLyrics()
		demoteLowConfidenceLyrics()
		resetNameSearchDurationMismatchLyrics()
		resetKugouSodaDurationMismatchLyrics()
		resetContradictedIdentityLyrics()
	}
	runWholeLibraryOnlyMigrations()

	for k, before := range entries.all() {
		enrichMu.Lock()
		e := enrichCache.at(k)
		enrichMu.Unlock()
		if e.LyricsSource != before.LyricsSource || !strings.Contains(e.Lyrics.String(), "改过") {
			t.Errorf("%s:用户改过的那份不该被清,得到 source=%q lyrics=%q", k, e.LyricsSource, e.Lyrics.String())
		}
		got, err := os.ReadFile(filepath.Join(dir, sanitizeLyricsFilename(k)+".lrc"))
		if err != nil || string(got) != edited[k] {
			t.Errorf("%s:用户改过的文件不该被删或改写: %v", k, err)
		}
	}
	disk := readMigrationStateForTest(t, statePath)
	for _, n := range []string{migrationMachineGeneratedLyrics, migrationKuwoUncorroboratedLyrics, migrationKuwoDurationMismatch,
		migrationCreditOnlyLyrics, migrationLowConfidenceLyrics, migrationNameSearchDurationMismatch, migrationKugouSodaDurationMismatch,
		migrationContradictedIdentity} {
		if disk[n] == 0 {
			t.Errorf("%s 补扫时没扫,水位也要写回磁盘(不然下次启动全库重跑、照样清掉): %v", n, disk)
		}
	}

	// 同一批条目在全库那一遍里照样清:用例里的每一条确实撞上了各自那道迁移。
	invalidateMigrationState("test")
	runWholeLibraryOnlyMigrations()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	for k := range entries.keys() {
		if e := enrichCache.at(k); e.LyricsSource != "" {
			t.Errorf("%s:全库那一遍应清掉,来源还是 %q", k, e.LyricsSource)
		}
	}
}

// 清掉现在这份歌词的启动迁移(resetWinnersWhere / resetUncorroboratedWinners / resetRemovedSourceLyrics)都只在全库那一遍里
// 跑。下架源那一道例外:导入进来、文件头还写着下架源的就是要连文件一起清的那一类(main.go 那一步的注释)。
func TestLyricsResettingMigrationsRunOnWholeLibraryOnly(t *testing.T) {
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	resets := regexp.MustCompile(`\b(resetWinnersWhere|resetUncorroboratedWinners)\(list|resetRemovedSourceLyrics\(&e\)`)
	found := 0
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") || f == "retiredsource.go" {
			continue
		}
		src := string(mustRead(t, f))
		scopes := strings.Count(src, "migrationScopeOf(")
		if scopes == 0 || !resets.MatchString(src) {
			continue
		}
		found++
		if whole := strings.Count(src, ").wholeLibraryOnly()"); whole != scopes {
			t.Errorf("%s 清掉现在这份歌词,migrationScopeOf %d 处里只有 %d 处接了 wholeLibraryOnly", f, scopes, whole)
		}
	}
	if found < 5 {
		t.Fatalf("清歌词的迁移只找到 %d 个文件,这条检查本身失效了", found)
	}
}
