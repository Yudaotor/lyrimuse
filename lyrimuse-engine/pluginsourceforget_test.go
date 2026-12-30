package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

const (
	// forgetArtist / forgetCredit:本地歌手标签,和那个插件来源给它名下的歌报的署名(另一种文字的另一个名字)。
	forgetArtist, forgetCredit = "示例歌手", "Example Singer"
	// controlArtist / controlCredit:对照,署名是内置来源报的。
	controlArtist, controlCredit = "对照歌手", "Control Singer"
	// sameArtist:那个插件来源给它报的署名跟本地写法一样,什么都没教。
	sameArtist = "Plain Name"
)

// wonBy:source 当冠军的一槽判决(还带候选明细,没报 winner_artist 字段,署名在候选里)。
func wonBy(source, credit string, decidedAt int64) *lyricsDecision {
	return &lyricsDecision{Path: "first", DecidedAt: decidedAt, ScoringVersion: 1, Winner: source, Applied: true,
		Candidates: []lyricsDecisionCandidate{
			{Source: "lrclib", Score: 300, Title: "Other Title", Artist: "Lrclib Credit", SourceReportedDurationSecs: 199},
			{Source: source, Score: 900, Title: "Reported Title", Artist: credit, Album: "Reported Album", SourceReportedDurationSecs: 201},
			{Source: source, Score: 100, Title: "Second Hit", Artist: credit + " (second)"},
		},
		QueriesTried: []lyricQueryRecord{{Artist: forgetArtist, Title: "q", Sources: []string{source}}},
	}
}

// lyricsFrom:歌词是 source 给的、判决也是它赢的条目。
func lyricsFrom(source, credit string, decidedAt int64) enrichEntry {
	d := wonBy(source, credit, decidedAt)
	return enrichEntry{Lyrics: bt(purgeLRC), LyricsSource: source, LyricsScore: 900, SongLanguage: "zh",
		LyricsSongwriters: []string{"Writer One"}, LyricsSourceURL: "https://lyrics.example/song", LyricsDecision: d,
		LyricsDecisionApplied: d, DurationSecs: 200, TS: 1}
}

type creditForgetFixture struct {
	dir, trash  string
	songs       []string // 示例歌手名下三首,歌词和署名都是那个插件来源给的
	controls    []string // 对照歌手名下三首,酷狗给的
	same        string   // 署名跟本地写法一样的那一首(插件来源给的)
	catalog     string   // 编目缓存文件
	resident    *lastfmCatalogMatcher
	catalogKeys map[string]string // 说明 → 编目缓存键
}

// setUpCreditForget:一个插件来源给「示例歌手」三首歌供了词、署名一致报成另一种文字的名字,存过盘(候选明细已经拆进
// 旁路文件);对照歌手三首是酷狗供的词。编目缓存(文件和常驻匹配器各一份)里有靠那一路名字判出来的结论和各种不相干的。
func setUpCreditForget(t *testing.T) creditForgetFixture {
	t.Helper()
	f := creditForgetFixture{same: enrichKey(sameArtist, "Song Four", "Album"), catalogKeys: map[string]string{}}
	entries := enrichMapOf(map[string]enrichEntry{f.same: lyricsFrom(purgeSource, sameArtist, 104)})
	for i, title := range []string{"Song One", "Song Two", "Song Three"} {
		k := enrichKey(forgetArtist, title, "Album")
		f.songs = append(f.songs, k)
		entries.set(k, lyricsFrom(purgeSource, forgetCredit, int64(100+i)))
		c := enrichKey(controlArtist, title, "Album")
		f.controls = append(f.controls, c)
		entries.set(c, lyricsFrom("kugou", controlCredit, int64(200+i)))
	}
	f.dir, f.trash = setUpPluginSourcePurge(t, entries)
	enrichMu.Lock()
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	exportLyricsFiles()
	if e, _ := cacheEntry(t, f.songs[0]); e.LyricsDecision == nil || len(e.LyricsDecision.Candidates) != 0 || e.LyricsDecision.WinnerArtist != forgetCredit {
		t.Fatalf("用例前提:存盘时候选明细拆走、署名留在 winner_artist:%+v", e.LyricsDecision)
	}

	if err := os.MkdirAll(songSharePreDir(), 0o700); err != nil {
		t.Fatal(err)
	}
	for _, k := range []string{f.songs[0], f.controls[0]} {
		e, _ := cacheEntry(t, k)
		entry, _ := json.Marshal(e)
		rec, _ := json.Marshal(songSharePre{Key: k, SavedAt: 1, Entry: entry})
		if err := os.WriteFile(songSharePrePath(k), rec, 0o600); err != nil {
			t.Fatal(err)
		}
	}

	match := func(artist, track, via string) lastfmCatalogDecision {
		return lastfmCatalogDecision{Verdict: verdictMatch, Artist: artist, Track: track, V: lastfmCatalogDecisionVersion, Scope: "at", Via: via}
	}
	decisions := map[string]lastfmCatalogDecision{}
	add := func(label, artist, track string, d lastfmCatalogDecision) {
		key := artist + "\n" + track
		f.catalogKeys[label], decisions[key] = key, d
	}
	add("learned", forgetArtist, "Song One", match(forgetCredit, "Song One", "name"))
	add("base", forgetArtist, "Song Two", match("示例歌手 (正规)", "Song Two", ""))
	add("keep", forgetArtist, "Song Three", lastfmCatalogDecision{Verdict: verdictKeep, Artist: forgetArtist, Track: "Song Three", V: lastfmCatalogDecisionVersion, Scope: "at"})
	add("other-song", forgetArtist, "Song Nine", match(forgetCredit, "Song Nine", "name"))
	add("control", controlArtist, "Song One", match(controlCredit, "Song One", "name"))
	add("same-spelling", sameArtist, "Song Four", match("Plain Name Official", "Song Four", "top"))
	resident := &lastfmCatalogMatcher{cache: map[string]lastfmCatalogDecision{}, tops: map[string][]lastfmTopTrack{}}
	raw := map[string]json.RawMessage{}
	for k, d := range decisions {
		resident.cache[k] = d
		b, _ := json.Marshal(d)
		raw[k] = b
	}
	// 这个构建不认识的字段:改写文件时原样留着。
	raw[f.catalogKeys["base"]] = json.RawMessage(strings.Replace(string(raw[f.catalogKeys["base"]]), "{", `{"future_field":7,`, 1))
	data, _ := json.Marshal(raw)
	// 不放在配置目录里默认的那个位置:常驻进程的缓存路径是另外设的,要认设的那个。
	f.catalog = filepath.Join(f.dir, "elsewhere", "catalog.json")
	if err := os.MkdirAll(filepath.Dir(f.catalog), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(f.catalog, data, 0o600); err != nil {
		t.Fatal(err)
	}
	savedPath, savedResident := lastfmCatalogPath, residentLastfmCatalog.Swap(resident)
	lastfmCatalogPath = f.catalog
	t.Cleanup(func() {
		lastfmCatalogPath = savedPath
		residentLastfmCatalog.Store(savedResident)
	})
	f.resident = resident

	withArtistSourceAliases(t, artistSourceAliasTable{}, time.Time{})
	now := time.Now()
	refreshArtistSourceAliases(now)
	return f
}

// taught:各个读者这会儿从 artist 名下的歌的署名里学到了什么。
type taught struct {
	alias       string   // 本机学到的歌手别名(learnedSourceArtistAlias)
	corroborate []string // 专辑名回填的署名旁证(lyricResolvedArtists,第一首)
	merged      []string // 歌手榜归并的别名(artistAlternateNames)
	translated  bool     // 歌手榜显示名那条轨(artistNameIsTranslation)
	catalog     []string // Last.fm 编目匹配的那一路名字(enrichLyricsWinnerArtists,第一首)
}

func taughtBy(artist, firstTitle string) taught {
	names, _ := enrichLyricsWinnerArtists(artist, firstTitle)
	return taught{
		alias:       learnedSourceArtistAlias(artist, ""),
		corroborate: lyricResolvedArtists(artist, firstTitle, "Album"),
		merged:      artistAlternateNames(artist),
		translated:  artistNameIsTranslation(artist),
		catalog:     names,
	}
}

func (x taught) nothing() bool {
	return x.alias == "" && len(x.corroborate) == 0 && len(x.merged) == 0 && !x.translated && len(x.catalog) == 0
}

func (x taught) everything(credit string) bool {
	return x.alias == credit && slices.Equal(x.corroborate, []string{credit}) && slices.Equal(x.merged, []string{credit}) &&
		x.translated && slices.Equal(x.catalog, []string{credit})
}

func catalogFileKeys(t *testing.T, path string) map[string]json.RawMessage {
	t.Helper()
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var m map[string]json.RawMessage
	if err := json.Unmarshal(raw, &m); err != nil {
		t.Fatal(err)
	}
	return m
}

// withoutDecisions:条目去掉两槽判决之后的 JSON,拿来比「判决之外一个字段都没动」。
func withoutDecisions(t *testing.T, e enrichEntry) string {
	t.Helper()
	e.LyricsDecision, e.LyricsDecisionApplied = nil, nil
	b, err := json.Marshal(e)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// 移除一个自定义来源(勾不勾「同时清掉它取到的歌词」两条路):从它自报的署名学到的别名、专辑回填旁证、歌手榜归并、
// 编目那一路名字都没了,靠那一路名字判出来的编目结论作废;内置来源教的、跟它无关的编目结论原样。没勾时歌词、判决、
// 它报的别的元数据一个字段都不动。
func TestRemovingPluginSourceForgetsWhatItsCreditsTaught(t *testing.T) {
	for _, op := range []string{"forget_plugin_source", "purge_plugin_source"} {
		t.Run(op, func(t *testing.T) {
			f := setUpCreditForget(t)
			keepsLyrics := op == "forget_plugin_source"
			if got := taughtBy(forgetArtist, "Song One"); !got.everything(forgetCredit) {
				t.Fatalf("用例前提:它报的署名被各处学到了:%+v", got)
			}
			if got := taughtBy(controlArtist, "Song One"); !got.everything(controlCredit) {
				t.Fatalf("用例前提:内置来源报的署名同样被学到:%+v", got)
			}
			before := newEnrichMap(0)
			files := map[string]int{}
			for _, k := range append(append([]string{f.same}, f.songs...), f.controls...) {
				e, _ := cacheEntry(t, k)
				before.set(k, e)
				files[k] = len(lyricsFilesOwnedBy(k))
				if files[k] == 0 {
					t.Fatalf("用例前提:%q 导出了歌词文件", k)
				}
			}
			controlPre, _ := os.ReadFile(songSharePrePath(f.controls[0]))
			controlSidecar, _ := os.ReadFile(filepath.Join(decisionSidecarDir(), decisionSidecarName(f.controls[0])))
			gen := lastfmCatalogForgetGen.Load()

			res := purgeEdit(op, purgeSource)
			if !res.OK || res.Error != "" {
				t.Fatalf("%s:%+v", op, res)
			}
			if keepsLyrics && (res.Changed != 4 || res.Scrubbed != 0) {
				t.Errorf("changed 是去掉了署名的条目数(四条都是它赢的):%+v", res)
			}
			if !keepsLyrics && res.Changed != 4 {
				t.Errorf("changed 是清空了几首:%+v", res)
			}

			if got := taughtBy(forgetArtist, "Song One"); !got.nothing() {
				t.Errorf("它报的署名教的东西都没了:%+v", got)
			}
			if got := taughtBy(controlArtist, "Song One"); !got.everything(controlCredit) {
				t.Errorf("内置来源教的不动:%+v", got)
			}
			if lastfmCatalogForgetGen.Load() == gen {
				t.Error("作废编目结论要推进代数,挡住在飞的判定")
			}

			left := catalogFileKeys(t, f.catalog)
			for label, key := range f.catalogKeys {
				_, inFile := left[key]
				f.resident.mu.Lock()
				_, inMemory := f.resident.cache[key]
				f.resident.mu.Unlock()
				if want := label != "learned"; inFile != want || inMemory != want {
					t.Errorf("编目结论 %s:文件里 %v、常驻匹配器里 %v,应是 %v", label, inFile, inMemory, want)
				}
			}
			if !strings.Contains(string(left[f.catalogKeys["base"]]), `"future_field":7`) {
				t.Errorf("编目缓存里留下的条目原样写回:%s", left[f.catalogKeys["base"]])
			}

			for _, k := range f.controls {
				if e, _ := cacheEntry(t, k); withoutDecisions(t, e) != withoutDecisions(t, before.at(k)) || !sameDecision(e.LyricsDecision, before.at(k).LyricsDecision) {
					t.Errorf("内置来源的条目原样:%q", k)
				}
			}
			for path, want := range map[string][]byte{songSharePrePath(f.controls[0]): controlPre,
				filepath.Join(decisionSidecarDir(), decisionSidecarName(f.controls[0])): controlSidecar} {
				if got, _ := os.ReadFile(path); string(got) != string(want) {
					t.Errorf("跟它无关的 %s 一个字节都不动", filepath.Base(filepath.Dir(path)))
				}
			}
			saved, _ := os.ReadFile(enrichPath)
			if strings.Contains(string(saved), forgetCredit) || !strings.Contains(string(saved), controlCredit) {
				t.Error("当场存盘:缓存文件里没有它报的署名,内置来源报的还在")
			}
			if pre, _ := os.ReadFile(songSharePrePath(f.songs[0])); strings.Contains(string(pre), forgetCredit) {
				t.Errorf("同步留底里那份条目上它报的署名去掉:%s", pre)
			}

			for _, k := range append([]string{f.same}, f.songs...) {
				e, _ := cacheEntry(t, k)
				sidecar, _ := os.ReadFile(filepath.Join(decisionSidecarDir(), decisionSidecarName(k)))
				if !keepsLyrics {
					if !e.Lyrics.IsZero() || e.LyricsSource != "" || e.LyricsDecision != nil || len(lyricsFilesOwnedBy(k)) != 0 || len(sidecar) != 0 {
						t.Errorf("勾了清歌词:条目清空、歌词文件和旁路文件挪走:%q %+v", k, e)
					}
					continue
				}
				if withoutDecisions(t, e) != withoutDecisions(t, before.at(k)) {
					t.Errorf("没勾清歌词:歌词、来源、语种、词曲作者、来源页地址等判决之外的字段一个都不动:%q", k)
				}
				if len(lyricsFilesOwnedBy(k)) != files[k] {
					t.Errorf("没勾清歌词:歌词文件留着:%q", k)
				}
				d, was := e.LyricsDecision, before.at(k).LyricsDecision
				if d == nil || e.LyricsDecisionApplied != d || d.WinnerArtist != "" || decisionWinnerArtist(d) != "" {
					t.Fatalf("判决槽留着(两槽仍是同一个对象),署名去掉:%q %+v", k, d)
				}
				restored := *d
				restored.WinnerArtist = was.WinnerArtist
				if a, _ := json.Marshal(restored); string(a) != string(mustJSON(was)) {
					t.Errorf("判决里署名之外的字段(胜者、时刻、歌曲版时长…)不动:%q %s", k, a)
				}
				rec := readDecisionSidecar(filepath.Join(decisionSidecarDir(), decisionSidecarName(k)))
				if rec == nil || rec.Latest == nil || len(rec.Latest.Candidates) != 3 || len(rec.Latest.QueriesTried) != 1 {
					t.Fatalf("判决旁路文件留着、候选和查询一条不少:%q %s", k, sidecar)
				}
				for i, c := range rec.Latest.Candidates {
					fromIt := c.Source == purgeSource
					if (c.Artist == "") != fromIt {
						t.Errorf("旁路文件里只有它那几条候选的 artist 清空:%q 第 %d 条 %+v", k, i, c)
					}
				}
				if c := rec.Latest.Candidates[1]; c.Title != "Reported Title" || c.Album != "Reported Album" || c.SourceReportedDurationSecs != 201 || c.Score != 900 {
					t.Errorf("它那条候选报的歌名、专辑、曲长、分数留着:%+v", c)
				}
			}
			if entries, _ := os.ReadDir(f.trash); keepsLyrics && len(entries) != 0 {
				t.Errorf("没勾清歌词:废纸篓里不该有东西:%v", entries)
			}

			// 再来一次:没有东西可做,文件不重写。
			cacheAt, _ := os.Stat(enrichPath)
			catalogAt, _ := os.Stat(f.catalog)
			tabBefore := artistAlternateNames(controlArtist)
			gen = lastfmCatalogForgetGen.Load()
			if res := purgeEdit(op, purgeSource); !res.OK || res.Changed != 0 {
				t.Errorf("第二次没有东西可做:%+v", res)
			}
			cacheAgain, _ := os.Stat(enrichPath)
			catalogAgain, _ := os.Stat(f.catalog)
			if !cacheAgain.ModTime().Equal(cacheAt.ModTime()) || !catalogAgain.ModTime().Equal(catalogAt.ModTime()) {
				t.Error("没有东西可做时不重写缓存文件和编目缓存")
			}
			if lastfmCatalogForgetGen.Load() != gen || !slices.Equal(artistAlternateNames(controlArtist), tabBefore) {
				t.Error("没有它报的署名可清时不碰编目结论和歌手榜别名表")
			}
		})
	}
}

// 本机学到的歌手别名每次现算:它报的署名去掉之后,拿这个歌手名下别的歌去搜时不再带上那个别名;去掉之前带着。
func TestLearnedArtistAliasGoesWithTheForgottenCredit(t *testing.T) {
	f := setUpCreditForget(t)
	unresolved := enrichKey(forgetArtist, "Song Not Found", "Album")
	if got := learnedSourceArtistAlias(forgetArtist, unresolved); got != forgetCredit {
		t.Fatalf("用例前提:别的歌学得到 %q,得到 %q", forgetCredit, got)
	}
	if res := purgeEdit("forget_plugin_source", purgeSource); !res.OK {
		t.Fatalf("%+v", res)
	}
	if got := learnedSourceArtistAlias(forgetArtist, unresolved); got != "" {
		t.Errorf("署名去掉之后学不到别名:%q", got)
	}
	if got := learnedSourceArtistAlias(controlArtist, ""); got != controlCredit {
		t.Errorf("内置来源教的别名还在:%q", got)
	}
	if e, _ := cacheEntry(t, f.songs[0]); !e.Lyrics.EqualString(purgeLRC) || e.LyricsSource != purgeSource {
		t.Errorf("歌词留着:%+v", e)
	}
}

// 专辑名回填和封面选源的署名旁证每次现读这首歌自己的判决:它报的署名去掉之后旁证里没有它,条目核实过的官方歌手名还在。
func TestAlbumHintCorroborationGoesWithTheForgottenCredit(t *testing.T) {
	f := setUpCreditForget(t)
	enrichMu.Lock()
	e := enrichCache.at(f.songs[0])
	e.CanonicalArtist = "官方写法"
	enrichCache.set(f.songs[0], e)
	enrichMu.Unlock()
	if got := lyricResolvedArtists(forgetArtist, "Song One", "Album"); !slices.Equal(got, []string{"官方写法", forgetCredit}) {
		t.Fatalf("用例前提:旁证里有它报的署名:%v", got)
	}
	if got := coverAlbumCorroboration(forgetArtist, "Song One", "Album", "", nil); !slices.Equal(got, []string{"官方写法", forgetCredit}) {
		t.Fatalf("用例前提:封面选源的旁证同一份:%v", got)
	}
	if res := purgeEdit("forget_plugin_source", purgeSource); !res.OK {
		t.Fatalf("%+v", res)
	}
	if got := lyricResolvedArtists(forgetArtist, "Song One", "Album"); !slices.Equal(got, []string{"官方写法"}) {
		t.Errorf("旁证里只剩核实过的官方歌手名:%v", got)
	}
	if got := coverAlbumCorroboration(forgetArtist, "Song One", "Album", "", nil); !slices.Equal(got, []string{"官方写法"}) {
		t.Errorf("封面选源的旁证同样:%v", got)
	}
	if got := lyricResolvedArtists(controlArtist, "Song One", "Album"); !slices.Equal(got, []string{controlCredit}) {
		t.Errorf("内置来源报的署名照旧当旁证:%v", got)
	}
}

// 一槽判决去掉署名:只动胜者是它的;winner_artist 和候选里它那几条的 artist 一起清(拆出候选明细那一步会拿候选的
// artist 把 winner_artist 补回来);原对象不改;已经清过的、别的来源赢的、名字以它开头的另一个来源赢的原样返回。
func TestForgetWinnerCreditClearsBothPlacesTheCreditLives(t *testing.T) {
	d := wonBy(purgeSource, forgetCredit, 1)
	d.WinnerArtist = forgetCredit
	original := string(mustJSON(d))
	got, changed := forgetWinnerCredit(d, purgeSource)
	if !changed || got == d || string(mustJSON(d)) != original {
		t.Fatalf("有改动时返回新拷贝、原对象不动:%v", changed)
	}
	if got.WinnerArtist != "" || got.Candidates[0].Artist != "Lrclib Credit" || got.Candidates[1].Artist != "" || got.Candidates[2].Artist != "" {
		t.Errorf("winner_artist 和它那几条候选的 artist 清空,别家候选不动:%+v", got)
	}
	if decisionWinnerArtist(got) != "" || decisionWinnerArtist(stripDecision(got)) != "" {
		t.Error("清完之后署名取不到,拆出候选明细时也补不回来")
	}
	if c := got.Candidates[1]; c.Title != "Reported Title" || c.Album != "Reported Album" || c.SourceReportedDurationSecs != 201 {
		t.Errorf("候选报的别的字段留着:%+v", c)
	}
	if decisionSongDurationSecs(got) != 201 || lyricsDecisionWinnerTitle(got) != "Reported Title" {
		t.Error("歌曲版时长、冠军报的歌名照旧取得到")
	}
	if again, changed := forgetWinnerCredit(got, purgeSource); changed || again != got {
		t.Error("已经清过的原样返回")
	}

	// 只有 winner_artist(候选明细已经拆走)、只有候选里有(老记录没有 winner_artist 字段),各算有改动。
	slim := &lyricsDecision{Winner: purgeSource, WinnerArtist: forgetCredit, DetailsExternal: true}
	if got, changed := forgetWinnerCredit(slim, purgeSource); !changed || got.WinnerArtist != "" || !got.DetailsExternal {
		t.Errorf("只有 winner_artist:%+v %v", got, changed)
	}
	legacy := wonBy(purgeSource, forgetCredit, 1)
	if got, changed := forgetWinnerCredit(legacy, purgeSource); !changed || decisionWinnerArtist(got) != "" {
		t.Errorf("只有候选里有:%+v %v", got, changed)
	}

	for name, other := range map[string]*lyricsDecision{
		"别的来源赢的、它只是候选": {Winner: "lrclib", WinnerArtist: "Lrclib Credit", Candidates: wonBy(purgeSource, forgetCredit, 1).Candidates},
		"名字以它开头的另一个来源": wonBy(purgeSibling, forgetCredit, 1),
		"没有胜者":         {Candidates: wonBy(purgeSource, forgetCredit, 1).Candidates},
	} {
		if got, changed := forgetWinnerCredit(other, purgeSource); changed || got != other {
			t.Errorf("%s:不动", name)
		}
	}
	if got, changed := forgetWinnerCredit(nil, purgeSource); changed || got != nil {
		t.Error("没有判决")
	}
}

// 条目的两槽:共用一个对象的改完仍然共用;各是各的分别清;只有一槽是它赢的只动那一槽。
func TestForgetEntryWinnerCreditKeepsTheTwoSlotsInStep(t *testing.T) {
	shared := wonBy(purgeSource, forgetCredit, 1)
	e := enrichEntry{LyricsDecision: shared, LyricsDecisionApplied: shared}
	if !forgetEntryWinnerCredit(&e, purgeSource) || e.LyricsDecision == shared || e.LyricsDecisionApplied != e.LyricsDecision {
		t.Fatalf("共用一个对象的改完仍然共用:%p %p", e.LyricsDecision, e.LyricsDecisionApplied)
	}
	latest, applied := wonBy("lrclib", "Lrclib Credit", 2), wonBy(purgeSource, forgetCredit, 1)
	e = enrichEntry{LyricsDecision: latest, LyricsDecisionApplied: applied}
	if !forgetEntryWinnerCredit(&e, purgeSource) || e.LyricsDecision != latest || decisionWinnerArtist(e.LyricsDecisionApplied) != "" ||
		decisionWinnerArtist(e.LyricsDecision) != "Lrclib Credit" {
		t.Errorf("只有已采纳那一槽是它赢的:只动那一槽")
	}
	latest, applied = wonBy(purgeSource, forgetCredit, 2), wonBy("lrclib", "Lrclib Credit", 1)
	e = enrichEntry{LyricsDecision: latest, LyricsDecisionApplied: applied}
	if !forgetEntryWinnerCredit(&e, purgeSource) || e.LyricsDecisionApplied != applied || decisionWinnerArtist(e.LyricsDecision) != "" {
		t.Errorf("只有最近一轮那一槽是它赢的:只动那一槽")
	}
	latest, applied = wonBy(purgeSource, forgetCredit, 2), wonBy(purgeSource, forgetCredit+" 2", 1)
	e = enrichEntry{LyricsDecision: latest, LyricsDecisionApplied: applied}
	if !forgetEntryWinnerCredit(&e, purgeSource) || decisionWinnerArtist(e.LyricsDecision) != "" || decisionWinnerArtist(e.LyricsDecisionApplied) != "" ||
		e.LyricsDecision == e.LyricsDecisionApplied {
		t.Errorf("两槽各是各的:都清,仍是两个对象")
	}
	e = enrichEntry{LyricsDecision: wonBy("lrclib", "Lrclib Credit", 1)}
	if forgetEntryWinnerCredit(&e, purgeSource) || forgetEntryWinnerCredit(&enrichEntry{}, purgeSource) {
		t.Error("没有它赢的判决:不算改动")
	}
}

// 判决旁路文件:胜者是它的明细里它那几条候选的 artist 清空,两份明细各看各的;别的来源赢的明细里它的候选不动。
func TestForgetSidecarWinnerCredit(t *testing.T) {
	won := func(source string) *decisionDetails { return detailsOf(wonBy(source, forgetCredit, 1)) }
	rec := decisionSidecar{Key: "k", Latest: won("lrclib"), Applied: won(purgeSource)}
	rec.Latest.Candidates = append(rec.Latest.Candidates, lyricsDecisionCandidate{Source: purgeSource, Artist: forgetCredit})
	appliedBefore := rec.Applied
	if !forgetSidecarWinnerCredit(&rec, purgeSource) {
		t.Fatal("有它赢的明细:算改动")
	}
	if rec.Applied == appliedBefore || appliedBefore.Candidates[1].Artist != forgetCredit {
		t.Error("改的是新拷贝,原对象不动")
	}
	if rec.Applied.Candidates[1].Artist != "" || rec.Applied.Candidates[2].Artist != "" || rec.Applied.Candidates[0].Artist != "Lrclib Credit" ||
		rec.Applied.Winner != purgeSource || len(rec.Applied.QueriesTried) != 1 {
		t.Errorf("它赢的那份明细:只清它那几条候选的 artist:%+v", rec.Applied)
	}
	if last := rec.Latest.Candidates[len(rec.Latest.Candidates)-1]; last.Artist != forgetCredit {
		t.Errorf("别的来源赢的明细里它的候选不动:%+v", last)
	}
	if forgetSidecarWinnerCredit(&rec, purgeSource) {
		t.Error("清过一遍之后不再算改动")
	}
	same := decisionSidecar{Key: "k", Latest: won(purgeSource), AppliedSame: true}
	if !forgetSidecarWinnerCredit(&same, purgeSource) || !same.AppliedSame || same.Applied != nil || same.Latest.Candidates[1].Artist != "" {
		t.Errorf("两份明细相同时只存一份:%+v", same)
	}
	sibling := decisionSidecar{Key: "k", Latest: won(purgeSibling)}
	if forgetSidecarWinnerCredit(&sibling, purgeSource) || forgetSidecarWinnerCredit(&decisionSidecar{Key: "k"}, purgeSource) {
		t.Error("名字以它开头的另一个来源、空文件:不动")
	}
}

// 还没存过盘的条目(判决还带着候选明细、没有 winner_artist 字段):去掉署名之后存盘,拆出候选明细那一步不会把署名补回来。
func TestForgetPluginSourceCoversDecisionsNotSplitYet(t *testing.T) {
	key := enrichKey(forgetArtist, "Fresh Song", "Album")
	setUpPluginSourcePurge(t, enrichMapOf(map[string]enrichEntry{key: lyricsFrom(purgeSource, forgetCredit, 1)}))
	withArtistSourceAliases(t, artistSourceAliasTable{}, time.Time{})
	if res := purgeEdit("forget_plugin_source", purgeSource); !res.OK || res.Changed != 1 {
		t.Fatalf("%+v", res)
	}
	e, _ := cacheEntry(t, key)
	if d := e.LyricsDecision; d == nil || d.Winner != purgeSource || d.WinnerArtist != "" || len(d.Candidates) != 0 || !d.DetailsExternal {
		t.Fatalf("存盘时候选明细照常拆走,署名没有补回来:%+v", d)
	}
	saved, _ := os.ReadFile(enrichPath)
	sidecar, _ := os.ReadFile(filepath.Join(decisionSidecarDir(), decisionSidecarName(key)))
	if strings.Contains(string(saved), forgetCredit) || strings.Contains(string(sidecar), forgetCredit) || !strings.Contains(string(sidecar), "Lrclib Credit") {
		t.Errorf("缓存文件和刚写出的旁路文件里都没有它报的署名,别家候选的署名在:%s", sidecar)
	}
	if got := learnedSourceArtistAlias(forgetArtist, ""); got != "" {
		t.Errorf("学不到别名:%q", got)
	}
}

// forget_plugin_source 只收插件来源名,别的一律拒绝、什么都不动。
func TestForgetPluginSourceRefusesOtherSourceNames(t *testing.T) {
	key := enrichKey(controlArtist, "Song One", "Album")
	setUpPluginSourcePurge(t, enrichMapOf(map[string]enrichEntry{key: lyricsFrom("kugou", controlCredit, 1)}))
	enrichMu.Lock()
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	cacheBefore, _ := os.ReadFile(enrichPath)
	seq, gen := enrichStampNow(), lastfmCatalogForgetGen.Load()
	for _, source := range []string{"kugou", "qq", "lrclib", retiredLyricSources[0], lyricsPriorityPlayerLocal, "", "plugin:", "plugin:Kugou"} {
		res := purgeEdit("forget_plugin_source", source)
		if res.OK || res.ErrorCode != enrichEditErrNotPluginSource || res.Error == "" || res.Changed != 0 {
			t.Errorf("%q:%+v", source, res)
		}
	}
	if e, _ := cacheEntry(t, key); decisionWinnerArtist(e.LyricsDecision) != controlCredit {
		t.Errorf("被拒绝的请求不该动缓存:%+v", e.LyricsDecision)
	}
	if after, _ := os.ReadFile(enrichPath); string(after) != string(cacheBefore) {
		t.Error("被拒绝的请求不该重写缓存文件")
	}
	if enrichStampNow() != seq || lastfmCatalogForgetGen.Load() != gen {
		t.Error("被拒绝的请求不该让在飞的解析、在飞的编目判定作废")
	}
}

// 去掉署名的那一刻在飞的解析整批作废:它开跑时这个来源可能还登记着,落盘会带着它报的署名。之后开跑的照常落盘。
func TestForgetPluginSourceDropsRoundsThatStartedBeforeIt(t *testing.T) {
	inFlight, later := enrichKey(forgetArtist, "In Flight", "Album"), enrichKey(forgetArtist, "Later", "Album")
	setUpPluginSourcePurge(t, newEnrichMap(0))
	withArtistSourceAliases(t, artistSourceAliasTable{}, time.Time{})
	stamp := enrichStampNow()
	if res := purgeEdit("forget_plugin_source", purgeSource); !res.OK || res.Changed != 0 {
		t.Fatalf("%+v", res)
	}
	commitEnrichEntrySince(inFlight, lyricsFrom(purgeSource, forgetCredit, 1), stamp)
	if _, ok := cacheEntry(t, inFlight); ok {
		t.Error("去掉署名之前开跑的那一轮不该落盘")
	}
	commitEnrichEntrySince(later, lyricsFrom("kugou", controlCredit, 2), enrichStampNow())
	if e, ok := cacheEntry(t, later); !ok || e.LyricsSource != "kugou" {
		t.Errorf("之后开跑的一轮照常落盘:%+v %v", e, ok)
	}
}

// 改到的条目上还在飞的解析当场取消,没改到的不动。
func TestForgetPluginSourceCancelsRoundsOnTheEntriesItTouched(t *testing.T) {
	f := setUpCreditForget(t)
	var cancelled []string
	enrichMu.Lock()
	savedCancels := enrichCancelFuncs
	enrichCancelFuncs = map[string]context.CancelFunc{}
	for _, k := range []string{f.songs[0], f.controls[0]} {
		enrichCancelFuncs[k] = func() { cancelled = append(cancelled, k) }
	}
	enrichMu.Unlock()
	t.Cleanup(func() {
		enrichMu.Lock()
		enrichCancelFuncs = savedCancels
		enrichMu.Unlock()
	})
	if res := purgeEdit("forget_plugin_source", purgeSource); !res.OK {
		t.Fatalf("%+v", res)
	}
	if !slices.Equal(cancelled, []string{f.songs[0]}) {
		t.Errorf("只取消改到的条目上的:%v", cancelled)
	}
}

// 来源还装着开着时拒绝;停用(开关关掉、没移除)引擎撤掉登记,但什么都不清,再打开照常;停用之后移除才清;重新装回同一个
// 来源,新解析的歌的署名照常被学,去掉过的那些不会自己回来。
func TestForgetPluginSourceOnlyOnRemovalNotOnSwitchingOff(t *testing.T) {
	const id = "com.example.lyrics"
	f := setUpCreditForget(t)
	synctest.Test(t, func(t *testing.T) {
		// 这里面排上的延后落盘计时器要在气泡里停掉:留到气泡外,后面的测试一停它整个测试进程就崩。
		defer stopEnrichSaveTimers()
		mp := newManagedPlugins(t, sourceScript{})
		pluginFixture{id: id}.install(t, mp.root, "")
		mp.switchOn(id)
		mp.manager.reconcile()
		residentLyricPlugins.Store(mp.manager)
		defer residentLyricPlugins.Store(nil)
		if got := registeredPlugins(); !slices.Equal(got, []string{purgeSource}) {
			t.Fatalf("用例前提:来源登记着 %v", got)
		}
		seq := enrichStampNow()
		res := purgeEdit("forget_plugin_source", purgeSource)
		if res.OK || res.ErrorCode != enrichEditErrSourceActive || res.Changed != 0 {
			t.Fatalf("还装着开着时拒绝:%+v", res)
		}
		if got := taughtBy(forgetArtist, "Song One"); !got.everything(forgetCredit) || enrichStampNow() != seq {
			t.Fatalf("拒绝时什么都不动:%+v", got)
		}

		// 停用:开关关掉,目录还在。引擎对账撤掉登记,学到的东西原样。
		mp.switchOn()
		mp.manager.reconcile()
		rebuildArtistSourceAliases(time.Now())
		if got := registeredPlugins(); len(got) != 0 {
			t.Fatalf("停用之后登记撤掉:%v", got)
		}
		if got := taughtBy(forgetArtist, "Song One"); !got.everything(forgetCredit) {
			t.Errorf("停用不清:%+v", got)
		}
		if _, ok := catalogFileKeys(t, f.catalog)[f.catalogKeys["learned"]]; !ok {
			t.Error("停用不清:编目结论还在")
		}
		mp.switchOn(id)
		mp.manager.reconcile()
		if got := taughtBy(forgetArtist, "Song One"); !got.everything(forgetCredit) || !slices.Equal(registeredPlugins(), []string{purgeSource}) {
			t.Errorf("再打开:照常:%+v", got)
		}

		// 移除:App 关掉开关、删掉目录,马上发请求,引擎还没对账。
		mp.switchOn()
		if err := os.RemoveAll(filepath.Join(mp.root, id)); err != nil {
			t.Fatal(err)
		}
		if res := purgeEdit("forget_plugin_source", purgeSource); !res.OK || res.Changed != 4 {
			t.Fatalf("移除之后马上去掉署名(引擎自己先对一遍、撤掉登记):%+v", res)
		}
		if got := taughtBy(forgetArtist, "Song One"); !got.nothing() || len(registeredPlugins()) != 0 {
			t.Errorf("移除之后它教的都没了:%+v", got)
		}
		if e, _ := cacheEntry(t, f.songs[0]); !e.Lyrics.EqualString(purgeLRC) || e.LyricsSource != purgeSource {
			t.Errorf("歌词留着:%+v", e)
		}

		// 重新装回同一个来源。
		pluginFixture{id: id}.install(t, mp.root, "")
		mp.switchOn(id)
		mp.manager.reconcile()
		if got := registeredPlugins(); !slices.Equal(got, []string{purgeSource}) {
			t.Fatalf("装回之后重新登记:%v", got)
		}
		if got := taughtBy(forgetArtist, "Song One"); !got.nothing() {
			t.Errorf("去掉过的署名不会因为装回来自己回来:%+v", got)
		}
		fresh := enrichKey(forgetArtist, "Song After Reinstall", "Album")
		commitEnrichEntrySince(fresh, lyricsFrom(purgeSource, forgetCredit, 300), enrichStampNow())
		if got := learnedSourceArtistAlias(forgetArtist, ""); got != forgetCredit {
			t.Errorf("装回之后新解析的歌的署名照常被学:%q", got)
		}
		if names, _ := enrichLyricsWinnerArtists(forgetArtist, "Song After Reinstall"); !slices.Equal(names, []string{forgetCredit}) {
			t.Errorf("装回之后编目那一路名字照常:%v", names)
		}
		if res := purgeEdit("forget_plugin_source", purgeSource); res.OK || res.ErrorCode != enrichEditErrSourceActive {
			t.Errorf("装回之后又是登记着的,拒绝:%+v", res)
		}
	})
}

// 判决旁路文件、同步留底里提到了它(名字以它开头的另一个来源、别的来源赢的判决里它的候选)却没有要改的:两条路都
// 一个字节不动,不照自己的写法重写一遍。
func TestRemovingPluginSourceLeavesFilesWithNothingToChangeAlone(t *testing.T) {
	for _, op := range []string{"forget_plugin_source", "purge_plugin_source"} {
		t.Run(op, func(t *testing.T) {
			siblingKey := enrichKey(forgetArtist, "Sibling Song", "Album")
			setUpPluginSourcePurge(t, enrichMapOf(map[string]enrichEntry{siblingKey: {Lyrics: bt(purgeLRC), LyricsSource: purgeSibling, TS: 1}}))
			withArtistSourceAliases(t, artistSourceAliasTable{}, time.Time{})
			for _, dir := range []string{decisionSidecarDir(), songSharePreDir()} {
				if err := os.MkdirAll(dir, 0o700); err != nil {
					t.Fatal(err)
				}
			}
			// 手写的排版和这个构建不认识的字段:照自己的写法重写一遍就对不上了。
			sidecar := `{ "key": ` + string(mustJSON(siblingKey)) + `, "future": 1,
  "latest": {"path":"first","decided_at":1,"scoring_version":1,"winner":"` + purgeSibling + `","candidates":[{"source":"` + purgeSibling + `","score":9,"artist":"Sibling Credit"}]} }`
			entry := `{ "lyrics_source": "` + purgeSibling + `", "lyrics_decision": {"path":"first","decided_at":1,"scoring_version":1,"winner":"` + purgeSibling + `","applied":true,"winner_artist":"Sibling Credit"}, "lyrics_decision_applied_same": true }`
			pre := `{ "key": ` + string(mustJSON(siblingKey)) + `, "saved_at": 1,   "entry": ` + entry + ` }`
			files := map[string]string{
				filepath.Join(decisionSidecarDir(), decisionSidecarName(siblingKey)): sidecar,
				songSharePrePath(siblingKey):                                         pre,
			}
			for path, body := range files {
				if !strings.Contains(body, purgeSource) {
					t.Fatal("用例前提:文件内容里有它的名字(另一个来源的名字以它开头)")
				}
				if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
					t.Fatal(err)
				}
			}
			if rec := readDecisionSidecar(filepath.Join(decisionSidecarDir(), decisionSidecarName(siblingKey))); rec == nil || rec.Latest == nil || rec.Latest.Winner != purgeSibling {
				t.Fatalf("用例前提:旁路文件解得开:%+v", rec)
			}
			var parsed songSharePre
			var parsedEntry enrichEntry
			if json.Unmarshal([]byte(pre), &parsed) != nil || json.Unmarshal(parsed.Entry, &parsedEntry) != nil || parsedEntry.LyricsSource != purgeSibling {
				t.Fatalf("用例前提:同步留底解得开:%+v", parsedEntry)
			}
			if res := purgeEdit(op, purgeSource); !res.OK || res.Changed != 0 {
				t.Fatalf("%+v", res)
			}
			for path, body := range files {
				if got, _ := os.ReadFile(path); string(got) != body {
					t.Errorf("%s 没有要改的,一个字节不动:%s", filepath.Base(filepath.Dir(path)), got)
				}
			}
		})
	}
}

// 走请求目录的那条路:结果文件里有 ok、changed;被拒绝的带 error_code。
func TestForgetPluginSourceThroughTheRequestDirectory(t *testing.T) {
	f := setUpCreditForget(t)
	enrichEditDir = t.TempDir()
	for name, body := range map[string]string{
		"0001-builtin.json": `{"id":"0001-builtin","op":"forget_plugin_source","source":"kugou"}`,
		"0002-forget.json":  `{"id":"0002-forget","op":"forget_plugin_source","source":"` + purgeSource + `"}`,
	} {
		if err := os.WriteFile(filepath.Join(enrichEditDir, name), []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	processEnrichEditRequests()
	read := func(id string) enrichEditResult {
		raw, err := os.ReadFile(filepath.Join(enrichEditDir, id+".result.json"))
		if err != nil {
			t.Fatalf("%s 没有结果文件:%v", id, err)
		}
		var res enrichEditResult
		if err := json.Unmarshal(raw, &res); err != nil {
			t.Fatal(err)
		}
		return res
	}
	if res := read("0001-builtin"); res.OK || res.ErrorCode != enrichEditErrNotPluginSource {
		t.Errorf("内置来源名被拒绝:%+v", res)
	}
	if res := read("0002-forget"); !res.OK || res.Changed != 4 {
		t.Errorf("去掉署名:%+v", res)
	}
	if got := taughtBy(forgetArtist, "Song One"); !got.nothing() {
		t.Errorf("它教的都没了:%+v", got)
	}
	if e, _ := cacheEntry(t, f.songs[0]); !e.Lyrics.EqualString(purgeLRC) {
		t.Errorf("歌词留着:%+v", e)
	}
}

// 哪些编目结论算「可能靠它报的署名判出来的」:改写成别的条目、走过按名字的扩展搜索、判定时问到的条目在名单里、
// 署名给了本地写法以外的名字,四样都占才算。
func TestCatalogMatchLearnedFrom(t *testing.T) {
	credits := map[string][]string{
		legacyOfEnrichKey(enrichKey(forgetArtist, "Song One", "Album")):       {forgetCredit},
		legacyOfEnrichKey(enrichKey(sameArtist, "Song Four", "Album")):        {"plain name", "PLAIN NAME"},
		legacyOfEnrichKey(enrichKey("Paren Artist", "Song Five", "Album")):    {"Paren Artist (括号里的名字)"},
		legacyOfEnrichKey(enrichKey("Video Performer", "Video Song", "")):     {"影片歌手"},
		legacyOfEnrichKey(enrichKey("Same Performer", "Video Two", "")):       {"Same Performer"},
		legacyOfEnrichKey(enrichKey("Two Credits", "Song Six", "Album")):      {"Two Credits", "第二个署名"},
		legacyOfEnrichKey(enrichKey(forgetArtist, "Song One", "Other Album")): {forgetCredit},
	}
	stale := catalogMatchLearnedFrom(credits)
	match := func(via string) lastfmCatalogDecision { return lastfmCatalogDecision{Verdict: verdictMatch, Via: via} }
	for _, via := range []string{"name", "top", "search", "name+fallback", "base+fallback", "video+name", "video+search+fallback"} {
		if !stale(forgetArtist+"\nSong One", match(via)) {
			t.Errorf("via %q 走过按名字的扩展搜索:算", via)
		}
	}
	for _, via := range []string{"", "tail", "video", "video+tail", "base", "named", "search-ish"} {
		if stale(forgetArtist+"\nSong One", match(via)) {
			t.Errorf("via %q 没走按名字的扩展搜索:不算", via)
		}
	}
	for _, verdict := range []catalogVerdict{verdictKeep, verdictDefer, ""} {
		if stale(forgetArtist+"\nSong One", lastfmCatalogDecision{Verdict: verdict, Via: "name"}) {
			t.Errorf("%q 不是改写成别的条目的结论:不算", verdict)
		}
	}
	cases := map[string]bool{
		forgetArtist + "\nSong One":     true,
		forgetArtist + "\nSong 1":       false,
		forgetArtist + "\nSong One Two": false, // 歌名只是以它开头
		forgetArtist + "\nSong Two":     false, // 这首歌不在名单里
		forgetArtist + "的朋友\nSong One":  false, // 另一个歌手
		forgetArtist:                    false, // 不是「歌手\n曲名」
		sameArtist + "\nSong Four":      false, // 署名跟本地写法只差大小写
		"Paren Artist\nSong Five":       true,  // 括号里那个名字是新的
		"Two Credits\nSong Six":         true,  // 两条署名里有一条是新的
		"Uploader\nVideo Performer - Video Song (Official Music Video)": true, // MV 标题按拆出来的演唱者和歌名问
		"Uploader\nSomeone Else - Video Song (Official Music Video)":    false,
		// 署名跟拆出来的演唱者写法一样(跟上传者不一样):没给新名字。
		"Uploader\nSame Performer - Video Two (Official Music Video)": false,
	}
	for key, want := range cases {
		if got := stale(key, match("name")); got != want {
			t.Errorf("键 %q:%v,应是 %v", key, got, want)
		}
	}
	if v := parseVideoTitle("Uploader", "Video Performer - Video Song (Official Music Video)"); v.Kind != videoTitleMusicVideo || v.Artist != "Video Performer" || v.Song != "Video Song" {
		t.Fatalf("用例前提:那个键是 MV 标题:%+v", v)
	}
	if catalogMatchLearnedFrom(nil)(forgetArtist+"\nSong One", match("name")) {
		t.Error("名单是空的:都不算")
	}
	// 歌手名只是以这个歌手名结尾的另一个人:按前缀对,不按包含对。
	longer := catalogMatchLearnedFrom(map[string][]string{legacyOfEnrichKey(enrichKey("大"+forgetArtist, "Song One", "Album")): {forgetCredit}})
	if longer(forgetArtist+"\nSong One", match("name")) || !longer("大"+forgetArtist+"\nSong One", match("name")) {
		t.Error("名单里是「大示例歌手」的歌:只有它自己的编目键对得上")
	}
	// 编目键里的曲名带译名括号:按缓存 key 的旧规则归一之后再对(enrichLyricsWinnerArtists 就是这么找的)。
	if bracketed := forgetArtist + "\nSong One（Translated Name）"; normEnrichTitle("Song One（Translated Name）") != "Song One" || !stale(bracketed, match("name")) {
		t.Errorf("曲名带译名括号的编目键对得上不带括号的条目:%q", normEnrichTitle("Song One（Translated Name）"))
	}
}

// 哪些条目算「它报过署名」:两槽里任一槽是它赢的、署名非空的;键按旧规则的 key(编目那一路按它找「同歌手同曲名」)。
func TestPluginSourceCreditsLocked(t *testing.T) {
	applied := enrichKey(forgetArtist, "Applied Only", "Album")
	latest := enrichKey(forgetArtist, "Latest Only", "Album")
	bracket := enrichKey(forgetArtist, "Song Two（Translated Name）", "Album")
	blank := enrichKey(forgetArtist, "No Credit", "Album")
	other := enrichKey(forgetArtist, "Other Source", "Album")
	setUpPluginSourcePurge(t, enrichMapOf(map[string]enrichEntry{
		applied: {LyricsDecision: wonBy("lrclib", "Lrclib Credit", 2), LyricsDecisionApplied: wonBy(purgeSource, "Applied Credit", 1)},
		latest:  {LyricsDecision: wonBy(purgeSource, "Latest Credit", 1)},
		bracket: {LyricsDecision: wonBy(purgeSource, forgetCredit, 1)},
		blank:   {LyricsDecision: &lyricsDecision{Winner: purgeSource}},
		other:   {LyricsDecision: wonBy(purgeSibling, forgetCredit, 1), LyricsDecisionApplied: wonBy("kugou", forgetCredit, 1)},
	}))
	if legacyOfEnrichKey(bracket) == bracket || !strings.HasPrefix(legacyOfEnrichKey(bracket), lyricsIdentityKeyPrefix(forgetArtist, "Song Two")) {
		t.Fatalf("用例前提:带译名括号的歌名按旧规则是另一个 key:%q", legacyOfEnrichKey(bracket))
	}
	enrichMu.Lock()
	got := pluginSourceCreditsLocked(purgeSource)
	enrichMu.Unlock()
	want := map[string][]string{
		legacyOfEnrichKey(applied): {"Applied Credit"},
		legacyOfEnrichKey(latest):  {"Latest Credit"},
		legacyOfEnrichKey(bracket): {forgetCredit},
	}
	if len(got) != len(want) {
		t.Fatalf("只收它赢的、署名非空的:%v", got)
	}
	for k, names := range want {
		if !slices.Equal(got[k], names) {
			t.Errorf("%q:%v,应是 %v", k, got[k], names)
		}
	}
	if !catalogMatchLearnedFrom(got)(forgetArtist+"\nSong Two", lastfmCatalogDecision{Verdict: verdictMatch, Via: "name"}) {
		t.Error("编目键是不带译名括号的写法,对得上带括号的那条")
	}
}

// 编目缓存文件的路径不是绝对路径(拿不到配置目录)时不碰文件。
func TestDropLastfmCatalogFileKeysNeedsAnAbsolutePath(t *testing.T) {
	t.Chdir(t.TempDir())
	const name, body = "catalog.json", `{"A\nB":{"verdict":"match","artist":"X","ts":1,"v":2}}`
	if err := os.WriteFile(name, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	all := func(string, lastfmCatalogDecision) bool { return true }
	if keys := dropLastfmCatalogFileKeys(name, all); len(keys) != 0 {
		t.Errorf("相对路径不动:%v", keys)
	}
	if raw, _ := os.ReadFile(name); string(raw) != body {
		t.Errorf("文件原样:%s", raw)
	}
	abs, _ := filepath.Abs(name)
	if keys := dropLastfmCatalogFileKeys(abs, all); !slices.Equal(keys, []string{"A\nB"}) {
		t.Errorf("绝对路径照删:%v", keys)
	}
}

// 署名拿去编目里查的名字:括号写法拆成两个、不查整串;双语写法整串加两半;跟 extNames 用的是同一份拆法。
func TestLyricCreditCatalogNames(t *testing.T) {
	for credit, want := range map[string][]string{
		"Example Singer":    {"Example Singer"},
		"BTS(防弹少年团)":        {"BTS", "防弹少年团"},
		"防弹少年团 BTS":         {"防弹少年团 BTS", "防弹少年团", "BTS"},
		"Example（Singer B）": {"Example", "Singer B"},
	} {
		got := lyricCreditCatalogNames(credit)
		if han, latin, ok := bilingualArtistHalves(credit); credit == "防弹少年团 BTS" && (!ok || han != "防弹少年团" || latin != "BTS") {
			t.Fatalf("用例前提:%q 是双语写法", credit)
		}
		if !slices.Equal(got, want) {
			t.Errorf("%q:%v,应是 %v", credit, got, want)
		}
	}
	if !creditAddsCatalogName([]string{"Example Singer"}, forgetArtist) || creditAddsCatalogName([]string{"ｅｘａｍｐｌｅ singer", " Example Singer "}, "Example Singer") ||
		creditAddsCatalogName(nil, forgetArtist) || creditAddsCatalogName([]string{"", "  "}, forgetArtist) {
		t.Error("署名给没给本地写法以外的名字:按 lastfmCatalogNameKey 比(折全角、大小写、首尾空白),空署名不算")
	}
	if !creditAddsCatalogName([]string{"周杰倫"}, "周杰伦") {
		t.Error("繁简不同的写法在 Last.fm 是另一个歌手页,算给了新名字")
	}
}

// 作废一批编目结论:文件里和常驻匹配器里的都删,留下的原样;没设缓存路径的进程(子命令)按配置目录找;文件不在、
// 没有常驻匹配器都不出错。
func TestForgetLastfmCatalogMatchesDropsFromFileAndResidentMatcher(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	savedPath, savedResident := lastfmCatalogPath, residentLastfmCatalog.Swap(nil)
	lastfmCatalogPath = ""
	t.Cleanup(func() {
		lastfmCatalogPath = savedPath
		residentLastfmCatalog.Store(savedResident)
	})
	gone := func(key string, d lastfmCatalogDecision) bool {
		return strings.HasPrefix(key, "Gone") && d.Verdict == verdictMatch
	}
	gen := lastfmCatalogForgetGen.Load()
	if n := forgetLastfmCatalogMatches(gone); n != 0 || lastfmCatalogForgetGen.Load() != gen+1 {
		t.Fatalf("文件不在、没有常驻匹配器:删 0 条,代数照样推进:%d", n)
	}
	path := filepath.Join(dir, clientName+"-lastfm-catalog.json")
	const body = `{"Gone\nA":{"verdict":"match","artist":"X","ts":1,"v":2,"extra":true},"Gone\nB":{"verdict":"keep","artist":"Gone","ts":1,"v":2},` +
		`"Gone\nFile":{"verdict":"match","artist":"Z","ts":1,"v":2},"Kept\nC":{"verdict":"match","artist":"Y","ts":1,"v":2,"extra":[1,2]}}`
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	resident := &lastfmCatalogMatcher{cache: map[string]lastfmCatalogDecision{
		"Gone\nA":      {Verdict: verdictMatch},
		"Gone\nMemory": {Verdict: verdictMatch}, // 只在内存里;"Gone\nFile" 只在文件里(别的进程写的)
		"Kept\nC":      {Verdict: verdictMatch},
	}}
	residentLastfmCatalog.Store(resident)
	if n := forgetLastfmCatalogMatches(gone); n != 3 {
		t.Errorf("同一个键两边都有只算一条,只在一边的各算一条,共 3 条:%d", n)
	}
	if len(resident.cache) != 1 || resident.cache["Kept\nC"].Verdict != verdictMatch {
		t.Errorf("常驻匹配器里只留不相干的:%v", resident.cache)
	}
	left := catalogFileKeys(t, path)
	if len(left) != 2 || string(left["Gone\nB"]) != `{"verdict":"keep","artist":"Gone","ts":1,"v":2}` ||
		string(left["Kept\nC"]) != `{"verdict":"match","artist":"Y","ts":1,"v":2,"extra":[1,2]}` {
		t.Errorf("文件里留下的条目按原始 JSON 原样写回:%v", left)
	}
	at, _ := os.Stat(path)
	if n := forgetLastfmCatalogMatches(gone); n != 0 {
		t.Errorf("没有可删的:%d", n)
	}
	if again, _ := os.Stat(path); !again.ModTime().Equal(at.ModTime()) {
		t.Error("没有可删的时不重写文件")
	}
	if err := os.WriteFile(path, []byte(`{"Gone\nA":`), 0o600); err != nil {
		t.Fatal(err)
	}
	if n := forgetLastfmCatalogMatches(gone); n != 0 {
		t.Errorf("文件解不开:不动,%d", n)
	}
	if raw, _ := os.ReadFile(path); string(raw) != `{"Gone\nA":` {
		t.Errorf("解不开的文件原样留着:%s", raw)
	}
}

// 两个进程各有一份内存里的编目结论(常驻引擎和 backfill-lastfm 子命令):存一条只并进盘上那份,另一边新存的、作废
// 删掉的都以盘上为准,读盘不认的旧口径条目顺手去掉;别的进程作废过结论,这边在飞的判定不存、从盘上重读。
func TestCatalogStoreMergesIntoDiskAcrossProcesses(t *testing.T) {
	path := filepath.Join(t.TempDir(), "catalog.json")
	savedPath, savedResident := lastfmCatalogPath, residentLastfmCatalog.Swap(nil)
	lastfmCatalogPath = path
	t.Cleanup(func() {
		lastfmCatalogPath = savedPath
		residentLastfmCatalog.Store(savedResident)
	})
	v := strconv.Itoa(lastfmCatalogDecisionVersion)
	body := `{"Gone\nA":{"verdict":"match","artist":"X","ts":1,"v":` + v + `},` +
		`"Kept\nB":{"verdict":"keep","artist":"Kept","ts":1,"v":` + v + `,"extra":true},"Old\nC":{"verdict":"keep","ts":1,"v":0}}`
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	resident, backfill := newLastfmCatalogMatcher("k"), newLastfmCatalogMatcher("k")
	residentLastfmCatalog.Store(resident)

	gen := lastfmCatalogForgetGen.Load()
	resident.storeSince("New\nR", lastfmCatalogDecision{Verdict: verdictKeep}, gen)
	backfill.storeSince("New\nS", lastfmCatalogDecision{Verdict: verdictKeep}, gen)
	left := catalogFileKeys(t, path)
	if _, ok := left["New\nR"]; !ok || len(left) != 4 {
		t.Errorf("一边存的不被另一边启动时读的那份盖掉:%v", left)
	}
	if _, ok := left["Old\nC"]; ok {
		t.Error("读盘不认的旧口径条目存的时候去掉")
	}
	if string(left["Kept\nB"]) != `{"verdict":"keep","artist":"Kept","ts":1,"v":`+v+`,"extra":true}` {
		t.Errorf("别的条目按盘上的原始 JSON 写回:%s", left["Kept\nB"])
	}

	reader := newLastfmCatalogMatcher("k")
	forgetLastfmCatalogMatches(func(key string, _ lastfmCatalogDecision) bool { return strings.HasPrefix(key, "Gone") })
	// 别的进程的作废:本进程的代数没动,只有盘上的那份变了。
	backfill.storeSince("Late\nT", lastfmCatalogDecision{Verdict: verdictKeep}, lastfmCatalogForgetGen.Load())
	left = catalogFileKeys(t, path)
	if _, ok := left["Gone\nA"]; ok {
		t.Error("作废掉的结论不被别的进程写回文件")
	}
	if _, ok := left["Late\nT"]; ok {
		t.Error("别的进程作废过结论:在飞的判定不存")
	}
	if _, ok := backfill.cache["Gone\nA"]; ok {
		t.Error("从盘上重读,作废掉的不再查到")
	}
	backfill.storeSince("Late\nT", lastfmCatalogDecision{Verdict: verdictKeep}, lastfmCatalogForgetGen.Load())
	if _, ok := catalogFileKeys(t, path)["Late\nT"]; !ok {
		t.Error("重读之后的判定照常存")
	}
	if _, ok := reader.cache["Gone\nA"]; !ok {
		t.Fatal("用例前提:作废前读盘的匹配器内存里还有那条")
	}
	reader.reloadIfForgottenElsewhere()
	if _, ok := reader.cache["Gone\nA"]; ok {
		t.Error("判定开始时发现别的进程作废过,先从盘上重读")
	}
	if _, ok := resident.cache["Gone\nA"]; ok || resident.forgetSeen != readLastfmCatalogForgetFileGen() {
		t.Error("作废的进程自己的匹配器当场删掉、记下新代数,不必重读")
	}
}

// 一次编目判定开始之后有结论被作废过:这次判出的结论不进缓存(它读名字时可能还带着已经去掉的署名),下次重判;
// 没被作废过的照常存。存结论和作废互斥,删掉的结论不会被更早取的快照写回文件。
func TestCatalogDecisionMadeAcrossAForgetIsNotStored(t *testing.T) {
	const artist, track = "Solo Act", "Quiet Song"
	path := filepath.Join(t.TempDir(), "catalog.json")
	savedPath := lastfmCatalogPath
	lastfmCatalogPath = path
	t.Cleanup(func() { lastfmCatalogPath = savedPath })
	col, _ := newCatalogServer(t, map[string]probeResp{infoKey(artist, track): {body: trackJSON("", 10, 0)}})
	key := artist + "\n" + track

	forgetDuring := false
	catalogLyricsIdentity = func(string, string) ([]string, bool) {
		if forgetDuring {
			forgetLastfmCatalogMatches(func(string, lastfmCatalogDecision) bool { return false })
		}
		return nil, false
	}
	forgetDuring = true
	if a, tr, _ := col.resolve(context.Background(), artist, track, 200, scopeAll); a != artist || tr != track {
		t.Fatalf("判不出就按原样:%q %q", a, tr)
	}
	if _, ok := col.lookup(key, time.Now(), scopeAll); ok {
		t.Error("判定期间有结论被作废过:这次的结论不进缓存")
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Errorf("也不写文件:%v", err)
	}
	forgetDuring = false
	col.resolve(context.Background(), artist, track, 200, scopeAll)
	if d, ok := col.lookup(key, time.Now(), scopeAll); !ok || d.Verdict != verdictDefer {
		t.Errorf("没被作废过的照常存:%+v %v", d, ok)
	}
	if left := catalogFileKeys(t, path); len(left) != 1 {
		t.Errorf("照常写文件:%v", left)
	}

	gen := lastfmCatalogForgetGen.Load()
	col.storeSince("Old\nRead", lastfmCatalogDecision{Verdict: verdictMatch}, gen-1)
	col.storeSince("Fresh\nRead", lastfmCatalogDecision{Verdict: verdictKeep}, gen)
	if _, old := col.cache["Old\nRead"]; old || col.cache["Fresh\nRead"].Verdict != verdictKeep {
		t.Errorf("只存代数对得上的:%v", col.cache)
	}
	if d := col.cache["Fresh\nRead"]; d.V != lastfmCatalogDecisionVersion || d.Ext != lastfmCatalogExtVersion || d.Tail != lastfmCatalogTailVersion || d.TS == 0 {
		t.Errorf("存的时候盖上时刻和各口径版本:%+v", d)
	}
}

// 编目结论真是靠它报的署名判出来的那条路,从头走一遍:匹配器读缓存里的歌词署名、按那个名字在编目里找到正规条目、
// 记下改写结论;移除来源之后结论作废,再判一次不再问那个名字、按原样发。
func TestCatalogRewriteLearnedFromACreditIsRejudgedAfterRemoval(t *testing.T) {
	f := setUpCreditForget(t)
	col, cs := newCatalogServer(t, map[string]probeResp{
		infoKey(forgetArtist, "Song One"): {body: trackJSON("", 12, 0)},
		infoKey(forgetCredit, "Song One"): {body: namedTrackJSON(forgetCredit, "Song One", "mb-song-one", 90000, 200000)},
	})
	catalogLyricsIdentity = enrichLyricsWinnerArtists
	col.cache = map[string]lastfmCatalogDecision{}
	residentLastfmCatalog.Store(col)
	if err := os.WriteFile(f.catalog, []byte(`{}`), 0o600); err != nil {
		t.Fatal(err)
	}
	key := f.catalogKeys["learned"]

	a, tr, matched := col.resolve(context.Background(), forgetArtist, "Song One", 200, scopeAll)
	if a != forgetCredit || tr != "Song One" || !matched {
		t.Fatalf("用例前提:靠歌词署名改写成编目里那条:%q %q %v", a, tr, matched)
	}
	if d := col.cache[key]; d.Verdict != verdictMatch || d.Via != "name" {
		t.Fatalf("用例前提:结论记成按名字找到的 match:%+v", d)
	}
	if _, ok := catalogFileKeys(t, f.catalog)[key]; !ok {
		t.Fatal("用例前提:结论落了盘")
	}
	asked := cs.count(infoKey(forgetCredit, "Song One"))

	if res := purgeEdit("forget_plugin_source", purgeSource); !res.OK {
		t.Fatalf("%+v", res)
	}
	if _, ok := col.cache[key]; ok {
		t.Error("移除之后那条结论从匹配器里作废")
	}
	if _, ok := catalogFileKeys(t, f.catalog)[key]; ok {
		t.Error("也从缓存文件里作废")
	}
	a, tr, matched = col.resolve(context.Background(), forgetArtist, "Song One", 200, scopeAll)
	if a != forgetArtist || tr != "Song One" || matched {
		t.Errorf("重判:没有那一路名字了,按原样发:%q %q %v", a, tr, matched)
	}
	if cs.count(infoKey(forgetCredit, "Song One")) != asked {
		t.Error("重判时不再拿它报的名字去问编目")
	}
	if d := col.cache[key]; d.Verdict != verdictDefer {
		t.Errorf("重判的结论照常进缓存:%+v", d)
	}
}

// 常驻进程里上送用的匹配器登记在 residentLastfmCatalog,作废编目结论时改的是它内存里的那份。
func TestLastfmScrobblerRegistersItsCatalogMatcher(t *testing.T) {
	resetFeaturesForTest(t)
	setFeatures(featureFlags{LastfmMirrorScrobble: true})
	savedPath, savedResident := lastfmCatalogPath, residentLastfmCatalog.Swap(nil)
	lastfmCatalogPath = ""
	t.Cleanup(func() {
		lastfmCatalogPath = savedPath
		residentLastfmCatalog.Store(savedResident)
	})
	s := lastfmScrobblerIfEnabled(&config{LastfmAPIKey: "read", LastfmScrobbleAPIKey: "k", LastfmScrobbleSecret: "s", LastfmScrobbleSessionKey: "sk"})
	if s == nil || s.catalog == nil {
		t.Fatalf("用例前提:建出了带匹配器的 writer:%+v", s)
	}
	if residentLastfmCatalog.Load() != s.catalog {
		t.Error("lastfmScrobblerIfEnabled 建的匹配器要登记到 residentLastfmCatalog")
	}
}

// 歌手榜归并的别名表:rebuildArtistSourceAliases 不看上次换表的时刻,当场按缓存重算。
func TestRebuildArtistSourceAliasesIgnoresTheRefreshInterval(t *testing.T) {
	f := setUpCreditForget(t)
	now := time.Now()
	if !slices.Equal(artistAlternateNames(forgetArtist), []string{forgetCredit}) {
		t.Fatal("用例前提:表里有它教的别名")
	}
	enrichMu.Lock()
	for _, k := range f.songs {
		e := enrichCache.at(k)
		forgetEntryWinnerCredit(&e, purgeSource)
		enrichCache.set(k, e)
	}
	enrichMu.Unlock()
	refreshArtistSourceAliases(now.Add(time.Minute))
	if !slices.Equal(artistAlternateNames(forgetArtist), []string{forgetCredit}) {
		t.Fatal("用例前提:定时那条路没到间隔不重算")
	}
	rebuildArtistSourceAliases(now.Add(2 * time.Minute))
	if got := artistAlternateNames(forgetArtist); len(got) != 0 {
		t.Errorf("当场重算:%v", got)
	}
	if !slices.Equal(artistAlternateNames(controlArtist), []string{controlCredit}) {
		t.Error("别的歌手的别名还在")
	}
}
