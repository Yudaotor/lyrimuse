package main

import (
	"context"
	"encoding/json"
	"errors"
	"reflect"
	"sync"
	"testing"
	"testing/synctest"
	"time"
)

// sourceHosts 是测试里的拨号器:每拨一次给一条新连接,另一头由 script 演。
type sourceHosts struct {
	t      *testing.T
	script sourceScript

	mu    sync.Mutex
	peers []*rpcPeer
	// fail 非 nil 时拨不通。
	fail error
}

// sourceScript:假 plugin-host 照它应答。各项都可以不给:握手和加载默认成功,lyrics/* 默认回空的 items。
type sourceScript struct {
	// hello:看一眼引擎发来的握手请求。
	hello     func(request map[string]any)
	handshake func(result map[string]any)
	load      func(p *rpcPeer, request map[string]any)
	call      func(p *rpcPeer, request map[string]any)
	// beforeShutdown:应答 shutdown 之前先调,用来把收尾卡在半路。
	beforeShutdown func()
}

func (h *sourceHosts) Dial(context.Context) (pluginTransport, error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.fail != nil {
		return nil, h.fail
	}
	p := newRPCPeer(h.t)
	h.peers = append(h.peers, p)
	go h.script.serve(p)
	return p.transport, nil
}

func (h *sourceHosts) dialed() int {
	h.mu.Lock()
	defer h.mu.Unlock()
	return len(h.peers)
}

func (h *sourceHosts) peer(i int) *rpcPeer {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.peers[i]
}

// serve 演一条连接,到引擎让它退出或者连接没了为止。
func (s sourceScript) serve(p *rpcPeer) {
	for {
		line, ok, _ := p.conn.next(context.Background())
		if !ok {
			return
		}
		var msg map[string]any
		if json.Unmarshal(line, &msg) != nil {
			return
		}
		switch msg["method"] {
		case "initialize":
			if s.hello != nil {
				s.hello(msg)
			}
			result := rpcHandshakeResult()
			if s.handshake != nil {
				s.handshake(result)
			}
			p.reply(msg, result)
		case "plugin/load":
			if s.load != nil {
				s.load(p, msg)
			} else {
				p.reply(msg, map[string]any{"apiVersion": "0.1", "exports": map[string]any{"lyrics": []any{"search", "getLyrics"}}})
			}
		case "shutdown":
			if s.beforeShutdown != nil {
				s.beforeShutdown()
			}
			p.reply(msg, nil)
		case "exit":
			p.conn.closeWrite()
			return
		case "lyrics/search", "lyrics/getLyrics":
			if s.call != nil {
				s.call(p, msg)
			} else {
				p.reply(msg, map[string]any{"items": []any{}})
			}
		}
	}
}

func stageStatus(err error) string {
	var fault *StageError
	if errors.As(err, &fault) {
		return fault.Status
	}
	return ""
}

// 第一次用到时接上 plugin-host,之后的任务共用这条连接;连接没了、停用过之后,下一个任务另接一条;拉不起来按后端
// 出错记,下次再试。
func TestPluginSourceConnections(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		hosts := &sourceHosts{t: t}
		s := newPluginSource(rpcTestManifest(t, nil), "// plugin text", hosts, pluginHostServices{}, pluginEngineLimits{})
		if hosts.dialed() != 0 {
			t.Fatal("没用到之前不拉进程")
		}
		local := twoStageTrack{Title: "Paper Lanterns", Artist: "Lyrimuse Test Band"}
		start := time.Now()
		first, err := s.BeginTask(context.Background(), local)
		if err != nil {
			t.Fatal(err)
		}
		ctx, cancel := context.WithTimeout(withBackgroundOutbound(context.Background()), 5*time.Second)
		defer cancel()
		second, err := s.BeginTask(ctx, local)
		if err != nil {
			t.Fatal(err)
		}
		a, b := first.(*pluginSourceTask), second.(*pluginSourceTask)
		if hosts.dialed() != 1 || a.client != b.client || a.task.id != "t1" || b.task.id != "t2" {
			t.Errorf("两个任务该共用一条连接、各有任务号:拨了 %d 次,%s %s", hosts.dialed(), a.task.id, b.task.id)
		}
		if !a.task.deadline.Equal(start.Add(lyricSearchDeadline)) || a.task.background || !b.task.deadline.Equal(start.Add(5*time.Second)) || !b.task.background {
			t.Errorf("任务的截止和前后台跟着 ctx 走(没有截止时用检索的总时限):%+v %+v", a.task, b.task)
		}
		if a.local != local || !a.CanFetch() || len(a.Upstream()) != 0 {
			t.Errorf("任务带着本地这首歌:%+v", a)
		}
		if items, err := first.Search(context.Background(), &TwoStageQuery{Title: "Paper Lanterns"}); err != nil || len(items) != 0 {
			t.Errorf("搜索该成功:%v %v", items, err)
		}
		first.End()

		// 连接没了:旧任务按后端出错结束,新任务另接一条。
		hosts.peer(0).conn.closeWrite()
		synctest.Wait()
		if _, err := first.Search(context.Background(), &TwoStageQuery{}); stageStatus(err) != taskPluginError {
			t.Errorf("连接没了之后旧任务的调用按后端出错记:%v", err)
		}
		if _, err := s.BeginTask(context.Background(), local); err != nil || hosts.dialed() != 2 {
			t.Errorf("连接没了之后另接一条:%v,拨了 %d 次", err, hosts.dialed())
		}

		// 停用:让 plugin-host 收尾退出;重复停用没事;再用到另接一条。
		s.stop()
		s.stop()
		if !hosts.peer(1).closedByEngine() || hosts.peer(1).transport.wasKilled() {
			t.Error("停用时 plugin-host 自己退出,不用杀")
		}
		hosts.fail = errors.New("spawn failed")
		if _, err := s.BeginTask(context.Background(), local); stageStatus(err) != taskPluginError {
			t.Errorf("拉不起来按后端出错记:%v", err)
		}
		hosts.fail = nil
		if _, err := s.BeginTask(context.Background(), local); err != nil || hosts.dialed() != 3 {
			t.Errorf("拉不起来不记仇,下次再试:%v,拨了 %d 次", err, hosts.dialed())
		}
		s.stop()
	})
}

// 插件加载不了(语法错、导出对不上)时让 plugin-host 退出,之后不再拉进程;握手没成(版本、沙箱)的下次还试。
func TestPluginSourceRemembersLoadFailuresOnly(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		hosts := &sourceHosts{t: t, script: sourceScript{load: func(p *rpcPeer, request map[string]any) {
			p.fail(request, rpcPluginError, map[string]any{"code": "SYNTAX_ERROR"})
		}}}
		s := newPluginSource(rpcTestManifest(t, nil), "syntax error here", hosts, pluginHostServices{}, pluginEngineLimits{})
		for range 3 {
			if _, err := s.BeginTask(context.Background(), twoStageTrack{}); stageStatus(err) != taskPluginError {
				t.Errorf("加载不了按后端出错记:%v", err)
			}
		}
		if hosts.dialed() != 1 || !hosts.peer(0).closedByEngine() || hosts.peer(0).transport.wasKilled() {
			t.Errorf("加载不了的插件只试一次、让 plugin-host 收尾退出:拨了 %d 次", hosts.dialed())
		}
		s.stop()
	})
	synctest.Test(t, func(t *testing.T) {
		sandbox := "none"
		hosts := &sourceHosts{t: t, script: sourceScript{handshake: func(result map[string]any) {
			result["hostInfo"] = map[string]any{"name": "fake-host", "sandbox": sandbox}
		}}}
		s := newPluginSource(rpcTestManifest(t, nil), "", hosts, pluginHostServices{}, pluginEngineLimits{})
		if _, err := s.BeginTask(context.Background(), twoStageTrack{}); stageStatus(err) != taskPluginError || hosts.dialed() != 1 {
			t.Errorf("没套沙箱的 plugin-host 不加载插件:%v", err)
		}
		synctest.Wait()
		if hosts.peer(0).transport.wasKilled() {
			t.Error("握手没成时 plugin-host 自己退出,不用杀")
		}
		sandbox = "seatbelt"
		if _, err := s.BeginTask(context.Background(), twoStageTrack{}); err != nil || hosts.dialed() != 2 {
			t.Errorf("握手没成的下次还试:%v,拨了 %d 次", err, hosts.dialed())
		}
		s.stop()
	})
}

// 任务的搜索和取词各发哪个方法、带什么;应答怎么变成条目和歌词;错误原样交给适配器。
func TestPluginSourceTaskSearchAndFetch(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var mu sync.Mutex
		var requests []map[string]any
		answers := []func(p *rpcPeer, request map[string]any){
			func(p *rpcPeer, request map[string]any) {
				p.reply(request, map[string]any{"items": []any{
					map[string]any{"id": "42", "title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "durationSecs": 201.5, "token": map[string]any{"k": "v"},
						"lyrics": map[string]any{"plain": "inline text"}},
					map[string]any{"title": "no id"},
				}})
			},
			func(p *rpcPeer, request map[string]any) {
				p.reply(request, map[string]any{"lyrics": map[string]any{
					"lines": "[00:01.00]one\n[00:02.00]two\n[00:03.00]three", "pageURL": "https://lyrics.example/song/42",
					"words": map[string]any{"format": "ttml", "text": pluginTestTTML}}})
			},
			func(p *rpcPeer, request map[string]any) { p.reply(request, map[string]any{"tracks": []any{}}) },
			func(p *rpcPeer, request map[string]any) { p.reply(request, map[string]any{"lyrics": "[00:01.00]one"}) },
			func(p *rpcPeer, request map[string]any) {
				p.fail(request, rpcPluginError, map[string]any{"code": "RATE_LIMITED", "retryAfter": 9})
			},
			func(p *rpcPeer, request map[string]any) {
				p.fail(request, rpcPluginError, map[string]any{"code": "NOT_FOUND"})
			},
		}
		hosts := &sourceHosts{t: t, script: sourceScript{
			load: func(p *rpcPeer, request map[string]any) {
				p.reply(request, map[string]any{"apiVersion": "0.1", "exports": map[string]any{"lyrics": []any{"search"}}})
			},
			call: func(p *rpcPeer, request map[string]any) {
				mu.Lock()
				requests = append(requests, request)
				answer := answers[len(requests)-1]
				mu.Unlock()
				answer(p, request)
			},
		}}
		s := newPluginSource(rpcTestManifest(t, nil), "", hosts, pluginHostServices{}, pluginEngineLimits{})
		task, err := s.BeginTask(context.Background(), twoStageTrack{Title: "Paper Lanterns"})
		if err != nil {
			t.Fatal(err)
		}
		if task.CanFetch() {
			t.Error("插件没导出 getLyrics")
		}
		q := &TwoStageQuery{Title: "Paper Lanterns", Artist: "Lyrimuse Test Band", Round: twoStageRoundPlaying, UILanguage: "en", TranslationTarget: "zh"}
		items, err := task.Search(context.Background(), q)
		if err != nil || len(items) != 1 || items[0].ID != "42" || items[0].DurationSecs != 201.5 || items[0].Lyrics == nil || items[0].Lyrics.Plain != "inline text" {
			t.Fatalf("搜索结果:%+v %v", items, err)
		}
		payload, err := task.Fetch(context.Background(), q, items[0])
		if err != nil || payload.YRC == "" || payload.PageURL != "https://lyrics.example/song/42" || payload.TranslationLang != "zh" || payload.Translation != "[00:01.00]你好\n" {
			t.Errorf("取词结果(译文按这次查询要的语言挑、页面地址按清单的白名单核):%+v %v", payload, err)
		}
		if _, err := task.Search(context.Background(), q); stageStatus(err) != taskPluginError {
			t.Errorf("result 里没有 items 按后端出错记:%v", err)
		}
		if _, err := task.Fetch(context.Background(), q, items[0]); stageStatus(err) != taskPluginError {
			t.Errorf("result 里的 lyrics 不是对象按后端出错记:%v", err)
		}
		var fault *StageError
		if _, err := task.Search(context.Background(), q); !errors.As(err, &fault) || fault.Status != taskRateLimited || fault.RetryAfterSecs != 9 {
			t.Errorf("插件报的限流原样交给适配器:%v", err)
		}
		if _, err := task.Fetch(context.Background(), q, TrackItem{ID: "handmade"}); stageStatus(err) != taskNotFound {
			t.Errorf("插件报的没找到原样交给适配器:%v", err)
		}
		wantMethods := []string{"lyrics/search", "lyrics/getLyrics", "lyrics/search", "lyrics/getLyrics", "lyrics/search", "lyrics/getLyrics"}
		for i, request := range requests {
			params, _ := request["params"].(map[string]any)
			call, _ := params["call"].(map[string]any)
			if request["method"] != wantMethods[i] || call["task"] != "t1" || !reflect.DeepEqual(params["query"], jsonRoundTrip(pluginWireQuery(q))) {
				t.Errorf("第 %d 次调用:%v", i+1, request)
			}
			_, hasItem := params["item"]
			if hasItem != (wantMethods[i] == "lyrics/getLyrics") {
				t.Errorf("只有 getLyrics 带 item:%v", params)
			}
		}
		// getLyrics 的 item 是搜索结果里那一条去掉 lyrics 之后的原文,协议里没有的字段照带;不是搜出来的条目给空对象。
		fetched, _ := requests[1]["params"].(map[string]any)
		wantItem := map[string]any{"id": "42", "title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "durationSecs": 201.5, "token": map[string]any{"k": "v"}}
		if !reflect.DeepEqual(fetched["item"], wantItem) {
			t.Errorf("带回去的 item:%v\n期望 %v", fetched["item"], wantItem)
		}
		if handmade, _ := requests[5]["params"].(map[string]any); !reflect.DeepEqual(handmade["item"], map[string]any{}) {
			t.Errorf("不是搜出来的条目带回空对象:%v", handmade["item"])
		}

		// 适配器认定被限流时,这个插件自己的请求进冷却。
		gate := s.services.Gate.(*pluginLocalFetchGate)
		task.NoteRateLimited(40 * time.Second)
		if _, denied := gate.Admit(time.Now().Add(39*time.Second), false, time.Minute); denied == nil || denied.Reason != pluginThrottleCooldown {
			t.Errorf("NoteRateLimited 该让这个插件冷却 40 秒:%+v", denied)
		}
		if _, denied := gate.Admit(time.Now().Add(40*time.Second), false, time.Minute); denied != nil {
			t.Errorf("冷却 40 秒到点放行:%+v", denied)
		}
		s.stop()
	})
}

func jsonRoundTrip(v any) any {
	var out any
	_ = json.Unmarshal(mustJSON(v), &out)
	return out
}

// 一次查询在线上的样子:没有的可选字段不带。
func TestPluginWireQuery(t *testing.T) {
	full := &TwoStageQuery{
		Title: "Paper Lanterns (Live)", Artist: "Lyrimuse Test Band feat. Guest", Album: "Fixtures", DurationSecs: 201.5,
		CleanTitle: "Paper Lanterns", PrimaryArtist: "Lyrimuse Test Band", Artists: []string{"Lyrimuse Test Band", "Guest"},
		SearchTitle: "Paper Lanterns", SearchArtist: "Lyrimuse Test Band", Attempt: SearchAttempt{Index: 1, Count: 3, Variant: "titleOnly"},
		ExternalIDs: map[string]string{"spotify": "abc"}, Language: "yue", TranslationTarget: "zh", UILanguage: "ja", Round: twoStageRoundManual,
	}
	want := `{"album":"Fixtures","artist":"Lyrimuse Test Band feat. Guest","artists":["Lyrimuse Test Band","Guest"],"attempt":{"count":3,"index":1,"variant":"titleOnly"},` +
		`"cleanTitle":"Paper Lanterns","durationSecs":201.5,"externalIds":{"spotify":"abc"},"language":"yue","primaryArtist":"Lyrimuse Test Band","round":"manual",` +
		`"search":{"artist":"Lyrimuse Test Band","title":"Paper Lanterns"},"title":"Paper Lanterns (Live)","translationTarget":"zh","uiLanguage":"ja"}`
	if got := string(mustJSON(pluginWireQuery(full))); got != want {
		t.Errorf("查询\n%s\n期望\n%s", got, want)
	}
	bare := &TwoStageQuery{Title: "T", Artist: "A", CleanTitle: "T", PrimaryArtist: "A", Artists: []string{"A"}, SearchTitle: "T",
		Attempt: SearchAttempt{Count: 1, Variant: "primary"}, ExternalIDs: map[string]string{}, UILanguage: "en", Round: twoStageRoundBackground}
	want = `{"album":"","artist":"A","artists":["A"],"attempt":{"count":1,"index":0,"variant":"primary"},"cleanTitle":"T","durationSecs":0,"primaryArtist":"A",` +
		`"round":"background","search":{"artist":"","title":"T"},"title":"T","uiLanguage":"en"}`
	if got := string(mustJSON(pluginWireQuery(bare))); got != want {
		t.Errorf("没有可选字段的查询\n%s\n期望\n%s", got, want)
	}
}

// 界面语言:App 写进设置的那一个,没写过用系统语言,再没有是 en。译文语言是设置里解析好的那一个。
func TestPluginLanguagesComeFromSettings(t *testing.T) {
	for _, tc := range []struct {
		report, system, want string
	}{{"ja", "fr", "ja"}, {"", "fr", "fr"}, {"", "", "en"}} {
		f := features()
		f.ReportLanguage, f.SystemLanguage, f.LyricsTranslationLanguage = digestLang(tc.report), tc.system, "ko"
		withFeatures(t, f)
		if got := pluginUILanguage(); got != tc.want || pluginTranslationTarget() != "ko" {
			t.Errorf("报告语言 %q、系统语言 %q:界面语言 %q(期望 %q),译文语言 %q", tc.report, tc.system, got, tc.want, pluginTranslationTarget())
		}
	}
}

// 插件包成歌词来源:描述符从清单生成,适配器的配置照清单的声明。
func TestNewPluginLyricProviderFollowsTheManifest(t *testing.T) {
	m := rpcTestManifest(t, map[string]any{
		"requery": "self", "externalIds": []string{"spotify", "appleMusic"}, "limits": map[string]any{"fetchTop": 5, "ratePerSec": 0.05},
		"probe": map[string]any{"title": "Probe Song", "artist": "Probe Artist", "album": "Probe Album", "durationSecs": 123},
	})
	source := newPluginSource(m, "", &sourceHosts{t: t}, pluginHostServices{}, pluginEngineLimits{})
	p := newPluginLyricProvider(source)
	if p.desc.Name != "plugin:org.example.rpc" || !reflect.DeepEqual(p.desc, m.descriptor()) || p.backend != SearchFetcher(source) {
		t.Errorf("描述符该从清单生成、后端是这个插件:%+v", p.desc)
	}
	wantProbe := twoStageTrack{Title: "Probe Song", Artist: "Probe Artist", Album: "Probe Album", DurationSecs: 123}
	if !p.cfg.SelfRequery || p.cfg.FetchTop != 5 || !reflect.DeepEqual(p.cfg.ExternalIDKeys, []string{"spotify", "appleMusic"}) || p.cfg.ExternalIDs != nil ||
		p.cfg.Probe == nil || *p.cfg.Probe != wantProbe || p.cfg.Deadline != lyricSearchDeadline {
		t.Errorf("适配器的配置:%+v", p.cfg)
	}
	f := features()
	f.ReportLanguage, f.LyricsTranslationLanguage = "de", "fr"
	withFeatures(t, f)
	if p.cfg.UILanguage() != "de" || p.cfg.TranslationTarget() != "fr" {
		t.Errorf("界面语言和译文语言每次现读设置:%s %s", p.cfg.UILanguage(), p.cfg.TranslationTarget())
	}
	plain := newPluginLyricProvider(newPluginSource(rpcTestManifest(t, map[string]any{"requery": "host"}), "", &sourceHosts{t: t}, pluginHostServices{}, pluginEngineLimits{}))
	if plain.cfg.SelfRequery || plain.cfg.FetchTop != 3 || plain.cfg.Probe != nil || len(plain.cfg.ExternalIDKeys) != 0 {
		t.Errorf("清单没声明的都是默认:%+v", plain.cfg)
	}
	if gate, ok := source.services.Gate.(*pluginLocalFetchGate); source.services.Storage == nil || !ok || gate.perSec != 0.05 {
		t.Error("没给存储和限流时用进程内的实现,令牌桶照清单的 ratePerSec")
	}
}

// 停用还没收完尾时来了新任务:另接一条连接,不用正在收尾的那一条。
func TestPluginSourceDialsAnewWhileTheOldHostIsStillStopping(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		hold := make(chan struct{})
		hosts := &sourceHosts{t: t, script: sourceScript{beforeShutdown: func() { <-hold }}}
		s := newPluginSource(rpcTestManifest(t, nil), "", hosts, pluginHostServices{}, pluginEngineLimits{})
		if _, err := s.BeginTask(context.Background(), twoStageTrack{}); err != nil {
			t.Fatal(err)
		}
		stopped := make(chan struct{})
		go func() { s.stop(); close(stopped) }()
		synctest.Wait()
		task, err := s.BeginTask(context.Background(), twoStageTrack{})
		if err != nil || hosts.dialed() != 2 {
			t.Fatalf("收尾期间的新任务该另接一条连接:%v,拨了 %d 次", err, hosts.dialed())
		}
		if _, err := task.Search(context.Background(), &TwoStageQuery{Title: "T"}); err != nil {
			t.Errorf("新连接上的搜索该成功:%v", err)
		}
		close(hold)
		<-stopped
		s.stop()
	})
}
