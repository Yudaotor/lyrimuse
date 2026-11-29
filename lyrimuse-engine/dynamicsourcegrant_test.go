package main

import (
	"maps"
	"slices"
	"testing"
	"testing/synctest"
)

// 用户声明成「独立来源」的运行时来源(dynamicSourceGrant):登记时算一整家,没声明的照旧不算;声明只走登记入口的
// grants,描述符和清单里写什么都不作数。见 09 章决策 490。

// 带声明的算一整家、正文共识里跟内置来源互相印证;同一组里没带声明的照旧不算。描述符自称一整家不作数,给不存在的
// 来源的声明没有效果。同分决胜的先后不因为声明变。
func TestIndependentGrantMakesRuntimeSourceWhole(t *testing.T) {
	const own, relay = "relay:own", "relay:relay"
	claims := newDynamicStub(relay, nil)
	claims.desc.ConsensusWeight = consensusWeightFull
	providers := []LyricProvider{newDynamicStub(own, nil), claims}
	if err := setDynamicLyricProvidersWith(providers, map[string]dynamicSourceGrant{
		own: {Independent: true}, "relay:absent": {Independent: true}, relay: {},
	}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = setDynamicLyricProviders(nil) })
	reg := lyricProviders()
	if d := reg.descriptor(own); d == nil || d.ConsensusWeight != consensusWeightFull || !reg.wholeSource(own) || d.Origin != originDynamic {
		t.Errorf("带声明的来源该算一整家,得到 %+v", d)
	}
	if d := reg.descriptor(relay); d == nil || d.ConsensusWeight != consensusWeightNone || reg.wholeSource(relay) {
		t.Errorf("没带声明、描述符自称一整家的来源该是不算,得到 %+v", d)
	}
	if reg.descriptor("relay:absent") != nil {
		t.Error("声明不会凭空登记出一个来源")
	}
	for _, c := range []struct {
		name   string
		shifts map[string]int
		want   map[string]int
	}{
		{"独立来源 + 一个内置", map[string]int{lyricSourceLRCLIB: 0, own: 200}, map[string]int{lyricSourceLRCLIB: 150, own: 150}},
		{"独立来源 + 两个内置", map[string]int{lyricSourceLRCLIB: 0, lyricSourceQQ: 200, own: 400},
			map[string]int{lyricSourceLRCLIB: 250, lyricSourceQQ: 250, own: 250}},
		{"没声明的 + 一个内置", map[string]int{lyricSourceLRCLIB: 0, relay: 200}, map[string]int{lyricSourceLRCLIB: 0, relay: 0}},
		{"独立来源 + 没声明的", map[string]int{own: 0, relay: 200}, map[string]int{own: 0, relay: 0}},
		{"三样都在", map[string]int{lyricSourceLRCLIB: 0, own: 200, relay: 400}, map[string]int{lyricSourceLRCLIB: 150, own: 150, relay: 0}},
	} {
		if got := consensusTerms(t, consensusWeightRound(c.shifts)); !maps.Equal(got, c.want) {
			t.Errorf("%s:共识分 %v,期望 %v", c.name, got, c.want)
		}
	}
	// 同分决胜:声明不改先后,运行时登记的那一段仍排在内置垫底的那一个之前、别的内置之后。
	tie := reg.tieOrder
	if i, j, bottom := slices.Index(tie, own), slices.Index(tie, relay), len(tie)-1; i != bottom-2 || j != bottom-1 || tie[bottom] != lyricSourceAMLL {
		t.Errorf("同分决胜序末尾该是 [%s %s %s],得到 %v", own, relay, lyricSourceAMLL, tie[max(len(tie)-4, 0):])
	}

	// 不带声明重新登记:回到不算。
	if err := setDynamicLyricProviders(providers); err != nil {
		t.Fatal(err)
	}
	if reg := lyricProviders(); reg.wholeSource(own) || reg.descriptor(own).ConsensusWeight != consensusWeightNone {
		t.Error("声明撤掉之后该回到不算")
	}
	if got := consensusTerms(t, consensusWeightRound(map[string]int{lyricSourceLRCLIB: 0, own: 200})); got[lyricSourceLRCLIB] != 0 || got[own] != 0 {
		t.Errorf("声明撤掉之后跟内置来源互证不该有共识分,得到 %v", got)
	}
}

// 存档里的互证名单:带插件前缀的源名,此刻登记着、又是独立来源才算一整家;没登记的、登记着没声明的不算。
func TestArchivedPluginSourceVouchesOnlyWhileIndependent(t *testing.T) {
	const own, relay = "plugin:org.example.own", "plugin:org.example.relay"
	if archivedSourceVouches(own) || !archivedSourceVouches(lyricSourceLRCLIB) || !archivedSourceVouches("gone-builtin") {
		t.Fatal("没登记的插件源名不算,内置的、没登记的别的名字照旧算")
	}
	if err := setDynamicLyricProvidersWith([]LyricProvider{newDynamicStub(own, nil), newDynamicStub(relay, nil)},
		map[string]dynamicSourceGrant{own: {Independent: true}}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = setDynamicLyricProviders(nil) })
	if !archivedSourceVouches(own) || archivedSourceVouches(relay) {
		t.Errorf("登记着的独立来源算、没声明的不算,得到 own=%t relay=%t", archivedSourceVouches(own), archivedSourceVouches(relay))
	}
}

// 设置里的 independent:只认字符串的项;总开关关着时整份是零值。
func TestResolveLyricPluginsIndependent(t *testing.T) {
	got := resolveLyricPlugins([]byte(`{"enabled":true,"plugins":["a.b","c.d"],"independent":["c.d",7,"",null,"x.y"]}`))
	if !got.Enabled || !maps.Equal(got.On, pluginsOn("a.b", "c.d")) || !maps.Equal(got.Independent, pluginsOn("c.d", "x.y")) {
		t.Errorf("得到 %+v", got)
	}
	for _, raw := range []string{`{"enabled":true,"plugins":["a.b"]}`, `{"enabled":true,"independent":[]}`, `{"enabled":true,"independent":[7,""]}`} {
		if got := resolveLyricPlugins([]byte(raw)); !got.Enabled || got.Independent != nil {
			t.Errorf("%s:independent 该是空的,得到 %+v", raw, got)
		}
	}
	if got := resolveLyricPlugins([]byte(`{"enabled":false,"independent":["a.b"]}`)); got.Enabled || got.Independent != nil {
		t.Errorf("总开关关着整份是零值,得到 %+v", got)
	}
	a := lyricPluginSettings{Enabled: true, On: pluginsOn("a.b"), Independent: pluginsOn("a.b")}
	b := lyricPluginSettings{Enabled: true, On: pluginsOn("a.b")}
	if a.equal(b) || !a.equal(a) {
		t.Error("independent 不一样的两份设置不算同一个意思(变了要踢一下总管)")
	}
}

// 总管照设置里的声明登记:声明打开、关掉只重新登记,插件和它的进程不换;清单里写的权重、声明不作数;没加载的插件带不上
// 声明;状态文件里看得到。
func TestLyricPluginsRegisterIndependentFromSettings(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		mp := newManagedPlugins(t, sourceScript{})
		const own, claims = "org.example.own", "org.example.claims"
		pluginFixture{id: own}.install(t, mp.root, "")
		pluginFixture{id: claims, manifest: map[string]any{"independent": true, "consensusWeight": "full", "consensus": 1}}.install(t, mp.root, "")
		pluginFixture{id: "org.example.off"}.install(t, mp.root, "")
		weight := func(id string) ConsensusWeight {
			d := lyricProviders().descriptor(pluginSourcePrefix + id)
			if d == nil {
				t.Fatalf("%s 没登记", id)
			}
			return d.ConsensusWeight
		}
		mp.switchOn(own, claims)
		mp.manager.reconcile()
		if weight(own) != consensusWeightNone || weight(claims) != consensusWeightNone {
			t.Fatalf("默认都不算:清单里自己写的不作数,得到 own=%v claims=%v", weight(own), weight(claims))
		}
		loaded, registers := mp.manager.loaded[own], mp.registers.Load()

		mp.settings.Store(&lyricPluginSettings{Enabled: true, On: pluginsOn(own, claims), Independent: pluginsOn(own, "org.example.off", "org.example.gone")})
		mp.manager.reconcile()
		if weight(own) != consensusWeightFull || weight(claims) != consensusWeightNone {
			t.Errorf("设置里声明了的算一整家,别的不动,得到 own=%v claims=%v", weight(own), weight(claims))
		}
		if mp.manager.loaded[own] != loaded || mp.registers.Load() != registers+1 {
			t.Errorf("声明变了只重新登记一次、插件不换:登记 %d 次(原 %d),插件换了 %t", mp.registers.Load(), registers, mp.manager.loaded[own] != loaded)
		}
		if got := registeredPlugins(); !slices.Equal(got, []string{pluginSourcePrefix + claims, pluginSourcePrefix + own}) {
			t.Errorf("没开的、没装的插件带着声明也不登记,得到 %v", got)
		}
		if e := mp.entry(own); !e.Independent {
			t.Errorf("状态文件里该标着独立来源:%+v", e)
		}
		if e := mp.entry(claims); e.Independent {
			t.Errorf("没声明的不标:%+v", e)
		}
		mp.manager.reconcile()
		if mp.registers.Load() != registers+1 {
			t.Errorf("声明没变不重新登记,登记了 %d 次", mp.registers.Load()-registers)
		}

		mp.switchOn(own, claims)
		mp.manager.reconcile()
		if weight(own) != consensusWeightNone || mp.manager.loaded[own] != loaded || mp.registers.Load() != registers+2 {
			t.Errorf("声明关掉回到不算、插件不换:own=%v 登记 %d 次", weight(own), mp.registers.Load()-registers)
		}
		if e := mp.entry(own); e.Independent {
			t.Errorf("状态文件里该去掉标记:%+v", e)
		}
	})
}
