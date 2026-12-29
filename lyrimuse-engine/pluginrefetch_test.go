package main

import (
	"context"
	"encoding/json"
	"errors"
	"reflect"
	"slices"
	"strings"
	"sync"
	"testing"
	"testing/synctest"
	"time"
)

const (
	refetchTestYRC = "[13719,582](13719,144,0)What\n[15253,680](15253,300,0)Where\n[17000,900](17000,400,0)When\n"
	refetchTestLRC = "[00:13.71]What you doing?\n[00:15.25]Where you at?\n[00:17.00]When are you home?\n"
	refetchTestBG  = "[13719,582](14457,218,0)(What\n[15253,680](16114,227,0)(Where\n"
	refetchTestKey = "plugin:com.example.refetch"
)

// 写 LyricsSource 的地方都同时写 LyricsRefetch(重取记录跟来源同进同出)。
func TestLyricsRefetchWrittenWithSource(t *testing.T) {
	assertWrittenWithLyricsSource(t, "LyricsRefetch")
}

// refetchProbe:一个假的两段式来源,清单声明的 lyricsRevision 是 revision(0 = 没声明)。
type refetchProbe struct {
	*extProbe
	ended []twoStageTaskEnd
	mu    sync.Mutex
}

func newRefetchProbe(t *testing.T, revision int) *refetchProbe {
	t.Helper()
	patch := map[string]any{"id": "com.example.refetch"}
	if revision > 0 {
		patch["lyricsRevision"] = revision
	}
	manifest := rpcTestManifest(t, patch)
	b := &fakeStageBackend{search: stageSearchReturns(), upstream: answeredOK}
	p := &refetchProbe{}
	cfg := pluginTwoStageConfig(manifest)
	cfg.OnTaskEnd = func(end twoStageTaskEnd) {
		p.mu.Lock()
		p.ended = append(p.ended, end)
		p.mu.Unlock()
	}
	p.extProbe = &extProbe{backend: b, provider: newTwoStageProvider(manifest.descriptor(), b, cfg)}
	return p
}

func (p *refetchProbe) outcomes() []string {
	p.mu.Lock()
	defer p.mu.Unlock()
	var out []string
	for _, end := range p.ended {
		out = append(out, end.Outcome.Status)
	}
	return out
}

// refetchItem:协议里的一条(带一个协议不认识的字段),连同它记在条目上的那一份。
func refetchItem(t *testing.T, id string) (TrackItem, string) {
	t.Helper()
	item, ok := (pluginLyricsDecoder{}).item(json.RawMessage(`{"id":"` + id + `","title":"Paper Lanterns","artist":"Lyrimuse Test Band","durationSecs":215,"accessKey":"k-7"}`))
	if !ok {
		t.Fatal("造条目没成")
	}
	return item, pluginRefetchToken(item)
}

// 清单的 lyricsRevision:1 到 1000000 的整数;没写是 0。声明了才给适配器接上记条目、读条目的两个办法。
func TestPluginManifestLyricsRevision(t *testing.T) {
	parse := func(value any) (*pluginManifest, error) {
		raw := map[string]any{"id": "com.example.rev", "name": "Rev", "version": "1.0.0", "apiVersion": pluginAPIVersion,
			"hosts": []string{"lyrics.example"}, "provides": []string{"line"}}
		if value != nil {
			raw["lyricsRevision"] = value
		}
		m, _, err := parsePluginManifest(mustJSON(raw), pluginManifestOptions{})
		return m, err
	}
	for value, want := range map[any]int{nil: 0, 1: 1, 7: 7, pluginMaxLyricsRevision: pluginMaxLyricsRevision} {
		m, err := parse(value)
		if err != nil || m.LyricsRevision != want {
			t.Fatalf("lyricsRevision %v:%v %v", value, m, err)
		}
		cfg := pluginTwoStageConfig(m)
		if cfg.RefetchRevision != want || (cfg.RefetchToken != nil) != (want > 0) || (cfg.RefetchItem != nil) != (want > 0) {
			t.Errorf("lyricsRevision %v:适配器配置 %d、记条目 %v、读条目 %v", value, cfg.RefetchRevision, cfg.RefetchToken != nil, cfg.RefetchItem != nil)
		}
	}
	for _, bad := range []any{0, -1, 1.5, "2", true, pluginMaxLyricsRevision + 1, []int{1}} {
		_, err := parse(bad)
		if invalid, ok := err.(*pluginManifestError); !ok || invalid.Rule != pluginManifestRuleLyricsRevision || invalid.Field != "lyricsRevision" {
			t.Errorf("lyricsRevision %v:该按 %s 拒绝,得到 %v", bad, pluginManifestRuleLyricsRevision, err)
		}
	}
	if !slices.Contains(pluginManifestFields, "lyricsRevision") {
		t.Error("lyricsRevision 是这一版认的清单字段")
	}
}

// 记在条目上的那一份:条目去掉 lyrics 之后的原文(协议不认识的字段照留),太大不记;读回来要是协议里一条合规的条目。
func TestPluginRefetchTokenRoundTrip(t *testing.T) {
	item, token := refetchItem(t, "101")
	if token == "" || !strings.Contains(token, `"accessKey":"k-7"`) || strings.Contains(token, "lyrics") {
		t.Fatalf("记下的那一份:%q", token)
	}
	back, ok := pluginRefetchItem(token)
	if !ok || back.ID != "101" || back.Title != item.Title || back.DurationSecs != 215 || string(pluginItemForFetch(back)) != token {
		t.Errorf("读回来的条目:%+v %v", back, ok)
	}
	big, _ := (pluginLyricsDecoder{}).item(json.RawMessage(`{"id":"1","title":"t","artist":"a","blob":"` + strings.Repeat("x", pluginRefetchItemMaxBytes) + `"}`))
	if pluginRefetchToken(big) != "" {
		t.Error("超过上限的条目不记")
	}
	atLimit := `{"artist":"a","blob":"` + strings.Repeat("x", pluginRefetchItemMaxBytes-len(`{"artist":"a","blob":"","id":"1","title":"t"}`)) + `","id":"1","title":"t"}`
	if len(atLimit) != pluginRefetchItemMaxBytes {
		t.Fatalf("造正好到上限的条目:%d", len(atLimit))
	}
	if exact, _ := (pluginLyricsDecoder{}).item(json.RawMessage(atLimit)); pluginRefetchToken(exact) == "" {
		t.Error("正好到上限的条目照记")
	}
	if pluginRefetchToken(TrackItem{ID: "1", Title: "t"}) != "" {
		t.Error("没有协议原文的条目不记")
	}
	for name, bad := range map[string]string{
		"空的":        "",
		"不是 JSON":   "not json",
		"缺 id":      `{"title":"t","artist":"a"}`,
		"缺歌名":       `{"id":"1","title":"","artist":"a"}`,
		"带着 lyrics": `{"id":"1","title":"t","artist":"a","lyrics":{"plain":"x"}}`,
		"数组":        `[{"id":"1","title":"t","artist":"a"}]`,
		"超过上限的那一份":  `{"id":"1","title":"t","artist":"a","blob":"` + strings.Repeat("x", pluginRefetchItemMaxBytes) + `"}`,
	} {
		if _, ok := pluginRefetchItem(bad); ok {
			t.Errorf("%s:不该读得回来", name)
		}
	}
}

// 适配器什么时候在结果里记下那一条:来源声明了修订号、挑中的那份歌词是经第二段取回来的。搜索结果自带歌词的、没声明的、
// 结论不是找到了的都不记;取了几份时记的是挑中的那一份。
func TestTwoStageResultCarriesTheRefetchRecord(t *testing.T) {
	first, firstToken := refetchItem(t, "101")
	second, secondToken := refetchItem(t, "202")
	inline := first
	inline.Lyrics = &LyricsPayload{Lines: twoStageLRC}
	fetchLines := func(_ context.Context, _ *TwoStageQuery, item TrackItem) (*LyricsPayload, error) {
		if item.ID == "101" {
			return &LyricsPayload{Plain: "plain only"}, nil
		}
		return &LyricsPayload{Lines: twoStageLRC}, nil
	}
	for name, tc := range map[string]struct {
		revision int
		items    []TrackItem
		fetch    func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error)
		want     lyricsRefetchRecord
	}{
		"声明了、取词取回来的":   {3, []TrackItem{second}, fetchLines, lyricsRefetchRecord{Source: refetchTestKey, Item: secondToken, Revision: 3}},
		"取了两份,记挑中的那一份": {3, []TrackItem{first, second}, fetchLines, lyricsRefetchRecord{Source: refetchTestKey, Item: secondToken, Revision: 3}},
		"只有纯文本那一份":     {2, []TrackItem{first}, fetchLines, lyricsRefetchRecord{Source: refetchTestKey, Item: firstToken, Revision: 2}},
		"搜索结果自带歌词":     {3, []TrackItem{inline}, fetchLines, lyricsRefetchRecord{}},
		"没声明修订号":       {0, []TrackItem{second}, fetchLines, lyricsRefetchRecord{}},
		"没找到":          {3, nil, fetchLines, lyricsRefetchRecord{}},
		"标了纯音乐,没有歌词可重取的": {3, []TrackItem{second}, func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) {
			return &LyricsPayload{Instrumental: true}, nil
		}, lyricsRefetchRecord{}},
	} {
		p := newRefetchProbe(t, tc.revision)
		p.backend.search, p.backend.fetch = stageSearchReturns(tc.items...), tc.fetch
		if got := p.provider.Resolve(context.Background(), stageTestQuery, RoundEnv{}); got.refetch != tc.want {
			t.Errorf("%s:结果里记的是 %+v,期望 %+v", name, got.refetch, tc.want)
		}
	}
	// 给了记条目的办法、修订号却是 0 的不记;没给读回条目的办法时报的修订号是 0,也不重取。
	half := newRefetchProbe(t, 3)
	half.provider.cfg.RefetchRevision = 0
	half.backend.search, half.backend.fetch = stageSearchReturns(second), fetchLines
	if got := half.provider.Resolve(context.Background(), stageTestQuery, RoundEnv{}); got.refetch != (lyricsRefetchRecord{}) || got.lyr == "" {
		t.Errorf("修订号是 0:歌词照交、不记:%+v", got.refetch)
	}
	half.provider.cfg.RefetchRevision, half.provider.cfg.RefetchItem = 3, nil
	if _, ok := half.provider.RefetchLyrics(context.Background(), stageTestQuery, secondToken); ok || half.provider.RefetchRevision() != 0 {
		t.Errorf("没给读回条目的办法:修订号 %d,不该取到", half.provider.RefetchRevision())
	}
	// 写不出来的条目(太大)不记。
	p := newRefetchProbe(t, 3)
	p.provider.cfg.RefetchToken = func(TrackItem) string { return "" }
	p.backend.search, p.backend.fetch = stageSearchReturns(second), fetchLines
	if got := p.provider.Resolve(context.Background(), stageTestQuery, RoundEnv{}); got.refetch != (lyricsRefetchRecord{}) || got.lyr == "" {
		t.Errorf("写不出来的条目:歌词照交、不记:%+v", got.refetch)
	}
}

// 重取:拿记下的那一条只调取词、不搜;查询是照这首歌重拼的(后台轮次、一次、不带平台曲目编号);结束时照常交给
// OnTaskEnd。不接任务、条目读不回、没有第二段、取词没成、取回来没有歌词都是没取到。
func TestTwoStageRefetchLyrics(t *testing.T) {
	_, token := refetchItem(t, "101")
	bg := withBackgroundOutbound(context.Background())
	p := newRefetchProbe(t, 2)
	var got []TwoStageQuery
	p.backend.fetch = func(_ context.Context, q *TwoStageQuery, item TrackItem) (*LyricsPayload, error) {
		got = append(got, *q)
		if item.ID != "101" || string(pluginItemForFetch(item)) != token {
			t.Errorf("取词拿到的条目:%+v", item)
		}
		return &LyricsPayload{Lines: twoStageLRC, Background: "bg", Songwriters: []string{"A. Writer"}}, nil
	}
	p.provider.cfg.ExternalIDKeys, p.provider.cfg.PeerIDKeys = []string{"spotify"}, []string{"netease"}
	p.provider.cfg.ExternalIDs = func(context.Context, ProviderQuery, RoundEnv, []string) map[string]string {
		t.Error("重取不问播放器报的编号")
		return nil
	}
	p.provider.cfg.PeerIDs = func(context.Context, RoundEnv, []string) map[string]string {
		t.Error("重取不问别的来源的编号")
		return nil
	}
	payload, ok := p.provider.RefetchLyrics(bg, stageTestQuery, token)
	if !ok || payload.Background != "bg" || !slices.Equal(payload.Songwriters, []string{"A. Writer"}) {
		t.Fatalf("重取到的:%+v %v", payload, ok)
	}
	if len(p.backend.queries) != 0 || len(got) != 1 || p.backend.begun != 1 || p.backend.ended != 1 {
		t.Fatalf("只取词、不搜:搜了 %d 次、取了 %d 次、任务开了 %d 个收了 %d 个", len(p.backend.queries), len(got), p.backend.begun, p.backend.ended)
	}
	q := got[0]
	if q.Title != stageTestQuery.Title || q.Artist != stageTestQuery.Artist || q.DurationSecs != 215 || q.Round != twoStageRoundBackground ||
		q.Attempt != (SearchAttempt{Index: 1, Count: 1, Variant: searchVariantPrimary}) || q.SearchTitle != "Paper Lanterns" || q.SearchArtist != "Lyrimuse Test Band" ||
		q.ExternalIDs != nil || q.PeerIDs != nil {
		t.Errorf("重取时的查询:%+v", q)
	}
	if !slices.Equal(p.outcomes(), []string{taskFound}) || p.provider.RefetchRevision() != 2 {
		t.Errorf("任务结束交的结论 %v,修订号 %d", p.outcomes(), p.provider.RefetchRevision())
	}

	limited := &StageError{Status: taskRateLimited, RetryAfterSecs: 30}
	for name, tc := range map[string]struct {
		revision  int
		token     string
		edit      func(p *refetchProbe)
		begun     int
		outcome   []string
		cooledFor []time.Duration
	}{
		"没声明修订号":  {0, token, nil, 0, nil, nil},
		"条目读不回":   {2, `{"id":""}`, nil, 0, nil, nil},
		"来源不接任务":  {2, token, func(p *refetchProbe) { p.provider.cfg.Suspended = func() bool { return true } }, 0, nil, nil},
		"后端开不了任务": {2, token, func(p *refetchProbe) { p.backend.beginErr = &StageError{Status: taskPluginError} }, 0, nil, nil},
		"没有第二段":   {2, token, func(p *refetchProbe) { p.backend.fetch = nil }, 1, []string{taskSkipped}, nil},
		"取词出错": {2, token, func(p *refetchProbe) {
			p.backend.fetch = func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) {
				return nil, &StageError{Status: taskPluginError, Fault: taskFaultScript}
			}
		}, 1, []string{taskPluginError}, nil},
		"被对方限流:让来源冷却": {2, token, func(p *refetchProbe) {
			p.backend.fetch = func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) { return nil, limited }
		}, 1, []string{taskRateLimited}, []time.Duration{30 * time.Second}},
		"被自己的闸挡下:不再记一次冷却": {2, token, func(p *refetchProbe) {
			p.backend.fetch = func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) {
				return nil, &StageError{Status: taskRateLimited, RetryAfterSecs: 30, Throttled: true}
			}
		}, 1, []string{taskRateLimited}, nil},
		"取回来没有歌词": {2, token, func(p *refetchProbe) {
			p.backend.fetch = func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) {
				return &LyricsPayload{Songwriters: []string{"A. Writer"}}, nil
			}
		}, 1, []string{taskNotFound}, nil},
		"取回来是 nil": {2, token, func(p *refetchProbe) {
			p.backend.fetch = func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) { return nil, nil }
		}, 1, []string{taskNotFound}, nil},
	} {
		p := newRefetchProbe(t, tc.revision)
		p.backend.fetch = func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) {
			return &LyricsPayload{Lines: twoStageLRC}, nil
		}
		if tc.edit != nil {
			tc.edit(p)
		}
		if payload, ok := p.provider.RefetchLyrics(bg, stageTestQuery, tc.token); ok || payload != nil {
			t.Errorf("%s:不该取到 %+v", name, payload)
		}
		if p.backend.begun != tc.begun || p.backend.ended != tc.begun || !slices.Equal(p.outcomes(), tc.outcome) || !slices.Equal(p.backend.rateLimited, tc.cooledFor) || len(p.backend.queries) != 0 {
			t.Errorf("%s:任务开了 %d 个收了 %d 个,结论 %v,冷却 %v", name, p.backend.begun, p.backend.ended, p.outcomes(), p.backend.rateLimited)
		}
	}

	// 取词超过任务的截止:没取到,结论是超时;排的是后台的任务名额。
	synctest.Test(t, func(t *testing.T) {
		p := newRefetchProbe(t, 2)
		p.provider.cfg.Deadline = 2 * time.Second
		p.backend.fetch = func(ctx context.Context, _ *TwoStageQuery, _ TrackItem) (*LyricsPayload, error) {
			<-ctx.Done()
			return nil, &StageError{Status: taskTimeout}
		}
		started := time.Now()
		if _, ok := p.provider.RefetchLyrics(bg, stageTestQuery, token); ok || time.Since(started) != 2*time.Second || !slices.Equal(p.outcomes(), []string{taskTimeout}) {
			t.Errorf("取词超时:用了 %v,结论 %v", time.Since(started), p.outcomes())
		}
		// 后台那个名额被占着时等到截止,不去用留给前台的那一个。
		busy := newRefetchProbe(t, 2)
		busy.provider.cfg.Deadline = 2 * time.Second
		busy.provider.slots.shared <- struct{}{}
		started = time.Now()
		if _, ok := busy.provider.RefetchLyrics(bg, stageTestQuery, token); ok || busy.backend.begun != 0 || time.Since(started) != 2*time.Second {
			t.Errorf("后台名额被占着:任务开了 %d 个,等了 %v", busy.backend.begun, time.Since(started))
		}
	})
}

// 运行时登记的来源经登记表也问得到重取;登记进来的实现不会重取、没声明修订号时是「不重取」。
func TestRegisteredSourcesForwardRefetch(t *testing.T) {
	builtinSourcesOff(t)
	declared, plain := newRefetchProbe(t, 4), newDynamicStub("dyn:plain", nil)
	declared.backend.fetch = func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) {
		return &LyricsPayload{Lines: twoStageLRC}, nil
	}
	useDynamicLyricProviders(t, declared.provider, plain)
	r := lyricsRefetcherFor(refetchTestKey)
	if r == nil || r.RefetchRevision() != 4 {
		t.Fatalf("登记表里声明了修订号的来源:%v", r)
	}
	_, token := refetchItem(t, "101")
	if payload, ok := r.RefetchLyrics(withBackgroundOutbound(context.Background()), stageTestQuery, token); !ok || payload.Lines == "" {
		t.Error("经登记表重取该转给登记进来的实现")
	}
	if lyricsRefetcherFor("dyn:plain") != nil || lyricsRefetcherFor("plugin:not.registered") != nil || lyricsRefetcherFor("lrclib") != nil {
		t.Error("不会重取的来源、没登记的来源、内置来源都没有重取的入口")
	}
	wrapped, _ := lyricProviders().provider("dyn:plain").(LyricsRefetcher)
	if wrapped == nil || wrapped.RefetchRevision() != 0 {
		t.Fatal("登记进来的实现不会重取时修订号是 0")
	}
	if _, ok := wrapped.RefetchLyrics(context.Background(), stageTestQuery, token); ok {
		t.Error("登记进来的实现不会重取时是没取到")
	}
	undeclared := newRefetchProbe(t, 0)
	useDynamicLyricProviders(t, undeclared.provider)
	if lyricsRefetcherFor(refetchTestKey) != nil {
		t.Error("没声明修订号的来源不重取")
	}
}

// refetchEntry:一条胜出源是测试来源、记着重取条目(修订号 revision)的缓存条目。
func refetchEntry(t *testing.T, revision int) enrichEntry {
	t.Helper()
	_, token := refetchItem(t, "101")
	return enrichEntry{Lyrics: bt(refetchTestLRC), LyricsYRC: bt(refetchTestYRC), LyricsSource: refetchTestKey, LyricsScore: 900,
		LyricsBGChecked: lyricsBGParserVersion, LyricsRefetch: lyricsRefetchRecord{Source: refetchTestKey, Item: token, Revision: revision}}
}

// 该不该重取:记录在、对得上现在的来源、来源登记着而且声明了修订号,并且修订号比记下的大或者条目还没按当前解析器取过。
func TestNeedsLyricsRefetch(t *testing.T) {
	builtinSourcesOff(t)
	p := newRefetchProbe(t, 2)
	useDynamicLyricProviders(t, p.provider)
	edit := func(revision int, mutate func(e *enrichEntry)) enrichEntry {
		e := refetchEntry(t, revision)
		if mutate != nil {
			mutate(&e)
		}
		return e
	}
	for name, tc := range map[string]struct {
		e    enrichEntry
		want bool
	}{
		"修订号比记下的大":      {edit(1, nil), true},
		"修订号一样":         {edit(2, nil), false},
		"记下的比现在的还大":     {edit(3, nil), false},
		"修订号一样、解析器版本落后": {edit(2, func(e *enrichEntry) { e.LyricsBGChecked = lyricsBGParserVersion - 1 }), true},
		"没记条目":          {edit(1, func(e *enrichEntry) { e.LyricsRefetch = lyricsRefetchRecord{} }), false},
		"记录里没有条目原文":     {edit(1, func(e *enrichEntry) { e.LyricsRefetch.Item = "" }), false},
		"现在的来源是别家":      {edit(1, func(e *enrichEntry) { e.LyricsSource = "lrclib" }), false},
		"记录是别的来源的":      {edit(1, func(e *enrichEntry) { e.LyricsRefetch.Source = "plugin:com.example.other" }), false},
		"没有歌词":          {edit(1, func(e *enrichEntry) { e.Lyrics = bodyText{} }), false},
		"标了纯音乐":         {edit(1, func(e *enrichEntry) { e.Instrumental = true }), false},
		"手改过的":          {edit(1, func(e *enrichEntry) { e.ManualLyrics, e.ManualPickSHA = true, "not-this-body" }), false},
	} {
		if got := needsLyricsRefetch(tc.e); got != tc.want {
			t.Errorf("%s:%v,期望 %v", name, got, tc.want)
		}
	}
	if err := setDynamicLyricProviders(nil); err != nil {
		t.Fatal(err)
	}
	if needsLyricsRefetch(refetchEntry(t, 1)) {
		t.Error("来源不在登记表里(停用、移除)时不重取")
	}
	useDynamicLyricProviders(t, newRefetchProbe(t, 0).provider)
	if needsLyricsRefetch(refetchEntry(t, 1)) {
		t.Error("来源的清单不再声明修订号时不重取")
	}
}

// 存量条目按记下的那一条重取:背景人声对得上才写、词曲作者取到就写、两个标记追平;没取到不追平;正文在这期间被换了
// 不写;来源在冷却时不问;不该重取的不问。
func TestRefetchLyricsFromRecord(t *testing.T) {
	builtinSourcesOff(t)
	setupTranslateStart(t)
	const artist, title, album = "Lyrimuse Test Band", "Paper Lanterns", "Fixtures"
	key := enrichKey(artist, title, album)
	type result struct {
		e       enrichEntry
		fetched int
	}
	run := func(t *testing.T, declared int, seed enrichEntry, fetch func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error)) result {
		t.Helper()
		p := newRefetchProbe(t, declared)
		fetched := 0
		p.backend.fetch = func(ctx context.Context, q *TwoStageQuery, item TrackItem) (*LyricsPayload, error) {
			fetched++
			return fetch(ctx, q, item)
		}
		useDynamicLyricProviders(t, p.provider)
		enrichMu.Lock()
		enrichCache = enrichMapOf(map[string]enrichEntry{key: seed})
		enrichInflight[key] = true
		enrichMu.Unlock()
		refetchLyricsFromRecord(key, artist, title, album, 215)
		enrichMu.Lock()
		defer enrichMu.Unlock()
		if enrichInflight[key] {
			t.Error("做完要把这一首的在途标记清掉")
		}
		return result{enrichCache.at(key), fetched}
	}
	full := func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) {
		return &LyricsPayload{Lines: refetchTestLRC, YRC: refetchTestYRC, Background: refetchTestBG, Songwriters: []string{"A. Writer", "B. Writer"}}, nil
	}

	t.Run("补上背景人声和词曲作者", func(t *testing.T) {
		got := run(t, 2, refetchEntry(t, 1), full)
		if got.fetched != 1 || got.e.LyricsBG.String() != refetchTestBG || !slices.Equal(got.e.LyricsSongwriters, []string{"A. Writer", "B. Writer"}) ||
			got.e.LyricsRefetch.Revision != 2 || got.e.LyricsBGChecked != lyricsBGParserVersion || got.e.Lyrics.String() != refetchTestLRC {
			t.Errorf("补完的条目:%+v", got.e)
		}
		if needsLyricsRefetch(got.e) {
			t.Error("补过之后不再来")
		}
	})
	t.Run("解析器版本落后的也补", func(t *testing.T) {
		seed := refetchEntry(t, 2)
		seed.LyricsBGChecked = lyricsBGParserVersion - 1
		got := run(t, 2, seed, full)
		if got.fetched != 1 || got.e.LyricsBG.String() != refetchTestBG || got.e.LyricsBGChecked != lyricsBGParserVersion || got.e.LyricsRefetch.Revision != 2 {
			t.Errorf("补完的条目:%+v", got.e)
		}
	})
	t.Run("背景人声挂不到现有主句上不写,标记照追平", func(t *testing.T) {
		got := run(t, 2, refetchEntry(t, 1), func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) {
			return &LyricsPayload{Lines: refetchTestLRC, Background: "[90000,500](90100,300,0)(oh)\n"}, nil
		})
		if !got.e.LyricsBG.IsZero() || got.e.LyricsRefetch.Revision != 2 || len(got.e.LyricsSongwriters) != 0 {
			t.Errorf("对不上的背景人声:%+v", got.e)
		}
	})
	t.Run("什么都没多出来,标记照追平", func(t *testing.T) {
		seed := refetchEntry(t, 1)
		seed.LyricsSongwriters = []string{"Kept Writer"}
		got := run(t, 2, seed, func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) {
			return &LyricsPayload{Lines: refetchTestLRC}, nil
		})
		if got.fetched != 1 || got.e.LyricsRefetch.Revision != 2 || !slices.Equal(got.e.LyricsSongwriters, []string{"Kept Writer"}) {
			t.Errorf("没多出东西:%+v", got.e)
		}
	})
	t.Run("没取到不追平", func(t *testing.T) {
		for name, fetch := range map[string]func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error){
			"出错": func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) {
				return nil, errors.New("boom")
			},
			"没有歌词": func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) { return &LyricsPayload{}, nil },
		} {
			seed := refetchEntry(t, 1)
			if got := run(t, 2, seed, fetch); got.fetched != 1 || !reflect.DeepEqual(got.e, seed) {
				t.Errorf("%s:条目不该动:%+v", name, got.e)
			}
		}
	})
	t.Run("正文在取词期间被换了不写", func(t *testing.T) {
		for name, swap := range map[string]func(e *enrichEntry){
			"换了正文":       func(e *enrichEntry) { e.Lyrics = bt("[00:01.00]Another body\n") },
			"换了来源":       func(e *enrichEntry) { e.LyricsSource, e.LyricsRefetch = "lrclib", lyricsRefetchRecord{} },
			"换了逐字":       func(e *enrichEntry) { e.LyricsYRC = bt("[13719,582](13719,144,0)Other\n") },
			"来源名换了、记录没动": func(e *enrichEntry) { e.LyricsSource = "lrclib" },
			"换了记下的条目":    func(e *enrichEntry) { e.LyricsRefetch.Item = `{"artist":"a","id":"303","title":"t"}` },
			"条目没了":       nil,
		} {
			seed := refetchEntry(t, 1)
			var want enrichEntry
			got := run(t, 2, seed, func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) {
				enrichMu.Lock()
				if swap == nil {
					enrichCache.del(key)
				} else {
					e := enrichCache.at(key)
					swap(&e)
					enrichCache.set(key, e)
					want = e
				}
				enrichMu.Unlock()
				return &LyricsPayload{Lines: refetchTestLRC, Background: refetchTestBG, Songwriters: []string{"A. Writer"}}, nil
			})
			if !reflect.DeepEqual(got.e, want) {
				t.Errorf("%s:取回来的不该写进去:%+v", name, got.e)
			}
		}
	})
	t.Run("不该重取的不问", func(t *testing.T) {
		for name, tc := range map[string]struct {
			declared int
			seed     enrichEntry
		}{
			"修订号没变":  {2, refetchEntry(t, 2)},
			"来源没声明":  {0, refetchEntry(t, 1)},
			"没记条目":   {2, enrichEntry{Lyrics: bt(refetchTestLRC), LyricsSource: refetchTestKey, LyricsBGChecked: lyricsBGParserVersion}},
			"条目读不回":  {2, func() enrichEntry { e := refetchEntry(t, 1); e.LyricsRefetch.Item = "not json"; return e }()},
			"胜出源换人了": {2, func() enrichEntry { e := refetchEntry(t, 1); e.LyricsSource = "lrclib"; return e }()},
		} {
			if got := run(t, tc.declared, tc.seed, full); got.fetched != 0 || !reflect.DeepEqual(got.e, tc.seed) {
				t.Errorf("%s:问了 %d 次,条目 %+v", name, got.fetched, got.e)
			}
		}
	})
	t.Run("来源在冷却时不问", func(t *testing.T) {
		sharedLyricSourceBreaker().coolSource(refetchTestKey, time.Minute)
		seed := refetchEntry(t, 1)
		if got := run(t, 2, seed, full); got.fetched != 0 || !reflect.DeepEqual(got.e, seed) {
			t.Errorf("冷却中:问了 %d 次,条目 %+v", got.fetched, got.e)
		}
	})
}

// 记录怎么落到条目上、怎么存盘:一轮真搜索里声明了修订号的来源胜出,条目记下那一条;存成 JSON 是 lyrics_refetch,
// 没记的条目没有这个键;候选交给 App 和决策存档的那一份不带它。
func TestRefetchRecordReachesTheCacheEntry(t *testing.T) {
	setupRescoreTest(t, nil, nil)
	enableOnlyLyricSources(t)
	raw := `{"artist":"` + rescoreTestArtist + `","durationSecs":180,"id":"101","title":"Recorded Song"}`
	item, _ := (pluginLyricsDecoder{}).item(json.RawMessage(raw))
	token := pluginRefetchToken(item)
	p := newRefetchProbe(t, 5)
	p.backend.search = stageSearchReturns(item)
	p.backend.fetch = func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) {
		return &LyricsPayload{Lines: rescoreTestNewBody}, nil
	}
	useDynamicLyricProviders(t, p.provider)
	want := lyricsRefetchRecord{Source: refetchTestKey, Item: token, Revision: 5}

	_, scored := fetchScoredLyricCandidatesStreaming(context.Background(), rescoreTestArtist, "Recorded Song", "Some Album", 180, nil)
	if len(scored) == 0 || scored[0].Source != refetchTestKey || scored[0].Refetch != want {
		t.Fatalf("排序交出来的候选:%+v", scored)
	}
	merged := mergeLyricCandidateRounds(rescoreTestArtist, "Recorded Song", "Some Album", 180, scored, nil)
	if len(merged) == 0 || merged[0].Refetch != want {
		t.Errorf("多轮合并之后记录还在:%+v", merged)
	}
	if out, err := json.Marshal(scored[0]); err != nil || strings.Contains(string(out), "Refetch") || strings.Contains(string(out), `"item"`) || strings.Contains(string(out), `\"id\"`) {
		t.Errorf("候选交出去的那一份不带重取记录:%s %v", out, err)
	}

	e := resolveTrackEnrichment(context.Background(), "", rescoreTestArtist, "Recorded Song", "Some Album", 180, "", nil, lyricsDecisionPathFirstResolve)
	if e.LyricsSource != refetchTestKey || e.LyricsRefetch != want {
		t.Fatalf("首次解析写进条目的:来源 %q,记录 %+v", e.LyricsSource, e.LyricsRefetch)
	}
	out, err := json.Marshal(e)
	if err != nil || !strings.Contains(string(out), `"lyrics_refetch":{"source":"`+refetchTestKey+`","item":`) {
		t.Errorf("存盘的样子:%s %v", out, err)
	}
	var back enrichEntry
	if err := json.Unmarshal(out, &back); err != nil || back.LyricsRefetch != want {
		t.Errorf("读回来的记录:%+v %v", back.LyricsRefetch, err)
	}
	if plain, _ := json.Marshal(enrichEntry{LyricsSource: "lrclib"}); strings.Contains(string(plain), "lyrics_refetch") {
		t.Errorf("没记的条目没有这个键:%s", plain)
	}

	// 同一首歌的另一条写法共享这份歌词时,记录跟着过去。
	var shared enrichEntry
	songShareLyricsFields(&shared, e)
	if shared.LyricsSource != refetchTestKey || shared.LyricsRefetch != want {
		t.Errorf("共享给另一条写法之后:来源 %q,记录 %+v", shared.LyricsSource, shared.LyricsRefetch)
	}
}

// 接线:播放到时在补背景人声那一路后面派重取;重取的入口只有这一处。
func TestLyricsRefetchIsWired(t *testing.T) {
	src := readSource(t, "enrich.go")
	if !containsCode(src, "} else if needsLyricsRefetch(e) && !enrichInflight[key] && bgBackfillOnce(key) {") ||
		!containsCode(src, "enrichInflight[key] = true\n\t\t\tgo refetchLyricsFromRecord(key, artist, title, album, durationSecs)") {
		t.Error("enrich.go:播放到时派一路按记下的条目重取,同一进程里每首只试一次")
	}
	if countCode(src, "refetchLyricsFromRecord(") != 1 {
		t.Error("enrich.go:重取只有播放到时那一个入口")
	}
	if !containsCode(readSource(t, "pluginrefetch.go"), "ctx, cancel := withCancelAfter(withBackgroundOutbound(context.Background()), bgBackfillTimeout)") {
		t.Error("pluginrefetch.go:重取的请求按后台档算,有自己的时限")
	}
	if !containsCode(readSource(t, "pluginsource.go"), "cfg.RefetchRevision, cfg.RefetchToken, cfg.RefetchItem = m.LyricsRevision, pluginRefetchToken, pluginRefetchItem") {
		t.Error("pluginsource.go:清单声明了 lyricsRevision 的来源才接上记条目、读条目的办法")
	}
}
