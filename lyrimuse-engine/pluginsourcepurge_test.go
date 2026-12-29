package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

const (
	purgeSource = "plugin:com.example.lyrics"
	// purgeSibling:名字以 purgeSource 开头的另一个插件来源,清前一个时它一个字节都不能动。
	purgeSibling = "plugin:com.example.lyrics-two"
	purgeLRC     = "[00:01.00]第一句\n[00:05.00]第二句\n[00:09.00]第三句"
)

// setUpPluginSourcePurge:临时的缓存、歌词目录、废纸篓、数据目录(判决旁路文件、同步留底、额度文件、近况统计都落在里面),
// 出站状态和近况统计换成干净的一份。返回数据目录。
func setUpPluginSourcePurge(t *testing.T, entries enrichMap) (dir, trash string) {
	t.Helper()
	_, trash = setUpEnrichEditTest(t, entries)
	enrichMu.Lock()
	dir = filepath.Dir(enrichPath)
	enrichMu.Unlock()
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	useFreshOutboundState(t)
	savedStats := lyricSourceStatsShared.Swap(nil)
	savedPlugins := residentLyricPlugins.Swap(nil)
	t.Cleanup(func() {
		lyricSourceStatsShared.Store(savedStats)
		residentLyricPlugins.Store(savedPlugins)
	})
	return dir, trash
}

func purgeEdit(op, source string) enrichEditResult {
	return applyEnrichEdit(enrichEditRequest{ID: "t", Op: op, Source: source})
}

// 只收 plugin:<合规的插件 id>。内置来源、下架的来源、本机类来源的名字,和长得像却不合规的写法,一律不收。
func TestPurgeablePluginSourceAcceptsOnlyPluginSourceNames(t *testing.T) {
	for _, name := range []string{purgeSource, purgeSibling, "plugin:org.example.a", "plugin:a.b"} {
		if !purgeablePluginSource(name) {
			t.Errorf("%q 是插件来源名", name)
		}
	}
	refused := []string{"", "plugin:", "plugin:nodot", "plugin:Com.Example.Lyrics", "plugin:com.example.lyrics ", " plugin:com.example.lyrics",
		"plugin:com..lyrics", "plugin:-a.b", "Plugin:com.example.lyrics", "borrowed:plugin:com.example.lyrics", "com.example.lyrics",
		"plugin:" + strings.Repeat("a", 99) + ".b", lyricsPriorityPlayerLocal, importLyricsSource, "manual"}
	refused = append(refused, retiredLyricSources...)
	builtin := 0
	for name := range builtinLyricRegistry().byName {
		refused = append(refused, name)
		builtin++
	}
	if builtin < 10 {
		t.Fatalf("内置来源只列出 %d 个", builtin)
	}
	for _, name := range refused {
		if purgeablePluginSource(name) {
			t.Errorf("%q 不该算插件来源名", name)
		}
	}
}

// 两个 op 对不是插件来源的名字都拒绝,缓存和歌词文件一个字节都不动。
func TestPluginSourceEditsRefuseOtherSourceNames(t *testing.T) {
	const key = "A|Kugou Song|Album"
	_, trash := setUpPluginSourcePurge(t, enrichMapOf(map[string]enrichEntry{
		key: {Lyrics: bt(purgeLRC), LyricsSource: "kugou", LyricsSourcesSeen: []string{"kugou", "qq"}, TS: 1},
	}))
	enrichMu.Lock()
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	exportLyricsFiles()
	cacheBefore, _ := os.ReadFile(enrichPath)
	seqBefore := enrichStampNow()
	for _, source := range []string{"kugou", "qq", "lrclib", retiredLyricSources[0], lyricsPriorityPlayerLocal, "", "plugin:", "plugin:Kugou"} {
		for _, op := range []string{"count_plugin_source", "purge_plugin_source"} {
			res := purgeEdit(op, source)
			if res.OK || res.ErrorCode != enrichEditErrNotPluginSource || res.Error == "" || res.Changed != 0 {
				t.Errorf("%s %q:%+v", op, source, res)
			}
		}
	}
	if e, _ := cacheEntry(t, key); !e.Lyrics.EqualString(purgeLRC) || e.LyricsSource != "kugou" || !slices.Equal(e.LyricsSourcesSeen, []string{"kugou", "qq"}) {
		t.Errorf("被拒绝的请求不该动缓存:%+v", e)
	}
	if after, _ := os.ReadFile(enrichPath); string(after) != string(cacheBefore) {
		t.Error("被拒绝的请求不该重写缓存文件")
	}
	if len(lyricsFilesOwnedBy(key)) == 0 {
		t.Error("被拒绝的请求不该动歌词文件")
	}
	if entries, _ := os.ReadDir(trash); len(entries) != 0 {
		t.Errorf("废纸篓里不该有东西:%v", entries)
	}
	if enrichStampNow() != seqBefore {
		t.Error("被拒绝的请求不该让在飞的解析作废")
	}
}

// 清一个插件来源:歌词来源是它的条目整族清空(手改锁定的、同步出去的副本也算),别的来源(包括名字以它开头的另一个插件)
// 的歌词原样;别的条目上它留下的去掉;歌词文件、正文小文件、判决旁路文件、同步留底、小时额度、近况统计跟着清,出站状态
// 只清它名下的。数出来的首数跟清掉的首数是同一口径,副本不算。
func TestPurgePluginSourceClearsThatSourceAndLeavesTheOthers(t *testing.T) {
	const gone, copied, kept, sibling, touched = "A|Plugin Song|Album", "A|Plugin Song (写法二)|Album", "B|Kept Song|Album",
		"C|Sibling Song|Album", "D|Other Song|Album"
	dir, trash := setUpPluginSourcePurge(t, enrichMapOf(map[string]enrichEntry{
		gone: {Lyrics: bt(purgeLRC), LyricsYRC: bt("[1000,500](1000,500,0)第一句"), LyricsSource: purgeSource, LyricsScore: 900,
			ManualLyrics: true, ManualPickSHA: "abc", LyricsSourceChoice: purgeSource, LyricsRetryCount: 3, LyricsFillCount: 2,
			LyricsDecision: &lyricsDecision{Winner: purgeSource}, CoverURL: "https://covers.example/a.jpg", DurationSecs: 200, TS: 1},
		copied:  {Lyrics: bt(purgeLRC), LyricsSource: purgeSource, ManualLyrics: true, ManualPickSHA: "abc", LyricsEntityOrigin: gone, TS: 1},
		kept:    {Lyrics: bt(purgeLRC), LyricsSource: "kugou", LyricsSourcesSeen: []string{"kugou"}, TS: 1},
		sibling: {Lyrics: bt(purgeLRC), LyricsSource: purgeSibling, LyricsSourcesSeen: []string{purgeSibling}, LyricsSourceChoice: purgeSibling, TS: 1},
		touched: {Lyrics: bt(purgeLRC), LyricsSource: "qq", LyricsTr: bt("[00:01.00]one"), LyricsTrSource: "borrowed:" + purgeSource,
			LyricsTrLang: "en", PlainLyrics: bt("plain text"), PlainLyricsSource: purgeSource, LyricsSourceChoice: purgeSource,
			PlayerLyrics:      map[string]playerLyricsAlt{"com.example.player": {Source: purgeSource, Lyrics: purgeLRC}, "com.example.other": {Source: "qq", Lyrics: purgeLRC}},
			LyricsSourcesSeen: []string{"qq", purgeSource, purgeSibling}, LyricsSourcesResponded: []string{purgeSource}, LyricsSourcesSkipped: []string{purgeSource, "kugou"},
			LyricsSourcesEnabled: []string{"qq", purgeSource},
			LyricsDecision: &lyricsDecision{Winner: "qq", SourcesResponded: []string{"qq", purgeSource},
				Candidates: []lyricsDecisionCandidate{{Source: "qq"}, {Source: purgeSource}, {Source: purgeSibling}}}, TS: 1},
	}))
	enrichMu.Lock()
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	exportLyricsFiles()
	for _, k := range []string{gone, copied, kept, sibling, touched} {
		if len(lyricsFilesOwnedBy(k)) == 0 {
			t.Fatalf("用例前提:%q 导出了歌词文件", k)
		}
	}
	touchedFiles := len(lyricsFilesOwnedBy(touched))
	bodies := enrichBodiesDir()
	if err := os.MkdirAll(bodies, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, k := range []string{gone, kept} {
		if err := os.WriteFile(bodySidePath(bodies, k), []byte(`{}`), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	sidecars := decisionSidecarDir()
	if err := os.MkdirAll(sidecars, 0o755); err != nil {
		t.Fatal(err)
	}
	sidecarPath := func(key string) string { return filepath.Join(sidecars, decisionSidecarName(key)) }
	writeSidecar := func(key string, rec decisionSidecar) []byte {
		if err := writeDecisionSidecarFile(sidecarPath(key), rec); err != nil {
			t.Fatal(err)
		}
		raw, _ := os.ReadFile(sidecarPath(key))
		return raw
	}
	writeSidecar(gone, decisionSidecar{Key: gone, Latest: &decisionDetails{Winner: purgeSource, Candidates: []lyricsDecisionCandidate{{Source: purgeSource}}}})
	writeSidecar(touched, decisionSidecar{Key: touched, AppliedSame: true, Latest: &decisionDetails{Winner: "qq",
		Candidates: []lyricsDecisionCandidate{{Source: "qq"}, {Source: purgeSource}, {Source: purgeSibling}}}})
	writeSidecar(copied, decisionSidecar{Key: copied, Latest: &decisionDetails{Winner: "kugou", Candidates: []lyricsDecisionCandidate{{Source: "kugou"}}}})
	siblingSidecar := writeSidecar(sibling, decisionSidecar{Key: sibling, Latest: &decisionDetails{Winner: purgeSibling,
		Candidates: []lyricsDecisionCandidate{{Source: purgeSibling}}}})
	keptSidecar := writeSidecar(kept, decisionSidecar{Key: kept, Latest: &decisionDetails{Winner: "kugou", Candidates: []lyricsDecisionCandidate{{Source: "kugou"}}}})

	if err := os.MkdirAll(songSharePreDir(), 0o700); err != nil {
		t.Fatal(err)
	}
	writePre := func(key, source string) {
		entry, _ := json.Marshal(enrichEntry{Lyrics: bt(purgeLRC), LyricsSource: source})
		rec, _ := json.Marshal(songSharePre{Key: key, SavedAt: 1, Entry: entry})
		if err := os.WriteFile(songSharePrePath(key), rec, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	writePre(gone, purgeSource)
	writePre(sibling, purgeSibling)
	siblingPre, _ := os.ReadFile(songSharePrePath(sibling))

	budget := filepath.Join(dir, clientName+"-source-budget.json")
	if err := os.WriteFile(budget, []byte(`{"`+purgeSource+`":[1,2],"`+purgeSibling+`":[3],"deezer":[4]}`), 0o600); err != nil {
		t.Fatal(err)
	}
	statsPath := filepath.Join(dir, lyricSourceStatsFileName)
	stats, _ := json.Marshal(lyricSourceStatsFile{
		Days: map[string]*lyricSourceStatsDay{"2026-11-24": {Sources: map[string]*lyricSourceDayCounts{
			purgeSource: {Asked: 5}, purgeSibling: {Asked: 6}, "kugou": {Asked: 7}}}},
		Recent:  map[string][]lyricSourceRecentRound{purgeSource: {{At: 1}}, purgeSibling: {{At: 2}}},
		Summary: []lyricSourceStatsSummary{{Source: purgeSource}, {Source: "kugou", NetworkPeers: []string{purgeSource, "qq"}}},
	})
	if err := os.WriteFile(statsPath, stats, 0o600); err != nil {
		t.Fatal(err)
	}
	leftOfGone, leftOfSibling := pluginOutboundTraces(t, purgeSource), pluginOutboundTraces(t, purgeSibling)
	var cancelled []string
	enrichMu.Lock()
	savedCancels := enrichCancelFuncs
	enrichCancelFuncs = map[string]context.CancelFunc{}
	for _, k := range []string{gone, kept, sibling, touched} {
		enrichCancelFuncs[k] = func() { cancelled = append(cancelled, k) }
	}
	enrichMu.Unlock()
	t.Cleanup(func() {
		enrichMu.Lock()
		enrichCancelFuncs = savedCancels
		enrichMu.Unlock()
	})
	siblingTraces := leftOfSibling()

	if res := purgeEdit("count_plugin_source", purgeSource); !res.OK || res.Changed != 1 {
		t.Fatalf("数:歌词来源是它的只有一首(副本不算):%+v", res)
	}
	if e, _ := cacheEntry(t, gone); e.LyricsSource != purgeSource {
		t.Fatal("只数不改")
	}
	res := purgeEdit("purge_plugin_source", purgeSource)
	if !res.OK || res.Changed != 1 || res.Scrubbed != 1 || res.Error != "" {
		t.Fatalf("清:%+v", res)
	}

	g, _ := cacheEntry(t, gone)
	if !g.Lyrics.IsZero() || !g.LyricsYRC.IsZero() || g.LyricsSource != "" || g.ManualLyrics || g.ManualPickSHA != "" || g.LyricsSourceChoice != "" ||
		g.LyricsDecision != nil || g.LyricsRetryCount != 0 || g.LyricsFillCount != 0 || g.LyricsScore != 0 {
		t.Errorf("它的条目(手改锁定的也算)清成没解析过歌词的样子:%+v", g)
	}
	if g.CoverURL != "https://covers.example/a.jpg" || g.DurationSecs != 200 || g.TS != 1 {
		t.Errorf("封面、时长、解析时刻留着:%+v", g)
	}
	if c, ok := cacheEntry(t, copied); !ok || !c.Lyrics.IsZero() || c.LyricsSource != "" || c.LyricsEntityOrigin != "" {
		t.Errorf("同步出去的副本一起清空:%+v", c)
	}
	if k, _ := cacheEntry(t, kept); !k.Lyrics.EqualString(purgeLRC) || k.LyricsSource != "kugou" || !slices.Equal(k.LyricsSourcesSeen, []string{"kugou"}) {
		t.Errorf("别的来源的条目原样:%+v", k)
	}
	if s, _ := cacheEntry(t, sibling); !s.Lyrics.EqualString(purgeLRC) || s.LyricsSource != purgeSibling || s.LyricsSourceChoice != purgeSibling ||
		!slices.Equal(s.LyricsSourcesSeen, []string{purgeSibling}) {
		t.Errorf("名字以它开头的另一个插件来源原样:%+v", s)
	}
	o, _ := cacheEntry(t, touched)
	if !o.Lyrics.EqualString(purgeLRC) || o.LyricsSource != "qq" {
		t.Errorf("别的条目自己的歌词原样:%+v", o)
	}
	if !o.LyricsTr.IsZero() || o.LyricsTrSource != "" || o.LyricsTrLang != "" || !o.PlainLyrics.IsZero() || o.PlainLyricsSource != "" || o.LyricsSourceChoice != "" {
		t.Errorf("借它的译文、它给的纯文本、选定它的标记去掉:%+v", o)
	}
	if len(o.PlayerLyrics) != 1 || o.PlayerLyrics["com.example.other"].Source != "qq" {
		t.Errorf("按播放器存的那份只去掉它的:%+v", o.PlayerLyrics)
	}
	if !slices.Equal(o.LyricsSourcesSeen, []string{"qq", purgeSibling}) || o.LyricsSourcesResponded != nil ||
		!slices.Equal(o.LyricsSourcesSkipped, []string{"kugou"}) || !slices.Equal(o.LyricsSourcesEnabled, []string{"qq"}) {
		t.Errorf("几张源名单只去掉它:%+v", o)
	}
	// 候选明细存盘时已经拆进判决旁路文件,下面按文件核。
	if d := o.LyricsDecision; d == nil || d.Winner != "qq" || !slices.Equal(d.SourcesResponded, []string{"qq"}) {
		t.Errorf("判决里应答过的源名单只去掉它:%+v", d)
	}

	if len(lyricsFilesOwnedBy(gone)) != 0 || len(lyricsFilesOwnedBy(copied)) != 0 {
		t.Errorf("清空的条目的歌词文件挪走:%v %v", lyricsFilesOwnedBy(gone), lyricsFilesOwnedBy(copied))
	}
	if entries, _ := os.ReadDir(trash); len(entries) < 2 {
		t.Errorf("挪进废纸篓的歌词文件:%v", entries)
	}
	if len(lyricsFilesOwnedBy(kept)) == 0 || len(lyricsFilesOwnedBy(sibling)) == 0 {
		t.Error("别的来源的歌词文件留着")
	}
	if left := len(lyricsFilesOwnedBy(touched)); left != touchedFiles-1 {
		t.Errorf("借来的译文文件删掉、正文文件留着:原来 %d 个,现在 %d 个", touchedFiles, left)
	}
	if _, err := os.Stat(bodySidePath(bodies, gone)); !os.IsNotExist(err) {
		t.Errorf("清空的条目的正文小文件删掉:%v", err)
	}
	if _, err := os.Stat(bodySidePath(bodies, kept)); err != nil {
		t.Errorf("别的正文小文件留着:%v", err)
	}
	for _, k := range []string{gone, copied} {
		if _, err := os.Stat(sidecarPath(k)); !os.IsNotExist(err) {
			t.Errorf("清空的条目的判决旁路文件删掉(里面记的胜者不是它也删):%q %v", k, err)
		}
	}
	slices.Sort(cancelled)
	if !slices.Equal(cancelled, []string{gone, touched}) {
		t.Errorf("改到的条目上还在飞的解析当场取消,没改到的不动:%v", cancelled)
	}
	rec := readDecisionSidecar(sidecarPath(touched))
	if rec == nil || rec.Latest == nil || !rec.AppliedSame || len(rec.Latest.Candidates) != 2 || rec.Latest.Candidates[0].Source != "qq" ||
		rec.Latest.Candidates[1].Source != purgeSibling {
		t.Errorf("别的判决旁路文件只去掉它的候选:%+v", rec)
	}
	for path, want := range map[string][]byte{sidecarPath(kept): keptSidecar, sidecarPath(sibling): siblingSidecar, songSharePrePath(sibling): siblingPre} {
		if got, _ := os.ReadFile(path); string(got) != string(want) {
			t.Errorf("跟它无关的 %s 一个字节都不动", filepath.Base(filepath.Dir(path)))
		}
	}
	if raw, _ := os.ReadFile(songSharePrePath(gone)); strings.Contains(string(raw), purgeSource) || !strings.Contains(string(raw), `"key"`) {
		t.Errorf("同步留底里那份条目清掉它:%s", raw)
	}
	if raw, _ := os.ReadFile(budget); string(raw) != `{"deezer":[4],"`+purgeSibling+`":[3]}` {
		t.Errorf("小时额度文件只去掉它那一份:%s", raw)
	}
	var statsAfter lyricSourceStatsFile
	raw, _ := os.ReadFile(statsPath)
	if err := json.Unmarshal(raw, &statsAfter); err != nil {
		t.Fatal(err)
	}
	day := statsAfter.Days["2026-11-24"]
	if day == nil || day.Sources[purgeSource] != nil || day.Sources[purgeSibling] == nil || day.Sources["kugou"] == nil ||
		statsAfter.Recent[purgeSource] != nil || statsAfter.Recent[purgeSibling] == nil || len(statsAfter.Summary) != 1 ||
		!slices.Equal(statsAfter.Summary[0].NetworkPeers, []string{"qq"}) {
		t.Errorf("近况统计只去掉它:%s", raw)
	}
	if left := leftOfGone(); len(left) != 0 {
		t.Errorf("它名下的出站状态清掉,还剩 %v", left)
	}
	if left := leftOfSibling(); !slices.Equal(left, siblingTraces) {
		t.Errorf("另一个插件来源的出站状态不动:原来 %v,现在 %v", siblingTraces, left)
	}
	saved, _ := os.ReadFile(enrichPath)
	if strings.Contains(string(saved), `"`+purgeSource+`"`) || strings.Contains(string(saved), "borrowed:"+purgeSource+`"`) || !strings.Contains(string(saved), purgeSibling) {
		t.Error("清完当场存盘:缓存文件里不该再有它,另一个插件来源还在")
	}

	if res := purgeEdit("count_plugin_source", purgeSource); !res.OK || res.Changed != 0 {
		t.Errorf("清完再数是 0:%+v", res)
	}
	if res := purgeEdit("count_plugin_source", purgeSibling); !res.OK || res.Changed != 1 {
		t.Errorf("另一个插件来源还是一首:%+v", res)
	}
	// 从没装过、已经清过的来源名照样能清,什么都没有就是 0。
	savedAt, _ := os.Stat(enrichPath)
	for _, source := range []string{purgeSource, "plugin:com.example.never-installed"} {
		if res := purgeEdit("purge_plugin_source", source); !res.OK || res.Changed != 0 || res.Scrubbed != 0 {
			t.Errorf("没有东西可清:%q %+v", source, res)
		}
	}
	if again, _ := os.Stat(enrichPath); !again.ModTime().Equal(savedAt.ModTime()) {
		t.Error("没有东西可清时不重写缓存文件")
	}
}

// 清的那一刻在飞的解析整批作废:它开跑时这个来源可能还登记着,落盘会把它的歌词写回来。清完之后开跑的照常落盘。
func TestPurgePluginSourceDropsRoundsThatStartedBeforeIt(t *testing.T) {
	const cleared, untouched = "A|Plugin Song|Album", "B|Fresh Song|Album"
	setUpPluginSourcePurge(t, enrichMapOf(map[string]enrichEntry{cleared: {Lyrics: bt(purgeLRC), LyricsSource: purgeSource, TS: 1}}))
	stamp := enrichStampNow()
	if res := purgeEdit("purge_plugin_source", purgeSource); !res.OK || res.Changed != 1 {
		t.Fatalf("清:%+v", res)
	}
	fromPlugin := enrichEntry{Lyrics: bt(purgeLRC), LyricsSource: purgeSource, TS: 2}
	commitEnrichEntrySince(cleared, fromPlugin, stamp)
	commitEnrichEntrySince(untouched, fromPlugin, stamp)
	if e, _ := cacheEntry(t, cleared); e.LyricsSource != "" {
		t.Errorf("清之前开跑的那一轮不该把它的歌词写回刚清空的条目:%+v", e)
	}
	if _, ok := cacheEntry(t, untouched); ok {
		t.Error("清之前开跑的那一轮也不该给别的歌写进它的歌词")
	}
	if res := purgeEdit("count_plugin_source", purgeSource); res.Changed != 0 {
		t.Errorf("清完名下应是 0 首:%+v", res)
	}
	commitEnrichEntrySince(untouched, enrichEntry{Lyrics: bt(purgeLRC), LyricsSource: "kugou", TS: 3}, enrichStampNow())
	if e, ok := cacheEntry(t, untouched); !ok || e.LyricsSource != "kugou" {
		t.Errorf("清完之后开跑的一轮照常落盘:%+v %v", e, ok)
	}
}

// 引擎在跑、这个来源还装着开着:拒绝,什么都不动。App 把它从开着的名单里去掉(或者删掉它的目录)之后马上发请求,不用等
// 引擎下一次定时对账:清之前引擎自己先对一遍,撤掉登记再清。数首数不看它登没登记。
func TestPurgePluginSourceWaitsForTheSourceToBeUnloaded(t *testing.T) {
	const id = "com.example.lyrics"
	const key = "A|Plugin Song|Album"
	setUpPluginSourcePurge(t, enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt(purgeLRC), LyricsSource: purgeSource, TS: 1}}))
	synctest.Test(t, func(t *testing.T) {
		mp := newManagedPlugins(t, sourceScript{})
		for _, other := range []string{id, "com.example.lyrics-two"} {
			pluginFixture{id: other}.install(t, mp.root, "")
		}
		mp.switchOn(id, "com.example.lyrics-two")
		mp.manager.reconcile()
		residentLyricPlugins.Store(mp.manager)
		defer residentLyricPlugins.Store(nil)
		if got := registeredPlugins(); !slices.Equal(got, []string{purgeSource, purgeSibling}) {
			t.Fatalf("用例前提:两个来源都登记着 %v", got)
		}
		seq := enrichStampNow()
		if res := purgeEdit("count_plugin_source", purgeSource); !res.OK || res.Changed != 1 {
			t.Errorf("登记着也能数:%+v", res)
		}
		res := purgeEdit("purge_plugin_source", purgeSource)
		if res.OK || res.ErrorCode != enrichEditErrSourceActive || res.Changed != 0 {
			t.Fatalf("还装着开着时拒绝:%+v", res)
		}
		if e, _ := cacheEntry(t, key); e.LyricsSource != purgeSource || !e.Lyrics.EqualString(purgeLRC) {
			t.Fatalf("拒绝时不动缓存:%+v", e)
		}
		if enrichStampNow() != seq {
			t.Error("拒绝时不该让在飞的解析作废")
		}

		// App 刚把它从开着的名单里去掉,引擎还没对账。
		mp.switchOn("com.example.lyrics-two")
		registers := mp.registers.Load()
		res = purgeEdit("purge_plugin_source", purgeSource)
		if !res.OK || res.Changed != 1 {
			t.Fatalf("停用之后马上清:%+v", res)
		}
		if got := registeredPlugins(); !slices.Equal(got, []string{purgeSibling}) || mp.registers.Load() != registers+1 {
			t.Errorf("清之前先对一遍、撤掉它的登记:%v", got)
		}
		if e, _ := cacheEntry(t, key); e.LyricsSource != "" || !e.Lyrics.IsZero() {
			t.Errorf("条目清空:%+v", e)
		}

		// 另一个:App 只删了它的目录,开着的名单里还写着它。
		const second = "B|Second Song|Album"
		enrichMu.Lock()
		enrichCache.set(second, enrichEntry{Lyrics: bt(purgeLRC), LyricsSource: purgeSibling, TS: 1})
		enrichMu.Unlock()
		if res := purgeEdit("purge_plugin_source", purgeSibling); res.OK || res.ErrorCode != enrichEditErrSourceActive {
			t.Fatalf("目录还在、还开着时拒绝:%+v", res)
		}
		if err := os.RemoveAll(filepath.Join(mp.root, "com.example.lyrics-two")); err != nil {
			t.Fatal(err)
		}
		if res := purgeEdit("purge_plugin_source", purgeSibling); !res.OK || res.Changed != 1 {
			t.Fatalf("目录删掉之后马上清:%+v", res)
		}
		if got := registeredPlugins(); len(got) != 0 {
			t.Errorf("登记撤掉:%v", got)
		}
	})
}

// 一个插件都没开时这两个 op 不叫醒插件这一层:不读开关之外的东西、不找 plugin-host、不碰登记表。
func TestPurgePluginSourceLeavesSwitchedOffPluginsAlone(t *testing.T) {
	const key = "A|Plugin Song|Album"
	setUpPluginSourcePurge(t, enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt(purgeLRC), LyricsSource: purgeSource, TS: 1}}))
	synctest.Test(t, func(t *testing.T) {
		mp := newManagedPlugins(t, sourceScript{})
		pluginFixture{id: "com.example.lyrics"}.install(t, mp.root, "")
		mp.settings.Store(&lyricPluginSettings{})
		residentLyricPlugins.Store(mp.manager)
		defer residentLyricPlugins.Store(nil)
		before := lyricRegistryCurrent.Load()
		if res := purgeEdit("purge_plugin_source", purgeSource); !res.OK || res.Changed != 1 {
			t.Fatalf("一个都没开照样能清:%+v", res)
		}
		if lyricRegistryCurrent.Load() != before || mp.registers.Load() != 0 || mp.hostAsked.Load() != 0 || mp.hosts.launched() != 0 ||
			mp.status() != nil || len(mp.logs()) != 0 || mp.manager.isActive() {
			t.Errorf("一个都没开时不该动插件这一层:找了 %d 次 plugin-host,日志 %v", mp.hostAsked.Load(), mp.logs())
		}
	})
}

// 走请求目录的那条路:结果文件里有 ok、changed、scrubbed;被拒绝的带 error_code。
func TestPluginSourceEditsThroughTheRequestDirectory(t *testing.T) {
	const gone, touched = "A|Plugin Song|Album", "D|Other Song|Album"
	setUpPluginSourcePurge(t, enrichMapOf(map[string]enrichEntry{
		gone:    {Lyrics: bt(purgeLRC), LyricsSource: purgeSource, TS: 1},
		touched: {Lyrics: bt(purgeLRC), LyricsSource: "qq", LyricsSourcesSeen: []string{"qq", purgeSource}, TS: 1},
	}))
	enrichEditDir = t.TempDir()
	for name, body := range map[string]string{
		"0001-count.json":   `{"id":"0001-count","op":"count_plugin_source","source":"` + purgeSource + `"}`,
		"0002-builtin.json": `{"id":"0002-builtin","op":"purge_plugin_source","source":"kugou"}`,
		"0003-purge.json":   `{"id":"0003-purge","op":"purge_plugin_source","source":"` + purgeSource + `"}`,
		"0004-count.json":   `{"id":"0004-count","op":"count_plugin_source","source":"` + purgeSource + `"}`,
	} {
		if err := os.WriteFile(filepath.Join(enrichEditDir, name), []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	processEnrichEditRequests()
	result := func(id string) map[string]any {
		t.Helper()
		raw, err := os.ReadFile(filepath.Join(enrichEditDir, id+".result.json"))
		if err != nil {
			t.Fatal(err)
		}
		var fields map[string]any
		if err := json.Unmarshal(raw, &fields); err != nil {
			t.Fatal(err)
		}
		return fields
	}
	if r := result("0001-count"); r["ok"] != true || r["changed"] != float64(1) || r["id"] != "0001-count" {
		t.Errorf("数:%v", r)
	}
	if r := result("0002-builtin"); r["ok"] != false || r["error_code"] != "not_plugin_source" || r["error"] == nil {
		t.Errorf("内置来源名:%v", r)
	}
	if r := result("0003-purge"); r["ok"] != true || r["changed"] != float64(1) || r["scrubbed"] != float64(1) {
		t.Errorf("清:%v", r)
	}
	if r := result("0004-count"); r["ok"] != true || r["changed"] != float64(0) {
		t.Errorf("清完再数:%v", r)
	}
	if entries, _ := os.ReadDir(enrichEditDir); len(entries) != 4 {
		t.Errorf("请求处理完删掉、每份一个结果文件:%v", entries)
	}
}

// 引擎没在跑时 App 走 apply-enrich-edit 子命令:它先拿单实例锁,拿不到(引擎在跑)就不读缓存、不执行。
func TestApplyEnrichEditCLITakesTheEngineLockBeforeTouchingTheCache(t *testing.T) {
	src, err := os.ReadFile("enrichedit.go")
	if err != nil {
		t.Fatal(err)
	}
	body := string(src)
	start := strings.Index(body, "func runApplyEnrichEditCLI(")
	if start < 0 {
		t.Fatal("找不到 runApplyEnrichEditCLI")
	}
	body = body[start:]
	lock := strings.Index(body, "if !ensureExclusiveForMaintenance(cfgDir) {")
	load, apply := strings.Index(body, "loadEnrichCache("), strings.Index(body, "res := applyEnrichEdit(req)")
	if lock < 0 || load < 0 || apply < 0 || lock > load || load > apply {
		t.Errorf("先拿锁、再读缓存、再执行:锁 %d 读 %d 执行 %d", lock, load, apply)
	}
	if !containsCode(body[lock:load], `emit(enrichEditResult{ID: req.ID, Error: "engine is running"}) os.Exit(1)`) {
		t.Error("拿不到锁时回 engine is running、退出码 1")
	}
}

// 常驻进程里近况统计在内存里:清的是内存那份,记成待落盘。
func TestForgetLyricSourceStatsInTheResidentEngine(t *testing.T) {
	setUpPluginSourcePurge(t, newEnrichMap(0))
	s := &lyricSourceStats{path: filepath.Join(t.TempDir(), "stats.json"), now: time.Now}
	s.data.Days = map[string]*lyricSourceStatsDay{"2026-11-24": {Sources: map[string]*lyricSourceDayCounts{purgeSource: {Asked: 1}, "kugou": {Asked: 2}}}}
	s.data.Recent = map[string][]lyricSourceRecentRound{purgeSource: {{At: 1}}}
	lyricSourceStatsShared.Store(s)
	if !forgetLyricSourceStats(pluginSourceScrub(purgeSource)) {
		t.Fatal("有它的记录时返回 true")
	}
	if s.data.Days["2026-11-24"].Sources[purgeSource] != nil || s.data.Days["2026-11-24"].Sources["kugou"] == nil || len(s.data.Recent) != 0 || !s.dirty {
		t.Errorf("内存里那份只去掉它、记成待落盘:%+v dirty=%v", s.data, s.dirty)
	}
	s.dirty = false
	if forgetLyricSourceStats(pluginSourceScrub(purgeSource)) || s.dirty {
		t.Error("没有它的记录时不记成待落盘")
	}
	// 只剩某一天的计数里有它:也算有东西要去掉。
	s.data.Days["2026-11-24"].Sources[purgeSource] = &lyricSourceDayCounts{Asked: 1}
	if !forgetLyricSourceStats(pluginSourceScrub(purgeSource)) || !s.dirty || s.data.Days["2026-11-24"].Sources[purgeSource] != nil {
		t.Errorf("只有逐日计数里有它时照样去掉、记成待落盘:dirty=%v", s.dirty)
	}
}

// 清之前重读设置不等热重读的节流:App 改完设置文件马上发请求,这一刻就得看到新的开关。
func TestReloadFeaturesNowSkipsTheThrottle(t *testing.T) {
	resetFeaturesForTest(t)
	path := filepath.Join(t.TempDir(), "f.json")
	if err := os.WriteFile(path, []byte(`{"lyric_plugins":{"enabled":true,"plugins":["com.example.lyrics"]}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	setFeatures(loadFeatureFlags(path))
	setFeaturesPath(path)
	if !features().LyricPlugins.On["com.example.lyrics"] {
		t.Fatal("用例前提:起始时这个插件开着")
	}
	if err := os.WriteFile(path, []byte(`{"lyric_plugins":{"enabled":true,"plugins":[]}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if !features().LyricPlugins.On["com.example.lyrics"] {
		t.Fatal("用例前提:节流窗口里读到的还是旧开关")
	}
	reloadFeaturesNow()
	if features().LyricPlugins.On["com.example.lyrics"] || features().LyricPlugins.anyOn() {
		t.Errorf("当场重读之后该是新的开关:%+v", features().LyricPlugins)
	}
}

// 常驻引擎里出站闸接着额度文件:forgetPluginSourceState 删掉文件里那一份并如实交回,删插件那条日志才不会写成 false。
func TestForgetPluginSourceStateReportsTheBudgetFileRecord(t *testing.T) {
	saved := sharedHostGuard()
	t.Cleanup(func() { setSharedHostGuard(saved) })
	path := filepath.Join(t.TempDir(), "budget.json")
	now := time.Now().UnixMilli()
	if err := os.WriteFile(path, []byte(fmt.Sprintf(`{"%s":[%d],"deezer":[%d]}`, purgeSource, now, now)), 0o600); err != nil {
		t.Fatal(err)
	}
	g := newHostGuard(time.Now)
	g.useSourceBudgetFile(path)
	setSharedHostGuard(g)
	if !forgetPluginSourceState(purgeSource) {
		t.Fatal("额度文件里有它那一份,应交回已删")
	}
	if forgetPluginSourceState(purgeSource) {
		t.Error("已经删过,应交回没删")
	}
	if raw, _ := os.ReadFile(path); strings.Contains(string(raw), purgeSource) || !strings.Contains(string(raw), "deezer") {
		t.Errorf("只去掉它那一份:%s", raw)
	}
}
