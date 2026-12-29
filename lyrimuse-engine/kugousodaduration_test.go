package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// 酷狗挑选的时长闸跟打分层判「另一次录音」同一把尺子:差超 12%、分母取较长的,对不上的不收,前几条、后备池里一条对得上的都
// 没有时也不拿它兜底(真实搜索结果:Bad Bunny & Mora《Una Vez》,两条 232 秒)。
func TestKugouPickDurationGate(t *testing.T) {
	_, songs := kgTestdataSearch(t, "search-unavez.json")
	const artist, title, album = "Bad Bunny & Mora", "Una Vez", "YHLQMDLG"
	for _, c := range []struct {
		name  string
		local float64
		want  bool
	}{
		{"本地长 11.9%", 232 / (1 - 0.119), true},
		{"本地长 12.1%", 232 / (1 - 0.121), false},
		{"本地短 11.9%(分母是酷狗那条)", 232 * (1 - 0.119), true},
		{"本地短 12.1%", 232 * (1 - 0.121), false},
		{"不知道本地时长", 0, true},
	} {
		if got := pickKugouSearchCandidate(kgPrimary(songs), artist, title, album, c.local) != nil; got != c.want {
			t.Errorf("%s(%.3f 秒):主路挑中=%v,期望 %v", c.name, c.local, got, c.want)
		}
		if got := kugouFallbackSong(songs, artist, title, album, c.local) != nil; got != c.want {
			t.Errorf("%s(%.3f 秒):后备池挑中=%v,期望 %v", c.name, c.local, got, c.want)
		}
	}
	noDur := songs[1]
	noDur.Duration = 0
	if ok, _ := kugouOriginalGate(&noDur, artist, title, album, 300); !ok {
		t.Error("酷狗那条不知道时长时不按时长淘汰")
	}
}

// 整条路:前几条和后备池一条对得上的都没有时不挑,不按 hash 取任何一条的词;对得上的照常取到。
func TestResolveKugouLyricNoPickWhenNoneFits(t *testing.T) {
	calls := kgUnaVezFake(t, false)
	if r := resolveKugouLyric(qqRoundCtx(), "Bad Bunny & Mora", "Una Vez", "YHLQMDLG", 232/(1-0.121)); r.lrc != "" {
		t.Errorf("时长差 12.1%% 不该有词: %+v", r)
	}
	for _, c := range *calls {
		if strings.Contains(c, "kugou.com/search 5b31") || strings.Contains(c, "kugou.com/search 1db7") || strings.Contains(c, "kugou.com/search 4d4d") {
			t.Fatalf("没挑中曲目就不该按 hash 查歌词库: %v", *calls)
		}
	}
	kgUnaVezFake(t, false)
	if r := resolveKugouLyric(qqRoundCtx(), "Bad Bunny & Mora", "Una Vez", "YHLQMDLG", 232/(1-0.119)); r.lrc == "" {
		t.Error("时长差 11.9% 应照常取到词")
	}
}

// 汽水搜索的时长闸同一把尺子(真实搜索结果:方大同《Sorry》222.653 秒);Kabza De Small《Siyabonga》(汽水 298.667 / 本地
// 361.062,差 17.3%)过不了。
func TestSodaCandidateScoreDurationGate(t *testing.T) {
	item := sodaTestSearchItems()[0]
	const artist, title, album = "方大同", "Sorry", "未来"
	for _, c := range []struct {
		name  string
		local float64
		want  bool
	}{
		{"本地长 11.9%", 222.653 / (1 - 0.119), true},
		{"本地长 12.1%", 222.653 / (1 - 0.121), false},
		{"本地短 11.9%(分母是汽水那条)", 222.653 * (1 - 0.119), true},
		{"本地短 12.1%", 222.653 * (1 - 0.121), false},
		{"不知道本地时长", 0, true},
	} {
		if got := sodaCandidateScore(item, artist, title, album, c.local) >= 0; got != c.want {
			t.Errorf("%s(%.3f 秒):过闸=%v,期望 %v", c.name, c.local, got, c.want)
		}
	}
	noDur := item
	noDur.Duration = 0
	if sodaCandidateScore(noDur, artist, title, album, 300) < 0 {
		t.Error("汽水那条不知道时长时不按时长淘汰")
	}
	kabza := sodaSearchItem{ID: "1", Name: "Siyabonga (feat. Nontokozo Mkhize & Mthunzi)", Artist: "Kabza De Small",
		Album: "Bab'Motha", Duration: 298.667}
	if s := sodaCandidateScore(kabza, "Kabza De Small", "Siyabonga (feat. Nontokozo Mkhize & Mthunzi)", "Bab'Motha", 361.062); s != -1 {
		t.Errorf("差 17.3%% 应淘汰, got %d", s)
	}
	if s := sodaCandidateScore(kabza, "Kabza De Small", "Siyabonga (feat. Nontokozo Mkhize & Mthunzi)", "Bab'Motha", 300); s < 0 {
		t.Error("用例前提:时长对得上时身份闸放行")
	}
}

// 存量:冠军是酷狗 / 汽水、那条自报曲长超出搜索挑选闸、正文不反驳的条目清成没解析过;本地时长是源自报两倍以上的(读错了)、
// 决策 446 那几条判据不成立的、本地时长说不准的、锁定的、别家的都不动。数字取自调研时的真实条目。
func TestResetKugouSodaDurationMismatchLyrics(t *testing.T) {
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

	lrc := func(last float64) string {
		return fmt.Sprintf("[00:10.00]a\n[00:20.00]b\n[%02d:%05.2f]c", int(last)/60, last-float64(int(last)/60*60))
	}
	dec := func(winner string, local, src float64) *lyricsDecision {
		return &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 1, DurationSecs: local, Winner: winner, Applied: true,
			Candidates: []lyricsDecisionCandidate{
				{Source: "lrclib", Score: 569, SourceReportedDurationSecs: local},
				{Source: winner, Score: 594, ConsensusPeers: []string{"lrclib"}, SourceReportedDurationSecs: src},
			}}
	}
	entry := func(source string, local, src, last float64) enrichEntry {
		d := dec(source, local, src)
		return enrichEntry{Lyrics: bt(lrc(last)), LyricsSource: source, LyricsScore: 594, LyricsDecision: d, LyricsDecisionApplied: d,
			LyricsScoringVersion: lyricsScoringVersion, LyricsSourcesSeen: []string{source}, CoverURL: "https://example.com/c.jpg"}
	}
	foreigner := func() enrichEntry { return entry("kugou", 376.853, 305, 294.98) }
	manual := foreigner()
	manual.ManualLyrics = true
	const foreignerKey = "Foreigner|I Want to Know What Love Is|Baladas en Inglés de los 80"
	const clairoKey = "Clairo|Juna|Charm"
	entries := enrichMapOf(map[string]enrichEntry{
		foreignerKey: foreigner(),
		"Caiiro & Salif Keïta|Madan|Madan - Single":                             entry("kugou", 224.812, 175, 170.37),
		"Prince|Prince & The Band (Vault Raw 2)|Calabama":                       entry("kugou", 431.693, 268, 226.2),
		"王力宏|Intro|心中的日月":                                                       entry("kugou", 52.133, 31, 30.94),
		"羊音乐|弥渡山歌 (PHONK)-Ultra Slowed|弥渡冯克":                                    entry("kugou", 169.705, 120, 104.09),
		"Kabza De Small|Siyabonga (feat. Nontokozo Mkhize & Mthunzi)|Bab'Motha": entry("soda", 361.062, 298.667, 226.43),
		"Trine Therkelsen|Kære Linedanser|Drømmenes Land 2":                     entry("soda", 271.052, 231.727, 218.12),
		"Lyrimuse测试|本地 1.99 倍|b":                                                entry("kugou", 199, 100, 90),
		// 本地时长读错了(各家都报 195 秒)。
		clairoKey:             entry("kugou", 3390.122, 195, 132.09),
		"Lyrimuse测试|本地 2 倍|b": entry("kugou", 200, 100, 90),
		// 源那条更长、本地放得下整份词;正文末句晚于源自报的曲长。
		"Arif Murakami|Flexnes|Kom Så Tok Færdiih": entry("soda", 354.773, 443.082, 297.78),
		"Favor & 泡芙芙Scarlett|芦苇飞|芦苇飞":              entry("kugou", 149.536, 175, 144.87),
		"Lyrimuse测试|源报错时长|b":                       entry("kugou", 376.853, 305, 330),
		// 本地时长说不准是哪一版。
		"BTS|SWIM|": entry("kugou", 245, 159, 156.43),
		"周杰伦|蒲公英的约定~dur2|我很忙":        entry("kugou", 299.333, 247, 217.58),
		"YUZU|ゆず「栄光の架橋」Music Video|": entry("kugou", 324, 167, 160),
		"Foreigner|差 11%|b":          entry("kugou", 342.6, 305, 294.98),
		"Foreigner|汽水不知道时长|b":        entry("soda", 376.853, 0, 294.98),
		"Foreigner|锁定|b":             manual,
		pinnedKey:                    foreigner(),
		"Foreigner|冠军是别家|b":          {Lyrics: bt(lrc(294.98)), LyricsSource: "kugou", LyricsDecision: dec("lrclib", 376.853, 305), LyricsDecisionApplied: dec("lrclib", 376.853, 305)},
		"Foreigner|Deezer 归决策 446|b": entry("deezer", 376.853, 304, 294.98),
		"Foreigner|网易云不收|b":          entry("netease", 376.853, 298.3, 294.98),
		"Foreigner|QQ 不归这道迁移管|b":     entry("qq", 376.853, 300, 294.98),
	})
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	exportLyricsFiles()
	if len(lyricsFilesOwnedBy(foreignerKey)) == 0 || len(lyricsFilesOwnedBy(clairoKey)) == 0 {
		t.Fatal("用例前提:导出了歌词文件")
	}

	resetKugouSodaDurationMismatchLyrics()

	wantReset := map[string]bool{foreignerKey: true, "Caiiro & Salif Keïta|Madan|Madan - Single": true,
		"Prince|Prince & The Band (Vault Raw 2)|Calabama": true, "王力宏|Intro|心中的日月": true, "羊音乐|弥渡山歌 (PHONK)-Ultra Slowed|弥渡冯克": true,
		"Kabza De Small|Siyabonga (feat. Nontokozo Mkhize & Mthunzi)|Bab'Motha": true, "Trine Therkelsen|Kære Linedanser|Drømmenes Land 2": true,
		"Lyrimuse测试|本地 1.99 倍|b": true}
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
	if len(lyricsFilesOwnedBy(foreignerKey)) != 0 || len(lyricsFilesOwnedBy(clairoKey)) == 0 {
		t.Error("清掉的条目导出过的歌词文件应删掉,别的留着")
	}
	if !migrationDone(migrationKugouSodaDurationMismatch, migrationKugouSodaDurationMismatchVersion) {
		t.Error("跑完应记上水位")
	}
	main := readTestdata(t, "main.go")
	step := strings.Index(main, `startupStep("resetKugouSodaDurationMismatchLyrics", resetKugouSodaDurationMismatchLyrics)`)
	prev := strings.Index(main, `startupStep("resetNameSearchDurationMismatchLyrics"`)
	if step < 0 || prev < 0 || step < prev || step > strings.Index(main, `startupStep("exportLyricsFiles"`) {
		t.Error("main.go 应在 resetNameSearchDurationMismatchLyrics 之后、exportLyricsFiles 之前跑 resetKugouSodaDurationMismatchLyrics")
	}

	enrichMu.Lock()
	enrichCache.set("Foreigner|新来的|b", foreigner())
	enrichMu.Unlock()
	resetKugouSodaDurationMismatchLyrics()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if enrichCache.at("Foreigner|新来的|b").LyricsSource != "kugou" {
		t.Error("记了水位之后不该再清")
	}
}
