package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

// managedPlugins 是测试里的一套歌词源插件总管:插件目录和状态文件在临时目录里,进程是假的,开关由测试改。
type managedPlugins struct {
	t       *testing.T
	manager *lyricPluginManager
	root    string
	hosts   *fakeHosts

	settings  atomic.Pointer[lyricPluginSettings]
	hostErr   atomic.Pointer[error]
	reads     atomic.Int64
	hostAsked atomic.Int64
	registers atomic.Int64
	// scans:插件目录被过了几遍。
	scans atomic.Int64

	mu     sync.Mutex
	logged []string
}

func newManagedPlugins(t *testing.T, script sourceScript) *managedPlugins {
	t.Helper()
	useFreshOutboundState(t)
	dir := t.TempDir()
	mp := &managedPlugins{t: t, root: filepath.Join(dir, pluginsDirName), hosts: &fakeHosts{t: t, script: script}}
	mp.settings.Store(&lyricPluginSettings{})
	m := newLyricPluginManager(mp.root, filepath.Join(dir, pluginStatusFileName), "")
	m.settings = func() lyricPluginSettings {
		mp.reads.Add(1)
		return *mp.settings.Load()
	}
	m.hostPath = func() (string, error) {
		mp.hostAsked.Add(1)
		if err := mp.hostErr.Load(); err != nil {
			return "", *err
		}
		return "/fake/" + pluginHostBinaryName, nil
	}
	m.launch = func(path string, stderrLine func(string)) (pluginHostHandle, error) {
		if path != "/fake/"+pluginHostBinaryName {
			t.Errorf("拉起的该是找到的那个可执行文件,给的是 %q", path)
		}
		return mp.hosts.launch(stderrLine)
	}
	m.register = func(providers []LyricProvider, grants map[string]dynamicSourceGrant) error {
		mp.registers.Add(1)
		return setDynamicLyricProvidersWith(providers, grants)
	}
	m.scan = func(root string, on map[string]bool, known map[string]*installedPlugin, health *pluginHealthLedger) []*installedPlugin {
		mp.scans.Add(1)
		return scanInstalledPlugins(root, on, known, health)
	}
	m.kernel = newFakeHostKernel().kernel()
	m.logf = func(format string, args ...any) {
		mp.mu.Lock()
		mp.logged = append(mp.logged, fmt.Sprintf(format, args...))
		mp.mu.Unlock()
	}
	mp.manager = m
	t.Cleanup(func() {
		m.shutDown()
		_ = setDynamicLyricProviders(nil)
	})
	return mp
}

func (mp *managedPlugins) switchOn(ids ...string) {
	mp.settings.Store(&lyricPluginSettings{On: pluginsOn(ids...)})
}

func (mp *managedPlugins) logs() []string {
	mp.mu.Lock()
	defer mp.mu.Unlock()
	return append([]string(nil), mp.logged...)
}

// status 读状态文件;不在时返回 nil。
func (mp *managedPlugins) status() *pluginStatusFile {
	mp.t.Helper()
	raw, err := os.ReadFile(mp.manager.statusPath)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		mp.t.Fatal(err)
	}
	var status pluginStatusFile
	if err := json.Unmarshal(raw, &status); err != nil {
		mp.t.Fatalf("状态文件不是要的形状:%v\n%s", err, raw)
	}
	return &status
}

func (mp *managedPlugins) entry(id string) pluginStatusEntry {
	mp.t.Helper()
	status := mp.status()
	if status == nil {
		mp.t.Fatal("没有状态文件")
	}
	for _, e := range status.Plugins {
		if e.ID == id {
			return e
		}
	}
	mp.t.Fatalf("状态文件里没有 %s:%+v", id, status.Plugins)
	return pluginStatusEntry{}
}

// registeredPlugins:当前生效的登记表里运行时登记的来源,按登记的先后。
func registeredPlugins() []string {
	var names []string
	for _, d := range lyricProviders().descriptors {
		if d.Origin == originDynamic {
			names = append(names, d.Name)
		}
	}
	return names
}

// ask 经当前生效的登记表问一次这个插件。
func askPlugin(source string) SourceResult {
	return lyricProviders().provider(source).Resolve(context.Background(),
		ProviderQuery{Artist: "Lyrimuse Test Band", Title: "Paper Lanterns", DurationSecs: 215}, RoundEnv{})
}

// 设置里的 lyric_plugins:缺了、形状不对都算一个都没开;plugins 里不是字符串的项丢掉。没有整套功能的总开关:enabled
// 键写什么都不读,plugins 里有项就是开着。
func TestResolveLyricPlugins(t *testing.T) {
	off := lyricPluginSettings{}
	one := lyricPluginSettings{On: map[string]bool{"a.b": true}}
	for raw, want := range map[string]lyricPluginSettings{
		``:                                     off,
		`null`:                                 off,
		`true`:                                 off,
		`[]`:                                   off,
		`{}`:                                   off,
		`{"plugins":["a.b"]}`:                  one,
		`{"enabled":false,"plugins":["a.b"]}`:  one,
		`{"enabled":"true","plugins":["a.b"]}`: one,
		`{"enabled":1,"plugins":["a.b"]}`:      one,
		`{"enabled":true}`:                     off,
		`{"enabled":true,"plugins":null}`:      off,
		`{"enabled":true,"plugins":[]}`:        off,
		`{"enabled":true,"plugins":"a.b"}`:     off,
		`{"enabled":true,"plugins":["a.b","c.d"]}`:                             {On: map[string]bool{"a.b": true, "c.d": true}},
		`{"enabled":true,"plugins":["a.b",7,"",null,{"id":"x.y"}],"future":1}`: one,
	} {
		got := resolveLyricPlugins(json.RawMessage(raw))
		if !reflect.DeepEqual(got, want) {
			t.Errorf("%s 解成 %+v,期望 %+v", raw, got, want)
		}
		if got.anyOn() != (len(want.On) > 0) {
			t.Errorf("%s:有没有开着的插件判成 %t", raw, got.anyOn())
		}
	}
	// 写坏的 lyric_plugins 不连累整份设置:别的项照常读出来,这一项按一个都没开算。
	path := filepath.Join(t.TempDir(), "features.json")
	if err := os.WriteFile(path, []byte(`{"lyrics_source_mode":"priority","lyric_plugins":"oops"}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if f, err := readFeatureFlags(path); err != nil || f.LyricsSourceMode != lyricsModePriority || f.LyricPlugins.anyOn() {
		t.Errorf("得到 %+v %v", f.LyricPlugins, err)
	}
	if err := os.WriteFile(path, []byte(`{"lyric_plugins":{"plugins":["org.example.a"]}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if f := loadFeatureFlags(path); !f.LyricPlugins.anyOn() || !f.LyricPlugins.On["org.example.a"] {
		t.Errorf("得到 %+v", f.LyricPlugins)
	}
	if buildFeatureFlags(featureFlagsFile{}).LyricPlugins.anyOn() {
		t.Error("没有这个键时一个都没开")
	}
	if (lyricPluginSettings{Independent: pluginsOn("a.b")}).anyOn() {
		t.Error("只有独立来源的声明、没有开着的插件:不算有开着的")
	}
	a, b := lyricPluginSettings{On: pluginsOn("x.y")}, lyricPluginSettings{On: pluginsOn("x.y")}
	if !a.equal(b) || a.equal(lyricPluginSettings{On: pluginsOn("x.z")}) || a.equal(off) || !off.equal(lyricPluginSettings{On: map[string]bool{}}) {
		t.Error("两份设置比的是开着的那一组")
	}
}

// 留着 enabled 键的设置文件(这个键以前是整套功能的总开关):写着 false 而名单里有插件的,那个插件照它自己的开关
// 加载;写着 true 而名单是空的,这一层不干活。
func TestLyricPluginsIgnoreTheRetiredMasterSwitch(t *testing.T) {
	path := filepath.Join(t.TempDir(), "features.json")
	load := func(body string) lyricPluginSettings {
		t.Helper()
		if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
		return loadFeatureFlags(path).LyricPlugins
	}
	synctest.Test(t, func(t *testing.T) {
		mp := newManagedPlugins(t, sourceScript{})
		pluginFixture{id: "org.example.a"}.install(t, mp.root, "")
		pluginFixture{id: "org.example.b"}.install(t, mp.root, "")

		kept := load(`{"lyric_plugins":{"enabled":false,"plugins":["org.example.a"]}}`)
		mp.settings.Store(&kept)
		mp.manager.reconcile()
		if got := registeredPlugins(); !slices.Equal(got, []string{"plugin:org.example.a"}) || !mp.manager.isActive() {
			t.Fatalf("enabled 写着 false:名单里开着的照样加载,得到 %v", got)
		}
		if a, b := mp.entry("org.example.a"), mp.entry("org.example.b"); a.State != "loaded" || b.Reason != pluginNotLoadedDisabled {
			t.Errorf("各看各的开关:a %+v,b %+v", a, b)
		}
		askPlugin("plugin:org.example.a")
		synctest.Wait()
		if mp.hosts.launched() != 1 {
			t.Errorf("加载了的那个问得到,问它时才拉进程:拉了 %d 次", mp.hosts.launched())
		}

		empty := load(`{"lyric_plugins":{"enabled":true,"plugins":[]}}`)
		mp.settings.Store(&empty)
		mp.manager.reconcile()
		if len(registeredPlugins()) != 0 || mp.manager.isActive() || mp.status() != nil {
			t.Errorf("enabled 写着 true、名单是空的:不干活,登记 %v", registeredPlugins())
		}
	})
}

// 设置热重读时,歌词源插件的开关变了才叫总管对一遍;别的设置变了不叫。
func TestFeaturesReloadKicksLyricPluginsOnlyWhenTheirSwitchesChange(t *testing.T) {
	resetFeaturesForTest(t)
	drain := func() bool {
		select {
		case <-lyricPluginKick:
			return true
		default:
			return false
		}
	}
	drain()
	t.Cleanup(func() { drain() })
	path := filepath.Join(t.TempDir(), "features.json")
	write := func(body string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
		// 探盘有节流,修改时刻也可能落在同一个刻度里:都往前推一下。
		later := time.Now().Add(time.Duration(len(body)) * time.Second)
		_ = os.Chtimes(path, later, later)
		featuresCheckedAt.Store(0)
		features()
		featuresReloadWork.Wait()
	}
	write(`{"lyrics_auto_upgrade":true}`)
	setFeatures(loadFeatureFlags(path))
	setFeaturesPath(path)
	write(`{"lyrics_auto_upgrade":false}`)
	if features().LyricsAutoUpgrade || drain() {
		t.Fatal("别的设置变了不该叫插件总管")
	}
	write(`{"lyrics_auto_upgrade":false,"lyric_plugins":{"plugins":["org.example.a"]}}`)
	if !features().LyricPlugins.anyOn() || !drain() {
		t.Fatal("开了第一个插件要叫插件总管")
	}
	write(`{"lyrics_auto_upgrade":true,"lyric_plugins":{"plugins":["org.example.a"]}}`)
	if drain() {
		t.Fatal("插件的开关没变不该叫")
	}
	write(`{"lyrics_auto_upgrade":true,"lyric_plugins":{"enabled":false,"plugins":["org.example.a"]}}`)
	if !features().LyricPlugins.anyOn() || drain() {
		t.Fatal("只多了一个不读的 enabled 键:开关没变,不该叫")
	}
	write(`{"lyrics_auto_upgrade":true,"lyric_plugins":{"plugins":["org.example.a","org.example.b"]}}`)
	if !drain() {
		t.Fatal("某个插件的开关变了要叫")
	}
	write(`{"lyrics_auto_upgrade":true}`)
	if features().LyricPlugins.anyOn() || !drain() {
		t.Fatal("最后一个插件关掉要叫")
	}
}

// 一个插件都没开(装着的也算):不读插件目录、不找 plugin-host、不碰登记表、不拉进程、不写状态文件,后台也不定时醒来。
func TestLyricPluginsWithNoneSwitchedOnDoNothing(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		mp := newManagedPlugins(t, sourceScript{})
		pluginFixture{id: "org.example.a"}.install(t, mp.root, "")
		// 装着、还带着独立来源的声明,但开关没开。
		mp.settings.Store(&lyricPluginSettings{Independent: pluginsOn("org.example.a")})
		before := lyricRegistryCurrent.Load()
		mp.manager.reconcile()
		ctx, cancel := context.WithCancel(context.Background())
		kick := make(chan struct{}, 1)
		done := make(chan struct{})
		go func() {
			defer close(done)
			mp.manager.run(ctx, kick)
		}()
		time.Sleep(time.Hour)
		synctest.Wait()
		if got := mp.reads.Load(); got != 2 {
			t.Errorf("一个都没开的一个小时里读了 %d 次开关,期望只有开头的两次(没有定时醒来)", got)
		}
		kick <- struct{}{}
		synctest.Wait()
		if got := mp.reads.Load(); got != 3 {
			t.Errorf("被叫一次对一遍:读了 %d 次开关", got)
		}
		cancel()
		<-done
		if lyricRegistryCurrent.Load() != before || len(registeredPlugins()) != 0 || mp.registers.Load() != 0 {
			t.Error("一个都没开时不该碰登记表")
		}
		if mp.hostAsked.Load() != 0 || mp.hosts.launched() != 0 || mp.status() != nil || len(mp.logs()) != 0 || mp.manager.isActive() {
			t.Errorf("一个都没开时不找 plugin-host、不拉进程、不写状态文件、不记日志:找了 %d 次,拉了 %d 次,日志 %v",
				mp.hostAsked.Load(), mp.hosts.launched(), mp.logs())
		}
		if got := mp.scans.Load(); got != 0 {
			t.Errorf("一个都没开时不读插件目录:读了 %d 次", got)
		}
		entries, err := os.ReadDir(filepath.Dir(mp.root))
		if err != nil || len(entries) != 1 {
			t.Errorf("数据目录里除了插件目录不该多出东西:%v %v", entries, err)
		}
	})
}

// 有开着的插件:过了关、自己的开关也开着的插件按目录名的先后登记成 `plugin:<id>`,进程到第一次用到才拉;没加载的各有
// 原因,都写进状态文件;内容没变的下一遍不重新登记。
func TestLyricPluginsLoadWhatIsInstalledAndSwitchedOn(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		mp := newManagedPlugins(t, sourceScript{})
		pluginFixture{id: "org.example.b", manifest: map[string]any{"version": "2.1.0"}}.install(t, mp.root, "")
		pluginFixture{id: "org.example.a"}.install(t, mp.root, "")
		pluginFixture{id: "org.example.off"}.install(t, mp.root, "")
		pluginFixture{id: "org.example.bad", meta: map[string]any{"sha256": strings.Repeat("0", 64)}}.install(t, mp.root, "")
		mp.switchOn("org.example.a", "org.example.b", "org.example.bad", "org.example.gone")
		mp.manager.reconcile()

		if got := registeredPlugins(); !slices.Equal(got, []string{"plugin:org.example.a", "plugin:org.example.b"}) {
			t.Fatalf("登记的来源 %v", got)
		}
		d := lyricProviders().descriptor("plugin:org.example.a")
		if d.Origin != originDynamic || d.HourlyBudget != pluginHourlyBudget || d.Privileges != 0 {
			t.Errorf("登记的描述符 %+v", d)
		}
		if mp.hosts.launched() != 0 || mp.registers.Load() != 1 {
			t.Errorf("登记时不拉进程、只换一次登记表:拉了 %d 次,换了 %d 次", mp.hosts.launched(), mp.registers.Load())
		}
		status := mp.status()
		if status == nil || !status.HostAvailable || status.PID != os.Getpid() || status.UpdatedAt != time.Now().Unix() || len(status.Plugins) != 4 {
			t.Fatalf("状态文件 %+v", status)
		}
		want := []pluginStatusEntry{
			{ID: "org.example.a", State: "loaded", Version: "1.0.0", Host: &pluginStatusHost{}},
			{ID: "org.example.b", State: "loaded", Version: "2.1.0", Host: &pluginStatusHost{}},
			{ID: "org.example.bad", State: "not_loaded", Reason: pluginNotLoadedSHA256, Detail: "plugin.js is not the file that was installed"},
			{ID: "org.example.off", State: "not_loaded", Reason: pluginNotLoadedDisabled},
		}
		if !reflect.DeepEqual(status.Plugins, want) {
			t.Errorf("状态文件里的插件\n%+v\n期望\n%+v", status.Plugins, want)
		}
		logs := strings.Join(mp.logs(), "\n")
		for _, line := range []string{"lyrics: plugins switched on", "lyrics: plugin:org.example.a loaded (version 1.0.0)",
			`lyrics: plugin directory "org.example.bad" not loaded: sha256_mismatch`} {
			if !strings.Contains(logs, line) {
				t.Errorf("日志里该有 %q:\n%s", line, logs)
			}
		}

		// 再对一遍:什么都没变,不换登记表、不重写状态文件、不再记日志。
		provider, written, logged := lyricProviders().provider("plugin:org.example.a"), mp.status().UpdatedAt, len(mp.logs())
		time.Sleep(time.Minute)
		mp.manager.reconcile()
		if mp.registers.Load() != 1 || lyricProviders().provider("plugin:org.example.a") != provider || mp.status().UpdatedAt != written || len(mp.logs()) != logged {
			t.Errorf("没变的一遍不该有动静:换了 %d 次登记表,日志 %v", mp.registers.Load(), mp.logs()[logged:])
		}

		// 用到的时候才拉进程;状态文件跟着进程的状态走。
		askPlugin("plugin:org.example.a")
		synctest.Wait()
		mp.manager.publishStatus()
		if mp.hosts.launched() != 1 || !mp.entry("org.example.a").Host.Running || mp.entry("org.example.b").Host.Running {
			t.Errorf("问过的那个插件的进程在跑:拉了 %d 次,%+v", mp.hosts.launched(), mp.entry("org.example.a").Host)
		}
	})
}

// 找不到 plugin-host:插件一个都不登记、不读插件目录,只记一次日志;状态文件写明。之后找到了就照常加载。
func TestLyricPluginsNeedTheHostExecutable(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		mp := newManagedPlugins(t, sourceScript{})
		pluginFixture{id: "org.example.a"}.install(t, mp.root, "")
		mp.switchOn("org.example.a")
		missing := errPluginHostMissing
		mp.hostErr.Store(&missing)
		for range 3 {
			mp.manager.reconcile()
		}
		status := mp.status()
		if len(registeredPlugins()) != 0 || mp.registers.Load() != 0 || status == nil || status.HostAvailable || len(status.Plugins) != 0 {
			t.Errorf("没有 plugin-host 时不登记:%v,状态 %+v", registeredPlugins(), status)
		}
		if logs := mp.logs(); !slices.Equal(logs, []string{"lyrics: plugins switched on", "lyrics: plugins are unavailable: " + errPluginHostMissing.Error()}) {
			t.Errorf("只记一次日志:%q", logs)
		}
		mp.hostErr.Store(nil)
		mp.manager.reconcile()
		if got := registeredPlugins(); !slices.Equal(got, []string{"plugin:org.example.a"}) || !mp.status().HostAvailable {
			t.Errorf("找到之后照常加载:%v", got)
		}
		// 加载着的时候可执行文件没了:全撤。
		mp.hostErr.Store(&missing)
		mp.manager.reconcile()
		if len(registeredPlugins()) != 0 || mp.status().HostAvailable || mp.manager.loaded["org.example.a"] != nil {
			t.Errorf("可执行文件没了之后全撤:%v", registeredPlugins())
		}
	})
}

// pluginOutboundTraces 给一个源名留下出站这一层的五样状态,返回一个函数报此刻还剩哪几样。
func pluginOutboundTraces(t *testing.T, source string) func() []string {
	t.Helper()
	guard, breaker := sharedHostGuard(), sharedLyricSourceBreaker()
	breaker.coolSource(source, time.Hour)
	breaker.mu.Lock()
	breaker.transport[source] = &lyricSourceTransportState{}
	breaker.endpointOK[source] = map[string]time.Time{"x": time.Now()}
	breaker.mu.Unlock()
	scope := source + " "
	guard.mu.Lock()
	guard.health[scope+"lyrics.example/search"] = &endpointHealth{fails: 3}
	guard.blocked[scope+"lyrics.example/search"] = time.Now().Add(time.Hour)
	guard.bgPause[scope+"lyrics.example"] = &lyricSourceBackgroundPause{until: time.Now().Add(time.Hour)}
	guard.sourceHits[source] = []time.Time{time.Now()}
	guard.mu.Unlock()
	guard.holdSource(source, laneBackground)
	guard.holdSource(source, laneForeground)
	guard.holdSource(source, laneSecondary)
	slots := lyricSourceSlotsFor(source)
	return func() []string {
		var left []string
		if _, cooling := breaker.coolingDown(source); cooling {
			left = append(left, "熔断器里的冷却")
		}
		breaker.mu.Lock()
		if breaker.transport[source] != nil || breaker.endpointOK[source] != nil {
			left = append(left, "熔断器里的传输层记录")
		}
		breaker.mu.Unlock()
		guard.mu.Lock()
		if guard.health[scope+"lyrics.example/search"] != nil || !guard.blocked[scope+"lyrics.example/search"].IsZero() {
			left = append(left, "出站闸里的接口熔断")
		}
		if guard.bgPause[scope+"lyrics.example"] != nil {
			left = append(left, "出站闸里的后台暂停")
		}
		if len(guard.sourceHits[source]) != 0 {
			left = append(left, "小时额度")
		}
		held := 0
		for key := range guard.sourceHeld {
			if strings.HasPrefix(key, source+"|") {
				held++
			}
		}
		guard.mu.Unlock()
		if held != 0 {
			left = append(left, "出站闸里的排队拦截")
		}
		if lyricSourceSlotsFor(source) == slots {
			left = append(left, "在途名额通道")
		}
		return left
	}
}

// 插件被停用、开着的一个不剩、目录没了、文件被改坏:登记撤掉、进程收掉、它名下的出站状态清掉(别的插件的不动)。
// 内容换新:登记换成新的一份、旧进程收掉,出站状态留着(冷却不因为更新就没了)。
func TestLyricPluginsUnloadAndReplace(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var shutdowns atomic.Int32
		mp := newManagedPlugins(t, sourceScript{beforeShutdown: func() { shutdowns.Add(1) }})
		ids := []string{"org.example.a", "org.example.b", "org.example.c", "org.example.d", "org.example.e"}
		traces := map[string]func() []string{}
		for _, id := range ids {
			pluginFixture{id: id}.install(t, mp.root, "")
		}
		mp.switchOn(ids...)
		mp.manager.reconcile()
		for _, id := range ids {
			askPlugin("plugin:" + id)
			traces[id] = pluginOutboundTraces(t, "plugin:"+id)
		}
		synctest.Wait()
		if mp.hosts.launched() != 5 || len(registeredPlugins()) != 5 {
			t.Fatalf("五个插件各有一个进程:拉了 %d 次,登记 %v", mp.hosts.launched(), registeredPlugins())
		}
		old := map[string]*loadedPlugin{}
		for id, plugin := range mp.manager.loaded {
			old[id] = plugin
		}
		gone := func(id string, host int) {
			t.Helper()
			if lyricProviders().descriptor("plugin:"+id) != nil || mp.manager.loaded[id] != nil {
				t.Errorf("%s 该从登记表里撤掉", id)
			}
			if !mp.hosts.handle(host).exited() || mp.hosts.handle(host).wasKilled() {
				t.Errorf("%s 的进程该收尾退出", id)
			}
			if _, err := old[id].supervisor.Dial(context.Background()); !errors.Is(err, errPluginHostRetired) {
				t.Errorf("%s 撤掉之后不该再拉进程:%v", id, err)
			}
			if left := traces[id](); len(left) != 0 {
				t.Errorf("%s 撤掉之后出站这一层还留着:%v", id, left)
			}
		}

		// a:它自己的开关关掉。
		mp.switchOn(ids[1:]...)
		mp.manager.reconcile()
		gone("org.example.a", 0)
		if mp.entry("org.example.a").Reason != pluginNotLoadedDisabled {
			t.Errorf("状态文件里 a 的原因:%+v", mp.entry("org.example.a"))
		}
		// b:目录没了。
		if err := os.RemoveAll(filepath.Join(mp.root, "org.example.b")); err != nil {
			t.Fatal(err)
		}
		mp.manager.reconcile()
		gone("org.example.b", 1)
		// c:plugin.js 被改了(meta.json 没跟着改)。
		appendFile(t, filepath.Join(mp.root, "org.example.c", pluginScriptFileName), "// tampered\n")
		mp.manager.reconcile()
		gone("org.example.c", 2)
		if mp.entry("org.example.c").Reason != pluginNotLoadedSHA256 {
			t.Errorf("状态文件里 c 的原因:%+v", mp.entry("org.example.c"))
		}
		if got := registeredPlugins(); !slices.Equal(got, []string{"plugin:org.example.d", "plugin:org.example.e"}) || shutdowns.Load() != 3 {
			t.Fatalf("还登记着 %v,收了 %d 个进程", got, shutdowns.Load())
		}
		for _, id := range ids[3:] {
			if left := traces[id](); len(left) != 7 || mp.manager.loaded[id] != old[id] {
				t.Errorf("没动的 %s 不该受连累:还留着 %v", id, left)
			}
		}

		// d:换了一份内容(plugin.js 和 meta.json 都换了):登记的换成新的一份,旧进程收掉,出站状态留着。
		pluginFixture{id: "org.example.d", manifest: map[string]any{"version": "1.1.0"}}.install(t, mp.root, "")
		mp.manager.reconcile()
		replaced := mp.manager.loaded["org.example.d"]
		if replaced == nil || replaced == old["org.example.d"] || lyricProviders().descriptor("plugin:org.example.d") == nil {
			t.Fatal("换了内容的插件该换成新的一份")
		}
		if !mp.hosts.handle(3).exited() || shutdowns.Load() != 4 || mp.entry("org.example.d").Version != "1.1.0" {
			t.Errorf("旧进程该收掉、状态文件里是新版本:%+v", mp.entry("org.example.d"))
		}
		if _, err := old["org.example.d"].supervisor.Dial(context.Background()); !errors.Is(err, errPluginHostRetired) {
			t.Errorf("旧的那一份不该再拉进程:%v", err)
		}
		if left := traces["org.example.d"](); len(left) != 7 {
			t.Errorf("换新不清出站状态:还留着 %v", left)
		}
		askPlugin("plugin:org.example.d")
		synctest.Wait()
		if mp.hosts.launched() != 6 {
			t.Errorf("新的一份用到时另拉进程:拉了 %d 次", mp.hosts.launched())
		}

		// 剩下的也关掉(开着的一个不剩):全撤,状态文件删掉,登记表回到只有内置来源的那一份。
		mp.settings.Store(&lyricPluginSettings{})
		mp.manager.reconcile()
		gone("org.example.e", 4)
		if left := traces["org.example.d"](); len(left) != 0 {
			t.Errorf("全关掉之后 d 的出站状态也清掉:%v", left)
		}
		if len(registeredPlugins()) != 0 || lyricRegistryCurrent.Load() != builtinLyricRegistry() || mp.status() != nil || mp.manager.isActive() || shutdowns.Load() != 6 {
			t.Errorf("全关掉之后:登记 %v,状态文件 %v,收了 %d 个进程", registeredPlugins(), mp.status(), shutdowns.Load())
		}
		registers := mp.registers.Load()
		mp.manager.reconcile()
		if mp.registers.Load() != registers || mp.hostAsked.Load() == 0 {
			t.Error("关着之后再对一遍什么都不做")
		}
	})
}

// 小时额度文件里的记录:插件被撤掉时连同文件里的那一份一起清;别的来源的记录留着。
func TestForgetPluginSourceStateClearsTheBudgetFile(t *testing.T) {
	guard, _ := useFreshOutboundState(t)
	guard.sourceBudget = func(string) int { return 60 }
	path := filepath.Join(t.TempDir(), "budget.json")
	guard.useSourceBudgetFile(path)
	for range 3 {
		guard.noteSourceHit("plugin:org.example.a")
		guard.noteSourceHit("plugin:org.example.b")
	}
	read := func() map[string][]int64 {
		t.Helper()
		raw, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		var saved map[string][]int64
		if err := json.Unmarshal(raw, &saved); err != nil {
			t.Fatal(err)
		}
		return saved
	}
	if saved := read(); len(saved["plugin:org.example.a"]) != 3 || len(saved["plugin:org.example.b"]) != 3 {
		t.Fatalf("额度文件 %v", saved)
	}
	forgetPluginSourceState("plugin:org.example.a")
	saved := read()
	if _, has := saved["plugin:org.example.a"]; has || len(saved["plugin:org.example.b"]) != 3 {
		t.Errorf("清掉之后额度文件 %v", saved)
	}
	if left, _ := guard.sourceBudgetLeft("plugin:org.example.a"); left != 60 {
		t.Errorf("清掉之后额度从头算:还剩 %d", left)
	}
	if left, _ := guard.sourceBudgetLeft("plugin:org.example.b"); left != 57 {
		t.Errorf("别的来源的额度不动:还剩 %d", left)
	}
	// 文件里本来就没有它的记录:不重写文件。
	before, _ := os.Stat(path)
	forgetPluginSourceState("plugin:org.example.never")
	if after, _ := os.Stat(path); !after.ModTime().Equal(before.ModTime()) {
		t.Error("没有记录时不该重写额度文件")
	}
}

// 登记表没收的那个插件标成 rejected,别的照常登记;之后不反复去撞。
func TestLyricPluginsRejectedByTheRegistryAreMarked(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		mp := newManagedPlugins(t, sourceScript{})
		pluginFixture{id: "org.example.a"}.install(t, mp.root, "")
		pluginFixture{id: "org.example.b"}.install(t, mp.root, "")
		mp.switchOn("org.example.a", "org.example.b")
		mp.manager.register = func(providers []LyricProvider, grants map[string]dynamicSourceGrant) error {
			mp.registers.Add(1)
			for _, p := range providers {
				if p.Descriptor().Name == "plugin:org.example.a" {
					return &dynamicSourceError{Source: "plugin:org.example.a", Rule: dynamicSourceRuleNameReserved, Detail: "nope"}
				}
			}
			return setDynamicLyricProvidersWith(providers, grants)
		}
		mp.manager.reconcile()
		if got := registeredPlugins(); !slices.Equal(got, []string{"plugin:org.example.b"}) || mp.registers.Load() != 2 {
			t.Fatalf("登记 %v,换了 %d 次", got, mp.registers.Load())
		}
		if e := mp.entry("org.example.a"); e.State != "not_loaded" || e.Reason != pluginNotLoadedRejected || e.Detail != dynamicSourceRuleNameReserved {
			t.Errorf("状态文件里 a:%+v", e)
		}
		mp.manager.reconcile()
		if mp.registers.Load() != 2 {
			t.Errorf("被拒的不反复去撞:换了 %d 次", mp.registers.Load())
		}
		// 登记表报的不是哪个来源的问题:这一遍不换,下一遍再试。
		mp.manager.register = func([]LyricProvider, map[string]dynamicSourceGrant) error { return errors.New("boom") }
		mp.switchOn("org.example.b")
		pluginFixture{id: "org.example.b", manifest: map[string]any{"version": "3.0.0"}}.install(t, mp.root, "")
		mp.manager.reconcile()
		if got := registeredPlugins(); !slices.Equal(got, []string{"plugin:org.example.b"}) || !strings.Contains(strings.Join(mp.logs(), "\n"), "plugins could not be registered: boom") {
			t.Errorf("换不了登记表时原来的那一组留着:%v\n%v", got, mp.logs())
		}
	})
}

// 进程的死因、退避、加载不了的错误码写进状态文件;引擎退出时进程收掉、登记撤掉、状态文件删掉,额度文件不动。
func TestLyricPluginsPublishHostStateAndShutDown(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var mp *managedPlugins
		mp = newManagedPlugins(t, sourceScript{
			load: func(p *rpcPeer, request map[string]any) {
				if mp.hosts.handleOf(p).pid == 4000 {
					p.fail(request, rpcPluginError, map[string]any{"code": "SYNTAX_ERROR"})
					return
				}
				p.reply(request, map[string]any{"apiVersion": "0.1", "exports": map[string]any{"lyrics": []any{"search"}}})
			},
			call: func(p *rpcPeer, _ map[string]any) { mp.hosts.handleOf(p).die(87) },
		})
		pluginFixture{id: "org.example.a"}.install(t, mp.root, "")
		pluginFixture{id: "org.example.b"}.install(t, mp.root, "")
		mp.switchOn("org.example.a", "org.example.b")
		guard := sharedHostGuard()
		guard.sourceBudget = func(string) int { return 60 }
		budget := filepath.Join(t.TempDir(), "budget.json")
		guard.useSourceBudgetFile(budget)
		guard.noteSourceHit("plugin:org.example.b")
		ctx, cancel := context.WithCancel(context.Background())
		done := make(chan struct{})
		go func() {
			defer close(done)
			mp.manager.run(ctx, make(chan struct{}))
		}()
		synctest.Wait()

		askPlugin("plugin:org.example.a")
		synctest.Wait()
		if a := mp.entry("org.example.a"); a.State != "loaded" || a.Host.LoadError != "SYNTAX_ERROR" || a.Host.Running || a.Host.LastEnd == nil || a.Host.LastEnd.Reason != pluginHostEndLoadFailed {
			t.Errorf("加载不了的插件:%+v %+v", a, a.Host)
		}
		crashed := time.Now().Unix()
		askPlugin("plugin:org.example.b")
		askPlugin("plugin:org.example.b")
		synctest.Wait()
		b := mp.entry("org.example.b")
		wantEnd := &pluginStatusEnd{Reason: pluginHostEndUnresponsive, ExitCode: 87, At: crashed}
		if b.Host.Running || !reflect.DeepEqual(b.Host.LastEnd, wantEnd) || b.Host.RetryAt != crashed+int64(pluginHostBackoffBase/time.Second) {
			t.Errorf("连着两次死掉的插件:%+v 死因 %+v", b.Host, b.Host.LastEnd)
		}
		// 有开着的插件时每 2 秒对一遍:新放进来的插件不用谁叫就加载。
		pluginFixture{id: "org.example.c"}.install(t, mp.root, "")
		mp.switchOn("org.example.a", "org.example.b", "org.example.c")
		time.Sleep(pluginRescanInterval)
		synctest.Wait()
		if lyricProviders().descriptor("plugin:org.example.c") == nil {
			t.Error("开着时该定时对一遍")
		}

		cancel()
		<-done
		if len(registeredPlugins()) != 0 || mp.status() != nil || mp.manager.isActive() {
			t.Errorf("引擎退出时登记撤掉、状态文件删掉:%v", registeredPlugins())
		}
		raw, err := os.ReadFile(budget)
		if err != nil || !strings.Contains(string(raw), "plugin:org.example.b") {
			t.Errorf("引擎退出不清额度文件(几个引擎进程共用):%s %v", raw, err)
		}
		for i := range mp.hosts.launched() {
			if !mp.hosts.handle(i).exited() {
				t.Errorf("第 %d 个进程没收掉", i)
			}
		}
	})
}

// 一次性子命令:开头把开着的插件登记好,不写状态文件;结束前收掉自己拉的进程、撤掉登记。常驻进程的入口同一套,另写
// 状态文件、跟着 ctx 收尾。
func TestLyricPluginEntryPoints(t *testing.T) {
	useFreshOutboundState(t)
	dir := t.TempDir()
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	saved := pluginHostExecutablePath
	pluginHostExecutablePath = func() (string, error) { return "/fake/" + pluginHostBinaryName, nil }
	t.Cleanup(func() {
		pluginHostExecutablePath = saved
		_ = setDynamicLyricProviders(nil)
	})
	pluginFixture{id: "org.example.a"}.install(t, filepath.Join(dir, pluginsDirName), "")
	statusPath := filepath.Join(dir, clientName+"-lyric-plugins-status.json")

	setFeatureForTest(t, func(f *featureFlags) { f.LyricPlugins = lyricPluginSettings{} })
	loadLyricPluginsOnce(true)()
	stopDaemon := startLyricPlugins(context.Background())
	if len(registeredPlugins()) != 0 {
		t.Fatal("一个都没开时两个入口都不登记")
	}
	stopDaemon()
	if _, err := os.Stat(statusPath); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("一个都没开时不写状态文件")
	}

	setFeatureForTest(t, func(f *featureFlags) {
		f.LyricPlugins = lyricPluginSettings{On: pluginsOn("org.example.a")}
	})
	stop := loadLyricPluginsOnce(true)
	if got := registeredPlugins(); !slices.Equal(got, []string{"plugin:org.example.a"}) {
		t.Fatalf("子命令开头登记:%v", got)
	}
	if _, err := os.Stat(statusPath); !errors.Is(err, os.ErrNotExist) {
		t.Error("子命令不写状态文件")
	}
	stop()
	if len(registeredPlugins()) != 0 {
		t.Error("子命令结束前撤掉登记")
	}

	ctx, cancel := context.WithCancel(context.Background())
	stopDaemon = startLyricPlugins(ctx)
	if got := registeredPlugins(); !slices.Equal(got, []string{"plugin:org.example.a"}) {
		t.Fatalf("常驻进程的入口返回时已经登记好:%v", got)
	}
	if _, err := os.Stat(statusPath); err != nil {
		t.Errorf("常驻进程写状态文件:%v", err)
	}
	cancel()
	stopDaemon()
	if _, err := os.Stat(statusPath); !errors.Is(err, os.ErrNotExist) || len(registeredPlugins()) != 0 {
		t.Error("常驻进程收尾时撤掉登记、删掉状态文件")
	}
}

// 三个会问歌词源的进程入口都接着歌词源插件这一层:常驻进程启动时接、退出前收;手动搜索和设置页测试在共用额度之后、
// 发请求之前登记。别的子命令不接。
func TestLyricPluginsAreWiredIntoTheThreeEntryPoints(t *testing.T) {
	main := readSource(t, "main.go")
	if countCode(main, "stopLyricPlugins := startLyricPlugins(ctx)") != 1 || !containsCode(main, "err = run(ctx, cfg, lb)\n\t// 自己拉起的 plugin-host 进程在退出前收掉。\n\tstopLyricPlugins()") {
		t.Error("main.go:常驻进程启动时接上歌词源插件、run 返回之后收掉")
	}
	// 手动搜索里出的错计进自动停用,设置页「测试」是用户亲手点的、不计。
	for file, load := range map[string]string{"searchcli.go": "defer loadLyricPluginsOnce(true)()", "testlyricsourcescli.go": "defer loadLyricPluginsOnce(false)()"} {
		src := readSource(t, file)
		quota, loaded := strings.Index(src, "useSharedLyricSourceQuota()"), strings.Index(src, load)
		if quota < 0 || loaded < quota || countCode(src, "loadLyricPluginsOnce(") != 1 {
			t.Errorf("%s:共用额度之后、发请求之前登记歌词源插件(%s),结束前收掉", file, load)
		}
	}
	entries, err := os.ReadDir(".")
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range entries {
		name := e.Name()
		if !strings.HasSuffix(name, ".go") || strings.HasSuffix(name, "_test.go") || slices.Contains([]string{"main.go", "searchcli.go", "testlyricsourcescli.go", "pluginloader.go"}, name) {
			continue
		}
		if src := readSource(t, name); strings.Contains(src, "loadLyricPluginsOnce(") || strings.Contains(src, "startLyricPlugins(") {
			t.Errorf("%s 也接了歌词源插件:只有常驻进程、手动搜索、设置页测试接", name)
		}
	}
}

// 常驻的那个循环跟着「有没有开着的插件」走:开了第一个,被叫一次就加载、之后每 2 秒把目录过一遍;最后一个关掉,登记
// 撤掉、状态文件删掉,之后不再定时醒来、不再读目录;再开又接着干。
func TestLyricPluginsRescanOnlyWhileOneIsSwitchedOn(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		mp := newManagedPlugins(t, sourceScript{})
		pluginFixture{id: "org.example.a"}.install(t, mp.root, "")
		ctx, cancel := context.WithCancel(context.Background())
		kick := make(chan struct{}, 1)
		done := make(chan struct{})
		go func() {
			defer close(done)
			mp.manager.run(ctx, kick)
		}()
		time.Sleep(time.Hour)
		synctest.Wait()
		if mp.scans.Load() != 0 || mp.hostAsked.Load() != 0 || mp.reads.Load() != 1 || mp.status() != nil {
			t.Fatalf("装着、没开:不读目录、不找 plugin-host、不定时醒来:读目录 %d 次,读开关 %d 次", mp.scans.Load(), mp.reads.Load())
		}

		mp.switchOn("org.example.a")
		kick <- struct{}{}
		synctest.Wait()
		if got := registeredPlugins(); !slices.Equal(got, []string{"plugin:org.example.a"}) || mp.scans.Load() != 1 || mp.entry("org.example.a").State != "loaded" {
			t.Fatalf("开了第一个:被叫一次就加载,不用再开别的:%v,读目录 %d 次", got, mp.scans.Load())
		}
		askPlugin("plugin:org.example.a")
		synctest.Wait()
		if mp.hosts.launched() != 1 {
			t.Errorf("加载了就问得到,问它时拉进程:拉了 %d 次", mp.hosts.launched())
		}
		time.Sleep(5 * pluginRescanInterval)
		synctest.Wait()
		if got := mp.scans.Load(); got != 6 {
			t.Errorf("开着时每 %v 过一遍目录:5 个间隔后共 %d 遍,期望 6", pluginRescanInterval, got)
		}

		mp.switchOn()
		kick <- struct{}{}
		synctest.Wait()
		scans, reads, asked := mp.scans.Load(), mp.reads.Load(), mp.hostAsked.Load()
		if len(registeredPlugins()) != 0 || mp.status() != nil || mp.manager.isActive() || !mp.hosts.handle(0).exited() {
			t.Fatalf("最后一个关掉:登记撤掉、状态文件删掉、进程收掉:%v", registeredPlugins())
		}
		time.Sleep(time.Hour)
		synctest.Wait()
		if mp.scans.Load() != scans || mp.reads.Load() != reads || mp.hostAsked.Load() != asked {
			t.Errorf("全关着的一个小时里:读目录 %d → %d,读开关 %d → %d,找 plugin-host %d → %d(都不该变)",
				scans, mp.scans.Load(), reads, mp.reads.Load(), asked, mp.hostAsked.Load())
		}

		mp.switchOn("org.example.a")
		kick <- struct{}{}
		synctest.Wait()
		time.Sleep(pluginRescanInterval)
		synctest.Wait()
		if got := registeredPlugins(); !slices.Equal(got, []string{"plugin:org.example.a"}) || mp.scans.Load() != scans+2 {
			t.Errorf("再开:接着干、接着定时过目录:%v,读目录 %d 次(之前 %d)", got, mp.scans.Load(), scans)
		}
		cancel()
		<-done
	})
}
