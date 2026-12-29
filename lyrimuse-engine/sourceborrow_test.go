package main

import (
	"context"
	"errors"
	"net"
	"net/http"
	"os"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

// 关着的来源:不许借、这一轮记一次、不进冷却缺席的名单;开着的来源:许借、什么都不记。
func TestLyricSourceBorrowAllowedNotesOnceAndNeverAsSkipped(t *testing.T) {
	enableOnlyLyricSources(t, lyricSourceLRCLIB, lyricSourceQQ)
	ctx, round := withLyricSourceRound(context.Background())
	ctx, queries := withLyricQueryLog(ctx)
	if !lyricSourceBorrowAllowed(ctx, lyricSourceQQ, sourceBorrowArtistName) {
		t.Fatal("QQ 开着,该许借")
	}
	if got := queries.borrowsOffList(); got != nil {
		t.Fatalf("开着的来源不该留痕: %v", got)
	}
	enableOnlyLyricSources(t, lyricSourceLRCLIB)
	for range 3 {
		if lyricSourceBorrowAllowed(ctx, lyricSourceNetease, sourceBorrowTitleReverse) {
			t.Fatal("网易云关着,不许借")
		}
	}
	for _, c := range [][2]string{
		{lyricSourceQQ, sourceBorrowSongLink}, {lyricSourceAppleMusic, sourceBorrowRecording}, {lyricSourceQQ, sourceBorrowCover},
		{lyricSourceNetease, sourceBorrowAlbumTracks}, {lyricSourceQQ, sourceBorrowIdentity}, {lyricSourceQQ, sourceBorrowArtistName},
	} {
		if lyricSourceBorrowAllowed(ctx, c[0], c[1]) {
			t.Fatalf("%s 关着,不许借(%s)", c[0], c[1])
		}
	}
	want := []string{"applemusic:recording", "netease:album-tracks", "netease:title-reverse", "qq:artist-name", "qq:cover",
		"qq:identity-by-title", "qq:song-link"}
	if got := queries.borrowsOffList(); !slices.Equal(got, want) {
		t.Errorf("留痕 = %v,要 %v(同一项只记一次,按字典序)", got, want)
	}
	if queries.noteBorrowOff("netease:title-reverse") {
		t.Error("同一轮同一项第二次记不算头一次(日志只打一行)")
	}
	if got := round.skippedSources(); len(got) != 0 {
		t.Errorf("关着的来源不该进冷却缺席的名单: %v", got)
	}
	if got := round.statsSkips(); len(got) != 0 {
		t.Errorf("关着的来源不该进各源近况统计的没问到名单: %v", got)
	}
	// 没挂收集器(命令行、外围字段那一段)照样判,只是不记。
	if lyricSourceBorrowAllowed(context.Background(), lyricSourceNetease, sourceBorrowTitleReverse) {
		t.Error("没挂收集器时关着的来源同样不许借")
	}
	var none *lyricQueryLog
	if !none.noteBorrowOff("x:y") || none.borrowsOffList() != nil {
		t.Error("nil 收集器:不记,每次都算头一次")
	}
}

// 冷却中的来源不算关着:借用只认开关。
func TestLyricSourceBorrowAllowedIgnoresCooling(t *testing.T) {
	enableOnlyLyricSources(t, lyricSourceNetease)
	saved := sharedLyricSourceBreaker()
	t.Cleanup(func() { setSharedLyricSourceBreaker(saved) })
	coolingBreakerFor(t, lyricProviders().descriptor(lyricSourceNetease), true)
	ctx, queries := withLyricQueryLog(context.Background())
	if !lyricSourceBorrowAllowed(ctx, lyricSourceNetease, sourceBorrowTitleReverse) {
		t.Error("网易云开着、在冷却:照常许借")
	}
	if got := queries.borrowsOffList(); got != nil {
		t.Errorf("冷却不留「关着没查」的痕: %v", got)
	}
}

// seedStorefrontTitle:区服遍历对这首歌的两样缓存都放上(署名空、曲名 canonical),标题反查的第三条路直接回、不打 iTunes。
func seedStorefrontTitle(t *testing.T, artist, album, title, canonical string) {
	t.Helper()
	key := normLoose(artist) + "|" + normLoose(album)
	appleStorefrontArtistMu.Lock()
	_, hadNames := appleStorefrontArtistCache[key]
	savedNames := appleStorefrontArtistCache[key]
	appleStorefrontArtistCache[key] = nil
	appleStorefrontArtistMu.Unlock()
	titleKey := key + "|" + titleCacheKeyPart(title)
	appleStorefrontTitleMu.Lock()
	savedTitle, hadTitle := appleStorefrontTitleCache[titleKey]
	appleStorefrontTitleCache[titleKey] = canonical
	appleStorefrontTitleMu.Unlock()
	t.Cleanup(func() {
		appleStorefrontArtistMu.Lock()
		if hadNames {
			appleStorefrontArtistCache[key] = savedNames
		} else {
			delete(appleStorefrontArtistCache, key)
		}
		appleStorefrontArtistMu.Unlock()
		appleStorefrontTitleMu.Lock()
		if hadTitle {
			appleStorefrontTitleCache[titleKey] = savedTitle
		} else {
			delete(appleStorefrontTitleCache, titleKey)
		}
		appleStorefrontTitleMu.Unlock()
	})
}

const borrowTestSamples = "[00:01.00]Walking down the avenue tonight\n[00:05.00]Every window keeps a different light\n[00:09.00]tail"

// 标题反查里问网易云的三路(同专辑曲目表、歌手泛搜、按歌词搜)和为它们取的署名别名:网易云关着一路都不调、留痕;开着照调。
func TestTitleReverseSkipsNeteasePathsWhenOff(t *testing.T) {
	savedAlbum, savedSearch, savedAliases, savedLyric := titleReverseAlbumSearch, titleReverseArtistSearch, titleReverseAliases, titleReverseLyricSearch
	t.Cleanup(func() {
		titleReverseAlbumSearch, titleReverseArtistSearch, titleReverseAliases, titleReverseLyricSearch = savedAlbum, savedSearch, savedAliases, savedLyric
	})
	var album, search, lyric, aliases int
	titleReverseAliases = func(context.Context, string) []string { aliases++; return nil }
	titleReverseAlbumSearch = func(context.Context, string, string, string, float64) (string, float64, bool, bool) {
		album++
		return "", 0, false, false
	}
	titleReverseArtistSearch = func(context.Context, string, string, float64) (string, float64, bool) {
		search++
		return "", 0, false
	}
	titleReverseLyricSearch = func(_ context.Context, artists, _ []string, _ float64) (string, string, float64, bool) {
		lyric++
		if len(artists) == 0 {
			return "", "", 0, false
		}
		return "沿街的灯", artists[0], 0.2, true
	}
	const artist, title, albumName = "Borrow Test Artist", "Avenue Lights", "Borrow Test Album"
	seedStorefrontTitle(t, artist, albumName, title, "")
	run := func() (string, string, []string) {
		album, search, lyric, aliases = 0, 0, 0, 0
		ctx, queries := withLyricQueryLog(context.Background())
		got, method, _ := titleReverseLookup(ctx, artist, title, albumName, 200, []string{borrowTestSamples}, "", false)
		return got, method, queries.borrowsOffList()
	}

	enableOnlyLyricSources(t, lyricSourceLRCLIB)
	got, method, noted := run()
	if got != "" || method != "" {
		t.Errorf("网易云关着:三路都不问,查不出更正的曲名,得到 %q (%s)", got, method)
	}
	if album+search+lyric+aliases != 0 {
		t.Errorf("网易云关着:不该调 album=%d search=%d lyric=%d aliases=%d", album, search, lyric, aliases)
	}
	if !slices.Equal(noted, []string{"netease:title-reverse"}) {
		t.Errorf("网易云关着:留痕 = %v", noted)
	}

	enableOnlyLyricSources(t, lyricSourceLRCLIB, lyricSourceNetease)
	got, method, noted = run()
	if got != "沿街的灯" || method != lyricQueryReasonTitleLyrics {
		t.Errorf("网易云开着:照旧走到按歌词搜,得到 %q (%s)", got, method)
	}
	if album == 0 || search == 0 || lyric != 1 || aliases == 0 {
		t.Errorf("网易云开着:三路和署名别名都该问 album=%d search=%d lyric=%d aliases=%d", album, search, lyric, aliases)
	}
	if noted != nil {
		t.Errorf("网易云开着:不留痕,得到 %v", noted)
	}
}

// 同一件事按真实的请求函数、假的传输层数:网易云关着时标题反查一条请求都不发;开着时专辑搜索(type=10)、歌曲搜索(type=1)、
// 按歌词搜(type=1006)都发出去。
func TestTitleReverseSendsNothingToNeteaseWhenOff(t *testing.T) {
	savedAliases := titleReverseAliases
	t.Cleanup(func() { titleReverseAliases = savedAliases })
	titleReverseAliases = func(context.Context, string) []string { return nil }
	const artist, title, albumName = "Borrow Wire Artist", "Avenue Lights", "Borrow Wire Album"
	seedStorefrontTitle(t, artist, albumName, title, "")
	var mu sync.Mutex
	types := map[string]bool{}
	f := withNeteaseFakeReq(t, func(r *http.Request, _ string) (int, string) {
		if tp := r.URL.Query().Get("type"); tp != "" {
			mu.Lock()
			types[tp] = true
			mu.Unlock()
		}
		return http.StatusOK, `{"code":200,"result":{}}`
	})
	total := func() int {
		f.mu.Lock()
		defer f.mu.Unlock()
		n := 0
		for _, v := range f.hits {
			n += v
		}
		return n
	}

	enableOnlyLyricSources(t, lyricSourceLRCLIB)
	if got, _, _ := titleReverseLookup(qqRoundCtx(), artist, title, albumName, 200, []string{borrowTestSamples}, "", false); got != "" {
		t.Errorf("网易云关着:得到 %q", got)
	}
	if n := total(); n != 0 {
		t.Fatalf("网易云关着:一条请求都不该发,发了 %d 条: %v", n, f.hits)
	}

	enableOnlyLyricSources(t, lyricSourceLRCLIB, lyricSourceNetease)
	titleReverseLookup(qqRoundCtx(), artist, title, albumName, 200, []string{borrowTestSamples}, "", false)
	mu.Lock()
	defer mu.Unlock()
	for _, tp := range []string{"10", "1", "1006"} {
		if !types[tp] {
			t.Errorf("网易云开着:type=%s 的搜索该发出去,收到的 type: %v", tp, types)
		}
	}
}

// withQQArtistNameState:QQ 歌手名建议的缓存换成 cache、重试时刻清空、不落盘,用例结束换回原样。
func withQQArtistNameState(t *testing.T, cache map[string]string) {
	t.Helper()
	qqArtistNameMu.Lock()
	savedCache, savedRetry, savedPath, savedDirty := qqArtistNameCache, qqArtistNameRetryAt, qqArtistNamePath, qqArtistNameDirty
	qqArtistNameCache, qqArtistNameRetryAt, qqArtistNamePath = cache, map[string]time.Time{}, ""
	qqArtistNameMu.Unlock()
	savedOnly := artistCanonicalCacheOnly
	artistCanonicalCacheOnly = false
	t.Cleanup(func() {
		qqArtistNameMu.Lock()
		qqArtistNameCache, qqArtistNameRetryAt, qqArtistNamePath, qqArtistNameDirty = savedCache, savedRetry, savedPath, savedDirty
		qqArtistNameMu.Unlock()
		artistCanonicalCacheOnly = savedOnly
	})
}

func fakeHits(mu *sync.Mutex, hits map[string]int) int {
	mu.Lock()
	defer mu.Unlock()
	n := 0
	for _, v := range hits {
		n += v
	}
	return n
}

// QQ 歌手名建议:QQ 关着不发请求、不记「没问成」的重试时刻、留痕,缓存里有的照用;开着照发、记进缓存。
func TestQQArtistNameSuggestionFollowsSwitch(t *testing.T) {
	withQQArtistNameState(t, map[string]string{"Cached Singer": "缓存歌手"})
	f := withQQFake(t, func(target string) (int, string) {
		if strings.HasSuffix(target, "/splcloud/fcgi-bin/smartbox_new.fcg") {
			return http.StatusOK, `{"code":0,"data":{"singer":{"itemlist":[{"name":"陶喆","pic":""}]}}}`
		}
		return http.StatusNotFound, ""
	})

	enableOnlyLyricSources(t, lyricSourceLRCLIB)
	ctx, queries := withLyricQueryLog(context.Background())
	if got := cachedQQArtistCanonicalName(ctx, "David Tao"); got != "" {
		t.Errorf("QQ 关着、缓存里没有:得到 %q", got)
	}
	if got := cachedQQArtistCanonicalName(ctx, "Cached Singer"); got != "缓存歌手" {
		t.Errorf("QQ 关着、缓存里有:照用,得到 %q", got)
	}
	if n := fakeHits(&f.mu, f.hits); n != 0 {
		t.Fatalf("QQ 关着:一条请求都不该发,发了 %d 条: %v", n, f.hits)
	}
	if !slices.Equal(queries.borrowsOffList(), []string{"qq:artist-name"}) {
		t.Errorf("QQ 关着:留痕 = %v", queries.borrowsOffList())
	}
	qqArtistNameMu.Lock()
	_, cached := qqArtistNameCache["David Tao"]
	_, backoff := qqArtistNameRetryAt["David Tao"]
	qqArtistNameMu.Unlock()
	if cached || backoff {
		t.Errorf("QQ 关着:没问,不记结论也不记重试时刻(cached=%v backoff=%v),重新打开后马上能问", cached, backoff)
	}
	// 别名轮、通用歌手名解析两个调用方都走这一处。
	if got := resolveGenericArtistCanonicalNameQQOnly(ctx, "David Tao"); got != "" {
		t.Errorf("QQ 关着:通用歌手名解析的 QQ 那一步同样不问,得到 %q", got)
	}
	if n := fakeHits(&f.mu, f.hits); n != 0 {
		t.Fatalf("QQ 关着:发了 %d 条", n)
	}

	enableOnlyLyricSources(t, lyricSourceLRCLIB, lyricSourceQQ)
	ctx, queries = withLyricQueryLog(context.Background())
	if got := cachedQQArtistCanonicalName(ctx, "David Tao"); got != "陶喆" {
		t.Errorf("QQ 开着:照问,得到 %q", got)
	}
	if n := fakeHits(&f.mu, f.hits); n == 0 {
		t.Error("QQ 开着:该发请求")
	}
	if queries.borrowsOffList() != nil {
		t.Errorf("QQ 开着:不留痕,得到 %v", queries.borrowsOffList())
	}
}

// resolveGenericArtistCanonicalNameQQOnly:通用歌手名解析里 MusicBrainz 那一步按缓存答「没有」,只剩 QQ 那一步。
func resolveGenericArtistCanonicalNameQQOnly(ctx context.Context, artist string) string {
	artistAliasMu.Lock()
	saved, had := artistAliasCache[artist]
	artistAliasCache[artist] = ""
	artistAliasMu.Unlock()
	defer func() {
		artistAliasMu.Lock()
		if had {
			artistAliasCache[artist] = saved
		} else {
			delete(artistAliasCache, artist)
		}
		artistAliasMu.Unlock()
	}()
	return resolveGenericArtistCanonicalName(ctx, artist)
}

// Apple Music 曲库按 ISRC 认录音、按 ISRC 问演唱语言:Apple Music 关着不发请求、不记结论、留痕,已有的结论照用;开着照发。
func TestAppleMusicRecordingLookupsFollowSwitch(t *testing.T) {
	withTestDevToken(t)
	resetOriginTitleState(t)
	reqs := withISRCCatalogFake(t, map[string][]applemusicSong{
		"jp|JPU901900001": {isrcSong("水平線", "back number", 285396)},
		"us|JPU901900001": {isrcSong("Suiheisen", "back number", 285396)},
	})
	want := originRecording{title: "水平線", artist: "back number"}

	enableOnlyLyricSources(t, lyricSourceLRCLIB)
	ctx, queries := withLyricQueryLog(qqRoundCtx())
	if got := appleMusicRecordingByISRC(ctx, "JPU901900001", "jp", 285); got != (originRecording{}) {
		t.Errorf("Apple Music 关着:得到 %+v", got)
	}
	if locale, isrc := appleRecordingLocale(ctx, "JPU901900001", "", 285); locale != "" || isrc != "" {
		t.Errorf("Apple Music 关着:演唱语言不问,得到 %q %q", locale, isrc)
	}
	if got := originRecordingByISRC(ctx, "Suiheisen", "JPU901900001", []string{"jp", "kr"}, 285); got != (originRecording{}) {
		t.Errorf("Apple Music 关着:原产地曲名不问,得到 %+v", got)
	}
	if rs := reqs(); len(rs) != 0 {
		t.Fatalf("Apple Music 关着:一条请求都不该发: %q", rs)
	}
	if !slices.Equal(queries.borrowsOffList(), []string{"applemusic:recording"}) {
		t.Errorf("Apple Music 关着:留痕 = %v", queries.borrowsOffList())
	}
	appleMusicISRCMu.Lock()
	cachedISRC := len(appleMusicISRCCache)
	appleMusicISRCCache["JPU901900009|jp"] = originRecording{title: "花束", artist: "back number"}
	appleMusicISRCMu.Unlock()
	appleRecordingLocaleMu.Lock()
	cachedLocale := len(appleRecordingLocaleCache)
	appleRecordingLocaleCache["isrc:JPU901900009"] = appleRecordingFacts{locale: "ja"}
	appleRecordingLocaleMu.Unlock()
	if cachedISRC != 0 || cachedLocale != 0 {
		t.Errorf("Apple Music 关着:没问,不记结论(isrc=%d locale=%d)", cachedISRC, cachedLocale)
	}
	if got := appleMusicRecordingByISRC(ctx, "JPU901900009", "jp", 250); got.title != "花束" {
		t.Errorf("Apple Music 关着、已有结论:照用,得到 %+v", got)
	}
	if locale, _ := appleRecordingLocale(ctx, "JPU901900009", "", 250); locale != "ja" {
		t.Errorf("Apple Music 关着、已有结论:照用,得到 %q", locale)
	}
	if rs := reqs(); len(rs) != 0 {
		t.Fatalf("读已有的结论不发请求: %q", rs)
	}

	enableOnlyLyricSources(t, lyricSourceLRCLIB, lyricSourceAppleMusic)
	ctx, queries = withLyricQueryLog(qqRoundCtx())
	if got := appleMusicRecordingByISRC(ctx, "JPU901900001", "jp", 285); got != want {
		t.Errorf("Apple Music 开着:照问,得到 %+v", got)
	}
	appleRecordingLocale(ctx, "JPU901900001", "", 285)
	if rs := reqs(); !slices.Contains(rs, "jp|JPU901900001") || !slices.Contains(rs, "us|JPU901900001") {
		t.Errorf("Apple Music 开着:两种查询都该发出去: %q", rs)
	}
	if queries.borrowsOffList() != nil {
		t.Errorf("Apple Music 开着:不留痕,得到 %v", queries.borrowsOffList())
	}
}

// 播放器没报歌手时按歌名认人:QQ 关着不搜、不为它补外围;开着照搜。
func TestInferIdentityByTitleFollowsSwitch(t *testing.T) {
	f := withQQFake(t, func(string) (int, string) { return http.StatusInternalServerError, "" })
	blank := enrichEntry{}

	enableOnlyLyricSources(t, lyricSourceLRCLIB)
	if _, ok := inferIdentityByTitle(qqRoundCtx(), "云盘里的歌", 200); ok {
		t.Error("QQ 关着:认不出")
	}
	if n := fakeHits(&f.mu, f.hits); n != 0 {
		t.Fatalf("QQ 关着:一条请求都不该发,发了 %d 条: %v", n, f.hits)
	}
	if inferredIdentityWorthBackfill(blank, "", "云盘里的歌", 200) {
		t.Error("QQ 关着:认不了,不为它补外围")
	}

	enableOnlyLyricSources(t, lyricSourceLRCLIB, lyricSourceQQ)
	inferIdentityByTitle(qqRoundCtx(), "云盘里的歌", 200)
	if n := fakeHits(&f.mu, f.hits); n == 0 {
		t.Error("QQ 开着:该去搜")
	}
	if !inferredIdentityWorthBackfill(blank, "", "云盘里的歌", 200) {
		t.Error("QQ 开着:没认出来的值得补一次")
	}
}

// QQ 歌曲页链接和专辑、歌手 mid:QQ 关着不搜、不问单曲详情,退到本地拼的搜索链接;缓存里有的照用;开着照发。
func TestQQSongLinkFollowsSwitch(t *testing.T) {
	f := withQQFake(t, func(string) (int, string) { return http.StatusInternalServerError, "" })
	qqURLMu.Lock()
	savedURLs := qqURLCache
	qqURLCache = newLyricResultCache[qqMusicMatch]()
	qqURLCache.put("Cached Band|Cached Song|Cached Album|200", qqMusicMatch{url: qqSongURL("000cached")})
	qqURLMu.Unlock()
	t.Cleanup(func() {
		qqURLMu.Lock()
		qqURLCache = savedURLs
		qqURLMu.Unlock()
	})
	qqSongDetailMu.Lock()
	qqSongDetailCache["000cached"] = qqSongDetailInfo{albumMid: "alb9", singers: []qqSongDetailSinger{{mid: "sg9", name: "某人"}}}
	qqSongDetailMu.Unlock()

	enableOnlyLyricSources(t, lyricSourceLRCLIB)
	if u := qqMusicURL(qqRoundCtx(), "Some Band", "Unknown Song", "Unknown Album", 200); !isQQSearchFallbackURL(u) {
		t.Errorf("QQ 关着、缓存里没有:该是本地拼的搜索链接,得到 %q", u)
	}
	if u := qqMusicURL(qqRoundCtx(), "Cached Band", "Cached Song", "Cached Album", 200); u != qqSongURL("000cached") {
		t.Errorf("QQ 关着、缓存里有:照用,得到 %q", u)
	}
	if am, sm := qqSongCatalogMids(qqRoundCtx(), "000unknown"); am != "" || sm != "" {
		t.Errorf("QQ 关着、没取到过的单曲详情:不问,得到 %q %q", am, sm)
	}
	if am, sm := qqSongCatalogMids(qqRoundCtx(), "000cached"); am != "alb9" || sm != "sg9" {
		t.Errorf("QQ 关着、取到过的单曲详情:照用,得到 %q %q", am, sm)
	}
	if u := qqMusicURL(qqRoundCtx(), "Some Band", "", "Unknown Album", 200); u != "" {
		t.Errorf("没有歌名:没有链接,得到 %q", u)
	}
	if n := fakeHits(&f.mu, f.hits); n != 0 {
		t.Fatalf("QQ 关着:一条请求都不该发,发了 %d 条: %v", n, f.hits)
	}

	enableOnlyLyricSources(t, lyricSourceLRCLIB, lyricSourceQQ)
	if u := qqMusicURL(qqRoundCtx(), "Some Band", "Unknown Song", "Unknown Album", 200); !isQQSearchFallbackURL(u) {
		t.Errorf("QQ 开着、没搜到:同样是搜索链接,得到 %q", u)
	}
	searched := fakeHits(&f.mu, f.hits)
	if searched == 0 {
		t.Error("QQ 开着:该去搜")
	}
	qqSongCatalogMids(qqRoundCtx(), "000unknown")
	if fakeHits(&f.mu, f.hits) == searched {
		t.Error("QQ 开着:该问单曲详情")
	}
}

// QQ 封面兜底:QQ 关着不搜;开着照搜。
func TestQQCoverFallbackFollowsSwitch(t *testing.T) {
	f := withQQFake(t, func(string) (int, string) { return http.StatusInternalServerError, "" })

	enableOnlyLyricSources(t, lyricSourceLRCLIB)
	if cover, _, _ := qqCoverFallback(qqRoundCtx(), "Some Band", "Unknown Song", "Unknown Album"); cover != "" {
		t.Errorf("QQ 关着:没有封面,得到 %q", cover)
	}
	if n := fakeHits(&f.mu, f.hits); n != 0 {
		t.Fatalf("QQ 关着:一条请求都不该发,发了 %d 条: %v", n, f.hits)
	}

	enableOnlyLyricSources(t, lyricSourceLRCLIB, lyricSourceQQ)
	qqCoverFallback(qqRoundCtx(), "Some Band", "Unknown Song", "Unknown Album")
	if n := fakeHits(&f.mu, f.hits); n == 0 {
		t.Error("QQ 开着:该去搜")
	}
}

// QQ 作为歌词源关着时,外围补全不把只有问 QQ 才补得上的三项算缺;别的缺项照旧。
func TestNeedsPeripheralBackfillIgnoresQQItemsWhenDisabled(t *testing.T) {
	long := time.Now().Unix() - int64(enrichPeripheralRetryInterval/time.Second) - 1
	base := enrichEntry{
		AccentColor: "#fff", AppleURL: "a", NeteaseURL: "n", CanonicalArtist: "蔡徐坤", TS: long,
		CoverURL: "https://is1-ssl.mzstatic.com/x.jpg", CoverSource: "apple", CoverAlbum: "KUN",
	}
	noLink, fallbackLink, noMids := base, base, base
	fallbackLink.QQURL = qqSearchFallbackPrefix + "w=x"
	noMids.QQURL = qqSongURL("000abc")
	for name, e := range enrichMapOf(map[string]enrichEntry{"没有链接": noLink, "只有搜索兜底链接": fallbackLink, "缺专辑和歌手 mid": noMids}).all() {
		enableOnlyLyricSources(t, lyricSourceNetease, lyricSourceQQ)
		if !needsPeripheralBackfill(e, "蔡徐坤", "KUN") {
			t.Errorf("%s:QQ 开着,该补", name)
		}
		enableOnlyLyricSources(t, lyricSourceNetease)
		if needsPeripheralBackfill(e, "蔡徐坤", "KUN") {
			t.Errorf("%s:QQ 关着,不该为它补(那几路不问 QQ,补多少轮都不会有)", name)
		}
		e.AppleURL = ""
		if !needsPeripheralBackfill(e, "蔡徐坤", "KUN") {
			t.Errorf("%s:QQ 关着、Apple 链接缺:仍该补", name)
		}
	}
}

// 别名轮「缺读音 / 语种信号」那个触发口:能给这类信号的来源一个都没开着时不触发;开着任何一个照旧。
func TestRomanizationRetryNeedsASignalSourceSwitchedOn(t *testing.T) {
	han := []scoredLyricCandidateResult{{Source: lyricSourceKuwo, Lyrics: "知你其實想找一個水泡救生嗎"}}
	for _, c := range []struct {
		on   []string
		want bool
	}{
		{[]string{lyricSourceKuwo, lyricSourceMigu, lyricSourceDeezer, lyricSourceVibe, lyricSourceGenie, lyricSourcePetitLyrics, lyricSourceZing, lyricSourceMegalobiz, lyricSourceSoda, lyricSourceLyricFind}, false},
		{[]string{lyricSourceKuwo}, false},
		{[]string{lyricSourceKuwo, lyricSourceQQ}, true},
		{[]string{lyricSourceKuwo, lyricSourceKugou}, true},
		{[]string{lyricSourceKuwo, lyricSourceNetease}, true},
		{[]string{lyricSourceKuwo, lyricSourceLRCLIB}, true},
		{[]string{lyricSourceKuwo, lyricSourceAMLL}, true},
		{[]string{lyricSourceKuwo, lyricSourceAppleMusic}, true},
	} {
		enableOnlyLyricSources(t, c.on...)
		if got := needsRomanizationRetry(han); got != c.want {
			t.Errorf("开着 %v:needsRomanizationRetry = %v,要 %v", c.on, got, c.want)
		}
	}
	// 默认全开:照旧触发。
	saved := features()
	t.Cleanup(func() { setFeatures(saved) })
	featuresRef().LyricsSources = nil
	if !needsRomanizationRetry(han) {
		t.Error("默认全开:汉字歌词缺信号照旧触发")
	}
	// 不算一整家的来源(运行时登记的)读得到读音和语种也不算数。
	t.Run("不算一整家的来源不算", func(t *testing.T) {
		reg := wholeSourceRegistry(t)
		d := reg.descriptor(consensusMirrorA)
		if d == nil || d.Assembly == nil || !d.Assembly.Reads.has(fieldRomanization|fieldLanguage) || reg.wholeSource(consensusMirrorA) {
			t.Fatal("用例前提:这个运行时登记的来源读得到读音或语种、不算一整家")
		}
		enableOnlyLyricSources(t, lyricSourceKuwo)
		if lyricProviders().romanizationSignalSourceOn() || needsRomanizationRetry(han) {
			t.Error("只有不算一整家的来源能给信号:不触发")
		}
	})
	// 哪些内置来源算「能给读音或语种信号」:描述符读罗马音或语种的那六个。
	var signal []string
	for _, s := range builtinLyricRegistry().networkNames {
		enableOnlyLyricSources(t, s)
		if lyricProviders().romanizationSignalSourceOn() {
			signal = append(signal, s)
		}
	}
	slices.Sort(signal)
	if want := []string{lyricSourceAMLL, lyricSourceAppleMusic, lyricSourceBetterLyrics, lyricSourceKugou, lyricSourceLRCLIB, lyricSourceNetease, lyricSourceQQ, lyricSourceUnison}; !slices.Equal(signal, want) {
		t.Errorf("能给读音或语种信号的内置来源 = %v,要 %v", signal, want)
	}
}

// 专辑预取退到网易云那一路:网易云关着不搜、不取专辑曲目表;开着照搜。
func TestAlbumTracksNeteaseFallbackFollowsSwitch(t *testing.T) {
	f := withNeteaseFake(t, func(string) (int, string) { return http.StatusOK, `{"code":200,"result":{}}` })
	const player = "com.example.other-player"

	enableOnlyLyricSources(t, lyricSourceLRCLIB)
	if tracks, ok := albumTracks("Prefetch Artist", "Prefetch Song", "Prefetch Album", player); ok || tracks != nil {
		t.Errorf("网易云关着:不预取,得到 %v %v", tracks, ok)
	}
	if n := fakeHits(&f.mu, f.hits); n != 0 {
		t.Fatalf("网易云关着:一条请求都不该发,发了 %d 条: %v", n, f.hits)
	}

	enableOnlyLyricSources(t, lyricSourceLRCLIB, lyricSourceNetease)
	albumTracks("Prefetch Artist", "Prefetch Song", "Prefetch Album", player)
	if n := fakeHits(&f.mu, f.hits); n == 0 {
		t.Error("网易云开着:该去搜这首属于哪张专辑")
	}
}

// 背景人声补取是向胜出的那个源重取歌词:它现在关着就不补。
func TestBackgroundVocalsBackfillSkipsSwitchedOffSource(t *testing.T) {
	e := enrichEntry{Lyrics: bt("[00:01.00]a\n[00:02.00]b"), LyricsSource: lyricSourceAppleMusic}
	enableOnlyLyricSources(t, lyricSourceLRCLIB)
	if needsBackgroundVocalsBackfill(e) {
		t.Error("Apple Music 关着:不向它重取")
	}
	e.LyricsSource = lyricSourceAMLL
	if needsBackgroundVocalsBackfill(e) {
		t.Error("AMLL 关着:不向它重取")
	}
	enableOnlyLyricSources(t, lyricSourceLRCLIB, lyricSourceAMLL)
	if !needsBackgroundVocalsBackfill(e) {
		t.Error("AMLL 开着:照旧补")
	}
}

// 一整轮首次解析:只开一个来源、它什么都没给。借用点一条请求都不向网易云、QQ、Apple Music 曲库发;判决里看得出是来源关着没查;
// 这些来源不进冷却缺席的名单(lyrics_sources_skipped、判决的 sources_skipped),不会被当成该补搜的。
func TestFirstResolveWithSourcesOffBorrowsNothingAndRecordsIt(t *testing.T) {
	setupRescoreTest(t, []string{"deezer"}, nil)
	deezerResolve = func(context.Context, string, string, string, float64, string) deezerResult { return deezerResult{} }
	withQQArtistNameState(t, map[string]string{})
	resetOriginTitleState(t)
	var mu sync.Mutex
	dialed := map[string]int{}
	setSharedLyricSourceTransport(&http.Transport{DialContext: func(_ context.Context, _, addr string) (net.Conn, error) {
		mu.Lock()
		dialed[addr]++
		mu.Unlock()
		return nil, errors.New("offline in tests")
	}})
	enrichMu.Lock()
	savedCache := enrichCache
	enrichCache = newEnrichMap(0)
	enrichMu.Unlock()
	t.Cleanup(func() {
		enrichMu.Lock()
		enrichCache = savedCache
		enrichMu.Unlock()
	})

	e := resolveTrackEnrichment(context.Background(), "", rescoreTestArtist, "Borrow Round Song", "Borrow Round Album", 200, "", nil, lyricsDecisionPathFirstResolve)

	mu.Lock()
	for addr := range dialed {
		host, _, _ := net.SplitHostPort(addr)
		switch lyricSourceOwningHost(host) {
		case lyricSourceNetease, lyricSourceQQ, lyricSourceAppleMusic:
			t.Errorf("来源关着,不该连 %s", addr)
		}
	}
	mu.Unlock()
	d := e.LyricsDecision
	if d == nil {
		t.Fatal("首次解析该留下判决")
	}
	for _, want := range []string{"netease:title-reverse", "qq:artist-name"} {
		if !slices.Contains(d.BorrowsOff, want) {
			t.Errorf("判决的 borrows_off 该有 %q,得到 %v", want, d.BorrowsOff)
		}
	}
	if len(d.SourcesSkipped) != 0 || len(e.LyricsSourcesSkipped) != 0 {
		t.Errorf("关着的来源不该记成冷却缺席: decision=%v entry=%v", d.SourcesSkipped, e.LyricsSourcesSkipped)
	}
	if !isQQSearchFallbackURL(e.QQURL) || e.QQAlbumMid != "" || e.NeteaseURL != "" {
		t.Errorf("QQ 链接该是本地拼的搜索链接、没有 mid、没有网易云链接: qq=%q mid=%q netease=%q", e.QQURL, e.QQAlbumMid, e.NeteaseURL)
	}
	e.TS = time.Now().Unix() - int64(enrichPeripheralRetryInterval/time.Second) - 1
	// 跟 QQ、网易云无关的几项都填上(主色只在配了状态中继时才算缺,别的用例可能配着)。
	e.AppleURL, e.CanonicalArtist, e.AccentColor = "a", "x", "#fff"
	enrichMu.Lock()
	missing := needsPeripheralBackfill(e, rescoreTestArtist, "Borrow Round Album")
	enrichMu.Unlock()
	if missing {
		t.Error("QQ、网易云都关着:搜索兜底链接、没有网易云链接都不算缺,不为它们补外围")
	}
}

// 判决的 borrows_off 在四处写判决的地方都从这一轮的查询记录里取。
func TestBorrowsOffIsWrittenWhereverTheDecisionIs(t *testing.T) {
	read := func(file string) string {
		raw, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		return string(raw)
	}
	enrich := read("enrich.go")
	if n := strings.Count(enrich, "e.LyricsDecision.BorrowsOff = queries.borrowsOffList()"); n != 3 {
		t.Errorf("enrich.go 里首次解析、再查一轮、重评三处都该写 borrows_off,找到 %d 处", n)
	}
	share := read("songentityshare.go")
	for _, needle := range []string{"borrowsOff:     queries.borrowsOffList(),", "d.BorrowsOff = round.borrowsOff"} {
		if !containsCode(share, needle) {
			t.Errorf("songentityshare.go 缺 %q", needle)
		}
	}
}
