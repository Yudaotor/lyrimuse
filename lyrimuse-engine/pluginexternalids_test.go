package main

import (
	"context"
	"maps"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"sync"
	"testing"
	"testing/synctest"
)

const (
	extTestArtist, extTestTitle, extTestAlbum  = "Lyrimuse测试 Band", "Paper Lanterns", "Fixtures"
	extTestApple, extTestSpotify, extTestVideo = "1440000001", "4uLU6hMCjMI75M1A2tKUQC", "dQw4w9WgXcQ"
)

// usePlaybackTrackIDHints:清空播放侧记下的平台曲目编号,测试完还原。
func usePlaybackTrackIDHints(t *testing.T) {
	t.Helper()
	playbackTrackIDMu.Lock()
	saved := playbackTrackIDHints
	playbackTrackIDHints = map[string]playbackTrackIDs{}
	playbackTrackIDMu.Unlock()
	t.Cleanup(func() {
		playbackTrackIDMu.Lock()
		playbackTrackIDHints = saved
		playbackTrackIDMu.Unlock()
	})
}

// extPlayingEnv:解析在放的那首时交给来源的环境,播放器原样标签是测试用的那一首。
func extPlayingEnv() RoundEnv {
	return RoundEnv{ForPlayingTrack: true, identityArtist: extTestArtist, identityTitle: extTestTitle, identityAlbum: extTestAlbum}
}

var extTestQuery = ProviderQuery{Artist: extTestArtist, Title: extTestTitle, Album: extTestAlbum, SourceTitle: extTestTitle, DurationSecs: 215}

// 清单认的每种键都有读法和形状,多一种少一种都不行。
func TestPlayerTrackIDKeysHaveReadersAndShapes(t *testing.T) {
	readers := slices.Sorted(maps.Keys(playerTrackIDReaders))
	if want := slices.Sorted(slices.Values(pluginExternalIDKeys)); !slices.Equal(readers, want) {
		t.Errorf("有读法的键 %v,清单认的键 %v", readers, want)
	}
	for key, shapes := range map[string]struct{ ok, bad []string }{
		"appleMusic": {[]string{"1", "1440000001", "12345678901234567890"}, []string{"", "-17", "14400a", "123456789012345678901", "1 2", "１２"}},
		"spotify":    {[]string{extTestSpotify}, []string{"", "4uLU6hMCjMI75M1A2tKUQ", "4uLU6hMCjMI75M1A2tKUQC0", "spotify:track:4uLU6hMCjMI75M1A2tKUQC", "4uLU6hMCjMI75M1A2tKU-C", "missing value"}},
		"youtube":    {[]string{extTestVideo, "a-b_c1D2E3F"}, []string{"", "dQw4w9WgXc", "dQw4w9WgXcQQ", "dQw4w9WgX/Q", "dQw4w9 gXcQ"}},
		"netease":    {[]string{"5", "1901371647"}, []string{"", "abc", "19 01", "123456789012345678901", "-5"}},
		"qqMusic":    {[]string{"002bbbbCCCCddd", "0039MnYb"}, []string{"", "short", "002bbbb-CCCddd", "002bbbb CCCddd", strings.Repeat("a", 33)}},
	} {
		for _, id := range shapes.ok {
			if !playerTrackIDShapeOK(key, id) {
				t.Errorf("%s:%q 是该认的形状", key, id)
			}
		}
		for _, id := range shapes.bad {
			if playerTrackIDShapeOK(key, id) {
				t.Errorf("%s:%q 不是这种编号的形状", key, id)
			}
		}
	}
	if playerTrackIDShapeOK("tidal", "12345") || playerTrackIDShapeOK("", extTestSpotify) {
		t.Error("不认识的键一律不给")
	}
}

// 哪种轮次给:只在首轮解析在放的那首或它的待播队列时;不给的轮次连读都不读。知道的才给,形状不对的不给,只读问到的键。
func TestPlayerTrackIDsForRound(t *testing.T) {
	known := map[string]string{"appleMusic": extTestApple, "spotify": extTestSpotify, "youtube": "", "netease": "not-a-number"}
	playing, bg := context.Background(), withBackgroundOutbound(context.Background())
	for name, tc := range map[string]struct {
		ctx     context.Context
		playing bool
		keys    []string
		want    map[string]string
		read    []string
	}{
		"在放的那首":       {playing, true, []string{"appleMusic", "spotify"}, map[string]string{"appleMusic": extTestApple, "spotify": extTestSpotify}, []string{"appleMusic", "spotify"}},
		"待播队列":        {withPlayerQueueTrack(bg), true, []string{"spotify"}, map[string]string{"spotify": extTestSpotify}, []string{"spotify"}},
		"只读问到的键":      {playing, true, []string{"appleMusic"}, map[string]string{"appleMusic": extTestApple}, []string{"appleMusic"}},
		"不知道的键不出现":    {playing, true, []string{"youtube", "spotify"}, map[string]string{"spotify": extTestSpotify}, []string{"youtube", "spotify"}},
		"形状不对的不给":     {playing, true, []string{"netease", "appleMusic"}, map[string]string{"appleMusic": extTestApple}, []string{"netease", "appleMusic"}},
		"一个都不知道":      {playing, true, []string{"youtube", "netease", "qqMusic"}, nil, []string{"youtube", "netease", "qqMusic"}},
		"没问任何键":       {playing, true, nil, nil, nil},
		"不是在播的歌":      {bg, false, []string{"appleMusic", "spotify"}, nil, nil},
		"手动搜索":        {withManualLyricSearch(playing), false, []string{"appleMusic"}, nil, nil},
		"别的歌那一轮":      {withOtherTrackRound(playing), true, []string{"appleMusic"}, nil, nil},
		"别名轮(救急)":     {withLyricQueryReason(playing, lyricQueryReasonAliasRescue), true, []string{"appleMusic"}, nil, nil},
		"别名轮(补缺席的源)":  {withLyricQueryReason(playing, lyricQueryReasonAliasMissing), true, []string{"appleMusic"}, nil, nil},
		"别名轮(罗马音)":    {withLyricQueryReason(playing, lyricQueryReasonAliasRoma), true, []string{"appleMusic"}, nil, nil},
		"歌名拆分轮":       {withLyricQueryReason(playing, lyricQueryReasonTitleSplit), true, []string{"appleMusic"}, nil, nil},
		"翻唱者轮":        {withLyricQueryReason(playing, lyricQueryReasonCoverCredit), true, []string{"appleMusic"}, nil, nil},
		"首位歌手轮":       {withLyricQueryReason(playing, lyricQueryReasonPrimaryVar), true, []string{"appleMusic"}, nil, nil},
		"标题反查轮":       {withLyricQueryReason(playing, lyricQueryReasonTitleAlbum), true, []string{"appleMusic"}, nil, nil},
		"歌名变体轮":       {withLyricQueryReason(playing, lyricQueryReasonTitleVariant), true, []string{"appleMusic"}, nil, nil},
		"按 ISRC 补问的轮": {withLyricQueryReason(playing, lyricQueryReasonISRC), true, []string{"appleMusic"}, nil, nil},
		"待播队列的别名轮":    {withLyricQueryReason(withPlayerQueueTrack(bg), lyricQueryReasonAliasRescue), true, []string{"spotify"}, nil, nil},
	} {
		var read []string
		got := playerTrackIDsForRound(tc.ctx, RoundEnv{ForPlayingTrack: tc.playing}, tc.keys, func(key string) string {
			read = append(read, key)
			return known[key]
		})
		if !reflect.DeepEqual(got, tc.want) {
			t.Errorf("%s:给了 %v,期望 %v", name, got, tc.want)
		}
		if !slices.Equal(read, tc.read) {
			t.Errorf("%s:读了 %v,期望只读 %v", name, read, tc.read)
		}
	}
}

// Apple 目录 id、Spotify 曲目 id:读播放侧按播放器原样标签记下的那一份。换了歌手或歌名的身份对不上;别的歌那一轮不给。
func TestPlayerReportedTrackIDsReadPlaybackHints(t *testing.T) {
	usePlaybackTrackIDHints(t)
	all := pluginExternalIDKeys
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, extPlayingEnv(), all); got != nil {
		t.Fatalf("播放侧什么都没记时不该有编号:%v", got)
	}
	notePlayingAppleCatalogID(extTestArtist, extTestTitle, extTestAlbum, 1440000001)
	notePlayingSpotifyTrackID(extTestArtist, extTestTitle, extTestAlbum, extTestSpotify)
	want := map[string]string{"appleMusic": extTestApple, "spotify": extTestSpotify}
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, extPlayingEnv(), all); !reflect.DeepEqual(got, want) {
		t.Errorf("在放的那首:给了 %v,期望 %v", got, want)
	}
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, extPlayingEnv(), []string{"spotify", "youtube"}); !reflect.DeepEqual(got, map[string]string{"spotify": extTestSpotify}) {
		t.Errorf("只声明了 spotify、youtube:给了 %v", got)
	}
	// 检索词换了、播放器原样标签没换:照原样标签读。
	respelled := ProviderQuery{Artist: "lyrimuse测试 band", Title: "paper lanterns", Album: extTestAlbum, SourceTitle: "paper lanterns", DurationSecs: 215}
	if got := playerReportedTrackIDs(context.Background(), respelled, extPlayingEnv(), all); !reflect.DeepEqual(got, want) {
		t.Errorf("按播放器原样标签读:给了 %v,期望 %v", got, want)
	}
	for name, env := range map[string]RoundEnv{
		"换了歌手":   {ForPlayingTrack: true, identityArtist: "Another Name", identityTitle: extTestTitle, identityAlbum: extTestAlbum},
		"换了歌名":   {ForPlayingTrack: true, identityArtist: extTestArtist, identityTitle: "Paper", identityAlbum: extTestAlbum},
		"换了专辑":   {ForPlayingTrack: true, identityArtist: extTestArtist, identityTitle: extTestTitle, identityAlbum: "Another Album"},
		"没有原样标签": {ForPlayingTrack: true},
		"不是在播的歌": {identityArtist: extTestArtist, identityTitle: extTestTitle, identityAlbum: extTestAlbum},
	} {
		if got := playerReportedTrackIDs(context.Background(), extTestQuery, env, all); got != nil {
			t.Errorf("%s:不该有编号,给了 %v", name, got)
		}
	}
	if got := playerReportedTrackIDs(withOtherTrackRound(context.Background()), extTestQuery, extPlayingEnv(), all); got != nil {
		t.Errorf("别的歌那一轮:不该有编号,给了 %v", got)
	}
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, extPlayingEnv(), []string{"tidal"}); got != nil {
		t.Errorf("引擎不认识的键:不该有编号,给了 %v", got)
	}
}

// videoId:只认播放器这一次报的(播放状态、待播队列带来,挂在 ctx 上);从缓存条目补上的不给,内置来源照旧读得到。
func TestPlayerReportedTrackIDsYouTubeOnlyWhenThePlayerReportedIt(t *testing.T) {
	usePlaybackTrackIDHints(t)
	key := enrichKey(extTestArtist, extTestTitle, extTestAlbum)
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{key: {YouTubeMusicURL: youtubeMusicWatchURL(extTestVideo)}}))
	keys, env := []string{"youtube"}, extPlayingEnv()

	live := withYouTubeMusicVideoID(context.Background(), extTestVideo)
	if got := playerReportedTrackIDs(live, extTestQuery, env, keys); !reflect.DeepEqual(got, map[string]string{"youtube": extTestVideo}) {
		t.Errorf("播放器这一次报的 videoId:给了 %v", got)
	}
	queue := withPlayerQueueTrack(withBackgroundOutbound(live))
	if got := playerReportedTrackIDs(queue, extTestQuery, env, keys); !reflect.DeepEqual(got, map[string]string{"youtube": extTestVideo}) {
		t.Errorf("待播队列带来的 videoId:给了 %v", got)
	}
	enrichMu.Lock()
	cached := withCachedYouTubeMusicVideoIDLocked(context.Background(), key)
	kept := withCachedYouTubeMusicVideoIDLocked(live, key)
	none := withCachedYouTubeMusicVideoIDLocked(context.Background(), "nobody|nothing|")
	enrichMu.Unlock()
	if youTubeMusicVideoIDFrom(cached) != extTestVideo {
		t.Fatal("内置来源照旧读得到从缓存补上的 videoId")
	}
	if got := playerReportedTrackIDs(cached, extTestQuery, env, keys); got != nil {
		t.Errorf("从缓存条目补上的 videoId 不是播放器这一次报的:给了 %v", got)
	}
	if got := playerReportedTrackIDs(kept, extTestQuery, env, keys); !reflect.DeepEqual(got, map[string]string{"youtube": extTestVideo}) {
		t.Errorf("ctx 上本来就有播放器报的 videoId,过一遍缓存那一步之后照给:%v", got)
	}
	if youTubeMusicVideoIDFrom(none) != "" || playerReportedYouTubeMusicVideoID(none) != "" {
		t.Error("缓存里没有这首时 ctx 上不该多出 videoId")
	}
	if got := playerReportedYouTubeMusicVideoID(withYouTubeMusicVideoID(none, extTestVideo)); got != extTestVideo {
		t.Errorf("缓存里没补上东西就不该标成缓存补的:之后挂上的播放器报的 videoId 读成了 %q", got)
	}
	if got := playerReportedTrackIDs(withYouTubeMusicVideoID(context.Background(), "not a video id"), extTestQuery, env, keys); got != nil {
		t.Errorf("形状不对的 videoId 不给:%v", got)
	}
}

// 网易云的歌曲 id:网易云在放、它的播放队列里认出这一首时给(在放的那首和排在后面的都认);别的播放器在放、不是在播的
// 歌、队列里没有、时长对不上都不给。
func TestPlayerReportedTrackIDsNeteaseFromItsPlayQueue(t *testing.T) {
	usePlaybackTrackIDHints(t)
	writeTestNeteaseQueue(t, []testNeteaseSong{
		{title: extTestTitle, album: extTestAlbum, artists: []string{extTestArtist}, durationMS: 215000, id: "1901371647"},
		{title: "Next Up", album: extTestAlbum, artists: []string{extTestArtist}, durationMS: 180000, id: "347230"},
		{title: "Odd Id", album: extTestAlbum, artists: []string{extTestArtist}, durationMS: 180000, id: "abc"},
	})
	keys, env := []string{"netease", "qqMusic", "spotify"}, extPlayingEnv()
	next := ProviderQuery{Artist: extTestArtist, Title: "Next Up", Album: extTestAlbum, SourceTitle: "Next Up", DurationSecs: 180}
	queue := withPlayerQueueTrack(withBackgroundOutbound(context.Background()))

	withPlayingPlayer(t, neteaseMusicBundleID)
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, env, keys); !reflect.DeepEqual(got, map[string]string{"netease": "1901371647"}) {
		t.Errorf("网易云在放的这首:给了 %v", got)
	}
	if got := playerReportedTrackIDs(queue, next, env, keys); !reflect.DeepEqual(got, map[string]string{"netease": "347230"}) {
		t.Errorf("网易云待播队列里的一首:给了 %v", got)
	}
	for name, q := range map[string]ProviderQuery{
		"队列里没有":   {Artist: extTestArtist, Title: "Not Queued", SourceTitle: "Not Queued", DurationSecs: 215},
		"时长对不上":   {Artist: extTestArtist, Title: extTestTitle, Album: extTestAlbum, SourceTitle: extTestTitle, DurationSecs: 300},
		"id 不是数字": {Artist: extTestArtist, Title: "Odd Id", Album: extTestAlbum, SourceTitle: "Odd Id", DurationSecs: 180},
	} {
		if got := playerReportedTrackIDs(context.Background(), q, env, keys); got != nil {
			t.Errorf("%s:不该有编号,给了 %v", name, got)
		}
	}
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, RoundEnv{}, keys); got != nil {
		t.Errorf("不是在播的歌:不该有编号,给了 %v", got)
	}
	setNativeLyricSourcesForPlayer(spotifyBundleID)
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, env, keys); got != nil {
		t.Errorf("别的播放器在放时不读网易云的队列:给了 %v", got)
	}
}

// QQ 音乐的 songmid:QQ 音乐在放、它的播放列表里认出这一首时给;别的播放器在放、时长对不上、没有 songmid 都不给。
func TestPlayerReportedTrackIDsQQMusicFromItsPlayingList(t *testing.T) {
	usePlaybackTrackIDHints(t)
	writeTestQQArchive(t, 0, []testQQSong{
		{title: extTestTitle, album: extTestAlbum, singers: []string{extTestArtist}, duration: 215, mid: "002bbbbCCCCddd"},
		{title: "Next Up", album: extTestAlbum, singers: []string{extTestArtist}, duration: 180, mid: "003eeeeFFFFggg"},
		{title: "No Mid", album: extTestAlbum, singers: []string{extTestArtist}, duration: 180},
	})
	keys, env := []string{"qqMusic", "netease"}, extPlayingEnv()
	next := ProviderQuery{Artist: extTestArtist, Title: "Next Up", Album: extTestAlbum, SourceTitle: "Next Up", DurationSecs: 180}

	withPlayingPlayer(t, qqMusicBundleID)
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, env, keys); !reflect.DeepEqual(got, map[string]string{"qqMusic": "002bbbbCCCCddd"}) {
		t.Errorf("QQ 音乐在放的这首:给了 %v", got)
	}
	if got := playerReportedTrackIDs(withPlayerQueueTrack(withBackgroundOutbound(context.Background())), next, env, keys); !reflect.DeepEqual(got, map[string]string{"qqMusic": "003eeeeFFFFggg"}) {
		t.Errorf("QQ 音乐待播队列里的一首:给了 %v", got)
	}
	for name, q := range map[string]ProviderQuery{
		"时长对不上":      {Artist: extTestArtist, Title: extTestTitle, SourceTitle: extTestTitle, DurationSecs: 300},
		"没有 songmid": {Artist: extTestArtist, Title: "No Mid", SourceTitle: "No Mid", DurationSecs: 180},
		"列表里没有":      {Artist: extTestArtist, Title: "Not Queued", SourceTitle: "Not Queued", DurationSecs: 215},
	} {
		if got := playerReportedTrackIDs(context.Background(), q, env, keys); got != nil {
			t.Errorf("%s:不该有编号,给了 %v", name, got)
		}
	}
	setNativeLyricSourcesForPlayer(neteaseMusicBundleID)
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, env, keys); got != nil {
		t.Errorf("别的播放器在放时不读 QQ 音乐的播放列表:给了 %v", got)
	}
}

// extProbe 是一个假的两段式来源:清单声明了 keys,播放器报的编号照常驻进程那样接(playerReportedTrackIDs)。
type extProbe struct {
	backend  *fakeStageBackend
	provider *twoStageProvider
}

func newExtProbe(t *testing.T, id string, keys []string) *extProbe {
	t.Helper()
	patch := ""
	if len(keys) > 0 {
		patch = `,"externalIds":["` + strings.Join(keys, `","`) + `"]`
	}
	manifest, _, err := parsePluginManifest([]byte(`{"id":"`+id+`","name":"Track ID Probe","version":"1.0.0",`+
		`"apiVersion":"0.1","hosts":["lyrics.example"],"provides":["line"]`+patch+`}`), pluginManifestOptions{})
	if err != nil {
		t.Fatal(err)
	}
	b := &fakeStageBackend{search: stageSearchReturns(), upstream: answeredOK}
	cfg := pluginTwoStageConfig(manifest)
	cfg.ExternalIDs = playerReportedTrackIDs
	return &extProbe{backend: b, provider: newTwoStageProvider(manifest.descriptor(), b, cfg)}
}

// asked:这个时机里它每一次搜索收到的编号(去重,没有记成 "-")和轮次、检索用的歌手;一次都没被问到就失败。
func (p *extProbe) asked(t *testing.T) (ids, rounds, artists []string) {
	t.Helper()
	p.backend.mu.Lock()
	defer p.backend.mu.Unlock()
	if len(p.backend.queries) == 0 {
		t.Fatal("这个时机里这个来源一次都没被问到")
	}
	for _, q := range p.backend.queries {
		got := "-"
		if q.ExternalIDs != nil {
			var parts []string
			for _, key := range slices.Sorted(maps.Keys(q.ExternalIDs)) {
				parts = append(parts, key+"="+q.ExternalIDs[key])
			}
			got = strings.Join(parts, ",")
		}
		for list, v := range map[*[]string]string{&ids: got, &rounds: q.Round, &artists: q.Artist} {
			if !slices.Contains(*list, v) {
				*list = append(*list, v)
			}
		}
	}
	slices.Sort(ids)
	return ids, rounds, artists
}

func (p *extProbe) reset() {
	p.backend.mu.Lock()
	p.backend.queries = nil
	p.backend.mu.Unlock()
}

// 各查询时机:声明了的来源只在首轮解析在放的那首和它的待播队列时收到播放器报的编号;别名轮、已有条目的再查一轮里从缓存
// 补的 videoId、后台补空、全量扫库、手动重新匹配、共享组重搜都不给。没声明的来源什么时机都没有。
func TestPlayerTrackIDsReachDeclaredSourcesOnlyWhileResolvingThePlayingTrack(t *testing.T) {
	setupRescoreTest(t, []string{"deezer"}, nil)
	usePlaybackTrackIDHints(t)
	declared := newExtProbe(t, "com.example.trackids", []string{"spotify", "youtube"})
	plain := newExtProbe(t, "com.example.plain", nil)
	useDynamicLyricProviders(t, declared.provider, plain.provider)

	const artist, album = rescoreTestArtist, "Some Album"
	old := "[00:05.00]Old line one\n[00:15.00]Old line two"
	both := "spotify=" + extTestSpotify + ",youtube=" + extTestVideo
	seed := func(title string, e enrichEntry) string {
		key := enrichKey(artist, title, album)
		enrichMu.Lock()
		enrichCache = enrichMapOf(map[string]enrichEntry{key: e})
		enrichMu.Unlock()
		notePlayingSpotifyTrackID(artist, title, album, extTestSpotify)
		declared.reset()
		plain.reset()
		return key
	}
	withLyrics := func() enrichEntry {
		return enrichEntry{Lyrics: bt(old), LyricsSource: "deezer", LyricsScore: 10, LyricsScoringVersion: lyricsScoringVersion - 1,
			YouTubeMusicURL: youtubeMusicWatchURL(extTestVideo)}
	}
	live := withYouTubeMusicVideoID(context.Background(), extTestVideo)
	expect := func(t *testing.T, wantIDs []string, wantRound string) {
		t.Helper()
		ids, rounds, _ := declared.asked(t)
		if !slices.Equal(ids, wantIDs) || !slices.Equal(rounds, []string{wantRound}) {
			t.Errorf("声明了的来源收到 %q(轮次 %q),期望 %q(轮次 %q)", ids, rounds, wantIDs, wantRound)
		}
		if ids, _, _ := plain.asked(t); !slices.Equal(ids, []string{"-"}) {
			t.Errorf("没声明的来源不该收到任何编号:%q", ids)
		}
	}

	t.Run("首次解析在放的那首", func(t *testing.T) {
		seed("First Song", enrichEntry{})
		resolveTrackEnrichment(live, "", artist, "First Song", album, 180, "", nil, lyricsDecisionPathFirstResolve)
		expect(t, []string{both}, twoStageRoundPlaying)
	})
	t.Run("待播队列", func(t *testing.T) {
		seed("Queued Song", enrichEntry{})
		resolveTrackEnrichment(withPlayerQueueTrack(withBackgroundOutbound(live)), "", artist, "Queued Song", album, 180, "", nil, lyricsDecisionPathFirstResolve)
		expect(t, []string{both}, twoStageRoundQueue)
	})
	t.Run("别名轮", func(t *testing.T) {
		withCachedAliases(t, map[string]string{artist: "Somebody Else"})
		seed("Alias Song", enrichEntry{})
		resolveTrackEnrichment(live, "", artist, "Alias Song", album, 180, "", nil, lyricsDecisionPathFirstResolve)
		declared.backend.mu.Lock()
		defer declared.backend.mu.Unlock()
		rewritten := 0
		for _, q := range declared.backend.queries {
			switch {
			case q.Artist == artist && !reflect.DeepEqual(q.ExternalIDs, map[string]string{"spotify": extTestSpotify, "youtube": extTestVideo}):
				t.Errorf("首轮该带上编号:%v", q.ExternalIDs)
			case q.Artist != artist:
				rewritten++
				if q.ExternalIDs != nil {
					t.Errorf("换了歌手(%q)的补查轮不该带编号:%v", q.Artist, q.ExternalIDs)
				}
			}
		}
		if rewritten == 0 {
			t.Fatal("这个时机里没有跑到换了歌手的补查轮")
		}
	})
	t.Run("已有条目的再查一轮只给播放侧记下的", func(t *testing.T) {
		e := withLyrics()
		e.LyricsScoringVersion, e.LyricsScoringRevision = lyricsScoringVersion, lyricsScoringRevision
		key := seed("Upgrade Song", e)
		retryLyricsUpgrade(context.Background(), key, artist, "Upgrade Song", album, 180, false)
		expect(t, []string{"spotify=" + extTestSpotify}, twoStageRoundPlaying)
	})
	t.Run("后台补空", func(t *testing.T) {
		key := seed("Fill Song", enrichEntry{YouTubeMusicURL: youtubeMusicWatchURL(extTestVideo)})
		retryLyricsUpgrade(withBackgroundOutbound(context.Background()), key, artist, "Fill Song", album, 180, true)
		expect(t, []string{"-"}, twoStageRoundBackground)
	})
	t.Run("全量扫库", func(t *testing.T) {
		key := seed("Rescan Song", withLyrics())
		rescoreLyrics(withOtherTrackRound(withBackgroundOutbound(context.Background())), key, artist, "Rescan Song", album, 180)
		expect(t, []string{"-"}, twoStageRoundBackground)
	})
	t.Run("手动重新匹配", func(t *testing.T) {
		key := seed("Manual Song", withLyrics())
		rescoreLyricsWith(withManualLyricSearch(live), key, artist, "Manual Song", album, 180, lyricsRescoreOpts{manual: true})
		expect(t, []string{"-"}, twoStageRoundManual)
	})
	t.Run("共享组重搜", func(t *testing.T) {
		key := seed("Shared Song", withLyrics())
		searchShareRound(live, key, artist, "Shared Song", album, 180)
		expect(t, []string{"-"}, twoStageRoundPlaying)
	})
}

// 接线:常驻进程的总管给加载的插件接上播放器报的编号,一次性子命令(手动搜索、设置页「测试」)不接;试跑命令只用命令行给的。
func TestPlayerTrackIDsAreWiredOnlyIntoTheResidentManager(t *testing.T) {
	loader := readSource(t, "pluginloader.go")
	// body:从这个函数的签名到它收尾的那个花括号。
	body := func(signature string) string {
		i := strings.Index(loader, signature)
		if i < 0 {
			t.Fatalf("pluginloader.go 里没有 %s", signature)
		}
		end := strings.Index(loader[i:], "\n}\n")
		if end < 0 {
			t.Fatalf("pluginloader.go 的 %s 没有收尾", signature)
		}
		return loader[i : i+end]
	}
	if countCode(loader, "m.trackIDs = playerReportedTrackIDs") != 1 || !containsCode(body("func startLyricPlugins("), "m.trackIDs = playerReportedTrackIDs\n\tm.reconcile()") {
		t.Error("pluginloader.go:只有 startLyricPlugins 在第一遍登记之前接上 playerReportedTrackIDs")
	}
	if !containsCode(body("func (m *lyricPluginManager) newLoadedPlugin("), "provider.cfg.ExternalIDs = m.trackIDs") {
		t.Error("pluginloader.go:加载的插件从总管拿编号的来路")
	}
	files, err := os.ReadDir(".")
	if err != nil {
		t.Fatal(err)
	}
	entries := map[string]int{}
	for _, f := range files {
		name := f.Name()
		if !strings.HasSuffix(name, ".go") || strings.HasSuffix(name, "_test.go") {
			continue
		}
		if n := countCode(readSource(t, name), "playerReportedTrackIDs("); n > 0 {
			entries[name] = n
		}
	}
	// 带括号的只有它自己的定义;接线那一处是把函数当值交出去,上面已经钉了只有一处。
	if want := map[string]int{"pluginexternalids.go": 1}; !maps.Equal(entries, want) {
		t.Errorf("调用 playerReportedTrackIDs 的非测试文件 %v,期望只有它自己的定义 %v:别处不读播放器报的编号", entries, want)
	}
	if m := newLyricPluginManager(t.TempDir(), "", ""); m.trackIDs != nil {
		t.Error("新建的总管默认不给编号")
	}

	// 三个入口各登记一遍,看登记上去的那个来源接没接编号的来路。
	useFreshOutboundState(t)
	dir := t.TempDir()
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	saved := pluginHostExecutablePath
	pluginHostExecutablePath = func() (string, error) { return "/fake/" + pluginHostBinaryName, nil }
	t.Cleanup(func() {
		pluginHostExecutablePath = saved
		_ = setDynamicLyricProviders(nil)
	})
	pluginFixture{id: "com.example.ids", manifest: map[string]any{"externalIds": []any{"spotify"}}}.install(t, filepath.Join(dir, pluginsDirName), "")
	setFeatureForTest(t, func(f *featureFlags) {
		f.LyricPlugins = lyricPluginSettings{On: pluginsOn("com.example.ids")}
	})
	wired := func() bool {
		t.Helper()
		source, _ := lyricProviders().provider("plugin:com.example.ids").(*dynamicLyricSource)
		if source == nil {
			t.Fatalf("这个入口没把插件登记上:%v", registeredPlugins())
		}
		p, ok := source.inner.(*twoStageProvider)
		if !ok || !slices.Equal(p.cfg.ExternalIDKeys, []string{"spotify"}) {
			t.Fatalf("登记上去的该是声明了 spotify 的两段式来源:%T", source.inner)
		}
		return p.cfg.ExternalIDs != nil
	}
	for name, observe := range map[string]bool{"手动搜索": true, "设置页「测试」": false} {
		stop := loadLyricPluginsOnce(observe)
		if wired() {
			t.Errorf("%s 的子命令不该接播放器报的编号", name)
		}
		stop()
	}
	stopDaemon := startLyricPlugins(context.Background())
	if !wired() {
		t.Error("常驻进程登记的插件该接上播放器报的编号")
	}
	stopDaemon()
	manifest := rpcTestManifest(t, map[string]any{"externalIds": []string{"spotify"}})
	if p := newPluginLyricProvider(newPluginSource(manifest, "", nil, pluginHostServices{}, pluginEngineLimits{})); p.cfg.ExternalIDs != nil || !slices.Equal(p.cfg.ExternalIDKeys, []string{"spotify"}) {
		t.Error("光建一个来源不接编号的来路,只记下清单声明的键")
	}
}

// 整条路:常驻进程那样接的总管,声明并确认过的插件在解析在放的那首时线上收到 query.externalIds,只有声明的键;没声明的插件
// 线上没有这个字段;清单比确认过的多要一种的不加载。脚本在条目和歌词里夹带的编号不进结果。
func TestLyricPluginsReceiveDeclaredTrackIDsOnTheWire(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		usePlaybackTrackIDHints(t)
		var mu sync.Mutex
		queries := map[string][]map[string]any{}
		mp := newManagedPlugins(t, sourceScript{call: func(p *rpcPeer, request map[string]any) {
			params, _ := request["params"].(map[string]any)
			query, _ := params["query"].(map[string]any)
			artist, _ := query["artist"].(string)
			mu.Lock()
			queries[artist] = append(queries[artist], query)
			mu.Unlock()
			p.reply(request, map[string]any{"items": []any{map[string]any{
				"id": "1", "title": extTestTitle, "artist": artist, "album": extTestAlbum, "durationSecs": 215,
				"externalIds": map[string]any{"netease": "123"}, "trackIDs": []any{"123"}, "isrc": "USRC17607839",
				"lyrics": map[string]any{"lines": twoStageLRC, "externalIds": map[string]any{"qqMusic": "002bbbbCCCCddd"}, "trackIDs": []any{"9"}},
			}}})
		}})
		mp.manager.trackIDs = playerReportedTrackIDs
		pluginFixture{id: "com.example.declared", manifest: map[string]any{"externalIds": []any{"spotify", "youtube"}}}.install(t, mp.root, "")
		pluginFixture{id: "com.example.plain"}.install(t, mp.root, "")
		pluginFixture{id: "com.example.wider", manifest: map[string]any{"externalIds": []any{"spotify", "appleMusic"}},
			meta: map[string]any{"externalIds": []any{"spotify"}}}.install(t, mp.root, "")
		mp.switchOn("com.example.declared", "com.example.plain", "com.example.wider")
		mp.manager.reconcile()
		if got := registeredPlugins(); !slices.Equal(got, []string{"plugin:com.example.declared", "plugin:com.example.plain"}) {
			t.Fatalf("登记的来源 %v:清单比确认过的多要一种编号的不该加载", got)
		}
		if e := mp.entry("com.example.wider"); e.State != "not_loaded" || e.Reason != pluginNotLoadedWiderExternalIDs {
			t.Errorf("多要编号的那个:%+v", e)
		}

		notePlayingAppleCatalogID(extTestArtist, extTestTitle, extTestAlbum, 1440000001)
		notePlayingSpotifyTrackID(extTestArtist, extTestTitle, extTestAlbum, extTestSpotify)
		ask := func(source, artist string, ctx context.Context, env RoundEnv) SourceResult {
			q := extTestQuery
			q.Artist = artist
			p := lyricProviders().provider(source)
			return sealProviderResult(p.Descriptor(), p.Resolve(ctx, q, env.grantedTo(p.Descriptor())))
		}
		got := ask("plugin:com.example.declared", extTestArtist, context.Background(), extPlayingEnv())
		ask("plugin:com.example.plain", "plain", context.Background(), extPlayingEnv())
		ask("plugin:com.example.declared", "background", withBackgroundOutbound(context.Background()), RoundEnv{identityArtist: extTestArtist, identityTitle: extTestTitle, identityAlbum: extTestAlbum})
		ask("plugin:com.example.declared", "alias", withLyricQueryReason(context.Background(), lyricQueryReasonAliasRescue), extPlayingEnv())
		synctest.Wait()

		mu.Lock()
		defer mu.Unlock()
		for artist, want := range map[string]any{
			extTestArtist: map[string]any{"spotify": extTestSpotify}, "plain": nil, "background": nil, "alias": nil,
		} {
			if len(queries[artist]) == 0 {
				t.Fatalf("%s:脚本没收到这一次查询", artist)
			}
			for _, query := range queries[artist] {
				ids, present := query["externalIds"]
				if want == nil && present {
					t.Errorf("%s:线上不该有 externalIds,收到 %v", artist, ids)
				}
				if want != nil && !reflect.DeepEqual(ids, want) {
					t.Errorf("%s:线上的 externalIds 是 %v,期望 %v", artist, ids, want)
				}
			}
		}
		if got.lyr == "" {
			t.Fatal("声明了的来源该交回歌词")
		}
		if got.trackIDs != nil || !reflect.DeepEqual(got.ne, neteaseInfo{}) || !reflect.DeepEqual(got.amll, amllResult{}) || got.identityFromLocalClient {
			t.Errorf("脚本夹带的编号不进结果:trackIDs %v、ne %+v、amll %+v", got.trackIDs, got.ne, got.amll)
		}
	})
}
