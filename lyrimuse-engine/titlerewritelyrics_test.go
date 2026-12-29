package main

import (
	"context"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// 一边去掉虚词、单字母后一个词都不剩的曲名按全部的词比:Dawid Kwiatkowski《My》、Lainey Wilson《4×4×U》被歌手泛搜只凭时长改写成
// 同一歌手的另一首;同一个歌名换了写法、共享一个虚词的照旧不判。
func TestTitleSearchContradictsAllStopWordTitles(t *testing.T) {
	for _, c := range []struct {
		title, album, found string
		want                bool
	}{
		{"My", "Południe", "Później Ci opowiem", true},
		{"4×4×U", "4×4×U", "Whirlwind", true},
		{"Później Ci opowiem", "", "My", true}, // 改写后那一边不剩词
		{"4×4×U", "4×4×U", "4x4xU", false},
		{"Me & U", "", "Me and You", false}, // 共享虚词
		{"My", "", "My (Acoustic)", false},
		{"My", "Później Ci opowiem - Single", "Później Ci opowiem", false}, // 专辑名就是这首
		{"Me", "", "My", false},                                            // 拼法相近
		{"F*****Y (feat. Tarikata)", "LOTUS", "****BOY", false},            // 打码的脏字比不出来
		{"F*****Y", "", "Whirlwind", false},
		{"My", "", "F**k You", false},
	} {
		if got := titleSearchContradicts(c.title, c.album, c.found); got != c.want {
			t.Errorf("titleSearchContradicts(%q, %q, %q) = %v, want %v", c.title, c.album, c.found, got, c.want)
		}
	}
}

// Rebeldes《Tchau pra Você》的歌词样本拿去网易云按歌词搜,同一歌手的《Meu Jeito, Seu Jeito》有一句几乎一样(「Não vá pensando que
// sou seu」),时长又只差 0.19 秒,按歌词搜那一步自己挑出的就是它:曲名闸得接在后面。样本、曲名、时长取自真实条目和 Apple 巴西区。
func TestRetryTitleFromLyricSearchPicksSameArtistLookalike(t *testing.T) {
	samples := []string{"[00:14.13]Só mais um dia normal\n[00:16.82]Pra mim, sempre é igual\n[00:18.77]Faço o que tenho que fazer\n" +
		"[00:21.79]Depois disso, tchau\n[00:23.50]Não vai pensando que sou seu\n[00:27.31]Pois eu não sou de ninguém\n[00:29.12]Se ficar"}
	withNeteaseFake(t, func(target string) (int, string) {
		if strings.HasSuffix(target, "/api/search/get") {
			return http.StatusOK, `{"code":200,"result":{"songs":[{"name":"Meu Jeito, Seu Jeito","duration":` + strconv.Itoa(196640) +
				`,"artists":[{"name":"Rebeldes"}]}]}}`
		}
		return http.StatusNotFound, ""
	})
	title, _, _, ok := retryTitleFromLyricSearchDetailed(context.Background(), []string{"Rebeldes"}, samples, 196.827)
	if !ok || title != "Meu Jeito, Seu Jeito" {
		t.Fatalf("用例前提:按歌词搜挑出同一歌手的另一首,得到 %q ok=%v", title, ok)
	}
	if !lyricSearchTitleContradicts("Tchau pra Você", "Rebeldes", title, false) {
		t.Error("挑出的曲名跟本地明摆着两首歌,应判")
	}
}

// 按歌词搜挑出的曲名也过歌手泛搜那两道曲名闸:同文字一个词都不共享的、拼音读音对不上的不用;跨文字的意译名(周杰伦、9m88、
// 美梦成真)、读音对得上的拼音(王力宏)、同一个歌名的转写(ARTIK & ASTI)、本地专辑名就是这首的照用。曲名对取自真实改写留痕。
// ctx 已取消,前三条联网反查都拿不到东西。
func TestTitleReverseLookupGatesLyricSearchPick(t *testing.T) {
	savedAlbum, savedSearch, savedAliases, savedLyric := titleReverseAlbumSearch, titleReverseArtistSearch, titleReverseAliases, titleReverseLyricSearch
	t.Cleanup(func() {
		titleReverseAlbumSearch, titleReverseArtistSearch, titleReverseAliases, titleReverseLyricSearch = savedAlbum, savedSearch, savedAliases, savedLyric
	})
	titleReverseAliases = func(context.Context, string) []string { return nil }
	titleReverseArtistSearch = func(context.Context, string, string, float64) (string, float64, bool) { return "", 0, false }
	titleReverseAlbumSearch = func(context.Context, string, string, string, float64) (string, float64, bool, bool) {
		return "", 0, false, false
	}
	withHanTitleReading(t, map[string]string{"你以为我是谁": "ni yi wei wo shi shui", "不管怎样": "bu guan zen yang", "流星雨": "liu xing yu", "你好吗": "ni hao ma"})
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	for _, c := range []struct {
		artist, title, album, found string
		chinese                     bool
		want                        string
	}{
		{"Rebeldes", "Tchau pra Você", "Rebeldes", "Meu Jeito, Seu Jeito", false, ""},
		{"Beton.Hofi, toldyuuso & Pogány Induló", "FURA ESEMÉNYEK", "0", "TARR BÉLA", false, ""},
		{"Leehom Wang", "Bu Guan Zen Yang", "Revolution", "你以为我是谁", true, ""},
		{"F4", "Liuxingyu", "Meteor Rain", "你好吗", true, ""}, // 连写的拼音要有「中文歌」的线索才判
		{"F4", "Liuxingyu", "Meteor Rain", "你好吗", false, "你好吗"},
		{"F4", "Liuxingyu", "Meteor Rain", "流星雨", true, "流星雨"},
		{"Rebeldes", "Tchau pra Você", "Meu Jeito, Seu Jeito", "Meu Jeito, Seu Jeito", false, "Meu Jeito, Seu Jeito"},
		{"Jay Chou", "Shadow Play", "Exclamation Point", "皮影戏", true, "皮影戏"},
		{"9m88", "Somnium Chamber", "Somnium Chamber", "微醺小房间", true, "微醺小房间"},
		{"美梦成真", "Sayonara To Baton", "Sayonara To Baton - Single", "サヨナラとバトン", false, "サヨナラとバトン"},
		{"Leehom Wang", "Bu Guan Zen Yang", "Revolution", "不管怎样", true, "不管怎样"},
		{"ARTIK & ASTI", "Голову кружу", "Миллениум Х", "Golovu kruzhu", false, "Golovu kruzhu"},
		{"Eladio Carrión", "De Chamquitx (feat. Cazzu)", "CORSA", "De Chamaquitx", false, "De Chamaquitx"},
	} {
		artist, found := c.artist, c.found
		titleReverseLyricSearch = func(context.Context, []string, []string, float64) (string, string, float64, bool) {
			return found, artist, 0.2, true
		}
		got, method, _ := titleReverseLookup(ctx, c.artist, c.title, c.album, 200, []string{"x"}, "", c.chinese)
		if got != c.want {
			t.Errorf("%q 按歌词搜挑出 %q:corrected = %q (%s),want %q", c.title, c.found, got, method, c.want)
		}
		if c.want != "" && method != lyricQueryReasonTitleLyrics {
			t.Errorf("%q:method = %q,want %q", c.title, method, lyricQueryReasonTitleLyrics)
		}
	}
	titleReverseLyricSearch = func(context.Context, []string, []string, float64) (string, string, float64, bool) {
		return "", "", 0, false
	}
	for _, c := range []struct{ artist, title, album, found string }{
		{"Dawid Kwiatkowski", "My", "Południe", "Później Ci opowiem"},
		{"Lainey Wilson", "4×4×U", "4×4×U", "Whirlwind"},
	} {
		found := c.found
		titleReverseArtistSearch = func(context.Context, string, string, float64) (string, float64, bool) { return found, 0.3, true }
		if got, method, _ := titleReverseLookup(ctx, c.artist, c.title, c.album, 200, nil, "", false); got != "" {
			t.Errorf("%q 泛搜只凭时长挑出 %q,不该用,得到 %q (%s)", c.title, c.found, got, method)
		}
	}
}

// 存量(水位 v4):按歌词搜改写成另一首之后选中的冠军、一边去掉虚词后不剩词的歌手泛搜改写选中的冠军清掉重选;只有纯文本兜底、
// 纯文本是按歌词搜改写成另一首的曲名搜来的清掉纯文本;一字一词的拼音读音对不上的也清。按歌词搜改写成意译原名、读音对得上的拼音、
// 同一个歌名的转写、连写的拼音(判决里没有「中文歌」的线索)不动。
// 条目取自真实缓存(Dawid Kwiatkowski、Lainey Wilson 的冠军、分数、改写后曲名;Rebeldes 11-26 那一轮)。
func TestResetContradictedIdentityLyricsTitleRewrites(t *testing.T) {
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
	withHanTitleReading(t, map[string]string{"不管怎样": "bu guan zen yang", "皮影戏": "pi ying xi", "你好吗": "ni hao ma"})

	const sung = "[00:10.00]a\n[00:20.00]b\n[00:30.00]c"
	rewritten := func(winner string, score int, method, corrected, winnerArtist string) enrichEntry {
		d := &lyricsDecision{Path: lyricsDecisionPathRefill, DecidedAt: 1, Winner: winner, Applied: true, RetryMethod: method,
			CorrectedTitle: corrected, WinnerArtist: winnerArtist,
			Candidates: []lyricsDecisionCandidate{{Source: winner, Score: score, Title: corrected, Artist: winnerArtist}}}
		return enrichEntry{Lyrics: bt(sung), LyricsSource: winner, LyricsScore: score, LyricsDecision: d, LyricsDecisionApplied: d,
			LyricsScoringVersion: lyricsScoringVersion, LyricsSourcesSeen: []string{winner}, CoverURL: "https://example.com/c.jpg"}
	}
	plainRefill := func(artist, local, rewritten, plainTitle string) enrichEntry {
		d := &lyricsDecision{Path: lyricsDecisionPathRefill, DecidedAt: 1,
			QueriesTried: []lyricQueryRecord{{Artist: artist, Title: local}, {Artist: artist, Title: rewritten, Reason: lyricQueryReasonTitleLyrics}},
			Candidates: []lyricsDecisionCandidate{{Source: lyricSourceLyricFind, Score: -1, Title: plainTitle, Artist: artist,
				ScoreTerms: []scoreTerm{{Kind: scoreRejectPlainTextOnly}}}}}
		return enrichEntry{PlainLyrics: bt("linha um\nlinha dois\nlinha três"), PlainLyricsSource: lyricSourceLyricFind, LyricsDecision: d}
	}
	const (
		kwiatkowski = "Dawid Kwiatkowski|My|Południe"
		lainey      = "Lainey Wilson|4×4×U|4×4×U"
		rebeldes    = "Rebeldes|Tchau pra Você|Rebeldes"
		plainHit    = "Rebeldes|Tchau pra Você|纯文本"
		pinyinOff   = "Leehom Wang|Bu Guan Zen Yang|读音对不上"
	)
	manual := rewritten(lyricSourceLRCLIB, 951, lyricQueryReasonTitleLyrics, "Meu Jeito, Seu Jeito", "Rebeldes")
	manual.ManualLyrics = true
	entries := enrichMapOf(map[string]enrichEntry{
		kwiatkowski:                  rewritten("applemusic", 943, lyricQueryReasonTitleSearch, "Później Ci opowiem", "Dawid Kwiatkowski & Margaret"),
		lainey:                       rewritten(lyricSourceQQ, 991, lyricQueryReasonTitleSearch, "Whirlwind", "Lainey Wilson"),
		rebeldes:                     rewritten(lyricSourceLRCLIB, 951, lyricQueryReasonTitleLyrics, "Meu Jeito, Seu Jeito", "Rebeldes"),
		plainHit:                     plainRefill("Rebeldes", "Tchau pra Você", "Meu Jeito, Seu Jeito", "Meu Jeito, Seu Jeito"),
		pinyinOff:                    rewritten(lyricSourceNetease, 1100, lyricQueryReasonTitleLyrics, "皮影戏", "王力宏"),
		"Rebeldes|Tchau pra Você|手改": manual,
		"Rebeldes|Tchau pra Você|纯文本对得上本地":        plainRefill("Rebeldes", "Tchau pra Você", "Meu Jeito, Seu Jeito", "Tchau pra Você"),
		"Jay Chou|Shadow Play|纯文本":                plainRefill("Jay Chou", "Shadow Play", "皮影戏", "皮影戏"),
		"Jay Chou|Shadow Play|Exclamation Point":  rewritten(lyricSourceNetease, 1100, lyricQueryReasonTitleLyrics, "皮影戏", "周杰伦"),
		"Leehom Wang|Bu Guan Zen Yang|Revolution": rewritten(lyricSourceNetease, 1100, lyricQueryReasonTitleLyrics, "不管怎样", "王力宏"),
		"F4|Liuxingyu|Meteor Rain":                rewritten(lyricSourceNetease, 1100, lyricQueryReasonTitleLyrics, "你好吗", "F4"),
		"ARTIK & ASTI|Голову кружу|Миллениум Х":   rewritten(lyricSourceNetease, 900, lyricQueryReasonTitleLyrics, "Golovu kruzhu", "ARTIK & ASTI"),
		"Lainey Wilson|4×4×U|同一个歌名":               rewritten(lyricSourceQQ, 991, lyricQueryReasonTitleSearch, "4x4xU", "Lainey Wilson"),
	})
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()

	resetContradictedIdentityLyrics()

	wantReset := map[string]bool{kwiatkowski: true, lainey: true, rebeldes: true, pinyinOff: true}
	enrichMu.Lock()
	for k, before := range entries.all() {
		e := enrichCache.at(k)
		switch {
		case wantReset[k]:
			if !e.Lyrics.IsZero() || e.LyricsSource != "" {
				t.Errorf("%s 应清成没解析过,得到 source=%q", k, e.LyricsSource)
			}
		case k == plainHit:
			if !e.PlainLyrics.IsZero() || e.PlainLyricsSource != "" {
				t.Errorf("%s 的纯文本应清掉,得到 %q from %q", k, e.PlainLyrics.String(), e.PlainLyricsSource)
			}
		default:
			if !e.Lyrics.EqualString(before.Lyrics.String()) || e.LyricsSource != before.LyricsSource ||
				!e.PlainLyrics.EqualString(before.PlainLyrics.String()) || e.PlainLyricsSource != before.PlainLyricsSource {
				t.Errorf("%s 不该动,得到 source=%q plain=%q", k, e.LyricsSource, e.PlainLyricsSource)
			}
		}
	}
	enrichMu.Unlock()
	if !migrationDone(migrationContradictedIdentity, 4) {
		t.Error("跑完应记上 v4 水位")
	}
}
