package main

import (
	"context"
	"reflect"
	"slices"
	"strings"
	"testing"
	"testing/synctest"
)

const isrcTestCode, isrcTestOther = "USRC17607839", "JPU902104759"

// usePlaybackISRC:播放侧记着 extTestArtist / extTestTitle / extTestAlbum 这一首是 Spotify 的 extTestSpotify,
// 客户端缓存里它的 ISRC 是 code。测完还原。
func usePlaybackISRC(t *testing.T, code string) {
	t.Helper()
	usePlaybackTrackIDHints(t)
	spotifyISRCMu.Lock()
	savedHits := spotifyISRCHits
	spotifyISRCHits = map[string]string{extTestSpotify: code}
	spotifyISRCMu.Unlock()
	t.Cleanup(func() {
		spotifyISRCMu.Lock()
		spotifyISRCHits = savedHits
		spotifyISRCMu.Unlock()
	})
	notePlayingSpotifyTrackID(extTestArtist, extTestTitle, extTestAlbum, extTestSpotify)
}

// 引擎为这一轮知道的 ISRC 怎么进查询:播放器报的优先(按播放器原样标签查,别的歌那一轮没有),其次是按 ISRC 补取那一轮
// 挂在 ctx 上的;形状不对、占位符样式的不给;不知道就没有。闸对照的那首歌带同一个值,换写法之后的搜索和取词也带。
func TestTwoStageQueryCarriesTheRecordingISRC(t *testing.T) {
	usePlaybackISRC(t, isrcTestCode)
	other := ProviderQuery{Artist: "Somebody", Title: "Unknown Song", SourceTitle: "Unknown Song", DurationSecs: 200}
	for name, tc := range map[string]struct {
		ctx  context.Context
		q    ProviderQuery
		want string
	}{
		"播放器报的": {context.Background(), extTestQuery, isrcTestCode},
		"待播队列":  {withPlayerQueueTrack(withBackgroundOutbound(context.Background())), extTestQuery, isrcTestCode},
		"别的歌那一轮不读播放器报的":  {withOtherTrackRound(context.Background()), extTestQuery, ""},
		"播放器报的盖过 ctx 上的": {withRecordingISRC(context.Background(), isrcTestOther), extTestQuery, isrcTestCode},
		"按 ISRC 补取那一轮挂的": {withLyricQueryReason(withRecordingISRC(context.Background(), isrcTestOther), lyricQueryReasonISRC), other, isrcTestOther},
		"写法带连字符的归一":      {withRecordingISRC(context.Background(), "jp-u90-21-04759"), other, isrcTestOther},
		"形状不对的不给":        {withRecordingISRC(context.Background(), "not-an-isrc"), other, ""},
		"占位符样式的不给":       {withRecordingISRC(context.Background(), "ZZZZZ9999999"), other, ""},
		"不知道":            {context.Background(), other, ""},
	} {
		b := &fakeStageBackend{search: stageSearchReturns(), upstream: answeredOK}
		newStageProvider(b, TwoStageConfig{SelfRequery: true}).Resolve(tc.ctx, tc.q, RoundEnv{})
		if len(b.queries) != 1 || b.queries[0].ISRC != tc.want || b.locals[0].ISRC != tc.want {
			t.Errorf("%s:查询里的 ISRC %q、闸对照的 %q,期望 %q", name, b.queries[0].ISRC, b.locals[0].ISRC, tc.want)
		}
	}

	// 换写法之后的每一次搜索、取词带的是同一个值。
	b := &fakeStageBackend{upstream: answeredOK}
	calls := 0
	b.search = func(context.Context, *TwoStageQuery) ([]TrackItem, error) {
		if calls++; calls == 1 {
			return nil, nil
		}
		return []TrackItem{{ID: "1", Title: extTestTitle, Artist: extTestArtist, DurationSecs: 215}}, nil
	}
	var fetched []string
	b.fetch = func(_ context.Context, q *TwoStageQuery, _ TrackItem) (*LyricsPayload, error) {
		fetched = append(fetched, q.ISRC)
		return &LyricsPayload{Lines: twoStageLRC}, nil
	}
	newStageProvider(b, TwoStageConfig{}).Resolve(context.Background(), extTestQuery, RoundEnv{})
	if len(b.queries) != 2 || b.queries[0].ISRC != isrcTestCode || b.queries[1].ISRC != isrcTestCode || !slices.Equal(fetched, []string{isrcTestCode}) {
		t.Errorf("换写法前后的搜索 %d 次、取词收到 %q:每一次都该带 %q", len(b.queries), fetched, isrcTestCode)
	}
}

// 闸:引擎知道 ISRC、条目报的是同一个时,歌名、歌手、版本不比,语种和时长照比;条目没报、报的是另一个、引擎不知道时照旧。
func TestTwoStageGateTrustsAMatchingISRC(t *testing.T) {
	local := twoStageTrack{Title: "君に夢中", Artist: "宇多田ヒカル", Album: "BADモード", DurationSecs: 258, ISRC: isrcTestOther}
	romanized := TrackItem{ID: "1", Title: "Kimini Muchuu", Artist: "Hikaru Utada", DurationSecs: 258, ISRC: isrcTestOther}
	with := func(edit func(*TrackItem)) TrackItem {
		it := romanized
		edit(&it)
		return it
	}
	unknown := local
	unknown.ISRC = ""
	cantonese := local
	cantonese.Language = songLanguageCantonese
	for name, tc := range map[string]struct {
		local  twoStageTrack
		item   TrackItem
		reason string
	}{
		"同一个 ISRC、另一种文字的写法":  {local, romanized, ""},
		"条目的写法带连字符和小写":       {local, with(func(it *TrackItem) { it.ISRC = "jp-u90-21-04759" }), ""},
		"同一个 ISRC、条目标着现场版":   {local, with(func(it *TrackItem) { it.Title = "Kimini Muchuu (Live)" }), ""},
		"同一个 ISRC、条目没给时长":    {local, with(func(it *TrackItem) { it.DurationSecs = 0 }), ""},
		"同一个 ISRC、时长差得远":     {local, with(func(it *TrackItem) { it.DurationSecs = 330 }), gateReasonDuration},
		"同一个 ISRC、语种不同":      {cantonese, with(func(it *TrackItem) { it.Language = songLanguageMandarin }), gateReasonLanguage},
		"条目报的是另一个 ISRC":      {local, with(func(it *TrackItem) { it.ISRC = isrcTestCode }), gateReasonTitle},
		"条目没报 ISRC":          {local, with(func(it *TrackItem) { it.ISRC = "" }), gateReasonTitle},
		"条目报的不是 ISRC 的形状":    {local, with(func(it *TrackItem) { it.ISRC = "x" }), gateReasonTitle},
		"引擎不知道 ISRC":         {unknown, romanized, gateReasonTitle},
		"引擎不知道、条目也没报":        {unknown, with(func(it *TrackItem) { it.ISRC = "" }), gateReasonTitle},
		"歌名对得上、ISRC 是另一个也照过": {local, with(func(it *TrackItem) { it.Title, it.Artist, it.ISRC = local.Title, local.Artist, isrcTestCode }), ""},
		"同一个 ISRC、歌名对歌手不对":   {local, with(func(it *TrackItem) { it.Title, it.Artist = local.Title, "Someone Else" }), ""},
		"另一个 ISRC、歌名对歌手不对":   {local, with(func(it *TrackItem) { it.Title, it.Artist, it.ISRC = local.Title, "Someone Else", isrcTestCode }), gateReasonArtist},
		"另一个 ISRC、名字对但是现场版":  {local, with(func(it *TrackItem) { it.Title, it.Artist, it.ISRC = local.Title+" (Live)", local.Artist, isrcTestCode }), gateReasonVersion},
	} {
		ok, reason := twoStageGate(tc.local, tc.item)
		if reason != tc.reason || ok != (tc.reason == "") {
			t.Errorf("%s:过闸=%v 卡在 %q,期望卡在 %q", name, ok, reason, tc.reason)
		}
	}
}

// 整个任务:后端按 ISRC 找到的条目是另一种文字的写法,凭 ISRC 过闸、交出歌词;引擎不知道 ISRC 时同一条过不了。
func TestTwoStageSourceFindsARecordingByISRC(t *testing.T) {
	item := TrackItem{ID: "9", Title: "Kimini Muchuu", Artist: "Hikaru Utada", DurationSecs: 258, ISRC: isrcTestOther,
		Lyrics: &LyricsPayload{Lines: twoStageLRC}}
	q := ProviderQuery{Artist: "宇多田ヒカル", Title: "君に夢中", Album: "BADモード", SourceTitle: "君に夢中", DurationSecs: 258}
	b := &fakeStageBackend{search: stageSearchReturns(item), upstream: answeredOK}
	p := newStageProvider(b, TwoStageConfig{SelfRequery: true})
	if r := p.Resolve(context.Background(), q, RoundEnv{}); r.lyr != "" {
		t.Errorf("引擎不知道 ISRC 时这一条不该过闸:%+v", r)
	}
	r := p.Resolve(withLyricQueryReason(withRecordingISRC(context.Background(), isrcTestOther), lyricQueryReasonISRC), q, RoundEnv{})
	if r.lyr == "" || r.matchTitle != "Kimini Muchuu" || r.isrc != isrcTestOther {
		t.Errorf("凭 ISRC 该过闸、交出歌词:%+v", r)
	}
}

// 线上:知道才有 isrc 这个键。
func TestPluginWireQueryISRC(t *testing.T) {
	if wire := pluginWireQuery(&TwoStageQuery{ISRC: isrcTestCode}); wire["isrc"] != isrcTestCode {
		t.Errorf("线上的 isrc 是 %v,期望 %q", wire["isrc"], isrcTestCode)
	}
	if _, present := pluginWireQuery(&TwoStageQuery{})["isrc"]; present {
		t.Error("不知道 ISRC 时线上不该有这个键")
	}
}

// 清单的 isrcLookup:写 true 的来源登记成按 ISRC 直取、参加按 ISRC 补取那一轮;没写、写 false 的不参加;不是布尔值的拒绝。
// 它报的 ISRC 照旧不记。
func TestPluginManifestISRCLookup(t *testing.T) {
	manifest := func(patch string) (*pluginManifest, error) {
		m, _, err := parsePluginManifest([]byte(`{"id":"com.example.isrc","name":"ISRC Probe","version":"1.0.0",`+
			`"apiVersion":"0.1","hosts":["lyrics.example"],"provides":["line"]`+patch+`}`), pluginManifestOptions{})
		return m, err
	}
	for patch, want := range map[string]ISRCLookupMode{
		``: isrcLookupNone, `,"isrcLookup":false`: isrcLookupNone, `,"isrcLookup":null`: isrcLookupNone, `,"isrcLookup":true`: isrcLookupDirect,
	} {
		m, err := manifest(patch)
		if err != nil {
			t.Fatalf("%q:%v", patch, err)
		}
		d := m.descriptor()
		if m.ISRCLookup != (want == isrcLookupDirect) || d.ISRCLookup != want || d.ISRCAuthority {
			t.Errorf("%q:清单 %v、描述符 %v(记录权 %v),期望 %v", patch, m.ISRCLookup, d.ISRCLookup, d.ISRCAuthority, want)
		}
	}
	for _, patch := range []string{`,"isrcLookup":"yes"`, `,"isrcLookup":1`, `,"isrcLookup":["isrc"]`} {
		var invalid *pluginManifestError
		if _, err := manifest(patch); !asManifestError(err, &invalid) || invalid.Rule != pluginManifestRuleISRCLookup || invalid.Field != "isrcLookup" {
			t.Errorf("%q:该按 %s 拒绝,得到 %v", patch, pluginManifestRuleISRCLookup, err)
		}
	}
	if !slices.Contains(pluginManifestFields, "isrcLookup") {
		t.Error("isrcLookup 是这一版认的清单字段")
	}
}

func asManifestError(err error, target **pluginManifestError) bool {
	e, ok := err.(*pluginManifestError)
	*target = e
	return ok
}

// isrcProbe:一个假的两段式来源,清单声明没声明 isrcLookup 由 lookup 定。
func newISRCProbe(t *testing.T, id string, lookup bool) *extProbe {
	t.Helper()
	patch := ""
	if lookup {
		patch = `,"isrcLookup":true`
	}
	manifest, _, err := parsePluginManifest([]byte(`{"id":"`+id+`","name":"ISRC Probe","version":"1.0.0",`+
		`"apiVersion":"0.1","hosts":["lyrics.example"],"provides":["line"],"requery":"self"`+patch+`}`), pluginManifestOptions{})
	if err != nil {
		t.Fatal(err)
	}
	b := &fakeStageBackend{search: stageSearchReturns(), upstream: answeredOK}
	return &extProbe{backend: b, provider: newTwoStageProvider(manifest.descriptor(), b, pluginTwoStageConfig(manifest))}
}

// 按 ISRC 补取的计划:声明了 isrcLookup、前面几轮没给出可用候选的运行时来源算进去;没声明的、已经给出可用候选的不算。
// 运行时来源按本地索引参加、要它报的 ISRC 被记下来仍然登记不上。
func TestISRCRetryPlanIncludesSourcesThatDeclareISRCLookup(t *testing.T) {
	builtinSourcesOff(t)
	declared, plain := newISRCProbe(t, "com.example.byisrc", true), newISRCProbe(t, "com.example.byname", false)
	useDynamicLyricProviders(t, declared.provider, plain.provider)
	if !lyricSourceTakesISRC("plugin:com.example.byisrc", isrcTestOther) || lyricSourceTakesISRC("plugin:com.example.byname", isrcTestOther) {
		t.Fatal("声明了 isrcLookup 的来源才按 ISRC 补取")
	}
	if d := lyricProviders().descriptor("plugin:com.example.byisrc"); d.ISRCLookup != isrcLookupDirect || d.ISRCAuthority || d.Privileges != 0 {
		t.Errorf("登记表里那一份:%+v", d)
	}
	apple := scoredLyricCandidateResult{Source: "applemusic", Score: 1169, ISRC: isrcTestOther, SourceReportedDurationSecs: 257, Lyrics: "[00:01.00]a"}
	isrc, sources := isrcRetryPlan(context.Background(), []scoredLyricCandidateResult{apple}, "", 258)
	if isrc != isrcTestOther || !slices.Equal(sources, []string{"plugin:com.example.byisrc"}) {
		t.Errorf("补取计划 %q %v,期望只问声明了的那个", isrc, sources)
	}
	answered := scoredLyricCandidateResult{Source: "plugin:com.example.byisrc", Score: 900, Lyrics: "[00:01.00]a"}
	if isrc, sources := isrcRetryPlan(context.Background(), []scoredLyricCandidateResult{apple, answered}, "", 258); isrc != "" || sources != nil {
		t.Errorf("已经给出可用候选的不再按 ISRC 问:%q %v", isrc, sources)
	}

	for name, mutate := range map[string]func(d *ProviderDescriptor){
		"按本地索引参加":       func(d *ProviderDescriptor) { d.ISRCLookup = isrcLookupIndexed },
		"要它报的 ISRC 被记下": func(d *ProviderDescriptor) { d.ISRCAuthority = true },
		"直取又要记录权":       func(d *ProviderDescriptor) { d.ISRCLookup, d.ISRCAuthority = isrcLookupDirect, true },
	} {
		p := newDynamicStub("dyn:isrc", nil)
		mutate(p.desc)
		err := setDynamicLyricProviders([]LyricProvider{declared.provider, plain.provider, p})
		if rejected, ok := err.(*dynamicSourceError); !ok || rejected.Rule != dynamicSourceRuleISRC {
			t.Errorf("%s:该按 %s 拒绝,得到 %v", name, dynamicSourceRuleISRC, err)
		}
	}
}

// 整轮:一首歌的各轮跑完,Apple Music 的候选报了 ISRC,声明了 isrcLookup 的来源被带着 query.isrc 再问一次、凭 ISRC 交出
// 另一种文字写法的那一条;没声明的来源不被多问,它的查询里也没有这个 ISRC。补取那一轮不带播放器报的曲目编号。
func TestISRCRetryRoundAsksSourcesThatDeclareISRCLookup(t *testing.T) {
	builtinSourcesOff(t)
	usePlaybackTrackIDHints(t)
	declared, plain := newISRCProbe(t, "com.example.byisrc", true), newISRCProbe(t, "com.example.byname", false)
	body := "[00:05.00]一行目\n[00:15.00]二行目\n[00:25.00]三行目\n[00:35.00]四行目\n[00:45.00]五行目\n[02:50.00]最後"
	declared.backend.search = func(_ context.Context, q *TwoStageQuery) ([]TrackItem, error) {
		if q.ISRC != isrcTestOther {
			return nil, nil
		}
		return []TrackItem{{ID: "9", Title: "Kimini Muchuu", Artist: "Hikaru Utada", DurationSecs: 258, ISRC: isrcTestOther,
			Lyrics: &LyricsPayload{Lines: body}}}, nil
	}
	useDynamicLyricProviders(t, declared.provider, plain.provider)

	const artist, title, album = "宇多田ヒカル", "君に夢中", "BADモード"
	_, first := fetchScoredLyricCandidatesStreaming(context.Background(), artist, title, album, 258, nil)
	if hasUsableLyricCandidate(first) {
		t.Fatalf("按名字搜本来就该是空的:%+v", first)
	}
	apple := scoredLyricCandidateResult{Source: "applemusic", Score: 1169, ISRC: isrcTestOther, SourceReportedDurationSecs: 258, Lyrics: body}
	isrc, sources := isrcRetryPlan(context.Background(), append(first, apple), album, 258)
	if isrc != isrcTestOther || !slices.Equal(sources, []string{"plugin:com.example.byisrc"}) {
		t.Fatalf("补取计划 %q %v", isrc, sources)
	}
	declared.reset()
	plain.reset()
	ctx := withLyricQueryReason(withLyricSourceOnly(withRecordingISRC(context.Background(), isrc), sources), lyricQueryReasonISRC)
	_, got := fetchScoredLyricCandidatesStreaming(ctx, artist, title, album, 258, nil)
	if !hasUsableLyricCandidate(got) || got[0].Source != "plugin:com.example.byisrc" || got[0].Title != "Kimini Muchuu" {
		t.Fatalf("挂上 ISRC 之后声明了的来源该给出可用候选:%+v", got)
	}
	declared.backend.mu.Lock()
	asked := slices.Clone(declared.backend.queries)
	declared.backend.mu.Unlock()
	if len(asked) != 1 || asked[0].ISRC != isrcTestOther || asked[0].ExternalIDs != nil {
		t.Errorf("补取那一轮它收到的查询:%+v", asked)
	}
	plain.backend.mu.Lock()
	defer plain.backend.mu.Unlock()
	if len(plain.backend.queries) != 0 {
		t.Errorf("没声明 isrcLookup 的来源补取那一轮不该被问:%+v", plain.backend.queries)
	}
}

// 接线:查询里的 ISRC 只在两段式适配器的 baseQuery 里读,读法是内置来源那一个(lyricSourceISRC);线上的键只由
// pluginWireQuery 写。
func TestQueryISRCIsWiredThroughTheTwoStageAdapter(t *testing.T) {
	stage := readSource(t, "lyrictwostage.go")
	if countCode(stage, "twoStageRoundISRC(") != 2 || !containsCode(stage, "base.ISRC = twoStageRoundISRC(ctx, q)\n\tlocal.ISRC = base.ISRC") {
		t.Error("lyrictwostage.go:baseQuery 读一次 twoStageRoundISRC,查询和闸对照的那首歌带同一个值")
	}
	if !containsCode(stage, "return normalizeISRC(lyricSourceISRC(ctx, q.Artist, q.Title, q.Album))") {
		t.Error("lyrictwostage.go:这一轮的 ISRC 读内置来源那一个读法,过 normalizeISRC")
	}
	if n := countCode(readSource(t, "pluginsource.go"), `wire["isrc"]`); n != 1 {
		t.Errorf("pluginsource.go 写线上 isrc 的地方有 %d 处,期望 1 处", n)
	}
	if !strings.Contains(readSource(t, "pluginmanifest.go"), "d.ISRCLookup = isrcLookupDirect") {
		t.Error("pluginmanifest.go:声明了 isrcLookup 的描述符登记成按 ISRC 直取")
	}
	wire := pluginWireQuery(&TwoStageQuery{ISRC: isrcTestCode, ExternalIDs: map[string]string{"spotify": extTestSpotify}})
	if !reflect.DeepEqual(wire["externalIds"], map[string]string{"spotify": extTestSpotify}) {
		t.Errorf("isrc 和 externalIds 各是各的键:%v", wire)
	}
}

// plugin-test 的 --isrc:给了就放进脚本看到的 query.isrc(归一过的写法),没给时没有这一栏。
func TestPluginTestPassesTheGivenISRC(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		for given, want := range map[string]string{"jp-u90-21-04759": `"` + isrcTestOther + `"`, isrcTestCode: `"` + isrcTestCode + `"`, "": `null`} {
			script := &toolSearchScript{items: func(map[string]any) []any { return []any{} }}
			f := newToolFixture(t, script.script())
			track := toolTrack
			track.ISRC = given
			path := f.write(pluginFixture{id: "org.example.isrc", manifest: map[string]any{"requery": "self"}})
			if _, code := pluginTest(f.env, path, track); code != pluginToolExitOK {
				t.Fatalf("退出码 %d", code)
			}
			query, _ := script.calls[0]["params"].(map[string]any)["query"].(map[string]any)
			if got := string(mustJSON(query["isrc"])); got != want {
				t.Errorf("给 %q:脚本看到 %s,期望 %s", given, got, want)
			}
		}
	})
}
