package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// 按来源清歌词时词曲作者名单的去留(09 章决策 473):歌词是被清来源给的条目名单一起清;歌词是别的来源给的条目认不出
// 名单是谁报的,不动。

const (
	// goneWriter / lostWriter / keptWriter:歌词是被清来源给的条目、别的来源赢但它参加过那一轮的条目、跟它无关的条目上的名单。
	goneWriter, lostWriter, keptWriter = "Gone Writer", "Lost Writer", "Kept Writer"
)

// withSongwriters:e 带上一位词曲作者。
func withSongwriters(e enrichEntry, name string) enrichEntry {
	e.LyricsSongwriters = []string{name}
	return e
}

// lostTo:winner 赢、loser 是过了身份关的落选候选的条目。名单按 songwritersFromScored 的取法可能就是 loser 那条候选报的,
// 条目上看不出来。
func lostTo(winner, loser string, decidedAt int64) enrichEntry {
	d := &lyricsDecision{Path: "first", DecidedAt: decidedAt, ScoringVersion: 1, Winner: winner, Applied: true,
		SourcesResponded: []string{winner, loser},
		Candidates: []lyricsDecisionCandidate{
			{Source: winner, Score: 900, Title: "Winner Title", Artist: "Winner Credit"},
			{Source: loser, Score: 700, Title: "Loser Title", Artist: "Loser Credit"},
		},
	}
	return enrichEntry{Lyrics: bt(purgeLRC), LyricsSource: winner, LyricsScore: 900, LyricsDecision: d, LyricsDecisionApplied: d,
		LyricsSourcesSeen: []string{winner, loser}, LyricsSourcesResponded: []string{winner, loser}, DurationSecs: 200, TS: 1}
}

type songwritersFixture struct {
	won, copied, lost, control, sibling string
}

// setUpSongwritersPurge:一个插件来源赢了一首(另有一条同步出去的副本)、在另一首里落选;一首内置来源赢的对照、一首名字以它
// 开头的另一个插件来源赢的。五条都带名单,存过盘、导出过歌词文件,各有一份同步留底。
func setUpSongwritersPurge(t *testing.T) songwritersFixture {
	t.Helper()
	f := songwritersFixture{
		won:     enrichKey("Artist A", "Won Song", "Album"),
		copied:  enrichKey("Artist A", "Won Song (写法二)", "Album"),
		lost:    enrichKey("Artist B", "Lost Song", "Album"),
		control: enrichKey("Artist C", "Control Song", "Album"),
		sibling: enrichKey("Artist D", "Sibling Song", "Album"),
	}
	copied := withSongwriters(enrichEntry{Lyrics: bt(purgeLRC), LyricsSource: purgeSource, ManualLyrics: true, ManualPickSHA: "abc",
		LyricsEntityOrigin: f.won, TS: 1}, goneWriter)
	setUpPluginSourcePurge(t, enrichMapOf(map[string]enrichEntry{
		f.won:     withSongwriters(lyricsFrom(purgeSource, "Plugin Credit", 100), goneWriter),
		f.copied:  copied,
		f.lost:    withSongwriters(lostTo("kugou", purgeSource, 200), lostWriter),
		f.control: withSongwriters(lyricsFrom("kugou", "Kugou Credit", 300), keptWriter),
		f.sibling: withSongwriters(lyricsFrom(purgeSibling, "Sibling Credit", 400), keptWriter),
	}))
	withArtistSourceAliases(t, artistSourceAliasTable{}, time.Time{})
	enrichMu.Lock()
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	exportLyricsFiles()
	if err := os.MkdirAll(songSharePreDir(), 0o700); err != nil {
		t.Fatal(err)
	}
	for _, k := range f.keys() {
		e, _ := cacheEntry(t, k)
		entry, _ := json.Marshal(e)
		rec, _ := json.Marshal(songSharePre{Key: k, SavedAt: 1, Entry: entry})
		if err := os.WriteFile(songSharePrePath(k), rec, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	return f
}

func (f songwritersFixture) keys() []string {
	return []string{f.won, f.copied, f.lost, f.control, f.sibling}
}

// preEntry:同步留底里存的那份条目。
func preEntry(t *testing.T, key string) enrichEntry {
	t.Helper()
	raw, err := os.ReadFile(songSharePrePath(key))
	if err != nil {
		t.Fatal(err)
	}
	var rec songSharePre
	var e enrichEntry
	if json.Unmarshal(raw, &rec) != nil || json.Unmarshal(rec.Entry, &e) != nil {
		t.Fatalf("同步留底解不开:%s", raw)
	}
	return e
}

// 移除一个自定义来源、勾了清歌词:歌词是它给的条目(连同步出去的副本、同步留底里的那份)名单跟歌词一起清;它落选的那一首
// 歌词和名单都留着;跟它无关的条目和留底一个字节不动。
func TestPurgePluginSourceClearsSongwritersWithItsLyrics(t *testing.T) {
	f := setUpSongwritersPurge(t)
	before, pres := map[string]string{}, map[string]string{}
	for _, k := range f.keys() {
		e, _ := cacheEntry(t, k)
		if len(e.LyricsSongwriters) != 1 {
			t.Fatalf("用例前提:%q 带名单:%+v", k, e.LyricsSongwriters)
		}
		before[k] = string(mustJSON(e))
		raw, _ := os.ReadFile(songSharePrePath(k))
		pres[k] = string(raw)
	}
	if saved, _ := os.ReadFile(enrichPath); strings.Count(string(saved), goneWriter) != 2 {
		t.Fatalf("用例前提:缓存文件里它赢的那首和副本各带一份名单:%d", strings.Count(string(saved), goneWriter))
	}

	res := purgeEdit("purge_plugin_source", purgeSource)
	if !res.OK || res.Changed != 1 || res.Scrubbed != 1 {
		t.Fatalf("清空一首(副本不算)、另一首去掉它的候选:%+v", res)
	}

	for _, k := range []string{f.won, f.copied} {
		e, _ := cacheEntry(t, k)
		if !e.Lyrics.IsZero() || e.LyricsSource != "" {
			t.Fatalf("用例前提:%q 的歌词清空了:%+v", k, e)
		}
		if e.LyricsSongwriters != nil || strings.Contains(string(mustJSON(e)), "lyrics_songwriters") {
			t.Errorf("歌词是它给的条目,名单一起清:%q %v", k, e.LyricsSongwriters)
		}
		if p := preEntry(t, k); p.LyricsSource != "" || p.LyricsSongwriters != nil {
			t.Errorf("同步留底里那份条目照样清:%q source=%q songwriters=%v", k, p.LyricsSource, p.LyricsSongwriters)
		}
	}
	saved, _ := os.ReadFile(enrichPath)
	if strings.Contains(string(saved), goneWriter) {
		t.Error("当场存盘:缓存文件里没有清掉的名单")
	}

	l, _ := cacheEntry(t, f.lost)
	if !l.Lyrics.EqualString(purgeLRC) || l.LyricsSource != "kugou" || !slices.Equal(l.LyricsSongwriters, []string{lostWriter}) {
		t.Errorf("它落选的那一首:歌词和名单都留着:%+v", l)
	}
	if slices.Contains(l.LyricsDecision.SourcesResponded, purgeSource) {
		t.Errorf("用例前提:那一首确实照别的条目的规则去掉了它:%+v", l.LyricsDecision)
	}
	if p := preEntry(t, f.lost); p.LyricsSource != "kugou" || !slices.Equal(p.LyricsSongwriters, []string{lostWriter}) {
		t.Errorf("同步留底里它落选的那一首同样留着名单:%+v", p.LyricsSongwriters)
	}
	if !strings.Contains(string(saved), lostWriter) {
		t.Error("缓存文件里它落选那一首的名单还在")
	}

	for _, k := range []string{f.control, f.sibling} {
		if e, _ := cacheEntry(t, k); string(mustJSON(e)) != before[k] {
			t.Errorf("跟它无关的条目一个字节不动:%q", k)
		}
		if raw, _ := os.ReadFile(songSharePrePath(k)); string(raw) != pres[k] {
			t.Errorf("跟它无关的同步留底一个字节不动:%q", k)
		}
	}
}

// 没勾清歌词(forget_plugin_source):歌词留着,名单跟歌词一起留着,缓存、同步留底里都在。
func TestForgetPluginSourceKeepsSongwritersWithItsLyrics(t *testing.T) {
	f := setUpSongwritersPurge(t)
	res := purgeEdit("forget_plugin_source", purgeSource)
	if !res.OK || res.Changed != 1 {
		t.Fatalf("去掉了一条判决里它报的署名(副本的判决不是它赢的):%+v", res)
	}
	for _, k := range []string{f.won, f.copied} {
		e, _ := cacheEntry(t, k)
		if !e.Lyrics.EqualString(purgeLRC) || e.LyricsSource != purgeSource || !slices.Equal(e.LyricsSongwriters, []string{goneWriter}) {
			t.Errorf("歌词、来源、名单都留着:%q %+v", k, e)
		}
		if p := preEntry(t, k); p.LyricsSource != purgeSource || !slices.Equal(p.LyricsSongwriters, []string{goneWriter}) {
			t.Errorf("同步留底里的名单留着:%q %+v", k, p.LyricsSongwriters)
		}
	}
	if e, _ := cacheEntry(t, f.won); decisionWinnerArtist(e.LyricsDecision) != "" {
		t.Errorf("用例前提:这条路确实跑了,它报的署名去掉了:%+v", e.LyricsDecision)
	}
	if saved, _ := os.ReadFile(enrichPath); strings.Count(string(saved), goneWriter) != 2 {
		t.Errorf("缓存文件里两份名单都在:%d", strings.Count(string(saved), goneWriter))
	}
	for _, k := range []string{f.lost, f.control, f.sibling} {
		if e, _ := cacheEntry(t, k); len(e.LyricsSongwriters) != 1 {
			t.Errorf("别的条目的名单不动:%q %v", k, e.LyricsSongwriters)
		}
	}
}

// 下架的内置源走同一套清法:歌词是它给的条目名单一起清,它落选的条目名单留着。
func TestScrubRetiredLyricSourceClearsSongwritersWithItsLyrics(t *testing.T) {
	retired := retiredLyricSources[0]
	mine := withSongwriters(lyricsFrom(retired, "Retired Credit", 100), goneWriter)
	if changed, reset := scrubRetiredLyricSources(&mine); !changed || !reset {
		t.Fatalf("歌词来源是下架源:changed=%v reset=%v", changed, reset)
	}
	if mine.LyricsSongwriters != nil || strings.Contains(string(mustJSON(mine)), "lyrics_songwriters") {
		t.Errorf("名单跟歌词一起清:%v", mine.LyricsSongwriters)
	}
	if mine.DurationSecs != 200 || mine.TS != 1 {
		t.Errorf("跟歌词无关的字段留着:%+v", mine)
	}

	other := withSongwriters(lostTo("qq", retired, 200), lostWriter)
	if changed, reset := scrubRetiredLyricSources(&other); !changed || reset {
		t.Fatalf("它落选的条目只去掉它留下的:changed=%v reset=%v", changed, reset)
	}
	if !other.Lyrics.EqualString(purgeLRC) || !slices.Equal(other.LyricsSongwriters, []string{lostWriter}) {
		t.Errorf("它落选的条目歌词和名单都留着:%+v", other)
	}
}

// 下架源的启动迁移:缓存和同步留底里歌词是它给的条目名单清掉并存盘,别的条目的名单留着。
func TestPurgeRetiredLyricSourcesClearsSongwriters(t *testing.T) {
	retired := retiredLyricSources[0]
	withTempMigrationState(t)
	dir := withTempDecisionCache(t)
	withLyricsDir(t)
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	t.Setenv("LYRIMUSE_CACHE_DIR", t.TempDir())

	gone, lost, kept := enrichKey("Artist A", "Retired Song", "Album"), enrichKey("Artist B", "Lost Song", "Album"),
		enrichKey("Artist C", "Kept Song", "Album")
	entries := enrichMapOf(map[string]enrichEntry{
		gone: withSongwriters(lyricsFrom(retired, "Retired Credit", 100), goneWriter),
		lost: withSongwriters(lostTo("qq", retired, 200), lostWriter),
		kept: withSongwriters(lyricsFrom("kugou", "Kugou Credit", 300), keptWriter),
	})
	if err := os.MkdirAll(songSharePreDir(), 0o700); err != nil {
		t.Fatal(err)
	}
	for k, e := range entries.all() {
		entry, _ := json.Marshal(e)
		rec, _ := json.Marshal(songSharePre{Key: k, SavedAt: 1, Entry: entry})
		if err := os.WriteFile(songSharePrePath(k), rec, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	keptPre, _ := os.ReadFile(songSharePrePath(kept))
	enrichMu.Lock()
	enrichCache = entries
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()

	purgeRetiredLyricSources()

	g, _ := cacheEntry(t, gone)
	if !g.Lyrics.IsZero() || g.LyricsSource != "" || g.LyricsSongwriters != nil {
		t.Errorf("下架源的条目:歌词和名单一起清:%+v", g)
	}
	if p := preEntry(t, gone); p.LyricsSource != "" || p.LyricsSongwriters != nil {
		t.Errorf("同步留底里那份条目照样清:source=%q songwriters=%v", p.LyricsSource, p.LyricsSongwriters)
	}
	if l, _ := cacheEntry(t, lost); l.LyricsSource != "qq" || !slices.Equal(l.LyricsSongwriters, []string{lostWriter}) {
		t.Errorf("它落选的条目名单留着:%+v", l)
	}
	if p := preEntry(t, lost); !slices.Equal(p.LyricsSongwriters, []string{lostWriter}) {
		t.Errorf("同步留底里它落选的条目名单留着:%v", p.LyricsSongwriters)
	}
	if k, _ := cacheEntry(t, kept); !slices.Equal(k.LyricsSongwriters, []string{keptWriter}) {
		t.Errorf("别的源的条目名单留着:%+v", k)
	}
	if raw, _ := os.ReadFile(songSharePrePath(kept)); string(raw) != string(keptPre) {
		t.Error("跟它无关的同步留底一个字节不动")
	}
	saved, _ := os.ReadFile(enrichPath)
	if strings.Contains(string(saved), goneWriter) || !strings.Contains(string(saved), lostWriter) || !strings.Contains(string(saved), keptWriter) {
		t.Error("存盘:缓存文件里只少了下架源那一条的名单")
	}
}

// resetRemovedSourceLyrics 自己不清名单:来源还在、只是这份歌词不要了的启动迁移(机器生成的、低可信的)也调它,名单要留着。
func TestResetRemovedSourceLyricsKeepsSongwriters(t *testing.T) {
	e := withSongwriters(lyricsFrom("kugou", "Kugou Credit", 100), keptWriter)
	resetRemovedSourceLyrics(&e)
	if !e.Lyrics.IsZero() || e.LyricsSource != "" || e.LyricsDecision != nil {
		t.Fatalf("用例前提:歌词那一族清空了:%+v", e)
	}
	if !slices.Equal(e.LyricsSongwriters, []string{keptWriter}) {
		t.Errorf("名单留着:%v", e.LyricsSongwriters)
	}
	for _, file := range []string{"machinelyrics.go", "lowconfidencelyrics.go"} {
		src, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		if !containsCode(string(src), "resetRemovedSourceLyrics(") || containsCode(string(src), "LyricsSongwriters") {
			t.Errorf("%s 调 resetRemovedSourceLyrics、自己不碰名单", file)
		}
	}
}

// 没移除过来源时零变化:数据里没有被清来源的痕迹时,两种判据都不改条目,清一个从没出现过的来源不重写缓存文件、
// 判决旁路文件和同步留底。
func TestSourceScrubLeavesDataWithoutThatSourceByteIdentical(t *testing.T) {
	const never = "plugin:com.example.never"
	keys := []string{enrichKey("Artist A", "Song One", "Album"), enrichKey("Artist B", "Song Two", "Album"),
		enrichKey("Artist C", "Song Three", "Album")}
	setUpPluginSourcePurge(t, enrichMapOf(map[string]enrichEntry{
		keys[0]: withSongwriters(lyricsFrom("kugou", "Kugou Credit", 100), keptWriter),
		keys[1]: withSongwriters(lostTo("qq", "lrclib", 200), keptWriter),
		keys[2]: withSongwriters(lyricsFrom(purgeSibling, "Sibling Credit", 300), keptWriter),
	}))
	withArtistSourceAliases(t, artistSourceAliasTable{}, time.Time{})
	enrichMu.Lock()
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	exportLyricsFiles()
	if err := os.MkdirAll(songSharePreDir(), 0o700); err != nil {
		t.Fatal(err)
	}
	files := []string{enrichPath}
	entries := map[string]string{}
	for _, k := range keys {
		e, _ := cacheEntry(t, k)
		entries[k] = string(mustJSON(e))
		entry, _ := json.Marshal(e)
		rec, _ := json.Marshal(songSharePre{Key: k, SavedAt: 1, Entry: entry})
		if err := os.WriteFile(songSharePrePath(k), rec, 0o600); err != nil {
			t.Fatal(err)
		}
		files = append(files, songSharePrePath(k), filepath.Join(decisionSidecarDir(), decisionSidecarName(k)))
		files = append(files, lyricsFilesOwnedBy(k)...)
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

	for _, scrub := range []lyricSourceScrub{retiredScrub, pluginSourceScrub(never), pluginSourceScrub(purgeSource)} {
		for _, k := range keys {
			e, _ := cacheEntry(t, k)
			if changed, reset := scrub.entry(&e); changed || reset || string(mustJSON(e)) != entries[k] {
				t.Errorf("没有它的痕迹的条目不算改过、一个字节不动:%q changed=%v reset=%v", k, changed, reset)
			}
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
