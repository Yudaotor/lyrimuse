package main

import (
	"context"
	"maps"
	"path/filepath"
	"reflect"
	"slices"
	"sync"
	"testing"
	"testing/synctest"
	"time"
)

const peerTestNetease, peerTestQQ = "1901371647", "002bbbbCCCCddd"

// peerPublisher:一个往外递曲目编号的假内置来源:过 after 之后递 id(id 为空 = 这一轮什么都不递,由调度代递空串)。
type peerPublisher struct {
	desc  *ProviderDescriptor
	id    string
	after time.Duration
}

func newPeerPublisher(name, id string, after time.Duration) *peerPublisher {
	return &peerPublisher{desc: &ProviderDescriptor{Name: name, Kind: providerKindNetwork, Privileges: privTrackIDPublish, Assembly: &CandidateAssembly{}},
		id: id, after: after}
}

func (p *peerPublisher) Descriptor() *ProviderDescriptor { return p.desc }

func (p *peerPublisher) Resolve(ctx context.Context, _ ProviderQuery, env RoundEnv) SourceResult {
	select {
	case <-time.After(p.after):
	case <-ctx.Done():
		return SourceResult{}
	}
	if p.id != "" {
		env.PublishTrackID(p.id)
	}
	return SourceResult{}
}

// peerProbe:一个假的两段式来源,清单声明了 keys,别的来源递出来的编号照常驻进程那样接(roundPeerTrackIDs)。
func newPeerProbe(t *testing.T, id string, keys []string) *extProbe {
	t.Helper()
	manifest := rpcTestManifest(t, map[string]any{"id": id, "peerIds": keys, "requery": "self"})
	b := &fakeStageBackend{search: stageSearchReturns(), upstream: answeredOK}
	cfg := pluginTwoStageConfig(manifest)
	cfg.PeerIDs = roundPeerTrackIDs
	return &extProbe{backend: b, provider: newTwoStageProvider(manifest.descriptor(), b, cfg)}
}

// peerRound 照调度的规矩起一轮:providers 里的来源各一个 goroutine,运行时登记的那几个过登记校验(拿到的环境不带特权)。
// 返回这一轮从起跑到全部交回用了多久。
func peerRound(t *testing.T, ctx context.Context, env RoundEnv, builtin []LyricProvider, dynamic ...LyricProvider) time.Duration {
	t.Helper()
	providers := slices.Clone(builtin)
	ranks := dynamicRanksAfter(builtinLyricRegistry())
	for _, p := range dynamic {
		admitted, err := admitDynamicLyricSource(builtinLyricRegistry(), p, &ranks)
		if err != nil {
			t.Fatalf("登记被拒:%v", err)
		}
		providers = append(providers, admitted)
	}
	plan := lyricRoundPlan{primary: lyricQueryReasonFrom(ctx) == lyricQueryReasonPrimary, onDemand: true, enabled: func(string) bool { return true }}
	out := make(chan SourceResult, len(providers))
	started := time.Now()
	startLyricProviders(ctx, providers, extTestQuery, env, plan, out)
	for range providers {
		<-out
	}
	return time.Since(started)
}

func (p *extProbe) peerIDs(t *testing.T) []map[string]string {
	t.Helper()
	p.backend.mu.Lock()
	defer p.backend.mu.Unlock()
	var got []map[string]string
	for _, q := range p.backend.queries {
		got = append(got, q.PeerIDs)
	}
	return got
}

// 清单许声明的键、每种键读哪个来源、形状:键恰好对着登记表里往外递编号的那几个内置来源,多一个少一个都不行。
func TestPeerIDKeysMapToPublishingSources(t *testing.T) {
	var publishers []string
	for _, d := range builtinLyricRegistry().descriptors {
		if d.Privileges.has(privTrackIDPublish) {
			publishers = append(publishers, d.Name)
		}
	}
	slices.Sort(publishers)
	if got := slices.Sorted(maps.Values(pluginPeerIDSources)); !slices.Equal(got, publishers) {
		t.Errorf("peerIds 的键读的来源 %v,往外递编号的内置来源 %v", got, publishers)
	}
	if got := slices.Sorted(maps.Keys(pluginPeerIDSources)); !slices.Equal(got, slices.Sorted(slices.Values(pluginPeerIDKeys))) {
		t.Errorf("有来源可读的键 %v,清单认的键 %v", got, pluginPeerIDKeys)
	}
	for _, key := range pluginPeerIDKeys {
		if !slices.Contains(pluginExternalIDKeys, key) {
			t.Errorf("%s:peerIds 的键名要跟 externalIds 里同一个编号体系的键相同", key)
		}
	}
	if !playerTrackIDShapeOK("netease", peerTestNetease) || !playerTrackIDShapeOK("qqMusic", peerTestQQ) {
		t.Error("两种键的编号要过形状")
	}
	if pluginPeerIDWaitMax != 3*time.Second {
		t.Errorf("等别的来源递编号的上限是 %v;改它要同步改《编写说明》和协议文档里写的 3 秒", pluginPeerIDWaitMax)
	}
}

// 有上限的等:已经递了的立刻拿到;等的时候递出来的拿到;到点没递、ctx 先结束、上限不是正数、这一轮没有这一格都是空串;
// 等的一方不占这一格。
func TestRoundTrackIDAwaitWithin(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var none *roundTrackID
		if none.awaitWithin(context.Background(), time.Hour) != "" {
			t.Error("这一轮没有这一格:立刻空串")
		}
		slot := func() *roundTrackID { return &roundTrackID{done: make(chan struct{})} }
		timed := func(s *roundTrackID, ctx context.Context, d time.Duration) (string, time.Duration) {
			started := time.Now()
			id := s.awaitWithin(ctx, d)
			return id, time.Since(started)
		}

		ready := slot()
		ready.publish("7")
		for _, d := range []time.Duration{time.Second, 0, -time.Second} {
			if id, took := timed(ready, context.Background(), d); id != "7" || took != 0 {
				t.Errorf("已经递出来的(上限 %v):%q,等了 %v", d, id, took)
			}
		}

		late := slot()
		go func() {
			time.Sleep(time.Second)
			late.publish("8")
		}()
		if id, took := timed(late, context.Background(), 3*time.Second); id != "8" || took != time.Second {
			t.Errorf("等的时候递出来的:%q,等了 %v", id, took)
		}
		if late.await() != "8" {
			t.Error("有上限的等不占这一格:之后照常读得到")
		}

		never := slot()
		if id, took := timed(never, context.Background(), 3*time.Second); id != "" || took != 3*time.Second {
			t.Errorf("到点没递:%q,等了 %v", id, took)
		}
		for _, d := range []time.Duration{0, -time.Second} {
			if id, took := timed(never, context.Background(), d); id != "" || took != 0 {
				t.Errorf("上限 %v 不等:%q,等了 %v", d, id, took)
			}
		}
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		if id, took := timed(never, ctx, 3*time.Second); id != "" || took != time.Second {
			t.Errorf("ctx 先结束:%q,等了 %v", id, took)
		}
		never.publish("9")
		if never.awaitWithin(context.Background(), time.Second) != "9" {
			t.Error("到点之后才递的,下一次读得到")
		}
	})
}

// 哪种轮次给:跟播放器报的编号同一道闸;不给的轮次连读都不读。形状不对的不给,不认识的键不给。
func TestPeerTrackIDsForRound(t *testing.T) {
	known := map[string]string{"netease": peerTestNetease, "qqMusic": "bad id", "spotify": extTestSpotify}
	playing, bg := context.Background(), withBackgroundOutbound(context.Background())
	for name, tc := range map[string]struct {
		ctx     context.Context
		playing bool
		keys    []string
		want    map[string]string
		read    []string
	}{
		"在放的那首":       {playing, true, []string{"netease"}, map[string]string{"netease": peerTestNetease}, []string{"netease"}},
		"待播队列":        {withPlayerQueueTrack(bg), true, []string{"netease"}, map[string]string{"netease": peerTestNetease}, []string{"netease"}},
		"形状不对的不给":     {playing, true, []string{"qqMusic", "netease"}, map[string]string{"netease": peerTestNetease}, []string{"qqMusic", "netease"}},
		"不是这一类的键不给":   {playing, true, []string{"spotify"}, nil, []string{"spotify"}},
		"没问任何键":       {playing, true, nil, nil, nil},
		"不是在播的歌":      {bg, false, []string{"netease"}, nil, nil},
		"手动搜索":        {withManualLyricSearch(playing), false, []string{"netease"}, nil, nil},
		"别的歌那一轮":      {withOtherTrackRound(playing), true, []string{"netease"}, nil, nil},
		"别名轮":         {withLyricQueryReason(playing, lyricQueryReasonAliasRescue), true, []string{"netease"}, nil, nil},
		"歌名拆分轮":       {withLyricQueryReason(playing, lyricQueryReasonTitleSplit), true, []string{"netease"}, nil, nil},
		"标题反查轮":       {withLyricQueryReason(playing, lyricQueryReasonTitleAlbum), true, []string{"netease"}, nil, nil},
		"按 ISRC 补问的轮": {withLyricQueryReason(playing, lyricQueryReasonISRC), true, []string{"netease"}, nil, nil},
		"待播队列的别名轮":    {withLyricQueryReason(withPlayerQueueTrack(bg), lyricQueryReasonAliasMissing), true, []string{"netease"}, nil, nil},
	} {
		var read []string
		got := peerTrackIDsForRound(tc.ctx, RoundEnv{ForPlayingTrack: tc.playing}, tc.keys, func(key string) string {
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

// 一轮真起来:声明了的来源等别的来源把编号递出来再开搜,拿到声明过的那几种;几种键合起来最多等 3 秒,到点没递的不给;
// 没声明的来源不等、查询里没有这一栏;不给的轮次不等。
func TestPeerTrackIDsReachDeclaredSourcesWithinTheWaitCap(t *testing.T) {
	playing := RoundEnv{ForPlayingTrack: true}
	for name, tc := range map[string]struct {
		ctx         context.Context
		env         RoundEnv
		netease, qq *peerPublisher
		keys        []string
		want        map[string]string
		// took:声明了的来源从起跑到开搜等了多久。
		took time.Duration
	}{
		"两个都很快": {context.Background(), playing, newPeerPublisher("netease", peerTestNetease, 200*time.Millisecond), newPeerPublisher("qq", peerTestQQ, 500*time.Millisecond),
			[]string{"netease", "qqMusic"}, map[string]string{"netease": peerTestNetease, "qqMusic": peerTestQQ}, 500 * time.Millisecond},
		"只声明了一种,只等那一种": {context.Background(), playing, newPeerPublisher("netease", peerTestNetease, 200*time.Millisecond), newPeerPublisher("qq", peerTestQQ, 2*time.Second),
			[]string{"netease"}, map[string]string{"netease": peerTestNetease}, 200 * time.Millisecond},
		"一个到点还没递": {context.Background(), playing, newPeerPublisher("netease", peerTestNetease, time.Second), newPeerPublisher("qq", peerTestQQ, 10*time.Second),
			[]string{"netease", "qqMusic"}, map[string]string{"netease": peerTestNetease}, 3 * time.Second},
		"上限是几种键合起来算": {context.Background(), playing, newPeerPublisher("netease", peerTestNetease, 10*time.Second), newPeerPublisher("qq", peerTestQQ, 10*time.Second),
			[]string{"netease", "qqMusic"}, nil, 3 * time.Second},
		"那个来源没搜到": {context.Background(), playing, newPeerPublisher("netease", "", 300*time.Millisecond), newPeerPublisher("qq", peerTestQQ, 100*time.Millisecond),
			[]string{"netease", "qqMusic"}, map[string]string{"qqMusic": peerTestQQ}, 300 * time.Millisecond},
		"递出来的形状不对": {context.Background(), playing, newPeerPublisher("netease", "not-a-number", 100*time.Millisecond), newPeerPublisher("qq", peerTestQQ, 100*time.Millisecond),
			[]string{"netease", "qqMusic"}, map[string]string{"qqMusic": peerTestQQ}, 100 * time.Millisecond},
		"后台轮次不给也不等": {withBackgroundOutbound(context.Background()), RoundEnv{}, newPeerPublisher("netease", peerTestNetease, time.Second), newPeerPublisher("qq", peerTestQQ, time.Second),
			[]string{"netease", "qqMusic"}, nil, 0},
		"别名轮不给也不等": {withLyricQueryReason(context.Background(), lyricQueryReasonAliasRescue), playing, newPeerPublisher("netease", peerTestNetease, time.Second), newPeerPublisher("qq", peerTestQQ, time.Second),
			[]string{"netease", "qqMusic"}, nil, 0},
		"手动搜索不给也不等": {withManualLyricSearch(context.Background()), RoundEnv{}, newPeerPublisher("netease", peerTestNetease, time.Second), newPeerPublisher("qq", peerTestQQ, time.Second),
			[]string{"netease", "qqMusic"}, nil, 0},
	} {
		synctest.Test(t, func(t *testing.T) {
			declared, plain := newPeerProbe(t, "com.example.peers", tc.keys), newPeerProbe(t, "com.example.plain", nil)
			var mu sync.Mutex
			asked := map[*fakeStageBackend]time.Duration{}
			started := time.Now()
			for _, b := range []*fakeStageBackend{declared.backend, plain.backend} {
				b.search = func(context.Context, *TwoStageQuery) ([]TrackItem, error) {
					mu.Lock()
					asked[b] = time.Since(started)
					mu.Unlock()
					return nil, nil
				}
			}
			peerRound(t, tc.ctx, tc.env, []LyricProvider{tc.netease, tc.qq}, declared.provider, plain.provider)
			if got := declared.peerIDs(t); len(got) != 1 || !reflect.DeepEqual(got[0], tc.want) {
				t.Errorf("%s:声明了的来源收到 %v,期望 %v", name, got, tc.want)
			}
			if got := plain.peerIDs(t); len(got) != 1 || got[0] != nil {
				t.Errorf("%s:没声明的来源不该收到:%v", name, got)
			}
			mu.Lock()
			defer mu.Unlock()
			if asked[declared.backend] != tc.took {
				t.Errorf("%s:声明了的来源等了 %v 才开搜,期望 %v", name, asked[declared.backend], tc.took)
			}
			if asked[plain.backend] != 0 {
				t.Errorf("%s:没声明的来源不该等,等了 %v", name, asked[plain.backend])
			}
		})
	}
}

// 这一轮没起那个内置来源(登记表里没有它那一格)时不等。
func TestPeerTrackIDsDoNotWaitForASourceThatIsNotInTheRound(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		declared := newPeerProbe(t, "com.example.peers", []string{"netease", "qqMusic"})
		took := peerRound(t, context.Background(), RoundEnv{ForPlayingTrack: true}, []LyricProvider{newPeerPublisher("qq", peerTestQQ, 0)}, declared.provider)
		if got := declared.peerIDs(t); len(got) != 1 || !reflect.DeepEqual(got[0], map[string]string{"qqMusic": peerTestQQ}) || took != 0 {
			t.Errorf("收到 %v,这一轮用了 %v", got, took)
		}
	})
}

// 适配器:只在解析在播的歌时问,只问、只放声明过的键;没声明、这个进程里不给时不问。等编号发生在排任务名额之前,
// 计在任务的截止里。
func TestTwoStagePeerIDs(t *testing.T) {
	given := map[string]string{"netease": peerTestNetease, "qqMusic": peerTestQQ, "spotify": extTestSpotify}
	for name, tc := range map[string]struct {
		keys    []string
		wired   bool
		playing bool
		want    map[string]string
		asked   [][]string
	}{
		"声明了两种":     {[]string{"netease", "qqMusic"}, true, true, map[string]string{"netease": peerTestNetease, "qqMusic": peerTestQQ}, [][]string{{"netease", "qqMusic"}}},
		"只声明一种":     {[]string{"qqMusic"}, true, true, map[string]string{"qqMusic": peerTestQQ}, [][]string{{"qqMusic"}}},
		"没声明":       {nil, true, true, nil, nil},
		"这个进程里不给":   {[]string{"netease"}, false, true, nil, nil},
		"不是在播的歌":    {[]string{"netease"}, true, false, nil, nil},
		"声明的键这一轮没有": {[]string{"kkbox"}, true, true, nil, [][]string{{"kkbox"}}},
	} {
		b := &fakeStageBackend{search: stageSearchReturns(), upstream: answeredOK}
		var asked [][]string
		cfg := TwoStageConfig{SelfRequery: true, PeerIDKeys: tc.keys}
		if tc.wired {
			cfg.PeerIDs = func(_ context.Context, _ RoundEnv, keys []string) map[string]string {
				asked = append(asked, keys)
				return given
			}
		}
		newStageProvider(b, cfg).Resolve(context.Background(), stageTestQuery, RoundEnv{ForPlayingTrack: tc.playing})
		if len(b.queries) != 1 || !reflect.DeepEqual(b.queries[0].PeerIDs, tc.want) || !reflect.DeepEqual(asked, tc.asked) {
			t.Errorf("%s:查询里 %v(期望 %v),问了 %v(期望 %v)", name, b.queries[0].PeerIDs, tc.want, asked, tc.asked)
		}
	}

	// 等编号的时间算在任务的截止里:等过了截止,任务按超时记,后端不被调。
	synctest.Test(t, func(t *testing.T) {
		b := &fakeStageBackend{search: stageSearchReturns(), upstream: answeredOK}
		cfg := TwoStageConfig{PeerIDKeys: []string{"netease"}, Deadline: 2 * time.Second, PeerIDs: func(ctx context.Context, _ RoundEnv, _ []string) map[string]string {
			<-ctx.Done()
			return nil
		}}
		started := time.Now()
		_, outcome := newStageProvider(b, cfg).resolveTask(context.Background(), stageTestQuery, RoundEnv{ForPlayingTrack: true})
		if outcome.Status != taskTimeout || b.begun != 0 || time.Since(started) != 2*time.Second {
			t.Errorf("等过了截止:结论 %s,后端被调 %d 次,用了 %v", outcome.Status, b.begun, time.Since(started))
		}
	})
}

// 线上:有才带 peerIds 这个键,跟 externalIds 各是各的。
func TestPluginWireQueryPeerIDs(t *testing.T) {
	wire := pluginWireQuery(&TwoStageQuery{PeerIDs: map[string]string{"netease": peerTestNetease}, ExternalIDs: map[string]string{"spotify": extTestSpotify}})
	if !reflect.DeepEqual(wire["peerIds"], map[string]string{"netease": peerTestNetease}) || !reflect.DeepEqual(wire["externalIds"], map[string]string{"spotify": extTestSpotify}) {
		t.Errorf("线上的两个字段:%v", wire)
	}
	for _, q := range []*TwoStageQuery{{}, {PeerIDs: map[string]string{}}} {
		if _, present := pluginWireQuery(q)["peerIds"]; present {
			t.Error("没有编号时线上不该有 peerIds")
		}
	}
}

// 清单的 peerIds:只留认识的键、去重、保持先后;不认识的键出警告;不是字符串数组的拒绝。
func TestPluginManifestPeerIDs(t *testing.T) {
	parse := func(value any) (*pluginManifest, []pluginManifestWarning, error) {
		raw := map[string]any{"id": "com.example.peers", "name": "Peers", "version": "1.0.0", "apiVersion": pluginAPIVersion,
			"hosts": []string{"lyrics.example"}, "provides": []string{"line"}}
		if value != nil {
			raw["peerIds"] = value
		}
		return parsePluginManifest(mustJSON(raw), pluginManifestOptions{})
	}
	m, warnings, err := parse([]any{"qqMusic", "netease", "qqMusic", "spotify", "tidal"})
	if err != nil || !slices.Equal(m.PeerIDs, []string{"qqMusic", "netease"}) {
		t.Fatalf("清单的 peerIds:%v %v", m, err)
	}
	var unknown []string
	for _, w := range warnings {
		if w.Rule == pluginManifestWarnUnknownPeerID && w.Field == "peerIds" {
			unknown = append(unknown, w.Detail)
		}
	}
	if len(unknown) != 2 || len(warnings) != 2 {
		t.Errorf("不认识的两个键各一条警告(spotify 是 externalIds 的键,不是这一类的):%+v", warnings)
	}
	if cfg := pluginTwoStageConfig(m); !slices.Equal(cfg.PeerIDKeys, []string{"qqMusic", "netease"}) || cfg.PeerIDs != nil || cfg.ExternalIDKeys != nil {
		t.Errorf("适配器配置只记下声明的键,不接来路:%+v", cfg)
	}
	if m, _, err := parse(nil); err != nil || m.PeerIDs != nil {
		t.Errorf("没写:%v %v", m, err)
	}
	for _, bad := range []any{"netease", []any{"netease", 7}, map[string]any{"netease": true}} {
		_, _, err := parse(bad)
		if invalid, ok := err.(*pluginManifestError); !ok || invalid.Rule != pluginManifestRulePeerIDs || invalid.Field != "peerIds" {
			t.Errorf("%v:该按 %s 拒绝,得到 %v", bad, pluginManifestRulePeerIDs, err)
		}
	}
	if d := m.descriptor(); d.Privileges != 0 || len(d.DependsOnIDsFrom) != 0 {
		t.Errorf("声明了 peerIds 的描述符不带特权位、不登记等编号:%+v", d)
	}
}

// 用户确认过的才给:清单比 meta.json 多要一种就不加载(wider_peer_ids);meta.json 里的 peerIds 不是字符串数组的不认。
func TestPeerIDsNeedConfirmation(t *testing.T) {
	manifest := func(keys ...string) *pluginManifest { return &pluginManifest{PeerIDs: keys} }
	meta := func(keys ...string) *pluginMeta { return &pluginMeta{PeerIDs: keys} }
	for name, tc := range map[string]struct {
		m    *pluginManifest
		meta *pluginMeta
		want string
	}{
		"确认过的那几种":      {manifest("netease"), meta("netease", "qqMusic"), ""},
		"都没要":          {manifest(), meta(), ""},
		"多要一种":         {manifest("netease", "qqMusic"), meta("netease"), pluginNotLoadedWiderPeerIDs},
		"确认时一种都没有":     {manifest("qqMusic"), meta(), pluginNotLoadedWiderPeerIDs},
		"确认的是播放器报的那一类": {manifest("netease"), &pluginMeta{ExternalIDs: []string{"netease"}}, pluginNotLoadedWiderPeerIDs},
	} {
		if got := pluginWiderThanConfirmed(tc.m, tc.meta); got != tc.want {
			t.Errorf("%s:%q,期望 %q", name, got, tc.want)
		}
	}
	if got := pluginWiderThanConfirmed(&pluginManifest{ExternalIDs: []string{"netease"}}, meta("netease")); got != pluginNotLoadedWiderExternalIDs {
		t.Errorf("播放器报的那一类不拿 peerIds 的确认顶:%q", got)
	}
	base := `"sha256":"` + string(make64('a')) + `","hosts":["lyrics.example"]`
	if m, err := parsePluginMeta([]byte(`{` + base + `,"peerIds":["netease"],"externalIds":["spotify"]}`)); err != nil ||
		!slices.Equal(m.PeerIDs, []string{"netease"}) || !slices.Equal(m.ExternalIDs, []string{"spotify"}) {
		t.Errorf("meta.json 的两类键各记各的:%+v %v", m, err)
	}
	if m, err := parsePluginMeta([]byte(`{` + base + `}`)); err != nil || m.PeerIDs != nil {
		t.Errorf("没写就是没确认过:%+v %v", m, err)
	}
	if _, err := parsePluginMeta([]byte(`{` + base + `,"peerIds":["netease",3]}`)); err == nil {
		t.Error("peerIds 里不是字符串的不认")
	}
}

func make64(c byte) []byte {
	out := make([]byte, 64)
	for i := range out {
		out[i] = c
	}
	return out
}

// 接线:常驻进程的总管给加载的插件接上别的来源递出来的编号,一次性子命令(手动搜索、设置页「测试」)不接。
func TestPeerIDsAreWiredOnlyIntoTheResidentManager(t *testing.T) {
	loader := readSource(t, "pluginloader.go")
	if countCode(loader, "roundPeerTrackIDs") != 1 || !containsCode(loader, "m.peerIDs = roundPeerTrackIDs\n\tm.trackIDs = playerReportedTrackIDs\n\tm.reconcile()") {
		t.Error("pluginloader.go:只有 startLyricPlugins 在第一遍登记之前接上 roundPeerTrackIDs")
	}
	if !containsCode(loader, "provider.cfg.PeerIDs = m.peerIDs") {
		t.Error("pluginloader.go:加载的插件从总管拿编号的来路")
	}
	if m := newLyricPluginManager(t.TempDir(), "", ""); m.peerIDs != nil {
		t.Error("新建的总管默认不给编号")
	}
	// 读这一轮递编号的那几格的,除了带特权位的那两个方法,只有这一个文件。
	stage := readSource(t, "lyrictwostage.go")
	if countCode(stage, "env.trackIDs") != 0 || countCode(readSource(t, "pluginpeerids.go"), "env.trackIDs.slot(") != 1 {
		t.Error("两段式适配器不直接读这一轮递编号的地方;pluginpeerids.go 里只有一处读")
	}
	if !containsCode(stage, "defer cancel()\n\tbase.PeerIDs = p.peerIDs(ctx, env)\n\tbackground := isBackgroundOutbound(parent)\n\trelease := p.slots.acquire(ctx, background)") {
		t.Error("lyrictwostage.go:等编号在任务的截止之内、排任务名额之前")
	}

	useFreshOutboundState(t)
	dir := t.TempDir()
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	saved := pluginHostExecutablePath
	pluginHostExecutablePath = func() (string, error) { return "/fake/" + pluginHostBinaryName, nil }
	t.Cleanup(func() {
		pluginHostExecutablePath = saved
		_ = setDynamicLyricProviders(nil)
	})
	pluginFixture{id: "com.example.peers", manifest: map[string]any{"peerIds": []any{"netease"}}}.install(t, filepath.Join(dir, pluginsDirName), "")
	pluginFixture{id: "com.example.wider", manifest: map[string]any{"peerIds": []any{"netease", "qqMusic"}},
		meta: map[string]any{"peerIds": []any{"netease"}}}.install(t, filepath.Join(dir, pluginsDirName), "")
	setFeatureForTest(t, func(f *featureFlags) {
		f.LyricPlugins = lyricPluginSettings{Enabled: true, On: pluginsOn("com.example.peers", "com.example.wider")}
	})
	wired := func() bool {
		t.Helper()
		if got := registeredPlugins(); !slices.Equal(got, []string{"plugin:com.example.peers"}) {
			t.Fatalf("登记的来源 %v:清单比确认过的多要一种的不该加载", got)
		}
		source, _ := lyricProviders().provider("plugin:com.example.peers").(*dynamicLyricSource)
		p, ok := source.inner.(*twoStageProvider)
		if !ok || !slices.Equal(p.cfg.PeerIDKeys, []string{"netease"}) {
			t.Fatalf("登记上去的该是声明了 netease 的两段式来源:%T", source.inner)
		}
		return p.cfg.PeerIDs != nil
	}
	for name, observe := range map[string]bool{"手动搜索": true, "设置页「测试」": false} {
		stop := loadLyricPluginsOnce(observe)
		if wired() {
			t.Errorf("%s 的子命令不该接别的来源递出来的编号", name)
		}
		stop()
	}
	stopDaemon := startLyricPlugins(context.Background())
	if !wired() {
		t.Error("常驻进程登记的插件该接上别的来源递出来的编号")
	}
	stopDaemon()
}

// plugin-test 的 --peer-id:只把清单声明过的键交给脚本;没给时查询里没有这一栏。
func TestPluginTestPassesDeclaredPeerIDs(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		for _, c := range []struct {
			given map[string]string
			want  string
		}{
			{map[string]string{"netease": "19", "qqMusic": "002b"}, `{"netease":"19"}`},
			{map[string]string{"qqMusic": "002b"}, `null`},
			{nil, `null`},
		} {
			script := &toolSearchScript{items: func(map[string]any) []any { return []any{} }}
			f := newToolFixture(t, script.script())
			track := toolTrack
			track.PeerIDs = c.given
			path := f.write(pluginFixture{id: "org.example.peers", manifest: map[string]any{"peerIds": []any{"netease"}, "requery": "self"}})
			if _, code := pluginTest(f.env, path, track); code != pluginToolExitOK {
				t.Fatalf("退出码 %d", code)
			}
			query, _ := script.calls[0]["params"].(map[string]any)["query"].(map[string]any)
			if got := string(mustJSON(query["peerIds"])); got != c.want {
				t.Errorf("给 %v:脚本看到 %s,期望 %s", c.given, got, c.want)
			}
		}
	})
	peers := pluginPeerIDFlags{}
	if err := peers.Set("netease=19"); err != nil || peers["netease"] != "19" {
		t.Errorf("--peer-id:%v %v", peers, err)
	}
	for _, bad := range []string{"spotify=4uLU", "netease", "=1", "netease="} {
		if peers.Set(bad) == nil {
			t.Errorf("--peer-id %q 该是写错了", bad)
		}
	}
}
