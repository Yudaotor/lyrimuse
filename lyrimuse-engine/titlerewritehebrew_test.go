package main

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

// 希伯来、阿拉伯字母的两个曲名同样按词比:同一张专辑里只凭时长挑出的另一首(Ben Zur 现场专辑《אצטדיון פתח תקווה LIVE》,网易云
// 曲目表的时长跟曲名错了位)、歌手泛搜挑出的另一首(אודיה《השקיעה האחרונה》→《האהבה שלנו》)判两首;共享词、词前缀、带点符 / 短元音符
// 的同一个歌名、换了文字的转写不判。曲名取自本机判决留痕。
func TestTitleSearchContradictsHebrewArabic(t *testing.T) {
	const live = "אצטדיון פתח תקווה LIVE"
	for _, c := range []struct {
		title, album, found string
		want                bool
	}{
		{"השם (Live)", live, "הוויה (Live)", true},
		{"נשמות צמאות (Live)", live, "אהבת השם (Live)", true},
		{"אהבת השם (Live)", live, "נשמות צמאות (Live)", true},
		{"רוצי ילדה (Live)", live, "אמונה (Live)", true},
		{"השקיעה האחרונה", "השם יעזור", "האהבה שלנו", true},
		{"حبيبتي", "أحلى و أحلى", "رسمها", true},
		{"פאפית", "השם עזר - EP", "פאפי (מיוחד למצעד הישראלי השנתי תשפ\"ה של גלגלצ ו-ynet)", false},
		{"דובאי (feat. Gal Adam)", "השם יעזור", "דובאי", false},
		{"עוף מוזר", "רדיו שטח 3", "עוף מוזר (Live)", false},
		{"שָׁלוֹם עֲלֵיכֶם", "", "שלום עליכם", false},
		{"حَبِيبَتِي", "", "حبيبتي", false},
		{"أحبك", "", "احبك", false},
		{"Ti Rashrash", "Ti Rashrash - Single", "תי רשרש", false},
		{"انا من غيرك", "انا من غيرك - Single", "Ana Mn Gherak", false},
		{"لماح", "لماح - Single", "Lammah", false},
		{"השם (Live)", "הוויה", "הוויה", false},
	} {
		if got := titleSearchContradicts(c.title, c.album, c.found); got != c.want {
			t.Errorf("titleSearchContradicts(%q, %q, %q) = %v, want %v", c.title, c.album, c.found, got, c.want)
		}
	}
	if _, ok := titleSearchCrossScript("Ti Rashrash", "תי רשרש"); ok {
		t.Error("拉丁对希伯来字母不按读音比")
	}
	if _, ok := titleSearchCrossScript("Lammah", "لماح"); ok {
		t.Error("拉丁对阿拉伯字母不按读音比")
	}
	if got := titleSearchWords("שָׁלוֹם עֲלֵיכֶם"); len(got) != 2 || got[0] != "שלום" || got[1] != "עליכם" {
		t.Errorf("点符先去掉、不切开词,得到 %q", got)
	}
}

// 同专辑曲目表只凭时长挑出的希伯来曲名是另一首时不用(Ben Zur《השם (Live)》那一轮改写成了《הוויה (Live)》)。
func TestTitleReverseLookupDropsHebrewAlbumPick(t *testing.T) {
	savedAlbum, savedSearch, savedAliases := titleReverseAlbumSearch, titleReverseArtistSearch, titleReverseAliases
	t.Cleanup(func() {
		titleReverseAlbumSearch, titleReverseArtistSearch, titleReverseAliases = savedAlbum, savedSearch, savedAliases
	})
	titleReverseAliases = func(context.Context, string) []string { return nil }
	titleReverseArtistSearch = func(context.Context, string, string, float64) (string, float64, bool) { return "", 0, false }
	titleReverseAlbumSearch = func(context.Context, string, string, string, float64) (string, float64, bool, bool) {
		return "הוויה (Live)", 0, false, true
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if got, method, _ := titleReverseLookup(ctx, "Ben Zur", "השם (Live)", "אצטדיון פתח תקווה LIVE", 212.72, nil, "", false); got != "" {
		t.Errorf("只凭时长挑出的另一首不该用,得到 %q (%s)", got, method)
	}
	titleReverseAlbumSearch = func(context.Context, string, string, string, float64) (string, float64, bool, bool) {
		return "דובאי", 0, false, true
	}
	if got, _, _ := titleReverseLookup(ctx, "אודיה", "דובאי (feat. Gal Adam)", "השם יעזור", 180, nil, "", false); got != "דובאי" {
		t.Errorf("共享词的照用,得到 %q", got)
	}
}

// 存量(水位 v3):希伯来曲名被歌手泛搜改写成另一首之后选中的冠军清掉重选;只有纯文本兜底、纯文本是按改写成另一首的曲名搜来的
// 清掉纯文本。纯文本那个源交的歌名对得上本地曲名的、对不上改写后曲名的、改写不算两首歌的、换了文字的、用户导入 / 手改 /
// 选定来源 / 锁定的不动。
func TestResetContradictedIdentityLyricsHebrew(t *testing.T) {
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
	const live = "אצטדיון פתח תקווה LIVE"
	const pinnedKey = "Ben Zur|השם (Live)|锁定"
	if err := os.WriteFile(lyricsPinsPath, []byte(`{"version":1,"pins":{"`+pinnedKey+`":1787650854}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	lyricsPins, lyricsPinsRead = nil, false

	const sung = "[00:10.00]a\n[00:20.00]b\n[00:30.00]c"
	odeya := &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 1, Winner: lyricSourceKugou, Applied: true,
		RetryMethod: lyricQueryReasonTitleSearch, CorrectedTitle: "האהבה שלנו", WinnerArtist: "Odeya",
		Candidates: []lyricsDecisionCandidate{{Source: lyricSourceKugou, Score: 725, Title: "האהבה שלנו", Artist: "Odeya"}}}
	// 没有冠军的一轮:第二组查询是同专辑曲目表改写后的曲名,LyricFind 只交了纯文本。
	refill := func(local, rewritten, reason, plainTitle string) *lyricsDecision {
		return &lyricsDecision{Path: lyricsDecisionPathRefill, DecidedAt: 1,
			QueriesTried: []lyricQueryRecord{{Artist: "Ben Zur", Title: local}, {Artist: "Ben Zur", Title: rewritten, Reason: reason}},
			Candidates: []lyricsDecisionCandidate{
				{Source: lyricSourceNetease, Score: -1, Title: local, TrackFoundNoLyrics: true},
				{Source: lyricSourceLyricFind, Score: -1, Title: plainTitle, Artist: "Ben Zur",
					ScoreTerms: []scoreTerm{{Kind: scoreRejectPlainTextOnly}}},
			}}
	}
	plain := func(d *lyricsDecision) enrichEntry {
		return enrichEntry{PlainLyrics: bt("הוויה\nשורה שנייה\nשורה שלישית"), PlainLyricsSource: lyricSourceLyricFind, LyricsDecision: d,
			CoverURL: "https://example.com/c.jpg", LyricsFillTS: 1794845815, LyricsFillCount: 5}
	}
	const benZur = "Ben Zur|השם (Live)|" + live
	manual := plain(refill("השם (Live)", "הוויה (Live)", lyricQueryReasonTitleAlbum, "הוויה (Live)"))
	manual.ManualLyrics = true
	chosen := plain(refill("השם (Live)", "הוויה (Live)", lyricQueryReasonTitleAlbum, "הוויה (Live)"))
	chosen.LyricsSourceChoice = lyricSourceLyricFind
	imported := plain(refill("השם (Live)", "הוויה (Live)", lyricQueryReasonTitleAlbum, "הוויה (Live)"))
	imported.PlainLyricsSource = importLyricsSource
	entries := enrichMapOf(map[string]enrichEntry{
		"אודיה|השקיעה האחרונה|השם יעזור": {Lyrics: bt(sung), LyricsSource: lyricSourceKugou, LyricsScore: 725, LyricsDecision: odeya,
			LyricsDecisionApplied: odeya, LyricsScoringVersion: lyricsScoringVersion, LyricsSourcesSeen: []string{lyricSourceKugou}},
		benZur: plain(refill("השם (Live)", "הוויה (Live)", lyricQueryReasonTitleAlbum, "הוויה (Live)")),
		"Ben Zur|נשמות צמאות (Live)|" + live:             plain(refill("נשמות צמאות (Live)", "אהבת השם (Live)", lyricQueryReasonTitleAlbum, "אהבת השם (Live)")),
		"Ben Zur|אבא (Live)|" + live:                     plain(refill("אבא (Live)", "הוויה (Live)", lyricQueryReasonTitleAlbum, "אבא (Live)")),
		"אודיה|דובאי (feat. Gal Adam)|השם יעזור":         plain(refill("דובאי (feat. Gal Adam)", "דובאי", lyricQueryReasonTitleSearch, "דובאי")),
		"Natali Peretz|Ti Rashrash|Ti Rashrash - Single": plain(refill("Ti Rashrash", "תי רשרש", lyricQueryReasonTitleSearch, "תי רשרש")),
		"Natali Peretz|Ti Rashrash|同专辑曲目表":               plain(refill("Ti Rashrash", "תי רשרש", lyricQueryReasonTitleAlbum, "תי רשרש")),
		"Ben Zur|אמא שלך (Live)|" + live:                 plain(refill("אמא שלך (Live)", "טאטע תטהר (Live)", lyricQueryReasonTitleAlbum, "שמחה (Live)")),
		"Ben Zur|השם (Live)|手改":                          manual,
		"Ben Zur|השם (Live)|选定来源":                        chosen,
		"Ben Zur|השם (Live)|导入":                          imported,
		pinnedKey:                                        plain(refill("השם (Live)", "הוויה (Live)", lyricQueryReasonTitleAlbum, "הוויה (Live)")),
	})
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	if _, err := os.Stat(bodySidePath(enrichBodiesDir(), benZur)); err != nil {
		t.Fatalf("用例前提:纯文本写进了正文小文件:%v", err)
	}

	resetContradictedIdentityLyrics()

	wantPlainCleared := map[string]bool{benZur: true, "Ben Zur|נשמות צמאות (Live)|" + live: true}
	enrichMu.Lock()
	for k, before := range entries.all() {
		e := enrichCache.at(k)
		switch {
		case k == "אודיה|השקיעה האחרונה|השם יעזור":
			if !e.Lyrics.IsZero() || e.LyricsSource != "" {
				t.Errorf("%s 应清成没解析过,得到 source=%q", k, e.LyricsSource)
			}
		case wantPlainCleared[k]:
			if !e.PlainLyrics.IsZero() || e.PlainLyricsSource != "" {
				t.Errorf("%s 的纯文本应清掉,得到 %q from %q", k, e.PlainLyrics.String(), e.PlainLyricsSource)
			}
			if e.CoverURL != before.CoverURL || e.LyricsFillTS != before.LyricsFillTS || e.LyricsFillCount != before.LyricsFillCount {
				t.Errorf("%s 别的字段不该动", k)
			}
		default:
			if !e.PlainLyrics.EqualString(before.PlainLyrics.String()) || e.PlainLyricsSource != before.PlainLyricsSource ||
				!e.Lyrics.EqualString(before.Lyrics.String()) {
				t.Errorf("%s 不该动,得到 %q from %q", k, e.PlainLyrics.String(), e.PlainLyricsSource)
			}
		}
	}
	enrichMu.Unlock()
	if _, err := os.Stat(bodySidePath(enrichBodiesDir(), benZur)); !os.IsNotExist(err) {
		t.Errorf("清空后的正文小文件应删掉:%v", err)
	}
	if !migrationDone(migrationContradictedIdentity, 3) {
		t.Error("跑完应记上 v3 水位")
	}
}
