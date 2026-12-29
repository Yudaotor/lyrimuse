package main

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// 西里尔、希腊字母的曲名照拉丁字母那样按词比;一边是原文、后面跟着转写的,对只写原文的一边照样能比;换了文字的按读音比,
// 是转写的、拼法相近的、编号当歌名的不判。曲名对取自真实条目(kavabanga、Aikyn Tolepbergen、Татьяна Буланова、Assala、GALIN、TINH HÀ)。
func TestTitleSearchContradictsOtherAlphabets(t *testing.T) {
	for _, c := range []struct {
		title, album, found string
		want                bool
	}{
		{"Створені", "Створені - Single", "Одиночество", true},
		{"Асылым (feat. AL Nasr) [Remix]", "Асылым", "Сені Сағындым | Seni Sagindim", true},
		{"Карусель", "Женское сердце", "Не со мной", true},
		{"Σ' αγαπώ", "", "Μόνο εσύ", true},
		{"На краю", "", "На север", true}, // 只共享虚词
		{"Seni Sagindim", "", "Сені Сағындым | Seni Sagindim", false},
		{"Туған Жер", "Асылым", "Асылым", false},    // 专辑名就是这首
		{"Мамиш (feat. Azis)", "", "Mamish", false}, // 换了文字,是转写
		{"Рано призори", "", "PANICA", true},        // 换了文字,读音对不上
		{"Карусель", "", "Карусель (Remix)", false},
		{"Карусели", "", "Карусель", false},                                                                 // 词前缀相同
		{"Om El Aaraeys", "Syrian Album", "Oum L aarys", false},                                             // 同一个歌名的两种转写
		{"VƯỢT NGƯỠNG TÌNH YÊU (feat. HURRYKNG)", "TINH HÀ \"SAY HI\", TẬP 10 - EP", "VNA0R2602697", false}, // 源把 ISRC 填进了歌名
		{"Witness 4 The Prosecution (Version 2)(2020 Remaster)", "Sign O' The Times (Super Deluxe) [Explicit]", "If I Was Your Girlfriend (2020 Remaster)", true},
		{"Мир вокруг", "", "Мирный путь", true},                         // 三个字母的词当前缀不算共享
		{"Сені Сағындым | Seni Sagindim", "", "Асылым", true},           // 原文带转写的在本地这边
		{"Сені Сағындым | Seni Sagindim", "", "Асылым | Asylym", false}, // 两边都混着写,不判
		{"Love Story 爱情故事", "", "Another Song", false},                  // 带汉字的不判
	} {
		if got := titleSearchContradicts(c.title, c.album, c.found); got != c.want {
			t.Errorf("titleSearchContradicts(%q, %q, %q) = %v, want %v", c.title, c.album, c.found, got, c.want)
		}
	}
	if !latinOnlyLetters("Prince") || latinOnlyLetters("Мамиш") || latinOnlyLetters("Сені | Seni") || latinOnlyLetters("Seni | Сені") || latinOnlyLetters("贝贝") || latinOnlyLetters("1999") {
		t.Error("latinOnlyLetters:只有拉丁字母才算")
	}
}

// 同专辑曲目表那一路没有近似歌名佐证、只凭时长挑出明摆着是另一首的曲名时不用它;有近似歌名佐证的照用。ctx 已取消,别的几路
// 联网反查都拿不到东西。
func TestTitleReverseLookupDropsContradictingAlbumPick(t *testing.T) {
	savedAlbum, savedSearch, savedAliases := titleReverseAlbumSearch, titleReverseArtistSearch, titleReverseAliases
	t.Cleanup(func() {
		titleReverseAlbumSearch, titleReverseArtistSearch, titleReverseAliases = savedAlbum, savedSearch, savedAliases
	})
	titleReverseAliases = func(context.Context, string) []string { return nil }
	titleReverseArtistSearch = func(context.Context, string, string, float64) (string, float64, bool) { return "", 0, false }
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	for _, c := range []struct {
		title, album, found string
		backed              bool
		want                string
	}{
		{"Карусель", "Женское сердце", "Не со мной", false, ""},
		{"Карусель", "Женское сердце", "Не со мной", true, "Не со мной"},
		{"Om El Aaraeys", "Syrian Album", "Oum L aarys", false, "Oum L aarys"},
	} {
		found, backed := c.found, c.backed
		titleReverseAlbumSearch = func(context.Context, string, string, string, float64) (string, float64, bool, bool) {
			return found, 0.4, backed, true
		}
		got, method, _ := titleReverseLookup(ctx, "Татьяна Буланова", c.title, c.album, 206, nil, "", false)
		if got != c.want {
			t.Errorf("%q 专辑曲目表挑出 %q(佐证 %v):corrected = %q (%s),want %q", c.title, c.found, c.backed, got, method, c.want)
		}
		if c.want != "" && method != lyricQueryReasonTitleAlbum {
			t.Errorf("%q:method = %q,want %q", c.title, method, lyricQueryReasonTitleAlbum)
		}
	}
}

// 宽松档歌手闸:归一后只剩一个字的名字不拿去比包含(别名「O(+>」归一后是「o」、乐队「A」),相等照认,两个字以上照旧比包含。
func TestLooseArtistContains(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want bool
	}{
		{"Mesto", "O(+>", false},
		{"Dolly Parton", "O(+>", false},
		{"A", "Feloni19 & DJ Mac", false},
		{"A", "A", true},
		{"嵐", "岚", true},
		{"王菲/那英", "王菲", true},
		{"Kavabanga Depo Kolibri", "kavabanga Depo kolibri", true},
		{"Jay Chou feat. Someone", "Jay Chou", true},
		{"", "Prince", false},
	} {
		if got := looseArtistContains(c.a, c.b); got != c.want {
			t.Errorf("looseArtistContains(%q, %q) = %v, want %v", c.a, c.b, got, c.want)
		}
	}
}

// 真实那两次:QQ 用别名「O(+>」搜《Missing You》,宽松档放行了 Mesto 的《Missing You (Extended Mix)》;酷狗给 Feloni19 & DJ Mac
// 的《Starbucks》挑中了乐队 A 的同名歌。曲目元数据取自判决留痕。
func TestSourceArtistGatesRejectOneLetterContainment(t *testing.T) {
	items := []qqSearchItem{{Mid: "003mesto", Name: "Missing You (Extended Mix)", Singer: "Mesto", Album: "Missing You", Interval: 235}}
	if cs := qqCollectCandidates(items, "O(+>", "Missing You", false); len(cs) != 0 {
		t.Errorf("QQ 宽松档不该凭「o」放行 Mesto:%v", cs)
	}
	if cs := qqCollectCandidates(items, "Mesto", "Missing You", false); len(cs) != 1 {
		t.Errorf("用例前提:歌手对得上时照收,得到 %v", cs)
	}
	pool := []kugouSong{{Hash: "A1", SongName: "Starbucks", SingerName: "A", AlbumName: "Starbucks(Single)", Duration: 196}}
	if s := kugouFallbackSong(pool, "Feloni19 & DJ Mac", "Starbucks", "Starbucks - Single", 192.967); s != nil {
		t.Errorf("酷狗后备闸不该凭「a」放行乐队 A:%+v", *s)
	}
	if s := kugouFallbackSong(pool, "A", "Starbucks", "Starbucks - Single", 192.967); s == nil {
		t.Error("用例前提:歌手就是 A 时照收")
	}
	// 「 - 尾段」写法那一档同样不认一个字的包含。
	dash := []kugouSong{{Hash: "A2", SongName: "Starbucks - Hi-Fi Serious", SingerName: "A", AlbumName: "Hi-Fi Serious", Duration: 193}}
	if s := kugouFallbackSong(dash, "Feloni19 & DJ Mac", "Starbucks", "Starbucks - Single", 192.967); s != nil {
		t.Errorf("酷狗「 - 尾段」那一档不该凭「a」放行乐队 A:%+v", *s)
	}
	if s := kugouFallbackSong(dash, "A", "Starbucks", "Starbucks - Single", 192.967); s == nil {
		t.Error("用例前提:「 - 尾段」那一档歌手就是 A 时照收")
	}
}

// 存量:冠军身份现在过不了闸的清成没解析过 —— 歌手泛搜、同专辑曲目表只凭时长改写出明摆着另一首的曲名,或者冠军歌手只靠
// 一个字的包含对上;别的(跨文字、拼法相近、专辑名就是这首、有近似歌名佐证、别名正常对上、锁定、选定来源、校准过、冠军是
// 别家)不动。条目取自真实数据。
func TestResetContradictedIdentityLyrics(t *testing.T) {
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
	const pinnedKey = "kavabanga Depo kolibri|Створені|校准过"
	if err := os.WriteFile(lyricsPinsPath, []byte(`{"version":1,"pins":{"`+pinnedKey+`":1787650854}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	lyricsPins, lyricsPinsRead = nil, false

	const sung = "[00:10.00]a\n[00:20.00]b\n[00:30.00]c"
	rewritten := func(winner, method, corrected, winnerArtist string) *lyricsDecision {
		return &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 1, Winner: winner, Applied: true, RetryMethod: method,
			CorrectedTitle: corrected, WinnerArtist: winnerArtist,
			Candidates: []lyricsDecisionCandidate{{Source: winner, Score: 300, Title: corrected, Artist: winnerArtist}}}
	}
	aliased := func(winner, winnerArtist string, queryArtists ...string) *lyricsDecision {
		d := &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 1, Winner: winner, Applied: true, WinnerArtist: winnerArtist,
			Candidates: []lyricsDecisionCandidate{{Source: winner, Score: 300, Artist: winnerArtist}}}
		for _, a := range queryArtists {
			d.QueriesTried = append(d.QueriesTried, lyricQueryRecord{Artist: a, Title: "x", Reason: lyricQueryReasonAliasRescue})
		}
		return d
	}
	entry := func(d *lyricsDecision) enrichEntry {
		return enrichEntry{Lyrics: bt(sung), LyricsSource: d.Winner, LyricsScore: 300, LyricsDecision: d, LyricsDecisionApplied: d,
			LyricsScoringVersion: lyricsScoringVersion, LyricsSourcesSeen: []string{d.Winner}, CoverURL: "https://example.com/c.jpg"}
	}
	kavabanga := func() enrichEntry {
		return entry(rewritten("applemusic", lyricQueryReasonTitleSearch, "Одиночество", "kavabanga Depo kolibri"))
	}
	manual := kavabanga()
	manual.ManualLyrics = true
	chosen := kavabanga()
	chosen.LyricsSourceChoice = "applemusic"
	otherWinner := kavabanga()
	otherWinner.LyricsSource = "qq"
	const kavabangaKey = "kavabanga Depo kolibri|Створені|Створені - Single"
	entries := enrichMapOf(map[string]enrichEntry{
		kavabangaKey: kavabanga(),
		"Aikyn Tolepbergen|Асылым (feat. AL Nasr) [Remix]|Асылым": entry(rewritten("qq", lyricQueryReasonTitleSearch, "Сені Сағындым | Seni Sagindim", "Aikyn Tolepbergen")),
		"Татьяна Буланова|Карусель|Женское сердце":                entry(rewritten("kugou", lyricQueryReasonTitleAlbum, "Не со мной", "Татьяна Буланова")),
		"Stray Kids|Bang Chan \"Eternity\"|":                      entry(rewritten("kugou", lyricQueryReasonTitleSearch, "ESCAPE", "Stray Kids")),
		"Prince|Missing You|Back Home":                            entry(aliased("qq", "Mesto", "Prince", "Joey Coco", "O(+>")),
		"Feloni19 & DJ Mac|Starbucks|Starbucks - Single":          entry(aliased("kugou", "A", "Feloni19 & DJ Mac")),
		"Assala|Om El Aaraeys|Syrian Album":                       entry(rewritten("applemusic", lyricQueryReasonTitleAlbum, "Oum L aarys", "Assala Nasri")),
		"GALIN|Мамиш (feat. Azis)|Мамиш (feat. Azis) - Single":    entry(rewritten("qq", lyricQueryReasonTitleSearch, "Mamish", "GALIN")),
		"Aikyn Tolepbergen|Туған Жер|Асылым":                      entry(rewritten("kugou", lyricQueryReasonTitleSearch, "Асылым", "Aikyn Tolepbergen")),
		"Татьяна Буланова|Карусель|Другой альбом":                 entry(rewritten("kugou", lyricQueryReasonTitleStorefront, "Не со мной", "Татьяна Буланова")),
		"周杰伦|晴天|叶惠美":                                              entry(aliased("lrclib", "Jay Chou", "周杰伦", "Jay Chou")),
		"Prince|1999|1999":                                        entry(aliased("qq", "Prince", "Prince", "O(+>")),
		"UMI & 金泰亨|wherever u r|wherever u r - Single":            entry(aliased("qq", "UMI/V", "UMI & 金泰亨", "U")),
		"Prince|Nothing Compares 2 U|x":                           entry(aliased("qq", "Prince Royce", "Prince", "O(+>")),
		"周杰伦|稻香|魔杰座":                                              entry(aliased("lrclib", "Jay Chou Band", "周杰伦", "Jay Chou")),
		"kavabanga Depo kolibri|Створені|锁定":                      manual,
		"kavabanga Depo kolibri|Створені|选定来源":                    chosen,
		"kavabanga Depo kolibri|Створені|冠军是别家":                   otherWinner,
		pinnedKey: kavabanga(),
	})
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	exportLyricsFiles()
	if len(lyricsFilesOwnedBy(kavabangaKey)) == 0 {
		t.Fatal("用例前提:导出了歌词文件")
	}

	resetContradictedIdentityLyrics()

	wantReset := map[string]bool{kavabangaKey: true, "Aikyn Tolepbergen|Асылым (feat. AL Nasr) [Remix]|Асылым": true,
		"Татьяна Буланова|Карусель|Женское сердце": true, "Stray Kids|Bang Chan \"Eternity\"|": true,
		"Prince|Missing You|Back Home": true, "Feloni19 & DJ Mac|Starbucks|Starbucks - Single": true}
	enrichMu.Lock()
	for k, before := range entries.all() {
		e := enrichCache.at(k)
		if wantReset[k] {
			if !e.Lyrics.IsZero() || e.LyricsSource != "" || e.LyricsDecision != nil {
				t.Errorf("%s 应清成没解析过,得到 source=%q", k, e.LyricsSource)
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
	if len(lyricsFilesOwnedBy(kavabangaKey)) != 0 {
		t.Error("清掉的条目导出过的歌词文件应删掉")
	}
	if !migrationDone(migrationContradictedIdentity, migrationContradictedIdentityVersion) {
		t.Error("跑完应记上水位")
	}
	main := readTestdata(t, "main.go")
	step := strings.Index(main, `startupStep("resetContradictedIdentityLyrics", resetContradictedIdentityLyrics)`)
	prev := strings.Index(main, `startupStep("clearPlainTextWithoutLyrics"`)
	if step < 0 || prev < 0 || step < prev || step > strings.Index(main, `startupStep("exportLyricsFiles"`) {
		t.Error("main.go 应在 clearPlainTextWithoutLyrics 之后、exportLyricsFiles 之前跑 resetContradictedIdentityLyrics")
	}

	enrichMu.Lock()
	enrichCache.set("kavabanga Depo kolibri|Створені|新来的", kavabanga())
	enrichMu.Unlock()
	resetContradictedIdentityLyrics()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if enrichCache.at("kavabanga Depo kolibri|Створені|新来的").LyricsSource == "" {
		t.Error("记了水位之后不该再清")
	}
}
