package main

import (
	"context"
	"os"
	"slices"
	"strings"
	"testing"
)

// 条目里记着语种就挂到 ctx 上;没记、没有这条时 ctx 上没有。
func TestCachedSongLanguageGoesOnTheContext(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"a|yue|":  {Lyrics: bt("[00:01.00]行"), SongLanguage: songLanguageCantonese},
		"a|cmn|":  {Lyrics: bt("[00:01.00]行"), SongLanguage: songLanguageMandarin},
		"a|nan|":  {Lyrics: bt("[00:01.00]行"), SongLanguage: songLanguageHokkien},
		"a|none|": {Lyrics: bt("[00:01.00]line")},
	}))
	enrichMu.Lock()
	defer enrichMu.Unlock()
	for key, want := range map[string]string{
		"a|yue|": songLanguageCantonese, "a|cmn|": songLanguageMandarin, "a|nan|": songLanguageHokkien, "a|none|": "", "a|missing|": "",
	} {
		if got := knownSongLanguageFrom(withCachedSongLanguageLocked(context.Background(), key)); got != want {
			t.Errorf("%s: got %q, want %q", key, got, want)
		}
	}
	if got := knownSongLanguageFrom(context.Background()); got != "" {
		t.Errorf("没挂过的 ctx 上不该有语种: %q", got)
	}
	// 按这一条目挂的盖过 ctx 上原有的:条目没记语种就是不知道,不沿用别处挂的。
	outer := withKnownSongLanguage(context.Background(), songLanguageCantonese)
	if got := knownSongLanguageFrom(withCachedSongLanguageLocked(outer, "a|none|")); got != "" {
		t.Errorf("条目没记语种时不该沿用 ctx 上原有的: %q", got)
	}
	if got := knownSongLanguageFrom(withCachedSongLanguageLocked(outer, "a|nan|")); got != songLanguageHokkien {
		t.Errorf("条目记的语种盖过 ctx 上原有的: %q", got)
	}
}

// 已知的语种进这一轮的每一次搜索和取词的查询;闸对照的那首歌不带它,条目报的语种跟它不同也照过闸。不知道时查询里是空的。
func TestTwoStageQueryCarriesTheKnownSongLanguage(t *testing.T) {
	run := func(ctx context.Context) (*fakeStageBackend, []string, SourceResult) {
		miss := stageItem("miss")
		miss.Title = "Another Song"
		hit := stageItem("hit")
		hit.Language = songLanguageMandarin
		var fetchQueries []string
		b := &fakeStageBackend{upstream: answeredOK}
		b.search = func(_ context.Context, q *TwoStageQuery) ([]TrackItem, error) {
			if q.Attempt.Index == 1 {
				return []TrackItem{miss}, nil
			}
			return []TrackItem{hit}, nil
		}
		b.fetch = func(_ context.Context, q *TwoStageQuery, _ TrackItem) (*LyricsPayload, error) {
			b.mu.Lock()
			fetchQueries = append(fetchQueries, q.Language)
			b.mu.Unlock()
			return &LyricsPayload{Lines: twoStageLRC}, nil
		}
		result := newStageProvider(b, TwoStageConfig{FetchTop: 1}).Resolve(ctx, stageTestQuery, RoundEnv{})
		return b, fetchQueries, result
	}
	languagesOf := func(b *fakeStageBackend) []string {
		var out []string
		for _, q := range b.queries {
			out = append(out, q.Language)
		}
		return out
	}

	b, fetched, result := run(withKnownSongLanguage(context.Background(), songLanguageHokkien))
	if got := languagesOf(b); !slices.Equal(got, []string{songLanguageHokkien, songLanguageHokkien}) {
		t.Errorf("换写法前后的两次搜索都该带上语种: %q(%v)", got, b.searches())
	}
	if !slices.Equal(fetched, []string{songLanguageHokkien}) {
		t.Errorf("取词的查询该带上语种: %q", fetched)
	}
	if len(b.locals) != 1 || b.locals[0].Language != "" {
		t.Errorf("闸对照的那首歌不带已知的语种: %+v", b.locals)
	}
	if result.lyr != twoStageLRC || result.language != songLanguageMandarin {
		t.Errorf("条目报的语种跟已知的不同也照过闸、照交给排序: lyr=%q language=%q", result.lyr, result.language)
	}

	b, fetched, _ = run(context.Background())
	if got := languagesOf(b); !slices.Equal(got, []string{"", ""}) || !slices.Equal(fetched, []string{""}) {
		t.Errorf("不知道语种时查询里是空的: 搜索 %q 取词 %q", got, fetched)
	}
	// 四种轮次都带,在不在播、是不是后台都一样。
	for round, ctx := range map[string]context.Context{
		twoStageRoundManual:     withManualLyricSearch(context.Background()),
		twoStageRoundQueue:      withPlayerQueueTrack(withBackgroundOutbound(context.Background())),
		twoStageRoundBackground: withBackgroundOutbound(context.Background()),
		twoStageRoundPlaying:    withOnDemandLyricRound(context.Background()),
	} {
		for _, env := range []RoundEnv{{}, {ForPlayingTrack: true}} {
			b := &fakeStageBackend{search: stageSearchReturns(), upstream: answeredOK}
			newStageProvider(b, TwoStageConfig{SelfRequery: true}).Resolve(withKnownSongLanguage(ctx, songLanguageCantonese), stageTestQuery, env)
			if len(b.queries) != 1 || b.queries[0].Round != round || b.queries[0].Language != songLanguageCantonese {
				t.Errorf("轮次 %s(在播=%v)的查询该带上语种: %+v", round, env.ForPlayingTrack, b.queries)
			}
		}
	}
}

// 线上的 query.language:国语 cmn、粤语 yue、台语 nan;不知道、或者是对照表里没有的取值时没有这个键。
func TestPluginWireQueryLanguage(t *testing.T) {
	for language, want := range map[string]string{
		songLanguageMandarin: "cmn", songLanguageCantonese: "yue", songLanguageHokkien: "nan", "": "", "zh": "", "en": "", "YUE": "",
	} {
		wire := pluginWireQuery(&TwoStageQuery{Title: "T", Language: language})
		got, present := wire["language"]
		if want == "" {
			if present {
				t.Errorf("语种 %q:线上不该有 language 键,得到 %v", language, got)
			}
			continue
		}
		if got != want {
			t.Errorf("语种 %q:线上 language=%v,期望 %q", language, got, want)
		}
	}
	// 交出去的写法,脚本原样填回条目的 language 时引擎认得回国语 / 粤语。
	for _, language := range []string{songLanguageMandarin, songLanguageCantonese} {
		if back := pluginSongLanguage(pluginWireLanguage(language)); back != language {
			t.Errorf("%q 写到线上再读回来成了 %q", language, back)
		}
	}
}

// 各查询时机:条目已经有歌词、记着语种的重查(重评、已有歌词的再查一轮、手动重新匹配、共享组重搜)交给两段式来源;
// 补空的条目没有语种,首次解析和周边补全不读条目,都不带。
func TestKnownSongLanguageReachesTwoStageSourcesAtEachMoment(t *testing.T) {
	setupRescoreTest(t, []string{"deezer"}, nil)
	manifest, _, err := parsePluginManifest([]byte(`{"id":"com.example.songlanguage","name":"Song Language Probe","version":"1.0.0",`+
		`"apiVersion":"0.1","hosts":["lyrics.example"],"provides":["line"]}`), pluginManifestOptions{})
	if err != nil {
		t.Fatal(err)
	}
	b := &fakeStageBackend{search: stageSearchReturns(), upstream: answeredOK}
	useDynamicLyricProviders(t, newTwoStageProvider(manifest.descriptor(), b, pluginTwoStageConfig(manifest)))

	const artist, album = rescoreTestArtist, "Some Album"
	old := "[00:05.00]Old line one\n[00:15.00]Old line two"
	seed := func(title string, e enrichEntry) string {
		key := enrichKey(artist, title, album)
		enrichMu.Lock()
		enrichCache = enrichMapOf(map[string]enrichEntry{key: e})
		enrichMu.Unlock()
		b.mu.Lock()
		b.queries = nil
		b.mu.Unlock()
		return key
	}
	// asked:这一个时机里它被问到的每一次搜索带的语种和轮次,去重。
	asked := func(t *testing.T) (languages, rounds []string) {
		t.Helper()
		b.mu.Lock()
		defer b.mu.Unlock()
		if len(b.queries) == 0 {
			t.Fatal("这个时机里两段式来源一次都没被问到")
		}
		for _, q := range b.queries {
			if !slices.Contains(languages, q.Language) {
				languages = append(languages, q.Language)
			}
			if !slices.Contains(rounds, q.Round) {
				rounds = append(rounds, q.Round)
			}
		}
		return languages, rounds
	}
	withLyrics := func(language string) enrichEntry {
		return enrichEntry{Lyrics: bt(old), LyricsSource: "deezer", LyricsScore: 10, SongLanguage: language,
			LyricsScoringVersion: lyricsScoringVersion - 1}
	}

	t.Run("重评", func(t *testing.T) {
		key := seed("Rescore Song", withLyrics(songLanguageCantonese))
		rescoreLyrics(context.Background(), key, artist, "Rescore Song", album, 180)
		if languages, _ := asked(t); !slices.Equal(languages, []string{songLanguageCantonese}) {
			t.Errorf("重评该带上条目里的语种: %q", languages)
		}
	})
	t.Run("已有歌词的再查一轮", func(t *testing.T) {
		e := withLyrics(songLanguageMandarin)
		e.LyricsScoringVersion, e.LyricsScoringRevision = lyricsScoringVersion, lyricsScoringRevision
		key := seed("Upgrade Song", e)
		retryLyricsUpgrade(context.Background(), key, artist, "Upgrade Song", album, 180, false)
		if languages, _ := asked(t); !slices.Equal(languages, []string{songLanguageMandarin}) {
			t.Errorf("已有歌词的再查一轮该带上条目里的语种: %q", languages)
		}
	})
	t.Run("手动重新匹配", func(t *testing.T) {
		key := seed("Manual Song", withLyrics(songLanguageHokkien))
		rescoreLyricsWith(withManualLyricSearch(context.Background()), key, artist, "Manual Song", album, 180, lyricsRescoreOpts{manual: true})
		languages, rounds := asked(t)
		if !slices.Equal(languages, []string{songLanguageHokkien}) || !slices.Equal(rounds, []string{twoStageRoundManual}) {
			t.Errorf("手动重新匹配该带上条目里的语种: %q,轮次 %q", languages, rounds)
		}
	})
	t.Run("共享组重搜", func(t *testing.T) {
		key := seed("Shared Song", withLyrics(songLanguageCantonese))
		searchShareRound(context.Background(), key, artist, "Shared Song", album, 180)
		if languages, _ := asked(t); !slices.Equal(languages, []string{songLanguageCantonese}) {
			t.Errorf("共享组重搜该带上条目里的语种: %q", languages)
		}
	})
	t.Run("补空的条目没有语种", func(t *testing.T) {
		key := seed("Fill Song", enrichEntry{})
		retryLyricsUpgrade(context.Background(), key, artist, "Fill Song", album, 180, true)
		if languages, _ := asked(t); !slices.Equal(languages, []string{""}) {
			t.Errorf("补空不该带语种: %q", languages)
		}
	})
	t.Run("首次解析不读条目", func(t *testing.T) {
		seed("First Song", withLyrics(songLanguageCantonese))
		resolveTrackEnrichment(context.Background(), "", artist, "First Song", album, 180, "", nil, lyricsDecisionPathFirstResolve)
		if languages, _ := asked(t); !slices.Equal(languages, []string{""}) {
			t.Errorf("首次解析手上没有条目,不该带语种: %q", languages)
		}
	})
}

// 手动搜索开搜之前按缓存里的条目给 ctx 挂上语种;重评、再查一轮、共享组重搜是在读条目的那把锁里挂的。
func TestSongLanguageIsAttachedBeforeTheRoundStarts(t *testing.T) {
	read := func(file string) string {
		raw, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		return string(raw)
	}
	cli := read("searchcli.go")
	attach := strings.Index(cli, "searchCtx = withCachedSongLanguageLocked(searchCtx, key)")
	search := strings.Index(cli, "scoredLyricCandidatesStreaming(searchCtx")
	if attach < 0 || search < 0 || attach > search {
		t.Error("search-lyrics 要在开搜之前按缓存给 ctx 挂上语种")
	}
	if n := strings.Count(read("enrich.go"), "\tctx = withCachedSongLanguageLocked(ctx, key)\n\tctx = withCachedYouTubeMusicVideoIDLocked(ctx, key)\n\tenrichMu.Unlock()\n"); n != 2 {
		t.Errorf("enrich.go 里重评和再查一轮各在锁里挂一次语种,找到 %d 处", n)
	}
	if !containsCode(read("songentityshare.go"), "sctx := withCachedSongLanguageLocked(withCachedYouTubeMusicVideoIDLocked(ctx, key), key)\n\tenrichMu.Unlock()") {
		t.Error("共享组重搜要在锁里给 ctx 挂上语种")
	}
	// 读它的只有两段式适配器:内置来源的检索、挑选、打分不拿它。
	entries, err := os.ReadDir(".")
	if err != nil {
		t.Fatal(err)
	}
	var readers []string
	for _, entry := range entries {
		name := entry.Name()
		if !strings.HasSuffix(name, ".go") || strings.HasSuffix(name, "_test.go") || name == "knownsonglanguage.go" {
			continue
		}
		if strings.Contains(read(name), "knownSongLanguageFrom(") {
			readers = append(readers, name)
		}
	}
	if !slices.Equal(readers, []string{"lyrictwostage.go"}) {
		t.Errorf("读已知语种的只该有两段式适配器: %v", readers)
	}
}
