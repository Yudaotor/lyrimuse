package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// 酷我挑选的时长闸跟打分层判「另一次录音」同一把尺子:差超 12%、分母取较长的(真实搜索结果:Foreigner《I Want to Know What
// Love Is》,酷我各条都是 296～305 秒,本地那版 376.853 秒)。
func TestKuwoCandidateScoreDurationGate(t *testing.T) {
	var out struct {
		Abslist []kuwoSearchItem `json:"abslist"`
	}
	if err := json.Unmarshal([]byte(readTestdata(t, "testdata/kuwo/search-foreigner.json")), &out); err != nil {
		t.Fatal(err)
	}
	var item kuwoSearchItem
	for _, it := range out.Abslist {
		if it.MusicRID == "MUSIC_67296360" {
			item = it
		}
	}
	if item.Duration != "304" || item.SongName != "I Want to Know What Love Is" {
		t.Fatalf("用例前提:304 秒、歌名不带版本词的那条: %+v", item)
	}
	const artist, title, album = "Foreigner", "I Want to Know What Love Is", "Baladas en Inglés de los 80"
	for _, c := range []struct {
		name  string
		local float64
		want  bool
	}{
		{"本地长 11.9%", 304 / (1 - 0.119), true},
		{"本地长 12.1%", 304 / (1 - 0.121), false},
		{"本地短 11.9%(分母是酷我那条)", 304 * (1 - 0.119), true},
		{"本地短 12.1%", 304 * (1 - 0.121), false},
		{"本地那版 376.853 秒(差 19.3%)", 376.853, false},
		{"不知道本地时长", 0, true},
	} {
		if got := kuwoCandidateScore(item, artist, title, album, c.local) >= 0; got != c.want {
			t.Errorf("%s(%.3f 秒):过闸=%v,期望 %v", c.name, c.local, got, c.want)
		}
	}
	noDur := item
	noDur.Duration = ""
	if kuwoCandidateScore(noDur, artist, title, album, 376.853) < 0 {
		t.Error("酷我那条不知道时长时不按时长淘汰")
	}
	if ranked := kuwoRankItems(out.Abslist, artist, title, album, 376.853); len(ranked) != 0 {
		t.Errorf("本地 376.853 秒时酷我没有一条够得着: %+v", ranked)
	}
	ranked := kuwoRankItems(out.Abslist, artist, title, album, 304)
	if len(ranked) == 0 || kuwoDurationSecs(ranked[0].Duration) != 304 {
		t.Fatalf("本地 304 秒时应排出 304 秒的那几条: %+v", ranked)
	}
	for _, it := range ranked {
		if kuwoDurationSecs(it.Duration) == 201 {
			t.Errorf("201 秒的健身混音差 34%%,不该进来: %s", it.SongName)
		}
	}
}

// 存量:冠军是酷我、酷我那条自报曲长超出挑选闸的条目清成没解析过(有别家互证的同样清);对得上的、不知道时长的、锁定的、
// 别家的都不动。
func TestResetKuwoDurationMismatchLyrics(t *testing.T) {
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

	lrc := "[00:01.00]a\n[00:02.00]b\n[00:03.00]c"
	// 判决按 local 秒查,冠军 winner 自报 src 秒。
	dec := func(winner string, local, src float64, peers ...string) *lyricsDecision {
		return &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 1, DurationSecs: local, Winner: winner, Applied: true,
			Candidates: []lyricsDecisionCandidate{
				{Source: "kugou", Score: -1, TrackFoundNoLyrics: true, SourceReportedDurationSecs: local},
				{Source: winner, Score: 562, ConsensusPeers: peers, SourceReportedDurationSecs: src},
			}}
	}
	entry := func(source string, d *lyricsDecision) enrichEntry {
		return enrichEntry{Lyrics: bt(lrc), LyricsSource: source, LyricsScore: 562, LyricsDecision: d, LyricsDecisionApplied: d,
			LyricsScoringVersion: lyricsScoringVersion, LyricsSourcesSeen: []string{source}, CoverURL: "https://example.com/c.jpg"}
	}
	off := func() *lyricsDecision { return dec("kuwo", 255.133, 213, "netease", "qq") } // Enjoy the Silence:差 16.5%,八家互证
	manual := entry("kuwo", off())
	manual.ManualLyrics = true
	picked := entry("kuwo", off())
	picked.ManualPickSHA = manualPickFingerprint(lrc)
	chosen := entry("kuwo", off())
	chosen.LyricsSourceChoice = "kuwo"
	inst := entry("kuwo", off())
	inst.Instrumental = true
	// 现在这份歌词是早先那一轮给的(LyricsDecisionApplied),最近一轮按对得上的时长选回了别的:按产生现在这份的那一槽判。
	older := entry("kuwo", off())
	older.LyricsDecision = dec("qq", 255.133, 255)
	// 判决里没记时长,按条目选词时的时长判。
	noDecDur := entry("kuwo", dec("kuwo", 0, 192))
	noDecDur.ResolvedDurationSecs = 225.933
	entries := enrichMapOf(map[string]enrichEntry{
		"a|有互证|b": entry("kuwo", off()), "a|独家|b": entry("kuwo", dec("kuwo", 225.933, 192)), "a|早先那一轮|b": older,
		"a|判决没记时长|b": noDecDur, "a|酷我那条更长|b": entry("kuwo", dec("kuwo", 213, 255.133)), "a|差 11%|b": entry("kuwo", dec("kuwo", 255.133, 227)),
		"a|酷我不知道时长|b": entry("kuwo", dec("kuwo", 255.133, 0)), "a|本地不知道时长|b": entry("kuwo", dec("kuwo", 0, 213)),
		"a|锁定|b": manual, "a|选过这份|b": picked, "a|选定来源|b": chosen, "a|纯音乐|b": inst, "a|校准过|b": entry("kuwo", off()),
		"a|没判决|b": entry("kuwo", nil), "a|冠军是别家|b": entry("kuwo", dec("netease", 255.133, 213)),
		"a|QQ 的差 16%|b": entry("qq", dec("qq", 255.133, 213)),
	})
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	exportLyricsFiles()
	if len(lyricsFilesOwnedBy("a|有互证|b")) == 0 || len(lyricsFilesOwnedBy("a|差 11%|b")) == 0 {
		t.Fatal("用例前提:导出了歌词文件")
	}

	resetKuwoDurationMismatchLyrics()

	enrichMu.Lock()
	wantReset := map[string]bool{"a|有互证|b": true, "a|独家|b": true, "a|早先那一轮|b": true, "a|判决没记时长|b": true, "a|酷我那条更长|b": true}
	for k, before := range entries.all() {
		e := enrichCache.at(k)
		if wantReset[k] {
			if !e.Lyrics.IsZero() || e.LyricsSource != "" || e.LyricsDecision != nil || e.LyricsScoringVersion != 0 {
				t.Errorf("%s 应清成没解析过,得到 source=%q lyrics=%v", k, e.LyricsSource, !e.Lyrics.IsZero())
			}
			if e.CoverURL != before.CoverURL {
				t.Errorf("%s 封面不该动", k)
			}
			continue
		}
		if !e.Lyrics.EqualString(before.Lyrics.String()) || e.LyricsSource != before.LyricsSource {
			t.Errorf("%s 不该动", k)
		}
	}
	enrichMu.Unlock()
	if len(lyricsFilesOwnedBy("a|有互证|b")) != 0 || len(lyricsFilesOwnedBy("a|差 11%|b")) == 0 {
		t.Error("清掉的条目导出过的歌词文件应删掉,别的留着")
	}
	if !migrationDone(migrationKuwoDurationMismatch, migrationKuwoDurationMismatchVersion) {
		t.Error("跑完应记上水位")
	}
	// 接线:启动时紧跟 resetUncorroboratedKuwoLyrics,在导出歌词文件之前(要删它导出过的文件)。
	main := readTestdata(t, "main.go")
	step, prev := strings.Index(main, `startupStep("resetKuwoDurationMismatchLyrics", resetKuwoDurationMismatchLyrics)`), strings.Index(main, `startupStep("resetUncorroboratedKuwoLyrics"`)
	if step < 0 || prev < 0 || step < prev || step > strings.Index(main, `startupStep("exportLyricsFiles"`) {
		t.Error("main.go 应在 resetUncorroboratedKuwoLyrics 之后、exportLyricsFiles 之前跑 resetKuwoDurationMismatchLyrics")
	}

	// 记了水位之后不再跑。
	enrichMu.Lock()
	enrichCache.set("a|新来的|b", entry("kuwo", off()))
	enrichMu.Unlock()
	resetKuwoDurationMismatchLyrics()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if enrichCache.at("a|新来的|b").LyricsSource != "kuwo" {
		t.Error("记了水位之后不该再清")
	}
}
