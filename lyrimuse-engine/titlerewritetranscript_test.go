package main

import (
	"context"
	"fmt"
	"strings"
	"testing"
)

func TestTitleSearchHanContradicts(t *testing.T) {
	for _, c := range []struct {
		artist, title, album, found string
		want                        bool
	}{
		{"付豪", "独身", "", "柒月", true},
		{"付豪", "獨身", "獨身 - Single", "柒月", true},
		{"付豪", "独身 (Live)", "", "柒月 (Live)", true}, // 只共享版本词
		{"任賢齊", "對摺 - 國語", "", "对折", false},        // 繁简折算之后共享
		{"宇西", "我知道吹过的牛逼", "安和桥", "安和桥", false},    // 专辑名就是这首
		{"王菲/我爱你", "作曲：张亚东", "", "我爱你", false},     // 歌手串里就是这首
		{"陈奕迅", "爱情转移", "", "富士山下", true},
		{"陈奕迅", "爱情转移", "", "爱情呼叫转移", false},
		{"方大同", "爱爱爱", "", "Love Love Love", false}, // 换了文字
		{"方大同", "爱爱爱 Love", "", "三人游 Love", false},  // 共享一个词
		{"宇多田光", "初恋", "", "First Love", false},
		{"中島みゆき", "騎在銀龍的背上", "", "銀の龍の背に乗って", false}, // 带假名
		{"아이유", "夜信", "", "밤편지", false},
		{"劉若英", "很愛很愛你", "", "長い間", false}, // 带假名,一个字都不共享
		{"某歌手", "ㄧ半", "", "一些", false},     // 注音「ㄧ」就是「一」
		{"Prince", "Kiss", "", "柒月", false},
	} {
		if got := titleSearchHanContradicts(c.artist, c.title, c.album, c.found); got != c.want {
			t.Errorf("titleSearchHanContradicts(%q, %q, %q, %q) = %v, want %v", c.artist, c.title, c.album, c.found, got, c.want)
		}
	}
}

// 泛搜挑出一个字都不共享的汉字曲名时不用它,专辑名就是这首的照用。ctx 已取消,别的几路联网反查都拿不到东西。
func TestTitleReverseLookupDropsUnrelatedHanTitle(t *testing.T) {
	savedSearch, savedAliases := titleReverseArtistSearch, titleReverseAliases
	t.Cleanup(func() { titleReverseArtistSearch, titleReverseAliases = savedSearch, savedAliases })
	titleReverseAliases = func(context.Context, string) []string { return nil }
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	for _, c := range []struct{ artist, title, album, found, want string }{
		{"付豪", "独身", "", "柒月", ""},
		{"宇西", "我知道吹过的牛逼", "安和桥", "安和桥", "安和桥"},
	} {
		found := c.found
		titleReverseArtistSearch = func(context.Context, string, string, float64) (string, float64, bool) { return found, 0.3, true }
		if got, _, _ := titleReverseLookup(ctx, c.artist, c.title, c.album, 230, nil, "", false); got != c.want {
			t.Errorf("%q 泛搜挑出 %q:corrected = %q,want %q", c.title, c.found, got, c.want)
		}
	}
}

// rewriteRefBody:一份够长的歌词,seed 不同正文就不同。
func rewriteRefBody(seed string) string {
	var b strings.Builder
	for i := range 12 {
		fmt.Fprintf(&b, "[%02d:%02d.00]%s第%c句唱的是%s\n", i/3, i%3*20, seed, rune('天'+i*37), strings.Repeat(string(rune(seed[0])+rune(i)), 3))
	}
	return b.String()
}

func TestTitleRewriteReference(t *testing.T) {
	const artist, title = "某歌手", "原来的歌名"
	own, other := rewriteRefBody("a原唱"), rewriteRefBody("k别首")
	machine := scoredLyricCandidateResult{Source: "kuwo", Score: -1, Title: title, Artist: artist, Lyrics: own, SourceReportedDurationSecs: 230,
		ScoreTerms: []scoreTerm{{Kind: scoreRejectMachineGenerated, Points: -1}}}
	same := scoredLyricCandidateResult{Source: "netease", Score: 300, Title: "登记的歌名", Lyrics: own}
	wrong := scoredLyricCandidateResult{Source: "qq", Score: 600, Title: "另一首", Lyrics: other}
	marker := scoredLyricCandidateResult{Source: "lrclib", Score: -1, Instrumental: true}
	ref := newTitleRewriteReference(lyricQueryReasonTitleSearch, artist, title, 230, []scoredLyricCandidateResult{machine})
	if got := ref.filter([]scoredLyricCandidateResult{wrong, same, marker}); len(got) != 1 || got[0].Source != "netease" {
		t.Errorf("只该留正文对得上的,得到 %+v", got)
	}
	ne := neteaseInfo{Cover: "http://cover"}
	if gotNE, got := ref.adopt(lyricQueryReasonTitleSearch, artist, title, "另一首", ne, []scoredLyricCandidateResult{wrong}); got != nil || gotNE.Cover != "" {
		t.Errorf("一条都对不上时候选、封面都不要,得到 %+v %+v", gotNE, got)
	}
	if gotNE, got := ref.adopt(lyricQueryReasonTitleSearch, artist, title, "登记的歌名", ne, []scoredLyricCandidateResult{wrong, same}); len(got) != 1 || gotNE.Cover == "" {
		t.Errorf("有对得上的时封面照用,得到 %+v %+v", gotNE, got)
	}
	var pushedNE neteaseInfo
	var pushed []scoredLyricCandidateResult
	update := ref.wrap(func(n neteaseInfo, r []scoredLyricCandidateResult, _, _ int) { pushedNE, pushed = n, r })
	if update(ne, []scoredLyricCandidateResult{wrong}, 1, 2); len(pushed) != 0 || pushedNE.Cover != "" {
		t.Errorf("中途推给界面的也要筛,得到 %+v %+v", pushedNE, pushed)
	}
	if update(ne, []scoredLyricCandidateResult{same}, 2, 2); len(pushed) != 1 || pushedNE.Cover == "" {
		t.Errorf("对得上的照推,得到 %+v %+v", pushedNE, pushed)
	}
	if ref.wrap(nil) != nil {
		t.Error("没有回调时还是没有")
	}
	if got := newTitleRewriteReference(lyricQueryReasonTitleAlbum, artist, title, 230, []scoredLyricCandidateResult{machine}); len(got) != 1 {
		t.Error("同专辑曲目表那一路也设参照")
	}

	off := func(f func(*scoredLyricCandidateResult)) scoredLyricCandidateResult { m := machine; f(&m); return m }
	for name, c := range map[string]struct {
		method string
		r      scoredLyricCandidateResult
	}{
		"原产地商店改写的": {lyricQueryReasonTitleStorefront, machine},
		"按歌词搜改写的":  {lyricQueryReasonTitleLyrics, machine},
		"歌名对不上":    {lyricQueryReasonTitleSearch, off(func(r *scoredLyricCandidateResult) { r.Title = "别的歌" })},
		"歌手对不上":    {lyricQueryReasonTitleSearch, off(func(r *scoredLyricCandidateResult) { r.Artist = "别人" })},
		"时长对不上":    {lyricQueryReasonTitleSearch, off(func(r *scoredLyricCandidateResult) { r.SourceReportedDurationSecs = 300 })},
		"正文太短":     {lyricQueryReasonTitleSearch, off(func(r *scoredLyricCandidateResult) { r.Lyrics = "[00:01.00]啊" })},
		"不是机器转写":   {lyricQueryReasonTitleSearch, off(func(r *scoredLyricCandidateResult) { r.ScoreTerms = []scoreTerm{{Kind: scoreRejectWrongLanguage}} })},
	} {
		ref := newTitleRewriteReference(c.method, artist, title, 230, []scoredLyricCandidateResult{c.r})
		if _, got := ref.adopt(c.method, artist, title, "另一首", ne, []scoredLyricCandidateResult{wrong, marker}); len(ref) != 0 || len(got) != 2 {
			t.Errorf("%s:不该有参照,候选照旧全收,得到 %d 份参照、%d 条", name, len(ref), len(got))
		}
	}
}

// 标题反查那一轮的最终结果和流式结果都要过参照。
func TestTitleReverseRoundUsesRewriteReference(t *testing.T) {
	src := readTestdata(t, "enrich.go")
	for _, want := range []string{
		"ref := newTitleRewriteReference(retryMethod, artist, title, durationSecs, results)",
		"titleUpdate := ref.wrap(mergedRoundUpdate(onUpdate, artist, title, album, durationSecs, results))",
		"altNe, altResults = ref.adopt(retryMethod, artist, title, correctedTitle, altNe, altResults)",
	} {
		if !containsCode(src, want) {
			t.Errorf("enrich.go 里没有 %s", want)
		}
	}
}

// 存量:歌手泛搜把汉字曲名改成一个字都不共享的,冠军和纯文本都清;专辑曲目表那一路不管。
func TestContradictedIdentityHanRewrite(t *testing.T) {
	key := enrichKey("付豪", "独身", "獨身 - Single")
	e := enrichEntry{LyricsSource: "qq", Lyrics: bt("[00:01.00]柒月")}
	d := &lyricsDecision{Winner: "qq", WinnerArtist: "付豪", RetryMethod: lyricQueryReasonTitleSearch, CorrectedTitle: "柒月",
		Candidates:   []lyricsDecisionCandidate{{Source: "qq", Title: "柒月", Score: 681}},
		QueriesTried: []lyricQueryRecord{{Artist: "付豪", Title: "柒月", Reason: lyricQueryReasonTitleSearch}}}
	if !lyricsWinnerIdentityContradicted(key, e, d) {
		t.Error("泛搜改成《柒月》的冠军该清")
	}
	if !plainTextFromContradictedRewrite(key, enrichEntry{PlainLyrics: bt("柒月的词"), PlainLyricsSource: "qq"}, d, false) {
		t.Error("泛搜改成《柒月》搜来的纯文本该清")
	}
	album := *d
	album.RetryMethod = lyricQueryReasonTitleAlbum
	if lyricsWinnerIdentityContradicted(key, e, &album) {
		t.Error("同专辑曲目表改写的不归这条管")
	}
}
