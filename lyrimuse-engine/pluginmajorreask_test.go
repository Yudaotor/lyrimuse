package main

import (
	"context"
	"encoding/json"
	"maps"
	"os"
	"slices"
	"testing"
	"time"
)

// registerPluginVersions:把运行时登记的来源换成这几个插件(id → 清单 version),onDemand 里列的 id 只在播放那一侧问。
func registerPluginVersions(t *testing.T, versions map[string]string, onDemand ...string) {
	t.Helper()
	var providers []LyricProvider
	for _, id := range slices.Sorted(maps.Keys(versions)) {
		patch := map[string]any{"id": id, "version": versions[id]}
		if slices.Contains(onDemand, id) {
			patch["rounds"] = "onDemand"
		}
		providers = append(providers, newPluginLyricProvider(newPluginSource(rpcTestManifest(t, patch), "", nil, pluginHostServices{}, pluginEngineLimits{})))
	}
	if err := setDynamicLyricProviders(providers); err != nil {
		t.Fatalf("登记被拒:%v", err)
	}
}

func TestPluginMajorVersion(t *testing.T) {
	for version, want := range map[string]int{"0.9.0": 0, "1.2.3": 1, "12.0.0-beta.1+build": 12} {
		if got, ok := pluginMajorVersion(version); !ok || got != want {
			t.Errorf("pluginMajorVersion(%q) = %d, %v,要 %d", version, got, ok, want)
		}
	}
	for _, version := range []string{"", "1", "1.2", "v1.2.3", "one.two.three"} {
		if _, ok := pluginMajorVersion(version); ok {
			t.Errorf("pluginMajorVersion(%q) 不是 semver,不该认", version)
		}
	}
}

// 没歌词的条目:问过的插件来源主版本号变了,不等退避补一次;小版本、修订号变了照退避走。
func TestNeedsLyricsFirstFillAfterPluginMajorChange(t *testing.T) {
	withFeaturesFile(t, `{"lyrics_sources":["netease"]}`)
	t.Cleanup(func() { _ = setDynamicLyricProviders(nil) })
	const source = "plugin:org.example.reask"
	registerPluginVersions(t, map[string]string{"org.example.reask": "1.4.0"})

	_, round := withLyricSourceRound(context.Background())
	if !slices.Contains(round.enabledSources(), source) {
		t.Fatalf("登记着的插件来源该在开着的名单里: %v", round.enabledSources())
	}
	if got := round.pluginMajorVersions(); !maps.Equal(got, map[string]int{source: 1}) {
		t.Fatalf("这一轮记的主版本 = %v,要 {%s: 1}", got, source)
	}
	var none *lyricSourceRound
	if none.pluginMajorVersions() != nil {
		t.Error("没有 round(CLI 路径)该返回 nil")
	}

	now := time.Now().Unix()
	empty := enrichEntry{TS: now, LyricsSourcesEnabled: round.enabledSources(), LyricsPluginMajors: round.pluginMajorVersions()}
	if needsLyricsFirstFill(empty) {
		t.Fatal("版本没变、刚搜过,该等退避")
	}
	for _, version := range []string{"1.5.0", "1.4.1", "1.99.0-rc.1"} {
		registerPluginVersions(t, map[string]string{"org.example.reask": version})
		if needsLyricsFirstFill(empty) {
			t.Errorf("1.4.0 → %s 主版本没变,不该补搜", version)
		}
	}
	for _, version := range []string{"2.0.0", "0.9.0", "10.0.0"} {
		registerPluginVersions(t, map[string]string{"org.example.reask": version})
		if !needsLyricsFirstFill(empty) {
			t.Errorf("1.4.0 → %s 主版本变了,该马上补搜", version)
		}
	}

	registerPluginVersions(t, map[string]string{"org.example.reask": "2.0.0"})
	majors := map[string]int{source: 1}
	enabled := round.enabledSources()
	for name, e := range enrichMapOf(map[string]enrichEntry{
		"老条目没记主版本":    {TS: now, LyricsSourcesEnabled: enabled},
		"记的是别的来源":     {TS: now, LyricsSourcesEnabled: enabled, LyricsPluginMajors: map[string]int{"plugin:org.example.other": 1}},
		"记的就是现在这一版":   {TS: now, LyricsSourcesEnabled: enabled, LyricsPluginMajors: map[string]int{source: 2}},
		"标了纯音乐":       {TS: now, LyricsSourcesEnabled: enabled, LyricsPluginMajors: majors, Instrumental: true},
		"手改过":         {TS: now, LyricsSourcesEnabled: enabled, LyricsPluginMajors: majors, ManualLyrics: true},
		"有歌词":         {TS: now, LyricsSourcesEnabled: enabled, LyricsPluginMajors: majors, Lyrics: bt("[00:01.00]x")},
		"刚补过、那一轮没连上源": {TS: now, LyricsSourcesEnabled: enabled, LyricsPluginMajors: majors, LyricsFillTS: now - 5},
	}).all() {
		if needsLyricsFirstFill(e) {
			t.Errorf("%s:不该补搜", name)
		}
	}
	retried := enrichEntry{TS: now, LyricsSourcesEnabled: enabled, LyricsPluginMajors: majors,
		LyricsFillTS: now - int64(lyricsFillSkippedReadyRetryInterval/time.Second)}
	if !needsLyricsFirstFill(retried) {
		t.Error("上次补空没连上、已经隔了 30 秒,该再来")
	}

	// 补完之后条目记的是新主版本,不再触发。
	_, after := withLyricSourceRound(context.Background())
	refilled := enrichEntry{TS: now, LyricsSourcesEnabled: after.enabledSources(), LyricsPluginMajors: after.pluginMajorVersions()}
	if needsLyricsFirstFill(refilled) {
		t.Errorf("补过之后记的是 %v,不该再补", refilled.LyricsPluginMajors)
	}

	// 来源停用或删掉之后不触发。
	if err := setDynamicLyricProviders(nil); err != nil {
		t.Fatal(err)
	}
	if needsLyricsFirstFill(empty) {
		t.Error("来源已经不在登记表里,不该补搜")
	}
}

// 只在播放那一侧问的插件来源:主版本变了,补空扫描不为它补,播到时只补问它一个。
func TestPluginMajorChangeOnDemandSource(t *testing.T) {
	withFeaturesFile(t, `{"lyrics_sources":["netease"]}`)
	t.Cleanup(func() { _ = setDynamicLyricProviders(nil) })
	const source = "plugin:org.example.ondemand"
	registerPluginVersions(t, map[string]string{"org.example.ondemand": "2.0.0"}, "org.example.ondemand")

	now := time.Now().Unix()
	e := enrichEntry{TS: now, LyricsSourcesEnabled: []string{"netease", source}, LyricsPluginMajors: map[string]int{source: 1}}
	if needsLyricsFirstFillFor(e, true) {
		t.Error("补空扫描不问只在播放那一侧问的来源,不该为它补")
	}
	if !needsLyricsFirstFillFor(e, false) {
		t.Error("播到时该补")
	}
	if got := lyricsFirstFillOnly(e); !slices.Equal(got, []string{source}) {
		t.Errorf("只因为它的主版本变了才补的,只补问它: %v", got)
	}
	same := e
	same.LyricsPluginMajors = map[string]int{source: 2}
	if got := lyricsFirstFillOnly(same); got != nil {
		t.Errorf("主版本没变不用补: %v", got)
	}

	// 另一个只在播放侧问的来源问过、但条目没记它的主版本(老条目):不跟着补问。
	const legacy = "plugin:org.example.legacy"
	registerPluginVersions(t, map[string]string{"org.example.ondemand": "2.0.0", "org.example.legacy": "5.0.0"},
		"org.example.ondemand", "org.example.legacy")
	both := enrichEntry{TS: now, LyricsSourcesEnabled: []string{"netease", source, legacy}, LyricsPluginMajors: map[string]int{source: 1}}
	if got := lyricsFirstFillOnly(both); !slices.Equal(got, []string{source}) {
		t.Errorf("没记主版本的来源不补问: %v", got)
	}
	if pluginMajorChanged(nil, legacy) || pluginMajorChanged(map[string]int{source: 1}, legacy) {
		t.Error("没记账的来源不算主版本变了")
	}
	if !pluginMajorChanged(map[string]int{legacy: 4}, legacy) || pluginMajorChanged(map[string]int{legacy: 5}, legacy) {
		t.Error("记着的来源按记的主版本比")
	}
}

func TestMergedPluginMajors(t *testing.T) {
	prev := map[string]int{"plugin:org.example.a": 1, "plugin:org.example.b": 3}
	round := map[string]int{"plugin:org.example.a": 2, "plugin:org.example.b": 4, "plugin:org.example.c": 1}
	if got := (lyricsRescoreOpts{}).mergedPluginMajors(prev, round); !maps.Equal(got, round) {
		t.Errorf("全源那一轮照这一轮的记: %v", got)
	}
	only := lyricsRescoreOpts{onlySources: []string{"plugin:org.example.a"}}
	want := map[string]int{"plugin:org.example.a": 2, "plugin:org.example.b": 3}
	if got := only.mergedPluginMajors(prev, round); !maps.Equal(got, want) {
		t.Errorf("只补问 a 的那一轮只换 a 的: %v,要 %v", got, want)
	}
	if prev["plugin:org.example.a"] != 1 {
		t.Error("不该改传进来的那份")
	}
	if got := only.mergedPluginMajors(nil, round); !maps.Equal(got, map[string]int{"plugin:org.example.a": 2}) {
		t.Errorf("原来没记账时只记补问的那几个: %v", got)
	}
}

// 主版本账跟 LyricsSourcesEnabled 同一处写、同一个条件;同步、回填、按来源清理时跟着走。
func TestLyricsPluginMajorsFollowsEnabledList(t *testing.T) {
	data, err := os.ReadFile("enrich.go")
	if err != nil {
		t.Fatal(err)
	}
	src := string(data)
	if !containsCode(src, `e.LyricsSourcesEnabled = opts.mergedSources(e.LyricsSourcesEnabled, round.enabledSources())
		e.LyricsPluginMajors = opts.mergedPluginMajors(e.LyricsPluginMajors, round.pluginMajorVersions())
	}`) {
		t.Error("补空 / 升级重试那一支该跟名单一起、只在 reached 时更新主版本账")
	}
	if !containsCode(src, `e.LyricsSourcesEnabled = round.enabledSources()
	e.LyricsPluginMajors = round.pluginMajorVersions()`) {
		t.Error("首次解析那一支该跟名单一起记主版本账")
	}

	const source = "plugin:org.example.gone"
	from := enrichEntry{LyricsSourcesEnabled: []string{"netease", source}, LyricsPluginMajors: map[string]int{source: 3}}
	var shared enrichEntry
	songShareLyricsFields(&shared, from)
	if !maps.Equal(shared.LyricsPluginMajors, from.LyricsPluginMajors) {
		t.Errorf("同一首歌的别的写法同步歌词时带上主版本账: %v", shared.LyricsPluginMajors)
	}
	var filled enrichEntry
	fresh := from
	fresh.Lyrics = bt("[00:01.00]x")
	if !adoptBackfilledLyrics(&filled, fresh) {
		t.Fatal("空条目该收下回填的歌词")
	}
	if !maps.Equal(filled.LyricsPluginMajors, from.LyricsPluginMajors) {
		t.Errorf("回填歌词时带上主版本账: %v", filled.LyricsPluginMajors)
	}

	kept := enrichEntry{LyricsSource: "netease", LyricsSourcesEnabled: []string{"netease", source},
		LyricsPluginMajors: map[string]int{source: 3, "plugin:org.example.stays": 1}}
	if changed, _ := pluginSourceScrub(source).entry(&kept); !changed {
		t.Error("按来源清理该动到这条")
	}
	if !maps.Equal(kept.LyricsPluginMajors, map[string]int{"plugin:org.example.stays": 1}) {
		t.Errorf("清掉的来源从主版本账里去掉、别的留着: %v", kept.LyricsPluginMajors)
	}

	raw, err := json.Marshal(enrichEntry{LyricsPluginMajors: map[string]int{source: 3}})
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]json.RawMessage
	if json.Unmarshal(raw, &fields) != nil || string(fields["lyrics_plugin_majors"]) != `{"plugin:org.example.gone":3}` {
		t.Errorf("落盘的键是 lyrics_plugin_majors: %s", raw)
	}
}
