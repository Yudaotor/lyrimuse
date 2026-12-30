package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// 按来源清歌词时纯音乐标记的去留(09 章决策 474):自动标的、依据只有一家、最近一轮判决里带纯音乐标记的候选又都是被清来源的
// 条目撤掉标记;别家也说的、认不出依据的、用户标的不动。

// instrumentalBy:自动标成纯音乐的条目,最近一轮判决里带纯音乐标记的候选记在 marked 头上(空 = 那一轮没有来源说纯音乐),
// responded 是那一轮应答过的来源。补空和复核的账都记着数,解析时刻在一个月前。
func instrumentalBy(marked string, oneSource bool, decidedAt int64, responded ...string) enrichEntry {
	d := &lyricsDecision{Path: "first", DecidedAt: decidedAt, ScoringVersion: 1, DurationSecs: 200, SourcesResponded: responded}
	for _, s := range responded {
		c := lyricsDecisionCandidate{Source: s, Score: -1, Title: "Other Title", Artist: s + " credit"}
		if s == marked {
			c = lyricsDecisionCandidate{Source: s, Score: -1, Instrumental: true}
		}
		d.Candidates = append(d.Candidates, c)
	}
	at := time.Now().Add(-30 * 24 * time.Hour).Unix()
	return enrichEntry{Instrumental: true, InstrumentalOneSource: oneSource, InstrumentalRecheckCount: instrumentalRecheckMax,
		DurationSecs: 200, TS: at, LyricsFillTS: at, LyricsFillCount: 2, LyricsSourcesSeen: responded,
		LyricsSourcesResponded: responded, LyricsDecision: d}
}

// stillInstrumental:标记、「只有一家」的记号、复核和补空的账跟 was 一样。
func stillInstrumental(e, was enrichEntry) bool {
	return e.Instrumental && e.InstrumentalOneSource == was.InstrumentalOneSource && e.InstrumentalRecheckCount == was.InstrumentalRecheckCount &&
		e.LyricsFillTS == was.LyricsFillTS && e.LyricsFillCount == was.LyricsFillCount && !e.InstrumentalCleared
}

type instrumentalFixture struct {
	// 只有被清来源说纯音乐:候选明细拆进了旁路文件的、还在主缓存里的、主缓存里没有它的名字(只有旁路文件的明细里有)的
	split, whole, sidecarOnly                        string
	builtinToo, builtinOnly, manual, earlier, player string
	sibling, locked                                  string
}

// itsOwn:纯音乐结论是被清来源一家给的那几条。
func (f instrumentalFixture) itsOwn() []string { return []string{f.split, f.whole, f.sidecarOnly} }

func (f instrumentalFixture) keys() []string {
	return []string{f.split, f.whole, f.sidecarOnly, f.builtinToo, f.builtinOnly, f.manual, f.earlier, f.player, f.sibling, f.locked}
}

// setUpInstrumentalPurge:source 一家说纯音乐的三条(复核已经做满,不清就永远标着),加七条不该动的:算一整家的来源也说了的
// (标记记在 lrclib 头上)、只有内置来源说的、用户手标的、最近一轮没有来源说纯音乐的、播放器给的标记、名字以 source 开头的
// 另一个来源说的、手改锁定的。存过盘(候选明细在旁路文件里),whole 那条存盘之后才写进缓存。
func setUpInstrumentalPurge(t *testing.T, source, siblingSource string) instrumentalFixture {
	t.Helper()
	f := instrumentalFixture{
		split:       enrichKey("Artist A", "Only It Says", "Album"),
		whole:       enrichKey("Artist A", "Only It Says Too", "Album"),
		sidecarOnly: enrichKey("Artist A", "Only It Says Three", "Album"),
		builtinToo:  enrichKey("Artist B", "Builtin Says Too", "Album"),
		builtinOnly: enrichKey("Artist C", "Only Builtin Says", "Album"),
		manual:      enrichKey("Artist D", "Marked By Hand", "Album"),
		earlier:     enrichKey("Artist E", "Said Earlier", "Album"),
		player:      enrichKey("Artist F", "Player Says", "Album"),
		sibling:     enrichKey("Artist G", "Sibling Says", "Album"),
		locked:      enrichKey("Artist H", "Locked By Hand", "Album"),
	}
	manual := instrumentalBy(source, true, 104, "kugou", source)
	player := instrumentalBy(source, true, 106, "kugou", source)
	player.LyricsDecision.Candidates[1].PlayerInstrumental = true
	locked := instrumentalBy(source, true, 108, "kugou", source)
	locked.ManualLyrics = true
	setUpPluginSourcePurge(t, enrichMapOf(map[string]enrichEntry{
		f.split:       instrumentalBy(source, true, 101, "kugou", source),
		f.sidecarOnly: instrumentalBy(source, true, 110, "kugou", source),
		f.builtinToo:  instrumentalBy("lrclib", true, 102, "lrclib", source),
		f.builtinOnly: instrumentalBy("netease", false, 103, "netease", "kugou"),
		f.manual:      manual,
		f.earlier:     instrumentalBy("", true, 105, "kugou"),
		f.player:      player,
		f.sibling:     instrumentalBy(siblingSource, true, 107, "kugou", siblingSource),
		f.locked:      locked,
	}))
	withArtistSourceAliases(t, artistSourceAliasTable{}, time.Time{})
	// 用户在自动标上之后又手标了一次:手标把「只有一家」的记号和复核的账清掉。
	if res := applyEnrichEdit(enrichEditRequest{ID: "t", Op: "set_instrumental", Key: f.manual, Value: true}); !res.OK {
		t.Fatalf("用例前提:手标成功:%+v", res)
	}
	if e, _ := cacheEntry(t, f.manual); !e.Instrumental || e.InstrumentalOneSource {
		t.Fatalf("用例前提:手标的条目没有「只有一家」的记号:%+v", e)
	}
	enrichMu.Lock()
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	if e, _ := cacheEntry(t, f.split); e.LyricsDecision == nil || len(e.LyricsDecision.Candidates) != 0 {
		t.Fatalf("用例前提:存盘时候选明细拆进旁路文件:%+v", e.LyricsDecision)
	}
	enrichMu.Lock()
	enrichCache.set(f.whole, instrumentalBy(source, true, 109, "kugou", source))
	bare := enrichCache.at(f.sidecarOnly)
	d := *bare.LyricsDecision
	d.SourcesResponded = []string{"kugou"}
	bare.LyricsDecision, bare.LyricsSourcesSeen, bare.LyricsSourcesResponded = &d, []string{"kugou"}, []string{"kugou"}
	enrichCache.set(f.sidecarOnly, bare)
	enrichMu.Unlock()
	if changed, _ := pluginSourceScrub(source).entry(&bare); changed {
		t.Fatal("用例前提:那一条在主缓存里没有它留下的东西")
	}
	return f
}

func instrumentalSidecar(t *testing.T, key string) *decisionSidecar {
	t.Helper()
	return readDecisionSidecar(filepath.Join(decisionSidecarDir(), decisionSidecarName(key)))
}

// 移除一个自定义来源、勾了清歌词:纯音乐结论是它一家给的条目撤掉标记、复核账和补空的退避,回到没找到歌词的样子、
// 马上轮得到补空;判决里别的候选留着。别家也说的、认不出依据的、用户标的、播放器说的、另一个来源说的都不动。
func TestPurgePluginSourceDropsInstrumentalVerdictItAloneGave(t *testing.T) {
	f := setUpInstrumentalPurge(t, purgeSource, purgeSibling)
	before := newEnrichMap(0)
	for _, k := range f.keys() {
		e, _ := cacheEntry(t, k)
		before.set(k, e)
	}
	for _, k := range f.itsOwn() {
		if needsLyricsFirstFill(before.at(k)) {
			t.Fatalf("用例前提:%q 复核做满了,不清就不再重搜", k)
		}
	}
	var cancelled []string
	enrichMu.Lock()
	savedCancels := enrichCancelFuncs
	enrichCancelFuncs = map[string]context.CancelFunc{}
	for _, k := range f.keys() {
		enrichCancelFuncs[k] = func() { cancelled = append(cancelled, k) }
	}
	enrichMu.Unlock()
	t.Cleanup(func() {
		enrichMu.Lock()
		enrichCancelFuncs = savedCancels
		enrichMu.Unlock()
	})

	res := purgeEdit("purge_plugin_source", purgeSource)
	if !res.OK || res.Changed != 0 || res.Scrubbed != 7 {
		t.Fatalf("没有歌词是它给的;它应答过的六条去掉了它留下的,加只在旁路文件里有它的那一条:%+v", res)
	}

	for _, k := range f.itsOwn() {
		e, _ := cacheEntry(t, k)
		if e.Instrumental || e.InstrumentalOneSource || e.InstrumentalRecheckCount != 0 || e.LyricsFillTS != 0 || e.LyricsFillCount != 0 {
			t.Errorf("它一家说的纯音乐:标记、复核账、补空的退避都清掉:%q %+v", k, e)
		}
		if e.InstrumentalCleared {
			t.Errorf("不记成用户撤过:别的来源以后说纯音乐照样能标:%q", k)
		}
		if !needsLyricsFirstFill(e) {
			t.Errorf("回到没找到歌词的样子,补空轮得到它:%q %+v", k, e)
		}
		if e.TS != before.at(k).TS || e.DurationSecs != 200 {
			t.Errorf("解析时刻、时长留着:%q %+v", k, e)
		}
		d := e.LyricsDecision
		if d == nil || d.Winner != "" || !slices.Equal(d.SourcesResponded, []string{"kugou"}) || !slices.Equal(e.LyricsSourcesResponded, []string{"kugou"}) {
			t.Errorf("那一轮的判决留着,只去掉它:%q %+v", k, d)
		}
		rec := instrumentalSidecar(t, k)
		if rec == nil || rec.Latest == nil || len(rec.Latest.Candidates) != 1 || rec.Latest.Candidates[0].Source != "kugou" {
			t.Errorf("旁路文件里只剩别的来源的候选:%q %+v", k, rec)
		}
		if !slices.Contains(cancelled, k) {
			t.Errorf("改到的条目上在飞的解析取消:%q", k)
		}
	}

	for _, k := range []string{f.builtinToo, f.manual, f.earlier, f.player, f.locked} {
		e, _ := cacheEntry(t, k)
		if !stillInstrumental(e, before.at(k)) {
			t.Errorf("不是它一家说的、认不出的、用户标的:标记和账原样:%q %+v", k, e)
		}
	}
	if e, _ := cacheEntry(t, f.builtinToo); slices.Contains(e.LyricsSourcesResponded, purgeSource) {
		t.Errorf("用例前提:这一条确实照别的条目的规则去掉了它:%+v", e.LyricsSourcesResponded)
	}
	for _, k := range []string{f.builtinOnly, f.sibling} {
		if e, _ := cacheEntry(t, k); string(mustJSON(e)) != string(mustJSON(before.at(k))) {
			t.Errorf("跟它无关的纯音乐条目一个字节不动:%q", k)
		}
		if slices.Contains(cancelled, k) {
			t.Errorf("没改到的条目不取消在飞的解析:%q", k)
		}
	}
	if rec := instrumentalSidecar(t, f.sibling); rec == nil || len(rec.Latest.Candidates) != 2 || !rec.Latest.Candidates[1].Instrumental {
		t.Errorf("另一个来源的旁路文件原样:%+v", rec)
	}

	saved, _ := os.ReadFile(enrichPath)
	var onDisk map[string]json.RawMessage
	if err := json.Unmarshal(saved, &onDisk); err != nil {
		t.Fatal(err)
	}
	for _, k := range f.itsOwn() {
		if raw := string(onDisk[k]); raw == "" || strings.Contains(raw, `"instrumental`) || strings.Contains(raw, "lyrics_fill") {
			t.Errorf("当场存盘:缓存文件里那一条没有纯音乐标记和各本账:%q %s", k, raw)
		}
	}
	if raw := string(onDisk[f.manual]); !strings.Contains(raw, `"instrumental":true`) {
		t.Errorf("缓存文件里用户标的还标着:%s", raw)
	}

	// 再来一次:没有东西可做。
	if res := purgeEdit("purge_plugin_source", purgeSource); !res.OK || res.Changed != 0 || res.Scrubbed != 0 {
		t.Errorf("第二次没有东西可做:%+v", res)
	}
}

// 没勾清歌词(forget_plugin_source):它一家说的纯音乐跟它给的歌词一样留着,一个字节不动。
func TestForgetPluginSourceKeepsInstrumentalVerdict(t *testing.T) {
	f := setUpInstrumentalPurge(t, purgeSource, purgeSibling)
	before := map[string]string{}
	for _, k := range f.keys() {
		e, _ := cacheEntry(t, k)
		before[k] = string(mustJSON(e))
	}
	sidecar, _ := os.ReadFile(filepath.Join(decisionSidecarDir(), decisionSidecarName(f.split)))
	if res := purgeEdit("forget_plugin_source", purgeSource); !res.OK || res.Changed != 0 {
		t.Fatalf("没有它赢的判决,没有署名可去:%+v", res)
	}
	for _, k := range f.keys() {
		if e, _ := cacheEntry(t, k); string(mustJSON(e)) != before[k] {
			t.Errorf("条目一个字节不动:%q", k)
		}
	}
	if e, _ := cacheEntry(t, f.split); !e.Instrumental || !e.InstrumentalOneSource {
		t.Errorf("标记和「只有一家」的记号留着:%+v", e)
	}
	if got, _ := os.ReadFile(filepath.Join(decisionSidecarDir(), decisionSidecarName(f.split))); string(got) != string(sidecar) {
		t.Error("旁路文件一个字节不动")
	}
}

// 下架源的启动迁移走同一套:记了「只有一家」、判决里的标记都是下架源的撤掉;没有这个记号的(算可靠的内置来源说的,
// 别家附和没附和判决里看不出)不动。
func TestPurgeRetiredLyricSourcesDropsInstrumentalVerdictItAloneGave(t *testing.T) {
	retired := retiredLyricSources[0]
	withTempMigrationState(t)
	dir := withTempDecisionCache(t)
	withLyricsDir(t)
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	t.Setenv("LYRIMUSE_CACHE_DIR", t.TempDir())

	only, unmarked, other := enrichKey("Artist A", "Only It Says", "Album"), enrichKey("Artist B", "No One Source Mark", "Album"),
		enrichKey("Artist C", "Builtin Says", "Album")
	sidecarOnly := enrichKey("Artist A", "Only It Says Two", "Album")
	enrichMu.Lock()
	enrichCache = enrichMapOf(map[string]enrichEntry{
		only:        instrumentalBy(retired, true, 101, "kugou", retired),
		sidecarOnly: instrumentalBy(retired, true, 104, "kugou", retired),
		unmarked:    instrumentalBy(retired, false, 102, "kugou", retired),
		other:       instrumentalBy("lrclib", true, 103, "lrclib", "kugou"),
	})
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	// 主缓存里没有它的名字、只有旁路文件的明细里有的那一条。
	enrichMu.Lock()
	bare := enrichCache.at(sidecarOnly)
	d := *bare.LyricsDecision
	d.SourcesResponded = []string{"kugou"}
	bare.LyricsDecision, bare.LyricsSourcesSeen, bare.LyricsSourcesResponded = &d, []string{"kugou"}, []string{"kugou"}
	enrichCache.set(sidecarOnly, bare)
	enrichMu.Unlock()
	was := newEnrichMap(0)
	for _, k := range []string{only, unmarked, other} {
		e, _ := cacheEntry(t, k)
		was.set(k, e)
	}
	if len(was.at(only).LyricsDecision.Candidates) != 0 || instrumentalSidecar(t, only) == nil {
		t.Fatal("用例前提:候选明细在旁路文件里")
	}

	purgeRetiredLyricSources()

	if e, _ := cacheEntry(t, only); e.Instrumental || e.InstrumentalOneSource || e.InstrumentalRecheckCount != 0 || e.LyricsFillCount != 0 ||
		e.LyricsDecision == nil || slices.Contains(e.LyricsDecision.SourcesResponded, retired) {
		t.Errorf("下架源一家说的纯音乐撤掉,判决里去掉它:%+v", e)
	}
	if rec := instrumentalSidecar(t, only); rec == nil || rec.Latest == nil || len(rec.Latest.Candidates) != 1 {
		t.Errorf("旁路文件里去掉它的候选:%+v", rec)
	}
	if e, _ := cacheEntry(t, sidecarOnly); e.Instrumental || e.InstrumentalOneSource {
		t.Errorf("主缓存里没有它的名字、旁路文件的明细里是它一家说的,同样撤掉:%+v", e)
	}
	if e, _ := cacheEntry(t, unmarked); !stillInstrumental(e, was.at(unmarked)) {
		t.Errorf("没有「只有一家」记号的不动:%+v", e)
	}
	if e, _ := cacheEntry(t, other); string(mustJSON(e)) != string(mustJSON(was.at(other))) {
		t.Errorf("别的来源说的一个字节不动:%+v", e)
	}
	saved, _ := os.ReadFile(enrichPath)
	var onDisk map[string]json.RawMessage
	if err := json.Unmarshal(saved, &onDisk); err != nil {
		t.Fatal(err)
	}
	if raw := string(onDisk[only]); raw == "" || strings.Contains(raw, `"instrumental`) {
		t.Errorf("存盘:缓存文件里那一条没有纯音乐标记:%s", raw)
	}
}

// 判决里带纯音乐标记的候选都是它的才算它一家给的。
func TestDecisionInstrumentalOnlyFrom(t *testing.T) {
	scrub := pluginSourceScrub(purgeSource)
	mark := func(source string) lyricsDecisionCandidate {
		return lyricsDecisionCandidate{Source: source, Score: -1, Instrumental: true}
	}
	plain := func(source string) lyricsDecisionCandidate { return lyricsDecisionCandidate{Source: source, Score: -1} }
	fromPlayer := mark(purgeSource)
	fromPlayer.PlayerInstrumental = true
	cases := []struct {
		name string
		d    *lyricsDecision
		want bool
	}{
		{"只有它的标记", &lyricsDecision{Candidates: []lyricsDecisionCandidate{plain("kugou"), mark(purgeSource)}}, true},
		{"它的两条标记", &lyricsDecision{Candidates: []lyricsDecisionCandidate{mark(purgeSource), mark(purgeSource)}}, true},
		{"标记是别的来源的,它只是落选", &lyricsDecision{Candidates: []lyricsDecisionCandidate{mark("lrclib"), plain(purgeSource)}}, false},
		{"它和别的来源都带标记(它在前)", &lyricsDecision{Candidates: []lyricsDecisionCandidate{mark(purgeSource), mark("lrclib")}}, false},
		{"它和别的来源都带标记(它在后)", &lyricsDecision{Candidates: []lyricsDecisionCandidate{mark("lrclib"), mark(purgeSource)}}, false},
		{"名字以它开头的另一个来源的标记", &lyricsDecision{Candidates: []lyricsDecisionCandidate{mark(purgeSibling)}}, false},
		{"没有带标记的候选", &lyricsDecision{Candidates: []lyricsDecisionCandidate{plain("kugou"), plain(purgeSource)}}, false},
		{"没有候选", &lyricsDecision{}, false},
		{"那一轮选出了歌词", &lyricsDecision{Winner: "kugou", Candidates: []lyricsDecisionCandidate{mark(purgeSource)}}, false},
		{"那一轮它赢了", &lyricsDecision{Winner: purgeSource, Candidates: []lyricsDecisionCandidate{mark(purgeSource)}}, false},
		{"标记是播放器给的", &lyricsDecision{Candidates: []lyricsDecisionCandidate{fromPlayer}}, false},
		{"没有判决", nil, false},
	}
	for _, c := range cases {
		if got := scrub.decisionInstrumentalOnlyFrom(c.d); got != c.want {
			t.Errorf("%s:%v,期望 %v", c.name, got, c.want)
		}
	}
}

// 撤标只对认的时候看的那一槽判决还在、自动标的、依据只有一家、没有歌词、没被手改锁定的条目做;别的字段不碰。
func TestDropRemovedSourceInstrumental(t *testing.T) {
	base := instrumentalBy(purgeSource, true, 100, "kugou", purgeSource)
	base.PlainLyrics, base.PlainLyricsSource, base.CoverURL = bt("plain text"), "kugou", "https://covers.example/a.jpg"
	base.LyricsRetryCount = 4
	cases := []struct {
		name string
		edit func(*enrichEntry) *lyricsDecision
		want bool
	}{
		{"认出来的", func(e *enrichEntry) *lyricsDecision { return e.LyricsDecision }, true},
		{"没认出来", func(e *enrichEntry) *lyricsDecision { return nil }, false},
		{"条目没有判决,也没认出来", func(e *enrichEntry) *lyricsDecision { e.LyricsDecision = nil; return nil }, false},
		{"认过之后换了判决", func(e *enrichEntry) *lyricsDecision {
			was := e.LyricsDecision
			cp := *was
			cp.DecidedAt++
			e.LyricsDecision = &cp
			return was
		}, false},
		{"认过之后标记撤了", func(e *enrichEntry) *lyricsDecision { e.Instrumental = false; return e.LyricsDecision }, false},
		{"认过之后用户手标了", func(e *enrichEntry) *lyricsDecision { e.InstrumentalOneSource = false; return e.LyricsDecision }, false},
		{"认过之后有了歌词", func(e *enrichEntry) *lyricsDecision { e.Lyrics = bt(purgeLRC); return e.LyricsDecision }, false},
		{"手改锁定的", func(e *enrichEntry) *lyricsDecision { e.ManualLyrics = true; return e.LyricsDecision }, false},
	}
	for _, c := range cases {
		e := base
		was := c.edit(&e)
		before := e
		if got := dropRemovedSourceInstrumental(&e, was); got != c.want {
			t.Errorf("%s:%v,期望 %v", c.name, got, c.want)
			continue
		}
		if !c.want {
			if string(mustJSON(e)) != string(mustJSON(before)) || e.LyricsDecision != before.LyricsDecision {
				t.Errorf("%s:不撤的一个字段都不动", c.name)
			}
			continue
		}
		want := before
		want.Instrumental, want.InstrumentalOneSource, want.InstrumentalRecheckCount = false, false, 0
		want.LyricsFillTS, want.LyricsFillCount = 0, 0
		if string(mustJSON(e)) != string(mustJSON(want)) || e.LyricsDecision != before.LyricsDecision {
			t.Errorf("%s:只清标记、「只有一家」的记号、复核账和补空的退避,纯文本、封面、重试账、判决都留着:%s", c.name, mustJSON(e))
		}
	}
}

// 只挑自动标的、依据只有一家、没有歌词、没被手改锁定、带着判决的纯音乐条目去认;一条都没有时不建表。
func TestOneSourceInstrumentalVerdicts(t *testing.T) {
	hit := instrumentalBy(purgeSource, true, 100, purgeSource)
	edit := func(f func(*enrichEntry)) enrichEntry {
		e := instrumentalBy(purgeSource, true, 100, purgeSource)
		f(&e)
		return e
	}
	entries := enrichMapOf(map[string]enrichEntry{
		"hit":       hit,
		"不是纯音乐":     edit(func(e *enrichEntry) { e.Instrumental = false }),
		"没有只有一家的记号": edit(func(e *enrichEntry) { e.InstrumentalOneSource = false }),
		"有歌词":       edit(func(e *enrichEntry) { e.Lyrics = bt(purgeLRC) }),
		"手改锁定":      edit(func(e *enrichEntry) { e.ManualLyrics = true }),
		"没有判决":      edit(func(e *enrichEntry) { e.LyricsDecision = nil }),
	})
	got := oneSourceInstrumentalVerdicts(entries)
	if len(got) != 1 || !sameDecision(got["hit"], hit.LyricsDecision) {
		t.Errorf("只挑中那一条,带着它的判决:%v", got)
	}
	entries.del("hit")
	if got := oneSourceInstrumentalVerdicts(entries); got != nil {
		t.Errorf("没有要认的条目时不建表:%v", got)
	}
	if got := pluginSourceScrub(purgeSource).instrumentalOnlyFrom(nil); got != nil {
		t.Errorf("没有要认的条目时不读文件、不建表:%v", got)
	}
}

// 没移除过来源时零变化:纯音乐条目都跟被清来源无关时,清一个从没出现过的来源、清一个只是名字相近的来源,缓存文件和
// 旁路文件的内容、修改时间都不变,条目一个字节不动。
func TestSourceScrubLeavesInstrumentalEntriesOfOtherSourcesByteIdentical(t *testing.T) {
	const never = "plugin:com.example.never"
	keys := []string{enrichKey("Artist A", "Song One", "Album"), enrichKey("Artist B", "Song Two", "Album"),
		enrichKey("Artist C", "Song Three", "Album"), enrichKey("Artist D", "Song Four", "Album")}
	setUpPluginSourcePurge(t, enrichMapOf(map[string]enrichEntry{
		keys[0]: instrumentalBy("lrclib", true, 100, "lrclib", "kugou"),
		keys[1]: instrumentalBy("netease", false, 200, "netease"),
		keys[2]: instrumentalBy(purgeSibling, true, 300, "kugou", purgeSibling),
		keys[3]: instrumentalBy("", true, 400, "kugou"),
	}))
	withArtistSourceAliases(t, artistSourceAliasTable{}, time.Time{})
	enrichMu.Lock()
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	files := []string{enrichPath}
	entries := map[string]string{}
	for _, k := range keys {
		e, _ := cacheEntry(t, k)
		entries[k] = string(mustJSON(e))
		files = append(files, filepath.Join(decisionSidecarDir(), decisionSidecarName(k)))
	}
	type stamp struct {
		body string
		at   int64
	}
	snapshot := func() map[string]stamp {
		out := map[string]stamp{}
		for _, path := range files {
			raw, err := os.ReadFile(path)
			if err != nil {
				t.Fatalf("用例前提:%s 在:%v", path, err)
			}
			st, _ := os.Stat(path)
			out[path] = stamp{string(raw), st.ModTime().UnixNano()}
		}
		return out
	}
	was := snapshot()
	enrichMu.Lock()
	verdicts := oneSourceInstrumentalVerdicts(enrichCache)
	enrichMu.Unlock()
	if len(verdicts) != 3 {
		t.Fatalf("用例前提:三条记了「只有一家」的要按判决认:%d", len(verdicts))
	}
	for _, scrub := range []lyricSourceScrub{retiredScrub, pluginSourceScrub(never), pluginSourceScrub(purgeSource)} {
		if got := scrub.instrumentalOnlyFrom(verdicts); got != nil {
			t.Errorf("没有一条是它一家说的:%v", got)
		}
	}
	for _, source := range []string{never, purgeSource} {
		if res := purgeEdit("purge_plugin_source", source); !res.OK || res.Changed != 0 || res.Scrubbed != 0 {
			t.Fatalf("没有东西可清:%+v", res)
		}
	}
	for _, k := range keys {
		if e, _ := cacheEntry(t, k); string(mustJSON(e)) != entries[k] {
			t.Errorf("缓存里的条目一个字节不动:%q", k)
		}
	}
	for path, now := range snapshot() {
		if now != was[path] {
			t.Errorf("%s 没有重写、内容不变", filepath.Base(path))
		}
	}
}
