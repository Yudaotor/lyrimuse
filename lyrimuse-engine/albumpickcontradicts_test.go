package main

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

// 拉丁字母对西里尔 / 希腊字母的两个曲名按辅音骨架比读音:转写不判,读音对不上的判。曲名对取自真实条目(Robi《PANICA》被歌手泛搜
// 改写成《Рано призори》、Kairat Nurtas 那条候选是 Argonya 的另一首;其余是正常的转写)。
func TestTitleSearchContradictsCrossScript(t *testing.T) {
	for _, c := range []struct {
		title, album, found string
		want                bool
	}{
		{"PANICA", "COLDMODE", "Рано призори", true},
		{"Сен менің адамымсың (From Брат Или Брак 3)", "", "Kirmei Qalama", true},
		{"Σ' αγαπώ", "", "Panica", true},
		{"Грустный дэнс", "7 (Part 1)", "Grustnyj dens", false},
		{"Девочка танцуй", "7 (Part 2)", "Devochka tancuj", false},
		{"Медина", "E.G.O.", "Medina", false},
		{"Боже, как завидую", "", "Bozhe, kak zaviduyu", false},
		{"Любовь после тебя", "Миллениум Х", "Lyubov posle tebya", false},
		{"На сиреневой луне (Леонид Агутин Cover)", "", "Na sirenevoi lune (Leonid Agutin Сover)", false},
		{"Гармония", "", "Garmoniia", false},
		{"Σ' αγαπώ", "", "S'agapo", false},
		{"Ya", "", "Я", false},
		{"Aya", "", "Ты", false},                          // 一边骨架是空的,不判
		{"Σ' αγαπώ Москва", "", "Panica", false},          // 一边混着两种非拉丁文字,不判                            // 骨架是空的,不判
		{"PANICA", "Рано призори", "Рано призори", false}, // 专辑名就是这首
	} {
		if got := titleSearchContradicts(c.title, c.album, c.found); got != c.want {
			t.Errorf("titleSearchContradicts(%q, %q, %q) = %v, want %v", c.title, c.album, c.found, got, c.want)
		}
	}
}

// 专辑钉着的几路:本地曲名就是专辑名时不判(Prince《20Ten》实际是专辑里的《Laydown》),别的照 titleSearchContradicts。
func TestAlbumPickTitleContradicts(t *testing.T) {
	for _, c := range []struct {
		title, album, found string
		want                bool
	}{
		{"Алматым", "Асылым", "Жалаң Аяқ Қыз", true},
		{"Gheyabo Fara'", "Habeitek", "Salam Kebeer", true},
		{"20Ten", "20Ten", "Laydown", false},
		{"20Ten (Hidden Track)", "20Ten", "Laydown", false},
		{"Starbucks", "Starbucks - Single", "Coffee", false},
		{"Suddenly", "Miss Me?", "갑자기", false},
	} {
		if got := albumPickTitleContradicts(c.title, c.album, c.found); got != c.want {
			t.Errorf("albumPickTitleContradicts(%q, %q, %q) = %v, want %v", c.title, c.album, c.found, got, c.want)
		}
	}
	if !titleSearchContradicts("20Ten", "20Ten", "Laydown") {
		t.Error("歌手泛搜那一路不豁免曲名就是专辑名的")
	}
	savedAlbum, savedSearch, savedAliases := titleReverseAlbumSearch, titleReverseArtistSearch, titleReverseAliases
	t.Cleanup(func() {
		titleReverseAlbumSearch, titleReverseArtistSearch, titleReverseAliases = savedAlbum, savedSearch, savedAliases
	})
	titleReverseAliases = func(context.Context, string) []string { return nil }
	titleReverseArtistSearch = func(context.Context, string, string, float64) (string, float64, bool) { return "", 0, false }
	titleReverseAlbumSearch = func(context.Context, string, string, string, float64) (string, float64, bool, bool) {
		return "Laydown", 0.4, false, true
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if got, method, _ := titleReverseLookup(ctx, "Prince", "20Ten", "20Ten", 186, nil, "", false); got != "Laydown" || method != lyricQueryReasonTitleAlbum {
		t.Errorf("同专辑曲目表只凭时长挑出、本地曲名就是专辑名:应照用,得到 %q (%s)", got, method)
	}
}

// QQ 后备闸 ③、酷狗后备闸 ④ 只凭专辑和时长挑:同一张专辑里另一首时长只差零点几秒的歌不收(Aikyn Tolepbergen《Алматым》224.853 秒,
// QQ / 酷狗交的是同专辑《Жалаң Аяқ Қыз》225 秒),本地曲名就是专辑名的照收,换了文字的原名照收。
func TestAlbumDurationGatesRejectOtherSongOnSameAlbum(t *testing.T) {
	const alias = "Айқын Толепберген"
	for _, c := range []struct {
		artist, title, album string
		dur                  float64
		name, singer, alb    string
		interval             float64
		want                 bool
	}{
		{alias, "Алматым", "Асылым", 224.853, "Жалаң Аяқ Қыз", alias, "Асылым", 225, false},
		{"Prince", "20Ten", "20Ten", 186, "Laydown", "Prince", "20Ten", 186, true},
		{"I.O.I", "Suddenly", "Miss Me?", 211, "갑자기", "I.O.I", "Miss Me?", 211, true},
	} {
		qq := qqAlbumDurationCandidates([]qqSearchItem{{Mid: "m1", Name: c.name, Singer: c.singer, Album: c.alb, Interval: c.interval}},
			c.artist, c.title, c.album, c.dur)
		if got := len(qq) == 1; got != c.want {
			t.Errorf("QQ ③ %q -> %q:收 = %v, want %v", c.title, c.name, got, c.want)
		}
		kg := kugouAlbumDurationSong([]kugouSong{{Hash: "h1", SongName: c.name, SingerName: c.singer, AlbumName: c.alb, Duration: c.interval}},
			c.artist, c.title, c.album, c.dur)
		if got := kg != nil; got != c.want {
			t.Errorf("酷狗 ④ %q -> %q:收 = %v, want %v", c.title, c.name, got, c.want)
		}
	}
	// 唯一性照旧按改之前的口径数:明摆着两首的那条也占一个名额,不因为它被拒就让另一条变成唯一。
	two := []qqSearchItem{
		{Mid: "m1", Name: "Жалаң Аяқ Қыз", Singer: alias, Album: "Асылым", Interval: 225},
		{Mid: "m2", Name: "Almatym", Singer: alias, Album: "Асылым", Interval: 224.5},
	}
	if got := qqAlbumDurationCandidates(two, alias, "Алматым", "Асылым", 224.853); len(got) != 0 {
		t.Errorf("两条都对得上专辑和时长时照旧不收,得到 %v", got)
	}
}

// 单曲专辑名的标记除了「 - Single」「 - EP」还认结尾只写着 Single / EP 的括号;录音三角那道附加的歌手包含闸据此生效
// (酷狗把乐队 A 的《Starbucks》挂在专辑「Starbucks(Single)」下,本地是 Feloni19 & DJ Mac 的单曲)。
func TestTriangleGuardSeesBracketedSingleMarker(t *testing.T) {
	for in, want := range map[string]string{
		"Starbucks(Single)":                         "Starbucks",
		"Single Ladies (Put A Ring On It) (Single)": "Single Ladies (Put A Ring On It)",
		"Fallen Angel (Digital EP)":                 "Fallen Angel",
		"I Follow Rivers [EP]":                      "I Follow Rivers",
		"往后余生（单曲）":                                  "往后余生",
		"Lemon - Single":                            "Lemon",
		"(Single)":                                  "(Single)",
		"Hits (Deluxe)":                             "Hits (Deluxe)",
		"Hi-Fi Serious":                             "Hi-Fi Serious",
	} {
		if got := trimSingleOrEPMarker(in); got != want {
			t.Errorf("trimSingleOrEPMarker(%q) = %q, want %q", in, got, want)
		}
	}
	if lyricRecordingTriangleMatchesGuarded("Starbucks", "Starbucks(Single)", "A", 193, "Starbucks", "Starbucks - Single", "Feloni19 & DJ Mac", 192.967) {
		t.Error("单曲专辑、歌手不沾边:不该放行")
	}
	if !lyricRecordingTriangleMatchesGuarded("Fight For This Love", "Fight For This Love (Single)", "Cheryl Cole", 224, "Fight for This Love", "Fight for This Love - Single", "Cheryl", 224.5) {
		t.Error("单曲专辑、歌手一个包含另一个:照旧放行")
	}
}

// 存量:QQ / 酷狗只凭专辑和时长挑中的冠军歌名明摆着是另一首的清掉;拉丁字母对西里尔字母的歌手泛搜改写读音对不上的清掉。
// 本地曲名就是专辑名的、转写、别家冠军、歌名对得上的、按组从别的写法搜来的不动。
func TestResetContradictedIdentityLyricsAlbumPicks(t *testing.T) {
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
	if err := os.WriteFile(lyricsPinsPath, []byte(`{"version":1,"pins":{}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	lyricsPins, lyricsPinsRead = nil, false

	const sung = "[00:10.00]a\n[00:20.00]b\n[00:30.00]c"
	picked := func(winner, path, candTitle, winnerArtist string) *lyricsDecision {
		return &lyricsDecision{Path: path, DecidedAt: 1, Winner: winner, Applied: true, WinnerArtist: winnerArtist,
			Candidates: []lyricsDecisionCandidate{
				{Source: winner, Score: -1, Title: "x", TrackFoundNoLyrics: true},
				{Source: winner, Score: 800, Title: candTitle, Artist: winnerArtist},
			}}
	}
	rewritten := func(winner, method, corrected, winnerArtist string) *lyricsDecision {
		return &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 1, Winner: winner, Applied: true, RetryMethod: method,
			CorrectedTitle: corrected, WinnerArtist: winnerArtist,
			Candidates: []lyricsDecisionCandidate{{Source: winner, Score: 700, Title: corrected, Artist: winnerArtist}}}
	}
	entry := func(d *lyricsDecision) enrichEntry {
		return enrichEntry{Lyrics: bt(sung), LyricsSource: d.Winner, LyricsScore: 800, LyricsDecision: d, LyricsDecisionApplied: d,
			LyricsScoringVersion: lyricsScoringVersion, LyricsSourcesSeen: []string{d.Winner}}
	}
	const first = lyricsDecisionPathFirstResolve
	entries := enrichMapOf(map[string]enrichEntry{
		"Aikyn Tolepbergen|Алматым|Асылым":       entry(picked("qq", first, "Жалаң Аяқ Қыз", "Айқын Толепберген")),
		"Amr Diab|Gheyabo Fara'|Habeitek":        entry(picked("kugou", first, "Salam Kebeer", "Amr Diab")),
		"Robi, Aerozen & BLANCO|PANICA|COLDMODE": entry(rewritten("qq", lyricQueryReasonTitleSearch, "Рано призори", "Robi")),
		"Prince|20Ten|20Ten":                     entry(picked("qq", first, "Laydown", "Prince")),
		"Prince|20Ten (Hidden Track)|20Ten":      entry(rewritten("kugou", lyricQueryReasonTitleAlbum, "Laydown", "Prince")),
		"ARTIK & ASTI|Девочка танцуй|7 (Part 2)": entry(rewritten("qq", lyricQueryReasonTitleAlbum, "Devochka tancuj", "Artik & Asti")),
		"Aikyn Tolepbergen|Алматым|别家冠军":         entry(picked("netease", first, "Жалаң Аяқ Қыз", "Айқын Толепберген")),
		"Aikyn Tolepbergen|Алматым|按组搜来":         entry(picked("qq", lyricsDecisionPathSongEntityShare, "Жалаң Аяқ Қыз", "Айқын Толепберген")),
		"Aikyn Tolepbergen|Жалаң Аяқ Қыз|Асылым": entry(picked("qq", first, "Жалаң Аяқ Қыз", "Айқын Толепберген")),
		"I.O.I|Suddenly|Miss Me?":                entry(picked("kugou", first, "갑자기", "I.O.I")),
	})
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()

	resetContradictedIdentityLyrics()

	wantReset := map[string]bool{"Aikyn Tolepbergen|Алматым|Асылым": true, "Amr Diab|Gheyabo Fara'|Habeitek": true,
		"Robi, Aerozen & BLANCO|PANICA|COLDMODE": true}
	enrichMu.Lock()
	defer enrichMu.Unlock()
	for k, before := range entries.all() {
		e := enrichCache.at(k)
		if wantReset[k] {
			if !e.Lyrics.IsZero() || e.LyricsSource != "" {
				t.Errorf("%s 应清成没解析过,得到 source=%q", k, e.LyricsSource)
			}
			continue
		}
		if !e.Lyrics.EqualString(before.Lyrics.String()) || e.LyricsSource != before.LyricsSource {
			t.Errorf("%s 不该动", k)
		}
	}
	if !migrationDone(migrationContradictedIdentity, 2) {
		t.Error("跑完应记上 v2 水位")
	}
}
