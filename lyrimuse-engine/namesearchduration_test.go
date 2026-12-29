package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Deezer 名字检索的时长闸跟打分层判「另一次录音」同一把尺子:差超 12%、分母取较长的(真实搜索结果:Foreigner《I Want to Know
// What Love Is》,Deezer 公开搜索 20 条,本地那版 376.853 秒)。
func TestDeezerCandidateScoreDurationGate(t *testing.T) {
	var out struct {
		Data []deezerTrack `json:"data"`
	}
	if err := json.Unmarshal([]byte(readTestdata(t, "testdata/deezer/search-foreigner.json")), &out); err != nil {
		t.Fatal(err)
	}
	var track deezerTrack
	for _, tr := range out.Data {
		if tr.ID == 675818 {
			track = tr
		}
	}
	if track.Duration != 304 || track.Album.Title != "Agent Provocateur" {
		t.Fatalf("用例前提:《Agent Provocateur》里 304 秒那条: %+v", track)
	}
	const artist, title, album = "Foreigner", "I Want to Know What Love Is", "Baladas en Inglés de los 80"
	for _, c := range []struct {
		name  string
		local float64
		want  bool
	}{
		{"本地长 11.9%", 304 / (1 - 0.119), true},
		{"本地长 12.1%", 304 / (1 - 0.121), false},
		{"本地短 11.9%(分母是 Deezer 那条)", 304 * (1 - 0.119), true},
		{"本地短 12.1%", 304 * (1 - 0.121), false},
		{"本地那版 376.853 秒(差 19.3%)", 376.853, false},
		{"不知道本地时长", 0, true},
	} {
		if got := deezerCandidateScore(track, artist, title, album, c.local) >= 0; got != c.want {
			t.Errorf("%s(%.3f 秒):过闸=%v,期望 %v", c.name, c.local, got, c.want)
		}
	}
	noDur := track
	noDur.Duration = 0
	if deezerCandidateScore(noDur, artist, title, album, 376.853) < 0 {
		t.Error("Deezer 那条不知道时长时不按时长淘汰")
	}
	var kept []string
	for _, tr := range out.Data {
		if deezerCandidateScore(tr, artist, title, album, 376.853) >= 0 {
			kept = append(kept, fmt.Sprintf("%s / %s %d", tr.Title, tr.Artist.Name, tr.Duration))
		}
	}
	if len(kept) != 0 {
		t.Errorf("本地 376.853 秒时整页一条都不该过闸(12%% 以内只有 Live 版和 Tina Arena): %q", kept)
	}
}

// Apple Music 名字检索同一道闸(真实搜索结果:Hanne Krogh《Sonjas Sang Til Julestjernen》三个版本 117.3～122.7 秒,本地那版
// 99.2 秒)。
func TestApplemusicCandidateScoreDurationGate(t *testing.T) {
	var out struct {
		Results struct {
			Songs struct {
				Data []applemusicSong `json:"data"`
			} `json:"songs"`
		} `json:"results"`
	}
	if err := json.Unmarshal([]byte(readTestdata(t, "testdata/applemusic/search-hanne-krogh.json")), &out); err != nil {
		t.Fatal(err)
	}
	songs := out.Results.Songs.Data
	var song applemusicSong
	for _, s := range songs {
		if s.ID == "1519792294" {
			song = s
		}
	}
	if song.Attributes.DurationInMillis != 117300 || !song.Attributes.HasLyrics {
		t.Fatalf("用例前提:《Barnas Nasjonalskatt》里 117.3 秒、有词的那条: %+v", song)
	}
	const artist, title, album = "Hanne Krogh", "Sonjas Sang Til Julestjernen", "Tidenes Beste Julebarneplate 2"
	for _, c := range []struct {
		name  string
		local float64
		want  bool
	}{
		{"本地长 11.9%", 117.3 / (1 - 0.119), true},
		{"本地长 12.1%", 117.3 / (1 - 0.121), false},
		{"本地短 11.9%(分母是 Apple 那条)", 117.3 * (1 - 0.119), true},
		{"本地短 12.1%", 117.3 * (1 - 0.121), false},
		{"本地那版 99.2 秒(差 15.4%)", 99.2, false},
		{"不知道本地时长", 0, true},
	} {
		if got := applemusicCandidateScore(song, artist, title, album, c.local) >= 0; got != c.want {
			t.Errorf("%s(%.3f 秒):过闸=%v,期望 %v", c.name, c.local, got, c.want)
		}
	}
	if ranked := applemusicRankCandidates(songs, artist, title, album, 99.2); len(ranked) != 0 {
		t.Errorf("本地 99.2 秒时三个版本都差超 12%%,一条都不该留: %+v", ranked)
	}
	if ranked := applemusicRankCandidates(songs, artist, title, album, 120.333); len(ranked) != 3 {
		t.Errorf("本地 120.333 秒时三个版本都在 12%% 以内: 留下 %d 条", len(ranked))
	}
}

// 本地时长说不准是哪一版的条目存量迁移不看。
func TestDurationMismatchLocalUnsure(t *testing.T) {
	for _, c := range []struct {
		key  string
		want bool
	}{
		{"aespa|aespa 에스파 'Supernova' MV|Supernova - Single", true},
		{"aespa|aespa 에스파 'Supernova' Official Audio|Supernova - Single", false},
		{"ILLIT|Magnetic|", true},
		{"陳綺貞|小步舞曲~dur2|吉他手", true},
		{"Foreigner|I Want to Know What Love Is|Baladas en Inglés de los 80", false},
		{"Yiruma|在你身上流动的河|初恋", false},
	} {
		if got := durationMismatchLocalUnsure(c.key); got != c.want {
			t.Errorf("%s:说不准=%v,期望 %v", c.key, got, c.want)
		}
	}
}

// 存量:冠军是 Deezer / Apple Music、那条自报曲长超出名字检索挑选闸、正文不反驳的条目清成没解析过;源报的时长跟它自己的
// 正文对不上的、源那条更长而本地放得下整份词的、本地时长说不准的、对得上的、锁定的、别家的都不动。数字取自调研时的真实条目。
func TestResetNameSearchDurationMismatchLyrics(t *testing.T) {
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
	const pinnedKey = "Foreigner|校准过|Agent Provocateur"
	if err := os.WriteFile(lyricsPinsPath, []byte(`{"version":1,"pins":{"`+pinnedKey+`":1787650854}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	lyricsPins, lyricsPinsRead = nil, false

	// 正文末句落在 last 秒。
	lrc := func(last float64) string {
		return fmt.Sprintf("[00:10.00]a\n[00:20.00]b\n[%02d:%05.2f]c", int(last)/60, last-float64(int(last)/60*60))
	}
	dec := func(winner string, local, src float64, peers ...string) *lyricsDecision {
		return &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 1, DurationSecs: local, Winner: winner, Applied: true,
			Candidates: []lyricsDecisionCandidate{
				{Source: "lrclib", Score: 570, SourceReportedDurationSecs: local},
				{Source: winner, Score: 577, ConsensusPeers: peers, SourceReportedDurationSecs: src},
			}}
	}
	entry := func(source string, d *lyricsDecision, last float64) enrichEntry {
		return enrichEntry{Lyrics: bt(lrc(last)), LyricsSource: source, LyricsScore: 577, LyricsDecision: d, LyricsDecisionApplied: d,
			LyricsScoringVersion: lyricsScoringVersion, LyricsSourcesSeen: []string{source}, CoverURL: "https://example.com/c.jpg"}
	}
	foreigner := func() enrichEntry { return entry("deezer", dec("deezer", 376.853, 304, "lrclib", "soda"), 288) }
	manual := foreigner()
	manual.ManualLyrics = true
	chosen := foreigner()
	chosen.LyricsSourceChoice = "deezer"
	inst := foreigner()
	inst.Instrumental = true
	noDecDur := entry("deezer", dec("deezer", 0, 304), 288)
	noDecDur.ResolvedDurationSecs = 376.853
	entries := enrichMapOf(map[string]enrichEntry{
		// 源那条短:Foreigner(Deezer 304 / 本地 376.853,有互证)、Marracash(Apple 60.2 / 77.875)。
		"Foreigner|I Want to Know What Love Is|Baladas en Inglés de los 80": foreigner(),
		"Marracash|INTRO (Live)|NOI, LORO, GLI ALTRI (Deluxe)":              entry("applemusic", dec("applemusic", 77.875, 60.2), 44.8),
		"Foreigner|判决没记时长|Agent Provocateur":                                noDecDur,
		// 源那条长、正文越过本地曲尾:Yiruma 钢琴曲配了演唱版的词。
		"Yiruma|在你身上流动的河|初恋": entry("applemusic", dec("applemusic", 188.8, 220.547), 193.1),
		// 正文末句晚于源自报的曲长:源报错了时长(Niklas Strömstedt,Apple 报 189.6,词唱到 218.4)。
		"Niklas Strömstedt|Vart Du Än Går|Oslagbara 1989-99": entry("applemusic", dec("applemusic", 238.973, 189.6), 218.4),
		// 源那条长、本地放得下整份词(Fito Olivares,Apple 报 187.1,词唱到 147.6,本地 151)。
		"Fito Olivares y La Pura Sabrosura|La Negra Catalina|30 Exitos Inolvidables": entry("applemusic", dec("applemusic", 151, 187.091), 147.6),
		// 本地时长说不准是哪一版。
		"DAYOUNG|DAYOUNG X JAY PARK 'FLIRTY' Official MV|FLIRTY - Single": entry("applemusic", dec("applemusic", 162, 135), 130.6),
		"ILLIT|Magnetic|":                entry("applemusic", dec("applemusic", 189, 160.7), 156.3),
		"陳綺貞|小步舞曲~dur2|吉他手":              entry("applemusic", dec("applemusic", 216.607, 259.7), 260),
		"Foreigner|差 11%|b":              entry("deezer", dec("deezer", 341.6, 304), 288),
		"Foreigner|Deezer 不知道时长|b":       entry("deezer", dec("deezer", 376.853, 0), 288),
		"Foreigner|本地不知道时长|b":            entry("deezer", dec("deezer", 0, 304), 288),
		"Foreigner|锁定|b":                 manual,
		"Foreigner|选定来源|b":               chosen,
		"Foreigner|纯音乐|b":                inst,
		pinnedKey:                        foreigner(),
		"Foreigner|没判决|b":                entry("deezer", nil, 288),
		"Foreigner|冠军是另一家 Apple Music|b": entry("deezer", dec("applemusic", 376.853, 304.787), 288),
		"Foreigner|冠军是别家|b":              entry("deezer", dec("lrclib", 376.853, 304), 288),
		"Foreigner|酷我不归这道迁移管|b":          entry("kuwo", dec("kuwo", 376.853, 304), 288),
		"Foreigner|正文没有时间戳|b":            {Lyrics: bt("a\nb\nc"), LyricsSource: "deezer", LyricsDecision: dec("deezer", 376.853, 304), LyricsDecisionApplied: dec("deezer", 376.853, 304)},
	})
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	exportLyricsFiles()
	const foreignerKey = "Foreigner|I Want to Know What Love Is|Baladas en Inglés de los 80"
	const fitoKey = "Fito Olivares y La Pura Sabrosura|La Negra Catalina|30 Exitos Inolvidables"
	if len(lyricsFilesOwnedBy(foreignerKey)) == 0 || len(lyricsFilesOwnedBy(fitoKey)) == 0 {
		t.Fatal("用例前提:导出了歌词文件")
	}

	resetNameSearchDurationMismatchLyrics()

	wantReset := map[string]bool{foreignerKey: true, "Marracash|INTRO (Live)|NOI, LORO, GLI ALTRI (Deluxe)": true,
		"Foreigner|判决没记时长|Agent Provocateur": true, "Yiruma|在你身上流动的河|初恋": true}
	enrichMu.Lock()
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
	if len(lyricsFilesOwnedBy(foreignerKey)) != 0 || len(lyricsFilesOwnedBy(fitoKey)) == 0 {
		t.Error("清掉的条目导出过的歌词文件应删掉,别的留着")
	}
	if !migrationDone(migrationNameSearchDurationMismatch, migrationNameSearchDurationMismatchVersion) {
		t.Error("跑完应记上水位")
	}
	// 接线:启动时紧跟 demoteLowConfidenceLyrics,在导出歌词文件之前(要删它导出过的文件)。
	main := readTestdata(t, "main.go")
	step := strings.Index(main, `startupStep("resetNameSearchDurationMismatchLyrics", resetNameSearchDurationMismatchLyrics)`)
	prev := strings.Index(main, `startupStep("demoteLowConfidenceLyrics"`)
	if step < 0 || prev < 0 || step < prev || step > strings.Index(main, `startupStep("exportLyricsFiles"`) {
		t.Error("main.go 应在 demoteLowConfidenceLyrics 之后、exportLyricsFiles 之前跑 resetNameSearchDurationMismatchLyrics")
	}

	// 记了水位之后不再跑。
	enrichMu.Lock()
	enrichCache.set("Foreigner|新来的|b", foreigner())
	enrichMu.Unlock()
	resetNameSearchDurationMismatchLyrics()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if enrichCache.at("Foreigner|新来的|b").LyricsSource != "deezer" {
		t.Error("记了水位之后不该再清")
	}
}
